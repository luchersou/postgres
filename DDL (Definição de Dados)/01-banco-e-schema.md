# 01 — Banco e schema

Cria o banco `loja` e o schema `loja`, onde ficarão as tabelas do [entidades.md](../entidades.md).

---

## Criar o banco

```sql
CREATE DATABASE loja;
```

Conecte-se ao banco novo. No psql é o comando abaixo; em outra ferramenta (pgAdmin, DBeaver), abra uma conexão com o banco `loja`.

```sql
\c loja
```

---

## Criar o schema

Schema é uma "pasta" de objetos dentro do banco. Todas as tabelas da loja ficarão no schema `loja`.

```sql
CREATE SCHEMA loja;
CREATE SCHEMA IF NOT EXISTS loja;   -- já existe: só avisa, sem erro
COMMENT ON SCHEMA loja IS 'Tabelas da loja virtual';
```

Resultado:

```text
NOTICE:  schema "loja" already exists, skipping
```

---

## search_path

Diz em quais schemas o Postgres procura uma tabela escrita sem o nome do schema.

```sql
SHOW search_path;

SET search_path TO loja, public;                       -- vale só para esta sessão
ALTER DATABASE loja SET search_path TO loja, public;   -- padrão para toda conexão nova

SELECT current_schema();   -- onde um CREATE sem schema vai criar
```

Resultado:

```text
   search_path   
-----------------
 "$user", public
(1 row)

 current_schema 
----------------
 loja
(1 row)
```

Com o `ALTER DATABASE`, toda conexão nova já usa `loja`: os próximos arquivos escrevem `clientes` em vez de `loja.clientes`.

---

## Listar bancos e schemas

No psql: `\l` (bancos) e `\dn` (schemas).

```sql
SELECT datname FROM pg_database WHERE datname = 'loja';

SELECT schema_name
FROM information_schema.schemata
WHERE schema_name NOT LIKE 'pg\_%' AND schema_name <> 'information_schema';
```

Resultado:

```text
 datname 
---------
 loja
(1 row)

 schema_name 
-------------
 public
 loja
(2 rows)
```

---

## Renomear e apagar schema

Demonstração com um schema de teste, para não mexer no `loja`.

```sql
CREATE SCHEMA rascunho;
ALTER SCHEMA rascunho RENAME TO testes;
CREATE TABLE testes.exemplo (id integer);

DROP SCHEMA testes;   -- falha: o schema não está vazio
```

Resultado:

```text
ERROR:  cannot drop schema testes because other objects depend on it
DETAIL:  table testes.exemplo depends on schema testes
HINT:  Use DROP ... CASCADE to drop the dependent objects too.
```

```sql
DROP SCHEMA testes CASCADE;   -- apaga o schema e tudo o que está dentro
```

Resultado:

```text
NOTICE:  drop cascades to table testes.exemplo
```

---

## Renomear e apagar banco

```sql
CREATE DATABASE loja_teste;
ALTER DATABASE loja_teste RENAME TO loja_homolog;
DROP DATABASE loja_homolog;
DROP DATABASE IF EXISTS loja_homolog;   -- já não existe: só avisa
```

Resultado:

```text
NOTICE:  database "loja_homolog" does not exist, skipping
```

- Não dá para apagar o banco em que você está conectado.
- Se outra sessão estiver conectada nele, use `DROP DATABASE nome WITH (FORCE);`.
