# Soluções — Módulo 01: SQL fundamentals

Saídas obtidas no container, com o banco no estado inicial. Os tempos variam conforme a máquina.

## 1. Serviços e agenda futura

O filtro de data e status precisa ficar no `ON` para os serviços sem agendamento sobreviverem ao LEFT JOIN,
e `coalesce` troca o `sum` de zero linhas (NULL) por 0.

```sql
SELECT s.name, s.is_active,
       count(a.id)               AS upcoming,
       coalesce(sum(a.price), 0) AS expected_revenue
FROM services s
LEFT JOIN appointments a
       ON a.service_id = s.id
      AND a.starts_at >= '2026-12-15'
      AND a.status <> 'cancelled'
WHERE s.tenant_id = 9
GROUP BY s.id
ORDER BY upcoming DESC;
```
```
      name       | is_active | upcoming | expected_revenue
-----------------+-----------+----------+------------------
 Corte masculino | t         |       11 |           495.00
 Barba           | t         |        7 |           245.00
 Corte + barba   | t         |        6 |           390.00
 Sobrancelha     | t         |        3 |            60.00
 Corte infantil  | f         |        0 |                0
```

Com o filtro no `WHERE`, "Corte infantil" (inativo, sem agenda futura) some, e o resultado fica com 4 linhas.

## 2. Clientes perdidos

```sql
SELECT count(*) AS lost_customers
FROM customers c
WHERE c.tenant_id = 2
  AND EXISTS (SELECT 1 FROM appointments a
              WHERE a.customer_id = c.id
                AND a.starts_at >= '2025-01-01' AND a.starts_at < '2026-01-01')
  AND NOT EXISTS (SELECT 1 FROM appointments a
                  WHERE a.customer_id = c.id
                    AND a.starts_at >= '2026-01-01');
```

```sql
SELECT count(*) AS lost_customers FROM (
    SELECT customer_id FROM appointments
    WHERE tenant_id = 2 AND starts_at >= '2025-01-01' AND starts_at < '2026-01-01'
    EXCEPT
    SELECT customer_id FROM appointments
    WHERE tenant_id = 2 AND starts_at >= '2026-01-01'
) s;
```
```
 lost_customers
----------------
              8        ← as duas retornam 8
```

`EXCEPT` remove duplicatas (é um operador de conjunto), por isso não precisa de `DISTINCT`. Ele funciona aqui
porque um cliente só agenda no próprio tenant. Na segunda subquery, o filtro `tenant_id = 2` é o que torna isso
verdade.

## 3. No-show por profissional

```sql
SELECT u.name,
       count(*) AS appointments,
       count(*) FILTER (WHERE a.status = 'no_show') AS no_shows,
       round(100.0 * count(*) FILTER (WHERE a.status = 'no_show') / count(*), 2) AS no_show_pct
FROM appointments a
JOIN users u ON u.id = a.staff_id
WHERE a.tenant_id = 1
  AND a.starts_at >= '2026-01-01' AND a.starts_at < '2026-12-15'
GROUP BY u.id
HAVING count(*) >= 600
ORDER BY no_show_pct DESC
LIMIT 5;
```
```
      name      | appointments | no_shows | no_show_pct
----------------+--------------+----------+-------------
 Marcelo Nunes  |          684 |       63 |        9.21
 Isabela Gomes  |          612 |       56 |        9.15
 Felipe Soares  |          663 |       58 |        8.75
 Caio Gonçalves |          675 |       59 |        8.74
 Juliana Nunes  |          690 |       59 |        8.55
```

## 4. Mix de pagamento

Sem window function, o total do mês vem de uma subquery escalar (executada uma vez, não por linha, porque não
depende da linha externa).

```sql
SELECT method,
       count(*) AS payments,
       sum(amount) AS amount,
       round(100.0 * sum(amount) / (SELECT sum(amount) FROM payments
                                    WHERE status = 'paid'
                                      AND paid_at >= '2026-11-01' AND paid_at < '2026-12-01'), 1) AS pct_amount
FROM payments
WHERE status = 'paid'
  AND paid_at >= '2026-11-01' AND paid_at < '2026-12-01'
GROUP BY method
ORDER BY amount DESC;
```
```
   method    | payments |   amount   | pct_amount
-------------+----------+------------+------------
 pix         |    19458 | 3007671.00 |       44.6
 credit_card |    14120 | 2092075.50 |       31.0
 debit_card  |     6436 |  992579.00 |       14.7
 cash        |     4156 |  653952.00 |        9.7
```

No módulo 05 isso vira `sum(sum(amount)) OVER ()`.

## 5. Atendido e não pago

```sql
SELECT count(*) AS unpaid_completed
FROM appointments a
WHERE a.status = 'completed'
  AND NOT EXISTS (SELECT 1 FROM payments p WHERE p.appointment_id = a.id AND p.status = 'paid');
```
```
 unpaid_completed
------------------
            59587
```

```sql
SELECT t.id, t.name, count(*) AS unpaid_completed, sum(a.price) AS amount_at_risk
FROM appointments a
JOIN tenants t ON t.id = a.tenant_id
WHERE a.status = 'completed'
  AND NOT EXISTS (SELECT 1 FROM payments p WHERE p.appointment_id = a.id AND p.status = 'paid')
GROUP BY t.id
ORDER BY unpaid_completed DESC
LIMIT 5;
```
```
 id  |        name        | unpaid_completed | amount_at_risk
-----+--------------------+------------------+----------------
   1 | Rede Vida Clínicas |             5995 |     1785430.00
 160 | Salão Bem Estar    |             1294 |      124556.00
  75 | Salão Jardins      |             1277 |      129604.00
  96 | Clínica Imperial   |             1223 |      232183.00
  22 | Clínica Elite      |             1211 |      323915.00
```

Esse número inclui agendamentos com cobrança `pending`, com só uma tentativa `failed` e sem nenhum pagamento.
Um `LEFT JOIN payments ... WHERE p.id IS NULL` pegaria só o último caso. Um `JOIN payments ... WHERE status
<> 'paid'` erraria de outro jeito: contaria a tentativa `failed` de quem pagou na segunda tentativa.

## 6. Horário local

```sql
SELECT extract(hour FROM a.starts_at AT TIME ZONE t.timezone) AS local_hour,
       extract(hour FROM a.starts_at) AS sao_paulo_hour,
       count(*) AS appointments
FROM appointments a
JOIN tenants t ON t.id = a.tenant_id
WHERE a.tenant_id = 118
GROUP BY 1, 2
ORDER BY 1;
```
```
 local_hour | sao_paulo_hour | appointments
------------+----------------+--------------
          9 |             10 |          504
         10 |             11 |          705
         11 |             12 |          733
         12 |             13 |          348
         13 |             14 |          715
         14 |             15 |          740
         15 |             16 |          734
         16 |             17 |          722
         17 |             18 |          735
```

O meio-dia local (12h em Manaus, 13h em São Paulo) tem metade do movimento: é horário de almoço. Sem o
`AT TIME ZONE`, a conclusão seria "13h é o horário fraco", o que está errado para essa loja.

## 7. Constraints novas

```sql
ALTER TABLE services ADD CONSTRAINT services_duration_step CHECK (duration_minutes % 15 = 0);
UPDATE services SET duration_minutes = 50 WHERE id = 1;
```
```
ERROR:  new row for relation "services" violates check constraint "services_duration_step"
DETAIL:  Failing row contains (1, 1, Consulta clínica geral, Consulta de rotina com clínico geral, 280.00, 50, t, 2023-03-01 09:09:54.75431-03).
```

```sql
ALTER TABLE services ADD CONSTRAINT services_tenant_id_name_key UNIQUE (tenant_id, name);
INSERT INTO services (tenant_id, name, price, duration_minutes)
SELECT tenant_id, name, 10, 15 FROM services WHERE id = 1;
```
```
ERROR:  duplicate key value violates unique constraint "services_tenant_id_name_key"
DETAIL:  Key (tenant_id, name)=(1, Consulta clínica geral) already exists.
```

```sql
ALTER TABLE services DROP CONSTRAINT services_duration_step;
ALTER TABLE services DROP CONSTRAINT services_tenant_id_name_key;
```

Os dois `ADD CONSTRAINT` funcionaram de primeira porque os dados existentes já obedeciam às regras: o catálogo
só tem durações de 15 a 60 e nenhum tenant repete nome de serviço. Se não obedecessem, o `ALTER` falharia
como na seção 4.4.

## 8. Planejando a deduplicação

Uma primeira versão "natural" conta os agendamentos de cada duplicado com uma subquery por linha:

```sql
SELECT count(*) AS customers_to_remove, sum(n_appts) AS appointments_to_repoint
FROM customers c
JOIN (SELECT tenant_id, lower(email) AS email_key, min(id) AS keeper_id
      FROM customers WHERE email IS NOT NULL
      GROUP BY 1, 2 HAVING count(*) > 1) g
  ON g.tenant_id = c.tenant_id AND g.email_key = lower(c.email) AND c.id <> g.keeper_id
CROSS JOIN LATERAL (SELECT count(*) AS n_appts FROM appointments a WHERE a.customer_id = c.id) x;
```
```
 customers_to_remove | appointments_to_repoint
---------------------+-------------------------
                 553 |                    4741

Time: 70657.299 ms (01:10.657)
```

O resultado está certo, mas levou **70 segundos**: a subquery `LATERAL` roda uma vez para cada um dos 553
duplicados e, sem índice em `appointments.customer_id`, cada execução lê a tabela inteira. Agregando
`appointments` **uma vez** e juntando o resultado:

```sql
SELECT count(*) AS customers_to_remove, coalesce(sum(x.n_appts), 0) AS appointments_to_repoint
FROM customers c
JOIN (SELECT tenant_id, lower(email) AS email_key, min(id) AS keeper_id
      FROM customers WHERE email IS NOT NULL
      GROUP BY 1, 2 HAVING count(*) > 1) g
  ON g.tenant_id = c.tenant_id AND g.email_key = lower(c.email) AND c.id <> g.keeper_id
LEFT JOIN (SELECT customer_id, count(*) AS n_appts FROM appointments GROUP BY customer_id) x
  ON x.customer_id = c.id;
```
```
 customers_to_remove | appointments_to_repoint
---------------------+-------------------------
                 553 |                    4741

Time: 1000.363 ms (00:01.000)
```

553 = 1.105 linhas em grupos − 552 que ficam (uma por grupo). Com um índice em `customer_id` (módulo 02),
a primeira forma também ficaria rápida. A execução real (UPDATE dos agendamentos + DELETE dos duplicados
numa transação) fica para o módulo 05, com CTEs.

## 9. Fan-out

Juntar tudo direto produz, para cada tenant, **cada pagamento × cada agendamento** do tenant: o `sum` soma
cada pagamento uma vez por agendamento. `count(DISTINCT a.id)` mascara o problema na contagem, mas não na soma:

```sql
SELECT t.id, sum(p.amount) AS revenue, count(DISTINCT a.id) AS completed
FROM tenants t
JOIN payments p     ON p.tenant_id = t.id AND p.status = 'paid'
                   AND p.paid_at >= '2026-01-01' AND p.paid_at < '2027-01-01'
JOIN appointments a ON a.tenant_id = t.id AND a.status = 'completed'
                   AND a.starts_at >= '2026-01-01' AND a.starts_at < '2027-01-01'
WHERE t.id = 200
GROUP BY t.id;
```
```
 id  |   revenue   | completed
-----+-------------+-----------
 200 | 19765800.50 |       433
```

Certo: agregar cada tabela separadamente (uma linha por tenant) e só então juntar.

```sql
SELECT t.id, t.name, r.revenue, c.completed
FROM tenants t
JOIN (SELECT tenant_id, sum(amount) AS revenue FROM payments
      WHERE status = 'paid' AND paid_at >= '2026-01-01' AND paid_at < '2027-01-01'
      GROUP BY tenant_id) r ON r.tenant_id = t.id
JOIN (SELECT tenant_id, count(*) AS completed FROM appointments
      WHERE status = 'completed' AND starts_at >= '2026-01-01' AND starts_at < '2027-01-01'
      GROUP BY tenant_id) c ON c.tenant_id = t.id
ORDER BY r.revenue DESC
LIMIT 5;
```
```
 id  |        name        |   revenue   | completed
-----+--------------------+-------------+-----------
   1 | Rede Vida Clínicas | 14496277.00 |     50010
  22 | Clínica Elite      |  2832400.00 |     10250
 198 | Clínica Equilíbrio |  2208459.00 |     10178
 106 | Clínica Vida       |  2052976.50 |      8561
  96 | Clínica Imperial   |  2046380.50 |     10836
```

A mesma consulta com `WHERE t.id = 200` dá `revenue = 45648.50`, `completed = 433`. A versão errada inflou a
receita em **433 vezes** (19.765.800,50 / 45.648,50 = 433): cada pagamento foi somado uma vez para cada um dos
433 agendamentos.
