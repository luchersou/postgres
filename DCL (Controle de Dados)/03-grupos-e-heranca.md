# 03 — Grupos e herança

Em vez de dar permissões usuário por usuário, dê permissões a um **grupo** (uma role sem `LOGIN`) e coloque os usuários dentro dele. Entrou alguém novo na equipe? Um `GRANT` só.

---

## Criar os grupos e dar permissões a eles

```sql
CREATE ROLE leitura       NOLOGIN;   -- relatórios: só lê
CREATE ROLE equipe_vendas NOLOGIN;   -- vendedores

GRANT USAGE ON SCHEMA loja TO leitura, equipe_vendas;

GRANT SELECT ON ALL TABLES IN SCHEMA loja TO leitura;

GRANT SELECT ON clientes, produtos TO equipe_vendas;
GRANT SELECT, INSERT, UPDATE ON pedidos, itens_pedido TO equipe_vendas;
```

---

## Colocar usuários nos grupos

```sql
CREATE ROLE bruno    LOGIN;
CREATE ROLE diego    LOGIN;
CREATE ROLE analista LOGIN;

GRANT equipe_vendas TO bruno, diego;
GRANT leitura TO analista;
```

O Bruno herda as permissões do grupo:

```sql
SET ROLE bruno;
SELECT id, status FROM pedidos ORDER BY id;
```

Resultado:

```text
 id |  status   
----+-----------
  1 | entregue
  2 | pago
  3 | enviado
  4 | pendente
  5 | cancelado
(5 rows)
```

Mas não o que o grupo não tem:

```sql
SELECT nome, salario FROM funcionarios;
```

Resultado:

```text
ERROR:  permission denied for table funcionarios
```

```sql
RESET ROLE;
```

---

## Grupo dentro de grupo

A gerência tem tudo o que leitura e vendas têm, mais o acesso a funcionários.

```sql
CREATE ROLE gerencia NOLOGIN;
GRANT leitura, equipe_vendas TO gerencia;

CREATE ROLE carla LOGIN;
GRANT gerencia TO carla;

SET ROLE carla;
SELECT nome, salario FROM funcionarios ORDER BY salario DESC;   -- veio de leitura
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

Quem é membro de quem:

```sql
SELECT grupo.rolname AS grupo,
       membro.rolname AS membro,
       m.admin_option,
       m.inherit_option,
       m.set_option
FROM pg_auth_members m
JOIN pg_roles grupo  ON grupo.oid  = m.roleid
JOIN pg_roles membro ON membro.oid = m.member
WHERE grupo.rolname IN ('leitura', 'equipe_vendas', 'gerencia')
ORDER BY grupo, membro;
```

Resultado:

```text
     grupo     |  membro  | admin_option | inherit_option | set_option 
---------------+----------+--------------+----------------+------------
 equipe_vendas | bruno    | f            | t              | t
 equipe_vendas | diego    | f            | t              | t
 equipe_vendas | gerencia | f            | t              | t
 gerencia      | carla    | f            | t              | t
 leitura       | analista | f            | t              | t
 leitura       | gerencia | f            | t              | t
(6 rows)
```

`pg_has_role` percorre a cadeia inteira (Carla → gerencia → leitura):

```sql
SELECT pg_has_role('carla', 'leitura', 'MEMBER')       AS carla_em_leitura,
       pg_has_role('bruno', 'leitura', 'MEMBER')       AS bruno_em_leitura,
       pg_has_role('bruno', 'equipe_vendas', 'USAGE')  AS bruno_usa_vendas;
```

Resultado:

```text
 carla_em_leitura | bruno_em_leitura | bruno_usa_vendas 
------------------+------------------+------------------
 t                | f                | t
(1 row)
```

---

## NOINHERIT: permissão só sob demanda

Com `NOINHERIT`, a role **não** usa as permissões do grupo automaticamente: precisa "vestir" o grupo com `SET ROLE`. Bom para acessos sensíveis, que devem ser usados de propósito.

```sql
CREATE ROLE elisa LOGIN NOINHERIT;
GRANT leitura TO elisa;

SET ROLE elisa;
SELECT count(*) FROM produtos;          -- não herdou: falha
```

Resultado:

```text
ERROR:  relation "produtos" does not exist
LINE 1: SELECT count(*) FROM produtos;
                             ^
```

O erro diz "não existe" porque a Elisa não herdou nem o `USAGE` no schema: o Postgres ignora o schema `loja` no `search_path` dela.

```sql
SET ROLE leitura;                        -- a Elisa assume o grupo
SELECT count(*) AS produtos FROM produtos;
RESET ROLE;
```

Resultado:

```text
 produtos 
----------
        6
(1 row)
```

A partir do PG16, isso é escolhido em cada `GRANT`:

```sql
GRANT leitura TO diego WITH INHERIT FALSE;   -- Diego não herda leitura...
GRANT leitura TO bruno WITH SET FALSE;       -- Bruno herda, mas não pode SET ROLE leitura

SELECT membro.rolname AS membro, m.inherit_option, m.set_option
FROM pg_auth_members m
JOIN pg_roles membro ON membro.oid = m.member
WHERE m.roleid = 'leitura'::regrole
ORDER BY membro;
```

Resultado:

```text
  membro  | inherit_option | set_option 
----------+----------------+------------
 analista | t              | t
 bruno    | t              | f
 diego    | f              | t
 elisa    | f              | t
 gerencia | t              | t
(5 rows)
```

---

## ADMIN OPTION: quem pode administrar o grupo

Com `ADMIN OPTION`, a Carla pode adicionar e remover membros de `equipe_vendas` sem ser superusuária.

```sql
GRANT equipe_vendas TO carla WITH ADMIN OPTION;

SET ROLE carla;
GRANT equipe_vendas TO elisa;      -- funciona
GRANT leitura TO elisa;            -- falha: não é admin de leitura
```

Resultado:

```text
ERROR:  permission denied to grant role "leitura"
DETAIL:  Only roles with the ADMIN option on role "leitura" may grant this role.
```

```sql
RESET ROLE;
```

---

## Tirar do grupo

```sql
REVOKE equipe_vendas FROM diego;

SELECT pg_has_role('diego', 'equipe_vendas', 'MEMBER') AS diego_ainda_vende;
```

Resultado:

```text
 diego_ainda_vende 
-------------------
 f
(1 row)
```

---

## Roles prontas do Postgres

O Postgres já vem com grupos para tarefas comuns. Os mais úteis:

| Role | Permite |
|---|---|
| `pg_read_all_data` | ler todas as tabelas de todos os schemas |
| `pg_write_all_data` | inserir, alterar e apagar em todas as tabelas |
| `pg_monitor` | ver estatísticas e atividade do servidor |
| `pg_signal_backend` | cancelar consultas de outras sessões |
| `pg_maintain` | rodar VACUUM, ANALYZE, REINDEX em todas as tabelas |
| `pg_read_server_files` / `pg_write_server_files` | `COPY` com arquivos do servidor |

```sql
CREATE ROLE auditor LOGIN;
GRANT pg_read_all_data TO auditor;      -- sem nenhum GRANT por tabela ou schema

SET ROLE auditor;
SELECT nome, salario FROM funcionarios ORDER BY id LIMIT 2;
RESET ROLE;
```

Resultado:

```text
     nome     | salario 
--------------+---------
 Carla Mendes | 9000.00
 Bruno Costa  | 3500.00
(2 rows)
```

---

## Limpar

```sql
DROP OWNED BY leitura, equipe_vendas, gerencia;
DROP ROLE bruno, diego, analista, carla, elisa, auditor;
DROP ROLE leitura, equipe_vendas, gerencia;
```
