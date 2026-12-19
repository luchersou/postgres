# 07 — Consultar permissões

Como descobrir quem pode o quê. Útil para conferir uma configuração e para auditoria.

Primeiro, um cenário pequeno para consultar:

```sql
CREATE ROLE leitura  NOLOGIN;
CREATE ROLE analista LOGIN;
CREATE ROLE app_loja LOGIN CONNECTION LIMIT 20;
GRANT leitura TO analista;

GRANT USAGE ON SCHEMA loja TO leitura, app_loja;
GRANT SELECT ON produtos, categorias, pedidos TO leitura;
GRANT SELECT (id, nome, cargo) ON funcionarios TO leitura;
GRANT SELECT, INSERT, UPDATE ON pedidos, itens_pedido TO app_loja;
GRANT SELECT ON clientes, produtos TO app_loja WITH GRANT OPTION;
```

---

## Perguntas diretas: has_*_privilege

Devolvem `true` ou `false`, já considerando grupos e herança.

```sql
SELECT has_table_privilege('analista', 'loja.produtos', 'SELECT')                AS analista_le_produtos,
       has_table_privilege('analista', 'loja.clientes', 'SELECT')                AS analista_le_clientes,
       has_column_privilege('analista', 'loja.funcionarios', 'salario', 'SELECT') AS analista_ve_salario,
       has_schema_privilege('app_loja', 'loja', 'USAGE')                         AS app_usa_schema,
       has_database_privilege('analista', 'loja', 'CONNECT')                     AS analista_conecta,
       pg_has_role('analista', 'leitura', 'MEMBER')                             AS analista_em_leitura;
```

Resultado:

```text
 analista_le_produtos | analista_le_clientes | analista_ve_salario | app_usa_schema | analista_conecta | analista_em_leitura 
----------------------+----------------------+---------------------+----------------+------------------+---------------------
 t                    | f                    | f                   | t              | t                | t
(1 row)
```

---

## Matriz: o que cada role pode em cada tabela

```sql
SELECT t.tablename AS tabela,
       has_table_privilege('analista', 'loja.' || t.tablename, 'SELECT') AS analista_select,
       has_table_privilege('app_loja', 'loja.' || t.tablename, 'SELECT') AS app_select,
       has_table_privilege('app_loja', 'loja.' || t.tablename, 'INSERT') AS app_insert,
       has_table_privilege('app_loja', 'loja.' || t.tablename, 'DELETE') AS app_delete
FROM pg_tables t
WHERE t.schemaname = 'loja'
ORDER BY t.tablename;
```

Resultado:

```text
    tabela    | analista_select | app_select | app_insert | app_delete 
--------------+-----------------+------------+------------+------------
 categorias   | t               | f          | f          | f
 clientes     | f               | t          | f          | f
 funcionarios | f               | f          | f          | f
 itens_pedido | f               | t          | t          | f
 pagamentos   | f               | f          | f          | f
 pedidos      | t               | t          | t          | f
 produtos     | t               | t          | f          | f
(7 rows)
```

`funcionarios` aparece `false` para o analista: ele tem `SELECT` só em algumas colunas, não na tabela inteira.

---

## Todas as permissões concedidas

`information_schema.role_table_grants` lista uma linha por permissão (mostra só as concedidas **diretamente** à role, não as herdadas).

```sql
SELECT grantee, table_name, string_agg(privilege_type, ', ' ORDER BY privilege_type) AS permissoes,
       bool_or(is_grantable = 'YES') AS pode_repassar
FROM information_schema.role_table_grants
WHERE table_schema = 'loja'
  AND grantee IN ('leitura', 'app_loja')
GROUP BY grantee, table_name
ORDER BY grantee, table_name;
```

Resultado:

```text
 grantee  |  table_name  |       permissoes       | pode_repassar 
----------+--------------+------------------------+---------------
 app_loja | clientes     | SELECT                 | t
 app_loja | itens_pedido | INSERT, SELECT, UPDATE | f
 app_loja | pedidos      | INSERT, SELECT, UPDATE | f
 app_loja | produtos     | SELECT                 | t
 leitura  | categorias   | SELECT                 | f
 leitura  | pedidos      | SELECT                 | f
 leitura  | produtos     | SELECT                 | f
(7 rows)
```

Permissões por coluna:

```sql
SELECT grantee, table_name, column_name, privilege_type
FROM information_schema.column_privileges
WHERE table_schema = 'loja'
  AND table_name = 'funcionarios'
  AND grantee = 'leitura'
ORDER BY column_name;
```

Resultado:

```text
 grantee |  table_name  | column_name | privilege_type 
---------+--------------+-------------+----------------
 leitura | funcionarios | cargo       | SELECT
 leitura | funcionarios | id          | SELECT
 leitura | funcionarios | nome        | SELECT
(3 rows)
```

---

## Direto do catálogo: aclexplode

`relacl` guarda as permissões no formato compacto do `\dp`. `aclexplode` abre em linhas:

```sql
SELECT c.relname                     AS tabela,
       a.grantee::regrole            AS para,
       a.privilege_type              AS permissao,
       a.grantor::regrole            AS concedido_por,
       a.is_grantable                AS pode_repassar
FROM pg_class c
CROSS JOIN LATERAL aclexplode(c.relacl) AS a
WHERE c.relnamespace = 'loja'::regnamespace
  AND c.relname IN ('clientes', 'produtos')
  AND a.grantee <> c.relowner           -- tira o próprio dono
ORDER BY tabela, para, permissao;
```

Resultado:

```text
  tabela  |   para   | permissao | concedido_por | pode_repassar 
----------+----------+-----------+---------------+---------------
 clientes | app_loja | SELECT    | postgres      | t
 produtos | leitura  | SELECT    | postgres      | f
 produtos | app_loja | SELECT    | postgres      | t
(3 rows)
```

---

## Roles: atributos e grupos

```sql
SELECT r.rolname                          AS role,
       r.rolcanlogin                      AS login,
       r.rolconnlimit                     AS limite_conexoes,
       array(SELECT g.rolname
             FROM pg_auth_members m
             JOIN pg_roles g ON g.oid = m.roleid
             WHERE m.member = r.oid)      AS grupos
FROM pg_roles r
WHERE r.rolname IN ('leitura', 'analista', 'app_loja')
ORDER BY r.rolname;
```

Resultado:

```text
   role   | login | limite_conexoes |  grupos   
----------+-------+-----------------+-----------
 analista | t     |              -1 | {leitura}
 app_loja | t     |              20 | {}
 leitura  | f     |              -1 | {}
(3 rows)
```

---

## Permissões em schemas e bancos

```sql
SELECT nspname AS schema, nspacl AS permissoes
FROM pg_namespace
WHERE nspname = 'loja';

SELECT datname AS banco, datacl AS permissoes
FROM pg_database
WHERE datname = 'loja';
```

Resultado:

```text
 schema |                          permissoes                           
--------+---------------------------------------------------------------
 loja   | {postgres=UC/postgres,leitura=U/postgres,app_loja=U/postgres}
(1 row)

 banco |              permissoes              
-------+--------------------------------------
 loja  | {=Tc/postgres,postgres=CTc/postgres}
(1 row)
```

`datacl` vazio (`NULL`) significa "permissões padrão". Depois de qualquer `GRANT`/`REVOKE` no banco, elas passam a ficar gravadas: `=Tc/postgres` é o mesmo padrão escrito por extenso (`PUBLIC` pode criar tabelas temporárias, `T`, e conectar, `c`).

---

## Comandos do psql

| Comando | Mostra |
|---|---|
| `\du` | roles e atributos |
| `\dp tabela` | permissões de uma tabela (e de colunas e políticas) |
| `\dn+` | schemas e permissões |
| `\l` | bancos e permissões |
| `\ddp` | permissões padrão (`ALTER DEFAULT PRIVILEGES`) |
| `\drds` | configurações por role (`ALTER ROLE ... SET`) |

---

## Limpar

```sql
DROP OWNED BY leitura, app_loja;
DROP ROLE analista, app_loja, leitura;
```
