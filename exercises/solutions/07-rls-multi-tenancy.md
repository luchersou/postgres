# Soluções — Módulo 07 (RLS e multi-tenancy)

Saídas obtidas no banco do lab (PostgreSQL 19.0), na ordem, logo depois do módulo 07.

---

### 1. Falha fechada

```sql
SET ROLE app_user;
SELECT 'tenants' AS t, count(*) FROM tenants UNION ALL
SELECT 'users', count(*) FROM users UNION ALL
SELECT 'customers', count(*) FROM customers UNION ALL
SELECT 'services', count(*) FROM services UNION ALL
SELECT 'appointments', count(*) FROM appointments UNION ALL
SELECT 'payments', count(*) FROM payments UNION ALL
SELECT 'audit_logs', count(*) FROM audit_logs;
```
```
      t       | count
--------------+-------
 tenants      |     0
 users        |     0
 customers    |     0
 services     |     0
 appointments |     0
 payments     |     0
 audit_logs   |     0
```
```sql
INSERT INTO services (tenant_id, name, price, duration_minutes) VALUES (2, 'Teste', 10, 30);
```
```
ERROR:  new row violates row-level security policy "tenant_isolation" for table "services"
```

Sem tenant, `current_tenant_id()` é `NULL` (e `(auth.jwt() ->> 'tenant_id')` também, em `appointments`), e
`tenant_id = NULL` nunca é verdadeiro: nada é visível e nada pode ser gravado. O `INSERT` falhou no `WITH CHECK`
implícito da política restrictive (o `USING` faz os dois papéis). Repare que a mensagem cita o **nome** da
política que barrou: com políticas restrictive, o erro diz qual delas falhou.

A consulta levou 908 ms mesmo devolvendo zeros: com o filtro avaliado linha a linha, cada tabela foi varrida
inteira. Um índice em `tenant_id` (ou o InitPlan do exercício 2) tornaria isso instantâneo.

### 2. O custo de uma função barata

```sql
RESET ROLE;
ALTER POLICY tenant_isolation ON appointments USING (tenant_id = current_tenant_id());
SET ROLE app_user;
SET max_parallel_workers_per_gather = 0;
SET app.tenant_id = '1';
EXPLAIN (ANALYZE, BUFFERS OFF) SELECT count(*) FROM appointments WHERE status = 'completed';
```
```
 Aggregate  (cost=52436.35..52436.36 rows=1 width=8) (actual time=244.406..244.408 rows=1.00 loops=1)
   ->  Seq Scan on appointments  (cost=0.00..52375.30 rows=24420 width=0) (actual time=0.232..241.328 rows=98158.00 loops=1)
         Filter: ((tenant_id = (NULLIF(current_setting('app.tenant_id'::text, true), ''::text))::bigint) AND (status = 'completed'::appointment_status))
         Rows Removed by Filter: 1169774
 Execution Time: 244.440 ms        -- 1ª execução: 293.989 ms
```
```sql
RESET ROLE;
ALTER POLICY tenant_isolation ON appointments USING (tenant_id = (SELECT current_tenant_id()));
SET ROLE app_user;
EXPLAIN (ANALYZE, BUFFERS OFF) SELECT count(*) FROM appointments WHERE status = 'completed';
```
```
 Aggregate  (cost=39699.17..39699.18 rows=1 width=8) (actual time=96.391..96.393 rows=1.00 loops=1)
   InitPlan expr_1
     ->  Result  (cost=0.00..0.02 rows=1 width=8) (actual time=0.006..0.007 rows=1.00 loops=1)
   ->  Seq Scan on appointments  (cost=0.00..39695.98 rows=1268 width=0) (actual time=0.216..93.429 rows=98158.00 loops=1)
         Filter: ((tenant_id = (InitPlan expr_1).col1) AND (status = 'completed'::appointment_status))
         Rows Removed by Filter: 1169774
 Execution Time: 96.422 ms         -- 1ª execução: 101.168 ms
```

| Política | Tempo |
|---|---:|
| `(auth.jwt() ->> 'tenant_id')::bigint` | 1.150 ms |
| `current_tenant_id()` | 244 ms |
| `(SELECT current_tenant_id())` ou `(SELECT auth.jwt() ...)` | ~100 ms |

Mesmo uma função simples (`current_setting` + `nullif` + cast) custa ~150 ms a mais em 1,27 milhão de linhas.
Com o InitPlan, o custo some, e o formato da função deixa de importar. Repare também no custo estimado:
52.436 × 39.699. O planner sabe que a versão por linha é mais cara.

```sql
RESET max_parallel_workers_per_gather;
RESET app.tenant_id;
RESET ROLE;
```

### 3. Pagamentos visíveis por papel

```sql
DROP POLICY all_rows ON payments;
CREATE POLICY managers_see_all ON payments
  USING (EXISTS (SELECT 1 FROM users u
                 WHERE u.id = (SELECT current_app_user_id()) AND u.role IN ('owner', 'admin')));
CREATE POLICY staff_see_own ON payments
  USING (EXISTS (SELECT 1 FROM appointments a
                 WHERE a.id = payments.appointment_id AND a.staff_id = (SELECT current_app_user_id())));
```
```sql
SET ROLE app_user;
SET app.tenant_id = '2';
SET app.user_id = '104';
SELECT count(*) AS admin_sees FROM payments;   -- 7526
SET app.user_id = '105';
SELECT count(*) AS staff_sees FROM payments;   -- 588
RESET app.user_id; RESET app.tenant_id; RESET ROLE;

SELECT count(*) AS check_staff_105
FROM payments p JOIN appointments a ON a.id = p.appointment_id
WHERE a.staff_id = 105;                        -- 588
```

O plano, como staff:

```
 Aggregate (actual time=274.250..274.255 rows=1.00 loops=1)
   InitPlan exists_2
     ->  Index Scan using users_pkey on users u (actual time=0.043..0.045 rows=0.00 loops=1)
           Index Cond: (id = (InitPlan expr_5).col1)
           Filter: ((tenant_id = ...) AND (role = ANY ('{owner,admin}'::user_role[])))
           Rows Removed by Filter: 1
   ->  Seq Scan on payments (actual time=143.126..274.133 rows=588.00 loops=1)
         Filter: ((tenant_id = ...) AND ((ANY (appointment_id = (hashed SubPlan exists_to_any_1).col1)) OR (InitPlan exists_2).col1))
         Rows Removed by Filter: 1089452
         SubPlan exists_to_any_1
           ->  Seq Scan on appointments a (actual time=21.084..90.747 rows=694.00 loops=1)
                 Filter: ((tenant_id = (InitPlan expr_4).col1) AND (staff_id = (InitPlan expr_3).col1))
                 Rows Removed by Filter: 1267238
 Execution Time: 274.333 ms
```

O que observar:

- O `EXISTS` correlacionado (`a.id = payments.appointment_id`) virou uma **hashed SubPlan**: o planner leu uma
  vez os 694 agendamentos do staff (com o RLS de `appointments` aplicado dentro) e montou um hash; cada pagamento
  só consulta o hash. Sem isso, seria uma busca em `appointments` por pagamento.
- `managers_see_all` virou InitPlan e deu falso (`rows=0.00`: o usuário 105 não é admin).
- O RLS de `appointments` vale dentro da política de `payments`: políticas que consultam outras tabelas passam
  pelo RLS delas.
- Os seq scans em `payments` e `appointments` são o custo de não ter índice em `tenant_id`, `staff_id` e
  `appointment_id`. Políticas que fazem join precisam dos mesmos índices que o join faria (módulo 02).

### 4. Relatório que vaza

```sql
SET ROLE app_user;
SET app.tenant_id = '2';
SET app.user_id = '104';
SELECT count(*) AS tenants_visible, sum(paid) FROM tenant_revenue;
```
```
 tenants_visible |     sum
-----------------+--------------
             200 | 140857069.00
```

A receita de **todos** os 200 tenants: a view roda com as permissões do dono (`postgres`). A correção:

```sql
RESET ROLE;
ALTER VIEW tenant_revenue SET (security_invoker = true);
SET ROLE app_user;
SELECT * FROM tenant_revenue;
```
```
 tenant_id |   paid
-----------+-----------
         2 | 776203.00
```
```sql
RESET app.user_id; RESET app.tenant_id; RESET ROLE;
DROP VIEW tenant_revenue;
```

Views de relatório costumam ser criadas em migrações (como dono) e esquecidas. Uma checagem que vale a pena
automatizar: listar as views sem `security_invoker` que leem tabelas com RLS (`pg_class.reloptions` da view e
`relrowsecurity` das tabelas).

### 5. Duas requisições, uma conexão

Com `SET`:

```sql
SET ROLE app_user;
SET app.tenant_id = '2';
SELECT 'request 1 (tenant 2)' AS req, count(*) FROM customers;
SELECT 'request 2 (tenant 3, forgot to set)' AS req, count(*) FROM customers;
```
```
         req          | count
----------------------+-------
 request 1 (tenant 2) |   988

                 req                 | count
-------------------------------------+-------
 request 2 (tenant 3, forgot to set) |   988
```

Com `set_config(..., true)`:

```sql
RESET app.tenant_id;
BEGIN;
SELECT set_config('app.tenant_id', '2', true);
SELECT 'request 1 (tenant 2)' AS req, count(*) FROM customers;
COMMIT;
BEGIN;
SELECT 'request 2 (tenant 3, forgot to set)' AS req, count(*) FROM customers;
COMMIT;
RESET ROLE;
```
```
         req          | count
----------------------+-------
 request 1 (tenant 2) |   988

                 req                 | count
-------------------------------------+-------
 request 2 (tenant 3, forgot to set) |     0
```

Com `SET`, a requisição do tenant 3 viu os 988 clientes do tenant 2: um vazamento entre clientes, sem nenhum
erro. Com `set_config(..., true)`, o valor morreu no `COMMIT` da primeira requisição, e a segunda falhou fechada
(0 linhas). O `nullif` dentro de `current_tenant_id()` é o que transforma o valor "resetado" (`''`) em `NULL` em
vez de erro. O `RESET app.tenant_id` antes do segundo teste só limpa o `SET` de sessão do primeiro; numa
aplicação real, essa conexão estaria contaminada até alguém fazer `RESET`/`DISCARD ALL` (o que poolers como o
PgBouncer fazem ao devolver a conexão, conforme o modo, módulo 09).
