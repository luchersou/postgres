# 03 — UPDATE

Altera linhas que já existem.

Tudo roda dentro de `BEGIN ... ROLLBACK`: no fim, os dados voltam a ser os do `dados.json`. Rode os blocos em ordem, na mesma sessão.

> **Sempre com `WHERE`.** Um `UPDATE` sem `WHERE` altera **todas** as linhas da tabela.

```sql
BEGIN;
```

---

## Uma coluna

```sql
UPDATE clientes
SET telefone = '11988887777'
WHERE id = 2
RETURNING id, nome, telefone;
```

Resultado:

```text
 id |   nome    |  telefone   
----+-----------+-------------
  2 | Caio Lima | 11988887777
(1 row)
```

---

## Várias colunas

```sql
UPDATE clientes
SET cidade = 'Londrina',
    estado = 'PR',
    ativo  = true
WHERE id = 4
RETURNING id, nome, cidade, estado, ativo;
```

Resultado:

```text
 id |     nome     |  cidade  | estado | ativo 
----+--------------+----------+--------+-------
  4 | Marcos Alves | Londrina | PR     | t
(1 row)
```

---

## Com expressão: periféricos 10% mais caros

```sql
UPDATE produtos
SET preco = preco * 1.10
WHERE categoria_id = 3
RETURNING id, nome, preco;
```

Resultado:

```text
 id |  nome   | preco  
----+---------+--------
  2 | Mouse   | 132.00
  3 | Teclado | 275.00
(2 rows)
```

---

## Antes e depois: RETURNING old / new (PG18+)

```sql
UPDATE produtos
SET estoque = estoque - 2
WHERE id = 1
RETURNING id, nome, old.estoque AS antes, new.estoque AS depois;
```

Resultado:

```text
 id |   nome   | antes | depois 
----+----------+-------+--------
  1 | Notebook |     5 |      3
(1 row)
```

---

## Com CASE: reajuste diferente por cargo

```sql
UPDATE funcionarios
SET salario = CASE cargo
                  WHEN 'Vendedor'   THEN salario * 1.05
                  WHEN 'Estoquista' THEN salario * 1.08
                  ELSE salario
              END
RETURNING nome, cargo, old.salario AS antes, new.salario AS depois;
```

Resultado:

```text
     nome     |   cargo    |  antes  | depois  
--------------+------------+---------+---------
 Carla Mendes | Gerente    | 9000.00 | 9000.00
 Bruno Costa  | Vendedor   | 3500.00 | 3675.00
 Diego Ramos  | Vendedor   | 3200.00 | 3360.00
 Elisa Nunes  | Estoquista | 2800.00 | 3024.00
(4 rows)
```

---

## Mexendo no array `tags`

```sql
UPDATE produtos
SET tags = array_append(tags, 'promocao')          -- adiciona no fim
WHERE id IN (2, 4)
RETURNING id, nome, tags;

UPDATE produtos
SET tags = array_remove(tags, 'trabalho')          -- remove o valor
WHERE 'trabalho' = ANY (tags)
RETURNING id, nome, tags;

UPDATE produtos
SET tags = tags || '{gamer,rgb}'                   -- junta dois arrays
WHERE id = 3
RETURNING id, nome, tags;
```

Resultado:

```text
 id |  nome   |        tags         
----+---------+---------------------
  2 | Mouse   | {sem-fio,promocao}
  4 | Monitor | {trabalho,promocao}
(2 rows)

 id |   nome   |    tags    
----+----------+------------
  1 | Notebook | {portatil}
  4 | Monitor  | {promocao}
(2 rows)

 id |  nome   |         tags         
----+---------+----------------------
  3 | Teclado | {mecanico,gamer,rgb}
(1 row)
```

---

## UPDATE ... FROM: usando outra tabela

O pedido 4 está `pendente`. Registra o pagamento e, com base na tabela `pagamentos`, marca como `pago` todo pedido pendente que já foi pago.

```sql
INSERT INTO pagamentos (pedido_id, metodo, valor) VALUES (4, 'pix', 4500.00);

UPDATE pedidos p
SET status = 'pago'
FROM pagamentos pg
WHERE pg.pedido_id = p.id
  AND p.status = 'pendente'
RETURNING p.id, p.status, pg.metodo, pg.valor;
```

Resultado:

```text
 id | status | metodo |  valor  
----+--------+--------+---------
  4 | pago   | pix    | 4500.00
(1 row)
```

---

## Com subquery: desativar clientes que nunca compraram

```sql
UPDATE clientes c
SET ativo = false
WHERE NOT EXISTS (SELECT 1 FROM pedidos p WHERE p.cliente_id = c.id)
RETURNING id, nome, ativo;
```

Resultado:

```text
 id |    nome     | ativo 
----+-------------+-------
  5 | Paula Rocha | f
(1 row)
```

```sql
-- valor vindo de uma subquery: preço do monitor = média dos produtos ativos
-- (a média já usa os preços alterados acima, dentro desta transação)
UPDATE produtos
SET preco = (SELECT round(avg(preco), 2) FROM produtos WHERE ativo)
WHERE id = 4
RETURNING id, nome, old.preco AS antes, new.preco AS depois;
```

Resultado:

```text
 id |  nome   |  antes  | depois  
----+---------+---------+---------
  4 | Monitor | 1200.00 | 1239.40
(1 row)
```

---

## Desfazer

```sql
ROLLBACK;

SELECT id, nome, preco, estoque, tags FROM produtos ORDER BY id;
```

Resultado:

```text
 id |      nome      |  preco  | estoque |        tags         
----+----------------+---------+---------+---------------------
  1 | Notebook       | 4500.00 |       5 | {trabalho,portatil}
  2 | Mouse          |  120.00 |      30 | {sem-fio}
  3 | Teclado        |  250.00 |       0 | {mecanico}
  4 | Monitor        | 1200.00 |       8 | {trabalho}
  5 | SQL na Prática |   90.00 |      15 | {banco-de-dados}
  6 | Fone de Ouvido |  300.00 |      10 | {}
(6 rows)
```

---

## A constraint barrando o UPDATE

Fora da transação. O Notebook tem 5 em estoque; tirar 10 deixaria negativo.

```sql
UPDATE produtos SET estoque = estoque - 10 WHERE id = 1;
```

Resultado:

```text
ERROR:  new row for relation "produtos" violates check constraint "ck_produtos_estoque"
DETAIL:  Failing row contains (1, Notebook, 2, 4500.00, -5, {trabalho,portatil}, t).
```
