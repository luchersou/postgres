# 07 — Subqueries

Uma consulta dentro de outra. Pode devolver um valor, uma lista ou uma tabela inteira.

---

## Escalar: um único valor

Produtos mais caros que a média:

```sql
SELECT nome, preco
FROM produtos
WHERE preco > (SELECT avg(preco) FROM produtos)
ORDER BY preco DESC;
```

Resultado:

```text
   nome   |  preco  
----------+---------
 Notebook | 4500.00
 Monitor  | 1200.00
(2 rows)
```

No `SELECT`: cada produto comparado ao mais caro.

```sql
SELECT nome,
       preco,
       (SELECT max(preco) FROM produtos)                        AS mais_caro,
       round(preco * 100 / (SELECT max(preco) FROM produtos), 1) AS pct_do_mais_caro
FROM produtos
ORDER BY preco DESC;
```

Resultado:

```text
      nome      |  preco  | mais_caro | pct_do_mais_caro 
----------------+---------+-----------+------------------
 Notebook       | 4500.00 |   4500.00 |            100.0
 Monitor        | 1200.00 |   4500.00 |             26.7
 Fone de Ouvido |  300.00 |   4500.00 |              6.7
 Teclado        |  250.00 |   4500.00 |              5.6
 Mouse          |  120.00 |   4500.00 |              2.7
 SQL na Prática |   90.00 |   4500.00 |              2.0
(6 rows)
```

---

## IN: a subquery devolve uma lista

Clientes que já fizeram algum pedido pago, enviado ou entregue:

```sql
SELECT nome
FROM clientes
WHERE id IN (SELECT cliente_id
             FROM pedidos
             WHERE status IN ('pago', 'enviado', 'entregue'));
```

Resultado:

```text
   nome    
-----------
 Ana Souza
 Caio Lima
(2 rows)
```

---

## EXISTS e NOT EXISTS

`EXISTS` só pergunta "existe pelo menos uma linha?". Clientes que nunca compraram:

```sql
SELECT c.nome
FROM clientes c
WHERE NOT EXISTS (SELECT 1 FROM pedidos p WHERE p.cliente_id = c.id);
```

Resultado:

```text
    nome     
-------------
 Paula Rocha
(1 row)
```

Produtos que já foram vendidos:

```sql
SELECT pr.nome
FROM produtos pr
WHERE EXISTS (SELECT 1 FROM itens_pedido i WHERE i.produto_id = pr.id)
ORDER BY pr.nome;
```

Resultado:

```text
      nome      
----------------
 Monitor
 Mouse
 Notebook
 SQL na Prática
 Teclado
(5 rows)
```

---

## Armadilha: NOT IN com NULL

Se a lista da subquery tiver um `NULL`, `NOT IN` não devolve **nada**. Funcionários que não são gerentes de ninguém:

```sql
-- a lista de gerente_id contém NULL (a Carla não tem gerente)
SELECT nome FROM funcionarios
WHERE id NOT IN (SELECT gerente_id FROM funcionarios);
```

Resultado:

```text
 nome 
------
(0 rows)
```

```sql
-- com NOT EXISTS, o NULL não atrapalha
SELECT f.nome FROM funcionarios f
WHERE NOT EXISTS (SELECT 1 FROM funcionarios s WHERE s.gerente_id = f.id);
```

Resultado:

```text
    nome     
-------------
 Bruno Costa
 Diego Ramos
 Elisa Nunes
(3 rows)
```

Prefira `NOT EXISTS` a `NOT IN` com subquery.

---

## Correlacionada: roda uma vez para cada linha de fora

A subquery usa uma coluna da consulta de fora (`c.id`). Quanto cada cliente já gastou:

```sql
SELECT c.nome,
       (SELECT coalesce(sum(i.quantidade * i.preco_unitario), 0)
        FROM pedidos p
        JOIN itens_pedido i ON i.pedido_id = p.id
        WHERE p.cliente_id = c.id
          AND p.status <> 'cancelado') AS total_gasto
FROM clientes c
ORDER BY total_gasto DESC;
```

Resultado:

```text
     nome      | total_gasto 
---------------+-------------
 Ana Souza     |     7020.00
 Júlia Martins |     4500.00
 Caio Lima     |      300.00
 Marcos Alves  |           0
 Paula Rocha   |           0
(5 rows)
```

Produtos mais caros que a média **da própria categoria**:

```sql
SELECT pr.nome, pr.categoria_id, pr.preco
FROM produtos pr
WHERE pr.preco > (SELECT avg(x.preco)
                  FROM produtos x
                  WHERE x.categoria_id = pr.categoria_id);
```

Resultado:

```text
   nome   | categoria_id |  preco  
----------+--------------+---------
 Notebook |            2 | 4500.00
 Teclado  |            3 |  250.00
(2 rows)
```

---

## ANY e ALL

```sql
-- mais caro que TODOS os periféricos (categoria 3)
SELECT nome, preco FROM produtos
WHERE preco > ALL (SELECT preco FROM produtos WHERE categoria_id = 3);

-- igual ao preço de ALGUM item já vendido
SELECT nome, preco FROM produtos
WHERE preco = ANY (SELECT preco_unitario FROM itens_pedido);
```

Resultado:

```text
      nome      |  preco  
----------------+---------
 Notebook       | 4500.00
 Monitor        | 1200.00
 Fone de Ouvido |  300.00
(3 rows)

      nome      |  preco  
----------------+---------
 Notebook       | 4500.00
 Mouse          |  120.00
 Teclado        |  250.00
 Monitor        | 1200.00
 SQL na Prática |   90.00
(5 rows)
```

---

## No FROM: a subquery vira uma tabela

Média de total por pedido, a partir dos totais de cada pedido:

```sql
SELECT count(*)            AS pedidos,
       round(avg(total), 2) AS ticket_medio,
       max(total)           AS maior_pedido
FROM (
    SELECT pedido_id, sum(quantidade * preco_unitario) AS total
    FROM itens_pedido
    GROUP BY pedido_id
) AS totais;
```

Resultado:

```text
 pedidos | ticket_medio | maior_pedido 
---------+--------------+--------------
       5 |      2414.00 |      4620.00
(1 row)
```

---

## LATERAL: subquery que enxerga a linha da esquerda

Uma subquery comum no `FROM` não pode usar colunas de outra tabela do `FROM`; com `LATERAL`, pode. O item mais caro de cada pedido:

```sql
SELECT p.id AS pedido, top.produto, top.subtotal
FROM pedidos p
CROSS JOIN LATERAL (
    SELECT pr.nome AS produto,
           i.quantidade * i.preco_unitario AS subtotal
    FROM itens_pedido i
    JOIN produtos pr ON pr.id = i.produto_id
    WHERE i.pedido_id = p.id
    ORDER BY subtotal DESC
    LIMIT 1
) AS top
ORDER BY p.id;
```

Resultado:

```text
 pedido |    produto     | subtotal 
--------+----------------+----------
      1 | Notebook       |  4500.00
      2 | Monitor        |  2400.00
      3 | SQL na Prática |   180.00
      4 | Notebook       |  4500.00
      5 | Teclado        |   250.00
(5 rows)
```

O último pedido de cada cliente, mantendo quem não tem pedido (`LEFT JOIN LATERAL ... ON true`):

```sql
SELECT c.nome, ultimo.id AS pedido, ultimo.data
FROM clientes c
LEFT JOIN LATERAL (
    SELECT p.id, p.data
    FROM pedidos p
    WHERE p.cliente_id = c.id
    ORDER BY p.data DESC
    LIMIT 1
) AS ultimo ON true
ORDER BY c.nome;
```

Resultado:

```text
     nome      | pedido |    data    
---------------+--------+------------
 Ana Souza     |      2 | 2026-11-12
 Caio Lima     |      3 | 2026-11-20
 Júlia Martins |      4 | 2026-12-10
 Marcos Alves  |      5 | 2026-09-15
 Paula Rocha   |        | 
(5 rows)
```
