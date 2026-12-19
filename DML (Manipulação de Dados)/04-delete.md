# 04 — DELETE

Apaga linhas. As FKs decidem o que acontece com as linhas que apontam para a apagada.

Tudo roda dentro de `BEGIN ... ROLLBACK`: no fim, os dados voltam a ser os do `dados.json`. Rode os blocos em ordem, na mesma sessão.

> **Sempre com `WHERE`.** Um `DELETE` sem `WHERE` apaga **todas** as linhas da tabela.

```sql
BEGIN;
```

---

## Uma linha

Tira o Mouse do pedido 3.

```sql
DELETE FROM itens_pedido
WHERE pedido_id = 3 AND produto_id = 2
RETURNING *;
```

Resultado:

```text
 pedido_id | produto_id | quantidade | preco_unitario 
-----------+------------+------------+----------------
         3 |          2 |          1 |         120.00
(1 row)
```

---

## DELETE ... USING: usando outra tabela

Apaga os itens de todos os pedidos cancelados.

```sql
DELETE FROM itens_pedido i
USING pedidos p
WHERE p.id = i.pedido_id
  AND p.status = 'cancelado'
RETURNING i.pedido_id, i.produto_id, p.status;
```

Resultado:

```text
 pedido_id | produto_id |  status   
-----------+------------+-----------
         5 |          3 | cancelado
(1 row)
```

---

## Com subquery: clientes que nunca compraram

```sql
DELETE FROM clientes
WHERE id NOT IN (SELECT cliente_id FROM pedidos)
RETURNING id, nome;
```

Resultado:

```text
 id |    nome     
----+-------------
  5 | Paula Rocha
(1 row)
```

---

## ON DELETE CASCADE: o pedido leva itens e pagamento

```sql
SELECT (SELECT count(*) FROM itens_pedido WHERE pedido_id = 1) AS itens,
       (SELECT count(*) FROM pagamentos   WHERE pedido_id = 1) AS pagamentos;

DELETE FROM pedidos WHERE id = 1 RETURNING id, status;

SELECT (SELECT count(*) FROM itens_pedido WHERE pedido_id = 1) AS itens,
       (SELECT count(*) FROM pagamentos   WHERE pedido_id = 1) AS pagamentos;
```

Resultado:

```text
 itens | pagamentos 
-------+------------
     2 |          1
(1 row)

 id |  status  
----+----------
  1 | entregue
(1 row)

 itens | pagamentos 
-------+------------
     0 |          0
(1 row)
```

---

## ON DELETE SET NULL: a FK fica vazia

Diego (funcionário 3) sai da loja: os pedidos que ele vendeu continuam, sem vendedor.

```sql
DELETE FROM funcionarios WHERE id = 3 RETURNING id, nome;

SELECT id, cliente_id, vendedor_id FROM pedidos ORDER BY id;
```

Resultado:

```text
 id |    nome     
----+-------------
  3 | Diego Ramos
(1 row)

 id | cliente_id | vendedor_id 
----+------------+-------------
  2 |          1 |            
  3 |          2 |           2
  4 |          3 |            
  5 |          4 |           2
(4 rows)
```

A categoria Informática (2) é apagada: a subcategoria Periféricos vira raiz e os produtos dela ficam sem categoria.

```sql
DELETE FROM categorias WHERE id = 2;

SELECT id, nome, categoria_pai_id FROM categorias ORDER BY id;
SELECT id, nome, categoria_id FROM produtos WHERE id IN (1, 4);
```

Resultado:

```text
 id |    nome     | categoria_pai_id 
----+-------------+------------------
  1 | Eletrônicos |                 
  3 | Periféricos |                 
  4 | Livros      |                 
(3 rows)

 id |   nome   | categoria_id 
----+----------+--------------
  1 | Notebook |             
  4 | Monitor  |             
(2 rows)
```

---

## Todas as linhas

```sql
DELETE FROM pagamentos;

SELECT count(*) AS pagamentos FROM pagamentos;
```

Resultado:

```text
 pagamentos 
------------
          0
(1 row)
```

Para esvaziar uma tabela inteira, `TRUNCATE` é mais rápido (arquivo 08).

---

## Desfazer

```sql
ROLLBACK;

SELECT (SELECT count(*) FROM clientes)     AS clientes,
       (SELECT count(*) FROM funcionarios) AS funcionarios,
       (SELECT count(*) FROM pedidos)      AS pedidos,
       (SELECT count(*) FROM pagamentos)   AS pagamentos;
```

Resultado:

```text
 clientes | funcionarios | pedidos | pagamentos 
----------+--------------+---------+------------
        5 |            4 |       5 |          3
(1 row)
```

---

## ON DELETE RESTRICT: o banco impede

Fora da transação. Cada comando falha e nada é apagado; rode um por vez.

```sql
DELETE FROM clientes WHERE id = 1;   -- Ana tem pedidos
```

Resultado:

```text
ERROR:  update or delete on table "clientes" violates RESTRICT setting of foreign key constraint "fk_pedidos_cliente" on table "pedidos"
DETAIL:  Key (id)=(1) is referenced from table "pedidos".
```

```sql
DELETE FROM produtos WHERE id = 1;   -- o Notebook já foi vendido
```

Resultado:

```text
ERROR:  update or delete on table "produtos" violates RESTRICT setting of foreign key constraint "fk_itens_produto" on table "itens_pedido"
DETAIL:  Key (id)=(1) is referenced from table "itens_pedido".
```
