# 10 — Operações de conjunto: UNION, INTERSECT, EXCEPT

Combinam o resultado de duas consultas, empilhando linhas (e não colunas, como o JOIN).

| Operador | Resultado |
|---|---|
| `UNION` | linhas das duas consultas, sem repetição |
| `UNION ALL` | linhas das duas consultas, com repetição (mais rápido) |
| `INTERSECT` | só as linhas que estão nas duas |
| `EXCEPT` | as linhas da primeira que **não** estão na segunda |

Regra: as duas consultas precisam ter o mesmo número de colunas, com tipos compatíveis. Os nomes das colunas vêm da primeira.

---

## UNION: uma lista de contatos

Todas as pessoas da loja (clientes e funcionários) numa lista só:

```sql
SELECT nome, 'cliente' AS tipo FROM clientes
UNION
SELECT nome, 'funcionário' FROM funcionarios
ORDER BY nome;
```

Resultado:

```text
     nome      |    tipo     
---------------+-------------
 Ana Souza     | cliente
 Bruno Costa   | funcionário
 Caio Lima     | cliente
 Carla Mendes  | funcionário
 Diego Ramos   | funcionário
 Elisa Nunes   | funcionário
 Júlia Martins | cliente
 Marcos Alves  | cliente
 Paula Rocha   | cliente
(9 rows)
```

---

## UNION x UNION ALL

Ids de produtos vendidos em pedidos de cada vendedor. O Mouse (2) foi vendido duas vezes pelo Bruno:

```sql
SELECT produto_id FROM itens_pedido i JOIN pedidos p ON p.id = i.pedido_id WHERE p.vendedor_id = 2
UNION
SELECT produto_id FROM itens_pedido i JOIN pedidos p ON p.id = i.pedido_id WHERE p.vendedor_id = 3
ORDER BY produto_id;
```

Resultado:

```text
 produto_id 
------------
          1
          2
          3
          4
          5
(5 rows)
```

```sql
SELECT produto_id FROM itens_pedido i JOIN pedidos p ON p.id = i.pedido_id WHERE p.vendedor_id = 2
UNION ALL
SELECT produto_id FROM itens_pedido i JOIN pedidos p ON p.id = i.pedido_id WHERE p.vendedor_id = 3
ORDER BY produto_id;
```

Resultado:

```text
 produto_id 
------------
          1
          1
          2
          2
          3
          4
          5
(7 rows)
```

Use `UNION ALL` quando não houver repetição a remover, ou quando a repetição importar: o `UNION` gasta tempo comparando as linhas.

---

## INTERSECT: o que está nas duas

Produtos vendidos **tanto** pelo Bruno (2) **quanto** pelo Diego (3):

```sql
SELECT produto_id FROM itens_pedido i JOIN pedidos p ON p.id = i.pedido_id WHERE p.vendedor_id = 2
INTERSECT
SELECT produto_id FROM itens_pedido i JOIN pedidos p ON p.id = i.pedido_id WHERE p.vendedor_id = 3;
```

Resultado:

```text
 produto_id 
------------
          1
(1 row)
```

Cidades que têm cliente **e** pedido entregue:

```sql
SELECT cidade FROM clientes
INTERSECT
SELECT c.cidade FROM clientes c JOIN pedidos p ON p.cliente_id = c.id WHERE p.status = 'entregue';
```

Resultado:

```text
  cidade  
----------
 Curitiba
(1 row)
```

---

## EXCEPT: o que está na primeira e não na segunda

Produtos cadastrados que nunca foram vendidos:

```sql
SELECT id, nome FROM produtos
EXCEPT
SELECT pr.id, pr.nome FROM produtos pr JOIN itens_pedido i ON i.produto_id = pr.id
ORDER BY id;
```

Resultado:

```text
 id |      nome      
----+----------------
  6 | Fone de Ouvido
(1 row)
```

Pedidos sem pagamento:

```sql
SELECT id FROM pedidos
EXCEPT
SELECT pedido_id FROM pagamentos
ORDER BY id;
```

Resultado:

```text
 id 
----
  4
  5
(2 rows)
```

A ordem importa: invertendo, o resultado é outro.

```sql
SELECT pedido_id FROM pagamentos
EXCEPT
SELECT id FROM pedidos;       -- todo pagamento tem pedido: vazio
```

Resultado:

```text
 pedido_id 
-----------
(0 rows)
```

---

## Combinando os três: uma tabela de "situação" dos clientes

Classifica cada cliente: comprou e pagou, comprou sem pagar ainda, ou nunca comprou.

```sql
SELECT c.nome, 'comprou e pagou' AS situacao
FROM clientes c
WHERE c.id IN (SELECT p.cliente_id FROM pedidos p JOIN pagamentos pg ON pg.pedido_id = p.id)

UNION ALL

SELECT c.nome, 'tem pedido sem pagamento'
FROM clientes c
WHERE c.id IN (SELECT cliente_id FROM pedidos
               EXCEPT
               SELECT p.cliente_id FROM pedidos p JOIN pagamentos pg ON pg.pedido_id = p.id)

UNION ALL

SELECT nome, 'nunca comprou'
FROM clientes
WHERE id IN (SELECT id FROM clientes EXCEPT SELECT cliente_id FROM pedidos)

ORDER BY situacao, nome;
```

Resultado:

```text
     nome      |         situacao         
---------------+--------------------------
 Ana Souza     | comprou e pagou
 Caio Lima     | comprou e pagou
 Paula Rocha   | nunca comprou
 Júlia Martins | tem pedido sem pagamento
 Marcos Alves  | tem pedido sem pagamento
(5 rows)
```

---

## Erro comum: número de colunas diferente

```sql
SELECT nome, cidade FROM clientes
UNION
SELECT nome FROM funcionarios;
```

Resultado:

```text
ERROR:  each UNION query must have the same number of columns
LINE 3: SELECT nome FROM funcionarios;
               ^
```
