# 06 — JOINs

Combina linhas de tabelas diferentes através das colunas que as relacionam (normalmente uma FK).

| JOIN | Traz |
|---|---|
| `INNER JOIN` | só as linhas que têm par nas duas tabelas |
| `LEFT JOIN` | todas da esquerda; da direita, só se tiver par (senão `NULL`) |
| `RIGHT JOIN` | todas da direita; da esquerda, só se tiver par |
| `FULL JOIN` | todas das duas; `NULL` onde não houver par |
| `CROSS JOIN` | todas as combinações possíveis |

---

## INNER JOIN

Cada pedido com o nome do cliente:

```sql
SELECT p.id, p.data, p.status, c.nome AS cliente
FROM pedidos p
INNER JOIN clientes c ON c.id = p.cliente_id     -- "INNER" é opcional
ORDER BY p.id;
```

Resultado:

```text
 id |    data    |  status   |    cliente    
----+------------+-----------+---------------
  1 | 2026-10-05 | entregue  | Ana Souza
  2 | 2026-11-12 | pago      | Ana Souza
  3 | 2026-11-20 | enviado   | Caio Lima
  4 | 2026-12-10 | pendente  | Júlia Martins
  5 | 2026-09-15 | cancelado | Marcos Alves
(5 rows)
```

`p` e `c` são apelidos de tabela: evitam repetir o nome inteiro e resolvem colunas com o mesmo nome (`id`).

---

## Várias tabelas: pedido → itens → produto → categoria

```sql
SELECT p.id          AS pedido,
       c.nome        AS cliente,
       pr.nome       AS produto,
       cat.nome      AS categoria,
       i.quantidade,
       i.quantidade * i.preco_unitario AS subtotal
FROM pedidos p
JOIN clientes c       ON c.id = p.cliente_id
JOIN itens_pedido i   ON i.pedido_id = p.id
JOIN produtos pr      ON pr.id = i.produto_id
JOIN categorias cat   ON cat.id = pr.categoria_id
ORDER BY p.id, pr.nome;
```

Resultado:

```text
 pedido |    cliente    |    produto     |  categoria  | quantidade | subtotal 
--------+---------------+----------------+-------------+------------+----------
      1 | Ana Souza     | Mouse          | Periféricos |          1 |   120.00
      1 | Ana Souza     | Notebook       | Informática |          1 |  4500.00
      2 | Ana Souza     | Monitor        | Informática |          2 |  2400.00
      3 | Caio Lima     | Mouse          | Periféricos |          1 |   120.00
      3 | Caio Lima     | SQL na Prática | Livros      |          2 |   180.00
      4 | Júlia Martins | Notebook       | Informática |          1 |  4500.00
      5 | Marcos Alves  | Teclado        | Periféricos |          1 |   250.00
(7 rows)
```

---

## LEFT JOIN: manter quem não tem par

Todos os clientes e seus pedidos. A Paula não tem pedido, mas aparece com `NULL`:

```sql
SELECT c.nome, p.id AS pedido, p.status
FROM clientes c
LEFT JOIN pedidos p ON p.cliente_id = c.id
ORDER BY c.nome, p.id;
```

Resultado:

```text
     nome      | pedido |  status   
---------------+--------+-----------
 Ana Souza     |      1 | entregue
 Ana Souza     |      2 | pago
 Caio Lima     |      3 | enviado
 Júlia Martins |      4 | pendente
 Marcos Alves  |      5 | cancelado
 Paula Rocha   |        | 
(6 rows)
```

Pedidos com pagamento (se houver):

```sql
SELECT p.id, p.status, pg.metodo, pg.valor
FROM pedidos p
LEFT JOIN pagamentos pg ON pg.pedido_id = p.id
ORDER BY p.id;
```

Resultado:

```text
 id |  status   | metodo |  valor  
----+-----------+--------+---------
  1 | entregue  | pix    | 4620.00
  2 | pago      | cartao | 2400.00
  3 | enviado   | boleto |  300.00
  4 | pendente  |        |        
  5 | cancelado |        |        
(5 rows)
```

---

## LEFT JOIN + IS NULL: quem NÃO tem par (anti-join)

Produtos que nunca foram vendidos:

```sql
SELECT pr.id, pr.nome
FROM produtos pr
LEFT JOIN itens_pedido i ON i.produto_id = pr.id
WHERE i.produto_id IS NULL;
```

Resultado:

```text
 id |      nome      
----+----------------
  6 | Fone de Ouvido
(1 row)
```

---

## Cuidado: filtro no ON x no WHERE (com LEFT JOIN)

Clientes e seus pedidos **pagos**. Filtrando no `ON`, todos os clientes continuam; no `WHERE`, quem não tem pedido pago some:

```sql
SELECT c.nome, p.id AS pedido_pago
FROM clientes c
LEFT JOIN pedidos p ON p.cliente_id = c.id AND p.status = 'pago'
ORDER BY c.nome;
```

Resultado:

```text
     nome      | pedido_pago 
---------------+-------------
 Ana Souza     |           2
 Caio Lima     |            
 Júlia Martins |            
 Marcos Alves  |            
 Paula Rocha   |            
(5 rows)
```

```sql
SELECT c.nome, p.id AS pedido_pago
FROM clientes c
LEFT JOIN pedidos p ON p.cliente_id = c.id
WHERE p.status = 'pago'
ORDER BY c.nome;
```

Resultado:

```text
   nome    | pedido_pago 
-----------+-------------
 Ana Souza |           2
(1 row)
```

---

## RIGHT JOIN e FULL JOIN

`RIGHT JOIN` é o `LEFT JOIN` com as tabelas invertidas (na prática, quase sempre se escreve como `LEFT`):

```sql
SELECT f.nome AS vendedor, p.id AS pedido
FROM pedidos p
RIGHT JOIN funcionarios f ON f.id = p.vendedor_id
ORDER BY f.nome, p.id;
```

Resultado:

```text
   vendedor   | pedido 
--------------+--------
 Bruno Costa  |      1
 Bruno Costa  |      3
 Bruno Costa  |      5
 Carla Mendes |       
 Diego Ramos  |      2
 Diego Ramos  |      4
 Elisa Nunes  |       
(7 rows)
```

`FULL JOIN`: clientes de Curitiba x pedidos de novembro. Aparecem os pares, o cliente de Curitiba sem pedido em novembro (Júlia) **e** o pedido de novembro de quem não é de Curitiba (pedido 3, do Caio):

```sql
SELECT c.nome AS cliente_de_curitiba,
       p.id   AS pedido_de_novembro,
       p.cliente_id
FROM (SELECT id, nome FROM clientes WHERE cidade = 'Curitiba') AS c
FULL JOIN (SELECT id, cliente_id FROM pedidos
           WHERE data BETWEEN '2026-11-01' AND '2026-11-30') AS p
       ON p.cliente_id = c.id
ORDER BY c.nome NULLS LAST, p.id;
```

Resultado:

```text
 cliente_de_curitiba | pedido_de_novembro | cliente_id 
---------------------+--------------------+------------
 Ana Souza           |                  2 |          1
 Júlia Martins       |                    |           
                     |                  3 |          2
(3 rows)
```

---

## Self join: a tabela com ela mesma

Cada funcionário com o nome do seu gerente:

```sql
SELECT f.nome  AS funcionario,
       f.cargo,
       g.nome  AS gerente
FROM funcionarios f
LEFT JOIN funcionarios g ON g.id = f.gerente_id
ORDER BY f.id;
```

Resultado:

```text
 funcionario  |   cargo    |   gerente    
--------------+------------+--------------
 Carla Mendes | Gerente    | 
 Bruno Costa  | Vendedor   | Carla Mendes
 Diego Ramos  | Vendedor   | Carla Mendes
 Elisa Nunes  | Estoquista | Carla Mendes
(4 rows)
```

Cada categoria com a categoria pai:

```sql
SELECT filha.nome AS categoria, pai.nome AS dentro_de
FROM categorias filha
LEFT JOIN categorias pai ON pai.id = filha.categoria_pai_id
ORDER BY filha.id;
```

Resultado:

```text
  categoria  |  dentro_de  
-------------+-------------
 Eletrônicos | 
 Informática | Eletrônicos
 Periféricos | Informática
 Livros      | 
(4 rows)
```

---

## CROSS JOIN: todas as combinações

Tabela de parcelamento: cada produto acima de R$ 1.000 em 1x, 3x e 6x.

```sql
SELECT pr.nome,
       n.parcelas,
       round(pr.preco / n.parcelas, 2) AS valor_parcela
FROM produtos pr
CROSS JOIN (VALUES (1), (3), (6)) AS n (parcelas)
WHERE pr.preco > 1000
ORDER BY pr.nome, n.parcelas;
```

Resultado:

```text
   nome   | parcelas | valor_parcela 
----------+----------+---------------
 Monitor  |        1 |       1200.00
 Monitor  |        3 |        400.00
 Monitor  |        6 |        200.00
 Notebook |        1 |       4500.00
 Notebook |        3 |       1500.00
 Notebook |        6 |        750.00
(6 rows)
```

---

## USING: quando a coluna tem o mesmo nome

Se as duas tabelas têm a coluna com o mesmo nome, `USING (coluna)` substitui o `ON a.coluna = b.coluna` e mostra a coluna uma vez só:

```sql
SELECT pedido_id, produto_id, i.quantidade, pg.metodo
FROM itens_pedido i
JOIN pagamentos pg USING (pedido_id)
ORDER BY pedido_id, produto_id;
```

Resultado:

```text
 pedido_id | produto_id | quantidade | metodo 
-----------+------------+------------+--------
         1 |          1 |          1 | pix
         1 |          2 |          1 | pix
         2 |          4 |          2 | cartao
         3 |          2 |          1 | boleto
         3 |          5 |          2 | boleto
(5 rows)
```

---

## JOIN com agregação

Total vendido por vendedor (pedidos não cancelados):

```sql
SELECT f.nome AS vendedor,
       count(DISTINCT p.id)                 AS pedidos,
       sum(i.quantidade * i.preco_unitario) AS total_vendido
FROM funcionarios f
JOIN pedidos p      ON p.vendedor_id = f.id
JOIN itens_pedido i ON i.pedido_id = p.id
WHERE p.status <> 'cancelado'
GROUP BY f.nome
ORDER BY total_vendido DESC;
```

Resultado:

```text
  vendedor   | pedidos | total_vendido 
-------------+---------+---------------
 Diego Ramos |       2 |       6900.00
 Bruno Costa |       2 |       4920.00
(2 rows)
```
