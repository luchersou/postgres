# 08 — CTE (WITH) e recursão

`WITH nome AS (consulta)` dá nome a uma consulta e deixa usá-la logo abaixo como se fosse uma tabela. Serve para quebrar uma consulta grande em passos legíveis.

---

## Uma CTE

Total de cada pedido, e depois só os acima da média:

```sql
WITH totais AS (
    SELECT pedido_id, sum(quantidade * preco_unitario) AS total
    FROM itens_pedido
    GROUP BY pedido_id
)
SELECT pedido_id, total
FROM totais
WHERE total > (SELECT avg(total) FROM totais)     -- a CTE é usada duas vezes
ORDER BY total DESC;
```

Resultado:

```text
 pedido_id |  total  
-----------+---------
         1 | 4620.00
         4 | 4500.00
(2 rows)
```

---

## Várias CTEs encadeadas

Cada CTE pode usar as anteriores. Ranking de clientes por valor comprado, com a participação de cada um no total:

```sql
WITH vendas AS (
    SELECT p.cliente_id,
           sum(i.quantidade * i.preco_unitario) AS valor
    FROM pedidos p
    JOIN itens_pedido i ON i.pedido_id = p.id
    WHERE p.status <> 'cancelado'
    GROUP BY p.cliente_id
),
total_geral AS (
    SELECT sum(valor) AS total FROM vendas
)
SELECT c.nome,
       v.valor,
       round(v.valor * 100 / t.total, 1) AS pct_do_faturamento
FROM vendas v
JOIN clientes c ON c.id = v.cliente_id
CROSS JOIN total_geral t
ORDER BY v.valor DESC;
```

Resultado:

```text
     nome      |  valor  | pct_do_faturamento 
---------------+---------+--------------------
 Ana Souza     | 7020.00 |               59.4
 Júlia Martins | 4500.00 |               38.1
 Caio Lima     |  300.00 |                2.5
(3 rows)
```

---

## WITH RECURSIVE: hierarquias

Uma CTE recursiva tem duas partes ligadas por `UNION ALL`:
1. **âncora**: as linhas de partida;
2. **parte recursiva**: junta a tabela com o resultado da própria CTE, repetindo até não achar mais linhas.

### Árvore de categorias

```sql
WITH RECURSIVE arvore AS (
    -- âncora: categorias raiz
    SELECT id, nome, categoria_pai_id, 1 AS nivel, nome::text AS caminho
    FROM categorias
    WHERE categoria_pai_id IS NULL

    UNION ALL

    -- recursiva: as filhas de quem já está na árvore
    SELECT c.id, c.nome, c.categoria_pai_id, a.nivel + 1, a.caminho || ' > ' || c.nome
    FROM categorias c
    JOIN arvore a ON c.categoria_pai_id = a.id
)
SELECT repeat('    ', nivel - 1) || nome AS categoria, nivel, caminho
FROM arvore
ORDER BY caminho;
```

Resultado:

```text
      categoria      | nivel |                 caminho                 
---------------------+-------+-----------------------------------------
 Eletrônicos         |     1 | Eletrônicos
     Informática     |     2 | Eletrônicos > Informática
         Periféricos |     3 | Eletrônicos > Informática > Periféricos
 Livros              |     1 | Livros
(4 rows)
```

### Subindo a árvore: de Periféricos até a raiz

```sql
WITH RECURSIVE acima AS (
    SELECT id, nome, categoria_pai_id
    FROM categorias
    WHERE nome = 'Periféricos'

    UNION ALL

    SELECT c.id, c.nome, c.categoria_pai_id
    FROM categorias c
    JOIN acima a ON c.id = a.categoria_pai_id
)
SELECT * FROM acima;
```

Resultado:

```text
 id |    nome     | categoria_pai_id 
----+-------------+------------------
  3 | Periféricos |                2
  2 | Informática |                1
  1 | Eletrônicos |                 
(3 rows)
```

### Todos os produtos de uma categoria e das subcategorias

Produtos de "Eletrônicos", incluindo Informática e Periféricos:

```sql
WITH RECURSIVE sub AS (
    SELECT id FROM categorias WHERE nome = 'Eletrônicos'
    UNION ALL
    SELECT c.id FROM categorias c JOIN sub s ON c.categoria_pai_id = s.id
)
SELECT pr.nome, pr.categoria_id, pr.preco
FROM produtos pr
WHERE pr.categoria_id IN (SELECT id FROM sub)
ORDER BY pr.preco DESC;
```

Resultado:

```text
      nome      | categoria_id |  preco  
----------------+--------------+---------
 Notebook       |            2 | 4500.00
 Monitor        |            2 | 1200.00
 Fone de Ouvido |            1 |  300.00
 Teclado        |            3 |  250.00
 Mouse          |            3 |  120.00
(5 rows)
```

### Organograma: funcionários e cadeia de gerentes

```sql
WITH RECURSIVE organograma AS (
    SELECT id, nome, cargo, gerente_id, 0 AS nivel, nome::text AS cadeia
    FROM funcionarios
    WHERE gerente_id IS NULL

    UNION ALL

    SELECT f.id, f.nome, f.cargo, f.gerente_id, o.nivel + 1, o.cadeia || ' > ' || f.nome
    FROM funcionarios f
    JOIN organograma o ON f.gerente_id = o.id
)
SELECT nivel, nome, cargo, cadeia
FROM organograma
ORDER BY cadeia;
```

Resultado:

```text
 nivel |     nome     |   cargo    |           cadeia           
-------+--------------+------------+----------------------------
     0 | Carla Mendes | Gerente    | Carla Mendes
     1 | Bruno Costa  | Vendedor   | Carla Mendes > Bruno Costa
     1 | Diego Ramos  | Vendedor   | Carla Mendes > Diego Ramos
     1 | Elisa Nunes  | Estoquista | Carla Mendes > Elisa Nunes
(4 rows)
```

---

## Gerar uma sequência: dias sem pedido

`WITH RECURSIVE` também gera linhas do nada. Todos os dias de 01 a 15/11/2026 e quantos pedidos houve em cada:

```sql
WITH RECURSIVE dias AS (
    SELECT DATE '2026-11-01' AS dia
    UNION ALL
    SELECT dia + 1 FROM dias WHERE dia < DATE '2026-11-15'
)
SELECT d.dia, count(p.id) AS pedidos
FROM dias d
LEFT JOIN pedidos p ON p.data = d.dia
GROUP BY d.dia
ORDER BY d.dia;
```

Resultado:

```text
    dia     | pedidos 
------------+---------
 2026-11-01 |       0
 2026-11-02 |       0
 2026-11-03 |       0
 2026-11-04 |       0
 2026-11-05 |       0
 2026-11-06 |       0
 2026-11-07 |       0
 2026-11-08 |       0
 2026-11-09 |       0
 2026-11-10 |       0
 2026-11-11 |       0
 2026-11-12 |       1
 2026-11-13 |       0
 2026-11-14 |       0
 2026-11-15 |       0
(15 rows)
```

O mesmo, mais curto, com `generate_series`:

```sql
SELECT dia::date, count(p.id) AS pedidos
FROM generate_series(DATE '2026-11-10', DATE '2026-11-14', interval '1 day') AS dia
LEFT JOIN pedidos p ON p.data = dia::date
GROUP BY dia
ORDER BY dia;
```

Resultado:

```text
    dia     | pedidos 
------------+---------
 2026-11-10 |       0
 2026-11-11 |       0
 2026-11-12 |       1
 2026-11-13 |       0
 2026-11-14 |       0
(5 rows)
```

---

## Proteção contra ciclos

Se os dados tiverem um ciclo (A é pai de B, B é pai de A), a recursão nunca acaba. `CYCLE` detecta e para:

```sql
WITH RECURSIVE organograma AS (
    SELECT id, nome, gerente_id FROM funcionarios WHERE gerente_id IS NULL
    UNION ALL
    SELECT f.id, f.nome, f.gerente_id
    FROM funcionarios f
    JOIN organograma o ON f.gerente_id = o.id
) CYCLE id SET em_ciclo USING caminho
SELECT id, nome, em_ciclo, caminho FROM organograma;
```

Resultado:

```text
 id |     nome     | em_ciclo |  caminho  
----+--------------+----------+-----------
  1 | Carla Mendes | f        | {(1)}
  2 | Bruno Costa  | f        | {(1),(2)}
  3 | Diego Ramos  | f        | {(1),(3)}
  4 | Elisa Nunes  | f        | {(1),(4)}
(4 rows)
```
