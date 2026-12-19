# Soluções — Módulo 04 (Transações e concorrência)

Saídas obtidas com as duas sessões rodando de verdade, cada uma num `psql` separado (PostgreSQL 19.0), logo
depois dos cenários do módulo. Os tempos de espera ficam perto de 1 s porque a sessão A terminava a transação
cerca de 1 s depois de B começar a esperar.

---

### 1. Quem bloqueia quem

Com A segurando o `UPDATE` (que pegou `FOR NO KEY UPDATE` na linha, porque `phone` não é chave):

```
SELECT phone FROM customers WHERE id = 32575;
      phone
------------------
 +55 81 929539640
Time: 3.165 ms

SELECT id FROM customers WHERE id = 32575 FOR KEY SHARE;
Time: 1.719 ms

SELECT id FROM customers WHERE id = 32575 FOR SHARE NOWAIT;
ERROR:  could not obtain lock on row in relation "customers"

SET lock_timeout = '500ms';
UPDATE customers SET name = name WHERE id = 32575;
ERROR:  canceling statement due to lock timeout
CONTEXT:  waiting for ShareLock on transaction 2104
while updating tuple (456,61) in relation "customers"
Time: 501.693 ms
```

| Comando em B | Resultado | Por quê |
|---|---|---|
| `SELECT` simples | na hora, telefone **antigo** | leitura não pega lock de linha; o MVCC entrega a última versão commitada |
| `FOR KEY SHARE` | na hora | compatível com `FOR NO KEY UPDATE` (é o que uma FK de `appointments` faria ao inserir) |
| `FOR SHARE NOWAIT` | erro imediato | `FOR SHARE` conflita com `FOR NO KEY UPDATE`; `NOWAIT` não espera |
| `UPDATE` | esperou 500 ms e desistiu | dois `UPDATE`s na mesma linha nunca andam juntos; `UPDATE` não tem `NOWAIT`, então `lock_timeout` é o jeito de limitar a espera |

`UPDATE ... SET name = name` não muda nada e mesmo assim trava e cria uma nova versão da linha: o banco não
compara valores antes de gravar.

### 2. Transição de status sem corrida

a) UPDATE só por `id`:

```
-- A
UPDATE appointments SET status = 'confirmed', updated_at = now() WHERE id = 1257392;
UPDATE 1
-- B (espera A)
UPDATE appointments SET status = 'cancelled', updated_at = now() WHERE id = 1257392;
UPDATE 1
Time: 1027.882 ms (00:01.028)
-- depois do COMMIT de A
   id    |  status
---------+-----------
 1257392 | cancelled
```

Os dois receberam `UPDATE 1`. A recepção acha que confirmou, mas o status final é `cancelled`; e B cancelou um
agendamento que já estava confirmado, violando a regra. É o *lost update* do módulo, com status.

b) Ponha a regra no `WHERE`:

```sql
UPDATE appointments SET status = 'confirmed', updated_at = now() WHERE id = 1257392 AND status = 'scheduled';   -- A
UPDATE appointments SET status = 'cancelled', updated_at = now() WHERE id = 1257392 AND status = 'scheduled';   -- B
```
```
-- A
UPDATE 1
-- B (espera A)
UPDATE 0
Time: 1006.339 ms (00:01.006)
-- final
   id    |  status
---------+-----------
 1257392 | confirmed
```

Em `READ COMMITTED`, quando B encontra a linha travada, ele espera; depois do `COMMIT` de A, **reavalia o
`WHERE` sobre a versão nova** da linha. `status = 'scheduled'` deixou de ser verdade e a linha é descartada.
A aplicação de B fica sabendo pelo **número de linhas afetadas**: `UPDATE 0` = "o agendamento mudou de estado,
recarregue a tela". Esse *compare-and-set* é o padrão mais barato para máquinas de estado.

```sql
UPDATE appointments SET status = 'scheduled' WHERE id = 1257392;
```

### 3. A outra metade da exclusion constraint

```
-- A
BEGIN;
INSERT ... ('2026-12-21 16:00-03', '2026-12-21 17:00-03', ..., 'm04 ex3 A') RETURNING id;   -- 1267941
-- B
INSERT ... ('2026-12-21 16:30-03', '2026-12-21 17:30-03', ..., 'm04 ex3 B') RETURNING id;   -- espera...
-- A
ROLLBACK;
-- B
   id
---------
 1267942
INSERT 0 1
Time: 1091.491 ms (00:01.091)
```

B esperou ~1 s e foi **aceito**. Enquanto A não terminava, não dava para saber se o horário estava ocupado: o
banco não podia nem recusar B (A poderia desistir) nem aceitar (A poderia confirmar). É o mesmo comportamento de
uma `UNIQUE`/PK com duas inserções da mesma chave.

```sql
DELETE FROM appointments WHERE notes LIKE 'm04 ex3%';   -- DELETE 1
```

### 4. Limite diário com advisory lock

a) `READ COMMITTED`:

```
-- A: lock na hora (1.404 ms), insere 14:00
   id    |       starts_at
---------+------------------------
 1267943 | 2026-12-21 14:00:00-03
-- B: espera o lock (1001.725 ms), depois:
 id | starts_at
----+-----------
(0 rows)
INSERT 0 0
-- final
   id    |       starts_at        |   notes
---------+------------------------+-----------
 1265583 | 2026-12-21 10:00:00-03 |
 1267943 | 2026-12-21 14:00:00-03 | m04 ex4 A
```

Funcionou: 2 atendimentos. O `INSERT` de B é um **novo comando**, então ganhou um snapshot novo, tirado depois
que A fez commit: a contagem viu 2 e não inseriu nada.

b) `REPEATABLE READ`:

```
-- A: insere 14:00 (1267944)
-- B: espera o lock (1002.233 ms), depois:
   id    |       starts_at
---------+------------------------
 1267945 | 2026-12-21 16:00:00-03
INSERT 0 1
-- final
   id    |       starts_at        |   notes
---------+------------------------+-----------
 1265583 | 2026-12-21 10:00:00-03 |
 1267944 | 2026-12-21 14:00:00-03 | m04 ex4 A
 1267945 | 2026-12-21 16:00:00-03 | m04 ex4 B
```

**3 atendimentos**: a regra foi violada mesmo com o lock. Em `REPEATABLE READ`, o snapshot é tirado no
**primeiro comando** da transação, e o primeiro comando de B foi justamente o `SELECT pg_advisory_xact_lock(...)`.
O snapshot nasceu *antes* da espera, quando A ainda não tinha commitado; ao conseguir o lock, B continuou
enxergando o mundo sem o INSERT de A.

Formas de corrigir: usar `READ COMMITTED` nesse fluxo; ou pegar o advisory lock numa transação anterior
(lock de sessão, com os cuidados do módulo); ou usar `SERIALIZABLE`, que detectaria o conflito e abortaria B
com `40001`. Lição geral: **lock e snapshot são coisas diferentes**. Um lock garante a vez; o que você enxerga
depende de quando o snapshot foi tirado.

```sql
DELETE FROM appointments WHERE notes LIKE 'm04 ex4%';   -- DELETE 2
```

### 5. Worker de fila num comando só

```sql
BEGIN;
UPDATE payments SET status = 'failed'
WHERE id IN (
  SELECT id FROM payments
  WHERE status = 'pending'
  ORDER BY created_at
  LIMIT 3
  FOR UPDATE SKIP LOCKED
)
RETURNING id;
-- ... ROLLBACK;
```
```
-- A
 id
-----
 648
 646
 694
-- B (ao mesmo tempo, A ainda sem commit)
 id
-----
 721
 715
 696
```

Conjuntos disjuntos, sem espera. A ordem do `RETURNING` **não** é a do `ORDER BY` da subconsulta: o
`ORDER BY` só decide *quais* linhas entram no lote; o `UPDATE` as processa na ordem que o plano do join
escolher. Se a ordem de processamento importar, faça o `SELECT ... FOR UPDATE SKIP LOCKED` separado (como no
módulo) e processe na aplicação.

Pela ordem de `created_at`, os pendentes mais antigos são 646, 648, 694, 696, 715 e 721. A travou os 3
primeiros; B pulou esses e pegou os 3 seguintes.

```sql
ROLLBACK;   -- nas duas sessões
```
