# 09 — Window functions

Calcula sobre um grupo de linhas **sem juntar as linhas em uma** (ao contrário do `GROUP BY`). Cada linha continua no resultado e ganha uma coluna calculada sobre a sua "janela".

```
função() OVER (PARTITION BY grupo ORDER BY ordem)
```

- `PARTITION BY`: divide as linhas em grupos (opcional; sem ele, a janela é a tabela toda)
- `ORDER BY`: ordem dentro do grupo (necessária para ranking, acumulados e `lag`/`lead`)

---

## Agregação sem agrupar

Cada produto ao lado da média e do total da tabela inteira:

```sql
SELECT nome,
       preco,
       round(avg(preco) OVER (), 2) AS media_geral,
       count(*) OVER ()             AS total_produtos
FROM produtos
ORDER BY preco DESC;
```

Resultado:

```text
      nome      |  preco  | media_geral | total_produtos 
----------------+---------+-------------+----------------
 Notebook       | 4500.00 |     1076.67 |              6
 Monitor        | 1200.00 |     1076.67 |              6
 Fone de Ouvido |  300.00 |     1076.67 |              6
 Teclado        |  250.00 |     1076.67 |              6
 Mouse          |  120.00 |     1076.67 |              6
 SQL na Prática |   90.00 |     1076.67 |              6
(6 rows)
```

Com `PARTITION BY`: média da **categoria** de cada produto:

```sql
SELECT nome,
       categoria_id,
       preco,
       round(avg(preco) OVER (PARTITION BY categoria_id), 2)         AS media_da_categoria,
       round(preco - avg(preco) OVER (PARTITION BY categoria_id), 2) AS diferenca
FROM produtos
ORDER BY categoria_id, preco DESC;
```

Resultado:

```text
      nome      | categoria_id |  preco  | media_da_categoria | diferenca 
----------------+--------------+---------+--------------------+-----------
 Fone de Ouvido |            1 |  300.00 |             300.00 |      0.00
 Notebook       |            2 | 4500.00 |            2850.00 |   1650.00
 Monitor        |            2 | 1200.00 |            2850.00 |  -1650.00
 Teclado        |            3 |  250.00 |             185.00 |     65.00
 Mouse          |            3 |  120.00 |             185.00 |    -65.00
 SQL na Prática |            4 |   90.00 |              90.00 |      0.00
(6 rows)
```

---

## Ranking: row_number, rank, dense_rank

Itens de pedido pela quantidade. A diferença aparece nos empates:

```sql
SELECT pedido_id,
       produto_id,
       quantidade,
       row_number() OVER (ORDER BY quantidade DESC, pedido_id, produto_id) AS row_number,  -- sempre 1, 2, 3...
       rank()       OVER (ORDER BY quantidade DESC) AS rank,        -- empate pula: 1, 1, 3
       dense_rank() OVER (ORDER BY quantidade DESC) AS dense_rank   -- empate não pula: 1, 1, 2
FROM itens_pedido
ORDER BY row_number;
```

Resultado:

```text
 pedido_id | produto_id | quantidade | row_number | rank | dense_rank 
-----------+------------+------------+------------+------+------------
         2 |          4 |          2 |          1 |    1 |          1
         3 |          5 |          2 |          2 |    1 |          1
         1 |          1 |          1 |          3 |    3 |          2
         1 |          2 |          1 |          4 |    3 |          2
         3 |          2 |          1 |          5 |    3 |          2
         4 |          1 |          1 |          6 |    3 |          2
         5 |          3 |          1 |          7 |    3 |          2
(7 rows)
```

No `row_number`, as colunas extras do `ORDER BY` desempatam: sem elas, a numeração entre itens empatados seria arbitrária.

---

## Top N por grupo

O produto mais caro de cada categoria. Window functions não podem ir no `WHERE`, então o ranking fica numa subquery:

```sql
SELECT categoria_id, nome, preco
FROM (
    SELECT categoria_id,
           nome,
           preco,
           row_number() OVER (PARTITION BY categoria_id ORDER BY preco DESC) AS posicao
    FROM produtos
) ranqueado
WHERE posicao = 1
ORDER BY categoria_id;
```

Resultado:

```text
 categoria_id |      nome      |  preco  
--------------+----------------+---------
            1 | Fone de Ouvido |  300.00
            2 | Notebook       | 4500.00
            3 | Teclado        |  250.00
            4 | SQL na Prática |   90.00
(4 rows)
```

---

## Total acumulado

Faturamento acumulado ao longo do tempo (pedidos não cancelados):

```sql
WITH totais AS (
    SELECT p.id, p.data, sum(i.quantidade * i.preco_unitario) AS total
    FROM pedidos p
    JOIN itens_pedido i ON i.pedido_id = p.id
    WHERE p.status <> 'cancelado'
    GROUP BY p.id, p.data
)
SELECT id,
       data,
       total,
       sum(total) OVER (ORDER BY data) AS acumulado
FROM totais
ORDER BY data;
```

Resultado:

```text
 id |    data    |  total  | acumulado 
----+------------+---------+-----------
  1 | 2026-10-05 | 4620.00 |   4620.00
  2 | 2026-11-12 | 2400.00 |   7020.00
  3 | 2026-11-20 |  300.00 |   7320.00
  4 | 2026-12-10 | 4500.00 |  11820.00
(4 rows)
```

Acumulado **por cliente** (`PARTITION BY` recomeça a soma em cada cliente):

```sql
WITH totais AS (
    SELECT p.cliente_id, p.id, p.data, sum(i.quantidade * i.preco_unitario) AS total
    FROM pedidos p
    JOIN itens_pedido i ON i.pedido_id = p.id
    GROUP BY p.cliente_id, p.id, p.data
)
SELECT cliente_id, id AS pedido, data, total,
       sum(total) OVER (PARTITION BY cliente_id ORDER BY data) AS acumulado_do_cliente
FROM totais
ORDER BY cliente_id, data;
```

Resultado:

```text
 cliente_id | pedido |    data    |  total  | acumulado_do_cliente 
------------+--------+------------+---------+----------------------
          1 |      1 | 2026-10-05 | 4620.00 |              4620.00
          1 |      2 | 2026-11-12 | 2400.00 |              7020.00
          2 |      3 | 2026-11-20 |  300.00 |               300.00
          3 |      4 | 2026-12-10 | 4500.00 |              4500.00
          4 |      5 | 2026-09-15 |  250.00 |               250.00
(5 rows)
```

---

## lag e lead: a linha anterior e a seguinte

Quantos dias se passaram entre um pedido e o anterior?

```sql
SELECT id,
       data,
       lag(data)  OVER (ORDER BY data) AS pedido_anterior,
       data - lag(data) OVER (ORDER BY data) AS dias_desde_o_anterior,
       lead(id)   OVER (ORDER BY data) AS proximo_pedido
FROM pedidos
ORDER BY data;
```

Resultado:

```text
 id |    data    | pedido_anterior | dias_desde_o_anterior | proximo_pedido 
----+------------+-----------------+-----------------------+----------------
  5 | 2026-09-15 |                 |                       |              1
  1 | 2026-10-05 | 2026-09-15      |                    20 |              2
  2 | 2026-11-12 | 2026-10-05      |                    38 |              3
  3 | 2026-11-20 | 2026-11-12      |                     8 |              4
  4 | 2026-12-10 | 2026-11-20      |                    20 |               
(5 rows)
```

---

## first_value e last_value

Cada funcionário comparado ao mais antigo e ao maior salário:

```sql
SELECT nome,
       admitido_em,
       salario,
       first_value(nome) OVER (ORDER BY admitido_em) AS mais_antigo,
       max(salario)      OVER ()                     AS maior_salario
FROM funcionarios
ORDER BY admitido_em;
```

Resultado:

```text
     nome     | admitido_em | salario | mais_antigo  | maior_salario 
--------------+-------------+---------+--------------+---------------
 Carla Mendes | 2020-03-01  | 9000.00 | Carla Mendes |       9000.00
 Bruno Costa  | 2022-06-15  | 3500.00 | Carla Mendes |       9000.00
 Diego Ramos  | 2024-01-10  | 3200.00 | Carla Mendes |       9000.00
 Elisa Nunes  | 2025-08-04  | 2800.00 | Carla Mendes |       9000.00
(4 rows)
```

---

## Percentual do total

```sql
SELECT nome,
       preco * estoque AS valor_em_estoque,
       round(100.0 * preco * estoque / sum(preco * estoque) OVER (), 1) AS pct
FROM produtos
ORDER BY valor_em_estoque DESC;
```

Resultado:

```text
      nome      | valor_em_estoque | pct  
----------------+------------------+------
 Notebook       |         22500.00 | 56.2
 Monitor        |          9600.00 | 24.0
 Mouse          |          3600.00 |  9.0
 Fone de Ouvido |          3000.00 |  7.5
 SQL na Prática |          1350.00 |  3.4
 Teclado        |             0.00 |  0.0
(6 rows)
```

---

## ntile: dividir em faixas

Separa os produtos em 3 faixas de preço de tamanho parecido:

```sql
SELECT nome,
       preco,
       ntile(3) OVER (ORDER BY preco DESC) AS faixa
FROM produtos
ORDER BY preco DESC;
```

Resultado:

```text
      nome      |  preco  | faixa 
----------------+---------+-------
 Notebook       | 4500.00 |     1
 Monitor        | 1200.00 |     1
 Fone de Ouvido |  300.00 |     2
 Teclado        |  250.00 |     2
 Mouse          |  120.00 |     3
 SQL na Prática |   90.00 |     3
(6 rows)
```

---

## Moldura: média móvel

`ROWS BETWEEN` define quais linhas entram no cálculo. Média do valor do pedido atual com os 2 anteriores:

```sql
WITH totais AS (
    SELECT p.id, p.data, sum(i.quantidade * i.preco_unitario) AS total
    FROM pedidos p
    JOIN itens_pedido i ON i.pedido_id = p.id
    GROUP BY p.id, p.data
)
SELECT id, data, total,
       round(avg(total) OVER (ORDER BY data
                              ROWS BETWEEN 2 PRECEDING AND CURRENT ROW), 2) AS media_movel_3
FROM totais
ORDER BY data;
```

Resultado:

```text
 id |    data    |  total  | media_movel_3 
----+------------+---------+---------------
  5 | 2026-09-15 |  250.00 |        250.00
  1 | 2026-10-05 | 4620.00 |       2435.00
  2 | 2026-11-12 | 2400.00 |       2423.33
  3 | 2026-11-20 |  300.00 |       2440.00
  4 | 2026-12-10 | 4500.00 |       2400.00
(5 rows)
```

---

## WINDOW: reaproveitar a definição

Quando várias colunas usam a mesma janela, dê um nome a ela:

```sql
SELECT nome,
       categoria_id,
       preco,
       rank()     OVER w AS posicao_na_categoria,
       min(preco) OVER w AS mais_barato_ate_aqui
FROM produtos
WINDOW w AS (PARTITION BY categoria_id ORDER BY preco DESC)
ORDER BY categoria_id, preco DESC;
```

Resultado:

```text
      nome      | categoria_id |  preco  | posicao_na_categoria | mais_barato_ate_aqui 
----------------+--------------+---------+----------------------+----------------------
 Fone de Ouvido |            1 |  300.00 |                    1 |               300.00
 Notebook       |            2 | 4500.00 |                    1 |              4500.00
 Monitor        |            2 | 1200.00 |                    2 |              1200.00
 Teclado        |            3 |  250.00 |                    1 |               250.00
 Mouse          |            3 |  120.00 |                    2 |               120.00
 SQL na Prática |            4 |   90.00 |                    1 |                90.00
(6 rows)
```
