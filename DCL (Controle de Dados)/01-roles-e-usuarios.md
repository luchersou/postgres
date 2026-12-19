# 01 — Roles e usuários

No Postgres, usuário e grupo são a mesma coisa: uma **role**. Uma role com `LOGIN` funciona como usuário; sem `LOGIN`, como grupo (arquivo 03).

**Pré-requisito:** [09-script-completo.md](../DDL%20(Definição%20de%20Dados)/09-script-completo.md) do DDL + [01-carga-dos-dados.md](../DML%20(Manipulação%20de%20Dados)/01-carga-dos-dados.md) do DML, conectado como **superusuário** (`postgres`).

> Roles pertencem ao **servidor**, não ao banco: valem para todos os bancos e não somem com `DROP SCHEMA`. Por isso, cada arquivo do DCL termina com um bloco **Limpar** que remove o que ele criou.

---

## Criar

```sql
CREATE ROLE analista;                                  -- sem LOGIN: não consegue conectar
CREATE ROLE bruno LOGIN PASSWORD 'troque-esta-senha';
CREATE USER diego PASSWORD 'troque-esta-senha';        -- USER = ROLE com LOGIN

-- com atributos
CREATE ROLE carla
    LOGIN
    PASSWORD 'troque-esta-senha'
    CREATEDB                       -- pode criar bancos
    CREATEROLE                     -- pode criar outras roles
    CONNECTION LIMIT 5             -- no máximo 5 conexões ao mesmo tempo
    VALID UNTIL '2027-12-31';      -- a senha expira nessa data
```

| Atributo | Permite |
|---|---|
| `LOGIN` | conectar no servidor |
| `SUPERUSER` | tudo, ignorando qualquer permissão (use o mínimo possível) |
| `CREATEDB` | criar bancos |
| `CREATEROLE` | criar, alterar e apagar outras roles |
| `REPLICATION` | conexões de replicação |
| `BYPASSRLS` | ignorar Row-Level Security (arquivo 06) |

---

## Listar

No psql: `\du`.

```sql
SELECT rolname, rolcanlogin, rolsuper, rolcreatedb, rolcreaterole,
       rolconnlimit, rolvaliduntil
FROM pg_roles
WHERE rolname IN ('analista', 'bruno', 'diego', 'carla')
ORDER BY rolname;
```

Resultado:

```text
 rolname  | rolcanlogin | rolsuper | rolcreatedb | rolcreaterole | rolconnlimit |     rolvaliduntil      
----------+-------------+----------+-------------+---------------+--------------+------------------------
 analista | f           | f        | f           | f             |           -1 | 
 bruno    | t           | f        | f           | f             |           -1 | 
 carla    | t           | f        | t           | t             |            5 | 2027-12-31 00:00:00+00
 diego    | t           | f        | f           | f             |           -1 | 
(4 rows)
```

A senha nunca fica em texto puro: o Postgres guarda um hash SCRAM.

```sql
SELECT rolname, left(rolpassword, 20) || '...' AS senha_guardada
FROM pg_authid
WHERE rolname = 'bruno';
```

Resultado:

```text
 rolname |     senha_guardada      
---------+-------------------------
 bruno   | SCRAM-SHA-256$4096:V...
(1 row)
```

No psql, prefira `\password bruno`: a senha é digitada sem aparecer na tela nem no histórico.

---

## Alterar

```sql
ALTER ROLE analista LOGIN PASSWORD 'outra-senha';   -- passa a poder conectar
ALTER ROLE bruno CONNECTION LIMIT 2;
ALTER ROLE bruno VALID UNTIL 'infinity';            -- senha sem validade
ALTER ROLE carla NOCREATEDB;                        -- tira um atributo
ALTER ROLE diego NOLOGIN;                           -- bloqueia sem apagar (ex.: férias)
ALTER ROLE analista RENAME TO analista_bi;

SELECT rolname, rolcanlogin, rolcreatedb, rolconnlimit, rolvaliduntil
FROM pg_roles
WHERE rolname IN ('analista_bi', 'bruno', 'diego', 'carla')
ORDER BY rolname;
```

Resultado:

```text
   rolname   | rolcanlogin | rolcreatedb | rolconnlimit |     rolvaliduntil      
-------------+-------------+-------------+--------------+------------------------
 analista_bi | t           | f           |           -1 | 
 bruno       | t           | f           |            2 | infinity
 carla       | t           | f           |            5 | 2027-12-31 00:00:00+00
 diego       | f           | f           |           -1 | 
(4 rows)
```

---

## Configurações por role

Valores aplicados automaticamente quando a role **conecta**.

```sql
ALTER ROLE bruno SET search_path TO loja, public;
ALTER ROLE bruno SET statement_timeout = '30s';          -- consulta mais longa é cancelada
ALTER ROLE bruno IN DATABASE loja SET work_mem = '16MB';  -- só quando conectar no banco loja

SELECT r.rolname, d.datname AS banco, s.setconfig AS configuracoes
FROM pg_db_role_setting s
JOIN pg_roles r          ON r.oid = s.setrole
LEFT JOIN pg_database d  ON d.oid = s.setdatabase
WHERE r.rolname = 'bruno';
```

Resultado:

```text
 rolname | banco |                   configuracoes                    
---------+-------+----------------------------------------------------
 bruno   |       | {"search_path=loja, public",statement_timeout=30s}
 bruno   | loja  | {work_mem=16MB}
(2 rows)
```

```sql
ALTER ROLE bruno RESET statement_timeout;   -- remove uma configuração
```

---

## Quem sou eu: SET ROLE

`SET ROLE` faz a sessão agir como outra role, sem reconectar. É assim que os próximos arquivos testam cada perfil. `session_user` continua sendo quem conectou.

```sql
SELECT current_user, session_user;

SET ROLE bruno;
SELECT current_user, session_user;
```

Resultado:

```text
 current_user | session_user 
--------------+--------------
 postgres     | postgres
(1 row)

 current_user | session_user 
--------------+--------------
 bruno        | postgres
(1 row)
```

Uma role nova não tem permissão em nada:

```sql
SELECT count(*) FROM loja.clientes;   -- falha: sem permissão no schema
```

Resultado:

```text
ERROR:  permission denied for schema loja
LINE 1: SELECT count(*) FROM loja.clientes;
                             ^
```

Sem o nome do schema, o erro é outro: o Postgres ignora no `search_path` os schemas que a role não pode usar.

```sql
SELECT count(*) FROM clientes;
```

Resultado:

```text
ERROR:  relation "clientes" does not exist
LINE 1: SELECT count(*) FROM clientes;
                             ^
```

```sql
RESET ROLE;            -- volta a ser quem conectou
SELECT current_user;
```

Resultado:

```text
 current_user 
--------------
 postgres
(1 row)
```

As permissões estão no arquivo 02.

---

## Apagar

```sql
DROP ROLE diego;
DROP ROLE IF EXISTS diego;   -- já não existe: só avisa
```

Resultado:

```text
NOTICE:  role "diego" does not exist, skipping
```

Uma role que é dona de objetos ou que recebeu permissões não pode ser apagada direto: o arquivo 05 mostra como resolver.

---

## Limpar

```sql
DROP ROLE analista_bi, bruno, carla;
```
