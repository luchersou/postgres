# Módulo 05 — SQL avançado

CTEs (inclusive as que alteram dados), window functions, CTEs recursivas e UPSERT (`INSERT ... ON CONFLICT` e
`MERGE`). O fio condutor da última parte é um problema real do seed: e-mails duplicados em `customers`, que
impedem a criação da `UNIQUE` sem a qual não existe UPSERT.

**Antes de começar:**

```bash
docker compose exec db psql -U postgres -d lab -f /sql/reset.sql
```

> **Atenção:** a seção 4 **altera dados de forma permanente** (mescla e limpa cadastros). Ao terminar o módulo,
> rode o reset de novo (seção 7).

> **Depende de versão:**
> - CTE "inlined" (não materializada) por padrão: **PostgreSQL 12+**. Até o 11, toda CTE era materializada.
> - `SEARCH` / `CYCLE` em CTE recursiva: **14+**.
> - `Run Condition` em window functions e `UNIQUE NULLS NOT DISTINCT`: **15+**. `MERGE`: **15+**.
> - `MERGE ... RETURNING`, `merge_action()` e `WHEN NOT MATCHED BY SOURCE`: **17+**.
> - `RETURNING old.* / new.*` em `INSERT`/`UPDATE`/`DELETE`/`MERGE`: **18+**.

---

## 1. CTEs (`WITH`)

A grosso modo: uma CTE dá **nome a uma subconsulta** para usá-la logo abaixo, como uma variável. A consulta
passa a ser lida de cima para baixo, em etapas.

### 1.1 Etapas com nome

Tenants que mais cresceram: receita paga nos últimos 90 dias (até 14/12/2026) contra os 90 anteriores.

```sql
WITH revenue AS (
  SELECT tenant_id,
         sum(amount) FILTER (WHERE paid_at >= '2026-09-16' AND paid_at < '2026-12-15') AS last_90d,
         sum(amount) FILTER (WHERE paid_at >= '2026-06-18' AND paid_at < '2026-09-16') AS prev_90d
  FROM payments
  WHERE status = 'paid' AND paid_at >= '2026-06-18' AND paid_at < '2026-12-15'
  GROUP BY tenant_id
),
growth AS (
  SELECT tenant_id, last_90d, prev_90d,
         round(100.0 * (last_90d - prev_90d) / prev_90d, 1) AS growth_pct
  FROM revenue
  WHERE prev_90d > 0
)
SELECT t.id, t.name, t.plan, g.last_90d, g.prev_90d, g.growth_pct
FROM growth g
JOIN tenants t ON t.id = g.tenant_id
ORDER BY g.growth_pct DESC
LIMIT 5;
```
```
 id  |        name         | plan | last_90d | prev_90d | growth_pct
-----+---------------------+------+----------+----------+------------
  81 | Salão Elite         | free |  4807.00 |  1994.00 |      141.1
  39 | Barbearia Vila Nova | free |  2506.00 |  1342.00 |       86.7
 151 | Salão Mar Azul      | free |  7450.00 |  4668.00 |       59.6
 170 | Salão Mar Azul      | free |  9410.00 |  6111.00 |       54.0
 86  | Studio Raízes       | free |  5962.00 |  4026.00 |       48.1
```

(Dois tenants diferentes se chamam "Salão Mar Azul": nome de negócio não é identificador. Por isso a consulta
mostra o `id`.)

### 1.2 CTE não é (mais) uma barreira de otimização

Desde o PostgreSQL 12, uma CTE usada **uma vez** e sem efeitos colaterais é incorporada à consulta principal
(*inlined*), como se fosse uma subconsulta. O filtro de fora chega até a tabela:

```sql
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
WITH a AS (SELECT * FROM appointments)
SELECT id, status FROM a WHERE id = 10;
```
```
 Index Scan using appointments_pkey on appointments (actual time=0.292..0.294 rows=1.00 loops=1)
   Index Cond: (id = 10)
   Buffers: shared hit=6 read=1
 Execution Time: 0.333 ms
```

Com `MATERIALIZED`, a CTE é calculada inteira primeiro, guardada, e só depois filtrada:

```sql
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
WITH a AS MATERIALIZED (SELECT * FROM appointments)
SELECT id, status FROM a WHERE id = 10;
```
```
 CTE Scan on a (actual time=0.105..2269.548 rows=1.00 loops=1)
   Filter: (id = 10)
   Rows Removed by Filter: 1267931
   Storage: Disk  Maximum Storage: 141440kB
   Buffers: shared hit=1 read=20676, temp written=17680
   CTE a
     ->  Seq Scan on appointments (actual time=0.093..238.043 rows=1267932.00 loops=1)
 Execution Time: 2286.116 ms
```

0,3 ms × 2,3 s: 1,27 milhão de linhas copiadas para 138 MB de arquivo temporário, para devolver uma.

Uma CTE referenciada **duas ou mais vezes** é materializada automaticamente (calcular uma vez e reaproveitar):

```sql
EXPLAIN (COSTS OFF)
WITH a AS (SELECT id, status FROM appointments WHERE tenant_id = 2)
SELECT (SELECT count(*) FROM a WHERE status = 'completed') AS completed,
       (SELECT count(*) FROM a WHERE status = 'cancelled') AS cancelled;
```
```
 Result
   CTE a
     ->  Gather
           Workers Planned: 2
           ->  Parallel Seq Scan on appointments
                 Filter: (tenant_id = 2)
   InitPlan expr_1
     ->  Aggregate
           ->  CTE Scan on a
                 Filter: (status = 'completed'::appointment_status)
   InitPlan expr_2
     ->  Aggregate
           ->  CTE Scan on a a_1
                 Filter: (status = 'cancelled'::appointment_status)
```

Use `MATERIALIZED` de propósito quando quiser calcular algo caro uma vez só, e `NOT MATERIALIZED` para
forçar o inline de uma CTE usada várias vezes, se o filtro de cada uso for seletivo.

### 1.3 CTEs que alteram dados

`INSERT`, `UPDATE` e `DELETE` com `RETURNING` podem ser CTEs. Isso permite fazer **várias alterações
relacionadas num único comando**, portanto atômico. Uma profissional (id 114) ficou indisponível: cancelar os
agendamentos futuros dela e registrar cada mudança em `audit_logs`, com o status anterior:

```sql
BEGIN;
WITH cancelled AS (
  UPDATE appointments
  SET status = 'cancelled', updated_at = '2026-12-15 08:00-03'
  WHERE staff_id = 114 AND starts_at >= '2026-12-15' AND status IN ('scheduled', 'confirmed')
  RETURNING id, tenant_id, old.status AS old_status, new.status AS new_status
),
logged AS (
  INSERT INTO audit_logs (tenant_id, actor_user_id, entity_type, entity_id, action, payload, created_at)
  SELECT tenant_id, 103, 'appointment', id, 'appointment.status_changed',
         jsonb_build_object('from', old_status, 'to', new_status, 'reason', 'staff_unavailable'),
         '2026-12-15 08:00-03'
  FROM cancelled
  RETURNING entity_id, payload
)
SELECT * FROM logged ORDER BY entity_id;
ROLLBACK;
```
```
 entity_id |                                 payload
-----------+-------------------------------------------------------------------------
   1194800 | {"to": "cancelled", "from": "scheduled", "reason": "staff_unavailable"}
   1225879 | {"to": "cancelled", "from": "scheduled", "reason": "staff_unavailable"}
   1236244 | {"to": "cancelled", "from": "scheduled", "reason": "staff_unavailable"}
   1245214 | {"to": "cancelled", "from": "scheduled", "reason": "staff_unavailable"}
   1249863 | {"to": "cancelled", "from": "confirmed", "reason": "staff_unavailable"}
 ...
(16 linhas: 11 eram scheduled e 5 confirmed)
```

`old.status` é o valor **antes** do `UPDATE` (PG 18+). Até o 17, `RETURNING` só via o valor novo, e o "from"
exigia ler a tabela antes, numa CTE separada.

### 1.4 Todas as partes veem a mesma fotografia

```sql
BEGIN;
WITH bumped AS (
  UPDATE services SET price = price + 10 WHERE id = 9 RETURNING price
)
SELECT (SELECT price FROM bumped) AS returned_by_update,
       (SELECT price FROM services WHERE id = 9) AS seen_by_select;
SELECT price FROM services WHERE id = 9;
ROLLBACK;
```
```
 returned_by_update | seen_by_select
--------------------+----------------
             135.00 |         125.00

 price
--------
 135.00
```

Dentro de um mesmo comando, as partes rodam sobre o **mesmo snapshot**: o `SELECT` não enxerga o `UPDATE` da CTE
irmã. Só o próximo comando vê 135. Para passar dados de uma parte à outra, use o `RETURNING`, nunca uma nova
leitura da tabela. E não altere a mesma linha em duas CTEs do mesmo comando: o resultado é imprevisível.

---

## 2. Window functions

A grosso modo: uma window function calcula algo sobre um **grupo de linhas relacionadas** (a "janela") **sem
juntar as linhas**, como o `GROUP BY` faria. Cada linha continua lá, com o valor calculado ao lado.

```
função(...) OVER (PARTITION BY <grupos>  ORDER BY <ordem>  <frame>)
```

### 2.1 Agregado ao lado da linha

```sql
SELECT name, price,
       round(avg(price) OVER (), 2) AS tenant_avg,
       round(price - avg(price) OVER (), 2) AS diff,
       count(*) OVER () AS services_in_tenant
FROM services WHERE tenant_id = 2 ORDER BY price DESC;
```
```
        name        | price  | tenant_avg |  diff  | services_in_tenant
--------------------+--------+------------+--------+--------------------
 Personal training  | 170.00 |     126.25 |  43.75 |                  4
 Avaliação física   | 130.00 |     126.25 |   3.75 |                  4
 Pilates individual | 125.00 |     126.25 |  -1.25 |                  4
 Pilates em dupla   |  80.00 |     126.25 | -46.25 |                  4
```

`OVER ()` vazio: a janela é o resultado inteiro. Com `GROUP BY` seria preciso escolher entre ver as linhas ou
ver a média; aqui aparecem as duas coisas.

### 2.2 Ranking e empates

Clientes do tenant 2 com mais atendimentos concluídos em 2026:

```sql
SELECT c.name, count(*) AS visits,
       row_number() OVER w AS row_number,
       rank()       OVER w AS rank,
       dense_rank() OVER w AS dense_rank
FROM appointments a
JOIN customers c ON c.id = a.customer_id
WHERE a.tenant_id = 2 AND a.status = 'completed' AND a.starts_at >= '2026-01-01' AND a.starts_at < '2027-01-01'
GROUP BY c.id, c.name
WINDOW w AS (ORDER BY count(*) DESC)
ORDER BY visits DESC, c.name
LIMIT 8;
```
```
      name       | visits | row_number | rank | dense_rank
-----------------+--------+------------+------+------------
 Isabela Soares  |     53 |          1 |    1 |          1
 Ana Carvalho    |     34 |          2 |    2 |          2
 Felipe Teixeira |     26 |          3 |    3 |          3
 Marcelo Rocha   |     21 |          4 |    4 |          4
 Carla Ribeiro   |     20 |          5 |    5 |          5
 Letícia Dias    |     18 |          7 |    6 |          6
 Sofia Martins   |     18 |          6 |    6 |          6
 Diego Nunes     |     17 |         11 |    8 |          7
```

| Função | Empate | Depois do empate |
|---|---|---|
| `row_number()` | números diferentes, **em ordem arbitrária** | segue |
| `rank()` | mesmo número | pula (6, 6, **8**) |
| `dense_rank()` | mesmo número | não pula (6, 6, **7**) |

Repare em `row_number`: Letícia ganhou 7 e Sofia 6, ao contrário da ordem alfabética da saída. Entre empatados,
`row_number` escolhe qualquer um; se a escolha importa, desempate no `ORDER BY` da janela
(`ORDER BY count(*) DESC, c.name`). Diego ganhou 11 porque há outros clientes com 17 visitas fora do `LIMIT`.
A cláusula `WINDOW w AS (...)` dá nome a uma janela usada várias vezes.

**Top-N por grupo**, o uso mais comum: os 2 serviços que mais faturaram em cada tenant.

```sql
SELECT tenant_id, name, revenue, pos
FROM (
  SELECT a.tenant_id, s.name, sum(a.price) AS revenue,
         row_number() OVER (PARTITION BY a.tenant_id ORDER BY sum(a.price) DESC) AS pos
  FROM appointments a
  JOIN services s ON s.id = a.service_id
  WHERE a.status = 'completed' AND a.starts_at >= '2026-01-01' AND a.starts_at < '2027-01-01'
  GROUP BY a.tenant_id, s.name
) ranked
WHERE pos <= 2 AND tenant_id <= 3
ORDER BY tenant_id, pos;
```
```
 tenant_id |              name              |  revenue   | pos
-----------+--------------------------------+------------+-----
         1 | Aplicação de toxina botulínica | 5521910.00 |   1
         1 | Consulta clínica geral         | 3088658.00 |   2
         2 | Pilates individual             |  194612.00 |   1
         2 | Personal training              |  142294.00 |   2
         3 | Consulta clínica geral         |  236676.00 |   1
         3 | Consulta dermatológica         |  206890.00 |   2
```

Não dá para filtrar `row_number()` no `WHERE` da mesma consulta (as janelas são calculadas depois do `WHERE`),
por isso a subconsulta. O planner entende o padrão. No plano (todos os tenants):

```
 WindowAgg (actual time=485.679..486.183 rows=400.00 loops=1)
   Window: w1 AS (PARTITION BY a.tenant_id ORDER BY (sum(a.price)) ROWS UNBOUNDED PRECEDING)
   Run Condition: (row_number() OVER w1 <= 2)
   ->  Sort (actual time=485.663..485.888 rows=1231.00 loops=1)
         Sort Key: a.tenant_id, (sum(a.price)) DESC
 ...
```

`Run Condition` (PG 15+): dentro de cada partição, o `WindowAgg` para de produzir linhas assim que
`row_number` passa de 2, em vez de numerar as 1.231 e filtrar depois.

### 2.3 Acumulados, médias móveis e comparação com o mês anterior

Receita paga mensal do tenant 2 em 2026:

```sql
WITH monthly AS (
  SELECT date_trunc('month', paid_at) AS month, sum(amount) AS revenue
  FROM payments
  WHERE tenant_id = 2 AND status = 'paid' AND paid_at >= '2026-01-01' AND paid_at < '2026-12-01'
  GROUP BY 1
)
SELECT to_char(month, 'YYYY-MM') AS month,
       revenue,
       sum(revenue) OVER (ORDER BY month) AS ytd,
       round(avg(revenue) OVER (ORDER BY month ROWS BETWEEN 2 PRECEDING AND CURRENT ROW), 2) AS moving_avg_3m,
       round(100.0 * (revenue / lag(revenue) OVER (ORDER BY month) - 1), 1) AS mom_pct,
       round(100.0 * revenue / sum(revenue) OVER (), 1) AS pct_of_period
FROM monthly
ORDER BY month;
```
```
  month  | revenue  |    ytd    | moving_avg_3m | mom_pct | pct_of_period
---------+----------+-----------+---------------+---------+---------------
 2026-01 | 41420.50 |  41420.50 |      41420.50 |         |           8.9
 2026-02 | 36821.00 |  78241.50 |      39120.75 |   -11.1 |           7.9
 2026-03 | 37742.00 | 115983.50 |      38661.17 |     2.5 |           8.1
 2026-04 | 40168.50 | 156152.00 |      38243.83 |     6.4 |           8.6
 2026-05 | 46426.00 | 202578.00 |      41445.50 |    15.6 |          10.0
 ...
 2026-11 | 41502.00 | 465993.50 |      43643.83 |    -4.7 |           8.9
```

| Coluna | Janela |
|---|---|
| `ytd` | `ORDER BY month`: do início até a linha atual (acumulado) |
| `moving_avg_3m` | `ROWS BETWEEN 2 PRECEDING AND CURRENT ROW`: a linha e as 2 anteriores |
| `mom_pct` | `lag(revenue)`: valor da linha anterior (`NULL` na primeira) |
| `pct_of_period` | `OVER ()`: o total do período inteiro |

Uma consulta, uma leitura da tabela, quatro métricas. (Se faltasse um mês sem nenhum pagamento, `lag` pegaria
o mês anterior *existente*. Para séries com buracos, gere os meses com `generate_series` e faça `LEFT JOIN`.)

### 2.4 `lag`/`lead`: intervalo entre visitas

```sql
SELECT customer_id, starts_at::date AS day,
       starts_at - lag(starts_at) OVER (PARTITION BY customer_id ORDER BY starts_at) AS since_previous,
       lead(starts_at) OVER (PARTITION BY customer_id ORDER BY starts_at)::date AS next_visit
FROM appointments
WHERE customer_id = 32575 AND status = 'completed'
ORDER BY starts_at;
```
```
 customer_id |    day     |  since_previous   | next_visit
-------------+------------+-------------------+------------
       32575 | 2025-01-11 |                   | 2025-09-15
       32575 | 2025-09-15 | 247 days 04:00:00 | 2026-03-04
       32575 | 2026-03-04 | 170 days 01:00:00 | 2026-03-04
       32575 | 2026-03-04 | 02:00:00          |
```

Agregando para o tenant inteiro: quanto tempo um cliente leva para voltar?

```sql
WITH visits AS (
  SELECT customer_id, starts_at,
         starts_at - lag(starts_at) OVER (PARTITION BY customer_id ORDER BY starts_at) AS since_previous
  FROM appointments
  WHERE tenant_id = 2 AND status = 'completed'
)
SELECT count(*) AS returns,
       percentile_cont(0.5) WITHIN GROUP (ORDER BY extract(epoch FROM since_previous) / 86400) AS median_days,
       round(avg(extract(epoch FROM since_previous) / 86400), 1) AS avg_days
FROM visits
WHERE since_previous IS NOT NULL;
```
```
 returns | median_days | avg_days
---------+-------------+----------
    5855 |          47 |     73.1
```

Não dá para aninhar uma window function dentro de um agregado (`avg(lag(...))`): calcule a janela numa CTE e
agregue por fora. A média (73 dias) é puxada para cima por quem some por meses; a mediana (47) descreve
melhor o cliente típico.

### 2.5 O frame padrão engana

Sem frame explícito, uma janela **com** `ORDER BY` vai do início da partição até a linha atual **e seus
empates** (`RANGE BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW`). Duas consequências:

```sql
SELECT to_char(starts_at, 'YYYY-MM-DD HH24:MI') AS starts_at, price,
       first_value(price) OVER w_default AS first_value,
       last_value(price)  OVER w_default AS last_value_default,
       last_value(price)  OVER w_full    AS last_value_full
FROM appointments
WHERE staff_id = 105 AND status = 'completed' AND starts_at >= '2026-12-01' AND starts_at < '2026-12-04'
WINDOW w_default AS (ORDER BY starts_at),
       w_full    AS (ORDER BY starts_at ROWS BETWEEN UNBOUNDED PRECEDING AND UNBOUNDED FOLLOWING)
ORDER BY starts_at;
```
```
    starts_at     | price  | first_value | last_value_default | last_value_full
------------------+--------+-------------+--------------------+-----------------
 2026-12-01 10:00 |  80.00 |       80.00 |              80.00 |          125.00
 2026-12-01 11:00 | 125.00 |       80.00 |             125.00 |          125.00
 2026-12-01 12:00 |  80.00 |       80.00 |              80.00 |          125.00
 2026-12-02 15:00 | 125.00 |       80.00 |             125.00 |          125.00
 2026-12-03 09:00 | 125.00 |       80.00 |             125.00 |          125.00
 2026-12-03 13:00 |  80.00 |       80.00 |              80.00 |          125.00
 2026-12-03 14:00 | 125.00 |       80.00 |             125.00 |          125.00
```

1. `last_value` com o frame padrão devolve **a própria linha** (o frame termina nela). Para o último da
   partição, declare o frame até `UNBOUNDED FOLLOWING`.

```sql
SELECT to_char(starts_at, 'YYYY-MM-DD HH24:MI') AS starts_at, price,
       sum(price) OVER (ORDER BY starts_at::date) AS sum_by_day_range,
       sum(price) OVER (ORDER BY starts_at) AS running_total
FROM appointments
WHERE staff_id = 105 AND status = 'completed' AND starts_at >= '2026-12-01' AND starts_at < '2026-12-04'
ORDER BY starts_at;
```
```
    starts_at     | price  | sum_by_day_range | running_total
------------------+--------+------------------+---------------
 2026-12-01 10:00 |  80.00 |           285.00 |         80.00
 2026-12-01 11:00 | 125.00 |           285.00 |        205.00
 2026-12-01 12:00 |  80.00 |           285.00 |        285.00
 2026-12-02 15:00 | 125.00 |           410.00 |        410.00
 2026-12-03 09:00 | 125.00 |           740.00 |        535.00
 2026-12-03 13:00 |  80.00 |           740.00 |        615.00
 2026-12-03 14:00 | 125.00 |           740.00 |        740.00
```

2. Ordenando por **dia**, os três atendimentos de 01/12 empatam: `RANGE` soma todos os empatados de uma vez
   (285 nas três linhas). Trocar por `ROWS` dá um acumulado linha a linha, mas a ordem **dentro** do empate
   é arbitrária: numa execução deste mesmo exemplo saiu 80/205/285, em outra 285/125/205. Acumulados confiáveis
   precisam de uma ordem sem empates (aqui, `starts_at`; em geral, acrescente o `id` como desempate).

### 2.6 Gaps and islands: sequências consecutivas

Quais clientes do tenant 2 vieram mais meses **seguidos**? O truque: numere os meses de cada cliente e subtraia
o número do mês. Meses consecutivos dão sempre o mesmo resultado (a "ilha"):

| month | row_number | month − row_number meses |
|---|---|---|
| 2025-04 | 1 | 2025-03 |
| 2025-05 | 2 | 2025-03 |
| 2025-06 | 3 | 2025-03 |
| 2025-09 | 4 | **2025-05** ← buraco: nova ilha |

```sql
WITH months AS (
  SELECT DISTINCT customer_id, date_trunc('month', starts_at)::date AS month
  FROM appointments
  WHERE tenant_id = 2 AND status = 'completed'
),
grouped AS (
  SELECT customer_id, month,
         month - (row_number() OVER (PARTITION BY customer_id ORDER BY month) * interval '1 month') AS island
  FROM months
)
SELECT customer_id, min(month) AS streak_start, max(month) AS streak_end, count(*) AS months_in_a_row
FROM grouped
GROUP BY customer_id, island
ORDER BY months_in_a_row DESC, streak_start
LIMIT 5;
```
```
 customer_id | streak_start | streak_end | months_in_a_row
-------------+--------------+------------+-----------------
       43776 | 2025-04-01   | 2026-12-01 |              21
      111915 | 2025-03-01   | 2026-05-01 |              15
       55636 | 2025-10-01   | 2026-12-01 |              15
       75192 | 2025-11-01   | 2026-09-01 |              11
       99224 | 2025-03-01   | 2025-12-01 |              10
```

O cliente 43776 (o "cliente frequente" do módulo 03) veio todos os meses de abril/2025 a dezembro/2026.

---

## 3. CTEs recursivas

A grosso modo: uma CTE recursiva tem uma parte inicial (**âncora**) e uma parte que se junta **ao resultado
da rodada anterior**. Ela repete até uma rodada não produzir nenhuma linha nova.

```sql
WITH RECURSIVE n AS (
  SELECT 1 AS i                          -- âncora
  UNION ALL
  SELECT i + 1 FROM n WHERE i < 5        -- passo: lê o que a rodada anterior produziu
)
SELECT * FROM n;                         -- 1, 2, 3, 4, 5
```

### 3.1 Hierarquias

O caso clássico: árvores (categorias, organogramas, comentários com respostas). O modelo do lab não tem
hierarquia, então a árvore abaixo vem de um `VALUES` (ela seria uma tabela `categories` com `parent_id`):

```sql
WITH RECURSIVE categories(id, parent_id, name) AS (
  VALUES (1, NULL, 'Saúde'), (2, 1, 'Fisioterapia'), (3, 1, 'Nutrição'),
         (4, 2, 'Pilates'), (5, 2, 'RPG'), (6, 4, 'Pilates em aparelhos'),
         (7, NULL, 'Beleza'), (8, 7, 'Cabelo'), (9, 8, 'Coloração')
),
tree AS (
  SELECT id, name, 1 AS depth, name::text AS path
  FROM categories WHERE parent_id IS NULL
  UNION ALL
  SELECT c.id, c.name, t.depth + 1, t.path || ' > ' || c.name
  FROM categories c
  JOIN tree t ON c.parent_id = t.id
) SEARCH DEPTH FIRST BY name SET ord
SELECT repeat('  ', depth - 1) || name AS category, depth, path
FROM tree
ORDER BY ord;
```
```
          category          | depth |                         path
----------------------------+-------+-------------------------------------------------------
 Beleza                     |     1 | Beleza
   Cabelo                   |     2 | Beleza > Cabelo
     Coloração              |     3 | Beleza > Cabelo > Coloração
 Saúde                      |     1 | Saúde
   Fisioterapia             |     2 | Saúde > Fisioterapia
     Pilates                |     3 | Saúde > Fisioterapia > Pilates
       Pilates em aparelhos |     4 | Saúde > Fisioterapia > Pilates > Pilates em aparelhos
     RPG                    |     3 | Saúde > Fisioterapia > RPG
   Nutrição                 |     2 | Saúde > Nutrição
```

A recursão produz as linhas **por nível** (todas as de profundidade 1, depois as de 2...). `SEARCH DEPTH FIRST BY
name SET ord` (PG 14+) cria a coluna `ord`, que ordena em profundidade, cada filho logo abaixo do pai, como uma
árvore de diretórios. (`SEARCH BREADTH FIRST` ordena por nível.)

### 3.2 Ciclos

Em grafos (não em árvores), a recursão pode voltar a um nó já visitado e nunca terminar. `CYCLE` (PG 14+)
detecta isso:

```sql
WITH RECURSIVE edges(src, dst) AS (
  VALUES (1, 2), (2, 3), (3, 1), (3, 4)
),
walk AS (
  SELECT 1 AS node
  UNION ALL
  SELECT e.dst FROM edges e JOIN walk w ON e.src = w.node
) CYCLE node SET is_cycle USING route
SELECT node, is_cycle, route FROM walk;
```
```
 node | is_cycle |       route
------+----------+-------------------
    1 | f        | {(1)}
    2 | f        | {(1),(2)}
    3 | f        | {(1),(2),(3)}
    4 | f        | {(1),(2),(3),(4)}
    1 | t        | {(1),(2),(3),(1)}
```

Ao chegar de novo no nó 1, a linha é marcada `is_cycle = t` e a recursão para naquele caminho. Sem o `CYCLE`,
essa consulta rodaria até estourar memória ou disco. Antes do PG 14, o mesmo se fazia à mão, guardando um array
do caminho e testando `NOT node = ANY(path)`.

### 3.3 Recursão sobre os dados × window function

Blocos de atendimentos **em horários consecutivos** (14h, 15h, 16h...) de cada profissional do tenant 2 em
novembro. Recursivamente: a âncora são os atendimentos sem antecessor uma hora antes; o passo encontra o
seguinte.

```sql
WITH RECURSIVE day AS (
  SELECT id, staff_id, starts_at, ends_at FROM appointments
  WHERE tenant_id = 2 AND status <> 'cancelled' AND starts_at >= '2026-11-01' AND starts_at < '2026-12-01'
),
chain AS (
  SELECT d.id AS first_id, d.staff_id, d.starts_at AS block_start, d.ends_at AS block_end, d.starts_at AS last_start, 1 AS n
  FROM day d
  WHERE NOT EXISTS (SELECT 1 FROM day p WHERE p.staff_id = d.staff_id AND p.starts_at = d.starts_at - interval '1 hour')
  UNION ALL
  SELECT c.first_id, c.staff_id, c.block_start, d.ends_at, d.starts_at, c.n + 1
  FROM chain c
  JOIN day d ON d.staff_id = c.staff_id AND d.starts_at = c.last_start + interval '1 hour'
),
blocks AS (SELECT DISTINCT ON (first_id) staff_id, block_start, block_end, n FROM chain ORDER BY first_id, n DESC)
SELECT staff_id, block_start, block_end, n AS appointments FROM blocks ORDER BY n DESC, block_start, staff_id LIMIT 3;
```

O mesmo resultado com o truque das ilhas (2.6), sem recursão:

```sql
WITH day AS (
  SELECT staff_id, starts_at, ends_at,
         starts_at - row_number() OVER (PARTITION BY staff_id ORDER BY starts_at) * interval '1 hour' AS island
  FROM appointments
  WHERE tenant_id = 2 AND status <> 'cancelled' AND starts_at >= '2026-11-01' AND starts_at < '2026-12-01'
)
SELECT staff_id, min(starts_at) AS block_start, max(ends_at) AS block_end, count(*) AS appointments
FROM day GROUP BY staff_id, island ORDER BY appointments DESC, block_start, staff_id LIMIT 3;
```
```
 staff_id |      block_start       |       block_end        | appointments
----------+------------------------+------------------------+--------------
      112 | 2026-11-21 13:00:00-03 | 2026-11-21 17:00:00-03 |            4
      109 | 2026-11-07 12:00:00-03 | 2026-11-07 15:00:00-03 |            3
      106 | 2026-11-07 15:00:00-03 | 2026-11-07 18:00:00-03 |            3
```

As duas versões encontram os mesmos 324 blocos (374 atendimentos) e levaram ~95 ms, quase tudo no seq scan de
`appointments`. A recursiva executou o passo 4 vezes (`loops=4` no join do `Recursive Union`; a última rodada não achou nada), cada vez
um hash join contra os 374 atendimentos. A de janela ordena uma vez e agrupa. Com sequências **ordenáveis**,
prefira a window function: é mais curta e não depende do número de rodadas. Recursão é para estruturas em que
o próximo passo depende de um *relacionamento* (pai → filho, nó → vizinho).

---

## 4. UPSERT: inserir ou atualizar

A grosso modo: "insira este cliente; **se ele já existir**, atualize o telefone". O "já existir" precisa ser
definido por uma constraint `UNIQUE` (ou exclusion), que o banco usa para detectar o conflito **de forma
atômica**, mesmo com várias sessões concorrentes (o "checar e depois inserir" do módulo 04 não é seguro).

O schema do lab não tem nenhuma `UNIQUE` além das PKs, de propósito. A regra natural seria "um e-mail por
cliente **dentro de cada tenant**" (1.622 e-mails aparecem em mais de um tenant, e isso é legítimo).

### 4.1 Dados sujos impedem a constraint

```sql
CREATE UNIQUE INDEX customers_tenant_email_key ON customers (tenant_id, lower(email));
```
```
ERROR:  could not create unique index "customers_tenant_email_key"
DETAIL:  Key (tenant_id, lower(email))=(1, beatriz.rodrigues7823@gmail.com) is duplicated.
```

`lower(email)`: `Ana@x.com` e `ana@x.com` são o mesmo endereço, então o índice é de expressão (módulo 02).

### 4.2 Classificando as duplicatas com window functions

Antes de apagar algo, entenda o que está duplicado. Em cada grupo `(tenant, e-mail)`, o cadastro mais antigo é o
"dono" (`first_value`), e cada linha recebe uma posição (`row_number`):

```sql
WITH ranked AS (
  SELECT id, tenant_id, name, email, created_at,
         row_number()      OVER w AS pos,
         first_value(id)   OVER w AS keeper_id,
         first_value(name) OVER w AS keeper_name
  FROM customers
  WHERE email IS NOT NULL
  WINDOW w AS (PARTITION BY tenant_id, lower(email) ORDER BY created_at, id)
)
SELECT CASE WHEN name = keeper_name THEN 'same name: merge' ELSE 'different name: review' END AS decision,
       count(*) AS rows_to_fix
FROM ranked
WHERE pos > 1
GROUP BY 1;
```
```
        decision        | rows_to_fix
------------------------+-------------
 same name: merge       |          59
 different name: review |         494
```

Alguns exemplos:

```
   id   | tenant_id |      name      |             email              | created_at | pos | keeper_id |  keeper_name
--------+-----------+----------------+--------------------------------+------------+-----+-----------+----------------
  35854 |         3 | André Oliveira | andre.oliveira6537@outlook.com | 2024-07-09 |   1 |     35854 | André Oliveira
  91253 |         3 | Gustavo Mendes | ANDRE.OLIVEIRA6537@OUTLOOK.COM | 2025-01-30 |   2 |     35854 | André Oliveira
  67660 |         3 | Leonardo Nunes | leonardo.nunes@gmail.com       | 2024-12-26 |   1 |     67660 | Leonardo Nunes
 124695 |         3 | Leonardo Nunes | leonardo.nunes@gmail.com       | 2025-04-25 |   2 |     67660 | Leonardo Nunes
  11641 |        35 | Bruno Cardoso  | bruno.cardoso@gmail.com        | 2023-10-30 |   1 |     11641 | Bruno Cardoso
  26107 |        35 | Bruno Cardoso  | bruno.cardoso@gmail.com        | 2024-04-12 |   2 |     11641 | Bruno Cardoso
  52507 |        35 | Bruno Cardoso  | bruno.cardoso@gmail.com        | 2024-11-11 |   3 |     11641 | Bruno Cardoso
```

Duas situações diferentes, com decisões diferentes:

- **Mesmo nome e e-mail** (Leonardo, Bruno): a mesma pessoa cadastrada mais de uma vez. **Mesclar**: mover os
  agendamentos para o cadastro mais antigo e apagar os outros.
- **Nomes diferentes** (Gustavo com o e-mail do André): e-mail digitado errado, ou compartilhado por familiares.
  Não são a mesma pessoa; mesclar seria misturar históricos. O e-mail fica com o cadastro mais antigo, sai dos
  outros, e a decisão vai para revisão.

Deduplicação é **decisão de negócio**; o SQL só executa.

### 4.3 Mesclando num comando só

```sql
BEGIN;
WITH ranked AS (
  SELECT id, name,
         row_number()      OVER w AS pos,
         first_value(id)   OVER w AS keeper_id,
         first_value(name) OVER w AS keeper_name
  FROM customers
  WHERE email IS NOT NULL
  WINDOW w AS (PARTITION BY tenant_id, lower(email) ORDER BY created_at, id)
),
dups AS (
  SELECT id AS dup_id, keeper_id FROM ranked WHERE pos > 1 AND name = keeper_name
),
moved AS (
  UPDATE appointments a SET customer_id = d.keeper_id, updated_at = '2026-12-15 08:00-03'
  FROM dups d WHERE a.customer_id = d.dup_id
  RETURNING a.id
),
deleted AS (
  DELETE FROM customers c USING dups d WHERE c.id = d.dup_id
  RETURNING c.id
)
SELECT (SELECT count(*) FROM dups) AS dups, (SELECT count(*) FROM moved) AS appointments_moved,
       (SELECT count(*) FROM deleted) AS customers_deleted;
COMMIT;
```
```
 dups | appointments_moved | customers_deleted
------+--------------------+-------------------
   59 |                522 |                59

Time: 9462.904 ms (00:09.463)
```

O `DELETE` não violou a FK de `appointments`, mesmo com o `UPDATE` "ao lado" e não "antes": as checagens de FK
(`NO ACTION`, o padrão) rodam **no fim do comando**, quando os 522 agendamentos já apontam para o dono.

Por que 9,5 s para 59 clientes? Cada cliente apagado dispara a checagem da FK em `appointments`, e não há índice
em `appointments.customer_id`:

```sql
BEGIN;
EXPLAIN (ANALYZE, COSTS OFF, BUFFERS OFF) DELETE FROM customers WHERE id = 10677;   -- cliente sem agendamentos
ROLLBACK;
```
```
 Delete on customers (actual time=0.431..0.432 rows=0.00 loops=1)
   ->  Index Scan using customers_pkey on customers (actual time=0.139..0.144 rows=1.00 loops=1)
         Index Cond: (id = 10677)
 Trigger for constraint appointments_customer_id_fkey: time=98.003 calls=1
 Execution Time: 98.890 ms
```

98 ms por cliente, gastos num seq scan de `appointments` à procura de filhos: 59 × ~100 ms ≈ 6 s, mais o
`UPDATE`. É o "FK sem índice" do módulo 02, aparecendo no `DELETE` do pai.

Depois, os cadastros de nome diferente perdem o e-mail (registrado em `audit_logs` para a revisão), e os
e-mails restantes são normalizados para minúsculas:

```sql
BEGIN;
WITH ranked AS (
  SELECT id, tenant_id, email,
         row_number() OVER (PARTITION BY tenant_id, lower(email) ORDER BY created_at, id) AS pos
  FROM customers
  WHERE email IS NOT NULL
),
cleared AS (
  UPDATE customers c SET email = NULL
  FROM ranked r
  WHERE c.id = r.id AND r.pos > 1
  RETURNING c.id, c.tenant_id, r.email AS old_email
)
INSERT INTO audit_logs (tenant_id, entity_type, entity_id, action, payload, created_at)
SELECT tenant_id, 'customer', id, 'customer.email_cleared',
       jsonb_build_object('email', old_email, 'reason', 'duplicate_email_review'), '2026-12-15 08:00-03'
FROM cleared;
COMMIT;
-- INSERT 0 494

UPDATE customers SET email = lower(email) WHERE email <> lower(email);
-- UPDATE 10739
```
```
 customers | without_email
-----------+---------------
    158672 |         28854        -- antes: 158731 e 28360
```

### 4.4 Agora a constraint nasce

```sql
CREATE UNIQUE INDEX customers_tenant_email_key ON customers (tenant_id, lower(email));
-- CREATE INDEX  Time: 312.839 ms
```

Um **índice** único (e não `ALTER TABLE ... ADD CONSTRAINT ... UNIQUE`) porque a regra usa uma expressão,
`lower(email)`, e constraints `UNIQUE` só aceitam colunas. Para o `ON CONFLICT`, os dois servem.

Os 28.854 clientes sem e-mail não conflitam entre si: em índices únicos, `NULL` é diferente de `NULL`. Para
tratar `NULL`s como iguais, existe `UNIQUE NULLS NOT DISTINCT` (PG 15+), que aqui permitiria **um** só cliente
sem e-mail por tenant (não é o que queremos).

### 4.5 `INSERT ... ON CONFLICT`

O cliente 35854 (André, tenant 3) tenta se cadastrar de novo pelo app, com outro telefone e o e-mail com
maiúsculas:

```sql
INSERT INTO customers (tenant_id, name, email, phone)
VALUES (3, 'André Oliveira', 'Andre.Oliveira6537@outlook.com', '+55 11 955554444');
```
```
ERROR:  duplicate key value violates unique constraint "customers_tenant_email_key"
DETAIL:  Key (tenant_id, lower(email))=(3, andre.oliveira6537@outlook.com) already exists.
```

`DO NOTHING`: ignora o conflito. O alvo precisa **casar exatamente** com um índice único:

```sql
INSERT INTO customers (tenant_id, name, email, phone)
VALUES (3, 'André Oliveira', 'Andre.Oliveira6537@outlook.com', '+55 11 955554444')
ON CONFLICT (tenant_id, email) DO NOTHING;
```
```
ERROR:  there is no unique or exclusion constraint matching the ON CONFLICT specification
```
```sql
INSERT INTO customers (tenant_id, name, email, phone)
VALUES (3, 'André Oliveira', 'Andre.Oliveira6537@outlook.com', '+55 11 955554444')
ON CONFLICT (tenant_id, lower(email)) DO NOTHING
RETURNING id;
```
```
 id
----
(0 rows)
INSERT 0 0
```

Com `DO NOTHING`, o `RETURNING` não devolve a linha existente. Se você precisa do `id` do cliente que já existia,
use `DO UPDATE`.

`DO UPDATE`: atualiza a linha existente. `EXCLUDED` é a linha que **tentou** entrar:

```sql
INSERT INTO customers (tenant_id, name, email, phone)
VALUES (3, 'André Oliveira', 'Andre.Oliveira6537@outlook.com', '+55 11 955554444'),
       (3, 'Beatriz Lima',   'beatriz.lima.nova@gmail.com',   '+55 11 944443333')
ON CONFLICT (tenant_id, lower(email))
DO UPDATE SET phone = EXCLUDED.phone
RETURNING id, name, email, phone, old.phone AS old_phone, (old.id IS NULL) AS inserted;
```
```
   id   |      name      |             email              |      phone       |    old_phone     | inserted
--------+----------------+--------------------------------+------------------+------------------+----------
  35854 | André Oliveira | andre.oliveira6537@outlook.com | +55 11 955554444 | +55 11 924119693 | f
 158735 | Beatriz Lima   | beatriz.lima.nova@gmail.com    | +55 11 944443333 |                  | t
INSERT 0 2
```

- André já existia: o telefone foi atualizado, e o e-mail **continuou o original** (só o que está no `SET`
  muda). Beatriz é nova: inserida.
- `old` é `NULL` quando a linha foi inserida (PG 18+). Antes do 18, o truque comum era `RETURNING (xmax = 0) AS
  inserted`, que depende de um detalhe interno.

`DO UPDATE ... WHERE`: só atualiza se algo mudou (evita gravar uma versão nova idêntica, ver módulo 10):

```sql
INSERT INTO customers (tenant_id, name, email, phone)
VALUES (3, 'André Oliveira', 'andre.oliveira6537@outlook.com', '+55 11 955554444')
ON CONFLICT (tenant_id, lower(email))
DO UPDATE SET phone = EXCLUDED.phone
WHERE customers.phone IS DISTINCT FROM EXCLUDED.phone
RETURNING id, phone;
```
```
 id | phone
----+-------
(0 rows)
INSERT 0 0
```

O mesmo valor duas vezes num lote é erro:

```sql
INSERT INTO customers (tenant_id, name, email, phone)
VALUES (3, 'Carla Dias', 'carla.dias.nova@gmail.com', '+55 11 933332222'),
       (3, 'Carla Dias', 'CARLA.DIAS.NOVA@gmail.com', '+55 11 933331111')
ON CONFLICT (tenant_id, lower(email)) DO UPDATE SET phone = EXCLUDED.phone;
```
```
ERROR:  ON CONFLICT DO UPDATE command cannot affect row a second time
HINT:  Ensure that no rows proposed for insertion within the same command have duplicate constrained values.
```

Deduplique o lote antes (`DISTINCT ON`, ou `GROUP BY` na origem). O comando inteiro falhou: nem a primeira Carla
entrou.

**Os ids pulam.** Cada tentativa consome um valor da sequência *antes* de descobrir o conflito:

```sql
SELECT last_value FROM customers_id_seq;   -- 158738
SELECT max(id) FROM customers;             -- 158735
```

Seis linhas que não entraram (a do erro de duplicata, a do `DO NOTHING`, André no lote, a do
`DO UPDATE ... WHERE` e as duas Carlas) gastaram 158732–158738, exceto 158735. Um sistema com muitos UPSERTs que
quase sempre atualizam pode consumir a sequência muito mais rápido que o número de linhas.

### 4.6 `MERGE`

`MERGE` compara uma origem com a tabela e decide, linha a linha, o que fazer. É útil para **sincronizar**: o
tenant 2 enviou o catálogo novo; serviços que mudaram são atualizados, os novos inseridos, os que sumiram
desativados.

```sql
BEGIN;
WITH catalog(name, price, duration_minutes) AS (
  VALUES ('Pilates individual', 130.00, 60),
         ('Pilates em dupla',    80.00, 60),
         ('Personal training',  180.00, 60),
         ('Pilates em grupo',    55.00, 60)
)
MERGE INTO services s
USING catalog c ON s.tenant_id = 2 AND s.name = c.name
WHEN MATCHED AND (s.price, s.duration_minutes) IS DISTINCT FROM (c.price, c.duration_minutes) THEN
  UPDATE SET price = c.price, duration_minutes = c.duration_minutes
WHEN NOT MATCHED THEN
  INSERT (tenant_id, name, price, duration_minutes) VALUES (2, c.name, c.price, c.duration_minutes)
WHEN NOT MATCHED BY SOURCE AND s.tenant_id = 2 AND s.is_active THEN
  UPDATE SET is_active = false
RETURNING merge_action() AS action, s.id, s.name, old.price AS old_price, s.price, s.is_active;
ROLLBACK;
```
```
 action |  id  |        name        | old_price | price  | is_active
--------+------+--------------------+-----------+--------+-----------
 UPDATE |    9 | Pilates individual |    125.00 | 130.00 | t
 UPDATE |   11 | Personal training  |    170.00 | 180.00 | t
 UPDATE |   12 | Avaliação física   |    130.00 | 130.00 | f
 INSERT | 1232 | Pilates em grupo   |           |  55.00 | t
MERGE 4
```

- "Pilates em dupla" não mudou de preço: a condição do `WHEN MATCHED` o deixou de fora.
- "Avaliação física" não estava no catálogo: `NOT MATCHED BY SOURCE` (PG 17+) o desativou. A condição
  `s.tenant_id = 2` é **essencial**: sem ela, todos os serviços de todos os outros tenants também "não estão na
  origem" e seriam desativados.

| | `INSERT ... ON CONFLICT` | `MERGE` |
|---|---|---|
| Precisa de índice único | sim | não (o `ON` pode ser qualquer condição) |
| Concorrência | atômico: duas sessões inserindo a mesma chave nunca duplicam nem dão erro | pode dar `unique_violation` se outra sessão inserir a mesma chave ao mesmo tempo |
| Apagar/desativar o que sumiu da origem | não | sim (`NOT MATCHED BY SOURCE`) |
| Uso típico | "crie ou atualize" vindo da aplicação | sincronização em lote, ETL |

---

## 5. Armadilhas comuns

1. Usar `AS MATERIALIZED` (ou PG ≤ 11) e perder a otimização de filtros (1.2).
2. Esperar que uma parte de um `WITH` enxergue as alterações de outra parte do mesmo comando (1.4).
3. `row_number()` com empates sem desempate: resultado muda entre execuções (2.2, 2.5).
4. `last_value` com o frame padrão; `RANGE` somando empatados sem você perceber (2.5).
5. Filtrar window function no `WHERE` da mesma consulta: precisa de subconsulta/CTE (2.2).
6. Recursão sem condição de parada ou em grafo com ciclo (3.2); recursão onde uma janela resolveria (3.3).
7. Deduplicar às cegas, sem olhar o que está duplicado (4.2).
8. `ON CONFLICT` com alvo que não casa com nenhum índice único (4.5), ou lote com chave repetida.
9. `MERGE` com `NOT MATCHED BY SOURCE` sem restringir o escopo (4.6).
10. Apagar pais com FK sem índice na tabela filha (4.3).

## 6. Documentação oficial

- [WITH queries (CTEs)](https://www.postgresql.org/docs/current/queries-with.html) — inclusive recursivas,
  `SEARCH`, `CYCLE` e CTEs que alteram dados
- [Window functions (tutorial)](https://www.postgresql.org/docs/current/tutorial-window.html) ·
  [Window function calls (frames)](https://www.postgresql.org/docs/current/sql-expressions.html#SYNTAX-WINDOW-FUNCTIONS) ·
  [Window functions (lista)](https://www.postgresql.org/docs/current/functions-window.html)
- [INSERT ... ON CONFLICT](https://www.postgresql.org/docs/current/sql-insert.html#SQL-ON-CONFLICT) ·
  [MERGE](https://www.postgresql.org/docs/current/sql-merge.html)
- [Returning data from modified rows (`old`/`new`)](https://www.postgresql.org/docs/current/dml-returning.html)
- [Unique indexes](https://www.postgresql.org/docs/current/indexes-unique.html)

## 7. Desfazendo o que este módulo criou

As seções 1 a 3 só leem dados (ou terminam em `ROLLBACK`). A seção 4 **alterou dados**: mesclou 59 clientes,
limpou e normalizou e-mails, inseriu clientes e eventos em `audit_logs`. O índice pode ser removido com:

```sql
DROP INDEX IF EXISTS customers_tenant_email_key;
```

mas os dados só voltam ao estado original com o reset:

```bash
docker compose exec db psql -U postgres -d lab -f /sql/reset.sql
```

## 8. Exercícios

[exercises/05-advanced-sql.md](../exercises/05-advanced-sql.md) · soluções em
[exercises/solutions/05-advanced-sql.md](../exercises/solutions/05-advanced-sql.md)
