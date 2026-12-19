# 11 — Relatórios da loja

Consultas completas que juntam o que foi visto nos arquivos anteriores para responder perguntas reais de negócio.

> Regra usada em todos os relatórios: pedido **cancelado não conta** como venda.
> `DATE '2026-12-19'` faz o papel de "hoje" para o resultado ser sempre o mesmo; no dia a dia, use `current_date`.

---

## 1. Resumo geral

Faturamento, número de pedidos, ticket médio e maior pedido.

```sql
WITH pedidos_validos AS (
    SELECT p.id, sum(i.quantidade * i.preco_unitario) AS total
    FROM pedidos p
    JOIN itens_pedido i ON i.pedido_id = p.id
    WHERE p.status <> 'cancelado'
    GROUP BY p.id
)
SELECT count(*)             AS pedidos,
       sum(total)           AS faturamento,
       round(avg(total), 2) AS ticket_medio,
       max(total)           AS maior_pedido
FROM pedidos_validos;
```

Resultado:

```text
 pedidos | faturamento | ticket_medio | maior_pedido 
---------+-------------+--------------+--------------
       4 |    11820.00 |      2955.00 |      4620.00
(1 row)
```

---

## 2. Ranking de clientes

Quem mais comprou, com o último pedido e a posição no ranking. Inclui quem nunca comprou.

```sql
SELECT rank() OVER (ORDER BY coalesce(sum(i.quantidade * i.preco_unitario), 0) DESC) AS posicao,
       c.nome,
       c.cidade || '/' || c.estado                           AS local,
       count(DISTINCT p.id)                                  AS pedidos,
       coalesce(sum(i.quantidade * i.preco_unitario), 0)     AS total_comprado,
       max(p.data)                                           AS ultimo_pedido
FROM clientes c
LEFT JOIN pedidos p      ON p.cliente_id = c.id AND p.status <> 'cancelado'
LEFT JOIN itens_pedido i ON i.pedido_id = p.id
GROUP BY c.id, c.nome, c.cidade, c.estado
ORDER BY posicao, c.nome;
```

Resultado:

```text
 posicao |     nome      |      local      | pedidos | total_comprado | ultimo_pedido 
---------+---------------+-----------------+---------+----------------+---------------
       1 | Ana Souza     | Curitiba/PR     |       2 |        7020.00 | 2026-11-12
       2 | Júlia Martins | Curitiba/PR     |       1 |        4500.00 | 2026-12-10
       3 | Caio Lima     | São Paulo/SP    |       1 |         300.00 | 2026-11-20
       4 | Marcos Alves  | Porto Alegre/RS |       0 |              0 | 
       4 | Paula Rocha   | Recife/PE       |       0 |              0 | 
(5 rows)
```

---

## 3. Vendas por vendedor e por mês

Uma coluna por mês, montada com `FILTER` (tabela "pivotada").

```sql
SELECT f.nome AS vendedor,
       coalesce(sum(i.quantidade * i.preco_unitario)
                FILTER (WHERE date_trunc('month', p.data) = '2026-10-01'), 0) AS outubro,
       coalesce(sum(i.quantidade * i.preco_unitario)
                FILTER (WHERE date_trunc('month', p.data) = '2026-11-01'), 0) AS novembro,
       coalesce(sum(i.quantidade * i.preco_unitario)
                FILTER (WHERE date_trunc('month', p.data) = '2026-12-01'), 0) AS dezembro,
       coalesce(sum(i.quantidade * i.preco_unitario), 0)                      AS total
FROM funcionarios f
LEFT JOIN pedidos p      ON p.vendedor_id = f.id AND p.status <> 'cancelado'
LEFT JOIN itens_pedido i ON i.pedido_id = p.id
WHERE f.cargo = 'Vendedor'
GROUP BY f.nome
ORDER BY total DESC;
```

Resultado:

```text
  vendedor   | outubro | novembro | dezembro |  total  
-------------+---------+----------+----------+---------
 Diego Ramos |       0 |  2400.00 |  4500.00 | 6900.00
 Bruno Costa | 4620.00 |   300.00 |        0 | 4920.00
(2 rows)
```

---

## 4. Produtos: vendas e situação do estoque

```sql
SELECT pr.nome,
       cat.nome                                  AS categoria,
       pr.estoque,
       coalesce(sum(i.quantidade), 0)            AS unidades_vendidas,
       coalesce(sum(i.quantidade * i.preco_unitario), 0) AS receita,
       CASE
           WHEN NOT pr.ativo      THEN 'fora de venda'
           WHEN pr.estoque = 0    THEN 'ESGOTADO'
           WHEN pr.estoque <= 5   THEN 'repor'
           ELSE 'ok'
       END                                       AS situacao
FROM produtos pr
LEFT JOIN categorias cat ON cat.id = pr.categoria_id
LEFT JOIN (itens_pedido i
           JOIN pedidos p ON p.id = i.pedido_id AND p.status <> 'cancelado')
       ON i.produto_id = pr.id
GROUP BY pr.id, pr.nome, cat.nome, pr.estoque, pr.ativo
ORDER BY receita DESC, pr.nome;
```

Resultado:

```text
      nome      |  categoria  | estoque | unidades_vendidas | receita |   situacao    
----------------+-------------+---------+-------------------+---------+---------------
 Notebook       | Informática |       5 |                 2 | 9000.00 | repor
 Monitor        | Informática |       8 |                 2 | 2400.00 | ok
 Mouse          | Periféricos |      30 |                 2 |  240.00 | ok
 SQL na Prática | Livros      |      15 |                 2 |  180.00 | ok
 Fone de Ouvido | Eletrônicos |      10 |                 0 |       0 | fora de venda
 Teclado        | Periféricos |       0 |                 0 |       0 | ESGOTADO
(6 rows)
```

Os parênteses juntam itens e pedidos válidos **antes** do `LEFT JOIN`. Se o filtro `status <> 'cancelado'` fosse para o `WHERE`, o Teclado (vendido só num pedido cancelado) sumiria do relatório: é a armadilha "filtro no ON x no WHERE" do arquivo 06.

---

## 5. Pedidos em aberto e conferência de pagamento

Pedidos ainda não entregues, com o valor dos itens comparado ao valor pago. Uma diferença diferente de zero indicaria erro de cobrança; sem pagamento, o pedido aparece com `NULL`.

```sql
SELECT p.id,
       c.nome                                   AS cliente,
       p.status,
       p.data,
       DATE '2026-12-19' - p.data               AS dias_em_aberto,
       sum(i.quantidade * i.preco_unitario)     AS valor_itens,
       pg.valor                                 AS valor_pago,
       pg.valor - sum(i.quantidade * i.preco_unitario) AS diferenca
FROM pedidos p
JOIN clientes c          ON c.id = p.cliente_id
JOIN itens_pedido i      ON i.pedido_id = p.id
LEFT JOIN pagamentos pg  ON pg.pedido_id = p.id
WHERE p.status IN ('pendente', 'pago', 'enviado')
GROUP BY p.id, c.nome, p.status, p.data, pg.valor
ORDER BY p.data;
```

Resultado:

```text
 id |    cliente    |  status  |    data    | dias_em_aberto | valor_itens | valor_pago | diferenca 
----+---------------+----------+------------+----------------+-------------+------------+-----------
  2 | Ana Souza     | pago     | 2026-11-12 |             37 |     2400.00 |    2400.00 |      0.00
  3 | Caio Lima     | enviado  | 2026-11-20 |             29 |      300.00 |     300.00 |      0.00
  4 | Júlia Martins | pendente | 2026-12-10 |              9 |     4500.00 |            |          
(3 rows)
```

---

## 6. Vendas por categoria, somando as subcategorias

Recursão para subir cada produto até a categoria raiz, depois agregação.

```sql
WITH RECURSIVE raiz AS (
    SELECT id, id AS raiz_id FROM categorias WHERE categoria_pai_id IS NULL
    UNION ALL
    SELECT c.id, r.raiz_id FROM categorias c JOIN raiz r ON c.categoria_pai_id = r.id
)
SELECT cat.nome                              AS categoria_raiz,
       count(DISTINCT pr.id)                 AS produtos_vendidos,
       sum(i.quantidade * i.preco_unitario)  AS receita,
       round(100 * sum(i.quantidade * i.preco_unitario)
             / sum(sum(i.quantidade * i.preco_unitario)) OVER (), 1) AS pct
FROM itens_pedido i
JOIN pedidos p    ON p.id = i.pedido_id AND p.status <> 'cancelado'
JOIN produtos pr  ON pr.id = i.produto_id
JOIN raiz r       ON r.id = pr.categoria_id
JOIN categorias cat ON cat.id = r.raiz_id
GROUP BY cat.nome
ORDER BY receita DESC;
```

Resultado:

```text
 categoria_raiz | produtos_vendidos | receita  | pct  
----------------+-------------------+----------+------
 Eletrônicos    |                 3 | 11640.00 | 98.5
 Livros         |                 1 |   180.00 |  1.5
(2 rows)
```

---

## 7. Produtos comprados juntos

Pares de produtos que aparecem no mesmo pedido (base para "quem comprou X também comprou Y").

```sql
SELECT a.nome AS produto,
       b.nome AS comprado_junto_com,
       count(*) AS vezes
FROM itens_pedido x
JOIN itens_pedido y ON y.pedido_id = x.pedido_id AND y.produto_id > x.produto_id
JOIN produtos a     ON a.id = x.produto_id
JOIN produtos b     ON b.id = y.produto_id
GROUP BY a.nome, b.nome
ORDER BY vezes DESC, a.nome;
```

Resultado:

```text
 produto  | comprado_junto_com | vezes 
----------+--------------------+-------
 Mouse    | SQL na Prática     |     1
 Notebook | Mouse              |     1
(2 rows)
```

---

## 8. Um pedido completo em JSON

O formato que uma API devolveria: pedido, cliente, itens e pagamento num único documento.

```sql
SELECT jsonb_pretty(
    jsonb_build_object(
        'pedido',    p.id,
        'status',    p.status,
        'data',      p.data,
        'cliente',   jsonb_build_object('nome', c.nome, 'email', c.email),
        'itens',     (SELECT jsonb_agg(jsonb_build_object(
                                 'produto',    pr.nome,
                                 'quantidade', i.quantidade,
                                 'subtotal',   i.quantidade * i.preco_unitario)
                             ORDER BY pr.nome)
                      FROM itens_pedido i
                      JOIN produtos pr ON pr.id = i.produto_id
                      WHERE i.pedido_id = p.id),
        'pagamento', (SELECT jsonb_build_object('metodo', pg.metodo, 'valor', pg.valor)
                      FROM pagamentos pg
                      WHERE pg.pedido_id = p.id)
    )
) AS pedido_json
FROM pedidos p
JOIN clientes c ON c.id = p.cliente_id
WHERE p.id = 3;
```

Resultado:

```text
               pedido_json                
------------------------------------------
 {                                       +
     "data": "2026-11-20",               +
     "itens": [                          +
         {                               +
             "produto": "Mouse",         +
             "subtotal": 120.00,         +
             "quantidade": 1             +
         },                              +
         {                               +
             "produto": "SQL na Prática",+
             "subtotal": 180.00,         +
             "quantidade": 2             +
         }                               +
     ],                                  +
     "pedido": 3,                        +
     "status": "enviado",                +
     "cliente": {                        +
         "nome": "Caio Lima",            +
         "email": "caio@email.com"       +
     },                                  +
     "pagamento": {                      +
         "valor": 300.00,                +
         "metodo": "boleto"              +
     }                                   +
 }
(1 row)
```
