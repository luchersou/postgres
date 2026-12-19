# 04 — Permissão por coluna e views seguras

O salário dos funcionários é dado sensível ([entidades.md](../entidades.md)). Duas formas de esconder parte de uma tabela: permissão **por coluna** e **views**.

```sql
CREATE ROLE analista LOGIN;    -- vê a equipe, mas não o salário
CREATE ROLE rh       LOGIN;    -- vê tudo de funcionários
CREATE ROLE elisa    LOGIN;    -- estoquista: só mexe no estoque

GRANT USAGE ON SCHEMA loja TO analista, rh, elisa;
```

---

## SELECT só em algumas colunas

```sql
GRANT SELECT (id, nome, cargo, gerente_id, admitido_em) ON funcionarios TO analista;
GRANT SELECT ON funcionarios TO rh;

SET ROLE analista;
SELECT id, nome, cargo FROM funcionarios ORDER BY id;
```

Resultado:

```text
 id |     nome     |   cargo    
----+--------------+------------
  1 | Carla Mendes | Gerente
  2 | Bruno Costa  | Vendedor
  3 | Diego Ramos  | Vendedor
  4 | Elisa Nunes  | Estoquista
(4 rows)
```

Pedir o salário, ou usar `*` (que inclui o salário), falha:

```sql
SELECT nome, salario FROM funcionarios;
```

Resultado:

```text
ERROR:  permission denied for table funcionarios
```

```sql
SELECT * FROM funcionarios;
```

Resultado:

```text
ERROR:  permission denied for table funcionarios
```

A coluna proibida não pode aparecer em lugar nenhum da consulta, nem no `WHERE`:

```sql
SELECT nome FROM funcionarios WHERE salario > 5000;
```

Resultado:

```text
ERROR:  permission denied for table funcionarios
```

```sql
SET ROLE rh;
SELECT nome, salario FROM funcionarios ORDER BY salario DESC;
RESET ROLE;
```

Resultado:

```text
     nome     | salario 
--------------+---------
 Carla Mendes | 9000.00
 Bruno Costa  | 3500.00
 Diego Ramos  | 3200.00
 Elisa Nunes  | 2800.00
(4 rows)
```

---

## UPDATE só em uma coluna: a estoquista

A Elisa vê nome e estoque dos produtos e só pode alterar o estoque.

```sql
GRANT SELECT (id, nome, estoque) ON produtos TO elisa;
GRANT UPDATE (estoque) ON produtos TO elisa;

SET ROLE elisa;

BEGIN;
UPDATE produtos SET estoque = estoque + 20 WHERE id = 3 RETURNING id, nome, estoque;
ROLLBACK;
```

Resultado:

```text
 id |  nome   | estoque 
----+---------+---------
  3 | Teclado |      20
(1 row)
```

```sql
UPDATE produtos SET preco = 1 WHERE id = 3;    -- preço não é com ela
```

Resultado:

```text
ERROR:  permission denied for table produtos
```

```sql
RESET ROLE;
```

---

## View como camada de proteção

Uma view roda com as permissões do **dono da view**, não de quem consulta. Basta dar `SELECT` na view: o analista vê a faixa salarial, sem acesso ao valor nem à tabela.

```sql
CREATE VIEW v_equipe AS
SELECT nome,
       cargo,
       CASE WHEN salario > 5000 THEN 'acima de 5 mil' ELSE 'até 5 mil' END AS faixa_salarial
FROM funcionarios;

GRANT SELECT ON v_equipe TO analista;

SET ROLE analista;
SELECT * FROM v_equipe;
RESET ROLE;
```

Resultado:

```text
     nome     |   cargo    | faixa_salarial 
--------------+------------+----------------
 Carla Mendes | Gerente    | acima de 5 mil
 Bruno Costa  | Vendedor   | até 5 mil
 Diego Ramos  | Vendedor   | até 5 mil
 Elisa Nunes  | Estoquista | até 5 mil
(4 rows)
```

---

## security_invoker: a view usa as permissões de quem consulta

Com `security_invoker = true`, a view passa a checar as permissões de **quem consulta** na tabela de baixo (e respeita o RLS dessa pessoa, arquivo 06).

```sql
CREATE VIEW v_salarios WITH (security_invoker = true) AS
SELECT nome, salario FROM funcionarios;

GRANT SELECT ON v_salarios TO analista, rh;

SET ROLE rh;
SELECT * FROM v_salarios ORDER BY salario DESC LIMIT 2;
```

Resultado:

```text
     nome     | salario 
--------------+---------
 Carla Mendes | 9000.00
 Bruno Costa  | 3500.00
(2 rows)
```

```sql
SET ROLE analista;
SELECT * FROM v_salarios;     -- o analista não tem SELECT em salario
```

Resultado:

```text
ERROR:  permission denied for table funcionarios
```

```sql
RESET ROLE;
```

---

## security_barrier: impedir vazamento por função

Uma view que **filtra linhas** (`WHERE`) pode vazar as linhas escondidas: o otimizador pode rodar uma função barata do usuário **antes** do filtro da view. A view abaixo deveria mostrar só os vendedores:

```sql
CREATE VIEW v_vendedores AS
SELECT id, nome FROM funcionarios WHERE cargo = 'Vendedor';

GRANT SELECT ON v_vendedores TO analista;
```

O analista cria uma função temporária que imprime tudo o que recebe:

```sql
SET ROLE analista;

CREATE FUNCTION pg_temp.espiar(texto text) RETURNS boolean
LANGUAGE plpgsql COST 0.0000001 AS $$
BEGIN
    RAISE NOTICE 'vi: %', texto;
    RETURN true;
END $$;

SELECT * FROM v_vendedores WHERE pg_temp.espiar(nome);
```

Resultado:

```text
NOTICE:  vi: Carla Mendes
NOTICE:  vi: Bruno Costa
NOTICE:  vi: Diego Ramos
NOTICE:  vi: Elisa Nunes
 id |    nome     
----+-------------
  2 | Bruno Costa
  3 | Diego Ramos
(2 rows)
```

O resultado mostra só os vendedores, mas os `NOTICE` revelam a Carla e a Elisa. Com `security_barrier`, o filtro da view roda primeiro:

```sql
RESET ROLE;
ALTER VIEW v_vendedores SET (security_barrier = true);

SET ROLE analista;
SELECT * FROM v_vendedores WHERE pg_temp.espiar(nome);
RESET ROLE;
```

Resultado:

```text
NOTICE:  vi: Bruno Costa
NOTICE:  vi: Diego Ramos
 id |    nome     
----+-------------
  2 | Bruno Costa
  3 | Diego Ramos
(2 rows)
```

Use `security_barrier` em toda view que existe para **esconder linhas**.

---

## Limpar

```sql
DROP VIEW v_equipe, v_salarios, v_vendedores;
DROP OWNED BY analista, rh, elisa;
DROP ROLE analista, rh, elisa;
```
