# 02 — WHERE

Filtra as linhas: só entram no resultado as que tornam a condição verdadeira.

---

## Comparação: =, <>, <, >, <=, >=

Quais produtos custam mais de R$ 1.000?

```sql
SELECT nome, preco FROM produtos WHERE preco > 1000;
```

Resultado:

```text
   nome   |  preco  
----------+---------
 Notebook | 4500.00
 Monitor  | 1200.00
(2 rows)
```

Quais pedidos não estão entregues?

```sql
SELECT id, status FROM pedidos WHERE status <> 'entregue';
```

Resultado:

```text
 id |  status   
----+-----------
  2 | pago
  3 | enviado
  4 | pendente
  5 | cancelado
(4 rows)
```

---

## AND, OR, NOT

Produtos à venda **e** com estoque:

```sql
SELECT nome, estoque, ativo
FROM produtos
WHERE ativo AND estoque > 0;
```

Resultado:

```text
      nome      | estoque | ativo 
----------------+---------+-------
 Notebook       |       5 | t
 Mouse          |      30 | t
 Monitor        |       8 | t
 SQL na Prática |      15 | t
(4 rows)
```

Clientes do Paraná **ou** de São Paulo. Use parênteses ao misturar `AND` e `OR`:

```sql
SELECT nome, estado, ativo
FROM clientes
WHERE (estado = 'PR' OR estado = 'SP')
  AND ativo;
```

Resultado:

```text
     nome      | estado | ativo 
---------------+--------+-------
 Ana Souza     | PR     | t
 Caio Lima     | SP     | t
 Júlia Martins | PR     | t
(3 rows)
```

---

## IN e NOT IN: uma lista de valores

```sql
SELECT id, status FROM pedidos WHERE status IN ('pago', 'enviado');

SELECT nome, cargo FROM funcionarios WHERE cargo NOT IN ('Gerente');
```

Resultado:

```text
 id | status  
----+---------
  2 | pago
  3 | enviado
(2 rows)

    nome     |   cargo    
-------------+------------
 Bruno Costa | Vendedor
 Diego Ramos | Vendedor
 Elisa Nunes | Estoquista
(3 rows)
```

---

## BETWEEN: faixa (inclui as pontas)

Pedidos de novembro de 2026:

```sql
SELECT id, data FROM pedidos
WHERE data BETWEEN '2026-11-01' AND '2026-11-30';
```

Resultado:

```text
 id |    data    
----+------------
  2 | 2026-11-12
  3 | 2026-11-20
(2 rows)
```

Produtos entre R$ 100 e R$ 300:

```sql
SELECT nome, preco FROM produtos WHERE preco BETWEEN 100 AND 300;
```

Resultado:

```text
      nome      | preco  
----------------+--------
 Mouse          | 120.00
 Teclado        | 250.00
 Fone de Ouvido | 300.00
(3 rows)
```

---

## LIKE e ILIKE: busca por padrão

`%` = qualquer sequência de caracteres, `_` = exatamente um caractere. `ILIKE` ignora maiúsculas.

```sql
SELECT nome FROM clientes WHERE nome LIKE 'J%';          -- começa com J

SELECT nome FROM produtos WHERE nome ILIKE '%sql%';      -- contém "sql", qualquer caixa

SELECT email FROM clientes WHERE email LIKE '____@%';    -- 4 caracteres antes do @
```

Resultado:

```text
     nome      
---------------
 Júlia Martins
(1 row)

      nome      
----------------
 SQL na Prática
(1 row)

     email      
----------------
 caio@email.com
(1 row)
```

---

## NULL: IS NULL e IS NOT NULL

`NULL` é "sem valor". Comparar com `= NULL` nunca dá verdadeiro: use `IS NULL`.

Quais clientes não têm telefone?

```sql
SELECT nome, telefone FROM clientes WHERE telefone IS NULL;
```

Resultado:

```text
     nome     | telefone 
--------------+----------
 Caio Lima    | 
 Marcos Alves | 
(2 rows)
```

```sql
SELECT count(*) AS com_igual_null FROM clientes WHERE telefone = NULL;   -- sempre 0
```

Resultado:

```text
 com_igual_null 
----------------
              0
(1 row)
```

Quais categorias são raiz (sem categoria pai)?

```sql
SELECT nome FROM categorias WHERE categoria_pai_id IS NULL;
```

Resultado:

```text
    nome     
-------------
 Eletrônicos
 Livros
(2 rows)
```

---

## IS DISTINCT FROM: comparação que entende NULL

Funcionários cujo gerente **não** é a Carla (id 1). Com `<>`, a própria Carla (gerente `NULL`) some do resultado:

```sql
SELECT nome, gerente_id FROM funcionarios WHERE gerente_id <> 1;

SELECT nome, gerente_id FROM funcionarios WHERE gerente_id IS DISTINCT FROM 1;
```

Resultado:

```text
 nome | gerente_id 
------+------------
(0 rows)

     nome     | gerente_id 
--------------+------------
 Carla Mendes |           
(1 row)
```

---

## Filtros no array `tags`

```sql
-- tem a tag "trabalho"?
SELECT nome, tags FROM produtos WHERE 'trabalho' = ANY (tags);

-- tem TODAS estas tags? (@> = contém)
SELECT nome, tags FROM produtos WHERE tags @> '{trabalho,portatil}';

-- tem ALGUMA destas tags? (&& = tem elemento em comum)
SELECT nome, tags FROM produtos WHERE tags && '{mecanico,sem-fio}';

-- sem nenhuma tag
SELECT nome, tags FROM produtos WHERE cardinality(tags) = 0;
```

Resultado:

```text
   nome   |        tags         
----------+---------------------
 Notebook | {trabalho,portatil}
 Monitor  | {trabalho}
(2 rows)

   nome   |        tags         
----------+---------------------
 Notebook | {trabalho,portatil}
(1 row)

  nome   |    tags    
---------+------------
 Mouse   | {sem-fio}
 Teclado | {mecanico}
(2 rows)

      nome      | tags 
----------------+------
 Fone de Ouvido | {}
(1 row)
```

---

## Filtro com expressão

Clientes com email do domínio `email.com` cujo nome tem mais de 10 letras:

```sql
SELECT nome, email
FROM clientes
WHERE email LIKE '%@email.com'
  AND length(nome) > 10;
```

Resultado:

```text
     nome      |      email       
---------------+------------------
 Júlia Martins | julia@email.com
 Marcos Alves  | marcos@email.com
 Paula Rocha   | paula@email.com
(3 rows)
```
