# 08 — DROP e TRUNCATE

Apaga objetos e esvazia tabelas, respeitando (ou não) as dependências entre eles.

| Comando | Apaga | Estrutura continua? |
|---|---|---|
| `DROP TABLE` | a tabela inteira | não |
| `TRUNCATE` | todas as linhas, de uma vez | sim |
| `DELETE` | as linhas do `WHERE`, uma a uma (pasta DML) | sim |

> Os resultados abaixo são com o [dados.json](../dados.json) carregado.

---

## RESTRICT (o padrão): o Postgres protege as dependências

Cada comando abaixo falha e não apaga nada; rode um por vez.

```sql
DROP TABLE clientes;   -- pedidos e a view v_pedidos_resumo dependem dela
```

Resultado:

```text
ERROR:  cannot drop table clientes because other objects depend on it
DETAIL:  constraint fk_pedidos_cliente on table pedidos depends on table clientes
view v_pedidos_resumo depends on table clientes
HINT:  Use DROP ... CASCADE to drop the dependent objects too.
```

```sql
DROP TYPE status_pedido;   -- a coluna pedidos.status usa o tipo
```

Resultado:

```text
ERROR:  cannot drop type status_pedido because other objects depend on it
DETAIL:  column status of table pedidos depends on type status_pedido
view v_pedidos_resumo depends on column status of table pedidos
materialized view mv_vendas_mensais depends on type status_pedido
HINT:  Use DROP ... CASCADE to drop the dependent objects too.
```

```sql
TRUNCATE pedidos;   -- itens_pedido e pagamentos apontam para pedidos
```

Resultado:

```text
ERROR:  cannot truncate a table referenced in a foreign key constraint
DETAIL:  Table "itens_pedido" references "pedidos".
HINT:  Truncate table "itens_pedido" at the same time, or use TRUNCATE ... CASCADE.
```

---

## Quem depende de quem

Antes de um `DROP ... CASCADE`, veja o que ele levaria junto.

```sql
-- FKs que apontam para pedidos
SELECT conrelid::regclass AS tabela_filha, conname AS fk
FROM pg_constraint
WHERE confrelid = 'pedidos'::regclass;

-- views que usam a tabela clientes
SELECT DISTINCT view_name
FROM information_schema.view_table_usage
WHERE table_schema = 'loja' AND table_name = 'clientes';
```

Resultado:

```text
 tabela_filha |          fk          
--------------+----------------------
 itens_pedido | fk_itens_pedido
 pagamentos   | fk_pagamentos_pedido
(2 rows)

    view_name     
------------------
 v_pedidos_resumo
(1 row)
```

---

## CASCADE: apaga junto o que depende

Tudo dentro de `BEGIN ... ROLLBACK` para o banco voltar ao normal no fim. Rode os blocos em ordem, na mesma sessão.

```sql
BEGIN;

DROP TABLE clientes CASCADE;   -- leva a FK de pedidos e a view (os pedidos ficam)
```

Resultado:

```text
NOTICE:  drop cascades to 2 other objects
DETAIL:  drop cascades to constraint fk_pedidos_cliente on table pedidos
drop cascades to view v_pedidos_resumo
```

```sql
TRUNCATE pedidos CASCADE;      -- esvazia pedidos, itens_pedido e pagamentos

SELECT (SELECT count(*) FROM pedidos)      AS pedidos,
       (SELECT count(*) FROM itens_pedido) AS itens,
       (SELECT count(*) FROM pagamentos)   AS pagamentos,
       (SELECT count(*) FROM produtos)     AS produtos;
```

Resultado:

```text
NOTICE:  truncate cascades to table "itens_pedido"
NOTICE:  truncate cascades to table "pagamentos"
 pedidos | itens | pagamentos | produtos 
---------+-------+------------+----------
       0 |     0 |          0 |        6
(1 row)
```

---

## TRUNCATE ... RESTART IDENTITY

Esvazia e também zera o contador do `IDENTITY`: o próximo `id` volta a ser 1.

```sql
TRUNCATE produtos RESTART IDENTITY CASCADE;

INSERT INTO produtos (nome, preco) VALUES ('Cabo HDMI', 30) RETURNING id;
```

Resultado:

```text
NOTICE:  truncate cascades to table "itens_pedido"
 id 
----
  1
(1 row)
```

---

## DROP de cada tipo de objeto

```sql
DROP VIEW v_produtos_disponiveis;
DROP MATERIALIZED VIEW mv_vendas_mensais;
DROP INDEX ix_produtos_tags;
DROP TABLE IF EXISTS tabela_que_nao_existe;    -- só avisa
DROP TABLE pagamentos, itens_pedido;            -- várias de uma vez
```

Resultado:

```text
NOTICE:  table "tabela_que_nao_existe" does not exist, skipping
```

---

## Apagar o schema inteiro

```sql
DROP SCHEMA loja CASCADE;

SELECT count(*) AS tabelas FROM pg_tables WHERE schemaname = 'loja';
```

Resultado:

```text
NOTICE:  drop cascades to 6 other objects
DETAIL:  drop cascades to type status_pedido
drop cascades to table categorias
drop cascades to table produtos
drop cascades to table funcionarios
drop cascades to table pedidos
drop cascades to view v_categorias_caminho
 tabelas 
---------
       0
(1 row)
```

---

## Desfazer tudo

```sql
ROLLBACK;

SELECT count(*) AS tabelas FROM pg_tables WHERE schemaname = 'loja';
SELECT count(*) AS clientes FROM clientes;
```

Resultado:

```text
 tabelas 
---------
       7
(1 row)

 clientes 
----------
        5
(1 row)
```

O schema, as tabelas e os dados voltaram: DROP e TRUNCATE dentro de uma transação podem ser desfeitos.
