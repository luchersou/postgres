# Soluções — Módulo 05 (SQL avançado)

Saídas obtidas no banco do lab (PostgreSQL 19.0) logo depois do módulo 05.

---

### 1. Participação de cada profissional

```sql
WITH staff_revenue AS (
  SELECT a.staff_id, sum(a.price) AS revenue, count(*) AS appointments
  FROM appointments a
  WHERE a.tenant_id = 2 AND a.status = 'completed'
    AND a.starts_at >= '2026-11-01' AND a.starts_at < '2026-12-01'
  GROUP BY a.staff_id
)
SELECT u.name, sr.appointments, sr.revenue,
       round(100.0 * sr.revenue / sum(sr.revenue) OVER (), 1) AS pct_of_tenant,
       rank() OVER (ORDER BY sr.revenue DESC) AS position
FROM staff_revenue sr
JOIN users u ON u.id = sr.staff_id
ORDER BY position, u.name;
```
```
        name        | appointments | revenue | pct_of_tenant | position
--------------------+--------------+---------+---------------+----------
 Mateus Costa       |           37 | 4629.00 |          11.2 |        1
 Isabela Nascimento |           36 | 4594.00 |          11.1 |        2
 Juliana Marques    |           33 | 4005.00 |           9.7 |        3
 Felipe Freitas     |           31 | 3996.00 |           9.7 |        4
 Gabriela Carvalho  |           33 | 3955.00 |           9.6 |        5
 Larissa Gomes      |           33 | 3908.00 |           9.4 |        6
 João Cardoso       |           29 | 3641.00 |           8.8 |        7
 Lucas Correia      |           30 | 3553.00 |           8.6 |        8
 Daniel Martins     |           29 | 3459.00 |           8.4 |        9
 Henrique Lopes     |           23 | 2886.00 |           7.0 |       10
 Mariana Santos     |           21 | 2761.00 |           6.7 |       11
```

`sum(sr.revenue) OVER ()` é o total do tenant, repetido em cada linha. A window function roda **depois** do
`GROUP BY`, sobre as linhas já agregadas. Por isso dá até para escrever `sum(sum(a.price)) OVER ()` direto, sem
a CTE. (Daniel Martins é o owner, que também atende.)

### 2. Melhor cliente de cada tenant

```sql
WITH spent AS (
  SELECT c.tenant_id, c.id, c.name, c.created_at, sum(p.amount) AS total_paid
  FROM customers c
  JOIN appointments a ON a.customer_id = c.id
  JOIN payments p ON p.appointment_id = a.id
  WHERE c.tenant_id <= 5 AND p.status = 'paid'
  GROUP BY c.tenant_id, c.id, c.name, c.created_at
)
SELECT tenant_id, id, name, total_paid
FROM (
  SELECT *, row_number() OVER (PARTITION BY tenant_id ORDER BY total_paid DESC, created_at) AS pos
  FROM spent
) r
WHERE pos = 1
ORDER BY tenant_id;
```

Com `DISTINCT ON`, que fica com a **primeira** linha de cada grupo segundo o `ORDER BY`:

```sql
WITH spent AS ( ... mesma CTE ... )
SELECT DISTINCT ON (tenant_id) tenant_id, id, name, total_paid
FROM spent
ORDER BY tenant_id, total_paid DESC, created_at;
```
```
 tenant_id |  id   |        name         | total_paid
-----------+-------+---------------------+------------
         1 | 13046 | Gabriela Gonçalves  |   92723.00
         2 | 43776 | Isabela Soares      |   11534.50
         3 | 94393 | Carla Cavalcanti    |   10067.00
         4 | 21896 | Fernanda Nascimento |   16081.00
         5 | 57800 | Otávio Silva        |    9699.50
```

Mesmo resultado (538 × 404 ms; quase todo o tempo está no join). `DISTINCT ON` é específico do PostgreSQL, mais
curto, e só serve para "o primeiro de cada grupo". `row_number()` é SQL padrão e generaliza para top-N
(`pos <= 3`). O `created_at` no `ORDER BY` é o desempate pedido; sem ele, num empate, qualquer um dos clientes
poderia sair.

### 3. Taxa de cancelamento com média móvel

```sql
WITH monthly AS (
  SELECT date_trunc('month', starts_at) AS month,
         round(100.0 * count(*) FILTER (WHERE status = 'cancelled') / count(*), 1) AS cancel_pct
  FROM appointments
  WHERE tenant_id = 1 AND starts_at >= '2026-01-01' AND starts_at < '2026-12-01'
  GROUP BY 1
)
SELECT to_char(month, 'YYYY-MM') AS month, cancel_pct,
       round(avg(cancel_pct) OVER (ORDER BY month ROWS BETWEEN 2 PRECEDING AND CURRENT ROW), 1) AS moving_avg_3m,
       cancel_pct - lag(cancel_pct) OVER (ORDER BY month) AS change_pp
FROM monthly
ORDER BY month;
```
```
  month  | cancel_pct | moving_avg_3m | change_pp
---------+------------+---------------+-----------
 2026-01 |       12.9 |          12.9 |
 2026-02 |       13.3 |          13.1 |       0.4
 2026-03 |       12.4 |          12.9 |      -0.9
 2026-04 |       12.4 |          12.7 |       0.0
 2026-05 |       12.8 |          12.5 |       0.4
 2026-06 |       13.4 |          12.9 |       0.6
 2026-07 |       13.8 |          13.3 |       0.4
 2026-08 |       13.4 |          13.5 |      -0.4
 2026-09 |       12.8 |          13.3 |      -0.6
 2026-10 |       12.6 |          12.9 |      -0.2
 2026-11 |       12.6 |          12.7 |       0.0
```

A variação de uma **taxa** se dá em pontos percentuais (13,3% → 12,4% = −0,9 p.p.), não em porcentagem da
taxa. `ROWS BETWEEN 2 PRECEDING AND CURRENT ROW` nos dois primeiros meses usa só as linhas que existem (1 e 2
meses). A média móvel suaviza o ruído: a taxa oscila entre 12,4% e 13,8%, a média, entre 12,5% e 13,5%.

### 4. Clientes "atrasados"

```sql
WITH visits AS (
  SELECT customer_id, starts_at,
         starts_at - lag(starts_at) OVER (PARTITION BY customer_id ORDER BY starts_at) AS gap
  FROM appointments
  WHERE tenant_id = 2 AND status = 'completed' AND starts_at < '2026-12-15'
),
per_customer AS (
  SELECT customer_id,
         count(*) AS visits,
         max(starts_at) AS last_visit,
         percentile_cont(0.5) WITHIN GROUP (ORDER BY extract(epoch FROM gap) / 86400)
           FILTER (WHERE gap IS NOT NULL) AS median_gap_days
  FROM visits
  GROUP BY customer_id
)
SELECT c.name, pc.visits, pc.last_visit::date,
       round(pc.median_gap_days::numeric, 1) AS median_gap_days,
       round((extract(epoch FROM timestamptz '2026-12-15 00:00-03' - pc.last_visit) / 86400)::numeric, 1) AS days_since_last,
       round((extract(epoch FROM timestamptz '2026-12-15 00:00-03' - pc.last_visit) / 86400 / pc.median_gap_days)::numeric, 1) AS overdue_ratio
FROM per_customer pc
JOIN customers c ON c.id = pc.customer_id
WHERE pc.visits >= 5 AND pc.median_gap_days > 0
ORDER BY overdue_ratio DESC
LIMIT 5;
```
```
        name        | visits | last_visit | median_gap_days | days_since_last | overdue_ratio
--------------------+--------+------------+-----------------+-----------------+---------------
 Lucas Ferreira     |      6 | 2026-01-10 |            23.0 |           338.6 |          14.7
 Gustavo Nascimento |      6 | 2026-05-06 |            17.2 |           222.3 |          12.9
 Beatriz Ribeiro    |     17 | 2026-05-29 |            16.4 |           199.5 |          12.2
 Rafaela Nascimento |      5 | 2025-10-15 |            34.9 |           425.6 |          12.2
 Gustavo Alves      |      7 | 2026-05-29 |            17.0 |           199.6 |          11.7
```

Três etapas, porque nenhuma pode ser feita junto com a anterior: o `lag` (janela) precisa existir antes de ser
agregado pela mediana (`percentile_cont`), e a razão usa a mediana. `FILTER (WHERE gap IS NOT NULL)` descarta a
primeira visita de cada cliente, que não tem anterior. Beatriz Ribeiro é o caso mais interessante: 17 visitas,
uma a cada ~16 dias, e sumiu há 200. Uma lista assim, ordenada pelo ritmo de cada cliente e não por um corte
fixo de "90 dias sem vir", é a base de uma campanha de reativação.

### 5. Calendário com CTE recursiva

```sql
WITH RECURSIVE days AS (
  SELECT date '2026-12-15' AS day
  UNION ALL
  SELECT day + 1 FROM days WHERE day < date '2026-12-28'
)
SELECT d.day, to_char(d.day, 'Dy') AS dow, count(a.id) AS appointments
FROM days d
LEFT JOIN appointments a
       ON a.tenant_id = 2 AND a.status <> 'cancelled'
      AND a.starts_at >= d.day AND a.starts_at < d.day + 1
WHERE extract(isodow FROM d.day) <> 7
GROUP BY d.day
ORDER BY d.day;
```
```
    day     | dow | appointments
------------+-----+--------------
 2026-12-15 | Tue |           18
 2026-12-16 | Wed |           14
 2026-12-17 | Thu |           19
 2026-12-18 | Fri |           16
 2026-12-19 | Sat |           17
 2026-12-21 | Mon |            6
 2026-12-22 | Tue |            7
 2026-12-23 | Wed |           14
 2026-12-24 | Thu |           10
 2026-12-25 | Fri |            8
 2026-12-26 | Sat |           14
 2026-12-28 | Mon |            7
```

Detalhes que fazem os zeros funcionarem: os filtros de `appointments` ficam no `ON` (no `WHERE`, eles
eliminariam os dias sem agendamento e transformariam o `LEFT JOIN` em `INNER`), e a contagem é `count(a.id)`,
não `count(*)` (que contaria 1 para o dia sem par). Neste período todos os dias têm agendamento, mas a consulta
está pronta para os que não tiverem. `d.day` é `date` e é comparado com `timestamptz`: o `date` vira meia-noite
no fuso da sessão (America/Sao_Paulo), que é o que se quer aqui.

A função que dispensa a recursão é `generate_series`:

```sql
SELECT day::date FROM generate_series(date '2026-12-15', date '2026-12-28', interval '1 day') AS day;
```

### 6. Estatística diária idempotente

```sql
INSERT INTO tenant_daily_stats AS s (tenant_id, day, appointments, revenue)
SELECT a.tenant_id, date '2026-12-14', count(*), coalesce(sum(a.price), 0)
FROM appointments a
WHERE a.status = 'completed' AND a.starts_at >= '2026-12-14' AND a.starts_at < '2026-12-15'
GROUP BY a.tenant_id
ON CONFLICT (tenant_id, day) DO UPDATE
SET appointments = EXCLUDED.appointments, revenue = EXCLUDED.revenue, refreshed_at = now()
WHERE (s.appointments, s.revenue) IS DISTINCT FROM (EXCLUDED.appointments, EXCLUDED.revenue)
RETURNING tenant_id, old.appointments AS old_appointments, new.appointments, old.revenue AS old_revenue, new.revenue;
```

1ª execução: `INSERT 0 172` (172 tenants tiveram atendimentos concluídos nesse dia).

```
 tenant_id |    day     | appointments | revenue |         refreshed_at
-----------+------------+--------------+---------+-------------------------------
         2 | 2026-12-14 |           11 | 1340.00 | 2026-12-18 22:51:43.257726-03
```

2ª execução, sem mudanças: `INSERT 0 0`. Todas as 172 linhas conflitaram, e o `WHERE` do `DO UPDATE` recusou
cada atualização, porque nada mudou. Sem esse `WHERE`, seriam 172 versões novas idênticas a cada execução
(e `refreshed_at` mentiria sobre quando o dado mudou).

Simulando uma correção tardia (um no-show que, na verdade, compareceu):

```sql
BEGIN;
UPDATE appointments SET status = 'completed'
WHERE id = (SELECT id FROM appointments WHERE tenant_id = 2 AND status = 'no_show'
            AND starts_at >= '2026-12-14' AND starts_at < '2026-12-15' ORDER BY id LIMIT 1)
RETURNING id, price;
--    id    | price
--  1189161 | 170.00

-- mesmo INSERT ... ON CONFLICT
```
```
 tenant_id | old_appointments | appointments | old_revenue | revenue
-----------+------------------+--------------+-------------+---------
         2 |               11 |           12 |     1340.00 | 1510.00
INSERT 0 1
```
```sql
ROLLBACK;
DROP TABLE tenant_daily_stats;
```

Só o tenant 2 foi regravado, e o `RETURNING old/new` (PG 18+) mostra exatamente o que mudou. Esse é o padrão
para jobs de agregação: o mesmo comando serve para a primeira carga, para reprocessar o dia e para corrigir
dados atrasados, sem `DELETE` + `INSERT` e sem janela em que a tabela fica vazia.

(O `ROLLBACK` desfez a correção e também o UPSERT, que estava na mesma transação: a tabela voltou a ter os
172 registros da primeira carga, antes do `DROP`.)
