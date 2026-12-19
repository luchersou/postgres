# 03 — ORDER BY e paginação

Sem `ORDER BY`, a ordem das linhas **não é garantida**: pode mudar de uma execução para outra. Ordene sempre que a ordem importar.

---

## Crescente e decrescente

Produtos do mais caro para o mais barato:

```sql
SELECT nome, preco FROM produtos ORDER BY preco DESC;
```

Resultado:

```text
      nome      |  preco  
----------------+---------
 Notebook       | 4500.00
 Monitor        | 1200.00
 Fone de Ouvido |  300.00
 Teclado        |  250.00
 Mouse          |  120.00
 SQL na Prática |   90.00
(6 rows)
```

`ASC` (crescente) é o padrão:

```sql
SELECT nome, admitido_em FROM funcionarios ORDER BY admitido_em;
```

Resultado:

```text
     nome     | admitido_em 
--------------+-------------
 Carla Mendes | 2020-03-01
 Bruno Costa  | 2022-06-15
 Diego Ramos  | 2024-01-10
 Elisa Nunes  | 2025-08-04
(4 rows)
```

---

## Várias colunas

Clientes por estado e, dentro do estado, por nome:

```sql
SELECT estado, cidade, nome
FROM clientes
ORDER BY estado, nome;
```

Resultado:

```text
 estado |    cidade    |     nome      
--------+--------------+---------------
 PE     | Recife       | Paula Rocha
 PR     | Curitiba     | Ana Souza
 PR     | Curitiba     | Júlia Martins
 RS     | Porto Alegre | Marcos Alves
 SP     | São Paulo    | Caio Lima
(5 rows)
```

Pedidos por status (na ordem do ENUM, não alfabética) e os mais recentes primeiro:

```sql
SELECT id, status, data
FROM pedidos
ORDER BY status, data DESC;
```

Resultado:

```text
 id |  status   |    data    
----+-----------+------------
  4 | pendente  | 2026-12-10
  2 | pago      | 2026-11-12
  3 | enviado   | 2026-11-20
  1 | entregue  | 2026-10-05
  5 | cancelado | 2026-09-15
(5 rows)
```

---

## Pela posição, pelo apelido ou por expressão

```sql
SELECT nome, preco * estoque AS valor_em_estoque
FROM produtos
ORDER BY valor_em_estoque DESC;      -- pelo apelido (ORDER BY 2 DESC daria o mesmo)
```

Resultado:

```text
      nome      | valor_em_estoque 
----------------+------------------
 Notebook       |         22500.00
 Monitor        |          9600.00
 Mouse          |          3600.00
 Fone de Ouvido |          3000.00
 SQL na Prática |          1350.00
 Teclado        |             0.00
(6 rows)
```

```sql
-- por expressão: tamanho do nome
SELECT nome FROM clientes ORDER BY length(nome), nome;
```

Resultado:

```text
     nome      
---------------
 Ana Souza
 Caio Lima
 Paula Rocha
 Marcos Alves
 Júlia Martins
(5 rows)
```

---

## NULLS FIRST / NULLS LAST

No Postgres, `NULL` vem **por último** no `ASC` e **primeiro** no `DESC`. Dá para escolher:

```sql
SELECT nome, telefone FROM clientes ORDER BY telefone NULLS FIRST;
```

Resultado:

```text
     nome      |  telefone   
---------------+-------------
 Caio Lima     | 
 Marcos Alves  | 
 Ana Souza     | 41999990001
 Júlia Martins | 41999990003
 Paula Rocha   | 81999990005
(5 rows)
```

```sql
SELECT nome, gerente_id FROM funcionarios ORDER BY gerente_id DESC NULLS LAST;
```

Resultado:

```text
     nome     | gerente_id 
--------------+------------
 Bruno Costa  |          1
 Diego Ramos  |          1
 Elisa Nunes  |          1
 Carla Mendes |           
(4 rows)
```

---

## Ordem personalizada com CASE

Cargos numa ordem que não é alfabética:

```sql
SELECT nome, cargo
FROM funcionarios
ORDER BY CASE cargo
             WHEN 'Gerente'    THEN 1
             WHEN 'Vendedor'   THEN 2
             ELSE 3
         END,
         nome;
```

Resultado:

```text
     nome     |   cargo    
--------------+------------
 Carla Mendes | Gerente
 Bruno Costa  | Vendedor
 Diego Ramos  | Vendedor
 Elisa Nunes  | Estoquista
(4 rows)
```

---

## LIMIT: os N primeiros

Os 3 produtos mais caros:

```sql
SELECT nome, preco FROM produtos ORDER BY preco DESC LIMIT 3;
```

Resultado:

```text
      nome      |  preco  
----------------+---------
 Notebook       | 4500.00
 Monitor        | 1200.00
 Fone de Ouvido |  300.00
(3 rows)
```

---

## OFFSET: paginação

Produtos em páginas de 2, por nome:

```sql
SELECT nome FROM produtos ORDER BY nome LIMIT 2 OFFSET 0;   -- página 1
SELECT nome FROM produtos ORDER BY nome LIMIT 2 OFFSET 2;   -- página 2
SELECT nome FROM produtos ORDER BY nome LIMIT 2 OFFSET 4;   -- página 3
```

Resultado:

```text
      nome      
----------------
 Fone de Ouvido
 Monitor
(2 rows)

   nome   
----------
 Mouse
 Notebook
(2 rows)

      nome      
----------------
 SQL na Prática
 Teclado
(2 rows)
```

Em tabelas grandes, `OFFSET` alto fica lento (o banco lê e descarta as linhas puladas). A alternativa é a **paginação por chave**: continuar a partir do último valor visto.

```sql
-- página seguinte depois de "Monitor"
SELECT nome FROM produtos WHERE nome > 'Monitor' ORDER BY nome LIMIT 2;
```

Resultado:

```text
   nome   
----------
 Mouse
 Notebook
(2 rows)
```

---

## FETCH FIRST ... WITH TIES: incluir os empates

Os 2 itens de pedido com **menor** quantidade. Há vários itens com quantidade 1: `LIMIT` corta no meio do empate, `WITH TIES` traz todos.

```sql
SELECT pedido_id, produto_id, quantidade
FROM itens_pedido
ORDER BY quantidade
LIMIT 2;

SELECT pedido_id, produto_id, quantidade
FROM itens_pedido
ORDER BY quantidade
FETCH FIRST 2 ROWS WITH TIES;
```

Resultado:

```text
 pedido_id | produto_id | quantidade 
-----------+------------+------------
         1 |          2 |          1
         1 |          1 |          1
(2 rows)

 pedido_id | produto_id | quantidade 
-----------+------------+------------
         4 |          1 |          1
         5 |          3 |          1
         1 |          2 |          1
         1 |          1 |          1
         3 |          2 |          1
(5 rows)
```
