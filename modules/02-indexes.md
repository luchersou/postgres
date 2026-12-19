# Módulo 02 — Indexes

B-tree, índice composto e ordem das colunas, parcial, de expressão, covering (`INCLUDE`) e os casos em que um
índice **não** é usado. Tudo sobre as tabelas do [modelo central](../00-schema.md), que só tem as PKs indexadas.

**Antes de começar:**

```bash
docker compose exec db psql -U postgres -d lab -f /sql/reset.sql
```

> Os planos aparecem resumidos: mantive as linhas que importam e marquei cortes com `...`. A leitura detalhada
> de um plano é o assunto do módulo 03; aqui basta olhar **o tipo de scan**, **`Buffers`** (páginas de 8 kB
> lidas: `hit` = estavam no cache do Postgres, `read` = vieram do SO/disco) e **`Execution Time`**. Tempos
> variam com a máquina; buffers e planos devem bater. Onde a primeira execução trouxe páginas do disco, mostro a
> segunda (cache quente) para comparar só o efeito do índice.

> **Depende de versão:** a linha `Index Searches` nos planos e o *skip scan* (seção 2.2) existem a partir do
> **PostgreSQL 18**. No PG 18+, `EXPLAIN ANALYZE` já inclui `BUFFERS` por padrão; aqui escrevo `BUFFERS`
> explicitamente para funcionar em versões anteriores.

---

## 1. O que é um índice B-tree (a grosso modo)

Um índice é uma estrutura **à parte** da tabela, mantida ordenada por uma ou mais colunas, em que cada entrada
aponta para a linha na tabela (o *heap*). O tipo padrão, B-tree, é uma árvore rasa: com milhões de linhas,
3 ou 4 níveis. Achar um valor custa poucas páginas, em vez de ler a tabela inteira.

O que um B-tree sabe fazer: igualdade (`=`, `IN`), intervalos (`<`, `>=`, `BETWEEN`), `IS NULL`, prefixo de
`LIKE` (com ressalvas, seção 4.3) e entregar linhas **já ordenadas** (`ORDER BY`, `min/max`).

O que ele custa:
- **Espaço**: cada índice é uma cópia ordenada das colunas indexadas.
- **Escrita**: todo `INSERT`, e todo `UPDATE` que não for HOT (módulo 10), precisa atualizar **todos** os índices da tabela.
- **Nada é automático**: o Postgres cria índice para `PRIMARY KEY` e `UNIQUE`, mas não para colunas de FK nem
  para colunas usadas em `WHERE`.

---

## 2. B-tree simples: indexando a FK

No módulo 01, apagar um cliente gastou 201 ms verificando a FK `appointments.customer_id`, que não tem índice.
Primeiro, uma busca simples por essa coluna:

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, starts_at, status FROM appointments WHERE customer_id = 43776;
```
```
 Gather  (cost=1000.00..28282.11 rows=13 width=20) (actual time=1.638..46.918 rows=119.00 loops=1)
   Workers Planned: 2
   Buffers: shared read=20677
   ->  Parallel Seq Scan on appointments  (...) (actual time=3.660..41.679 rows=39.67 loops=3)
         Filter: (customer_id = 43776)
         Rows Removed by Filter: 422604
 Execution Time: 47.010 ms
```

Sem índice, o Postgres lê as 20.677 páginas da tabela (162 MB), com 3 processos em paralelo, para devolver 119 linhas.

```sql
CREATE INDEX appointments_customer_id_idx ON appointments (customer_id);   -- Time: 762.794 ms
SELECT pg_size_pretty(pg_relation_size('appointments_customer_id_idx')) idx,
       pg_size_pretty(pg_relation_size('appointments')) heap;
```
```
  idx  |  heap
-------+--------
 12 MB | 162 MB
```

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, starts_at, status FROM appointments WHERE customer_id = 43776;   -- 2ª execução
```
```
 Bitmap Heap Scan on appointments  (cost=4.53..55.71 rows=13 width=20) (actual time=0.046..0.219 rows=119.00 loops=1)
   Recheck Cond: (customer_id = 43776)
   Heap Blocks: exact=118
   Buffers: shared hit=121
   ->  Bitmap Index Scan on appointments_customer_id_idx  (...) (actual time=0.024..0.024 rows=119.00 loops=1)
         Index Cond: (customer_id = 43776)
         Index Searches: 1
         Buffers: shared hit=3
 Execution Time: 0.244 ms
```

O índice leu 3 páginas e achou 119 ponteiros; depois foram 118 páginas da tabela para buscar as linhas.
**20.677 → 121 páginas; 47 ms → 0,24 ms.** O mesmo `DELETE` do módulo 01:

```sql
BEGIN;
EXPLAIN (ANALYZE, COSTS OFF, SUMMARY ON) DELETE FROM customers WHERE id = 84;
ROLLBACK;
```
```
-- sem o índice:
 Trigger for constraint appointments_customer_id_fkey: time=189.451 calls=1
 Execution Time: 190.346 ms
-- com o índice:
 Trigger for constraint appointments_customer_id_fkey: time=2.182 calls=1
 Execution Time: 2.297 ms
```

Regra prática: **indexe toda coluna de FK cuja tabela-pai sofre `DELETE`/`UPDATE` da chave, ou que você usa em
joins/filtros**. Aqui isso vale para `customer_id`, `staff_id`, `service_id` e `payments.appointment_id`
(exercício 1).

---

## 3. Índice composto: a ordem das colunas importa

### 3.1 Igualdade primeiro, intervalo depois

A agenda de um profissional em um período é a consulta mais comum de um sistema de agendamento:

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, starts_at, status
FROM appointments
WHERE staff_id = 18
  AND starts_at >= '2026-12-01' AND starts_at < '2026-12-15'
ORDER BY starts_at;
```

Comparando três situações (cache quente):

| Índice | Plano | Buffers | Tempo |
|---|---|---:|---:|
| nenhum | Parallel Seq Scan + Sort | 20.753 | 100,4 ms |
| `(starts_at, staff_id)` | Index Scan, `Index Searches: 25` | 203 | 2,1 ms |
| `(staff_id, starts_at)` | Bitmap Index Scan, `Index Searches: 1` | 44 | 0,4 ms |

```
-- (starts_at, staff_id)
 Index Scan using appointments_starts_at_staff_id_idx on appointments  (...) (actual time=0.250..1.900 rows=36.00 loops=1)
   Index Cond: ((starts_at >= '2026-12-01 00:00:00-03'::timestamp with time zone) AND (starts_at < '2026-12-15 00:00:00-03'::timestamp with time zone) AND (staff_id = 18))
   Index Searches: 25
   Buffers: shared hit=203

-- (staff_id, starts_at)
 Sort  (...) (actual time=0.293..0.295 rows=36.00 loops=1)
   Sort Key: starts_at
   Buffers: shared hit=44
   ->  Bitmap Heap Scan on appointments  (...)
         Heap Blocks: exact=35
         ->  Bitmap Index Scan on appointments_staff_id_starts_at_idx  (...) (actual time=0.023..0.023 rows=36.00 loops=1)
               Index Cond: ((staff_id = 18) AND (starts_at >= ...) AND (starts_at < ...))
               Index Searches: 1
               Buffers: shared hit=6
```

Por quê? Pense no índice como uma lista telefônica ordenada pela 1ª coluna e, dentro dela, pela 2ª.

- `(staff_id, starts_at)`: todas as entradas do profissional 18 estão juntas e já ordenadas por data. Uma
  descida na árvore leva ao início de dezembro, e as 36 entradas seguintes são exatamente as desejadas
  (6 páginas de índice).
- `(starts_at, staff_id)`: as entradas de 1 a 14/12 de **todos** os 1.465 profissionais estão misturadas
  (27 mil entradas). O PG 18 consegue "pular" dentro do intervalo (25 buscas), mas ainda percorre bem mais
  páginas de índice.

**Regra: colunas comparadas com `=` primeiro; a coluna de intervalo (ou de `ORDER BY`) por último.**

### 3.2 Consulta sem a 1ª coluna: skip scan (PG 18+)

E uma consulta que filtra **só** por `starts_at`, havendo apenas o índice `(staff_id, starts_at)`?

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*) FROM appointments WHERE starts_at >= '2026-12-14 09:00' AND starts_at < '2026-12-14 10:00';
```
```
 Aggregate  (...) (actual time=43.167..43.169 rows=1.00 loops=1)
   ->  Index Only Scan using appointments_staff_id_starts_at_idx on appointments  (...) (actual time=1.077..43.038 rows=128.00 loops=1)
         Index Cond: ((starts_at >= '2026-12-14 09:00:00-03'::timestamp with time zone) AND (starts_at < '2026-12-14 10:00:00-03'::timestamp with time zone))
         Heap Fetches: 0
         Index Searches: 1474
         Buffers: shared hit=2936 read=1500
 Execution Time: 43.293 ms
```

O índice foi usado sem a 1ª coluna: o **skip scan** faz uma busca para cada valor distinto de `staff_id`
(1.474 buscas) e, dentro de cada um, olha o intervalo de `starts_at`. Até o PG 17, isso seria um seq scan.
Comparando:

| Acesso para a mesma consulta | Buffers | Tempo |
|---|---:|---:|
| Seq scan (índices desligados) | 20.677 | 84,2 ms |
| Skip scan em `(staff_id, starts_at)` | 4.436 | 43,3 ms |
| Índice dedicado `(starts_at)` | 4 | 0,4 ms |

O skip scan só compensa quando a 1ª coluna tem **poucos** valores distintos. Num teste em que o único índice
com `starts_at` era `(customer_id, starts_at)`, que tem ~156 mil clientes distintos na 1ª coluna, a mesma
consulta voltou a ser `Parallel Seq Scan` (57,9 ms). Ele é um bônus, não um substituto para o índice certo.

### 3.3 O índice também entrega a ordem

"Próximos 5 atendimentos do profissional 18" e "últimos 5":

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, starts_at, status FROM appointments
WHERE staff_id = 18 AND starts_at >= '2026-12-15'
ORDER BY starts_at
LIMIT 5;
```
```
 Limit  (...) (actual time=0.039..0.045 rows=5.00 loops=1)
   ->  Index Scan using appointments_staff_id_starts_at_idx on appointments  (...) (actual time=0.038..0.043 rows=5.00 loops=1)
         Index Cond: ((staff_id = 18) AND (starts_at >= '2026-12-15 00:00:00-03'::timestamp with time zone))
         Buffers: shared hit=8 read=3
 Execution Time: 0.077 ms
```

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, starts_at, status FROM appointments
WHERE staff_id = 18
ORDER BY starts_at DESC
LIMIT 5;
```
```
 Limit  (...) (actual time=0.018..0.025 rows=5.00 loops=1)
   ->  Index Scan Backward using appointments_staff_id_starts_at_idx on appointments  (...)
         Index Cond: (staff_id = 18)
         Buffers: shared hit=8
 Execution Time: 0.038 ms
```

Não há nó `Sort`: o índice já está na ordem pedida, e o `LIMIT` para depois de 5 linhas. A B-tree pode ser
lida de trás para frente, então `DESC` não precisa de outro índice. Você só precisaria declarar
`(staff_id, starts_at DESC)` para ordens mistas, como `ORDER BY a ASC, b DESC`.

---

## 4. Índice parcial: indexe só as linhas que importam

Cobranças **pendentes** são 3,6% de `payments` (39.784 de 1,09 milhão), mas a tela de "pendências do tenant"
consulta exatamente elas:

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, appointment_id, amount, created_at
FROM payments
WHERE tenant_id = 22 AND status = 'pending'
ORDER BY created_at;
```

Comparando um índice comum com um parcial (só um deles existindo em cada medição):

```sql
CREATE INDEX payments_tenant_id_status_idx ON payments (tenant_id, status);              -- Time: 847.602 ms
CREATE INDEX payments_pending_tenant_id_created_at_idx ON payments (tenant_id, created_at)
    WHERE status = 'pending';                                                             -- Time: 169.533 ms
```
```
-- sem índice: Parallel Seq Scan + Sort, Buffers: shared hit=640 read=10608, rows=797
-- com o parcial:
 Sort  (...) (actual time=2.755..2.804 rows=797.00 loops=1)
   Sort Key: created_at
   ->  Bitmap Heap Scan on payments  (...)
         Recheck Cond: ((tenant_id = 22) AND (status = 'pending'::payment_status))
         Heap Blocks: exact=760
         ->  Bitmap Index Scan on payments_pending_tenant_id_created_at_idx  (...)
               Index Cond: (tenant_id = 22)
               Buffers: shared hit=8
 Execution Time: 2.968 ms
```

| Índice | Tamanho | Tempo de criação |
|---|---:|---:|
| `payments_pkey` (referência) | 23 MB | — |
| `(tenant_id, status)` completo | 7.616 kB | 848 ms |
| `(tenant_id, created_at) WHERE status = 'pending'` | 1.240 kB | 170 ms |

O parcial tem 1/6 do tamanho, é mais barato de criar e manter, e só é atualizado quando a linha está ou entra
em `pending`. Repare no `Index Cond: (tenant_id = 22)`: a condição de status nem aparece, porque toda entrada
do índice já é `pending`. Com os dois índices criados, o planner escolheu o completo (custos estimados quase
iguais). Por isso, na comparação acima, só o parcial existia.

### Quando o parcial não serve

O planner só usa o índice se conseguir **provar**, olhando a consulta, que ela implica o `WHERE` do índice:

```sql
EXPLAIN (COSTS OFF) SELECT id FROM payments WHERE tenant_id = 22 AND status = 'failed';
```
```
 Gather
   Workers Planned: 2
   ->  Parallel Seq Scan on payments
         Filter: ((tenant_id = 22) AND (status = 'failed'::payment_status))
```

`status IN ('pending')` funciona (vira `= 'pending'`). A armadilha é o **parâmetro**: ORMs e drivers usam
prepared statements com `$1`. Com um plano **genérico** (o valor de `$1` ainda é desconhecido), o planner não
pode provar que `$1 = 'pending'`:

```sql
PREPARE pending_by_status(payment_status) AS
  SELECT id, amount FROM payments WHERE tenant_id = 22 AND status = $1;

SET plan_cache_mode = force_generic_plan;
EXPLAIN (COSTS OFF) EXECUTE pending_by_status('pending');
```
```
 Gather
   Workers Planned: 2
   ->  Parallel Seq Scan on payments
         Filter: ((tenant_id = 22) AND (status = $1))
```

```sql
SET plan_cache_mode = force_custom_plan;
EXPLAIN (COSTS OFF) EXECUTE pending_by_status('pending');
```
```
 Bitmap Heap Scan on payments
   Recheck Cond: ((tenant_id = 22) AND (status = 'pending'::payment_status))
   ->  Bitmap Index Scan on payments_pending_tenant_id_created_at_idx
         Index Cond: (tenant_id = 22)
```

No modo padrão (`auto`), o Postgres usa planos customizados nas 5 primeiras execuções e depois passa ao
genérico **se** o custo estimado dele não for muito maior. Se o predicado do índice parcial é fixo na regra de
negócio, escreva-o **literal** na consulta (`status = 'pending'`), não como parâmetro.

---

## 5. Índice de expressão

### 5.1 Busca case-insensitive

Login e busca de cliente por e-mail precisam ignorar a caixa, porque há e-mails como
`Leticia.Santos5655@Outlook.Com` no tenant 1.

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, name, email FROM customers WHERE tenant_id = 1 AND lower(email) = 'vitoria.costa@gmail.com';
```
```
-- sem índice:
 Parallel Seq Scan on customers  (...)
   Filter: ((tenant_id = 1) AND (lower(email) = 'vitoria.costa@gmail.com'::text))
   Rows Removed by Filter: 79364
 Execution Time: 47.159 ms
```

Um índice comum em `(tenant_id, email)` **não** ajuda no `lower(email)`, porque ele guarda `email`, não
`lower(email)`:

```sql
CREATE INDEX customers_tenant_id_email_idx ON customers (tenant_id, email);
-- mesma consulta:
```
```
 Bitmap Heap Scan on customers  (...) (actual time=10.474..18.049 rows=2.00 loops=1)
   Recheck Cond: (tenant_id = 1)
   Filter: (lower(email) = 'vitoria.costa@gmail.com'::text)
   Rows Removed by Filter: 10267
   ->  Bitmap Index Scan on customers_tenant_id_email_idx  (...)
         Index Cond: (tenant_id = 1)
 Execution Time: 18.110 ms
```

Ele usou só a parte `tenant_id` e filtrou 10 mil linhas na mão. Com `email = '...'` exato, o mesmo índice
resolve em 0,2 ms. O índice precisa conter **a mesma expressão** usada no `WHERE`:

```sql
DROP INDEX customers_tenant_id_email_idx;
CREATE INDEX customers_tenant_id_lower_email_idx ON customers (tenant_id, lower(email));
```
```
 Bitmap Heap Scan on customers  (cost=4.94..186.68 rows=51 width=52) (actual time=0.054..0.056 rows=2.00 loops=1)
   Recheck Cond: ((tenant_id = 1) AND (lower(email) = 'vitoria.costa@gmail.com'::text))
   ->  Bitmap Index Scan on customers_tenant_id_lower_email_idx  (...)
         Index Cond: ((tenant_id = 1) AND (lower(email) = 'vitoria.costa@gmail.com'::text))
 Execution Time: 0.076 ms
```

### 5.2 Rode ANALYZE depois de criar um índice de expressão

Repare no `rows=51` estimado contra 2 reais. As estatísticas da tabela descrevem a coluna `email`, não
`lower(email)`. O `ANALYZE` passa a coletar estatísticas **da expressão** do índice:

```sql
SELECT count(*) FROM pg_stats WHERE tablename = 'customers_tenant_id_lower_email_idx';   -- 0
ANALYZE customers;
SELECT tablename, attname, n_distinct FROM pg_stats WHERE tablename = 'customers_tenant_id_lower_email_idx';
```
```
              tablename              | attname | n_distinct
-------------------------------------+---------+------------
 customers_tenant_id_lower_email_idx | lower   | -0.7760803
```
```
-- mesma consulta, depois do ANALYZE:
 Index Scan using customers_tenant_id_lower_email_idx on customers  (cost=0.42..8.44 rows=1 width=52) (actual time=0.036..0.039 rows=2.00 loops=1)
   Index Cond: ((tenant_id = 1) AND (lower(email) = 'vitoria.costa@gmail.com'::text))
 Execution Time: 0.057 ms
```

A estimativa foi de 51 para 1, e o plano mudou de Bitmap para Index Scan. Aqui a diferença é pequena, mas
estimativas erradas são a principal causa de planos ruins (módulo 03). O autovacuum faria esse `ANALYZE`
sozinho, mas só quando houvesse escritas suficientes na tabela.

E a unicidade que o módulo 01 deixou pendente? Um índice **único** de expressão é o jeito certo de impor
"e-mail único por tenant, ignorando caixa", mas os dados atuais ainda têm duplicatas:

```sql
CREATE UNIQUE INDEX customers_tenant_id_lower_email_key ON customers (tenant_id, lower(email));
```
```
ERROR:  could not create unique index "customers_tenant_id_lower_email_key"
DETAIL:  Key (tenant_id, lower(email))=(1, thiago.ribeiro5545@gmail.com) is duplicated.
CONTEXT:  parallel worker
```

(`CONTEXT: parallel worker`: a construção do índice foi feita em paralelo, controlada por
`max_parallel_maintenance_workers`.)

### 5.3 `LIKE 'prefixo%'` e collation

```sql
EXPLAIN (COSTS OFF)
SELECT id, email FROM customers WHERE tenant_id = 1 AND lower(email) LIKE 'vitoria.costa%';
```
```
 Bitmap Heap Scan on customers
   Recheck Cond: (tenant_id = 1)
   Filter: (lower(email) ~~ 'vitoria.costa%'::text)
   ->  Bitmap Index Scan on customers_tenant_id_lower_email_idx
         Index Cond: (tenant_id = 1)
```

O `LIKE` virou filtro. O banco usa collation `en_US.utf8`, cuja ordenação segue regras linguísticas (acentos,
pontuação); a ordem do índice não equivale a "começa com". Para servir `LIKE 'abc%'`, o índice precisa da
classe de operadores `text_pattern_ops`, que compara byte a byte:

```sql
CREATE INDEX customers_tenant_id_lower_email_pattern_idx
    ON customers (tenant_id, lower(email) text_pattern_ops);
```
```
 Index Scan using customers_tenant_id_lower_email_pattern_idx on customers  (...) (actual time=0.091..0.108 rows=7.00 loops=1)
   Index Cond: ((tenant_id = 1) AND (lower(email) ~>=~ 'vitoria.costa'::text) AND (lower(email) ~<~ 'vitoria.costb'::text))
   Filter: (lower(email) ~~ 'vitoria.costa%'::text)
 Execution Time: 0.138 ms
```

O planner reescreveu o `LIKE` como um intervalo (`>= 'vitoria.costa'` e `< 'vitoria.costb'`). Limites:
- O índice `text_pattern_ops` **não** serve para `ORDER BY lower(email)` nem `>`/`<` na ordem da collation.
  Para `lower(email) > 'vitoria' ORDER BY lower(email)`, o planner usou o outro índice. Se precisar dos dois
  usos, são dois índices. (Bancos com collation `C` não têm esse problema.)
- `LIKE '%costa%'` (curinga no início) não usa nenhum dos dois; o plano volta a filtrar todo o tenant.
  Busca por substring é assunto do módulo 06 (`pg_trgm` + GIN).

```sql
DROP INDEX customers_tenant_id_lower_email_pattern_idx;
```

---

## 6. Covering index (`INCLUDE`) e index-only scan

Relatório do profissional 18 em 2026: quantidade e soma por status.

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT status, count(*), sum(price)
FROM appointments
WHERE staff_id = 18
  AND starts_at >= '2026-01-01' AND starts_at < '2026-12-15'
GROUP BY status;
```
```
  status   | count |    sum
-----------+-------+-----------
 completed |   545 | 173828.00
 cancelled |    95 |  29283.00
 no_show   |    37 |  14533.00
```

Com o índice `(staff_id, starts_at)`, o índice acha as 677 linhas, mas `status` e `price` só existem na
tabela, então são 659 páginas de heap:

```
 HashAggregate  (...) (actual time=2.258..2.695 rows=3.00 loops=1)
   Buffers: shared hit=668
   ->  Bitmap Heap Scan on appointments  (...)
         Heap Blocks: exact=659
         ->  Bitmap Index Scan on appointments_staff_id_starts_at_idx  (...)
               Buffers: shared hit=9
 Execution Time: 2.823 ms
```

`INCLUDE` guarda colunas extras nas folhas do índice, sem fazer parte da chave de busca. O novo índice serve
para tudo que o anterior servia, então ele **substitui** o anterior (manter os dois seria redundante, veja o
exercício 7):

```sql
DROP INDEX appointments_staff_id_starts_at_idx;
CREATE INDEX appointments_staff_id_starts_at_idx
    ON appointments (staff_id, starts_at) INCLUDE (status, price);      -- Time: 1695.842 ms
```
```
 HashAggregate  (...) (actual time=0.216..0.218 rows=3.00 loops=1)
   Buffers: shared hit=11
   ->  Index Only Scan using appointments_staff_id_starts_at_idx on appointments  (...) (actual time=0.049..0.115 rows=677.00 loops=1)
         Index Cond: ((staff_id = 18) AND (starts_at >= ...) AND (starts_at < ...))
         Heap Fetches: 0
 Execution Time: 0.289 ms
```

**668 → 11 páginas.** `Index Only Scan` com `Heap Fetches: 0`: a tabela nem foi tocada.

Custos: o índice foi de 38 MB para 60 MB. E por que `INCLUDE` em vez de `(staff_id, starts_at, status, price)`?
As colunas incluídas não ocupam os níveis internos da árvore, não precisam ter operador de ordenação e, num
`UNIQUE ... INCLUDE (...)`, não entram na regra de unicidade.

### 6.1 O index-only scan depende do VACUUM

O índice não sabe se uma entrada é visível para a sua transação (MVCC, módulo 10). O Postgres consulta o
**visibility map**: páginas marcadas como "tudo visível" dispensam a ida ao heap. Qualquer escrita desmarca a
página, mesmo que a transação seja desfeita:

```sql
BEGIN;
UPDATE appointments SET updated_at = updated_at
WHERE staff_id = 18 AND starts_at >= '2026-06-01' AND starts_at < '2026-07-01';   -- UPDATE 57
ROLLBACK;
-- mesma consulta do relatório:
```
```
         Heap Fetches: 113
         Buffers: shared hit=181 read=1
```

```sql
VACUUM appointments;     -- Time: 23.490 ms (só visita as páginas modificadas)
```
```
         Heap Fetches: 0
         Buffers: shared hit=13
```

Em tabelas com muita escrita, o index-only scan rende menos do que o plano promete. Acompanhe `Heap Fetches`.

---

## 7. Quando o índice NÃO é usado

### 7.1 Seletividade baixa: o planner está certo

Com um índice em `status`:

```sql
CREATE INDEX appointments_status_idx ON appointments (status);
EXPLAIN (ANALYZE, BUFFERS) SELECT count(*), sum(price) FROM appointments WHERE status = 'confirmed';
EXPLAIN (ANALYZE, BUFFERS) SELECT count(*), sum(price) FROM appointments WHERE status = 'completed';
```
```
-- 'confirmed' (10.497 linhas, 0,8%)
 Aggregate  (...) (actual time=5.420..5.423 rows=1.00 loops=1)
   ->  Bitmap Heap Scan on appointments  (...)
         ->  Bitmap Index Scan on appointments_status_idx  (...)
 Execution Time: 5.489 ms

-- 'completed' (990.605 linhas, 78%)
 Finalize Aggregate  (...)
   ->  Gather  (...)
         ->  Parallel Seq Scan on appointments  (...)
               Filter: (status = 'completed'::appointment_status)
 Execution Time: 151.049 ms
```

O mesmo índice, dois planos. Para 78% da tabela, ir ao índice e depois a quase todas as páginas do heap é
trabalho dobrado. Forçando o índice com `SET enable_seqscan = off`:

```
 ->  Parallel Bitmap Heap Scan on appointments  (...)
       ->  Bitmap Index Scan on appointments_status_idx  (...) (actual time=58.976..58.977 rows=990605.00 loops=1)
 Execution Time: 299.292 ms
```

Ficou **2× mais lento** (299 ms contra 151 ms). Índice em coluna de baixa seletividade só ajuda para os valores
raros; para esses, um índice **parcial** costuma ser melhor (seção 4).

### 7.2 Função ou cast sobre a coluna indexada

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, starts_at FROM appointments WHERE staff_id = 18 AND starts_at::date = '2026-12-14';
```
```
 Bitmap Heap Scan on appointments  (...) (actual time=16.644..16.753 rows=3.00 loops=1)
   Recheck Cond: (staff_id = 18)
   Filter: ((starts_at)::date = '2026-12-14'::date)
   Rows Removed by Filter: 1281
   Buffers: shared hit=705 read=558
   ->  Bitmap Index Scan on appointments_staff_id_starts_at_idx  (...)
         Index Cond: (staff_id = 18)
 Execution Time: 16.827 ms
```

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, starts_at FROM appointments WHERE staff_id = 18 AND starts_at >= '2026-12-14' AND starts_at < '2026-12-15';
```
```
 Index Scan using appointments_staff_id_starts_at_idx on appointments  (...) (actual time=0.011..0.014 rows=3.00 loops=1)
   Index Cond: ((staff_id = 18) AND (starts_at >= ...) AND (starts_at < ...))
   Buffers: shared hit=6
 Execution Time: 0.028 ms
```

O índice guarda `starts_at`, não `starts_at::date`. Com a função, só a parte `staff_id` serviu, e todos os
1.284 agendamentos do profissional foram lidos e filtrados. Reescrever como **intervalo sobre a coluna crua** é
a solução (e não depende do fuso da sessão de um jeito escondido). A alternativa é um índice de expressão.

### 7.3 Tipo diferente do da coluna

```sql
EXPLAIN (ANALYZE, BUFFERS) SELECT id FROM appointments WHERE customer_id = 43776.0;
```
```
 Gather  (...) (actual time=2.368..132.955 rows=119.00 loops=1)
   ->  Parallel Seq Scan on appointments  (...)
         Filter: ((customer_id)::numeric = 43776.0)
 Execution Time: 133.049 ms
```

```sql
EXPLAIN (ANALYZE, BUFFERS) SELECT id FROM appointments WHERE customer_id = '43776';
```
```
 Bitmap Heap Scan on appointments  (...) (actual time=0.054..0.317 rows=119.00 loops=1)
   Recheck Cond: (customer_id = '43776'::bigint)
   ->  Bitmap Index Scan on appointments_customer_id_idx  (...)
 Execution Time: 0.343 ms
```

`43776.0` é `numeric`; para comparar, o Postgres converte **a coluna** (`customer_id::numeric`), e o índice
de `bigint` deixa de servir. Já `'43776'` é um literal sem tipo, convertido para o tipo da coluna. Na prática,
isso acontece quando a aplicação manda um parâmetro com o tipo errado (`float` em JavaScript, `Decimal` em
algum ORM). Olhe o `Filter` do plano: se aparecer um cast **na coluna**, o índice foi perdido.

### 7.4 Tabela pequena

```sql
CREATE INDEX tenants_slug_idx ON tenants (slug);
EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM tenants WHERE slug = 'barbearia-prime-9';
```
```
 Seq Scan on tenants  (cost=0.00..5.50 rows=1 width=76) (actual time=0.018..0.035 rows=1.00 loops=1)
   Filter: (slug = 'barbearia-prime-9'::text)
   Rows Removed by Filter: 199
   Buffers: shared hit=3
 Execution Time: 0.075 ms
```

`tenants` tem 3 páginas. Ler as 3 é mais barato do que descer no índice e depois ir à tabela. Não é problema;
o índice ainda serviria para garantir unicidade (`UNIQUE`).

```sql
DROP INDEX tenants_slug_idx;
```

---

## 8. O custo de ter índices

### 8.1 Escrita

Inserindo 200 mil agendamentos (cópia dos 200 mil primeiros, dentro de transação desfeita), alternando as
execuções para não favorecer nenhum lado:

| Índices em `appointments` | 1ª rodada | 2ª rodada |
|---|---:|---:|
| só a PK | 4,36 s | 4,64 s |
| PK + `customer_id` + `(staff_id, starts_at) INCLUDE (...)` + `status` | 6,11 s | 7,02 s |

```sql
BEGIN;
INSERT INTO appointments (tenant_id, customer_id, staff_id, service_id, starts_at, ends_at, status, price, created_at, updated_at)
SELECT tenant_id, customer_id, staff_id, service_id, starts_at, ends_at, status, price, created_at, updated_at
FROM appointments WHERE id <= 200000;
ROLLBACK;
-- para a linha "só a PK": no mesmo BEGIN, antes do INSERT:
-- DROP INDEX appointments_customer_id_idx, appointments_staff_id_starts_at_idx, appointments_status_idx;
```

Três índices a mais custaram ~50% a mais de tempo de escrita. Cada índice também ocupa cache (`shared_buffers`)
que poderia guardar dados.

### 8.2 Uso, tamanho e inchaço

`pg_stat_user_indexes` conta quantas vezes cada índice foi usado desde o último `pg_stat_reset()`. Depois dos
inserts acima:

```sql
SELECT relname AS table, indexrelname AS index, idx_scan, idx_tup_read,
       pg_size_pretty(pg_relation_size(indexrelid)) AS size
FROM pg_stat_user_indexes
WHERE schemaname = 'public'
ORDER BY relname, indexrelname;
```
```
    table     |                   index                   | idx_scan | idx_tup_read |  size
--------------+-------------------------------------------+----------+--------------+---------
 appointments | appointments_customer_id_idx              |        5 |          476 | 22 MB
 appointments | appointments_pkey                         |        8 |      3735864 | 53 MB
 appointments | appointments_staff_id_starts_at_idx       |        2 |           10 | 102 MB
 appointments | appointments_status_idx                   |        3 |      1991707 | 12 MB
 ...
 customers    | customers_pkey                            |  1200004 |      1200004 | 3504 kB
 services     | services_pkey                             |  1200000 |      1200000 | 48 kB
 tenants      | tenants_pkey                              |  1200000 |      1200000 | 16 kB
 users        | users_pkey                                |  1200000 |      1200000 | 56 kB
```

Três leituras:
- **1,2 milhão de buscas** na PK de cada tabela-pai = 6 inserts de 200 mil linhas. Cada linha inserida verifica
  suas 4 FKs com uma busca na PK do pai. É o custo da integridade referencial na escrita.
- `idx_scan` baixo por muito tempo, em produção, indica índice candidato a remoção (cuidado: zera a cada
  `pg_stat_reset()`, e réplicas têm contadores próprios).
- **Os índices incharam**: `appointments_pkey` foi de 27 MB para 53 MB. As 1,2 milhão de linhas desfeitas
  deixaram entradas mortas; o `VACUUM` as limpa e reaproveita o espaço, mas não devolve o arquivo ao SO.
  `REINDEX` reconstrói do zero:

```sql
REINDEX TABLE appointments;     -- Time: 3931.621 ms (trava escritas; em produção use REINDEX ... CONCURRENTLY)
SELECT indexrelid::regclass AS index, pg_size_pretty(pg_relation_size(indexrelid)) AS size
FROM pg_index WHERE indrelid = 'appointments'::regclass ORDER BY 1;
```
```
                index                |  size
-------------------------------------+---------
 appointments_pkey                   | 27 MB
 appointments_customer_id_idx        | 12 MB
 appointments_status_idx             | 8608 kB
 appointments_staff_id_starts_at_idx | 60 MB
```

Repare também que o índice em `status` (1,27 milhão de entradas, só 5 valores distintos) tem 8,6 MB, contra
27 MB da PK com o mesmo número de entradas. Desde o PG 13, a B-tree faz **deduplicação**: chaves repetidas são
guardadas uma vez, com uma lista de ponteiros.

---

## 9. Armadilhas comuns (resumo)

1. FK sem índice: `DELETE`/`UPDATE` no pai e joins pela FK fazem seq scan no filho (seção 2).
2. Ordem errada no composto: coluna de intervalo antes da de igualdade (3.1).
3. Contar com skip scan: só no PG 18+ e só com 1ª coluna de poucos valores distintos (3.2).
4. Índice parcial + parâmetro (`$1`) no predicado: o plano genérico não usa o índice (4).
5. Índice de expressão sem `ANALYZE`: estimativas ruins até o autovacuum agir (5.2).
6. `LIKE 'abc%'` com collation não-C precisa de `text_pattern_ops`; `'%abc%'` precisa de trigramas (5.3).
7. Index-only scan com muitos `Heap Fetches`: falta `VACUUM` (6.1).
8. Função ou cast sobre a coluna no `WHERE` (`::date`, `lower()`, parâmetro `numeric`) anula o índice (7.2, 7.3).
9. Indexar coluna de baixa seletividade esperando acelerar os valores comuns (7.1).
10. Índice demais: escrita mais lenta, mais cache ocupado, índices redundantes (8, exercício 7).

## 10. Desfazendo o que este módulo criou

Os índices que ficaram (os demais foram criados e removidos ao longo do caminho):

```sql
DROP INDEX IF EXISTS appointments_customer_id_idx,
                     appointments_staff_id_starts_at_idx,
                     appointments_status_idx,
                     payments_pending_tenant_id_created_at_idx,
                     customers_tenant_id_lower_email_idx;
```

Conferência (só as PKs devem restar):

```sql
SELECT tablename, indexname FROM pg_indexes WHERE schemaname = 'public' ORDER BY 1, 2;
```
```
  tablename   |     indexname
--------------+-------------------
 appointments | appointments_pkey
 audit_logs   | audit_logs_pkey
 customers    | customers_pkey
 payments     | payments_pkey
 services     | services_pkey
 tenants      | tenants_pkey
 users        | users_pkey
```

As estatísticas de expressão coletadas pelo `ANALYZE` somem junto com o índice. Os inserts desfeitos da seção
8 deixaram espaço livre interno na tabela; para voltar exatamente ao estado inicial, rode `sql/reset.sql`.

## 11. Documentação oficial

- [Indexes (capítulo)](https://www.postgresql.org/docs/current/indexes.html) ·
  [CREATE INDEX](https://www.postgresql.org/docs/current/sql-createindex.html)
- [Multicolumn indexes](https://www.postgresql.org/docs/current/indexes-multicolumn.html) ·
  [Indexes and ORDER BY](https://www.postgresql.org/docs/current/indexes-ordering.html)
- [Partial indexes](https://www.postgresql.org/docs/current/indexes-partial.html) ·
  [Indexes on expressions](https://www.postgresql.org/docs/current/indexes-expressional.html)
- [Index-only scans e covering indexes](https://www.postgresql.org/docs/current/indexes-index-only-scans.html)
- [Operator classes (`text_pattern_ops`)](https://www.postgresql.org/docs/current/indexes-opclass.html)
- [Examining index usage](https://www.postgresql.org/docs/current/indexes-examine.html) ·
  [pg_stat_user_indexes](https://www.postgresql.org/docs/current/monitoring-stats.html#MONITORING-PG-STAT-ALL-INDEXES-VIEW)
- [B-tree: deduplicação e skip scan](https://www.postgresql.org/docs/current/btree.html)
- [plan_cache_mode](https://www.postgresql.org/docs/current/runtime-config-query.html#GUC-PLAN-CACHE-MODE) ·
  [REINDEX](https://www.postgresql.org/docs/current/sql-reindex.html)

## 12. Exercícios

[exercises/02-indexes.md](../exercises/02-indexes.md) · soluções em
[exercises/solutions/02-indexes.md](../exercises/solutions/02-indexes.md)
