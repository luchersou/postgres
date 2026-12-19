# Módulo 04 — Transações e concorrência

Atomicidade, níveis de isolamento, anomalias (*lost update*, *write skew*), locks de linha, filas com
`SKIP LOCKED`, deadlocks e a constraint `EXCLUDE` que impede dois agendamentos sobrepostos para o mesmo
profissional. Tudo sobre as tabelas do [modelo central](../00-schema.md).

**Antes de começar:**

```bash
docker compose exec db psql -U postgres -d lab -f /sql/reset.sql
```

### Como reproduzir os exemplos com duas sessões

Concorrência só aparece com **duas conexões ao mesmo tempo**. Abra dois terminais, cada um com
`docker compose exec db psql -U postgres -d lab`, e siga as linhas do tempo na ordem (**A** = terminal 1,
**B** = terminal 2). Quando uma linha diz *"espera"*, o comando fica parado no terminal até a outra sessão
terminar a transação.

> Para gerar as saídas deste módulo, cada sessão foi um processo `psql` separado, sincronizado com
> `pg_sleep_until()` (B começa ~1 s depois de A). Por isso as esperas medidas ficam perto de 1.000 ms ou 2.000 ms:
> é o tempo até a outra sessão fazer `COMMIT`/`ROLLBACK`. As chamadas de sincronização foram omitidas.

> **Depende de versão:** `transaction_timeout` existe a partir do **PostgreSQL 17**. Todo o resto do módulo
> funciona igual há muitas versões.

---

## 1. Transação: tudo ou nada

A grosso modo: uma transação é um grupo de comandos que o banco trata como **uma coisa só**. Ou todos os efeitos
ficam (`COMMIT`), ou nenhum fica (`ROLLBACK`). Sem `BEGIN`, **cada comando é a sua própria transação**
(*autocommit*).

### 1.1 Um comando também é atômico

```sql
SELECT id, name, price FROM services WHERE tenant_id = 2 ORDER BY id;
```
```
 id |        name        | price
----+--------------------+--------
  9 | Pilates individual | 125.00
 10 | Pilates em dupla   |  80.00
 11 | Personal training  | 170.00
 12 | Avaliação física   | 130.00
```

```sql
UPDATE services SET price = price - 100 WHERE tenant_id = 2;
```
```
ERROR:  new row for relation "services" violates check constraint "services_price_check"
DETAIL:  Failing row contains (10, 2, Pilates em dupla, Aula de pilates em aparelhos para duas pessoas, -20.00, 60, t, 2024-06-12 04:10:55.125166-03).
```

O serviço 10 ficaria com preço −20. Os serviços 9, 11 e 12 continuariam válidos, mas **nenhum** foi alterado:
`SELECT` de novo mostra 125, 80, 170 e 130. Um `UPDATE` de 1 milhão de linhas que falha na última desfaz as
999.999 anteriores.

### 1.2 Erro dentro de uma transação

```sql
BEGIN;
UPDATE services SET price = 130.00 WHERE id = 9;
INSERT INTO services (tenant_id, name, price, duration_minutes) VALUES (2, 'Pilates trio', -10, 60);
```
```
ERROR:  new row for relation "services" violates check constraint "services_price_check"
```
```sql
SELECT price FROM services WHERE id = 9;
```
```
ERROR:  current transaction is aborted, commands ignored until end of transaction block
```
```sql
COMMIT;
```
```
ROLLBACK
```

Depois de um erro, a transação fica **abortada**: todo comando é recusado até o fim do bloco, e o `COMMIT`
responde `ROLLBACK`. O `UPDATE` do serviço 9, que tinha dado certo, também foi desfeito (preço continua 125.00).
O PostgreSQL não "pula" o comando com erro, ao contrário de outros bancos.

### 1.3 SAVEPOINT: desfazer só um pedaço

```sql
BEGIN;
UPDATE services SET price = 130.00 WHERE id = 9;
SAVEPOINT before_new_service;
INSERT INTO services (tenant_id, name, price, duration_minutes) VALUES (2, 'Pilates trio', -10, 60);
-- ERROR:  new row for relation "services" violates check constraint "services_price_check"
ROLLBACK TO SAVEPOINT before_new_service;
SELECT price FROM services WHERE id = 9;   -- 130.00: o UPDATE continua valendo
ROLLBACK;                                  -- desfaz tudo (volta a 125.00)
```

`ROLLBACK TO SAVEPOINT` desfaz só o que veio depois do savepoint e "desaborta" a transação. É assim que ORMs
implementam transações aninhadas, e é o que o psql faz com `\set ON_ERROR_ROLLBACK interactive`. Cada
savepoint tem um custo; evite criar um por linha num loop de milhares de linhas.

> Repare que os dois INSERTs que falharam consumiram ids (`Failing row contains (1232, ...` e depois `1233`).
> Sequências **não** voltam no rollback: buracos na numeração são normais.

### 1.4 O relógio dentro da transação

```sql
BEGIN;
SELECT now(), clock_timestamp();
SELECT pg_sleep(1);
SELECT now(), clock_timestamp();
COMMIT;
```
```
              now              |        clock_timestamp
-------------------------------+-------------------------------
 2026-12-18 22:37:27.996147-03 | 2026-12-18 22:37:27.996909-03

 2026-12-18 22:37:27.996147-03 | 2026-12-18 22:37:29.000379-03
```

`now()` (igual a `CURRENT_TIMESTAMP`) é o **início da transação** e não muda dentro dela: todas as linhas
gravadas na mesma transação recebem o mesmo `created_at`. `clock_timestamp()` é o relógio de parede.

---

## 2. Isolamento: o que uma transação enxerga das outras

O PostgreSQL usa **MVCC** (módulo 10): cada transação lê uma *fotografia* (snapshot) dos dados, e quem lê não
bloqueia quem escreve. A pergunta é **de quando** é a fotografia.

| Nível | Snapshot tirado | Padrão? |
|---|---|---|
| `READ COMMITTED` | a cada **comando** | sim (`default_transaction_isolation`) |
| `REPEATABLE READ` | no **primeiro comando** da transação, e mantido até o fim | |
| `SERIALIZABLE` | como no Repeatable Read, mais detecção de anomalias entre transações | |

`READ UNCOMMITTED` existe na sintaxe, mas no PostgreSQL se comporta como `READ COMMITTED`: nunca se lê dado não
commitado (*dirty read*).

### 2.1 READ COMMITTED: a mesma consulta, dois resultados

| | Sessão A | Sessão B |
|---|---|---|
| 1 | `BEGIN;` | |
| 2 | `SELECT price FROM services WHERE id = 9;` → **125.00** | |
| 3 | | `UPDATE services SET price = 140.00 WHERE id = 9;` (autocommit) |
| 4 | `SELECT price FROM services WHERE id = 9;` → **140.00** | |
| 5 | `COMMIT;` | |

Dentro da **mesma transação**, A leu dois valores (*non-repeatable read*). Para a maioria das telas e APIs
isso não importa. Importa num relatório com várias consultas que precisam bater entre si (o total de uma não
fecha com o detalhamento da outra).

### 2.2 REPEATABLE READ: a fotografia fica

Continuando do preço 140.00:

| | Sessão A | Sessão B |
|---|---|---|
| 1 | `BEGIN ISOLATION LEVEL REPEATABLE READ;` | |
| 2 | `SELECT price ... WHERE id = 9;` → **140.00** | |
| 3 | | `UPDATE services SET price = 125.00 WHERE id = 9;` |
| 4 | `SELECT price ... WHERE id = 9;` → **140.00** | |
| 5 | `COMMIT;` | |
| 6 | `SELECT price ... WHERE id = 9;` → **125.00** | |

A continua vendo o mundo como estava no seu primeiro `SELECT`. Bom para relatórios consistentes e para
`pg_dump` (que usa exatamente isso). O nível precisa ser definido **antes** do primeiro comando:

```sql
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT 1;
SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;
```
```
ERROR:  SET TRANSACTION ISOLATION LEVEL must be called before any query
```

---

## 3. Lost update: duas pessoas editando o mesmo preço

O padrão de aplicação mais comum: **ler, calcular na aplicação, gravar**. A dona do estúdio aumenta o pilates
em 10% enquanto uma gerente soma R$ 10 ao mesmo serviço:

| | Sessão A (+10%) | Sessão B (+R$ 10) |
|---|---|---|
| 1 | `BEGIN;` | |
| 2 | `SELECT price ... WHERE id = 9;` → 125.00 | |
| 3 | | `BEGIN;` |
| 4 | | `SELECT price ... WHERE id = 9;` → 125.00 |
| 5 | `UPDATE services SET price = 137.50 WHERE id = 9;` | |
| 6 | `COMMIT;` | |
| 7 | | `UPDATE services SET price = 135.00 WHERE id = 9;` |
| 8 | | `COMMIT;` |

```sql
SELECT price FROM services WHERE id = 9;   -- 135.00
```

O aumento de 10% **sumiu**, sem nenhum erro. O correto seria 147.50 (125 × 1,10 + 10). `BEGIN` sozinho não
protege: as duas transações estavam corretas isoladamente. Três formas de resolver:

### 3.1 Deixar o banco fazer a conta (UPDATE atômico)

| | Sessão A | Sessão B |
|---|---|---|
| 1 | `BEGIN;` | |
| 2 | `UPDATE services SET price = price * 1.10 WHERE id = 9 RETURNING price;` → 137.50 | |
| 3 | | `UPDATE services SET price = price + 10 WHERE id = 9 RETURNING price;` **espera** |
| 4 | `COMMIT;` | |
| 5 | | → **147.50** (`Time: 1027.085 ms`) |

Um `UPDATE` trava a linha que modifica. B esperou A terminar e então, em `READ COMMITTED`, **releu a versão
nova da linha** e aplicou `price + 10` sobre 137.50. Quando a regra cabe numa expressão SQL
(`stock = stock - 1`, `balance = balance + :amount`), essa é a solução mais simples e rápida.

### 3.2 Travar ao ler: `SELECT ... FOR UPDATE`

Quando a decisão precisa de lógica na aplicação, trave a linha **na leitura**:

| | Sessão A | Sessão B |
|---|---|---|
| 1 | `BEGIN;` | |
| 2 | `SELECT price ... WHERE id = 9 FOR UPDATE;` → 125.00 | |
| 3 | | `BEGIN;` |
| 4 | | `SELECT price ... WHERE id = 9 FOR UPDATE;` **espera** |
| 5 | `UPDATE services SET price = 137.50 WHERE id = 9;` | |
| 6 | `COMMIT;` | |
| 7 | | → **137.50** (`Time: 1025.902 ms`) |
| 8 | | `UPDATE services SET price = 147.50 WHERE id = 9; COMMIT;` |

B só consegue ler depois que A termina, e lê o valor já atualizado. Resultado final: 147.50.

### 3.3 REPEATABLE READ detecta o conflito

O mesmo roteiro da abertura da seção, com as duas sessões em `REPEATABLE READ`:

| | Sessão A | Sessão B |
|---|---|---|
| 1 | `BEGIN ISOLATION LEVEL REPEATABLE READ;` | |
| 2 | `SELECT price ...` → 125.00 | |
| 3 | | `BEGIN ISOLATION LEVEL REPEATABLE READ;` |
| 4 | | `SELECT price ...` → 125.00 |
| 5 | `UPDATE ... SET price = 137.50 ...; COMMIT;` | |
| 6 | | `UPDATE services SET price = 135.00 WHERE id = 9;` |

```
ERROR:  could not serialize access due to concurrent update
```

B tentou alterar uma linha que mudou depois do seu snapshot. Em vez de sobrescrever, o banco aborta. O preço
fica 137.50 e **a aplicação precisa repetir a transação inteira** (reler, recalcular, gravar). Esse erro tem
SQLSTATE `40001` (`serialization_failure`).

| Solução | Quando usar |
|---|---|
| UPDATE atômico | a regra cabe numa expressão SQL |
| `FOR UPDATE` | precisa ler, decidir na aplicação e gravar; conflito frequente |
| `REPEATABLE READ` + retry | conflito raro; várias linhas envolvidas; não quer esperar locks |
| *optimistic locking* (`WHERE id = 9 AND updated_at = :lido`, conferir `UPDATE 0`) | edição com o usuário "segurando" o formulário por minutos, sem transação aberta |

---

## 4. Write skew: quando nenhuma linha conflita

Regra de negócio: **todo tenant precisa ter pelo menos um admin ativo.** O tenant 3 tem dois (ids 116 e 117).
Os dois admins, ao mesmo tempo, tentam desativar a própria conta; o código checa a regra antes:

| | Sessão A (admin 116) | Sessão B (admin 117) |
|---|---|---|
| 1 | `BEGIN ISOLATION LEVEL REPEATABLE READ;` | |
| 2 | `SELECT count(*) AS active_admins FROM users WHERE tenant_id = 3 AND role = 'admin' AND is_active;` → **2** | |
| 3 | | `BEGIN ISOLATION LEVEL REPEATABLE READ;` |
| 4 | | mesmo `SELECT count(*)` → **2** |
| 5 | `UPDATE users SET is_active = false WHERE id = 116;` | |
| 6 | `COMMIT;` | |
| 7 | | `UPDATE users SET is_active = false WHERE id = 117;` |
| 8 | | `COMMIT;` |

```
 id  |        name        | is_active
-----+--------------------+-----------
 116 | Felipe Cavalcanti  | f
 117 | Gabriela Rodrigues | f
```

Zero admins. Cada transação alterou uma linha **diferente**, então não houve conflito de escrita, e o
`REPEATABLE READ` não viu nada errado. O problema é que cada uma tomou a decisão com base numa leitura que a
outra invalidou.

Com as duas em `SERIALIZABLE` (depois de reativar os dois):

```
-- Sessão B, no COMMIT:
ERROR:  could not serialize access due to read/write dependencies among transactions
DETAIL:  Reason code: Canceled on identification as a pivot, during write.
HINT:  The transaction might succeed if retried.
```
```
 id  |        name        | is_active
-----+--------------------+-----------
 116 | Felipe Cavalcanti  | f
 117 | Gabriela Rodrigues | t
```

O `SERIALIZABLE` (técnica SSI) rastreia o que cada transação **leu** e aborta uma delas quando o resultado não
poderia ter sido produzido por nenhuma ordem serial das duas. Ao repetir, B veria `active_admins = 1` e
recusaria a operação.

Custos e alternativas:
- Todas as transações que participam precisam estar em `SERIALIZABLE`.
- Pode abortar transações que, na prática, não conflitavam (falsos positivos, mais comuns quando a leitura
  usa seq scan, porque a "leitura" passa a ser a tabela inteira). **Retry é obrigatório**, não opcional.
- Alternativa sem trocar de nível: travar explicitamente o que a regra lê
  (`SELECT ... FROM users WHERE tenant_id = 3 AND role = 'admin' FOR UPDATE`) ou serializar por tenant com um
  advisory lock (seção 8).

---

## 5. Locks de linha

### 5.1 Os quatro modos

Uma linha pode ser travada em quatro modos. Cada comando pega um deles automaticamente:

| Modo | Quem pega | Bloqueia |
|---|---|---|
| `FOR UPDATE` | `DELETE`, `UPDATE` que muda coluna de chave (PK/UNIQUE usada por FK), `SELECT ... FOR UPDATE` | todos os outros modos |
| `FOR NO KEY UPDATE` | `UPDATE` que não muda chave, `SELECT ... FOR NO KEY UPDATE` | todos, exceto `FOR KEY SHARE` |
| `FOR SHARE` | `SELECT ... FOR SHARE` | `FOR UPDATE` e `FOR NO KEY UPDATE` |
| `FOR KEY SHARE` | verificação de FK ao inserir/atualizar a tabela filha | só `FOR UPDATE` |

A combinação `NO KEY UPDATE` × `KEY SHARE` existe para que alterar um agendamento não bloqueie quem insere
pagamentos dele:

| | Sessão A | Sessão B |
|---|---|---|
| 1 | `BEGIN;` | |
| 2 | `UPDATE appointments SET status = 'confirmed' WHERE id = 1257392;` | |
| 3 | | `BEGIN;` |
| 4 | | `INSERT INTO payments (tenant_id, appointment_id, amount, method) VALUES (2, 1257392, 125.00, 'pix');` → `Time: 5.329 ms` |
| 5 | `ROLLBACK;` | `ROLLBACK;` |

O `INSERT` em `payments` precisa garantir que o agendamento 1257392 existe e não vai sumir: pega
`FOR KEY SHARE` na linha. O `UPDATE` de A pegou `FOR NO KEY UPDATE` (status não é chave). Compatíveis, sem
espera. Se A tivesse usado `SELECT ... FOR UPDATE`:

| | Sessão A | Sessão B |
|---|---|---|
| 1 | `BEGIN;` | |
| 2 | `SELECT id, status FROM appointments WHERE id = 1257392 FOR UPDATE;` | |
| 3 | | `BEGIN;` |
| 4 | | o mesmo `INSERT INTO payments ...` **espera** |
| 5 | `ROLLBACK;` | → `Time: 1999.869 ms` |

Lição: use `FOR UPDATE` só quando for apagar a linha ou mudar a chave dela. Para "ler e depois alterar campos
comuns", `FOR NO KEY UPDATE` trava o suficiente sem bloquear as tabelas filhas.

### 5.2 Quem está esperando quem

Com B parado no passo 4, uma terceira sessão consegue ver a fila:

```sql
SELECT pid, state, wait_event_type, wait_event, pg_blocking_pids(pid) AS blocked_by,
       now() - xact_start AS xact_age, left(query, 60) AS query
FROM pg_stat_activity
WHERE datname = 'lab' AND backend_type = 'client backend' AND pid <> pg_backend_pid()
ORDER BY xact_start;
```
```
-[ RECORD 1 ]---+-------------------------------------------------------------
pid             | 1912
state           | active
wait_event_type | Timeout
wait_event      | PgSleep
blocked_by      | {}
xact_age        | 00:00:04.98677
-[ RECORD 2 ]---+-------------------------------------------------------------
pid             | 1913
state           | active
wait_event_type | Lock
wait_event      | transactionid
blocked_by      | {1912}
xact_age        | 00:00:01.000265
query           | INSERT INTO payments (tenant_id, appointment_id, amount, met
```

(A sessão A aparece como `active`/`PgSleep` porque o script estava num `pg_sleep`; num terminal parado depois do
`SELECT ... FOR UPDATE` ela apareceria como `idle in transaction`.)

`pg_blocking_pids()` responde direto quem bloqueia quem. O detalhe está em `pg_locks`:

```
 pid  |   locktype    |   relation   |       mode       | granted
------+---------------+--------------+------------------+---------
 1912 | relation      | appointments | RowShareLock     | t
 1912 | transactionid |              | ExclusiveLock    | t
 1913 | relation      | payments     | RowExclusiveLock | t
 1913 | relation      | appointments | RowShareLock     | t
 1913 | transactionid |              | ExclusiveLock    | t
 1913 | transactionid |              | ShareLock        | f
 1913 | tuple         | appointments | AccessShareLock  | t
```

Locks de linha **não ficam em `pg_locks`** (ficam gravados na própria linha, no heap). O que se vê é a
consequência: B (1913) pede `ShareLock` no **id da transação** de A, `granted = f`, ou seja, "me acorde quando
essa transação terminar". O `tuple` é a vaga de B na fila daquela linha. Os `RowShareLock`/`RowExclusiveLock`
em nível de tabela são os locks fracos que todo `SELECT FOR ...`/`INSERT` pega e não bloqueiam ninguém (até
alguém tentar um `ALTER TABLE`, módulo 08).

### 5.3 Não esperar para sempre: `NOWAIT` e `lock_timeout`

Com A segurando `FOR UPDATE` no agendamento 1257392:

```sql
SELECT id, status FROM appointments WHERE id = 1257392 FOR UPDATE NOWAIT;
```
```
ERROR:  could not obtain lock on row in relation "appointments"
```
```sql
SET lock_timeout = '500ms';
UPDATE appointments SET status = 'confirmed' WHERE id = 1257392;
```
```
ERROR:  canceling statement due to lock timeout
CONTEXT:  waiting for ShareLock on transaction 2075
while updating tuple (20504,29) in relation "appointments"
Time: 501.376 ms
```

O padrão de `lock_timeout` é 0 (esperar para sempre). Em APIs, prefira falhar rápido com um erro tratável a
acumular requisições penduradas. Outros limites úteis (todos com padrão 0 = desligado):

| Parâmetro | Cancela |
|---|---|
| `lock_timeout` | a espera por um lock |
| `statement_timeout` | um comando que dura demais |
| `idle_in_transaction_session_timeout` | a sessão que abriu transação e ficou parada (segurando locks) |
| `transaction_timeout` (PG 17+) | a transação inteira |

---

## 6. Filas com `FOR UPDATE SKIP LOCKED`

Um job expira PIX pendentes: pega os mais antigos, marca como `failed`. Com vários workers em paralelo, cada um
precisa pegar pagamentos **diferentes**. Um índice parcial (módulo 02) deixa a busca do próximo lote barata:

```sql
CREATE INDEX payments_pending_created_at_idx ON payments (created_at) WHERE status = 'pending';
```

| | Worker A | Worker B |
|---|---|---|
| 1 | `BEGIN;` | |
| 2 | `SELECT id, created_at FROM payments WHERE status = 'pending' ORDER BY created_at LIMIT 5 FOR UPDATE SKIP LOCKED;` → 646, 648, 694, 696, 715 | |
| 3 | | `BEGIN;` |
| 4 | | mesmo `SELECT` → **721, 729, 825, 826, 896** (`Time: 3.850 ms`) |
| 5 | `UPDATE payments SET status = 'failed' WHERE id IN (...); COMMIT;` | `...; COMMIT;` |

`SKIP LOCKED` pula as linhas travadas por outra transação em vez de esperar: os dois workers trabalham em
paralelo, sem sobreposição. Sem ele (só `FOR UPDATE`), o worker B **espera** A terminar
(`Time: 1017.201 ms`) e só então recebe os 5 seguintes: as linhas de A foram reconferidas, não eram mais
`pending` e foram descartadas. Funciona, mas os workers andam em fila indiana.

A forma compacta, num comando só:

```sql
UPDATE payments SET status = 'failed'
WHERE id IN (
  SELECT id FROM payments
  WHERE status = 'pending'
  ORDER BY created_at
  LIMIT 100
  FOR UPDATE SKIP LOCKED
)
RETURNING id;
```

Cuidados:
- `SKIP LOCKED` dá uma visão **inconsistente de propósito**: serve para distribuir trabalho, não para
  consultas que precisam ver todas as linhas (relatórios, contagens).
- Se o worker morre no meio, o `ROLLBACK` automático libera as linhas e outro worker as pega. Se o processamento
  for longo (chamar uma API externa), não segure a transação aberta durante a chamada: marque o item como
  `processing` com um prazo, faça `COMMIT`, processe e depois finalize.

---

## 7. Deadlocks

Duas transações, cada uma esperando um lock que a outra tem. Nenhuma das duas conseguiria terminar sozinha:

| | Sessão A | Sessão B |
|---|---|---|
| 1 | `BEGIN;` | |
| 2 | `UPDATE appointments SET notes = 'A' WHERE id = 1198773;` | |
| 3 | | `BEGIN;` |
| 4 | | `UPDATE appointments SET notes = 'B' WHERE id = 1265583;` |
| 5 | `UPDATE appointments SET notes = 'A' WHERE id = 1265583;` **espera B** | |
| 6 | | `UPDATE appointments SET notes = 'B' WHERE id = 1198773;` **espera A** |

```
-- Sessão A, ~1 s depois do passo 5:
ERROR:  deadlock detected
DETAIL:  Process 2065 waits for ShareLock on transaction 2085; blocked by process 2064.
Process 2064 waits for ShareLock on transaction 2084; blocked by process 2065.
HINT:  See server log for query details.
CONTEXT:  while updating tuple (20637,60) in relation "appointments"
```

O PostgreSQL não procura deadlocks a cada espera (seria caro): um processo que espera há `deadlock_timeout`
(padrão 1s) roda a verificação e, se achar um ciclo, **aborta a si mesmo**. A, que esperava desde o passo 5,
foi a vítima; o `UPDATE` de B seguiu em frente. SQLSTATE `40P01`: a aplicação deve repetir a transação.

A prevenção é **travar sempre na mesma ordem**. Quando uma transação mexe em várias linhas, trave todas no
início, ordenadas:

| | Sessão A | Sessão B |
|---|---|---|
| 1 | `BEGIN;` | |
| 2 | `SELECT id FROM appointments WHERE id IN (1198773, 1265583) ORDER BY id FOR UPDATE;` | |
| 3 | | `BEGIN;` |
| 4 | | `SELECT id FROM appointments WHERE id IN (1265583, 1198773) ORDER BY id FOR UPDATE;` **espera** |
| 5 | os dois `UPDATE`s; `ROLLBACK;` | |
| 6 | | → 1198773, 1265583 (`Time: 1004.484 ms`); os dois `UPDATE`s |

B esperou, mas não houve ciclo: as duas sessões pedem 1198773 antes de 1265583. Deadlocks ocasionais são
normais num sistema concorrente (por isso o retry); frequentes indicam ordem de acesso inconsistente no código.

---

## 8. Agendamento duplo e a constraint `EXCLUDE`

O problema central de um sistema de agenda: **o mesmo profissional não pode ter dois atendimentos ao mesmo
tempo.** A abordagem ingênua é checar antes de inserir:

| | Recepção A (14:00–15:00) | Recepção B (14:30–15:15) |
|---|---|---|
| 1 | `BEGIN;` | |
| 2 | `SELECT count(*) AS conflicts FROM appointments WHERE staff_id = 105 AND status <> 'cancelled' AND tstzrange(starts_at, ends_at) && tstzrange('2026-12-21 14:00-03', '2026-12-21 15:00-03');` → **0** | |
| 3 | | `BEGIN;` |
| 4 | | o mesmo `SELECT` para 14:30–15:15 → **0** |
| 5 | `INSERT INTO appointments (...) VALUES (2, 32575, 105, 9, '2026-12-21 14:00-03', '2026-12-21 15:00-03', 125.00, 'm04 booking A');` | |
| 6 | | `INSERT ... VALUES (2, 33051, 105, 12, '2026-12-21 14:30-03', '2026-12-21 15:15-03', 130.00, 'm04 booking B');` → `Time: 2.636 ms` |
| 7 | `COMMIT;` | `COMMIT;` |

```
   id    |       starts_at        |        ends_at         |  status   |     notes
---------+------------------------+------------------------+-----------+---------------
 1265583 | 2026-12-21 10:00:00-03 | 2026-12-21 11:00:00-03 | confirmed |
 1267933 | 2026-12-21 14:00:00-03 | 2026-12-21 15:00:00-03 | scheduled | m04 booking A
 1267934 | 2026-12-21 14:30:00-03 | 2026-12-21 15:15:00-03 | scheduled | m04 booking B
```

Agendamento duplo. Cada sessão checou uma fotografia em que o horário estava livre; a linha da outra ainda não
existia (não havia nem o que travar com `FOR UPDATE`). É o mesmo *write skew* da seção 4, agora com INSERT.

### 8.1 A regra como constraint

`tstzrange(starts_at, ends_at)` é um intervalo de tempo, e `&&` é "se sobrepõe a". Uma **exclusion constraint**
garante que nenhum par de linhas satisfaz todas as comparações ao mesmo tempo: aqui, "mesmo `staff_id`" **e**
"intervalos sobrepostos". Ela é validada por um índice GiST; para usar o `=` de um `bigint` num índice GiST é
preciso a extensão `btree_gist`:

```sql
CREATE EXTENSION btree_gist;
ALTER TABLE appointments ADD CONSTRAINT appointments_no_overlap
  EXCLUDE USING gist (staff_id WITH =, tstzrange(starts_at, ends_at) WITH &&)
  WHERE (status <> 'cancelled');
```
```
ERROR:  could not create exclusion constraint "appointments_no_overlap"
DETAIL:  Key (staff_id, tstzrange(starts_at, ends_at))=(105, ["2026-12-21 14:00:00-03","2026-12-21 15:00:00-03")) conflicts with key (staff_id, tstzrange(starts_at, ends_at))=(105, ["2026-12-21 14:30:00-03","2026-12-21 15:15:00-03")).
```

A constraint se recusa a nascer enquanto houver o agendamento duplo que acabamos de criar. Removendo-o:

```sql
DELETE FROM appointments WHERE notes = 'm04 booking B';
ALTER TABLE appointments ADD CONSTRAINT appointments_no_overlap
  EXCLUDE USING gist (staff_id WITH =, tstzrange(starts_at, ends_at) WITH &&)
  WHERE (status <> 'cancelled');
```
```
ALTER TABLE
Time: 78696.171 ms (01:18.696)
```
```sql
SELECT pg_size_pretty(pg_relation_size('appointments_no_overlap')) AS index_size;   -- 58 MB
```

- `WHERE (status <> 'cancelled')`: a regra só vale para agendamentos não cancelados; um horário cancelado pode
  ser reocupado.
- Os 1.267.933 agendamentos existentes foram validados: o seed não tem sobreposições.
- **78,7 s com a tabela travada** (`ACCESS EXCLUSIVE`: nem leituras passam). E, ao contrário de `CHECK` e FKs,
  uma `EXCLUDE` **não aceita `NOT VALID`**:

```
ERROR:  EXCLUDE constraints cannot be marked NOT VALID
```

  Em produção, num tabelão, isso pede uma janela de manutenção ou outra estratégia (módulo 08).

### 8.2 O que a constraint permite e o que barra

```sql
BEGIN;
-- encostado: 15:00–16:00 logo depois de 14:00–15:00
INSERT INTO appointments (tenant_id, customer_id, staff_id, service_id, starts_at, ends_at, price, notes)
VALUES (2, 33278, 105, 9, '2026-12-21 15:00-03', '2026-12-21 16:00-03', 125.00, 'm04 back-to-back') RETURNING id;   -- ok: 1267935
-- mesmo horário, outro profissional
INSERT INTO appointments (tenant_id, customer_id, staff_id, service_id, starts_at, ends_at, price, notes)
VALUES (2, 33278, 107, 9, '2026-12-21 14:00-03', '2026-12-21 15:00-03', 125.00, 'm04 other staff') RETURNING id;   -- ok: 1267936
ROLLBACK;
```

`tstzrange(a, b)` é `[a, b)` por padrão: inclui o início e exclui o fim. Por isso 14:00–15:00 e 15:00–16:00
não se sobrepõem. Com `'[]'` (fechado nas duas pontas), eles conflitariam.

```sql
BEGIN;
UPDATE appointments SET status = 'cancelled' WHERE notes = 'm04 booking A';
INSERT INTO appointments (tenant_id, customer_id, staff_id, service_id, starts_at, ends_at, price, notes)
VALUES (2, 33278, 105, 9, '2026-12-21 14:00-03', '2026-12-21 15:00-03', 125.00, 'm04 rebooked') RETURNING id;   -- ok: 1267937
UPDATE appointments SET status = 'scheduled' WHERE notes = 'm04 booking A';
```
```
ERROR:  conflicting key value violates exclusion constraint "appointments_no_overlap"
DETAIL:  Key (staff_id, tstzrange(starts_at, ends_at))=(105, ["2026-12-21 14:00:00-03","2026-12-21 15:00:00-03")) conflicts with existing key (staff_id, tstzrange(starts_at, ends_at))=(105, ["2026-12-21 14:00:00-03","2026-12-21 15:00:00-03")).
```

Cancelado, o horário foi reocupado; "descancelar" o antigo passou a ser uma sobreposição. A constraint vale
para `UPDATE` também, não só para `INSERT`.

### 8.3 A mesma corrida, agora com a constraint

Repetindo a corrida da abertura da seção 8, com a constraint criada:

| | Recepção A (14:00–15:00) | Recepção B (14:30–15:15) |
|---|---|---|
| 1–4 | `BEGIN;` checagem → 0 | `BEGIN;` checagem → 0 |
| 5 | `INSERT ...` → id 1267938 | |
| 6 | | `INSERT ...` **espera** |
| 7 | `COMMIT;` | |
| 8 | | → erro (`Time: 511.237 ms`) |

```
ERROR:  conflicting key value violates exclusion constraint "appointments_no_overlap"
DETAIL:  Key (staff_id, tstzrange(starts_at, ends_at))=(105, ["2026-12-21 14:30:00-03","2026-12-21 15:15:00-03")) conflicts with existing key (staff_id, tstzrange(starts_at, ends_at))=(105, ["2026-12-21 14:00:00-03","2026-12-21 15:00:00-03")).
```

B encontrou no índice a linha **ainda não commitada** de A e esperou o desfecho: se A desse `ROLLBACK`, o
INSERT de B seria aceito; como A fez `COMMIT`, B recebeu o erro. A garantia vale em qualquer nível de
isolamento, sem `SERIALIZABLE` e sem locks manuais. A checagem prévia continua útil para dar uma mensagem
amigável, mas quem garante a regra é a constraint. Na aplicação, trate o SQLSTATE `23P01`
(`exclusion_violation`) como "horário indisponível".

---

## 9. Advisory locks: travar uma ideia, não uma linha

Algumas regras não cabem numa constraint, por exemplo "no máximo 8 atendimentos por profissional por dia".
Um **advisory lock** é um lock sobre um número escolhido pela aplicação; o banco não sabe o que ele protege,
só garante que duas sessões não o tenham ao mesmo tempo.

| | Sessão A | Sessão B |
|---|---|---|
| 1 | `BEGIN;` | |
| 2 | `SELECT pg_advisory_xact_lock(hashtextextended('booking:staff:105', 0));` | |
| 3 | | `SELECT pg_try_advisory_xact_lock(hashtextextended('booking:staff:105', 0)) AS got_it;` → **f** |
| 4 | | `BEGIN; SELECT pg_advisory_xact_lock(...)` **espera** |
| 5 | `COMMIT;` | |
| 6 | | → obtido (`Time: 990.117 ms`) |

Com todo agendamento do profissional 105 passando por esse lock, "contar os do dia e inserir se < 8" vira uma
seção crítica: uma reserva por vez **por profissional**, enquanto os outros profissionais seguem em paralelo.

- `pg_advisory_xact_lock` é liberado no fim da transação. A versão sem `_xact_` dura até a sessão liberar com
  `pg_advisory_unlock` ou desconectar, o que é perigoso com pool de conexões (módulo 09).
- `pg_try_...` não espera: devolve `true`/`false`.
- Só funciona se **todo** código que mexe na regra pegar o mesmo lock.

---

## 10. Armadilhas comuns

1. Achar que `BEGIN ... COMMIT` impede *lost update*: em `READ COMMITTED`, não impede (3).
2. "Checar e depois inserir" para garantir unicidade ou não sobreposição: sem constraint, a corrida é
   garantida sob carga (8).
3. Usar `REPEATABLE READ`/`SERIALIZABLE` sem retry: os erros `40001` são parte do contrato, não bugs.
   Deadlocks (`40P01`) também pedem retry.
4. Transações longas, ou `idle in transaction`: seguram locks e impedem o VACUUM de limpar versões antigas
   (módulo 10). Nunca chame APIs externas nem espere o usuário com uma transação aberta.
5. `FOR UPDATE` quando `FOR NO KEY UPDATE` bastava, bloqueando inserts em tabelas filhas (5.1).
6. Travar linhas em ordens diferentes em pontos diferentes do código: deadlocks (7).
7. Esperar lock para sempre (padrão `lock_timeout = 0`) numa API com timeout de 30 s no load balancer (5.3).
8. Advisory lock de sessão com pool de conexões: o lock fica preso na conexão devolvida ao pool (9).
9. Achar que sequências são transacionais: rollback não devolve os ids (1.3).

## 11. Desfazendo o que este módulo criou

Os cenários desfizeram as próprias alterações de dados (preços voltaram a 125.00, admins foram reativados,
pagamentos voltaram a `pending`, os agendamentos de teste foram apagados). Sobram os objetos:

```sql
ALTER TABLE appointments DROP CONSTRAINT IF EXISTS appointments_no_overlap;   -- remove também o índice GiST
DROP INDEX IF EXISTS payments_pending_created_at_idx;
DROP EXTENSION IF EXISTS btree_gist;
```

Para voltar exatamente ao estado inicial (sequências, tuplas mortas), rode `sql/reset.sql`.

## 12. Documentação oficial

- [Transactions (tutorial)](https://www.postgresql.org/docs/current/tutorial-transactions.html) ·
  [BEGIN](https://www.postgresql.org/docs/current/sql-begin.html) ·
  [SAVEPOINT](https://www.postgresql.org/docs/current/sql-savepoint.html)
- [Transaction isolation](https://www.postgresql.org/docs/current/transaction-iso.html)
- [Explicit locking (row-level locks, deadlocks, advisory locks)](https://www.postgresql.org/docs/current/explicit-locking.html)
- [SELECT: the locking clause (`FOR UPDATE`, `NOWAIT`, `SKIP LOCKED`)](https://www.postgresql.org/docs/current/sql-select.html#SQL-FOR-UPDATE-SHARE)
- [Exclusion constraints](https://www.postgresql.org/docs/current/ddl-constraints.html#DDL-CONSTRAINTS-EXCLUSION) ·
  [Range types](https://www.postgresql.org/docs/current/rangetypes.html) ·
  [btree_gist](https://www.postgresql.org/docs/current/btree-gist.html)
- [pg_locks](https://www.postgresql.org/docs/current/view-pg-locks.html) ·
  [pg_stat_activity](https://www.postgresql.org/docs/current/monitoring-stats.html#MONITORING-PG-STAT-ACTIVITY-VIEW)
- [Client connection defaults (`lock_timeout`, `statement_timeout`, ...)](https://www.postgresql.org/docs/current/runtime-config-client.html)
- [Error codes (SQLSTATE)](https://www.postgresql.org/docs/current/errcodes-appendix.html)

## 13. Exercícios

[exercises/04-transactions-concurrency.md](../exercises/04-transactions-concurrency.md) · soluções em
[exercises/solutions/04-transactions-concurrency.md](../exercises/solutions/04-transactions-concurrency.md)
