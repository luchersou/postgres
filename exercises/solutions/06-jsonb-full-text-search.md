# Soluções — Módulo 06 (JSONB e full-text search)

Saídas obtidas no banco do lab (PostgreSQL 19.0) depois do módulo 06, com `audit_logs_payload_idx` (GIN
`jsonb_ops`), `audit_logs_failed_error_code_idx`, `appointments_notes_fts_idx`, `services_search_idx` e
`customers_name_trgm_idx` criados.

---

### 1. Reembolsos

```sql
SELECT payload ->> 'reason' AS reason, count(*) AS refunds,
       sum((payload ->> 'amount')::numeric) AS total_refunded,
       round(avg((payload -> 'amount')::numeric), 2) AS avg_refund
FROM audit_logs
WHERE action = 'payment.refunded'
GROUP BY 1
ORDER BY 2 DESC;
```
```
        reason         | refunds | total_refunded | avg_refund
-----------------------+---------+----------------+------------
 appointment_cancelled |   39165 |     5831210.00 |     148.89
```

As duas conversões: `(payload ->> 'amount')::numeric` (texto → número) e `(payload -> 'amount')::numeric`
(`jsonb` → número, permitido desde que o valor JSON seja um número; com uma string JSON daria erro). No seed,
todo reembolso tem o mesmo motivo; o agrupamento serve para quando a aplicação passar a registrar outros.

### 2. Taxa de falha por meio de pagamento

```sql
SELECT payload ->> 'method' AS method,
       count(*) FILTER (WHERE action = 'payment.failed') AS failed,
       count(*) FILTER (WHERE action = 'payment.paid')   AS paid,
       round(100.0 * count(*) FILTER (WHERE action = 'payment.failed') / count(*), 2) AS failure_pct
FROM audit_logs
WHERE action IN ('payment.failed', 'payment.paid')
GROUP BY 1
ORDER BY failure_pct DESC;
```
```
   method    | failed |  paid  | failure_pct
-------------+--------+--------+-------------
 credit_card |  49710 | 322035 |       13.37
 pix         |      0 | 445455 |        0.00
 debit_card  |      0 | 139704 |        0.00
 cash        |      0 |  93297 |        0.00
```

Só cartão de crédito falha, e 13% das tentativas falham. Faz sentido para os `error_code` existentes
(`expired_card`, `insufficient_funds`, `card_declined`); um PIX não pago aparece como `payment.created` sem
`payment.paid`, não como falha. Uma consulta para quem modela os dados: "falha" e "nunca pago" são eventos
diferentes.

### 3. JSON aninhado + filtros comuns

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*)
FROM audit_logs
WHERE tenant_id = 2
  AND created_at >= '2026-12-01' AND created_at < '2026-12-15'
  AND payload @> '{"request": {"user_agent": "AgendaApp/4.2.0 (iOS)"}}';
```
```
 Finalize Aggregate  (...) (actual time=631.031..636.137 rows=1.00 loops=1)
   ->  Gather  (...)
         ->  Partial Aggregate  (...)
               ->  Parallel Bitmap Heap Scan on audit_logs  (cost=1317.43..125719.20 rows=16 width=0) (actual time=622.411..627.129 rows=5.67 loops=3)
                     Recheck Cond: (payload @> '{"request": {"user_agent": "AgendaApp/4.2.0 (iOS)"}}'::jsonb)
                     Rows Removed by Index Recheck: 366294
                     Filter: ((created_at >= ...) AND (created_at < ...) AND (tenant_id = 2))
                     Rows Removed by Filter: 49488
                     Heap Blocks: exact=12509 lossy=11186
                     ->  Bitmap Index Scan on audit_logs_payload_idx  (cost=0.00..1317.42 rows=193720 width=0) (actual time=89.302..89.302 rows=148480.00 loops=1)
                           Index Cond: (payload @> '{"request": {"user_agent": "AgendaApp/4.2.0 (iOS)"}}'::jsonb)
 Execution Time: 636.191 ms
```

O GIN foi usado, mas não ajudou muito: a condição JSON casa com **148.480** eventos (todos os agendamentos
feitos pelo app iOS, de todos os tenants e datas), o bitmap ficou *lossy* (`work_mem`, módulo 03) e o resultado
final tem 17 linhas (5,67 × 3). O filtro seletivo aqui é **tenant + período**, que não tem índice. (A mesma
consulta sem os filtros de tenant e data levou 650 ms: quase todo o tempo é a parte JSON.)

Um B-tree em `(tenant_id, created_at)`:

```sql
CREATE INDEX audit_logs_tenant_created_at_idx ON audit_logs (tenant_id, created_at);   -- 2,9 s
```
```
-- 2ª execução
 Aggregate  (cost=1488.42..1488.43 rows=1 width=8) (actual time=43.677..43.679 rows=1.00 loops=1)
   ->  Bitmap Heap Scan on audit_logs  (...) (actual time=43.642..43.673 rows=17.00 loops=1)
         Heap Blocks: exact=17
         ->  BitmapAnd  (...) (actual time=43.608..43.609 rows=0.00 loops=1)
               ->  Bitmap Index Scan on audit_logs_tenant_created_at_idx  (...) (actual time=0.077..0.078 rows=771.00 loops=1)
               ->  Bitmap Index Scan on audit_logs_payload_idx  (...) (actual time=43.480..43.480 rows=148480.00 loops=1)
 Execution Time: 43.724 ms
```

636 → 44 ms. Mas olhe o `BitmapAnd`: o planner **combinou** os dois índices, e quase todo o tempo (43,5 ms) foi
gasto lendo 148 mil entradas do GIN para cruzar com 771 linhas. Testando sem o GIN (dentro de uma transação
desfeita: `BEGIN; DROP INDEX audit_logs_payload_idx; EXPLAIN ...; ROLLBACK;`):

```
 Aggregate  (cost=2850.83..2850.84 rows=1 width=8) (actual time=9.076..9.078 rows=1.00 loops=1)
   Buffers: shared hit=257 read=403
   ->  Bitmap Heap Scan on audit_logs  (cost=21.86..2850.73 rows=38 width=0) (actual time=0.394..9.062 rows=17.00 loops=1)
         Recheck Cond: ((tenant_id = 2) AND (created_at >= ...) AND (created_at < ...))
         Filter: (payload @> '{"request": {"user_agent": "AgendaApp/4.2.0 (iOS)"}}'::jsonb)
         Rows Removed by Filter: 754
         ->  Bitmap Index Scan on audit_logs_tenant_created_at_idx  (...) (actual time=0.132..0.132 rows=771.00 loops=1)
 Execution Time: 9.120 ms
```

9 ms, mesmo lendo 403 páginas do disco: pegar as 771 linhas do tenant no período e testar o JSON em cada uma sai
mais barato que consultar o GIN. Lições: (1) o índice certo é o da condição **seletiva**, quase sempre as
colunas "normais"; (2) `BitmapAnd` com um índice pouco seletivo pode piorar a consulta, e o planner nem sempre
percebe (o custo estimado do GIN depende da estimativa de `@>`, que é grosseira, como visto no módulo). `DROP
INDEX` dentro de `BEGIN ... ROLLBACK` é um jeito prático de testar "e se esse índice não existisse?", mas trava
a tabela enquanto a transação estiver aberta: só em ambiente de teste.

```sql
DROP INDEX audit_logs_tenant_created_at_idx;
```

### 4. Montando um JSON de resposta

```sql
SELECT jsonb_pretty(jsonb_build_object(
  'tenant_id', 2,
  'month', '2026-11',
  'by_service', (SELECT jsonb_object_agg(name, n ORDER BY name)
                 FROM (SELECT s.name, count(*) AS n
                       FROM appointments a JOIN services s ON s.id = a.service_id
                       WHERE a.tenant_id = 2 AND a.status = 'completed'
                         AND a.starts_at >= '2026-11-01' AND a.starts_at < '2026-12-01'
                       GROUP BY s.name) x),
  'top_customers', (SELECT jsonb_agg(jsonb_build_object('name', name, 'visits', n) ORDER BY n DESC, name)
                    FROM (SELECT c.name, count(*) AS n
                          FROM appointments a JOIN customers c ON c.id = a.customer_id
                          WHERE a.tenant_id = 2 AND a.status = 'completed'
                            AND a.starts_at >= '2026-11-01' AND a.starts_at < '2026-12-01'
                          GROUP BY c.id, c.name
                          ORDER BY n DESC, c.name
                          LIMIT 3) y)
)) AS report;
```
```
 {
     "month": "2026-11",
     "tenant_id": 2,
     "by_service": {
         "Pilates em dupla": 82,
         "Personal training": 69,
         "Pilates individual": 121,
         "Avaliação física": 63
     },
     "top_customers": [
         { "name": "André Ribeiro", "visits": 3 },
         { "name": "André Silva", "visits": 3 },
         { "name": "André Teixeira", "visits": 3 }
     ]
 }
```

(Saída do `jsonb_pretty` compactada nos itens de `top_customers`.)

- `jsonb_object_agg(chave, valor)` monta um objeto; `jsonb_agg` monta um array; `jsonb_build_object` monta um
  objeto com chaves fixas.
- O `ORDER BY name` dentro de `jsonb_object_agg` **não** garante a ordem na saída: o `jsonb` guarda as chaves na
  própria ordem interna (as mais curtas primeiro, por isso "month" vem antes de "tenant_id"). Num array
  (`jsonb_agg ... ORDER BY`), a ordem é preservada. Se a ordem importa, use array.
- Em novembro, os clientes mais frequentes do tenant 2 empataram com 3 visitas; o desempate por nome
  trouxe três "André".

Montar o JSON no banco evita N consultas e o "N+1" de ORMs, e é o que APIs como PostgREST e Supabase fazem por
baixo.

### 5. Busca nas observações

```sql
SELECT count(*), count(DISTINCT customer_id)
FROM appointments
WHERE tenant_id = 2
  AND to_tsvector('pt_unaccent', notes) @@ websearch_to_tsquery('pt_unaccent', 'gestantes')
  AND starts_at >= '2026-01-01';
```
```
 count | count
-------+-------
   300 |   243
```
```
 Aggregate  (...) (actual time=113.816..113.817 rows=1.00 loops=1)
   ->  Sort  (...)
         Sort Key: customer_id
         ->  Bitmap Heap Scan on appointments  (cost=64.99..15247.74 rows=22 width=8) (actual time=55.335..113.718 rows=300.00 loops=1)
               Recheck Cond: (to_tsvector('pt_unaccent'::regconfig, notes) @@ '''gestant'''::tsquery)
               Filter: ((starts_at >= '2026-01-01 00:00:00-03'::timestamp with time zone) AND (tenant_id = 2))
               Rows Removed by Filter: 19331
               ->  Bitmap Index Scan on appointments_notes_fts_idx  (...) (actual time=2.584..2.584 rows=19631.00 loops=1)
                     Index Cond: (to_tsvector('pt_unaccent'::regconfig, notes) @@ '''gestant'''::tsquery)
```

"gestantes" virou o lexema `gestant`, que casa com "Aluna gestante". O índice de texto achou 19.631
agendamentos de todos os estúdios; tenant e data foram filtrados depois. É a mesma situação do exercício 3 em
menor escala: a busca textual não sabe nada de tenant. Em multi-tenant com busca frequente, a solução costuma
ser um índice que comece pelo tenant (por exemplo, a extensão `btree_gin` permite um GIN em
`(tenant_id, to_tsvector(...))`) ou particionar por tenant.

### 6. Recepção com pressa

```sql
SELECT id, name, email, round(similarity(name, 'Isabela Soars')::numeric, 3) AS sim
FROM customers
WHERE tenant_id = 2 AND name % 'Isabela Soars'
ORDER BY sim DESC, id
LIMIT 3;
```
```
  id   |      name      |            email             |  sim
-------+----------------+------------------------------+-------
 43776 | Isabela Soares | isabela.soares4384@gmail.com | 0.706
 89460 | Isabela Silva  |                              | 0.474
 42781 | Isabela Santos | isabela.santos@yahoo.com.br  | 0.450
```
```sql
EXPLAIN (COSTS OFF)
SELECT id, name FROM customers WHERE tenant_id = 2 AND name % 'Isabela Soars';
```
```
 Bitmap Heap Scan on customers
   Recheck Cond: (name % 'Isabela Soars'::text)
   Filter: (tenant_id = 2)
   ->  Bitmap Index Scan on customers_name_trgm_idx
         Index Cond: (name % 'Isabela Soars'::text)
```

O operador `%` (similaridade acima do limiar) é o que o índice de trigramas entende. Já
`ORDER BY similarity(...)` sozinho, sem o `%` no `WHERE`, calcularia a similaridade para todos os clientes.
Isabela Soares (43776) é a cliente mais frequente do tenant 2 (módulo 05).
