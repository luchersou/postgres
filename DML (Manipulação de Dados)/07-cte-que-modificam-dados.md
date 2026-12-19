# 07 — CTEs que modificam dados

Um `WITH` pode conter `INSERT`, `UPDATE` e `DELETE` com `RETURNING`. O que um devolve vira tabela para o próximo, e tudo acontece num comando só: ou tudo dá certo, ou nada é gravado.

Tudo roda dentro de `BEGIN ... ROLLBACK`: no fim, os dados voltam a ser os do `dados.json`. Rode os blocos em ordem, na mesma sessão.

```sql
BEGIN;
```

---

## Mover linhas: arquivar pedidos cancelados

O `DELETE` devolve as linhas apagadas e o `INSERT` grava essas mesmas linhas no arquivo.

```sql
CREATE TEMP TABLE pedidos_arquivo (LIKE pedidos);

WITH removidos AS (
    DELETE FROM pedidos
    WHERE status = 'cancelado'
    RETURNING *
)
INSERT INTO pedidos_arquivo
SELECT * FROM removidos
RETURNING id, cliente_id, status, data;
```

Resultado:

```text
 id | cliente_id |  status   |    data    
----+------------+-----------+------------
  5 |          4 | cancelado | 2026-09-15
(1 row)
```

---

## Pedido completo num comando: pedido + itens + baixa no estoque

A Paula (cliente 5) compra 2 mouses e 1 livro. O `id` do pedido novo sai do primeiro `INSERT` e é usado pelos outros passos.

```sql
WITH novo_pedido AS (
    INSERT INTO pedidos (cliente_id, vendedor_id, status)
    VALUES (5, 2, 'pago')
    RETURNING id
),
itens AS (
    INSERT INTO itens_pedido (pedido_id, produto_id, quantidade, preco_unitario)
    SELECT np.id, p.id, compra.quantidade, p.preco
    FROM novo_pedido np
    CROSS JOIN (VALUES (2, 2), (5, 1)) AS compra (produto_id, quantidade)
    JOIN produtos p ON p.id = compra.produto_id
    RETURNING pedido_id, produto_id, quantidade, preco_unitario
),
baixa AS (
    UPDATE produtos p
    SET estoque = p.estoque - i.quantidade
    FROM itens i
    WHERE p.id = i.produto_id
    RETURNING p.id, p.nome, p.estoque
)
SELECT b.nome, i.quantidade, i.preco_unitario, b.estoque AS estoque_restante
FROM baixa b
JOIN itens i ON i.produto_id = b.id;
```

Resultado:

```text
      nome      | quantidade | preco_unitario | estoque_restante 
----------------+------------+----------------+------------------
 Mouse          |          2 |         120.00 |               28
 SQL na Prática |          1 |          90.00 |               14
(2 rows)
```

---

## Pagar um pedido: pagamento + status

O valor do pagamento é calculado a partir dos itens do pedido 4.

```sql
WITH pagamento AS (
    INSERT INTO pagamentos (pedido_id, metodo, valor)
    SELECT pedido_id, 'cartao', sum(quantidade * preco_unitario)
    FROM itens_pedido
    WHERE pedido_id = 4
    GROUP BY pedido_id
    RETURNING pedido_id, metodo, valor
)
UPDATE pedidos p
SET status = 'pago'
FROM pagamento pg
WHERE p.id = pg.pedido_id
RETURNING p.id, p.status, pg.metodo, pg.valor;
```

Resultado:

```text
 id | status | metodo |  valor  
----+--------+--------+---------
  4 | pago   | cartao | 4500.00
(1 row)
```

---

## Resumo do que foi alterado

O `RETURNING` vira tabela, então dá para contar e somar o que o `UPDATE` mexeu.

```sql
WITH reajuste AS (
    UPDATE produtos
    SET preco = round(preco * 0.90, 2)
    WHERE 'trabalho' = ANY (tags)
    RETURNING nome, preco
)
SELECT count(*) AS produtos_com_desconto,
       sum(preco) AS soma_dos_novos_precos
FROM reajuste;
```

Resultado:

```text
 produtos_com_desconto | soma_dos_novos_precos 
-----------------------+-----------------------
                     2 |               5130.00
(1 row)
```

---

## Cuidado: todos os passos enxergam os dados de antes

As partes do `WITH` rodam sobre a mesma "foto" do banco. Um `SELECT` comum no mesmo comando **não vê** a alteração feita no `WITH`; só o `RETURNING` mostra o valor novo.

```sql
WITH zerado AS (
    UPDATE produtos SET estoque = 0 WHERE id = 4
    RETURNING estoque
)
SELECT (SELECT estoque FROM produtos WHERE id = 4) AS select_comum,
       (SELECT estoque FROM zerado)                AS via_returning;
```

Resultado:

```text
 select_comum | via_returning 
--------------+---------------
            8 |             0
(1 row)
```

Pelo mesmo motivo, não altere a mesma linha em dois passos do mesmo `WITH`: o resultado é imprevisível.

---

## Desfazer

```sql
ROLLBACK;

SELECT id, cliente_id, status FROM pedidos ORDER BY id;
```

Resultado:

```text
 id | cliente_id |  status   
----+------------+-----------
  1 |          1 | entregue
  2 |          1 | pago
  3 |          2 | enviado
  4 |          3 | pendente
  5 |          4 | cancelado
(5 rows)
```
