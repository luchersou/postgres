# Módulo 07 — Row-Level Security e multi-tenancy

O lab é um SaaS multi-tenant: 200 negócios dividem as mesmas tabelas, separados pela coluna `tenant_id`. Este
módulo mostra como fazer o **banco** garantir esse isolamento com Row-Level Security (RLS), em vez de confiar
que cada consulta da aplicação lembre do `WHERE tenant_id = ...`. Inclui o padrão usado pelo Supabase.

**Antes de começar:**

```bash
docker compose exec db psql -U postgres -d lab -f /sql/reset.sql
```

> **Depende de versão:** RLS existe desde o 9.5; políticas `RESTRICTIVE` desde o 10; `security_invoker` em views
> desde o **15**. Os nomes `InitPlan expr_1` / `exists_1` no `EXPLAIN` são do PG 18+ (antes: `InitPlan 1`).

---

## 1. O problema: o filtro esquecido

A grosso modo: em multi-tenancy com tabela compartilhada, **toda** consulta precisa do filtro de tenant. Basta
uma esquecida para vazar dados de um cliente para outro.

```sql
SELECT c.tenant_id, count(*) FROM customers c WHERE c.name = 'Isabela Soares' GROUP BY 1 ORDER BY 1 LIMIT 5;
```
```
 tenant_id | count
-----------+-------
         1 |     5
         2 |     1
         3 |     2
         5 |     1
        10 |     2
```

Uma busca "por nome" sem `tenant_id` devolve clientes de vários negócios. Num endpoint de API, isso é um
incidente de segurança. Com RLS, o banco acrescenta o filtro sozinho, em toda consulta, de todo cliente
(aplicação, ORM, script, BI).

### 1.1 Quem está sujeito ao RLS

```sql
SELECT rolname, rolsuper, rolbypassrls FROM pg_roles WHERE rolname IN ('postgres', 'app_user');
```
```
 rolname  | rolsuper | rolbypassrls
----------+----------+--------------
 postgres | t        | t
 app_user | f        | f
```

RLS **não se aplica** a superusuários, a roles com `BYPASSRLS` e ao **dono da tabela** (a menos que a tabela
tenha `FORCE ROW LEVEL SECURITY`). O usuário `postgres` do lab é superusuário e dono de tudo. Por isso a
aplicação precisa de uma role própria, sem esses poderes:

```sql
CREATE ROLE app_user NOLOGIN;
GRANT USAGE ON SCHEMA public TO app_user;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO app_user;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO app_user;
```

Nos exemplos, `SET ROLE app_user` faz a sessão agir como essa role, e `RESET ROLE` volta ao `postgres`. Em
produção, a aplicação conecta direto com um usuário assim (com `LOGIN` e senha).

---

## 2. Ligando o RLS

```sql
ALTER TABLE customers ENABLE ROW LEVEL SECURITY;
SELECT count(*) AS as_owner FROM customers;      -- 158731 (dono: RLS não se aplica)
SET ROLE app_user;
SELECT count(*) AS as_app_user FROM customers;   -- 0
RESET ROLE;
```

RLS ligado **sem nenhuma política** = nenhuma linha visível (*default deny*). É o comportamento seguro: esquecer
de criar a política fecha o acesso, em vez de abri-lo.

### 2.1 A primeira política

Como o banco sabe qual é o tenant da requisição? A aplicação informa por um **parâmetro de sessão** customizado
(qualquer nome com ponto, como `app.tenant_id`), lido com `current_setting`:

```sql
CREATE POLICY tenant_isolation ON customers
  USING (tenant_id = current_setting('app.tenant_id')::bigint);
```
```sql
SET ROLE app_user;
SELECT count(*) FROM customers;
```
```
ERROR:  unrecognized configuration parameter "app.tenant_id"
```
```sql
SET app.tenant_id = '2';
SELECT count(*), min(tenant_id), max(tenant_id) FROM customers;   -- 988 | 2 | 2
SELECT count(*) FROM customers WHERE tenant_id = 3;               -- 0
SELECT id, name FROM customers WHERE id = 35854;                  -- (0 rows): é do tenant 3
```

A política vira um filtro invisível somado a toda consulta. Pedir explicitamente outro tenant, ou um id de outro
tenant, simplesmente não encontra nada.

### 2.2 Parâmetro ausente: `NULL` × string vazia

O erro acima (parâmetro não definido) quebraria qualquer requisição sem tenant. Com `current_setting(nome, true)`
(*missing_ok*), um parâmetro ausente vira `NULL`, e `tenant_id = NULL` não é verdadeiro para nenhuma linha:

```sql
-- sessão nova, política recriada com current_setting('app.tenant_id', true)
SET ROLE app_user;
SELECT current_setting('app.tenant_id', true) IS NULL AS is_null;   -- t
SELECT count(*) AS fresh_session FROM customers;                     -- 0
```

Mas há uma pegadinha. Depois que o parâmetro foi definido **uma vez** na sessão, `RESET` não o apaga: ele volta a
ser uma **string vazia**:

```sql
SET app.tenant_id = '2';
RESET app.tenant_id;
SELECT current_setting('app.tenant_id', true) = '' AS is_empty_string;   -- t
SELECT count(*) FROM customers;
```
```
ERROR:  invalid input syntax for type bigint: ""
```

`''::bigint` é um erro. A forma robusta trata os dois casos com `nullif`, e uma função dá nome à regra:

```sql
CREATE FUNCTION current_tenant_id() RETURNS bigint
LANGUAGE sql STABLE
AS $$ SELECT nullif(current_setting('app.tenant_id', true), '')::bigint $$;

ALTER POLICY tenant_isolation ON customers USING (tenant_id = current_tenant_id());
```

Agora, sem tenant definido (ausente ou vazio), o resultado é sempre **zero linhas, sem erro**: o sistema
*falha fechado*.

### 2.3 Escrita: `USING` e `WITH CHECK`

| Cláusula | Vale para | Pergunta |
|---|---|---|
| `USING` | `SELECT`, e as linhas que `UPDATE`/`DELETE` podem **alcançar** | "esta linha existente é visível?" |
| `WITH CHECK` | linhas que `INSERT`/`UPDATE` vão **gravar** | "esta linha nova é permitida?" |

Sem `WITH CHECK` explícito, o `USING` é usado nos dois papéis. Com o tenant 2:

```sql
INSERT INTO customers (tenant_id, name) VALUES (3, 'Cliente de outro tenant');
```
```
ERROR:  new row violates row-level security policy for table "customers"
```
```sql
INSERT INTO customers (tenant_id, name) VALUES (2, 'Cliente do tenant 2') RETURNING id, tenant_id;   -- ok
UPDATE customers SET tenant_id = 3 WHERE name = 'Cliente do tenant 2';
```
```
ERROR:  new row violates row-level security policy for table "customers"
```
```sql
UPDATE customers SET name = 'x' WHERE id = 35854;           -- UPDATE 0 (linha do tenant 3: invisível)
DELETE FROM customers WHERE name = 'Cliente do tenant 2';   -- DELETE 1
```

Não dá para criar linhas em outro tenant, nem "mover" uma linha para outro tenant, e `UPDATE`/`DELETE` em linhas
invisíveis afetam 0 linhas, sem erro (não revelam que a linha existe).

Políticas podem ser separadas por comando (`FOR SELECT`, `FOR INSERT`, `FOR UPDATE`, `FOR DELETE`), por exemplo
para deixar ler mas não apagar. Sem `FOR`, a política vale para todos (`ALL`).

---

## 3. RLS no plano de execução

```sql
SET ROLE app_user;
SET app.tenant_id = '2';
EXPLAIN (COSTS OFF) SELECT id, name FROM customers WHERE name LIKE 'Isabela%';
```
```
 Gather
   Workers Planned: 1
   ->  Parallel Seq Scan on customers
         Filter: ((tenant_id = (current_setting('app.tenant_id'::text, true))::bigint) AND (name ~~ 'Isabela%'::text))
```

(Plano obtido antes da troca pela função `current_tenant_id()`, que é expandida no plano da mesma forma.) A
política aparece como um filtro a mais. Por isso as regras de desempenho são as de sempre: **`tenant_id`
precisa de índice** (em tabelas grandes, normalmente como primeira coluna de índices compostos, módulo 02):

```sql
CREATE INDEX customers_tenant_id_idx ON customers (tenant_id);
```
```
 Bitmap Heap Scan on customers (actual time=0.695..1.678 rows=26.00 loops=1)
   Recheck Cond: (tenant_id = (current_setting('app.tenant_id'::text, true))::bigint)
   Filter: (name ~~ 'Isabela%'::text)
   Rows Removed by Filter: 962
   ->  Bitmap Index Scan on customers_tenant_id_idx (actual time=0.267..0.268 rows=988.00 loops=1)
         Index Cond: (tenant_id = (current_setting('app.tenant_id'::text, true))::bigint)
 Execution Time: 1.907 ms
```

Num seq scan, a expressão da política é calculada **para cada linha**; se ela for cara, o custo multiplica. A
seção 6.1 mede isso.

---

## 4. Uma política por tabela, e papéis dentro do tenant

### 4.1 Aplicando em todas as tabelas

Toda tabela com `tenant_id` recebe a mesma política. `\gexec` (psql) executa cada linha de resultado como um
comando:

```sql
SELECT format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY', t),
       format('CREATE POLICY tenant_isolation ON %I AS RESTRICTIVE USING (tenant_id = current_tenant_id())', t)
FROM unnest(ARRAY['users', 'services', 'appointments', 'payments', 'audit_logs']) AS t \gexec

ALTER TABLE tenants ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON tenants USING (id = current_tenant_id());

SELECT tablename, policyname, permissive, cmd, qual FROM pg_policies ORDER BY tablename;
```
```
  tablename   |    policyname    | permissive  | cmd |               qual
--------------+------------------+-------------+-----+-----------------------------------
 appointments | tenant_isolation | RESTRICTIVE | ALL | (tenant_id = current_tenant_id())
 audit_logs   | tenant_isolation | RESTRICTIVE | ALL | (tenant_id = current_tenant_id())
 customers    | tenant_isolation | PERMISSIVE  | ALL | (tenant_id = current_tenant_id())
 payments     | tenant_isolation | RESTRICTIVE | ALL | (tenant_id = current_tenant_id())
 services     | tenant_isolation | RESTRICTIVE | ALL | (tenant_id = current_tenant_id())
 tenants      | tenant_isolation | PERMISSIVE  | ALL | (id = current_tenant_id())
 users        | tenant_isolation | RESTRICTIVE | ALL | (tenant_id = current_tenant_id())
```

### 4.2 Permissive × restrictive

Quando uma tabela tem várias políticas:

- as **permissive** se combinam com **OU** (basta uma permitir);
- as **restrictive** se combinam com **E** (todas precisam permitir);
- o resultado final é `(permissive1 OR permissive2 ...) AND restrictive1 AND restrictive2 ...`.

Por isso uma tabela só com políticas restrictive não mostra nada:

```sql
SET ROLE app_user;
SET app.tenant_id = '2';
SELECT count(*) AS appointments_no_permissive FROM appointments;   -- 0
```

O desenho que isso permite: **o isolamento de tenant é restrictive** (nenhuma outra política consegue
afrouxá-lo) e as regras de acesso **dentro** do tenant são permissive. Nas tabelas em que todos do tenant veem
tudo, uma permissive que libera tudo:

```sql
CREATE POLICY all_rows ON users      AS PERMISSIVE USING (true);
CREATE POLICY all_rows ON services   AS PERMISSIVE USING (true);
CREATE POLICY all_rows ON payments   AS PERMISSIVE USING (true);
CREATE POLICY all_rows ON audit_logs AS PERMISSIVE USING (true);
```

Em `appointments`: donos e admins veem a agenda inteira do tenant; profissionais (`staff`), só a própria. O
usuário logado chega por outro parâmetro, `app.user_id`:

```sql
CREATE FUNCTION current_app_user_id() RETURNS bigint
LANGUAGE sql STABLE
AS $$ SELECT nullif(current_setting('app.user_id', true), '')::bigint $$;

CREATE POLICY managers_see_all ON appointments AS PERMISSIVE
  USING (EXISTS (SELECT 1 FROM users u WHERE u.id = current_app_user_id() AND u.role IN ('owner', 'admin')));
CREATE POLICY staff_see_own ON appointments AS PERMISSIVE
  USING (staff_id = current_app_user_id());
```
```sql
SET ROLE app_user;
SET app.tenant_id = '2';
SET app.user_id = '104';   -- Eduarda, admin do tenant 2
SELECT count(*) FROM appointments;                             -- 8850
SET app.user_id = '105';   -- Felipe, staff do tenant 2
SELECT count(*), count(DISTINCT staff_id) FROM appointments;   -- 694 | 1
UPDATE appointments SET notes = 'x' WHERE id = 1257392;        -- UPDATE 0 (agendamento de outra profissional)
SET app.user_id = '18';    -- usuário do tenant 1, com o tenant 2 na sessão
SELECT count(*) FROM appointments;                             -- 0
```

O último caso mostra as camadas trabalhando juntas: o usuário 18 não existe para o tenant 2 (a política de
`users` o esconde dentro do `EXISTS`), e nenhum agendamento do tenant 2 tem `staff_id = 18`. O plano:

```
 Aggregate
   InitPlan exists_1
     ->  Index Scan using users_pkey on users u
           Index Cond: (id = (NULLIF(current_setting('app.user_id'::text, true), ''::text))::bigint)
           Filter: ((tenant_id = (NULLIF(current_setting('app.tenant_id'::text, true), ''::text))::bigint) AND (role = ANY ('{owner,admin}'::user_role[])))
   ->  Seq Scan on appointments
         Filter: (((staff_id = (NULLIF(...app.user_id...))::bigint) OR (InitPlan exists_1).col1) AND (tenant_id = (NULLIF(...app.tenant_id...))::bigint))
```

`(staff_see_own OR managers_see_all) AND tenant_isolation`, exatamente a fórmula. O `EXISTS` sem referência à
linha virou InitPlan (uma consulta a `users`, não uma por agendamento), e o RLS de `users` foi aplicado dentro
dele: políticas são avaliadas com as permissões de quem consulta.

---

## 5. Pool de conexões: `SET` × `SET LOCAL`

Com pool (módulo 09), a mesma conexão atende requisições de tenants diferentes, uma depois da outra. Um `SET`
comum vale para a **sessão** inteira, ou seja, para as próximas requisições também:

```sql
SET ROLE app_user;
SET app.tenant_id = '2';                -- requisição 1, tenant 2
SELECT count(*) FROM customers;         -- 988
-- requisição 2, do tenant 3, numa versão do código que esqueceu de definir o tenant:
SELECT count(*) FROM customers;         -- 988  ← dados do tenant 2!
RESET ROLE;
SELECT current_setting('app.tenant_id', true);   -- 2: nem o RESET ROLE limpa
```

Com `set_config(nome, valor, true)` (equivalente a `SET LOCAL`), o valor vale **só até o fim da transação**:

```sql
RESET app.tenant_id;              -- limpa o SET de sessão do exemplo anterior
SET ROLE app_user;
BEGIN;
SELECT set_config('app.tenant_id', '2', true);
SELECT count(*) FROM customers;   -- 988
COMMIT;
BEGIN;                            -- requisição seguinte, tenant esquecido
SELECT count(*) FROM customers;   -- 0
COMMIT;
```

Regra: **cada requisição abre uma transação e define o contexto com `set_config(..., true)` dentro dela.** É o
que o PostgREST (a API do Supabase) faz em toda requisição. `set_config` é uma função, então aceita parâmetros
(`SELECT set_config('app.tenant_id', $1, true)`), ao contrário de `SET`.

---

## 6. O modelo do Supabase

O Supabase expõe o banco por uma API (PostgREST) e usa RLS como camada de autorização:

| Elemento | No Supabase | Equivalente neste módulo |
|---|---|---|
| Role das requisições sem login | `anon` | `app_user` sem contexto (falha fechado) |
| Role das requisições com login | `authenticated` | `app_user` |
| Role de backend/admin | `service_role`, com `BYPASSRLS` | `postgres` |
| Contexto da requisição | JWT do usuário em `request.jwt.claims` (por transação) | `app.tenant_id`, `app.user_id` |
| Funções de leitura | `auth.uid()`, `auth.jwt()` | `current_app_user_id()`, `current_tenant_id()` |

Uma política típica no Supabase para multi-tenancy lê o tenant de uma *claim* do JWT (ou busca o tenant do
usuário numa tabela de membros) e segue as mesmas regras deste módulo: isolamento em toda tabela, índice em
`tenant_id`. A chave `service_role` ignora todo o RLS: ela nunca pode chegar ao navegador.

### 6.1 Desempenho: avaliada uma vez ou em cada linha?

No Supabase, o JWT fica guardado como **texto JSON** num parâmetro. Simulando, e simplificando `appointments`
para medir só o isolamento:

```sql
DROP POLICY managers_see_all ON appointments;
DROP POLICY staff_see_own ON appointments;
CREATE POLICY all_rows ON appointments AS PERMISSIVE USING (true);

CREATE SCHEMA auth;
CREATE FUNCTION auth.jwt() RETURNS jsonb
LANGUAGE sql STABLE
AS $$ SELECT coalesce(nullif(current_setting('request.jwt.claims', true), ''), '{}')::jsonb $$;
GRANT USAGE ON SCHEMA auth TO app_user;

ALTER POLICY tenant_isolation ON appointments USING (tenant_id = (auth.jwt() ->> 'tenant_id')::bigint);
```
```sql
-- como app_user, sem paralelismo; o tenant 1 tem 125 mil agendamentos
SET ROLE app_user;
SET max_parallel_workers_per_gather = 0;
BEGIN;
SELECT set_config('request.jwt.claims', '{"sub": "1", "tenant_id": "1", "role": "authenticated"}', true);
EXPLAIN (ANALYZE, BUFFERS OFF) SELECT count(*) FROM appointments WHERE status = 'completed';
COMMIT;
```
```
 Aggregate  (cost=61945.84..61945.85 rows=1 width=8) (actual time=1150.504..1150.506 rows=1.00 loops=1)
   ->  Seq Scan on appointments  (cost=0.00..61884.79 rows=24420 width=0) (actual time=0.181..1146.722 rows=98158.00 loops=1)
         Filter: ((tenant_id = (((COALESCE(NULLIF(current_setting('request.jwt.claims'::text, true), ''::text), '{}'::text))::jsonb ->> 'tenant_id'::text))::bigint) AND (status = 'completed'::appointment_status))
         Rows Removed by Filter: 1169774
 Execution Time: 1150.530 ms
```

A função SQL foi expandida dentro do filtro (*inlining*): ler o parâmetro, converter o texto em `jsonb` e extrair
`tenant_id` aconteceu **1,27 milhão de vezes**. Embrulhando a expressão num `SELECT`:

```sql
ALTER POLICY tenant_isolation ON appointments USING (tenant_id = (SELECT (auth.jwt() ->> 'tenant_id')::bigint));
```
```
 Aggregate  (cost=39699.18..39699.19 rows=1 width=8) (actual time=103.214..103.217 rows=1.00 loops=1)
   InitPlan expr_1
     ->  Result  (cost=0.00..0.03 rows=1 width=8) (actual time=0.016..0.017 rows=1.00 loops=1)
   ->  Seq Scan on appointments  (cost=0.00..39695.98 rows=1268 width=0) (actual time=0.375..100.072 rows=98158.00 loops=1)
         Filter: ((tenant_id = (InitPlan expr_1).col1) AND (status = 'completed'::appointment_status))
         Rows Removed by Filter: 1169774
 Execution Time: 103.264 ms
```

1.150 ms → 103 ms. O `(SELECT ...)` sem referência à linha vira um **InitPlan**: calculado uma vez, antes do
scan, e reutilizado como constante. Para comparação, a mesma contagem como superusuário, com
`WHERE tenant_id = 1` escrito à mão, levou 98 ms: com o InitPlan, o RLS praticamente não custa nada.

**Regra prática:** em políticas, embrulhe chamadas de função que não dependem da linha em `(SELECT ...)`. A
documentação de performance de RLS do Supabase recomenda exatamente isso para `auth.uid()` e `auth.jwt()`. (O
exercício 2 mede o mesmo efeito com a `current_tenant_id()`, bem mais barata.)

---

## 7. Furos comuns no isolamento

### 7.1 Views

```sql
RESET ROLE;
CREATE VIEW customer_directory AS SELECT id, tenant_id, name, email FROM customers;
GRANT SELECT ON customer_directory TO app_user;

SET ROLE app_user;
SET app.tenant_id = '2';
SELECT count(*) AS via_table FROM customers;                                              -- 988
SELECT count(*) AS via_view, count(DISTINCT tenant_id) AS tenants FROM customer_directory;
```
```
 via_view | tenants
----------+---------
   158731 |     200
```

**Vazou tudo.** Uma view acessa as tabelas com as permissões do **dono da view** (aqui, `postgres`, que ignora
RLS), não de quem consulta. Desde o PG 15:

```sql
RESET ROLE;
ALTER VIEW customer_directory SET (security_invoker = true);
SET ROLE app_user;   -- tenant 2 continua definido
SELECT count(*) AS via_view_invoker, count(DISTINCT tenant_id) AS tenants FROM customer_directory;   -- 988 | 1
```

Crie views sobre tabelas com RLS sempre com `WITH (security_invoker = true)`. O mesmo vale para funções
`SECURITY DEFINER`: elas rodam como o dono e ignoram o RLS de quem chama.

### 7.2 Outros pontos

- **Dono e superusuário**: migrações e jobs que rodam como dono da tabela não passam pelo RLS. Se o dono também
  é usado pela aplicação, `ALTER TABLE ... FORCE ROW LEVEL SECURITY` faz o RLS valer para ele (`relforcerowsecurity`
  em `pg_class`; neste lab, `false`).
- **Constraints revelam existência**: uma `UNIQUE` global (não por tenant) faz o `INSERT` falhar quando outro
  tenant já tem o valor, contando ao usuário que ele existe. Unicidade em multi-tenant é quase sempre
  `(tenant_id, ...)`, como no módulo 05.
- **Funções em políticas** devem ser `STABLE` (ou `IMMUTABLE`) e baratas; nunca `VOLATILE` com efeitos colaterais.
- **pg_dump** como usuário sujeito a RLS falha por padrão, para não gerar um backup incompleto sem avisar
  (ver `--enable-row-security`).

---

## 8. Modelos de multi-tenancy

| Modelo | Isolamento | Operação | Quando |
|---|---|---|---|
| **Tabela compartilhada + `tenant_id` + RLS** (este lab) | lógico, garantido pelo banco | um schema, uma migração, um pool | muitos tenants pequenos e parecidos (SaaS típico) |
| **Schema por tenant** | por `search_path` | N schemas para migrar; catálogo cresce com o número de tenants | dezenas/centenas de tenants com customizações |
| **Banco por tenant** | físico | N bancos, N pools, backups separados | poucos tenants grandes, exigência contratual ou regulatória |

O tenant 1 do lab ("Rede Vida Clínicas") tem 10% dos agendamentos. Num modelo compartilhado, tenants muito
maiores que a média são candidatos a índices parciais próprios, ao particionamento (módulo 11) ou à migração
para um banco dedicado.

---

## 9. Armadilhas comuns

1. Testar o RLS como superusuário ou dono da tabela e achar que funciona (1.1).
2. `current_setting` sem `missing_ok`, ou sem `nullif` para a string vazia (2.2).
3. Política só com `USING` quando o `INSERT` precisa de uma regra diferente: declare `WITH CHECK` (2.3).
4. Esquecer o índice em `tenant_id` (3).
5. Só políticas restrictive: nada aparece (4.2).
6. `SET` de sessão com pool de conexões: vazamento entre requisições (5).
7. Funções na política sem `(SELECT ...)`: custo por linha (6.1).
8. Chave de backend com `BYPASSRLS` exposta no front-end (6).
9. Views sem `security_invoker` e funções `SECURITY DEFINER` (7.1).

## 10. Desfazendo o que este módulo criou

```sql
RESET ROLE;
SELECT format('DROP POLICY %I ON %I', policyname, tablename) FROM pg_policies \gexec
SELECT format('ALTER TABLE %I DISABLE ROW LEVEL SECURITY', relname)
FROM pg_class WHERE relrowsecurity AND relnamespace = 'public'::regnamespace \gexec
DROP VIEW IF EXISTS customer_directory;
DROP FUNCTION IF EXISTS current_tenant_id(), current_app_user_id();
DROP SCHEMA IF EXISTS auth CASCADE;
DROP INDEX IF EXISTS customers_tenant_id_idx;
DROP OWNED BY app_user;   -- remove os GRANTs dados à role
DROP ROLE IF EXISTS app_user;
```

O cliente inserido na seção 2.3 foi apagado logo em seguida; só a sequência avançou.

## 11. Documentação oficial

- [Row security policies](https://www.postgresql.org/docs/current/ddl-rowsecurity.html) ·
  [CREATE POLICY](https://www.postgresql.org/docs/current/sql-createpolicy.html)
- [current_setting / set_config](https://www.postgresql.org/docs/current/functions-admin.html#FUNCTIONS-ADMIN-SET) ·
  [SET (LOCAL)](https://www.postgresql.org/docs/current/sql-set.html)
- [CREATE VIEW (`security_invoker`)](https://www.postgresql.org/docs/current/sql-createview.html)
- [Roles and privileges](https://www.postgresql.org/docs/current/user-manag.html)
- Supabase: [Row Level Security](https://supabase.com/docs/guides/database/postgres/row-level-security)
  (inclui a seção de performance com `(select auth.uid())`)

## 12. Exercícios

[exercises/07-rls-multi-tenancy.md](../exercises/07-rls-multi-tenancy.md) · soluções em
[exercises/solutions/07-rls-multi-tenancy.md](../exercises/solutions/07-rls-multi-tenancy.md)
