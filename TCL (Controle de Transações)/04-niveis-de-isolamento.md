# 04 — Níveis de isolamento

O isolamento define o que uma transação enxerga das alterações feitas **por outras transações ao mesmo tempo**.

**Como rodar:** abra **dois terminais** do psql no banco `loja`. Cada bloco começa com `-- Sessão A` ou `-- Sessão B`: rode no terminal indicado, na ordem do arquivo. No fim, os dados voltam a ser os do `dados.json`.

---

## Os níveis

| Nível | Cada comando enxerga | Se outra transação alterou a mesma linha |
|---|---|---|
| `READ COMMITTED` (padrão) | o que estava gravado no início **do comando** | espera e usa o valor novo |
| `REPEATABLE READ` | o que estava gravado no início **da transação** (1º comando) | erro de serialização |
| `SERIALIZABLE` | igual ao `REPEATABLE READ` | erro de serialização, e também quando o resultado não bate com nenhuma ordem em fila |

`READ UNCOMMITTED` existe na sintaxe, mas no PostgreSQL funciona como `READ COMMITTED`: ninguém nunca lê dado não gravado ("dirty read").

```sql
-- Sessão A
SHOW transaction_isolation;
```

Resultado:

```text
 transaction_isolation 
-----------------------
 read committed
(1 row)
```

---

## READ COMMITTED: a mesma leitura muda no meio da transação

```sql
-- Sessão A
BEGIN;
SELECT estoque FROM produtos WHERE id = 1;   -- Notebook
```

Resultado:

```text
 estoque 
---------
       5
(1 row)
```

A sessão B vende um Notebook (sem `BEGIN`: grava na hora).

```sql
-- Sessão B
UPDATE produtos SET estoque = estoque - 1 WHERE id = 1;
```

```sql
-- Sessão A
SELECT estoque FROM produtos WHERE id = 1;   -- mesma consulta, outro resultado
COMMIT;
```

Resultado:

```text
 estoque 
---------
       4
(1 row)
```

Num relatório com várias consultas, os totais podem não bater entre si, porque cada uma viu um momento diferente.

---

## REPEATABLE READ: uma foto fixa

```sql
-- Sessão A
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT estoque FROM produtos WHERE id = 1;
```

Resultado:

```text
 estoque 
---------
       4
(1 row)
```

A foto é tirada no **primeiro comando** da transação, não no `BEGIN`.

```sql
-- Sessão B
UPDATE produtos SET estoque = estoque - 1 WHERE id = 1;
SELECT estoque FROM produtos WHERE id = 1;
```

Resultado:

```text
 estoque 
---------
       3
(1 row)
```

```sql
-- Sessão A
SELECT estoque FROM produtos WHERE id = 1;   -- continua vendo 4
```

Resultado:

```text
 estoque 
---------
       4
(1 row)
```

Ler a foto antiga é permitido. Alterar uma linha que mudou depois da foto, não:

```sql
-- Sessão A
UPDATE produtos SET estoque = estoque - 1 WHERE id = 1;
```

Resultado:

```text
ERROR:  could not serialize access due to concurrent update
```

```sql
-- Sessão A
ROLLBACK;
```

A aplicação deve repetir a transação inteira desde o `BEGIN`. Na segunda tentativa, a foto já inclui a venda da sessão B.

---

## Atualização perdida (lost update)

A aplicação lê o estoque, faz a conta e grava o resultado. Duas vendas ao mesmo tempo:

```sql
-- Sessão A
BEGIN;
SELECT estoque FROM produtos WHERE id = 2;   -- Mouse: 30, a aplicação calcula 29
```

Resultado:

```text
 estoque 
---------
      30
(1 row)
```

```sql
-- Sessão B
BEGIN;
SELECT estoque FROM produtos WHERE id = 2;   -- também lê 30, calcula 29
```

Resultado:

```text
 estoque 
---------
      30
(1 row)
```

```sql
-- Sessão A
UPDATE produtos SET estoque = 29 WHERE id = 2;
COMMIT;
```

```sql
-- Sessão B
UPDATE produtos SET estoque = 29 WHERE id = 2;
COMMIT;
SELECT estoque FROM produtos WHERE id = 2;
```

Resultado:

```text
 estoque 
---------
      29
(1 row)
```

Dois Mouses vendidos, um só saiu do estoque. Três formas de evitar:

| Solução | Como |
|---|---|
| conta no próprio `UPDATE` | `SET estoque = estoque - 1` (o `READ COMMITTED` relê a linha) |
| travar ao ler | `SELECT ... FOR UPDATE` (arquivo 05) |
| `REPEATABLE READ` | a segunda transação recebe erro e repete |

A mesma corrida com `REPEATABLE READ`:

```sql
-- Sessão A
UPDATE produtos SET estoque = 30 WHERE id = 2;   -- volta ao valor original

BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT estoque FROM produtos WHERE id = 2;
```

Resultado:

```text
 estoque 
---------
      30
(1 row)
```

```sql
-- Sessão B
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT estoque FROM produtos WHERE id = 2;
```

Resultado:

```text
 estoque 
---------
      30
(1 row)
```

```sql
-- Sessão A
UPDATE produtos SET estoque = 29 WHERE id = 2;
COMMIT;
```

```sql
-- Sessão B
UPDATE produtos SET estoque = 29 WHERE id = 2;
```

Resultado:

```text
ERROR:  could not serialize access due to concurrent update
```

```sql
-- Sessão B
ROLLBACK;
```

---

## SERIALIZABLE: regras que envolvem várias linhas

Regra da loja: **pelo menos um periférico precisa continuar ativo**. Hoje há dois (Mouse e Teclado). Cada sessão confere a regra e desativa um produto diferente.

Com `REPEATABLE READ`, as duas passam:

```sql
-- Sessão A
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT count(*) AS perifericos_ativos FROM produtos WHERE categoria_id = 3 AND ativo;
```

Resultado:

```text
 perifericos_ativos 
--------------------
                  2
(1 row)
```

```sql
-- Sessão B
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT count(*) AS perifericos_ativos FROM produtos WHERE categoria_id = 3 AND ativo;
```

Resultado:

```text
 perifericos_ativos 
--------------------
                  2
(1 row)
```

As duas viram 2, então cada uma acha que pode desativar um:

```sql
-- Sessão A
UPDATE produtos SET ativo = false WHERE id = 2;   -- Mouse
COMMIT;
```

```sql
-- Sessão B
UPDATE produtos SET ativo = false WHERE id = 3;   -- Teclado
COMMIT;
SELECT count(*) AS perifericos_ativos FROM produtos WHERE categoria_id = 3 AND ativo;
```

Resultado:

```text
 perifericos_ativos 
--------------------
                  0
(1 row)
```

Nenhuma linha foi alterada pelas duas, então não houve conflito, mas a regra quebrou. Isso se chama **write skew**. Voltando ao normal e repetindo com `SERIALIZABLE`:

```sql
-- Sessão A
UPDATE produtos SET ativo = true WHERE id IN (2, 3);

BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT count(*) AS perifericos_ativos FROM produtos WHERE categoria_id = 3 AND ativo;
```

Resultado:

```text
 perifericos_ativos 
--------------------
                  2
(1 row)
```

```sql
-- Sessão B
BEGIN ISOLATION LEVEL SERIALIZABLE;
SELECT count(*) AS perifericos_ativos FROM produtos WHERE categoria_id = 3 AND ativo;
```

Resultado:

```text
 perifericos_ativos 
--------------------
                  2
(1 row)
```

```sql
-- Sessão A
UPDATE produtos SET ativo = false WHERE id = 2;
COMMIT;
```

```sql
-- Sessão B
UPDATE produtos SET ativo = false WHERE id = 3;
COMMIT;
```

Resultado:

```text
ERROR:  could not serialize access due to read/write dependencies among transactions
DETAIL:  Reason code: Canceled on identification as a pivot, during write.
HINT:  The transaction might succeed if retried.
```

A sessão B é recusada. Repetindo a transação, ela vê só 1 periférico ativo e não desativa o Teclado.

`SERIALIZABLE` garante que o resultado é o mesmo de rodar as transações uma depois da outra. O preço: a aplicação **precisa** repetir as transações que falharem com erro de serialização (código `40001`).

---

## Definir o nível

```sql
-- Sessão A
BEGIN;
SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;      -- antes do primeiro comando
SHOW transaction_isolation;
COMMIT;

SET default_transaction_isolation = 'repeatable read';   -- para a sessão
BEGIN;
SHOW transaction_isolation;
COMMIT;
RESET default_transaction_isolation;
```

Resultado:

```text
 transaction_isolation 
-----------------------
 serializable
(1 row)

 transaction_isolation 
-----------------------
 repeatable read
(1 row)
```

Também dá para definir por banco (`ALTER DATABASE loja SET default_transaction_isolation = ...`) ou por usuário (`ALTER ROLE ...`).

---

## Limpar

```sql
-- Sessão A
UPDATE produtos SET estoque = 5, ativo = true WHERE id = 1;
UPDATE produtos SET estoque = 30, ativo = true WHERE id = 2;
UPDATE produtos SET ativo = true WHERE id = 3;

SELECT id, nome, estoque, ativo FROM produtos WHERE id IN (1, 2, 3) ORDER BY id;
```

Resultado:

```text
 id |   nome   | estoque | ativo 
----+----------+---------+-------
  1 | Notebook |       5 | t
  2 | Mouse    |      30 | t
  3 | Teclado  |       0 | t
(3 rows)
```
