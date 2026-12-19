# 07 — Opções da transação

Além do nível de isolamento, uma transação pode ser só de leitura, ter configurações próprias, limites de tempo e constraints conferidas só no `COMMIT`.

Rode os blocos em ordem, na mesma sessão. Os dados não mudam.

---

## READ ONLY

```sql
BEGIN READ ONLY;

SELECT count(*) AS pedidos FROM pedidos;
UPDATE pedidos SET status = 'pago' WHERE id = 4;
```

Resultado:

```text
 pedidos 
---------
       5
(1 row)

ERROR:  cannot execute UPDATE in a read-only transaction
```

```sql
ROLLBACK;
```

Útil em relatórios e em conexões de leitura: um erro de programação não altera dados. Vale também para a sessão toda:

```sql
SET default_transaction_read_only = on;
DELETE FROM pagamentos WHERE id = 3;
RESET default_transaction_read_only;
```

Resultado:

```text
ERROR:  cannot execute DELETE in a read-only transaction
```

As opções podem ser combinadas, no `BEGIN` ou em `SET TRANSACTION` (antes do primeiro comando):

```sql
BEGIN ISOLATION LEVEL REPEATABLE READ, READ ONLY;
SHOW transaction_isolation;
SHOW transaction_read_only;
COMMIT;
```

Resultado:

```text
 transaction_isolation 
-----------------------
 repeatable read
(1 row)

 transaction_read_only 
-----------------------
 on
(1 row)
```

---

## SERIALIZABLE READ ONLY DEFERRABLE

Para um relatório longo e consistente: a transação espera um momento seguro para começar e, a partir daí, **nunca** recebe erro de serialização nem atrapalha as outras.

```sql
BEGIN ISOLATION LEVEL SERIALIZABLE, READ ONLY, DEFERRABLE;

SELECT status, count(*) AS pedidos, sum(total) AS total
FROM v_pedidos_resumo
GROUP BY status
ORDER BY status;

COMMIT;
```

Resultado:

```text
  status   | pedidos |  total  
-----------+---------+---------
 pendente  |       1 | 4500.00
 pago      |       1 | 2400.00
 enviado   |       1 |  300.00
 entregue  |       1 | 4620.00
 cancelado |       1 |  250.00
(5 rows)
```

---

## SET LOCAL: configuração só dentro da transação

`SET` vale até o fim da sessão. `SET LOCAL` vale até o fim da transação:

```sql
BEGIN;
SET LOCAL search_path TO public;
SHOW search_path;
COMMIT;

SHOW search_path;
```

Resultado:

```text
 search_path 
-------------
 public
(1 row)

 search_path  
--------------
 loja, public
(1 row)
```

Um `SET` comum dentro de uma transação desfeita também é desfeito:

```sql
BEGIN;
SET work_mem = '64MB';
SHOW work_mem;
ROLLBACK;

SHOW work_mem;
```

Resultado:

```text
 work_mem 
----------
 64MB
(1 row)

 work_mem 
----------
 4MB
(1 row)
```

Variáveis próprias da aplicação seguem a mesma regra. `set_config(nome, valor, true)` é o `SET LOCAL` em forma de função (útil para o RLS do DCL):

```sql
BEGIN;
SELECT set_config('app.funcionario_id', '2', true);
SELECT current_setting('app.funcionario_id') AS dentro;
COMMIT;

SELECT current_setting('app.funcionario_id', true) AS depois;
```

Resultado:

```text
 set_config 
------------
 2
(1 row)

 dentro 
--------
 2
(1 row)

 depois 
--------
 
(1 row)
```

Depois do `COMMIT` a variável fica vazia. Em pool de conexões, `SET LOCAL` evita que um valor vaze para o próximo usuário da mesma conexão.

---

## Limites de tempo

| Parâmetro | Cancela |
|---|---|
| `statement_timeout` | o **comando** que passar do limite |
| `lock_timeout` | o comando que esperar um lock por mais tempo (arquivo 06) |
| `transaction_timeout` (PG17+) | a **sessão**, se a transação passar do limite |
| `idle_in_transaction_session_timeout` | a **sessão**, se a transação ficar parada (aberta, sem comandos) |

```sql
BEGIN;
SET LOCAL statement_timeout = '1s';
SELECT pg_sleep(2);
ROLLBACK;
```

Resultado:

```text
ERROR:  canceling statement due to statement timeout
```

O comando cancelado aborta a transação, como qualquer erro.

---

## Constraints conferidas no COMMIT (DEFERRABLE)

Normalmente cada constraint é conferida na hora, linha a linha. Uma constraint `DEFERRABLE` pode ser adiada para o `COMMIT`: no meio da transação os dados podem ficar inconsistentes, desde que estejam certos no final.

A FK de `itens_pedido` para `pedidos` não foi criada como `DEFERRABLE`. Inserir o item antes do pedido falha na hora:

```sql
BEGIN;
INSERT INTO itens_pedido VALUES (99, 2, 1, 120.00);
ROLLBACK;
```

Resultado:

```text
ERROR:  insert or update on table "itens_pedido" violates foreign key constraint "fk_itens_pedido"
DETAIL:  Key (pedido_id)=(99) is not present in table "pedidos".
```

Tornando a FK adiável (dentro da transação, para o teste não alterar o schema):

```sql
BEGIN;

ALTER TABLE itens_pedido ALTER CONSTRAINT fk_itens_pedido DEFERRABLE INITIALLY IMMEDIATE;
SET CONSTRAINTS fk_itens_pedido DEFERRED;

INSERT INTO itens_pedido VALUES (99, 2, 1, 120.00);       -- pedido 99 ainda não existe: aceito
INSERT INTO pedidos (id, cliente_id, vendedor_id, data)
VALUES (99, 5, 2, DATE '2026-12-19');                     -- agora existe

SET CONSTRAINTS fk_itens_pedido IMMEDIATE;                -- confere agora, sem esperar o COMMIT
SELECT pedido_id, produto_id FROM itens_pedido WHERE pedido_id = 99;

ROLLBACK;
```

Resultado:

```text
 pedido_id | produto_id 
-----------+------------
        99 |          2
(1 row)
```

Se o pedido nunca for criado, o erro aparece só no `COMMIT`, e a transação inteira é desfeita:

```sql
BEGIN;

ALTER TABLE itens_pedido ALTER CONSTRAINT fk_itens_pedido DEFERRABLE INITIALLY DEFERRED;
INSERT INTO itens_pedido VALUES (99, 2, 1, 120.00);
SELECT 'insert aceito' AS ate_aqui;

COMMIT;
```

Resultado:

```text
   ate_aqui    
---------------
 insert aceito
(1 row)

ERROR:  insert or update on table "itens_pedido" violates foreign key constraint "fk_itens_pedido"
DETAIL:  Key (pedido_id)=(99) is not present in table "pedidos".
```

| Declaração | Comportamento |
|---|---|
| `NOT DEFERRABLE` (padrão) | confere a cada comando; não pode ser adiada |
| `DEFERRABLE INITIALLY IMMEDIATE` | confere a cada comando, mas `SET CONSTRAINTS ... DEFERRED` adia |
| `DEFERRABLE INITIALLY DEFERRED` | confere sempre no `COMMIT` |

`PRIMARY KEY`, `UNIQUE`, `FOREIGN KEY` e `EXCLUDE` podem ser `DEFERRABLE`; `CHECK` e `NOT NULL` são sempre imediatas.

```sql
SELECT conname, condeferrable, condeferred
FROM pg_constraint
WHERE conname = 'fk_itens_pedido';
```

Resultado:

```text
     conname     | condeferrable | condeferred 
-----------------+---------------+-------------
 fk_itens_pedido | f             | f
(1 row)
```

Os dois `ROLLBACK` desfizeram também o `ALTER TABLE`: a FK continua como era.

---

## Transação parada: idle in transaction

Uma transação aberta e esquecida segura locks e impede a limpeza de linhas antigas (`VACUUM`). O `idle_in_transaction_session_timeout` derruba a sessão que ficar parada:

```sql
SET idle_in_transaction_session_timeout = '1s';
BEGIN;
SELECT count(*) AS pedidos FROM pedidos;
```

Resultado:

```text
 pedidos 
---------
       5
(1 row)
```

```sql
-- espere 2 segundos
SELECT count(*) AS pedidos FROM pedidos;
```

Resultado:

```text
FATAL:  terminating connection due to idle-in-transaction timeout
server closed the connection unexpectedly
	This probably means the server terminated abnormally
	before or while processing the request.
connection to server was lost
```

A transação é desfeita e a conexão fechada. No psql interativo, ele tenta reconectar sozinho (`Attempting reset: Succeeded.`). Para o servidor inteiro, configure no `postgresql.conf` ou com `ALTER SYSTEM`, com um valor como `'10min'`.
