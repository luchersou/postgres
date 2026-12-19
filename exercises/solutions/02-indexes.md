# Soluções — Módulo 02: Indexes

Executadas em sequência a partir do `reset.sql`. Planos resumidos (`...` marca cortes); tempos variam com a
máquina.

## 1. A outra FK

```sql
SELECT min(appointment_id) AS sample_id FROM payments WHERE status = 'failed' \gset
-- sample_id = 20
EXPLAIN (ANALYZE, BUFFERS) SELECT id, status, amount FROM payments WHERE appointment_id = :sample_id;
```
```
 Gather  (...) (actual time=1.333..39.938 rows=2.00 loops=1)
   Buffers: shared hit=658 read=10514
   ->  Parallel Seq Scan on payments  (...)
         Filter: (appointment_id = 20)
         Rows Removed by Filter: 363346
 Execution Time: 39.969 ms
```

```sql
CREATE INDEX payments_appointment_id_idx ON payments (appointment_id);   -- Time: 696.690 ms
```
```
 Index Scan using payments_appointment_id_idx on payments  (cost=0.43..8.45 rows=1 width=17) (actual time=0.157..0.158 rows=2.00 loops=1)
   Index Cond: (appointment_id = 20)
   Buffers: shared hit=3 read=4
 Execution Time: 0.180 ms
```

Foram 11.172 páginas → 7. As duas linhas são a tentativa `failed` e a `paid`. O mesmo índice também acelera
o `DELETE`/`UPDATE` de `appointments.id` (checagem da FK) e os joins `appointments ⋈ payments`.

## 2. Agenda do dia por tenant

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, staff_id, starts_at FROM appointments
WHERE tenant_id = 1 AND starts_at >= '2026-12-14' AND starts_at < '2026-12-15'
ORDER BY starts_at;
```

| Índice | Plano | Buffers | Tempo |
|---|---|---:|---:|
| nenhum | Parallel Seq Scan + Sort | 20.753 | 67,1 ms |
| `(starts_at, tenant_id)` | Index Scan (já ordenado) | 178 | 2,1 ms |
| `(tenant_id, starts_at)` | Bitmap Index Scan + Sort | 150 | 0,6 ms |

```
-- (starts_at, tenant_id)
 Index Scan using appointments_starts_at_tenant_id_idx on appointments  (...) (actual time=0.387..2.023 rows=160.00 loops=1)
   Index Cond: ((starts_at >= ...) AND (starts_at < ...) AND (tenant_id = 1))
   Buffers: shared hit=94 read=84

-- (tenant_id, starts_at)
 Sort  (...) (actual time=0.383..0.389 rows=160.00 loops=1)
   Sort Key: starts_at
   ->  Bitmap Heap Scan on appointments  (...)
         Heap Blocks: exact=147
         ->  Bitmap Index Scan on appointments_tenant_id_starts_at_idx  (...)
               Index Cond: ((tenant_id = 1) AND (starts_at >= ...) AND (starts_at < ...))
               Buffers: shared read=3
```

Fico com **`(tenant_id, starts_at)`**: igualdade primeiro, intervalo depois. Ele leu 3 páginas de índice; o
outro percorre as entradas do dia de **todos** os tenants (178 páginas no total, índice + heap, contra 150). Com um intervalo de 1 dia, a
diferença é pequena; com uma semana ou um mês, ela cresce na proporção. O `Sort` de 160 linhas é desprezível.
Para o tenant 200:

```
 Index Scan using appointments_tenant_id_starts_at_idx on appointments  (...) (actual time=0.037..0.037 rows=1.00 loops=1)
   Index Cond: ((tenant_id = 200) AND (starts_at >= ...) AND (starts_at < ...))
   Buffers: shared hit=2 read=2
 Execution Time: 0.048 ms
```

Note que, para o tenant 200, o planner escolheu Index Scan (2 linhas estimadas), e para o tenant 1, Bitmap
(171 linhas estimadas). O mesmo índice gera planos diferentes conforme a estimativa.

## 3. Últimas falhas de pagamento

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT created_at, entity_id, payload->>'error_code' AS error_code
FROM audit_logs
WHERE tenant_id = 22 AND action = 'payment.failed'
ORDER BY created_at DESC
LIMIT 10;
```
```
-- sem índice
 Limit  (...) (actual time=215.441..217.496 rows=10.00 loops=1)
   Buffers: shared hit=1214 read=100259
   ->  Sort  (...)
         Sort Key: created_at DESC
         Sort Method: top-N heapsort  Memory: 26kB
         ->  Gather  (...)
               ->  Parallel Seq Scan on audit_logs  (...)
                     Filter: ((tenant_id = 22) AND (action = 'payment.failed'::text))
                     Rows Removed by Filter: 1268759
 Execution Time: 217.522 ms
```

```sql
CREATE INDEX audit_logs_payment_failed_idx ON audit_logs (tenant_id, created_at)
    WHERE action = 'payment.failed';                                        -- Time: 375.620 ms
```
```
 Limit  (...) (actual time=0.053..0.081 rows=10.00 loops=1)
   Buffers: shared hit=10 read=2
   ->  Index Scan Backward using audit_logs_payment_failed_idx on audit_logs  (...)
         Index Cond: (tenant_id = 22)
 Execution Time: 0.103 ms
```
```
 partial | pkey
---------+-------
 1544 kB | 82 MB
```

São 49.710 linhas de 3,8 milhões: o índice tem 1,5 MB, contra 82 MB da PK. `(tenant_id, created_at)` permite
ir direto ao tenant e ler de trás para frente (`Backward`), parando em 10. O `payload->>'error_code'` vem do
heap, mas são só 10 linhas.

## 4. Busca por telefone

```sql
SELECT phone, right(regexp_replace(phone, '\D', '', 'g'), 11) AS normalized
FROM customers WHERE tenant_id = 2 AND phone IS NOT NULL ORDER BY id LIMIT 3;
```
```
      phone       | normalized
------------------+-------------
 +55 81 929539640 | 81929539640
 +55 81 967543131 | 81967543131
 (81) 98601-4192  | 81986014192
```

`regexp_replace(phone, '\D', '', 'g')` tira tudo que não é dígito; `right(..., 11)` descarta o `55` do país.
Buscando o telefone `(81) 98601-4192` (no psql, guardado em `:phone`):

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, name, phone FROM customers
WHERE tenant_id = 2
  AND right(regexp_replace(phone, '\D', '', 'g'), 11) = right(regexp_replace(:'phone', '\D', '', 'g'), 11);
```
```
-- sem índice
 Parallel Seq Scan on customers  (...)
   Filter: ((tenant_id = 2) AND ("right"(regexp_replace(phone, '\D'::text, ''::text, 'g'::text), 11) = '81986014192'::text))
 Execution Time: 61.137 ms
```

```sql
CREATE INDEX customers_tenant_id_phone_digits_idx
    ON customers (tenant_id, right(regexp_replace(phone, '\D', '', 'g'), 11));
ANALYZE customers;
```
```
 Index Scan using customers_tenant_id_phone_digits_idx on customers  (cost=0.42..8.44 rows=1 width=39) (actual time=0.037..0.039 rows=1.00 loops=1)
   Index Cond: ((tenant_id = 2) AND ("right"(regexp_replace(phone, '\D'::text, ''::text, 'g'::text), 11) = '81986014192'::text))
 Execution Time: 0.054 ms
```

Repare que o lado direito (o parâmetro) foi calculado uma vez e virou a constante `'81986014192'`. Agora a
mesma ideia escrita com `[^0-9]` no lugar de `\D`:

```sql
EXPLAIN (COSTS OFF)
SELECT id FROM customers
WHERE tenant_id = 2 AND right(regexp_replace(phone, '[^0-9]', '', 'g'), 11) = '11912345678';
```
```
 Bitmap Heap Scan on customers
   Recheck Cond: (tenant_id = 2)
   Filter: ("right"(regexp_replace(phone, '[^0-9]'::text, ''::text, 'g'::text), 11) = '11912345678'::text)
   ->  Bitmap Index Scan on customers_tenant_id_phone_digits_idx
         Index Cond: (tenant_id = 2)
```

O resultado seria o mesmo, mas a expressão é **textualmente diferente**, e o planner só casa expressões
idênticas. Só a parte `tenant_id` do índice foi usada. Na prática, encapsule a expressão (uma função `IMMUTABLE`
ou uma coluna gerada) para que aplicação e índice usem sempre a mesma.

## 5. Receita do mês sem tocar na tabela

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT sum(amount) FROM payments
WHERE tenant_id = 22 AND status = 'paid' AND paid_at >= '2026-11-01' AND paid_at < '2026-12-01';
```
```
-- sem índice
 Finalize Aggregate  (...) (actual time=38.652..40.673 rows=1.00 loops=1)
   Buffers: shared hit=1129 read=10043
   ->  ...  Parallel Seq Scan on payments  (...)
 Execution Time: 40.759 ms
```

```sql
CREATE INDEX payments_paid_tenant_id_paid_at_idx ON payments (tenant_id, paid_at) INCLUDE (amount)
    WHERE status = 'paid';                                                  -- Time: 925.248 ms
```
```
 Aggregate  (...) (actual time=0.286..0.287 rows=1.00 loops=1)
   Buffers: shared hit=1 read=7
   ->  Index Only Scan using payments_paid_tenant_id_paid_at_idx on payments  (...) (actual time=0.067..0.187 rows=832.00 loops=1)
         Index Cond: ((tenant_id = 22) AND (paid_at >= ...) AND (paid_at < ...))
         Heap Fetches: 0
 Execution Time: 0.315 ms
```
```
 pg_size_pretty
----------------
 37 MB
```

Funcionou: 11.172 páginas → 8, sem tocar na tabela. Mas **o parcial quase não economizou espaço**: `paid` é 88%
das linhas, e o índice tem 37 MB, mais que a PK (23 MB). Aqui o `WHERE status = 'paid'` vale mais como
garantia de que só linhas pagas entram na soma do que como economia. Índice parcial brilha com predicados
**seletivos** (seção 4 do módulo, exercício 3).

## 6. Vai usar o índice?

(Os índices dos exercícios 2–5 ainda existem, e isso aparece no item f.)

```
--- a) date_trunc sobre a coluna: só staff_id vira Index Cond
 Bitmap Heap Scan on appointments
   Recheck Cond: (staff_id = 18)
   Filter: (date_trunc('day'::text, starts_at) = '2026-12-14 00:00:00-03'::timestamp with time zone)
   ->  Bitmap Index Scan on appointments_staff_id_starts_at_idx
         Index Cond: (staff_id = 18)

--- b) IN vira = ANY(array): uma descida no índice por valor
 Bitmap Heap Scan on appointments
   ->  Bitmap Index Scan on appointments_staff_id_starts_at_idx
         Index Cond: ((staff_id = ANY ('{18,19}'::bigint[])) AND (starts_at >= ...) AND (starts_at < ...))

--- c) <> não é condição de busca, mas o índice inteiro (8,6 MB) é menor que a tabela (162 MB)
 Finalize Aggregate
   ->  Gather
         ->  Partial Aggregate
               ->  Parallel Index Only Scan using appointments_status_idx on appointments
                     Filter: (status <> 'completed'::appointment_status)

--- d) valores raros: usa o índice
 Bitmap Heap Scan on appointments
   Recheck Cond: (status = ANY ('{scheduled,confirmed}'::appointment_status[]))
   ->  Bitmap Index Scan on appointments_status_idx

--- e) OR entre colunas diferentes: dois índices combinados
 Bitmap Heap Scan on appointments
   Recheck Cond: ((staff_id = 18) OR (status = 'confirmed'::appointment_status))
   ->  BitmapOr
         ->  Bitmap Index Scan on appointments_staff_id_starts_at_idx
               Index Cond: (staff_id = 18)
         ->  Bitmap Index Scan on appointments_status_idx
               Index Cond: (status = 'confirmed'::appointment_status)

--- f1) 18 + 0 é calculado antes: vira a constante 18
 Bitmap Heap Scan on appointments
   ->  Bitmap Index Scan on appointments_staff_id_starts_at_idx
         Index Cond: ((staff_id = 18) AND (starts_at > ...))

--- f2) staff_id + 0 é expressão sobre a coluna: (staff_id, starts_at) não serve
 Bitmap Heap Scan on appointments
   Recheck Cond: (starts_at > '2026-12-01 00:00:00-03'::timestamp with time zone)
   Filter: ((staff_id + 0) = 18)
   ->  Bitmap Index Scan on appointments_tenant_id_starts_at_idx
         Index Cond: (starts_at > '2026-12-01 00:00:00-03'::timestamp with time zone)
```

O item c surpreende: o índice é usado, mas não para *buscar*, e sim como uma "cópia menor" da coluna, lida por
inteiro (index-only). O f2 mostra o skip scan do PG 18: para filtrar `starts_at`, o planner pegou
`(tenant_id, starts_at)` do exercício 2 e pulou pelos 200 tenants. Isso é análogo ao truque antigo
`coluna + 0` para "desligar" um índice. Se você usa esse truque para forçar plano, no PG 18 ele pode ter efeitos
inesperados.

## 7. Índice redundante

```sql
CREATE INDEX appointments_staff_id_idx ON appointments (staff_id);

SELECT a.indexrelid::regclass AS redundant, b.indexrelid::regclass AS covered_by
FROM pg_index a
JOIN pg_index b ON b.indrelid = a.indrelid AND b.indexrelid <> a.indexrelid
WHERE a.indrelid = 'appointments'::regclass
  AND NOT a.indisunique                                   -- índice único tem função própria
  AND a.indpred IS NULL AND b.indpred IS NULL             -- ignora parciais
  AND a.indexprs IS NULL AND b.indexprs IS NULL           -- ignora expressões
  AND b.indnkeyatts > a.indnkeyatts
  AND (b.indkey::int2[])[0:a.indnkeyatts - 1] = (a.indkey::int2[])[0:a.indnkeyatts - 1];
```
```
         redundant         |             covered_by
---------------------------+-------------------------------------
 appointments_staff_id_idx | appointments_staff_id_starts_at_idx
```

`indkey` é um `int2vector` com os números das colunas (base 0 quando convertido para array); `indnkeyatts` é
quantas são chave (sem contar `INCLUDE`). Se as colunas-chave de A são o começo das de B, B atende tudo que A
atende.

```sql
DROP INDEX appointments_staff_id_idx;
EXPLAIN (COSTS OFF) SELECT count(*) FROM appointments WHERE staff_id = 18;
```
```
 Aggregate
   ->  Index Only Scan using appointments_staff_id_starts_at_idx on appointments
         Index Cond: (staff_id = 18)
```

O `(staff_id)` sozinho era menor (8.968 kB contra 38 MB), mas custava escrita e cache em dobro sem ganho real.

## Desfazendo

```sql
DROP INDEX IF EXISTS payments_appointment_id_idx,
                     appointments_tenant_id_starts_at_idx,
                     audit_logs_payment_failed_idx,
                     customers_tenant_id_phone_digits_idx,
                     payments_paid_tenant_id_paid_at_idx,
                     appointments_staff_id_starts_at_idx,
                     appointments_status_idx;
SELECT count(*) FROM pg_indexes WHERE schemaname = 'public';   -- 7 (só as PKs)
```
