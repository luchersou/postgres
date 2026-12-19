# 05 — Agregação: GROUP BY e HAVING

Resume várias linhas em uma: contagem, soma, média, mínimo, máximo.

---

## Funções de agregação na tabela toda

```sql
SELECT count(*)              AS produtos,
       count(DISTINCT categoria_id) AS categorias_usadas,
       sum(estoque)          AS unidades,
       round(avg(preco), 2)  AS preco_medio,
       min(preco)            AS mais_barato,
       max(preco)            AS mais_caro
FROM produtos;
```

Resultado:

```text
 produtos | categorias_usadas | unidades | preco_medio | mais_barato | mais_caro 
----------+-------------------+----------+-------------+-------------+-----------
        6 |                 4 |       68 |     1076.67 |       90.00 |   4500.00
(1 row)
```

`count(*)` conta linhas; `count(coluna)` ignora os `NULL`:

```sql
SELECT count(*) AS clientes, count(telefone) AS com_telefone
FROM clientes;
```

Resultado:

```text
 clientes | com_telefone 
----------+--------------
        5 |            3
(1 row)
```

---

## GROUP BY: um resultado por grupo

Quantos clientes por estado?

```sql
SELECT estado, count(*) AS clientes
FROM clientes
GROUP BY estado
ORDER BY clientes DESC, estado;
```

Resultado:

```text
 estado | clientes 
--------+----------
 PR     |        2
 PE     |        1
 RS     |        1
 SP     |        1
(4 rows)
```

Quanto cada pedido vale?

```sql
SELECT pedido_id,
       count(*)                       AS itens,
       sum(quantidade)                AS unidades,
       sum(quantidade * preco_unitario) AS total
FROM itens_pedido
GROUP BY pedido_id
ORDER BY pedido_id;
```

Resultado:

```text
 pedido_id | itens | unidades |  total  
-----------+-------+----------+---------
         1 |     2 |        2 | 4620.00
         2 |     1 |        2 | 2400.00
         3 |     2 |        3 |  300.00
         4 |     1 |        1 | 4500.00
         5 |     1 |        1 |  250.00
(5 rows)
```

Toda coluna do `SELECT` precisa estar no `GROUP BY` ou dentro de uma função de agregação:

```sql
SELECT estado, nome, count(*) FROM clientes GROUP BY estado;   -- falha
```

Resultado:

```text
ERROR:  column "clientes.nome" must appear in the GROUP BY clause or be used in an aggregate function
LINE 1: SELECT estado, nome, count(*) FROM clientes GROUP BY estado;
                       ^
```

---

## Agrupar por expressão

Pedidos por mês:

```sql
SELECT date_trunc('month', data)::date AS mes,
       count(*)                        AS pedidos
FROM pedidos
GROUP BY 1                -- 1 = a primeira coluna do SELECT
ORDER BY 1;
```

Resultado:

```text
    mes     | pedidos 
------------+---------
 2026-09-01 |       1
 2026-10-01 |       1
 2026-11-01 |       2
 2026-12-01 |       1
(4 rows)
```

---

## HAVING: filtro depois de agrupar

`WHERE` filtra linhas **antes** de agrupar; `HAVING` filtra **grupos** depois.

Clientes com mais de um pedido:

```sql
SELECT cliente_id, count(*) AS pedidos
FROM pedidos
GROUP BY cliente_id
HAVING count(*) > 1;
```

Resultado:

```text
 cliente_id | pedidos 
------------+---------
          1 |       2
(1 row)
```

Pedidos não cancelados com total acima de R$ 1.000:

```sql
SELECT p.id, sum(i.quantidade * i.preco_unitario) AS total
FROM pedidos p
JOIN itens_pedido i ON i.pedido_id = p.id
WHERE p.status <> 'cancelado'                       -- antes de agrupar
GROUP BY p.id
HAVING sum(i.quantidade * i.preco_unitario) > 1000  -- depois de agrupar
ORDER BY total DESC;
```

Resultado:

```text
 id |  total  
----+---------
  1 | 4620.00
  4 | 4500.00
  2 | 2400.00
(3 rows)
```

---

## FILTER: várias contagens numa linha

Quantos pedidos em cada situação, numa linha só:

```sql
SELECT count(*)                                         AS total,
       count(*) FILTER (WHERE status = 'entregue')      AS entregues,
       count(*) FILTER (WHERE status IN ('pago', 'enviado')) AS em_andamento,
       count(*) FILTER (WHERE status = 'cancelado')     AS cancelados
FROM pedidos;
```

Resultado:

```text
 total | entregues | em_andamento | cancelados 
-------+-----------+--------------+------------
     5 |         1 |            2 |          1
(1 row)
```

Vendas de cada vendedor, separadas por status:

```sql
SELECT vendedor_id,
       count(*) FILTER (WHERE status <> 'cancelado') AS validos,
       count(*) FILTER (WHERE status = 'cancelado')  AS cancelados
FROM pedidos
GROUP BY vendedor_id
ORDER BY vendedor_id;
```

Resultado:

```text
 vendedor_id | validos | cancelados 
-------------+---------+------------
           2 |       2 |          1
           3 |       2 |          0
(2 rows)
```

---

## Juntar valores: string_agg e array_agg

Os clientes de cada cidade, numa linha:

```sql
SELECT cidade,
       string_agg(nome, ', ' ORDER BY nome) AS clientes,
       array_agg(id ORDER BY id)            AS ids
FROM clientes
GROUP BY cidade
ORDER BY cidade;
```

Resultado:

```text
    cidade    |         clientes         |  ids  
--------------+--------------------------+-------
 Curitiba     | Ana Souza, Júlia Martins | {1,3}
 Porto Alegre | Marcos Alves             | {4}
 Recife       | Paula Rocha              | {5}
 São Paulo    | Caio Lima                | {2}
(4 rows)
```

Todas as tags usadas na loja, sem repetição (`unnest` transforma o array em linhas):

```sql
SELECT array_agg(DISTINCT tag ORDER BY tag) AS todas_as_tags
FROM produtos, unnest(tags) AS tag;
```

Resultado:

```text
                    todas_as_tags                    
-----------------------------------------------------
 {banco-de-dados,mecanico,portatil,sem-fio,trabalho}
(1 row)
```

---

## Agregações estatísticas e booleanas

```sql
SELECT round(stddev(salario), 2)                                AS desvio_padrao,
       percentile_cont(0.5) WITHIN GROUP (ORDER BY salario)     AS mediana,
       mode() WITHIN GROUP (ORDER BY cargo)                     AS cargo_mais_comum,
       bool_and(salario > 2500)                                 AS todos_acima_de_2500,
       bool_or(gerente_id IS NULL)                              AS alguem_sem_gerente
FROM funcionarios;
```

Resultado:

```text
 desvio_padrao | mediana | cargo_mais_comum | todos_acima_de_2500 | alguem_sem_gerente 
---------------+---------+------------------+---------------------+--------------------
       2930.73 |    3350 | Vendedor         | t                   | t
(1 row)
```

---

## Subtotais: ROLLUP e GROUPING SETS

Faturamento por estado e cidade, com subtotal por estado e total geral (`ROLLUP`):

```sql
SELECT c.estado,
       c.cidade,
       sum(i.quantidade * i.preco_unitario) AS vendido
FROM pedidos p
JOIN clientes c     ON c.id = p.cliente_id
JOIN itens_pedido i ON i.pedido_id = p.id
WHERE p.status <> 'cancelado'
GROUP BY ROLLUP (c.estado, c.cidade)
ORDER BY c.estado NULLS LAST, c.cidade NULLS LAST;
```

Resultado:

```text
 estado |  cidade   | vendido  
--------+-----------+----------
 PR     | Curitiba  | 11520.00
 PR     |           | 11520.00
 SP     | São Paulo |   300.00
 SP     |           |   300.00
        |           | 11820.00
(5 rows)
```

As linhas com `NULL` são os subtotais. `GROUPING SETS` escolhe exatamente quais agrupamentos calcular:

```sql
SELECT status,
       vendedor_id,
       count(*) AS pedidos
FROM pedidos
GROUP BY GROUPING SETS ((status), (vendedor_id), ())
ORDER BY status NULLS LAST, vendedor_id NULLS LAST;
```

Resultado:

```text
  status   | vendedor_id | pedidos 
-----------+-------------+---------
 pendente  |             |       1
 pago      |             |       1
 enviado   |             |       1
 entregue  |             |       1
 cancelado |             |       1
           |           2 |       3
           |           3 |       2
           |             |       5
(8 rows)
```
