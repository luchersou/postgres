# 05 — Dono dos objetos e permissões padrão

Todo objeto (tabela, view, schema...) tem um **dono**: a role que o criou. O dono pode tudo no objeto, inclusive `ALTER`, `DROP` e `GRANT`, sem precisar de permissão nenhuma.

---

## Quem é o dono

```sql
SELECT tablename, tableowner
FROM pg_tables
WHERE schemaname = 'loja'
ORDER BY tablename;
```

Resultado:

```text
  tablename   | tableowner 
--------------+------------
 categorias   | postgres
 clientes     | postgres
 funcionarios | postgres
 itens_pedido | postgres
 pagamentos   | postgres
 pedidos      | postgres
 produtos     | postgres
(7 rows)
```

```sql
SELECT nspname AS schema, nspowner::regrole AS dono
FROM pg_namespace
WHERE nspname = 'loja';
```

Resultado:

```text
 schema |   dono   
--------+----------
 loja   | postgres
(1 row)
```

---

## Um desenvolvedor que cria tabelas

```sql
CREATE ROLE dev      LOGIN;
CREATE ROLE analista LOGIN;

GRANT USAGE, CREATE ON SCHEMA loja TO dev;      -- CREATE: pode criar objetos no schema
GRANT USAGE ON SCHEMA loja TO analista;
GRANT SELECT ON ALL TABLES IN SCHEMA loja TO analista;

SET ROLE dev;
CREATE TABLE cupons (codigo text PRIMARY KEY, desconto numeric(5,2) NOT NULL);
RESET ROLE;

SELECT tablename, tableowner FROM pg_tables WHERE tablename = 'cupons';
```

Resultado:

```text
 tablename | tableowner 
-----------+------------
 cupons    | dev
(1 row)
```

O analista recebeu `SELECT` em **todas** as tabelas, mas `cupons` foi criada depois:

```sql
SET ROLE analista;
SELECT * FROM cupons;
```

Resultado:

```text
ERROR:  permission denied for table cupons
```

```sql
RESET ROLE;
```

---

## ALTER DEFAULT PRIVILEGES: permissão automática nas tabelas futuras

Define as permissões que toda tabela **criada a partir de agora** pelo `dev` no schema `loja` vai ter.

```sql
ALTER DEFAULT PRIVILEGES FOR ROLE dev IN SCHEMA loja
    GRANT SELECT ON TABLES TO analista;

SET ROLE dev;
CREATE TABLE brindes (id integer PRIMARY KEY, nome text NOT NULL);
RESET ROLE;

SET ROLE analista;
SELECT count(*) AS brindes FROM brindes;   -- criada depois do ALTER DEFAULT: funciona
```

Resultado:

```text
 brindes 
---------
       0
(1 row)
```

Não é retroativo: `cupons` continua fechada.

```sql
SELECT * FROM cupons;
```

Resultado:

```text
ERROR:  permission denied for table cupons
```

```sql
RESET ROLE;
```

Também vale para outros objetos: `ON SEQUENCES`, `ON FUNCTIONS`, `ON TYPES`, `ON SCHEMAS`. Para ver as regras (no psql: `\ddp`):

```sql
SELECT defaclrole::regrole         AS para_objetos_criados_por,
       defaclnamespace::regnamespace AS no_schema,
       defaclobjtype               AS tipo,      -- r = tabela
       defaclacl                   AS permissoes
FROM pg_default_acl;
```

Resultado:

```text
 para_objetos_criados_por | no_schema | tipo |    permissoes    
--------------------------+-----------+------+------------------
 dev                      | loja      | r    | {analista=r/dev}
(1 row)
```

---

## Só o dono pode apagar ou alterar

```sql
SET ROLE analista;
DROP TABLE brindes;
```

Resultado:

```text
ERROR:  must be owner of table brindes
```

```sql
SET ROLE dev;
ALTER TABLE brindes ADD COLUMN estoque integer;   -- o dono pode
RESET ROLE;
```

---

## Trocar o dono

```sql
ALTER TABLE cupons OWNER TO postgres;

SELECT tablename, tableowner FROM pg_tables WHERE tablename IN ('cupons', 'brindes');
```

Resultado:

```text
 tablename | tableowner 
-----------+------------
 cupons    | postgres
 brindes   | dev
(2 rows)
```

Também existe `ALTER SCHEMA ... OWNER TO`, `ALTER VIEW ... OWNER TO`, `ALTER DATABASE ... OWNER TO`, etc.

---

## Remover um usuário que tem objetos e permissões

O `dev` saiu da empresa. `DROP ROLE` falha e lista tudo o que depende dele:

```sql
DROP ROLE dev;
```

Resultado:

```text
ERROR:  role "dev" cannot be dropped because some objects depend on it
DETAIL:  privileges for schema loja
owner of default privileges on new relations belonging to role dev in schema loja
owner of table brindes
```

A saída em dois passos (em **cada banco** onde a role tiver objetos):

```sql
REASSIGN OWNED BY dev TO postgres;   -- 1. transfere os objetos do dev para outro dono
DROP OWNED BY dev;                   -- 2. remove as permissões que o dev tinha e as que ele deu
DROP ROLE dev;

SELECT tablename, tableowner FROM pg_tables WHERE tablename = 'brindes';
```

Resultado:

```text
 tablename | tableowner 
-----------+------------
 brindes   | postgres
(1 row)
```

`DROP OWNED BY` sozinho, sem o `REASSIGN` antes, **apaga** os objetos de que a role é dona.

---

## Limpar

```sql
DROP TABLE cupons, brindes;
DROP OWNED BY analista;
DROP ROLE analista;
```
