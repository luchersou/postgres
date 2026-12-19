# 06 — Índices

Cria os índices que as consultas da loja vão usar.
Índice é uma estrutura extra que acelera buscas; o custo é espaço e escrita um pouco mais lenta.

---

## O que já existe

`PRIMARY KEY` e `UNIQUE` criam índice sozinhos. `FOREIGN KEY` **não** cria.

```sql
SELECT tablename, indexname
FROM pg_indexes
WHERE schemaname = 'loja'
ORDER BY tablename, indexname;
```

Resultado:

```text
  tablename   |      indexname       
--------------+----------------------
 categorias   | categorias_pkey
 categorias   | uq_categorias_nome
 clientes     | clientes_pkey
 clientes     | uq_clientes_cpf
 clientes     | uq_clientes_email
 funcionarios | funcionarios_pkey
 itens_pedido | itens_pedido_pkey
 pagamentos   | pagamentos_pkey
 pagamentos   | uq_pagamentos_pedido
 pedidos      | pedidos_pkey
 produtos     | produtos_pkey
(11 rows)
```

---

## B-tree (o padrão): nas FKs

Acelera JOINs e o `ON DELETE` das FKs.

```sql
CREATE INDEX ix_categorias_pai      ON categorias (categoria_pai_id);
CREATE INDEX ix_produtos_categoria  ON produtos (categoria_id);
CREATE INDEX ix_funcionarios_gerente ON funcionarios (gerente_id);
CREATE INDEX ix_pedidos_cliente     ON pedidos (cliente_id);
CREATE INDEX ix_pedidos_vendedor    ON pedidos (vendedor_id);
CREATE INDEX ix_itens_produto       ON itens_pedido (produto_id);
-- itens_pedido.pedido_id não precisa: é a 1ª coluna da PK (pedido_id, produto_id)
```

---

## Composto

Serve para filtros por `status` e por `status` + `data`; não serve para filtrar só por `data`.

```sql
CREATE INDEX ix_pedidos_status_data ON pedidos (status, data);
```

---

## De expressão

Indexa o resultado de uma função. Como é `UNIQUE`, também impede `ana@email.com` e `ANA@email.com` ao mesmo tempo.

```sql
CREATE UNIQUE INDEX ux_clientes_email_lower ON clientes (lower(email));
```

---

## Parcial

Indexa só parte das linhas: aqui, só os produtos à venda.

```sql
CREATE INDEX ix_produtos_ativos_nome ON produtos (nome) WHERE ativo;
```

---

## GIN: para o array `tags`

B-tree não busca "dentro" de um array; GIN sim.

```sql
CREATE INDEX ix_produtos_tags ON produtos USING gin (tags);
```

---

## Conferir se o índice é usado

`EXPLAIN` mostra o plano da consulta. Com as tabelas vazias o Postgres prefere ler a tabela inteira, então desligamos isso só para ver o índice em ação.

```sql
SET enable_seqscan = off;

EXPLAIN (COSTS OFF) SELECT * FROM produtos WHERE tags @> ARRAY['trabalho'];
EXPLAIN (COSTS OFF) SELECT * FROM clientes WHERE lower(email) = 'ana@email.com';
EXPLAIN (COSTS OFF) SELECT * FROM produtos WHERE ativo AND nome = 'Mouse';

RESET enable_seqscan;
```

Resultado:

```text
                     QUERY PLAN                     
----------------------------------------------------
 Bitmap Heap Scan on produtos
   Recheck Cond: (tags @> '{trabalho}'::text[])
   ->  Bitmap Index Scan on ix_produtos_tags
         Index Cond: (tags @> '{trabalho}'::text[])
(4 rows)

                          QUERY PLAN                          
--------------------------------------------------------------
 Index Scan using ux_clientes_email_lower on clientes
   Index Cond: (lower((email)::text) = 'ana@email.com'::text)
(2 rows)

                      QUERY PLAN                      
------------------------------------------------------
 Index Scan using ix_produtos_ativos_nome on produtos
   Index Cond: ((nome)::text = 'Mouse'::text)
(2 rows)
```

---

## Manutenção

```sql
ALTER INDEX ix_produtos_tags RENAME TO ix_produtos_tags_gin;
ALTER INDEX ix_produtos_tags_gin RENAME TO ix_produtos_tags;

REINDEX INDEX ix_produtos_tags;   -- reconstrói um índice
REINDEX TABLE produtos;           -- reconstrói todos os da tabela

CREATE INDEX ix_clientes_cidade ON clientes (cidade);
DROP INDEX ix_clientes_cidade;
DROP INDEX IF EXISTS ix_clientes_cidade;   -- só avisa
```

Resultado:

```text
NOTICE:  index "ix_clientes_cidade" does not exist, skipping
```

---

## CONCURRENTLY: sem travar a tabela

Em produção, `CREATE INDEX` comum bloqueia INSERT/UPDATE/DELETE enquanto roda. `CONCURRENTLY` não bloqueia, mas é mais lento e não pode rodar dentro de `BEGIN`.

```sql
CREATE INDEX CONCURRENTLY ix_clientes_estado ON clientes (estado);
DROP INDEX CONCURRENTLY ix_clientes_estado;
```
