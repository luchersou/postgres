# 01 — BEGIN, COMMIT e ROLLBACK

Uma transação junta vários comandos num bloco que é gravado **inteiro** (`COMMIT`) ou **descartado inteiro** (`ROLLBACK`). Ninguém vê o meio do caminho.

Rode os blocos em ordem, na mesma sessão. No fim do arquivo os dados voltam a ser os do `dados.json`.

---

## Autocommit: cada comando é uma transação

Sem `BEGIN`, o psql grava cada comando assim que ele termina. Não tem como voltar atrás:

```sql
UPDATE produtos SET preco = 130.00 WHERE id = 2;
ROLLBACK;   -- não há transação aberta: não desfaz nada
SELECT id, nome, preco FROM produtos WHERE id = 2;
```

Resultado:

```text
WARNING:  there is no transaction in progress
 id | nome  | preco  
----+-------+--------
  2 | Mouse | 130.00
(1 row)
```

```sql
UPDATE produtos SET preco = 120.00 WHERE id = 2;   -- desfazendo à mão
```

---

## ROLLBACK: descartar tudo

```sql
BEGIN;

UPDATE produtos SET preco = preco * 2;                -- todos os produtos!
DELETE FROM pagamentos WHERE pedido_id = 3;

SELECT id, nome, preco FROM produtos ORDER BY id LIMIT 3;
SELECT count(*) AS pagamentos FROM pagamentos;
```

Resultado:

```text
 id |   nome   |  preco  
----+----------+---------
  1 | Notebook | 9000.00
  2 | Mouse    |  240.00
  3 | Teclado  |  500.00
(3 rows)

 pagamentos 
------------
          2
(1 row)
```

Dentro da transação as mudanças já aparecem. Agora desistimos:

```sql
ROLLBACK;

SELECT id, nome, preco FROM produtos ORDER BY id LIMIT 3;
SELECT count(*) AS pagamentos FROM pagamentos;
```

Resultado:

```text
 id |   nome   |  preco  
----+----------+---------
  1 | Notebook | 4500.00
  2 | Mouse    |  120.00
  3 | Teclado  |  250.00
(3 rows)

 pagamentos 
------------
          3
(1 row)
```

---

## COMMIT: gravar tudo

O pedido 4 foi pago: o status muda e o pagamento é registrado juntos.

```sql
BEGIN;

UPDATE pedidos SET status = 'pago' WHERE id = 4;
INSERT INTO pagamentos (pedido_id, metodo, valor, data)
VALUES (4, 'pix', 4500.00, DATE '2026-12-19');

COMMIT;

SELECT p.id, p.status, pg.metodo, pg.valor
FROM pedidos p
LEFT JOIN pagamentos pg ON pg.pedido_id = p.id
WHERE p.id = 4;
```

Resultado:

```text
 id | status | metodo |  valor  
----+--------+--------+---------
  4 | pago   | pix    | 4500.00
(1 row)
```

Desfazendo (depois do `COMMIT`, só com outro comando):

```sql
BEGIN;
DELETE FROM pagamentos WHERE pedido_id = 4;
UPDATE pedidos SET status = 'pendente' WHERE id = 4;
COMMIT;
```

---

## Sinônimos

| Comando | Equivale a |
|---|---|
| `START TRANSACTION` | `BEGIN` |
| `BEGIN WORK` / `BEGIN TRANSACTION` | `BEGIN` |
| `END` / `COMMIT WORK` | `COMMIT` |
| `ABORT` / `ROLLBACK WORK` | `ROLLBACK` |

```sql
START TRANSACTION;
SELECT count(*) AS clientes FROM clientes;
END;
```

Resultado:

```text
 clientes 
----------
        5
(1 row)
```

---

## Comandos fora de hora

`COMMIT` ou `ROLLBACK` sem transação aberta só geram um aviso. `BEGIN` dentro de uma transação também, e **não** abre uma segunda.

```sql
COMMIT;
BEGIN;
BEGIN;
ROLLBACK;
```

Resultado:

```text
WARNING:  there is no transaction in progress
WARNING:  there is already a transaction in progress
```

---

## Identificar a transação

Toda transação que altera dados recebe um número. Dentro da mesma transação, ele não muda, e `now()` também não: é a hora do **início** da transação.

```sql
BEGIN;
SELECT pg_current_xact_id_if_assigned() AS antes_de_alterar;   -- leitura ainda não ganhou número
UPDATE clientes SET telefone = telefone WHERE id = 1;
SELECT pg_current_xact_id_if_assigned() AS depois_de_alterar,
       pg_current_xact_id()             AS de_novo;
SELECT pg_sleep(0.5);
SELECT now() = transaction_timestamp()            AS now_e_o_inicio,
       clock_timestamp() - now() > '0.5 s'        AS relogio_andou;
ROLLBACK;
```

Resultado:

```text
 antes_de_alterar 
------------------
                 
(1 row)

 depois_de_alterar | de_novo 
-------------------+---------
               763 |     763
(1 row)

 pg_sleep 
----------
 
(1 row)

 now_e_o_inicio | relogio_andou 
----------------+---------------
 t              | t
(1 row)
```

| Função | Valor |
|---|---|
| `now()`, `transaction_timestamp()`, `current_timestamp` | início da transação |
| `statement_timestamp()` | início do comando atual |
| `clock_timestamp()` | hora real, muda a cada chamada |

---

## DDL também entra na transação

No PostgreSQL, `CREATE`, `ALTER` e `DROP` obedecem ao `ROLLBACK`. Dá para testar uma mudança de estrutura e desistir:

```sql
BEGIN;

ALTER TABLE clientes ADD COLUMN pontos integer NOT NULL DEFAULT 0;
DROP VIEW v_produtos_disponiveis;
CREATE TABLE cupons (codigo text PRIMARY KEY);

SELECT column_name FROM information_schema.columns
WHERE table_name = 'clientes' AND column_name = 'pontos';

ROLLBACK;

SELECT column_name FROM information_schema.columns
WHERE table_name = 'clientes' AND column_name = 'pontos';
SELECT to_regclass('v_produtos_disponiveis') AS view, to_regclass('cupons') AS tabela;
```

Resultado:

```text
 column_name 
-------------
 pontos
(1 row)

 column_name 
-------------
(0 rows)

          view          | tabela 
------------------------+--------
 v_produtos_disponiveis | 
(1 row)
```

Exceções: `CREATE DATABASE`, `DROP DATABASE`, `VACUUM`, `CREATE INDEX CONCURRENTLY` e `ALTER SYSTEM` não podem rodar dentro de uma transação.

```sql
BEGIN;
VACUUM produtos;
ROLLBACK;
```

Resultado:

```text
ERROR:  VACUUM cannot run inside a transaction block
```

---

## O ROLLBACK não devolve ids

O contador do `IDENTITY` (uma sequence) não volta atrás. Dois INSERTs desfeitos gastam dois ids:

```sql
BEGIN;
INSERT INTO categorias (nome) VALUES ('Games') RETURNING id;
ROLLBACK;

BEGIN;
INSERT INTO categorias (nome) VALUES ('Games') RETURNING id;
ROLLBACK;

SELECT max(id) AS maior_id_na_tabela FROM categorias;
```

Resultado:

```text
 id 
----
  5
(1 row)

 id 
----
  6
(1 row)

 maior_id_na_tabela 
--------------------
                  4
(1 row)
```

Buracos na numeração são normais e esperados. Nunca use o id para contar registros nem para gerar número de nota fiscal sem buracos.
