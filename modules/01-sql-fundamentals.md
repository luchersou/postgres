# Módulo 01 — SQL fundamentals

Joins, agregações, `GROUP BY`/`HAVING` e constraints, usando as tabelas do [modelo central](../00-schema.md).

**Antes de começar**, volte o banco ao estado inicial:

```bash
docker compose exec db psql -U postgres -d lab -f /sql/reset.sql
```

> Os tempos (`Time: ...`) mostrados vêm da máquina onde o material foi escrito e servem só para comparar
> ordens de grandeza. As linhas e os números devem bater exatamente com os seus.

---

## 1. Como o Postgres "lê" um SELECT

A grosso modo: você escreve `SELECT ... FROM ... WHERE ...`, mas o banco avalia em outra ordem:

```
FROM / JOIN  →  WHERE  →  GROUP BY  →  HAVING  →  SELECT  →  DISTINCT  →  ORDER BY  →  LIMIT
```

Essa é a ordem **lógica** (o que cada cláusula "enxerga"); o planner pode executar fisicamente de outro jeito,
desde que o resultado seja o mesmo. Duas consequências práticas:

- `WHERE` filtra **linhas** antes de agrupar; `HAVING` filtra **grupos** depois de agrupar.
- Um alias criado no `SELECT` ainda não existe no `WHERE`, mas já existe no `ORDER BY`.

```sql
SELECT name, price * 0.9 AS discounted FROM services WHERE discounted > 1000;
```
```
ERROR:  column "discounted" does not exist
LINE 1: ...me, price * 0.9 AS discounted FROM services WHERE discounted...
```

```sql
SELECT name, price * 0.9 AS discounted
FROM services
WHERE price * 0.9 > 1000          -- repete a expressão no WHERE
ORDER BY discounted DESC          -- mas o alias vale no ORDER BY
LIMIT 3;
```
```
              name              | discounted
--------------------------------+------------
 Aplicação de toxina botulínica |   1354.500
 Aplicação de toxina botulínica |   1336.500
 Aplicação de toxina botulínica |   1327.500
```

---

## 2. Joins

### 2.1 INNER JOIN: só o que casa dos dois lados

A agenda do Studio Horizonte (tenant 2) em 10/12/2026. Cada `JOIN` traz o nome de uma tabela relacionada;
um agendamento só aparece se encontrar profissional, cliente **e** serviço.

```sql
SELECT a.starts_at::time AS starts, u.name AS staff, c.name AS customer, s.name AS service, a.status
FROM appointments a
JOIN users u     ON u.id = a.staff_id
JOIN customers c ON c.id = a.customer_id
JOIN services s  ON s.id = a.service_id
WHERE a.tenant_id = 2
  AND a.starts_at >= '2026-12-10' AND a.starts_at < '2026-12-11'
ORDER BY a.starts_at, u.name;
```
```
  starts  |       staff        |      customer      |      service       |  status
----------+--------------------+--------------------+--------------------+-----------
 10:00:00 | Mateus Costa       | Daniel Pereira     | Personal training  | cancelled
 11:00:00 | Felipe Freitas     | Camila Lopes       | Personal training  | completed
 13:00:00 | Larissa Gomes      | Gustavo Teixeira   | Pilates individual | no_show
 14:00:00 | Daniel Martins     | Mariana Nascimento | Pilates individual | no_show
 ...                                                                  (16 linhas no total)
 16:00:00 | Mateus Costa       | Rafael Barbosa     | Pilates em dupla   | cancelled
```

Repare no filtro de data: `>= '2026-12-10' AND < '2026-12-11'` (intervalo semiaberto). Ele funciona para
`timestamptz` sem se preocupar com 23:59:59.999, e é o formato que um índice em `starts_at` consegue usar
(módulo 02). `starts_at::date = '2026-12-10'` daria o mesmo resultado aqui, mas impede o uso de índice comum.

### 2.2 LEFT JOIN: filtro no `ON` × filtro no `WHERE`

Quantos atendimentos cada profissional da Barbearia Bossa (tenant 134) fez em novembro de 2026,
**incluindo quem fez zero**? A versão intuitiva coloca o filtro de data no `WHERE`:

```sql
SELECT u.name, u.is_active, count(a.id) AS appointments
FROM users u
LEFT JOIN appointments a ON a.staff_id = u.id
WHERE u.tenant_id = 134 AND u.role <> 'admin'
  AND a.starts_at >= '2026-11-01' AND a.starts_at < '2026-12-01'
GROUP BY u.id
ORDER BY u.name;
```
```
      name      | is_active | appointments
----------------+-----------+--------------
 Nicolas Ramos  | t         |           43
 Patrícia Souza | t         |           50
 Pedro Teixeira | t         |           53
```

Sumiram dois profissionais. O `LEFT JOIN` gera, para quem não tem agendamento, uma linha com `a.*` = `NULL`;
o `WHERE` roda **depois** e `NULL >= '2026-11-01'` não é verdadeiro, então essas linhas caem. Na prática, o
`LEFT JOIN` virou `INNER JOIN`. Condições sobre a tabela da direita vão no `ON`:

```sql
SELECT u.name, u.is_active, count(a.id) AS appointments, count(*) AS count_star
FROM users u
LEFT JOIN appointments a ON a.staff_id = u.id
                        AND a.starts_at >= '2026-11-01' AND a.starts_at < '2026-12-01'
WHERE u.tenant_id = 134 AND u.role <> 'admin'
GROUP BY u.id
ORDER BY u.name;
```
```
      name       | is_active | appointments | count_star
-----------------+-----------+--------------+------------
 Nicolas Ramos   | t         |           43 |         43
 Patrícia Souza  | t         |           50 |         50
 Pedro Teixeira  | t         |           53 |         53
 Rafaela Ribeiro | f         |            0 |          1
 Rodrigo Barbosa | f         |            0 |          1
```

Dois detalhes:

- `count(a.id)` conta só valores não nulos → 0 para quem não casou. `count(*)` conta **linhas**, e a linha
  "vazia" do LEFT JOIN existe → 1. Em LEFT JOIN, conte uma coluna da direita.
- `GROUP BY u.id` permite selecionar `u.name` sem agrupá-lo: como `id` é a PK, o Postgres sabe que `name` é
  funcionalmente dependente dele.

### 2.3 Anti-join: "quem NÃO tem"

Clientes que nunca agendaram nada. Duas formas equivalentes:

```sql
SELECT count(*) FROM customers c LEFT JOIN appointments a ON a.customer_id = c.id WHERE a.id IS NULL;
SELECT count(*) FROM customers c WHERE NOT EXISTS (SELECT 1 FROM appointments a WHERE a.customer_id = c.id);
```
```
 count
-------
  2026        ← as duas retornam 2026 (≈ 250 ms cada)
```

Aqui o `IS NULL` no `WHERE` é proposital: queremos exatamente as linhas que não casaram. Prefira `NOT EXISTS`:
expressa a intenção e não tem a armadilha a seguir.

### 2.4 Armadilha: `NOT IN` com NULL

Quais funcionários **não** mudaram status de nenhum agendamento em dezembro? `audit_logs.actor_user_id` é
`NULL` quando quem agiu foi o cliente:

```sql
SELECT count(*) AS events, count(actor_user_id) AS with_actor
FROM audit_logs WHERE action = 'appointment.status_changed' AND created_at >= '2026-12-01';
```
```
 events | with_actor
--------+------------
  38056 |      29400
```

```sql
SELECT count(*) FROM users
WHERE id NOT IN (SELECT actor_user_id FROM audit_logs
                 WHERE action = 'appointment.status_changed' AND created_at >= '2026-12-01');
```
```
 count
-------
     0
```

```sql
SELECT count(*) FROM users u
WHERE NOT EXISTS (SELECT 1 FROM audit_logs l
                  WHERE l.actor_user_id = u.id
                    AND l.action = 'appointment.status_changed' AND l.created_at >= '2026-12-01');
```
```
 count
-------
   110
```

Por que zero? `x NOT IN (1, 2, NULL)` significa `x <> 1 AND x <> 2 AND x <> NULL`. `x <> NULL` é `NULL`
(desconhecido), então a expressão inteira nunca é `true`. **Um único NULL na subquery zera o `NOT IN`.**
`NOT EXISTS` não tem esse problema. Se precisar usar `NOT IN`, filtre `WHERE actor_user_id IS NOT NULL`
na subquery.

### 2.5 Armadilha: fan-out (join 1:N multiplica linhas)

Receita de novembro do tenant 2, pelos agendamentos concluídos:

```sql
SELECT count(*) AS appointments, sum(price) AS revenue
FROM appointments
WHERE tenant_id = 2 AND status = 'completed'
  AND starts_at >= '2026-11-01' AND starts_at < '2026-12-01';
```
```
 appointments | revenue
--------------+----------
          335 | 41387.00
```

Agora alguém junta `payments` "para garantir que foi pago":

```sql
SELECT count(*) AS rows_after_join, sum(a.price) AS revenue, count(DISTINCT a.id) AS appointments
FROM appointments a
JOIN payments p ON p.appointment_id = a.id
WHERE a.tenant_id = 2 AND a.status = 'completed'
  AND a.starts_at >= '2026-11-01' AND a.starts_at < '2026-12-01';
```
```
 rows_after_join | revenue  | appointments
-----------------+----------+--------------
             340 | 41839.00 |          328
```

Dois erros ao mesmo tempo. A relação é 1:N: um agendamento com tentativa `failed` + `paid` aparece duas
vezes, e o preço é somado duas vezes (340 linhas para 328 agendamentos). E o `INNER JOIN` descartou os 7
agendamentos sem nenhum pagamento. O número "parece certo" e está errado nos dois sentidos.

Quando a tabela N só serve para **filtrar**, use `EXISTS` (não multiplica linhas):

```sql
SELECT count(*) AS appointments, sum(a.price) AS revenue
FROM appointments a
WHERE a.tenant_id = 2 AND a.status = 'completed'
  AND a.starts_at >= '2026-11-01' AND a.starts_at < '2026-12-01'
  AND EXISTS (SELECT 1 FROM payments p WHERE p.appointment_id = a.id AND p.status = 'paid');
```
```
 appointments | revenue
--------------+----------
          318 | 39155.00
```

Regra prática: antes de `sum()` sobre um join, pergunte "este join pode repetir a linha que estou somando?".
Se puder, agregue antes de juntar (exercício 9) ou use `EXISTS`.

### 2.6 Join com uma série gerada: dias sem movimento

`GROUP BY` sobre `appointments` não mostra o domingo, porque não há linhas no domingo. Para ter "um registro por
dia, inclusive zero", gere o calendário e faça LEFT JOIN nele:

```sql
SELECT d::date AS day, to_char(d, 'Dy') AS dow, count(a.id) AS appointments
FROM generate_series(timestamptz '2026-12-07', timestamptz '2026-12-13', interval '1 day') AS d
LEFT JOIN appointments a
       ON a.tenant_id = 2
      AND a.starts_at >= d AND a.starts_at < d + interval '1 day'
GROUP BY d
ORDER BY d;
```
```
    day     | dow | appointments
------------+-----+--------------
 2026-12-07 | Mon |            7
 2026-12-08 | Tue |           19
 2026-12-09 | Wed |           21
 2026-12-10 | Thu |           16
 2026-12-11 | Fri |           13
 2026-12-12 | Sat |           24
 2026-12-13 | Sun |            0
```

### 2.7 Armadilha: fuso horário em `timestamptz`

`timestamptz` guarda um instante; a exibição usa o `timezone` da **sessão** (aqui `America/Sao_Paulo`).
O Studio Jardins (tenant 118) fica em Manaus (UTC−4) e abre às 9h locais:

```sql
SELECT a.starts_at::time AS session_tz, (a.starts_at AT TIME ZONE t.timezone)::time AS tenant_local, count(*)
FROM appointments a JOIN tenants t ON t.id = a.tenant_id
WHERE a.tenant_id = 118
GROUP BY 1, 2 ORDER BY 1 LIMIT 3;
```
```
 session_tz | tenant_local | count
------------+--------------+-------
 10:00:00   | 09:00:00     |   504
 11:00:00   | 10:00:00     |   705
 12:00:00   | 11:00:00     |   733
```

`::time`, `::date`, `date_trunc` e `extract` sobre `timestamptz` usam o fuso da sessão. Para relatórios
"no horário da loja", converta com `AT TIME ZONE tenants.timezone` antes.

---

## 3. Agregações

### 3.1 `count(*)`, `count(col)`, `count(DISTINCT ...)` e NULL

Funções de agregação **ignoram NULL** (exceto `count(*)`, que conta linhas):

```sql
SELECT count(*)                       AS all_rows,
       count(email)                   AS with_email,
       count(DISTINCT email)          AS distinct_email,
       count(DISTINCT lower(email))   AS distinct_lower_email,
       count(birth_date)              AS with_birth_date,
       round(avg(extract(year FROM age(date '2026-12-15', birth_date))), 1) AS avg_age
FROM customers;
```
```
 all_rows | with_email | distinct_email | distinct_lower_email | with_birth_date | avg_age
----------+------------+----------------+----------------------+-----------------+---------
   158731 |     130371 |         127986 |               127194 |          103115 |    49.1
```

- `avg_age` é a média dos 103.115 clientes com data de nascimento, não dos 158.731.
- A diferença entre `distinct_email` e `distinct_lower_email` já denuncia e-mails iguais com caixa diferente
  (seção 4.4).

Agregação sobre zero linhas: `count` dá 0, mas `sum`/`avg`/`max` dão **NULL**:

```sql
SELECT sum(amount) AS sum_none, count(*) AS count_none, coalesce(sum(amount), 0) AS sum_coalesced
FROM payments WHERE tenant_id = 999;
```
```
 sum_none | count_none | sum_coalesced
----------+------------+---------------
          |          0 |             0
```

### 3.2 `FILTER` + `HAVING`: várias métricas num passe só

Taxa de no-show por tenant, só para tenants com pelo menos 10 mil atendimentos passados:

```sql
SELECT t.id, t.name,
       count(*) AS past_appointments,
       count(*) FILTER (WHERE a.status = 'no_show') AS no_shows,
       count(*) FILTER (WHERE a.status = 'no_show') / count(*) AS wrong_rate,
       round(100.0 * count(*) FILTER (WHERE a.status = 'no_show') / count(*), 2) AS no_show_pct
FROM tenants t
JOIN appointments a ON a.tenant_id = t.id
WHERE a.starts_at < '2026-12-15'
GROUP BY t.id
HAVING count(*) >= 10000
ORDER BY no_show_pct DESC
LIMIT 5;
```
```
 id  |       name       | past_appointments | no_shows | wrong_rate | no_show_pct
-----+------------------+-------------------+----------+------------+-------------
 138 | Salão Mar Azul   |             10263 |      756 |          0 |        7.37
 160 | Salão Bem Estar  |             26757 |     1966 |          0 |        7.35
  37 | Salão Horizonte  |             11382 |      830 |          0 |        7.29
 142 | Clínica Mar Azul |             17827 |     1298 |          0 |        7.28
  83 | Studio Vila Nova |             14186 |     1029 |          0 |        7.25
```

- `FILTER (WHERE ...)` restringe as linhas **só daquele agregado**. Substitui o antigo
  `sum(CASE WHEN ... THEN 1 ELSE 0 END)` e é mais legível.
- `wrong_rate` é 0 porque `bigint / bigint` é divisão **inteira**. Multiplicar por `100.0` (numeric) antes resolve.
- `WHERE a.starts_at < ...` corta linhas antes de agrupar (menos trabalho); `HAVING count(*) >= 10000` só pode
  ser avaliado depois que o grupo existe. Condição que não depende de agregado deve ir no `WHERE`.

### 3.3 HAVING sobre o resultado do grupo

Clientes do tenant 2 com 30 ou mais atendimentos concluídos em 2026:

```sql
SELECT c.id, c.name, count(*) AS visits_2026, max(a.starts_at)::date AS last_visit
FROM customers c
JOIN appointments a ON a.customer_id = c.id
WHERE c.tenant_id = 2
  AND a.status = 'completed'
  AND a.starts_at >= '2026-01-01'
GROUP BY c.id
HAVING count(*) >= 30
ORDER BY visits_2026 DESC;
```
```
  id   |      name      | visits_2026 | last_visit
-------+----------------+-------------+------------
 43776 | Isabela Soares |          53 | 2026-12-12
 55636 | Ana Carvalho   |          34 | 2026-12-09
```

### 3.4 Agrupando por período com `date_trunc`

Receita recebida por mês no 2º semestre (dezembro vai só até o relógio do dataset, dia 15):

```sql
SELECT date_trunc('month', paid_at)::date AS month,
       count(*) AS payments,
       sum(amount) AS revenue
FROM payments
WHERE status = 'paid'
  AND paid_at >= '2026-07-01' AND paid_at < '2026-12-15'
GROUP BY 1
ORDER BY 1;
```
```
   month    | payments |  revenue
------------+----------+------------
 2026-07-01 |    44757 | 6670236.50
 2026-08-01 |    43669 | 6560647.00
 2026-09-01 |    44282 | 6694036.00
 2026-10-01 |    47210 | 7147943.50
 2026-11-01 |    44170 | 6746277.50
 2026-12-01 |    24310 | 3698593.50
```

`GROUP BY 1` referencia a 1ª coluna do `SELECT`. É prático em consultas exploratórias; em código de
aplicação, prefira repetir a expressão.

### 3.5 Subtotais com `ROLLUP`

Receita de 2026 por ramo, com linha de total, numa única consulta:

```sql
SELECT coalesce(t.business_type::text, 'TOTAL') AS business_type,
       count(DISTINCT t.id) AS tenants,
       sum(p.amount) AS revenue_2026
FROM payments p
JOIN tenants t ON t.id = p.tenant_id
WHERE p.status = 'paid' AND p.paid_at >= '2026-01-01' AND p.paid_at < '2027-01-01'
GROUP BY ROLLUP (t.business_type)
ORDER BY GROUPING(t.business_type), revenue_2026 DESC;
```
```
 business_type | tenants | revenue_2026
---------------+---------+--------------
 clinic        |      45 |  45102996.50
 studio        |      59 |  16943145.50
 salon         |      53 |  11523658.00
 barbershop    |      43 |   3041755.50
 TOTAL         |     200 |  76611555.50
```

`ROLLUP (a)` = agrupar por `a` **e** por "nada" (total). Na linha de total a coluna vem `NULL`;
`GROUPING(col)` retorna 1 nessas linhas e serve para distinguir esse NULL de um NULL real e para ordenar.
Existem também `CUBE` e `GROUPING SETS` (ver documentação).

---

## 4. Constraints

A grosso modo: constraints são regras que o banco garante **sempre**, para qualquer cliente que escreva nele
(sua API, um script, um `psql` às 3h da manhã). Validação só na aplicação vale até o primeiro caminho que
não passa por ela.

| Tipo | Garante | No schema |
|---|---|---|
| `NOT NULL` | valor obrigatório | quase todas as colunas |
| `CHECK` | expressão verdadeira para a linha | `price >= 0`, `ends_at > starts_at` |
| `PRIMARY KEY` | único + não nulo; cria índice | todas as tabelas |
| `UNIQUE` | sem repetição; cria índice | nenhuma (de propósito) |
| `FOREIGN KEY` | o valor existe na tabela referenciada | `tenant_id`, `customer_id`... |
| `EXCLUDE` | sem "conflito" entre linhas (ex.: sobreposição) | módulo 04 |

### 4.1 Inspecionando as constraints de uma tabela

```sql
SELECT conname, contype, pg_get_constraintdef(oid) AS definition
FROM pg_constraint
WHERE conrelid = 'appointments'::regclass
ORDER BY contype, conname;
```
```
              conname              | contype |                     definition
-----------------------------------+---------+----------------------------------------------------
 appointments_price_check          | c       | CHECK ((price >= (0)::numeric))
 appointments_time_order           | c       | CHECK ((ends_at > starts_at))
 appointments_customer_id_fkey     | f       | FOREIGN KEY (customer_id) REFERENCES customers(id)
 appointments_service_id_fkey      | f       | FOREIGN KEY (service_id) REFERENCES services(id)
 appointments_staff_id_fkey        | f       | FOREIGN KEY (staff_id) REFERENCES users(id)
 appointments_tenant_id_fkey       | f       | FOREIGN KEY (tenant_id) REFERENCES tenants(id)
 appointments_created_at_not_null  | n       | NOT NULL created_at
 ...                                                     (11 linhas NOT NULL)
 appointments_pkey                 | p       | PRIMARY KEY (id)
```

> **Depende de versão:** as linhas `contype = 'n'` (NOT NULL como constraint nomeada em `pg_constraint`)
> existem a partir do **PostgreSQL 18**. Até o 17, NOT NULL era só um flag em `pg_attribute.attnotnull`
> e não aparecia nesta consulta. No psql, `\d appointments` mostra tudo de forma resumida.

### 4.2 Cada tipo de violação

```sql
-- CHECK
INSERT INTO appointments (tenant_id, customer_id, staff_id, service_id, starts_at, ends_at, price)
VALUES (2, 1, 1, 1, '2026-12-20 10:00', '2026-12-20 09:00', 100);
```
```
ERROR:  new row for relation "appointments" violates check constraint "appointments_time_order"
DETAIL:  Failing row contains (1267933, 2, 1, 1, 1, 2026-12-20 10:00:00-03, 2026-12-20 09:00:00-03, scheduled, 100.00, null, 2026-12-18 21:40:55.318593-03, 2026-12-18 21:40:55.318593-03).
```

```sql
-- FOREIGN KEY
INSERT INTO appointments (tenant_id, customer_id, staff_id, service_id, starts_at, ends_at, price)
VALUES (2, 999999999, 1, 1, '2026-12-20 10:00', '2026-12-20 11:00', 100);
```
```
ERROR:  insert or update on table "appointments" violates foreign key constraint "appointments_customer_id_fkey"
DETAIL:  Key (customer_id)=(999999999) is not present in table "customers".
```

```sql
-- enum: o tipo já é uma restrição
UPDATE appointments SET status = 'done' WHERE id = 1;
```
```
ERROR:  invalid input value for enum appointment_status: "done"
```

```sql
-- CHECK de várias colunas: paid_at preenchido <=> status paid/refunded
UPDATE payments SET status = 'paid' WHERE id = (SELECT min(id) FROM payments WHERE status = 'pending');
```
```
ERROR:  new row for relation "payments" violates check constraint "payments_paid_at_consistency"
DETAIL:  Failing row contains (646, 141, 20166, 185.00, pix, paid, null, 2025-01-01 09:30:02.832384-03).
```

```sql
-- GENERATED ALWAYS AS IDENTITY: o banco escolhe o id
INSERT INTO tenants (id, name, slug, business_type) VALUES (500, 'X', 'x', 'clinic');
```
```
ERROR:  cannot insert a non-DEFAULT value into column "id"
DETAIL:  Column "id" is an identity column defined as GENERATED ALWAYS.
HINT:  Use OVERRIDING SYSTEM VALUE to override.
```

Repare no primeiro erro: a linha rejeitada já tinha `id = 1267933`. A sequência é consumida **antes** da
validação e não volta atrás, nem em erro nem em `ROLLBACK`. Buracos na numeração são normais; nunca use o id
para contar linhas nem dependa de ids contíguos.

### 4.3 UNIQUE cria um índice

E-mail de login deve ser único dentro do tenant:

```sql
ALTER TABLE users ADD CONSTRAINT users_tenant_id_email_key UNIQUE (tenant_id, email);
SELECT indexname, indexdef FROM pg_indexes WHERE tablename = 'users';
```
```
         indexname         |                                           indexdef
---------------------------+----------------------------------------------------------------------------------------------
 users_pkey                | CREATE UNIQUE INDEX users_pkey ON public.users USING btree (id)
 users_tenant_id_email_key | CREATE UNIQUE INDEX users_tenant_id_email_key ON public.users USING btree (tenant_id, email)
```

```sql
INSERT INTO users (tenant_id, name, email)
SELECT tenant_id, 'Duplicate', email FROM users WHERE id = 1;
```
```
ERROR:  duplicate key value violates unique constraint "users_tenant_id_email_key"
DETAIL:  Key (tenant_id, email)=(1, carla.lima@rede-vida-clinicas-1.com.br) already exists.
```

A unicidade é verificada pelo índice B-tree que a constraint cria. É por isso que o schema central não tem
`UNIQUE`: todo índice entra nas comparações do módulo 02.

### 4.4 Adicionar UNIQUE em dados que já existem

O mesmo para clientes:

```sql
ALTER TABLE customers ADD CONSTRAINT customers_tenant_id_email_key UNIQUE (tenant_id, email);
```
```
ERROR:  could not create unique index "customers_tenant_id_email_key"
DETAIL:  Key (tenant_id, email)=(1, vitoria.costa@gmail.com) is duplicated.
```

O `ALTER` valida a tabela inteira e falha no primeiro conflito. Para ver **todos**, use `GROUP BY ... HAVING`.
Comparando com `lower()`, porque `Ana@x.com` e `ana@x.com` são o mesmo endereço na prática:

```sql
SELECT tenant_id, lower(email) AS email, count(*) AS n, array_agg(id ORDER BY id) AS ids
FROM customers
WHERE email IS NOT NULL
GROUP BY tenant_id, lower(email)
HAVING count(*) > 1
ORDER BY n DESC, tenant_id
LIMIT 5;
```
```
 tenant_id |              email              | n |         ids
-----------+---------------------------------+---+---------------------
        35 | bruno.cardoso@gmail.com         | 3 | {11641,26107,52507}
         1 | bruno.ferreira@icloud.com       | 2 | {81873,99822}
         1 | caio.freitas1990@hotmail.com    | 2 | {57855,134756}
         1 | camila.goncalves@gmail.com      | 2 | {6025,68768}
         1 | beatriz.rodrigues7823@gmail.com | 2 | {59580,85756}
```

```sql
SELECT count(*) AS groups, sum(n) AS rows, sum(n) FILTER (WHERE exact) AS rows_exact
FROM (SELECT count(*) AS n, count(DISTINCT email) = 1 AS exact
      FROM customers WHERE email IS NOT NULL
      GROUP BY tenant_id, lower(email) HAVING count(*) > 1) s;
```
```
 groups | rows | rows_exact
--------+------+------------
    552 | 1105 |         97
```

São 552 grupos. Só 97 linhas estão em grupos de cópias **idênticas**, e as outras diferem apenas na caixa.
Uma `UNIQUE (tenant_id, email)` não pegaria esses casos; a regra certa é unicidade de `lower(email)`, que
exige um **índice único de expressão** (`CREATE UNIQUE INDEX ... ((lower(email)))`). Constraint `UNIQUE`
não aceita expressões. Isso é assunto do módulo 02, e limpar as duplicatas é o exercício 8.

E os 28.360 clientes **sem** e-mail? Não violam nada: em `UNIQUE`, `NULL` é diferente de `NULL`, então
infinitas linhas podem ter `email IS NULL`. Desde o **PostgreSQL 15** existe `UNIQUE NULLS NOT DISTINCT`
para tratar NULLs como iguais (aqui não faria sentido).

### 4.5 FOREIGN KEY no DELETE, e quanto ela custa

```sql
DELETE FROM customers WHERE id = 1;
```
```
ERROR:  update or delete on table "customers" violates foreign key constraint "appointments_customer_id_fkey" on table "appointments"
DETAIL:  Key (id)=(1) is still referenced from table "appointments".
```

O padrão (`NO ACTION`) impede apagar o pai enquanto houver filhos. As alternativas são declaradas na FK:
`ON DELETE CASCADE` (apaga os filhos junto), `SET NULL`, `SET DEFAULT` e `RESTRICT` (como `NO ACTION`, mas
checado imediatamente mesmo em constraints adiáveis). Para dados de negócio como agendamentos, quase sempre se
quer bloquear e não apagar em cascata.

Apagar um cliente **sem** agendamentos funciona. Mas veja onde o tempo vai (transação desfeita no fim):

```sql
BEGIN;
EXPLAIN (ANALYZE, COSTS OFF, SUMMARY ON)
DELETE FROM customers WHERE id = 84;
ROLLBACK;
```
```
 Delete on customers (actual time=0.135..0.136 rows=0.00 loops=1)
   ->  Index Scan using customers_pkey on customers (actual time=0.036..0.037 rows=1.00 loops=1)
         Index Cond: (id = 84)
 ...
 Trigger for constraint appointments_customer_id_fkey: time=201.090 calls=1
 Execution Time: 201.403 ms
```

Apagar a linha custou 0,1 ms; **verificar a FK custou 201 ms**. Para saber se algum agendamento referencia
o cliente 84, o Postgres procura em `appointments.customer_id`, e essa coluna não tem índice, então ele lê
1,27 milhão de linhas. O Postgres **cria índice automaticamente para PK e UNIQUE, mas não para a coluna que
referencia (FK)**. Vamos medir e corrigir isso no módulo 02 (o `EXPLAIN` é detalhado no módulo 03).

### 4.6 Garantindo que tudo pertence ao mesmo tenant (FK composta)

As FKs atuais garantem que o cliente **existe**, não que ele é **do mesmo tenant** do agendamento. Teste
(dentro de uma transação desfeita):

```sql
BEGIN;
INSERT INTO appointments (tenant_id, customer_id, staff_id, service_id, starts_at, ends_at, price)
SELECT 2,
       (SELECT min(id) FROM customers WHERE tenant_id = 3),        -- cliente de OUTRO tenant
       (SELECT min(id) FROM users WHERE tenant_id = 2 AND role = 'staff'),
       (SELECT min(id) FROM services WHERE tenant_id = 2),
       '2026-12-21 10:00', '2026-12-21 11:00', 120
RETURNING id, tenant_id, customer_id, (SELECT tenant_id FROM customers c WHERE c.id = customer_id) AS customer_tenant;
ROLLBACK;
```
```
   id    | tenant_id | customer_id | customer_tenant
---------+-----------+-------------+-----------------
 1267935 |         2 |        8665 |               3
```

O banco aceitou: um vazamento de dados entre empresas esperando para acontecer. A correção é fazer a FK
incluir o `tenant_id`. Ela precisa de uma chave única **composta** no lado referenciado:

```sql
ALTER TABLE customers ADD CONSTRAINT customers_tenant_id_id_key UNIQUE (tenant_id, id);   -- Time: 112.925 ms
ALTER TABLE appointments
  ADD CONSTRAINT appointments_customer_same_tenant_fkey
  FOREIGN KEY (tenant_id, customer_id) REFERENCES customers (tenant_id, id);           -- Time: 835.568 ms
```

`UNIQUE (tenant_id, id)` parece redundante (`id` sozinho já é único), mas FK só pode apontar para colunas com
PK/UNIQUE exatamente iguais. O `ADD FOREIGN KEY` levou 0,8 s porque validou as 1,27 milhão de linhas
existentes. Durante isso a tabela fica travada para escrita. No módulo 08 veremos `NOT VALID` + `VALIDATE`
para fazer isso em produção sem bloquear.

Repetindo o mesmo INSERT:

```
ERROR:  insert or update on table "appointments" violates foreign key constraint "appointments_customer_same_tenant_fkey"
DETAIL:  Key (tenant_id, customer_id)=(2, 8665) is not present in table "customers".
```

O mesmo vale para `staff_id`, `service_id` e `payments.appointment_id`. O módulo 07 (RLS) protege a
**leitura** entre tenants; a FK composta protege a **integridade** dos dados.

---

## 5. Armadilhas comuns (resumo)

1. Filtro da tabela da direita no `WHERE` de um `LEFT JOIN` transforma-o em `INNER JOIN` (2.2).
2. `count(*)` em LEFT JOIN conta a linha vazia; use `count(coluna_da_direita)` (2.2).
3. `NOT IN (subquery)` com algum NULL retorna zero linhas; use `NOT EXISTS` (2.4).
4. `sum()` depois de join 1:N soma em dobro; agregue antes ou use `EXISTS` (2.5).
5. `::date`, `date_trunc` e `extract` em `timestamptz` usam o fuso da sessão (2.7).
6. `sum`/`avg` de zero linhas é `NULL`, não 0 (3.1); `bigint / bigint` é divisão inteira (3.2).
7. Condições sem agregado no `HAVING` em vez do `WHERE`: funciona, mas agrupa linhas à toa (3.2).
8. `UNIQUE` trata NULLs como distintos e não normaliza caixa (4.4).
9. FK não cria índice na coluna que referencia; `DELETE` no pai fica lento (4.5).
10. FK simples não garante mesmo tenant; use FK composta com `tenant_id` (4.6).

## 6. Desfazendo o que este módulo criou

As transações de teste terminaram em `ROLLBACK` e os erros não gravaram nada. Restam as constraints criadas
em 4.3 e 4.6:

```sql
ALTER TABLE appointments DROP CONSTRAINT appointments_customer_same_tenant_fkey;
ALTER TABLE customers    DROP CONSTRAINT customers_tenant_id_id_key;
ALTER TABLE users        DROP CONSTRAINT users_tenant_id_email_key;
```

Conferência (só as FKs originais do schema devem restar):

```sql
SELECT conrelid::regclass, conname FROM pg_constraint
WHERE connamespace = 'public'::regnamespace AND contype IN ('u', 'f')
ORDER BY 1, 2;
```
```
   conrelid   |            conname
--------------+-------------------------------
 users        | users_tenant_id_fkey
 customers    | customers_tenant_id_fkey
 services     | services_tenant_id_fkey
 appointments | appointments_customer_id_fkey
 appointments | appointments_service_id_fkey
 appointments | appointments_staff_id_fkey
 appointments | appointments_tenant_id_fkey
 payments     | payments_appointment_id_fkey
 payments     | payments_tenant_id_fkey
```

Ou simplesmente rode `sql/reset.sql` de novo. Isso também volta as sequências, que avançaram com os inserts
que falharam.

## 7. Documentação oficial

- [SELECT](https://www.postgresql.org/docs/current/sql-select.html) e
  [Table expressions: joins](https://www.postgresql.org/docs/current/queries-table-expressions.html#QUERIES-JOIN)
- [GROUP BY e HAVING](https://www.postgresql.org/docs/current/queries-table-expressions.html#QUERIES-GROUP) ·
  [GROUPING SETS, CUBE e ROLLUP](https://www.postgresql.org/docs/current/queries-table-expressions.html#QUERIES-GROUPING-SETS)
- [Funções de agregação](https://www.postgresql.org/docs/current/functions-aggregate.html) ·
  [Expressões de agregação (FILTER)](https://www.postgresql.org/docs/current/sql-expressions.html#SYNTAX-AGGREGATES)
- [EXISTS, IN, NOT IN](https://www.postgresql.org/docs/current/functions-subquery.html)
- [generate_series](https://www.postgresql.org/docs/current/functions-srf.html) ·
  [AT TIME ZONE](https://www.postgresql.org/docs/current/functions-datetime.html#FUNCTIONS-DATETIME-ZONECONVERT)
- [Constraints](https://www.postgresql.org/docs/current/ddl-constraints.html) ·
  [ALTER TABLE](https://www.postgresql.org/docs/current/sql-altertable.html) ·
  [Identity columns](https://www.postgresql.org/docs/current/ddl-identity-columns.html) ·
  [pg_constraint](https://www.postgresql.org/docs/current/catalog-pg-constraint.html)

## 8. Exercícios

[exercises/01-sql-fundamentals.md](../exercises/01-sql-fundamentals.md) · soluções em
[exercises/solutions/01-sql-fundamentals.md](../exercises/solutions/01-sql-fundamentals.md)
