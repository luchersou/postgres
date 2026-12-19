# Soluções — Módulo 03 (EXPLAIN ANALYZE)

Saídas obtidas executando cada solução em ordem, a partir de um `sql/reset.sql` (PostgreSQL 19.0). Planos
longos foram resumidos com `...`.

---

### 1. Lendo um plano de baixo para cima

```sql
CREATE INDEX appointments_customer_id_idx ON appointments (customer_id);

EXPLAIN (ANALYZE, BUFFERS)
SELECT c.name, count(*) AS december_visits
FROM customers c
JOIN appointments a ON a.customer_id = c.id
WHERE c.tenant_id = 3
  AND a.starts_at >= '2026-12-01' AND a.starts_at < '2026-12-15'
GROUP BY c.id
ORDER BY december_visits DESC
LIMIT 5;
```
```
 Limit  (...) (actual time=88.294..91.611 rows=5.00 loops=1)
   Buffers: shared hit=202 read=22716
   ->  Sort  (...) (actual time=88.291..91.608 rows=5.00 loops=1)
         Sort Key: (count(*)) DESC
         Sort Method: top-N heapsort  Memory: 25kB
         ->  GroupAggregate  (...) (actual time=88.205..91.578 rows=142.00 loops=1)
               Group Key: c.id
               ->  Gather Merge  (...) (actual time=88.193..91.534 rows=151.00 loops=1)
                     Workers Planned: 2
                     Workers Launched: 2
                     ->  Sort  (...) (actual time=77.229..77.235 rows=50.33 loops=3)
                           Sort Key: c.id
                           ->  Parallel Hash Join  (cost=3409.20..32039.70 rows=142 width=23) (actual time=71.016..77.087 rows=50.33 loops=3)
                                 Hash Cond: (a.customer_id = c.id)
                                 ->  Parallel Seq Scan on appointments a  (...) (actual time=48.910..54.801 rows=9114.00 loops=3)
                                       Filter: ((starts_at >= ...) AND (starts_at < ...))
                                       Rows Removed by Filter: 413530
                                       Buffers: shared hit=188 read=20489
                                 ->  Parallel Hash  (...) (actual time=20.840..20.841 rows=610.33 loops=3)
                                       Buckets: 4096  Batches: 1  Memory Usage: 160kB
                                       ->  Parallel Seq Scan on customers c  (...) (actual time=1.885..20.048 rows=610.33 loops=3)
                                             Filter: (tenant_id = 3)
                                             Buffers: shared read=2227
 Execution Time: 91.903 ms
```

(a) Cada um dos 3 processos (2 workers + o principal): lê `customers` filtrando o tenant 3 e monta o hash
compartilhado (`Parallel Hash`); lê a sua parte de `appointments` filtrando as 2 semanas e consulta o hash
(`Parallel Hash Join`); ordena o resultado por `c.id` (`Sort`). O `Gather Merge` junta as 3 saídas mantendo a
ordem, o `GroupAggregate` conta por cliente (142 clientes), o `Sort` top-N fica com os 5 maiores e o `Limit`
entrega.

(b) `Parallel Seq Scan on appointments`: 20.677 páginas (a tabela inteira), contra 2.227 de `customers`.

(c) `rows=50.33 loops=3` → ~151 linhas (confirmado no `Gather Merge`: `rows=151.00`).

(d) Não. O filtro seletivo do lado de `appointments` é o de `starts_at` (27 mil linhas), não `customer_id`. Usar o
índice exigiria um Nested Loop com ~1.831 buscas (uma por cliente do tenant 3), cada uma trazendo todos os
agendamentos do cliente, de todas as datas, para depois filtrar. O planner preferiu duas varreduras + hash.
Um índice em `starts_at` (módulo 02) é que ajudaria aqui. Note também a estimativa do join: 142 por processo
(426 no total) contra 151 reais; o erro de 3× não mudou o plano.

### 2. Calculando uma estimativa à mão

```sql
SELECT relpages, reltuples::bigint FROM pg_class WHERE relname = 'payments';
SELECT attname, most_common_vals, most_common_freqs FROM pg_stats
WHERE tablename = 'payments' AND attname IN ('status', 'method');
```
```
 relpages | reltuples
----------+-----------
    11172 |   1090040

 attname |         most_common_vals          |             most_common_freqs
---------+-----------------------------------+--------------------------------------------
 method  | {pix,credit_card,debit_card,cash} | {0.4464,0.33766666,0.1302,0.08573333}
 status  | {paid,failed,pending,refunded}    | {0.8832667,0.0446,0.036966667,0.035166666}
```

Estimativa: 1.090.040 × 0,036966667 (pending) × 0,4464 (pix) ≈ **17.988**. O planner multiplica as duas
frequências porque assume que as colunas são independentes.

```sql
EXPLAIN SELECT * FROM payments WHERE status = 'pending' AND method = 'pix';
```
```
 Gather  (cost=1000.00..20783.55 rows=17988 width=53)
   Workers Planned: 2
   ->  Parallel Seq Scan on payments  (cost=0.00..17984.75 rows=7495 width=53)
         Filter: ((status = 'pending'::payment_status) AND (method = 'pix'::payment_method))
```

```sql
SELECT count(*) FILTER (WHERE status = 'pending') AS pending,
       count(*) FILTER (WHERE method = 'pix') AS pix,
       count(*) FILTER (WHERE status = 'pending' AND method = 'pix') AS both_
FROM payments;
```
```
 pending |  pix   | both_
---------+--------+-------
   39784 | 485249 | 39784
```

Real: 39.784, 2,2× a estimativa. **Todo** pagamento pendente é PIX (no modelo, `pending` é o PIX gerado e ainda
não pago), então as colunas não são independentes. Uma estatística estendida
(`CREATE STATISTICS ... (mcv) ON status, method FROM payments`) guardaria as combinações frequentes; para
dependência entre valores específicos, `mcv` é mais adequado que `dependencies`.

(Repare também no `Gather`: o `rows` do `Parallel Seq Scan` é por processo. 7.495 × 2,4 = 17.988; o planner
conta o processo principal como uma fração de worker, porque parte do tempo dele vai para juntar os resultados.)

### 3. Estimativas com `IN` e `<>`

```sql
SELECT most_common_vals, most_common_freqs FROM pg_stats WHERE tablename = 'appointments' AND attname = 'status';
```
```
                 most_common_vals                  |                   most_common_freqs
---------------------------------------------------+--------------------------------------------------------
 {completed,cancelled,no_show,scheduled,confirmed} | {0.77643335,0.13226667,0.0704,0.012866667,0.008033333}
```

- `IN ('scheduled', 'confirmed')`: soma das frequências = 0,0209 × 1.267.932 ≈ **26.500**.
- `<> 'completed'`: 1 − 0,77643335 = 0,22356665 × 1.267.932 ≈ **283.467**.

```sql
EXPLAIN SELECT * FROM appointments WHERE status IN ('scheduled', 'confirmed');
EXPLAIN SELECT * FROM appointments WHERE status <> 'completed';
SELECT count(*) FILTER (WHERE status IN ('scheduled', 'confirmed')) AS open,
       count(*) FILTER (WHERE status <> 'completed') AS not_completed
FROM appointments;
```
```
 Gather  (cost=1000.00..30930.81 rows=26500 width=125)
   ->  Parallel Seq Scan on appointments  (cost=0.00..27280.81 rows=11042 width=125)
         Filter: (status = ANY ('{scheduled,confirmed}'::appointment_status[]))

 Seq Scan on appointments  (cost=0.00..36526.15 rows=283467 width=125)
   Filter: (status <> 'completed'::appointment_status)

 open  | not_completed
-------+---------------
 26949 |        277327
```

As duas estimativas batem com a conta e ficam a menos de 2,5% do real. O `IN` vira `= ANY(array)`. A primeira
consulta é paralela e a segunda não: com 283 mil linhas largas (125 bytes) para enviar ao processo principal,
o custo de transferir as linhas entre processos (`parallel_tuple_cost`) anula o ganho.

### 4. Corrigindo uma estimativa de 1 linha

```sql
SELECT id FROM services WHERE tenant_id = 9 ORDER BY id LIMIT 1;   -- 46

EXPLAIN ANALYZE SELECT count(*) FROM appointments WHERE tenant_id = 9 AND service_id = 46;
```
```
 Aggregate  (cost=29601.68..29601.69 rows=1 width=8) (actual time=60.348..63.005 rows=1.00 loops=1)
   ->  Gather  (cost=1000.00..29601.67 rows=1 width=0) (actual time=1.510..62.872 rows=388.00 loops=1)
         ->  Parallel Seq Scan on appointments  (cost=0.00..28601.58 rows=1 width=0) (actual time=2.176..52.240 rows=129.33 loops=3)
               Filter: ((tenant_id = 9) AND (service_id = 46))
               Rows Removed by Filter: 422515
```

Estimado 1, real 388. O planner multiplicou P(tenant 9) por P(serviço 46), mas o serviço 46 só existe no tenant
9: `service_id` determina `tenant_id`. Mesmo caso da seção 6.4 do módulo:

```sql
CREATE STATISTICS appointments_tenant_service_stats (dependencies) ON tenant_id, service_id FROM appointments;
ANALYZE appointments;
EXPLAIN ANALYZE SELECT count(*) FROM appointments WHERE tenant_id = 9 AND service_id = 46;
```
```
 Finalize Aggregate  (...) (actual time=74.643..77.230 rows=1.00 loops=1)
   ->  Gather  (...) (actual time=74.455..77.216 rows=3.00 loops=1)
         ->  Partial Aggregate  (...)
               ->  Parallel Seq Scan on appointments  (cost=0.00..28601.58 rows=288 width=0) (actual time=3.098..67.560 rows=129.33 loops=3)
                     Filter: ((tenant_id = 9) AND (service_id = 46))
```

Agora 288 por processo (≈ 691 no total, contra 388 reais). A estimativa passou a ser
P(serviço 46) sozinho, já que o tenant não filtra nada além disso; o erro que sobra vem da frequência
estimada do serviço 46. O plano também mudou de forma: com 1 linha esperada, o planner levava as linhas até o
`Gather` e contava lá; com centenas, ele conta dentro de cada worker (`Partial Aggregate`) e só soma os 3
parciais no final.

```sql
DROP STATISTICS appointments_tenant_service_stats;
```

### 5. "Planned Partitions"

```sql
SET max_parallel_workers_per_gather = 0;
EXPLAIN (ANALYZE, BUFFERS)
SELECT customer_id, sum(price) AS revenue FROM appointments
WHERE tenant_id = 1 AND status = 'completed'
GROUP BY customer_id ORDER BY revenue DESC;
```
```
 Sort  (cost=52507.87..52665.19 rows=62926 width=40) (actual time=184.301..184.623 rows=10265.00 loops=1)
   Sort Key: (sum(price)) DESC
   Sort Method: quicksort  Memory: 705kB
   ->  HashAggregate  (cost=45778.46..47492.24 rows=62926 width=40) (actual time=175.695..180.006 rows=10265.00 loops=1)
         Group Key: customer_id
         Planned Partitions: 4  Batches: 1  Memory Usage: 4113kB
         Buffers: shared hit=1572 read=19105
         ->  Seq Scan on appointments  (...) (actual time=0.502..118.919 rows=98158.00 loops=1)
 Execution Time: 184.962 ms
```

`Planned Partitions: 4` é o **plano**: o planner estimou 62.926 grupos, que não caberiam em 4 MB, e preparou a
agregação para dividir os grupos em 4 partições no disco. `Batches: 1` e a ausência de `Disk Usage` e de
`temp` em `Buffers` são o que **aconteceu**: havia só 10.265 grupos (clientes do tenant 1 com atendimento concluído;
a estimativa usa o `n_distinct` da tabela inteira), e tudo coube na memória (4.113 kB, no limite). O
custo estimado embutiu o spill previsto: 45.778 para começar.

```sql
BEGIN;
SET LOCAL work_mem = '16MB';
EXPLAIN (ANALYZE, BUFFERS) SELECT ... ;   -- mesma consulta
COMMIT;
SHOW work_mem;
```
```
 Sort  (cost=45972.92..46130.23 rows=62926 width=40) (actual time=185.506..185.742 rows=10265.00 loops=1)
   ->  HashAggregate  (cost=40170.71..40957.28 rows=62926 width=40) (actual time=178.793..182.472 rows=10265.00 loops=1)
         Group Key: customer_id
         Batches: 1  Memory Usage: 5649kB
 Execution Time: 186.181 ms

 work_mem
----------
 4MB
```

Sem partições planejadas e custo menor (40.171 × 45.778), mas o tempo real é o mesmo (~185 ms): nos dois casos a
execução foi em memória. A diferença ficou só na estimativa. `SET LOCAL` vale até o fim da transação; `SHOW`
confirma a volta a 4 MB.

### 6. Cache: por que a 2ª execução continua lendo?

```sql
EXPLAIN (ANALYZE, BUFFERS) SELECT count(*) FROM payments WHERE method = 'cash';   -- 2×
EXPLAIN (ANALYZE, BUFFERS) SELECT count(*) FROM services WHERE price > 100;       -- 2×
RESET max_parallel_workers_per_gather;
```
```
-- payments, 1ª e 2ª
   Buffers: shared hit=94 read=11078
   Buffers: shared hit=188 read=10984
-- services, 1ª e 2ª
   Buffers: shared hit=1 read=18
   Buffers: shared hit=19
```

`services` (19 páginas) ficou toda no cache na 1ª execução: a 2ª é 100% `hit`. `payments` tem 11.172 páginas
(87 MB), mais que 1/4 de `shared_buffers` (128 MB / 4 = 32 MB). Por isso o seq scan usa o **ring buffer** de
256 kB e quase nada fica no cache do Postgres entre as execuções. As duas execuções levaram ~70 ms com só ~1 ms
de `I/O Timings`: os `read` vieram do cache do sistema operacional.

### 7. Do plano ao índice

```sql
SELECT id FROM appointments WHERE status = 'cancelled' AND starts_at >= '2026-12-01' ORDER BY id LIMIT 1;   -- 1155658

EXPLAIN (ANALYZE, BUFFERS)
SELECT created_at, action, actor_user_id, payload
FROM audit_logs
WHERE entity_type = 'appointment' AND entity_id = 1155658
ORDER BY created_at;
```
```
 Sort  (cost=126274.97..126274.98 rows=2 width=153) (actual time=265.609..268.482 rows=2.00 loops=1)
   Sort Key: created_at
   Buffers: shared read=101473
   ->  Gather  (...) (actual time=265.597..268.471 rows=2.00 loops=1)
         Workers Planned: 2
         ->  Parallel Seq Scan on audit_logs  (...) (actual time=251.325..261.780 rows=0.67 loops=3)
               Filter: ((entity_type = 'appointment'::text) AND (entity_id = 1155658))
               Rows Removed by Filter: 1269097
               Buffers: shared read=101473
 Execution Time: 268.514 ms
```

Diagnóstico: 101.473 páginas (a tabela inteira, 3,8 milhões de linhas) para devolver 2. `Rows Removed by
Filter` enorme num filtro de igualdade = índice faltando. As duas igualdades vão primeiro no índice e
`created_at` por último, para que o índice também entregue a ordem do `ORDER BY` (módulo 02):

```sql
CREATE INDEX audit_logs_entity_idx ON audit_logs (entity_type, entity_id, created_at);
-- mesmo EXPLAIN
```
```
 Index Scan using audit_logs_entity_idx on audit_logs  (cost=0.43..11.94 rows=2 width=153) (actual time=0.115..0.130 rows=2.00 loops=1)
   Index Cond: ((entity_type = 'appointment'::text) AND (entity_id = 1155658))
   Index Searches: 1
   Buffers: shared hit=3 read=5
 Execution Time: 0.171 ms
```

101.473 → 8 buffers, 268 ms → 0,17 ms, e o `Sort` sumiu. O histórico:

```
          created_at           |           action           | actor_user_id |   payload (resumido)
-------------------------------+----------------------------+---------------+-----------------------------------------------------------------
 2026-10-18 04:39:02.945146-03 | appointment.created        |               | {"price": 279.00, "source": "web", "request": {...}, ...}
 2026-11-25 21:21:18.456756-03 | appointment.status_changed |             4 | {"to": "cancelled", "from": "confirmed", "reason": "customer_request"}
```

```sql
SELECT pg_size_pretty(pg_relation_size('audit_logs_entity_idx'));   -- 171 MB
```

O índice tem 171 MB (21% dos 793 MB da tabela), e `audit_logs` é a tabela que mais recebe INSERTs: cada evento
agora atualiza também esse índice. Para uma tela de suporte usada de vez em quando, vale; mas é o tipo de
custo que deve ser decidido conscientemente. Em `audit_logs` particionada por mês (módulo 11), cada partição
tem o seu índice menor.

Desfazendo os exercícios:

```sql
DROP INDEX audit_logs_entity_idx, appointments_customer_id_idx;
SELECT count(*) FROM pg_indexes WHERE schemaname = 'public';   -- 7 (só as PKs)
```

(O `ANALYZE` do exercício 4 continua valendo, o que não é problema: as estatísticas são refeitas a cada
`ANALYZE`, e `sql/reset.sql` recria tudo.)
