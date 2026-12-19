# Exercícios — Módulo 04 (Transações e concorrência)

Faça os exercícios **depois do módulo e antes de rodar o "Desfazendo"**: os exercícios 3 e 5 usam a constraint
`appointments_no_overlap` e o índice `payments_pending_created_at_idx` criados nele. Todos precisam de **duas
sessões** (dois terminais com `psql`). Cada exercício desfaz o que altera.

Soluções: [solutions/04-transactions-concurrency.md](solutions/04-transactions-concurrency.md)

---

### 1. Quem bloqueia quem

Na sessão A, sem terminar a transação:

```sql
BEGIN;
UPDATE customers SET phone = '+55 11 900000000' WHERE id = 32575;
```

Antes de testar, **preveja** o que acontece com cada comando abaixo na sessão B (responde na hora, espera, ou
dá erro?) e que telefone o primeiro devolve. Depois rode e confira. No final, `ROLLBACK` em A.

```sql
SELECT phone FROM customers WHERE id = 32575;
BEGIN; SELECT id FROM customers WHERE id = 32575 FOR KEY SHARE; ROLLBACK;
SELECT id FROM customers WHERE id = 32575 FOR SHARE NOWAIT;
SET lock_timeout = '500ms';
UPDATE customers SET name = name WHERE id = 32575;
RESET lock_timeout;
```

### 2. Transição de status sem corrida

O agendamento 1257392 está `scheduled`. Ao mesmo tempo, a recepção **confirma** (sessão A) e o cliente
**cancela** pelo app (sessão B). A regra: só se confirma ou cancela um agendamento que está `scheduled`.

a) Reproduza com UPDATEs que só filtram por `id`: A faz `BEGIN` e o UPDATE para `confirmed`; B faz o UPDATE para
`cancelled`; A faz `COMMIT`. Qual o status final? A recepção ficou sabendo?
b) Reescreva os UPDATEs para respeitar a regra sem `SELECT ... FOR UPDATE` e sem mudar o nível de isolamento.
Repita a corrida. Como a aplicação de B fica sabendo que perdeu?

Volte o agendamento para `scheduled` no final.

### 3. A outra metade da exclusion constraint

O módulo mostrou que, com `appointments_no_overlap`, a sessão B **espera** pela sessão A e recebe erro quando A
faz `COMMIT`. O que acontece se A fizer `ROLLBACK`? Teste com o profissional 105 em 21/12/2026: A insere
16:00–17:00 (sem commit), B insere 16:30–17:30, A desfaz. Apague o que sobrar.

### 4. Limite diário com advisory lock

Regra: no máximo **2** atendimentos não cancelados por profissional por dia. O profissional 105 já tem 1 em
21/12/2026. Cada sessão faz, numa transação:

```sql
SELECT pg_advisory_xact_lock(hashtextextended('booking:staff:105', 0));
INSERT INTO appointments (tenant_id, customer_id, staff_id, service_id, starts_at, ends_at, price, notes)
SELECT 2, 32575, 105, 9, '2026-12-21 14:00-03', '2026-12-21 15:00-03', 125.00, 'm04 ex4 A'   -- B: 16:00–17:00, 'm04 ex4 B'
WHERE (SELECT count(*) FROM appointments
       WHERE staff_id = 105 AND status <> 'cancelled'
         AND starts_at >= '2026-12-21' AND starts_at < '2026-12-22') < 2
RETURNING id, starts_at;
```

a) Rode A e B concorrentemente em `READ COMMITTED` (A só faz `COMMIT` depois que B já está esperando o lock).
Quantos atendimentos o 105 tem no dia?
b) Apague os inseridos e repita com `BEGIN ISOLATION LEVEL REPEATABLE READ` nas duas. E agora? Explique.

Apague os inseridos (`notes LIKE 'm04 ex4%'`) no final.

### 5. Worker de fila num comando só

Escreva um único `UPDATE` que pega os **3** pagamentos `pending` mais antigos que nenhum outro worker esteja
processando, marca como `failed` e devolve os ids. Rode-o em duas sessões ao mesmo tempo (cada uma dentro de
`BEGIN`, sem commit) e confirme que os conjuntos não se sobrepõem. Termine as duas com `ROLLBACK`.
Repare na ordem dos ids devolvidos.
