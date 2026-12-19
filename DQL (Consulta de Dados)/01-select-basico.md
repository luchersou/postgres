# 01 — SELECT básico

Escolhe quais colunas ver, dá nomes a elas e calcula valores na hora.

**Pré-requisito:** [09-script-completo.md](../DDL%20(Definição%20de%20Dados)/09-script-completo.md) do DDL + [01-carga-dos-dados.md](../DML%20(Manipulação%20de%20Dados)/01-carga-dos-dados.md) do DML.

---

## Todas as colunas

Quais categorias existem?

```sql
SELECT * FROM categorias;
```

Resultado:

```text
 id |    nome     | categoria_pai_id 
----+-------------+------------------
  1 | Eletrônicos |                 
  2 | Informática |                1
  3 | Periféricos |                2
  4 | Livros      |                 
(4 rows)
```

`*` é prático para explorar, mas em código de verdade liste as colunas: se a tabela ganhar colunas, a consulta não muda sem você saber.

---

## Colunas escolhidas

Nome, cargo e salário da equipe.

```sql
SELECT nome, cargo, salario
FROM funcionarios;
```

Resultado:

```text
     nome     |   cargo    | salario 
--------------+------------+---------
 Carla Mendes | Gerente    | 9000.00
 Bruno Costa  | Vendedor   | 3500.00
 Diego Ramos  | Vendedor   | 3200.00
 Elisa Nunes  | Estoquista | 2800.00
(4 rows)
```

---

## Apelidos com AS

```sql
SELECT nome    AS produto,
       preco   AS "Preço (R$)",      -- com espaço ou acento: entre aspas duplas
       estoque    quantidade         -- o AS é opcional
FROM produtos;
```

Resultado:

```text
    produto     | Preço (R$) | quantidade 
----------------+------------+------------
 Notebook       |    4500.00 |          5
 Mouse          |     120.00 |         30
 Teclado        |     250.00 |          0
 Monitor        |    1200.00 |          8
 SQL na Prática |      90.00 |         15
 Fone de Ouvido |     300.00 |         10
(6 rows)
```

---

## Expressões calculadas

Quanto vale cada item de pedido (quantidade × preço)?

```sql
SELECT pedido_id,
       produto_id,
       quantidade,
       preco_unitario,
       quantidade * preco_unitario AS subtotal
FROM itens_pedido;
```

Resultado:

```text
 pedido_id | produto_id | quantidade | preco_unitario | subtotal 
-----------+------------+------------+----------------+----------
         1 |          1 |          1 |        4500.00 |  4500.00
         1 |          2 |          1 |         120.00 |   120.00
         2 |          4 |          2 |        1200.00 |  2400.00
         3 |          5 |          2 |          90.00 |   180.00
         3 |          2 |          1 |         120.00 |   120.00
         4 |          1 |          1 |        4500.00 |  4500.00
         5 |          3 |          1 |         250.00 |   250.00
(7 rows)
```

Quanto vale o estoque de cada produto, e quanto custaria com 10% de desconto?

```sql
SELECT nome,
       preco * estoque                 AS valor_em_estoque,
       round(preco * 0.90, 2)          AS preco_com_desconto,
       nome || ' (' || estoque || ')'  AS rotulo
FROM produtos;
```

Resultado:

```text
      nome      | valor_em_estoque | preco_com_desconto |       rotulo        
----------------+------------------+--------------------+---------------------
 Notebook       |         22500.00 |            4050.00 | Notebook (5)
 Mouse          |          3600.00 |             108.00 | Mouse (30)
 Teclado        |             0.00 |             225.00 | Teclado (0)
 Monitor        |          9600.00 |            1080.00 | Monitor (8)
 SQL na Prática |          1350.00 |              81.00 | SQL na Prática (15)
 Fone de Ouvido |          3000.00 |             270.00 | Fone de Ouvido (10)
(6 rows)
```

---

## DISTINCT: sem repetição

Em quais cidades a loja tem clientes?

```sql
SELECT DISTINCT cidade FROM clientes;
```

Resultado:

```text
    cidade    
--------------
 Recife
 Porto Alegre
 Curitiba
 São Paulo
(4 rows)
```

Com várias colunas, a combinação inteira é que não se repete:

```sql
SELECT DISTINCT cidade, estado FROM clientes;
```

Resultado:

```text
    cidade    | estado 
--------------+--------
 São Paulo    | SP
 Curitiba     | PR
 Recife       | PE
 Porto Alegre | RS
(4 rows)
```

`DISTINCT ON` (só no Postgres): uma linha por grupo. Qual o primeiro pedido de cada cliente?

```sql
SELECT DISTINCT ON (cliente_id) cliente_id, id AS pedido_id, data
FROM pedidos
ORDER BY cliente_id, data;      -- o ORDER BY decide qual linha fica
```

Resultado:

```text
 cliente_id | pedido_id |    data    
------------+-----------+------------
          1 |         1 | 2026-10-05
          2 |         3 | 2026-11-20
          3 |         4 | 2026-12-10
          4 |         5 | 2026-09-15
(4 rows)
```

---

## SELECT sem tabela

Serve como calculadora e para testar funções.

```sql
SELECT 4500 * 0.9          AS com_desconto,
       upper('loja')       AS texto,
       DATE '2026-12-19' - DATE '2026-10-05' AS dias;
```

Resultado:

```text
 com_desconto | texto | dias 
--------------+-------+------
       4050.0 | LOJA  |   75
(1 row)
```

---

## Contar linhas

```sql
SELECT count(*) AS total_de_produtos FROM produtos;
```

Resultado:

```text
 total_de_produtos 
-------------------
                 6
(1 row)
```
