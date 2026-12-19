# 04 — Funções e expressões

Transforma valores dentro da consulta: texto, números, datas, condições e conversões.

> Nos exemplos de data, `DATE '2026-12-19'` faz o papel de "hoje" para o resultado ser sempre o mesmo. No dia a dia, use `current_date` ou `now()`.

---

## Texto

```sql
SELECT nome,
       upper(nome)                   AS maiusculo,
       lower(nome)                   AS minusculo,
       length(nome)                  AS letras,
       left(nome, 3)                 AS tres_primeiras,
       split_part(nome, ' ', 1)      AS primeiro_nome,
       split_part(email, '@', 2)     AS dominio
FROM clientes;
```

Resultado:

```text
     nome      |   maiusculo   |   minusculo   | letras | tres_primeiras | primeiro_nome |  dominio  
---------------+---------------+---------------+--------+----------------+---------------+-----------
 Ana Souza     | ANA SOUZA     | ana souza     |      9 | Ana            | Ana           | email.com
 Caio Lima     | CAIO LIMA     | caio lima     |      9 | Cai            | Caio          | email.com
 Júlia Martins | JÚLIA MARTINS | júlia martins |     13 | Júl            | Júlia         | email.com
 Marcos Alves  | MARCOS ALVES  | marcos alves  |     12 | Mar            | Marcos        | email.com
 Paula Rocha   | PAULA ROCHA   | paula rocha   |     11 | Pau            | Paula         | email.com
(5 rows)
```

```sql
SELECT concat(nome, ' - ', cidade, '/', estado)         AS concat_ignora_null,
       nome || ' - ' || telefone                        AS barra_barra_com_null,
       concat_ws(' | ', nome, telefone, cidade)         AS com_separador,
       replace(cpf, '1', '*')                           AS troca,
       substring(cpf from 1 for 3) || '.***.***-**'     AS cpf_mascarado
FROM clientes
WHERE id IN (1, 2);
```

Resultado:

```text
    concat_ignora_null    |  barra_barra_com_null   |           com_separador            |    troca    | cpf_mascarado  
--------------------------+-------------------------+------------------------------------+-------------+----------------
 Ana Souza - Curitiba/PR  | Ana Souza - 41999990001 | Ana Souza | 41999990001 | Curitiba | ***22233344 | 111.***.***-**
 Caio Lima - São Paulo/SP |                         | Caio Lima | São Paulo              | 22233344455 | 222.***.***-**
(2 rows)
```

`||` com `NULL` dá `NULL`; `concat` trata `NULL` como texto vazio.

```sql
-- formatar o CPF: 111.222.333-44
SELECT nome,
       regexp_replace(cpf, '(\d{3})(\d{3})(\d{3})(\d{2})', '\1.\2.\3-\4') AS cpf
FROM clientes;
```

Resultado:

```text
     nome      |      cpf       
---------------+----------------
 Ana Souza     | 111.222.333-44
 Caio Lima     | 222.333.444-55
 Júlia Martins | 333.444.555-66
 Marcos Alves  | 444.555.666-77
 Paula Rocha   | 555.666.777-88
(5 rows)
```

---

## Números

```sql
SELECT preco,
       round(preco * 1.0725, 2)   AS com_imposto,
       ceil(preco / 7)            AS parcela_arredondada_cima,
       floor(preco / 7)           AS parcela_arredondada_baixo,
       trunc(preco / 7, 2)        AS parcela_truncada,
       preco::integer % 7         AS resto,
       to_char(preco, 'FM9G990D00') AS formatado
FROM produtos
WHERE id IN (1, 2);
```

Resultado:

```text
  preco  | com_imposto | parcela_arredondada_cima | parcela_arredondada_baixo | parcela_truncada | resto | formatado 
---------+-------------+--------------------------+---------------------------+------------------+-------+-----------
 4500.00 |     4826.25 |                      643 |                       642 |           642.85 |     6 | 4,500.00
  120.00 |      128.70 |                       18 |                        17 |            17.14 |     1 | 120.00
(2 rows)
```

No `to_char`, `G` (milhar) e `D` (decimal) seguem a configuração `lc_numeric` do servidor. Aqui o servidor está em inglês (`4,500.00`); em português sairia `4.500,00`.

Divisão entre inteiros descarta a parte decimal:

```sql
SELECT 7 / 2       AS inteiros,
       7 / 2.0     AS com_decimal,
       7::numeric / 2 AS convertido;
```

Resultado:

```text
 inteiros |    com_decimal     |     convertido     
----------+--------------------+--------------------
        3 | 3.5000000000000000 | 3.5000000000000000
(1 row)
```

---

## Datas

```sql
SELECT id,
       data,
       extract(year  FROM data)          AS ano,
       extract(month FROM data)          AS mes,
       extract(dow   FROM data)          AS dia_semana,   -- 0 = domingo
       to_char(data, 'DD/MM/YYYY')       AS formatada,
       date_trunc('month', data)::date   AS inicio_do_mes,
       data + 30                         AS mais_30_dias,
       data + interval '1 month'         AS mais_1_mes
FROM pedidos;
```

Resultado:

```text
 id |    data    | ano  | mes | dia_semana | formatada  | inicio_do_mes | mais_30_dias |     mais_1_mes      
----+------------+------+-----+------------+------------+---------------+--------------+---------------------
  1 | 2026-10-05 | 2026 |  10 |          1 | 05/10/2026 | 2026-10-01    | 2026-11-04   | 2026-11-05 00:00:00
  2 | 2026-11-12 | 2026 |  11 |          4 | 12/11/2026 | 2026-11-01    | 2026-12-12   | 2026-12-12 00:00:00
  3 | 2026-11-20 | 2026 |  11 |          5 | 20/11/2026 | 2026-11-01    | 2026-12-20   | 2026-12-20 00:00:00
  4 | 2026-12-10 | 2026 |  12 |          4 | 10/12/2026 | 2026-12-01    | 2027-01-09   | 2027-01-10 00:00:00
  5 | 2026-09-15 | 2026 |   9 |          2 | 15/09/2026 | 2026-09-01    | 2026-10-15   | 2026-10-15 00:00:00
(5 rows)
```

Há quanto tempo cada funcionário está na loja?

```sql
SELECT nome,
       admitido_em,
       age(DATE '2026-12-19', admitido_em)        AS tempo_de_casa,
       DATE '2026-12-19' - admitido_em            AS dias,
       extract(year FROM age(DATE '2026-12-19', admitido_em)) AS anos_completos
FROM funcionarios;
```

Resultado:

```text
     nome     | admitido_em |     tempo_de_casa      | dias | anos_completos 
--------------+-------------+------------------------+------+----------------
 Carla Mendes | 2020-03-01  | 6 years 9 mons 18 days | 2484 |              6
 Bruno Costa  | 2022-06-15  | 4 years 6 mons 4 days  | 1648 |              4
 Diego Ramos  | 2024-01-10  | 2 years 11 mons 9 days | 1074 |              2
 Elisa Nunes  | 2025-08-04  | 1 year 4 mons 15 days  |  502 |              1
(4 rows)
```

Funções de "agora" (o resultado depende de quando você roda):

```sql
SELECT current_date, current_time, now(), localtimestamp;
```

---

## CASE: se / senão

Faixa de preço de cada produto:

```sql
SELECT nome,
       preco,
       CASE
           WHEN preco >= 1000 THEN 'alto'
           WHEN preco >= 200  THEN 'médio'
           ELSE 'baixo'
       END AS faixa
FROM produtos;
```

Resultado:

```text
      nome      |  preco  | faixa 
----------------+---------+-------
 Notebook       | 4500.00 | alto
 Mouse          |  120.00 | baixo
 Teclado        |  250.00 | médio
 Monitor        | 1200.00 | alto
 SQL na Prática |   90.00 | baixo
 Fone de Ouvido |  300.00 | médio
(6 rows)
```

Forma curta, comparando um valor só:

```sql
SELECT id,
       CASE status
           WHEN 'entregue'  THEN 'Concluído'
           WHEN 'cancelado' THEN 'Cancelado'
           ELSE 'Em andamento'
       END AS situacao
FROM pedidos;
```

Resultado:

```text
 id |   situacao   
----+--------------
  1 | Concluído
  2 | Em andamento
  3 | Em andamento
  4 | Em andamento
  5 | Cancelado
(5 rows)
```

---

## COALESCE e NULLIF

`COALESCE` devolve o primeiro valor que não é `NULL`. `NULLIF(a, b)` devolve `NULL` se `a = b`.

```sql
SELECT nome,
       coalesce(telefone, 'sem telefone') AS telefone
FROM clientes;
```

Resultado:

```text
     nome      |   telefone   
---------------+--------------
 Ana Souza     | 41999990001
 Caio Lima     | sem telefone
 Júlia Martins | 41999990003
 Marcos Alves  | sem telefone
 Paula Rocha   | 81999990005
(5 rows)
```

`NULLIF` evita divisão por zero: preço por unidade em estoque.

```sql
SELECT nome,
       estoque,
       round(preco / NULLIF(estoque, 0), 2) AS preco_por_unidade_estoque
FROM produtos;
```

Resultado:

```text
      nome      | estoque | preco_por_unidade_estoque 
----------------+---------+---------------------------
 Notebook       |       5 |                    900.00
 Mouse          |      30 |                      4.00
 Teclado        |       0 |                          
 Monitor        |       8 |                    150.00
 SQL na Prática |      15 |                      6.00
 Fone de Ouvido |      10 |                     30.00
(6 rows)
```

`GREATEST` e `LEAST`: o maior e o menor entre valores da mesma linha.

```sql
SELECT nome, estoque,
       greatest(estoque - 10, 0) AS sobra_apos_venda_de_10,
       least(estoque, 5)         AS limite_por_cliente
FROM produtos;
```

Resultado:

```text
      nome      | estoque | sobra_apos_venda_de_10 | limite_por_cliente 
----------------+---------+------------------------+--------------------
 Notebook       |       5 |                      0 |                  5
 Mouse          |      30 |                     20 |                  5
 Teclado        |       0 |                      0 |                  0
 Monitor        |       8 |                      0 |                  5
 SQL na Prática |      15 |                      5 |                  5
 Fone de Ouvido |      10 |                      0 |                  5
(6 rows)
```

---

## Conversão de tipos

```sql
SELECT '42'::integer + 1                 AS texto_para_numero,
       42::text || '!'                   AS numero_para_texto,
       '2026-12-19'::date                AS texto_para_data,
       CAST('3.50' AS numeric(5,2))      AS forma_padrao_sql,
       4500.99::integer                  AS arredonda,
       'true'::boolean                   AS booleano;
```

Resultado:

```text
 texto_para_numero | numero_para_texto | texto_para_data | forma_padrao_sql | arredonda | booleano 
-------------------+-------------------+-----------------+------------------+-----------+----------
                43 | 42!               | 2026-12-19      |             3.50 |      4501 | t
(1 row)
```

```sql
SELECT 'abc'::integer;   -- falha: não é um número
```

Resultado:

```text
ERROR:  invalid input syntax for type integer: "abc"
LINE 1: SELECT 'abc'::integer;
               ^
```
