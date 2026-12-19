-- postgres-lab: deterministic seed
--
-- * Deterministic: setseed() + no parallelism => same data on every run.
-- * Dataset clock is fixed at 2026-12-15 00:00 (America/Sao_Paulo):
--   appointments before it are past (completed/cancelled/no_show),
--   after it are future (scheduled/confirmed/cancelled), up to 2027-01-31.
-- * Appointments are generated on a 1-hour slot grid per staff member,
--   so non-cancelled appointments of the same staff never overlap.
-- * Creates NO indexes besides the primary keys.
-- * Must run right after 00-schema.sql (empty tables, fresh identities).

\set ON_ERROR_STOP on
\set now_ts '2026-12-15 00:00:00-03'

SET client_min_messages = warning;
SET timezone = 'America/Sao_Paulo';
SET max_parallel_workers_per_gather = 0;   -- parallel plans would break determinism
SET work_mem = '256MB';
SELECT setseed(0.42) \gset

-- ---------------------------------------------------------------------------
-- Static vocabularies
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE seed_words AS
SELECT
    ARRAY['Ana','Bruno','Carla','Daniel','Eduarda','Felipe','Gabriela','Henrique','Isabela','João',
          'Juliana','Lucas','Larissa','Mateus','Mariana','Nicolas','Patrícia','Pedro','Rafaela','Rodrigo',
          'Sofia','Thiago','Vitória','Gustavo','Beatriz','Leonardo','Camila','Rafael','Fernanda','Diego',
          'Letícia','André','Amanda','Caio','Júlia','Marcelo','Helena','Vinícius','Laura','Otávio'] AS first_names,
    ARRAY['Silva','Santos','Oliveira','Souza','Rodrigues','Ferreira','Alves','Pereira','Lima','Gomes',
          'Costa','Ribeiro','Martins','Carvalho','Almeida','Lopes','Soares','Fernandes','Vieira','Barbosa',
          'Rocha','Dias','Nascimento','Andrade','Moreira','Nunes','Marques','Machado','Mendes','Freitas',
          'Cardoso','Ramos','Gonçalves','Santana','Teixeira','Araújo','Pinto','Correia','Cavalcanti','Monteiro'] AS last_names,
    ARRAY['Aurora','Central','Prime','Bela Vista','Jardins','Imperial','Bem Estar','Vila Nova','Harmonia','Essência',
          'Nova Era','Elite','Vida','Equilíbrio','Bossa','Raízes','Horizonte','Primavera','Mar Azul','Paulista'] AS business_words,
    ARRAY['Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X)',
          'Mozilla/5.0 (Linux; Android 15; SM-S921B)',
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/131.0',
          'Mozilla/5.0 (Macintosh; Intel Mac OS X 14_5) Safari/605.1',
          'AgendaApp/4.2.0 (iOS)',
          'AgendaApp/4.2.0 (Android)'] AS user_agents;

-- accent map used to build slugs and e-mails
\set accents_from 'áàâãéêíóôõúüç'
\set accents_to   'aaaaeeiooouuc'

CREATE TEMP TABLE seed_catalog (business_type business_type, ord int, name text, description text, base_price numeric, duration int);
INSERT INTO seed_catalog VALUES
 ('barbershop',1,'Corte masculino','Corte na tesoura ou máquina, com lavagem e finalização',45,30),
 ('barbershop',2,'Barba','Barba com toalha quente, navalha e hidratação',35,30),
 ('barbershop',3,'Corte + barba','Combo de corte masculino e barba completa',75,60),
 ('barbershop',4,'Sobrancelha','Design de sobrancelha masculina na navalha',20,15),
 ('barbershop',5,'Corte infantil','Corte para crianças de até 12 anos',35,30),
 ('barbershop',6,'Pigmentação de barba','Pigmentação para preencher falhas da barba',40,30),
 ('barbershop',7,'Hidratação capilar','Hidratação profunda com máscara e vapor',50,30),
 ('barbershop',8,'Platinado','Descoloração global com matização',180,60),
 ('clinic',1,'Consulta clínica geral','Consulta de rotina com clínico geral',250,30),
 ('clinic',2,'Retorno','Retorno de consulta em até 30 dias',100,15),
 ('clinic',3,'Consulta dermatológica','Avaliação de pele, cabelo e unhas',350,45),
 ('clinic',4,'Fisioterapia - sessão','Sessão de fisioterapia ortopédica',150,45),
 ('clinic',5,'Consulta nutricional','Avaliação nutricional com plano alimentar',300,60),
 ('clinic',6,'Limpeza de pele','Limpeza de pele profunda com extração',180,60),
 ('clinic',7,'Bioimpedância','Exame de composição corporal por bioimpedância',80,15),
 ('clinic',8,'Aplicação de toxina botulínica','Aplicação estética de toxina botulínica',1200,45),
 ('studio',1,'Pilates individual','Aula de pilates em aparelhos, individual',120,60),
 ('studio',2,'Pilates em dupla','Aula de pilates em aparelhos para duas pessoas',90,60),
 ('studio',3,'Personal training','Treino personalizado com acompanhamento',150,60),
 ('studio',4,'Avaliação física','Avaliação postural e de condicionamento físico',100,45),
 ('studio',5,'Yoga individual','Aula particular de yoga',110,60),
 ('studio',6,'Liberação miofascial','Sessão de liberação miofascial com rolos e bolas',90,30),
 ('studio',7,'Alongamento assistido','Sessão de alongamento assistido',70,30),
 ('studio',8,'Aula experimental','Primeira aula para conhecer o estúdio',40,30),
 ('salon',1,'Corte feminino','Corte feminino com lavagem e escova',120,60),
 ('salon',2,'Escova','Escova modeladora com lavagem',70,45),
 ('salon',3,'Manicure','Cutilagem e esmaltação das mãos',40,45),
 ('salon',4,'Pedicure','Cutilagem e esmaltação dos pés',45,45),
 ('salon',5,'Coloração','Coloração global com tinta sem amônia',250,60),
 ('salon',6,'Hidratação','Hidratação capilar com ampola',90,45),
 ('salon',7,'Design de sobrancelhas','Design de sobrancelhas com henna',50,30),
 ('salon',8,'Maquiagem','Maquiagem social para eventos',180,60);

CREATE TEMP TABLE seed_notes (business_type business_type, phrases text[]);
INSERT INTO seed_notes VALUES
 ('barbershop', ARRAY['Prefere máquina 2 nas laterais','Cliente pediu para não usar pomada','Barba com navalha, pele sensível',
                      'Primeira vez na barbearia','Quer manter o comprimento em cima','Chega sempre atrasado, confirmar por WhatsApp']),
 ('clinic',     ARRAY['Trazer exames de sangue recentes','Paciente com alergia a dipirona','Primeira consulta, preencher anamnese',
                      'Retorno para avaliar resultado do tratamento','Paciente hipertenso, aferir pressão','Encaminhado por outro médico']),
 ('studio',     ARRAY['Dor lombar, evitar flexão profunda','Aluna gestante, segundo trimestre','Foco em fortalecimento de core',
                      'Recuperação de lesão no joelho','Prefere aulas pela manhã','Trazer tapete próprio']),
 ('salon',      ARRAY['Alergia a amônia, usar tinta sem amônia','Cabelo com química, cuidado na escova','Quer repetir a cor da última vez',
                      'Unhas fracas, usar base fortalecedora','Evento no fim de semana, caprichar','Cliente prefere esmalte claro']);

-- ---------------------------------------------------------------------------
-- 1. tenants (200). Tenant 1 is a large clinic chain (skewed data on purpose).
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE tp AS
SELECT g AS tenant_id,
       CASE WHEN g = 1 THEN 'clinic'
            ELSE (ARRAY['barbershop','clinic','studio','salon'])[1 + floor(r1 * 4)::int] END::business_type AS business_type,
       CASE WHEN g = 1 THEN 100 ELSE 1 + floor(24 * power(r2, 3))::int END AS providers,  -- owner + staff
       0.08 + 0.22 * r3 AS occupancy,
       CASE WHEN r4 < 0.85 THEN 'America/Sao_Paulo'
            WHEN r4 < 0.95 THEN 'America/Manaus'
            ELSE 'America/Recife' END AS tz,
       timestamptz '2023-01-01 00:00-03' + r5 * interval '630 days' AS created_at,
       r6 AS r_name, r7 AS r_services, r8 AS r_customers
FROM (SELECT g, random() r1, random() r2, random() r3, random() r4,
                random() r5, random() r6, random() r7, random() r8
      FROM generate_series(1, 200) g OFFSET 0) s;

ALTER TABLE tp
    ADD COLUMN name text, ADD COLUMN slug text, ADD COLUMN plan tenant_plan,
    ADD COLUMN admins int, ADD COLUMN n_services int, ADD COLUMN n_customers int,
    ADD COLUMN cust_offset int, ADD COLUMN ddd text,
    ADD COLUMN all_services bigint[], ADD COLUMN active_services bigint[], ADD COLUMN user_ids bigint[];  -- active users only (audit actors)

UPDATE tp SET
    name = CASE WHEN tenant_id = 1 THEN 'Rede Vida Clínicas'
                ELSE (CASE business_type WHEN 'barbershop' THEN 'Barbearia' WHEN 'clinic' THEN 'Clínica'
                                         WHEN 'studio' THEN 'Studio' ELSE 'Salão' END)
                     || ' ' || w.business_words[1 + floor(r_name * 20)::int] END,
    plan = CASE WHEN providers >= 15 THEN 'enterprise' WHEN providers >= 5 THEN 'pro' ELSE 'free' END::tenant_plan,
    admins = CASE WHEN providers >= 15 THEN 2 WHEN providers >= 6 THEN 1 ELSE 0 END,
    n_services = CASE WHEN tenant_id = 1 THEN 8 ELSE 4 + floor(r_services * 5)::int END,
    n_customers = round(providers * 110 * (0.7 + 0.6 * r_customers))::int,
    ddd = CASE tz WHEN 'America/Manaus' THEN '92' WHEN 'America/Recife' THEN '81' ELSE '11' END
FROM seed_words w;

UPDATE tp SET slug = translate(lower(name), :'accents_from' || ' ', :'accents_to' || '-') || '-' || tenant_id;

UPDATE tp SET cust_offset = s.off
FROM (SELECT tenant_id, (sum(n_customers) OVER (ORDER BY tenant_id) - n_customers)::int AS off FROM tp) s
WHERE s.tenant_id = tp.tenant_id;

INSERT INTO tenants (id, name, slug, business_type, plan, timezone, created_at)
OVERRIDING SYSTEM VALUE
SELECT tenant_id, name, slug, business_type, plan, tz, created_at FROM tp ORDER BY tenant_id;

-- ---------------------------------------------------------------------------
-- 2. users: 1 owner + 0..2 admins + (providers - 1) staff per tenant
-- ---------------------------------------------------------------------------
INSERT INTO users (tenant_id, name, email, role, is_active, created_at)
SELECT tenant_id,
       fn || ' ' || ln,
       translate(lower(fn || '.' || ln), :'accents_from', :'accents_to')
           || CASE WHEN k > 40 THEN k::text ELSE '' END || '@' || slug || '.com.br',
       role, is_active, created_at
FROM (
    SELECT tp.tenant_id, tp.slug, k,
           w.first_names[1 + (k + tp.tenant_id) % 40] AS fn,
           w.last_names[1 + floor(random() * 40)::int] AS ln,
           CASE WHEN k = 1 THEN 'owner' WHEN k <= 1 + tp.admins THEN 'admin' ELSE 'staff' END::user_role AS role,
           NOT (k > 1 + tp.admins AND random() < 0.08) AS is_active,
           CASE WHEN k = 1 THEN tp.created_at ELSE tp.created_at + random() * interval '540 days' END AS created_at
    FROM tp
    CROSS JOIN LATERAL generate_series(1, tp.providers + tp.admins) AS k
    CROSS JOIN seed_words w
    ORDER BY tp.tenant_id, k
    OFFSET 0
) s
ORDER BY tenant_id, k;

UPDATE tp SET user_ids = s.ids
FROM (SELECT tenant_id, array_agg(id ORDER BY id) FILTER (WHERE is_active) ids FROM users GROUP BY tenant_id) s
WHERE s.tenant_id = tp.tenant_id;

-- ---------------------------------------------------------------------------
-- 3. services: first n_services items of the tenant's catalog
-- ---------------------------------------------------------------------------
INSERT INTO services (tenant_id, name, description, price, duration_minutes, is_active, created_at)
SELECT tp.tenant_id, c.name, c.description,
       round(c.base_price * (0.8 + 0.5 * random()) / 5) * 5,
       c.duration,
       NOT (c.ord = tp.n_services AND c.ord > 4 AND random() < 0.4),
       tp.created_at
FROM tp
JOIN seed_catalog c ON c.business_type = tp.business_type AND c.ord <= tp.n_services
ORDER BY tp.tenant_id, c.ord;

UPDATE tp SET all_services = s.all_ids, active_services = s.active_ids
FROM (SELECT tenant_id,
             array_agg(id ORDER BY id) AS all_ids,
             array_agg(id ORDER BY id) FILTER (WHERE is_active) AS active_ids
      FROM services GROUP BY tenant_id) s
WHERE s.tenant_id = tp.tenant_id;

-- ---------------------------------------------------------------------------
-- 4. customers (staged: final ids are assigned in created_at order later)
--    Data-quality noise on purpose: missing e-mails/phones, mixed-case e-mails,
--    a few duplicated e-mails inside the same tenant, two phone formats.
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE tmp_customers AS
SELECT tmp_id, tenant_id, name,
       CASE WHEN r_dup < 0.004 AND lag(tenant_id) OVER w = tenant_id AND lag(email) OVER w IS NOT NULL
            THEN upper(lag(email) OVER w) ELSE email END AS email,
       phone, birth_date, random_created, r_created
FROM (
    SELECT tmp_id, tenant_id, fn || ' ' || ln AS name,
           CASE WHEN r_email < 0.82 THEN
               (CASE WHEN r_case < 0.08 THEN initcap(e) ELSE e END)
           END AS email,
           CASE WHEN r_phone < 0.85 THEN '+55 ' || ddd || ' 9' || lpad(num::text, 8, '0')
                WHEN r_phone < 0.97 THEN '(' || ddd || ') 9' || substr(lpad(num::text, 8, '0'), 1, 4)
                                         || '-' || substr(lpad(num::text, 8, '0'), 5, 4)
           END AS phone,
           CASE WHEN r_birth < 0.65 THEN date '1950-01-01' + floor(r_birth / 0.65 * 20000)::int END AS birth_date,
           random_created, r_dup, r_created
    FROM (
        SELECT tmp_id, tenant_id, fn, ln, ddd, num, r_email, r_case, r_phone, r_birth, r_dup, r_created, random_created,
               translate(lower(fn || '.' || ln), :'accents_from', :'accents_to')
                 || CASE WHEN r_num < 0.95 THEN (1 + floor(r_numv * 9999))::int::text ELSE '' END
                 || '@' || CASE WHEN r_dom < 0.50 THEN 'gmail.com' WHEN r_dom < 0.70 THEN 'hotmail.com'
                                WHEN r_dom < 0.82 THEN 'outlook.com' WHEN r_dom < 0.90 THEN 'yahoo.com.br'
                                WHEN r_dom < 0.95 THEN 'uol.com.br' ELSE 'icloud.com' END AS e
        FROM (
            SELECT tp.cust_offset + k AS tmp_id, tp.tenant_id, tp.ddd,
                   w.first_names[1 + floor(random() * 40)::int] AS fn,
                   w.last_names[1 + floor(random() * 40)::int] AS ln,
                   floor(random() * 100000000)::bigint AS num,
                   random() AS r_email, random() AS r_case, random() AS r_num, random() AS r_numv, random() AS r_dom,
                   random() AS r_phone, random() AS r_birth, random() AS r_dup, random() AS r_created,
                   tp.created_at + random() * (timestamptz :'now_ts' - tp.created_at) AS random_created
            FROM tp
            CROSS JOIN LATERAL generate_series(1, tp.n_customers) AS k
            CROSS JOIN seed_words w
            ORDER BY tp.tenant_id, k
            OFFSET 0
        ) a
    ) b
) c
WINDOW w AS (ORDER BY tmp_id);

-- ---------------------------------------------------------------------------
-- 5. appointments (staged): 1-hour slot grid, 09:00-18:00 local time, Mon-Sat
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE providers AS
SELECT u.id AS staff_id, u.tenant_id, u.is_active,
       (u.created_at AT TIME ZONE tp.tz)::date AS start_day,
       tp.tz, tp.occupancy
FROM users u JOIN tp ON tp.tenant_id = u.tenant_id
WHERE u.role IN ('owner', 'staff');

CREATE TEMP TABLE tmp_slots AS
SELECT x.tenant_id, x.staff_id, x.starts_at,
       tp.cust_offset + 1 + floor(tp.n_customers * power(random(), 1.6))::int AS tmp_customer_id,
       CASE WHEN x.starts_at < timestamptz :'now_ts'
            THEN tp.all_services[1 + floor(cardinality(tp.all_services) * power(random(), 1.4))::int]
            ELSE tp.active_services[1 + floor(cardinality(tp.active_services) * power(random(), 1.4))::int]
       END AS service_id,
       tp.business_type,
       random() AS r_status, random() AS r_lead, random() AS r_upd,
       random() AS r_notes, random() AS r_note1, random() AS r_note2
FROM (
    SELECT p.tenant_id, p.staff_id, (d + make_interval(hours => h)) AT TIME ZONE p.tz AS starts_at
    FROM providers p
    CROSS JOIN generate_series(timestamp '2025-01-01', timestamp '2027-01-31', interval '1 day') AS d
    CROSS JOIN generate_series(9, 17) AS h
    WHERE extract(isodow FROM d) < 7                       -- closed on Sundays
      AND d::date >= p.start_day                           -- staff hired
      AND (p.is_active OR d < timestamp '2026-06-01')      -- inactive staff left in 2026-06
      AND random() < p.occupancy
            * (0.75 + 0.25 * extract(epoch FROM d - timestamp '2025-01-01') / (730 * 86400))  -- business growth
            * CASE extract(isodow FROM d) WHEN 6 THEN 1.4 WHEN 1 THEN 0.7 ELSE 1.0 END       -- busy Saturdays
            * CASE h WHEN 12 THEN 0.5 WHEN 9 THEN 0.7 ELSE 1.0 END                          -- lunch / early
            * CASE WHEN d >= timestamp '2026-12-15'                                          -- future fills up gradually
                   THEN exp(-extract(epoch FROM d - timestamp '2026-12-15') / (15 * 86400)) ELSE 1 END
    ORDER BY p.staff_id, d, h
    OFFSET 0
) x
JOIN tp ON tp.tenant_id = x.tenant_id;

CREATE TEMP TABLE tmp_appt AS
SELECT s.*,
       s.starts_at + make_interval(mins => sv.duration_minutes) AS ends_at,
       CASE WHEN s.is_past THEN
                CASE WHEN s.r_status < 0.80 THEN 'completed' WHEN s.r_status < 0.93 THEN 'cancelled' ELSE 'no_show' END
            ELSE
                CASE WHEN s.r_status < 0.55 THEN 'scheduled' WHEN s.r_status < 0.90 THEN 'confirmed' ELSE 'cancelled' END
       END::appointment_status AS status,
       round(sv.price * CASE WHEN s.is_past
                             THEN 0.88 + 0.12 * extract(epoch FROM s.starts_at - timestamptz '2025-01-01 00:00-03')
                                               / extract(epoch FROM timestamptz :'now_ts' - timestamptz '2025-01-01 00:00-03')
                             ELSE 1 END) AS price,
       CASE WHEN s.r_notes < 0.25 THEN
            n.phrases[1 + floor(s.r_note1 * 6)::int]
            || CASE WHEN s.r_note2 < 0.3 THEN '. ' || n.phrases[1 + floor(s.r_note2 / 0.3 * 6)::int] ELSE '' END
       END AS notes,
       least(s.starts_at - (interval '1 hour' + power(s.r_lead, 2) * interval '45 days'),
             timestamptz :'now_ts' - s.r_lead * interval '3 days') AS created_at
FROM (SELECT *, starts_at < timestamptz :'now_ts' AS is_past FROM tmp_slots) s
JOIN services sv ON sv.id = s.service_id
JOIN seed_notes n ON n.business_type = s.business_type;

ALTER TABLE tmp_appt ADD COLUMN updated_at timestamptz;
UPDATE tmp_appt SET updated_at = CASE
    WHEN status IN ('completed', 'no_show') THEN ends_at + r_upd * interval '2 hours'
    WHEN status IN ('cancelled', 'confirmed') THEN created_at + r_upd * (least(starts_at, timestamptz :'now_ts') - created_at)
    ELSE created_at END;

-- ---------------------------------------------------------------------------
-- 6. customers final: created before their first booking; ids in created_at order
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE cust_final AS
SELECT row_number() OVER (ORDER BY created_at, tmp_id) AS id, *
FROM (
    SELECT c.tmp_id, c.tenant_id, c.name, c.email, c.phone, c.birth_date,
           greatest(t.created_at,
                    least(c.random_created, fa.first_created - c.r_created * interval '5 days')) AS created_at
    FROM tmp_customers c
    JOIN tp t ON t.tenant_id = c.tenant_id
    LEFT JOIN (SELECT tmp_customer_id, min(created_at) AS first_created FROM tmp_appt GROUP BY 1) fa
           ON fa.tmp_customer_id = c.tmp_id
) s;

INSERT INTO customers (id, tenant_id, name, email, phone, birth_date, created_at)
OVERRIDING SYSTEM VALUE
SELECT id, tenant_id, name, email, phone, birth_date, created_at FROM cust_final ORDER BY id;

-- ---------------------------------------------------------------------------
-- 7. appointments final (ids in created_at order, like a real insert stream)
-- ---------------------------------------------------------------------------
INSERT INTO appointments (tenant_id, customer_id, staff_id, service_id, starts_at, ends_at,
                          status, price, notes, created_at, updated_at)
SELECT a.tenant_id, c.id, a.staff_id, a.service_id, a.starts_at, a.ends_at,
       a.status, a.price, a.notes, a.created_at, a.updated_at
FROM tmp_appt a
JOIN cust_final c ON c.tmp_id = a.tmp_customer_id
ORDER BY a.created_at, a.staff_id, a.starts_at;

-- ---------------------------------------------------------------------------
-- 8. payments
--   completed : 89% paid, 5% failed attempt + paid, 4% pending, 2% no payment
--   cancelled : 25% of the past ones were prepaid and refunded
--   no_show   : 30% paid a no-show fee (50% of price)
--   confirmed : 40% prepaid online
--   scheduled : none
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE appt_r AS
SELECT a.id, a.tenant_id, a.status, a.price, a.starts_at, a.ends_at, a.created_at, a.updated_at,
       random() AS r, random() AS r_method, random() AS r_t
FROM appointments a
ORDER BY a.id
OFFSET 0;

CREATE TEMP TABLE tmp_payments AS
-- failed first attempt (completed)
SELECT id AS appointment_id, tenant_id, price AS amount, 'credit_card'::payment_method AS method,
       'failed'::payment_status AS status, NULL::timestamptz AS paid_at,
       ends_at + r_t * interval '10 minutes' AS created_at
FROM appt_r WHERE status = 'completed' AND r >= 0.89 AND r < 0.94
UNION ALL
-- paid at the counter (completed)
SELECT id, tenant_id, price,
       CASE WHEN r_method < 0.45 THEN 'pix' WHEN r_method < 0.75 THEN 'credit_card'
            WHEN r_method < 0.90 THEN 'debit_card' ELSE 'cash' END::payment_method,
       'paid', ends_at + r_t * interval '10 minutes' + interval '3 minutes',
       ends_at + r_t * interval '10 minutes' + interval '2 minutes'
FROM appt_r WHERE status = 'completed' AND r < 0.94
UNION ALL
-- pending (completed, customer still owes)
SELECT id, tenant_id, price, 'pix', 'pending', NULL, ends_at + r_t * interval '10 minutes'
FROM appt_r WHERE status = 'completed' AND r >= 0.94 AND r < 0.98
UNION ALL
-- no-show fee
SELECT id, tenant_id, round(price * 0.5, 2), 'credit_card', 'paid',
       ends_at + interval '1 day' + interval '1 minute', ends_at + interval '1 day'
FROM appt_r WHERE status = 'no_show' AND r < 0.30
UNION ALL
-- prepaid online (confirmed future, and past cancelled that got refunded)
SELECT id, tenant_id, price,
       CASE WHEN r_method < 0.6 THEN 'pix' ELSE 'credit_card' END::payment_method,
       CASE WHEN status = 'cancelled' THEN 'refunded' ELSE 'paid' END::payment_status,
       created_at + r_t * interval '30 minutes' + interval '1 minute',
       created_at + r_t * interval '30 minutes'
FROM appt_r
WHERE (status = 'confirmed' AND r < 0.40)
   OR (status = 'cancelled' AND starts_at < timestamptz :'now_ts' AND r < 0.25 AND updated_at > created_at + interval '31 minutes');

INSERT INTO payments (tenant_id, appointment_id, amount, method, status, paid_at, created_at)
SELECT tenant_id, appointment_id, amount, method, status, paid_at, created_at
FROM tmp_payments
ORDER BY created_at, appointment_id, status;

-- ---------------------------------------------------------------------------
-- 9. audit_logs: derived from the rows above, in created_at order
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE tmp_audit AS
-- customer.created
SELECT c.tenant_id,
       CASE WHEN src IN ('admin', 'import') THEN t.user_ids[1 + floor(r_actor * cardinality(t.user_ids))::int] END AS actor_user_id,
       'customer' AS entity_type, c.id AS entity_id, 'customer.created' AS action,
       jsonb_build_object('source', src,
                          'fields', to_jsonb(array_remove(ARRAY['name',
                                     CASE WHEN c.email IS NOT NULL THEN 'email' END,
                                     CASE WHEN c.phone IS NOT NULL THEN 'phone' END,
                                     CASE WHEN c.birth_date IS NOT NULL THEN 'birth_date' END], NULL))) AS payload,
       c.created_at
FROM (SELECT *, random() AS r_actor,
             CASE WHEN random() < 0.4 THEN 'app' WHEN random() < 0.5 THEN 'web'
                  WHEN random() < 0.7 THEN 'admin' ELSE 'import' END AS src
      FROM customers OFFSET 0) c
JOIN tp t ON t.tenant_id = c.tenant_id
UNION ALL
-- appointment.created
SELECT a.tenant_id,
       CASE WHEN src = 'admin' THEN t.user_ids[1 + floor(a.r_actor * cardinality(t.user_ids))::int] END,
       'appointment', a.id, 'appointment.created',
       jsonb_build_object('source', src, 'service_id', a.service_id, 'staff_id', a.staff_id,
                          'starts_at', a.starts_at, 'price', a.price)
       || CASE WHEN src IN ('app', 'web') THEN jsonb_build_object('request', jsonb_build_object(
              'ip', a.ip, 'user_agent', w.user_agents[1 + floor(a.r_ua * 6)::int])) ELSE '{}' END,
       a.created_at
FROM (SELECT *, random() AS r_actor, random() AS r_ua,
             (100 + floor(random() * 100))::int || '.' || floor(random() * 256)::int || '.'
               || floor(random() * 256)::int || '.' || floor(random() * 256)::int AS ip,
             CASE WHEN random() < 0.40 THEN 'app' WHEN random() < 0.5 THEN 'web'
                  WHEN random() < 0.5 THEN 'whatsapp' ELSE 'admin' END AS src
      FROM appointments OFFSET 0) a
JOIN tp t ON t.tenant_id = a.tenant_id
CROSS JOIN seed_words w
UNION ALL
-- appointment.status_changed
SELECT a.tenant_id,
       CASE WHEN a.status IN ('completed', 'no_show') THEN a.staff_id
            WHEN a.r_actor < 0.6 THEN NULL
            ELSE t.user_ids[1 + floor((a.r_actor - 0.6) / 0.4 * cardinality(t.user_ids))::int] END,
       'appointment', a.id, 'appointment.status_changed',
       jsonb_build_object('from', CASE WHEN a.status = 'confirmed' OR a.r_from < 0.5 THEN 'scheduled' ELSE 'confirmed' END,
                          'to', a.status)
       || CASE WHEN a.status = 'cancelled' THEN jsonb_build_object('reason',
              (ARRAY['customer_request','customer_request','staff_unavailable','rescheduled','no_payment'])[1 + floor(a.r_reason * 5)::int])
          ELSE '{}' END,
       a.updated_at
FROM (SELECT *, random() AS r_actor, random() AS r_from, random() AS r_reason
      FROM appointments WHERE status <> 'scheduled' OFFSET 0) a
JOIN tp t ON t.tenant_id = a.tenant_id
UNION ALL
-- payment.created / payment.failed / payment.paid
SELECT p.tenant_id, NULL, 'payment', p.id,
       CASE p.status WHEN 'pending' THEN 'payment.created' WHEN 'failed' THEN 'payment.failed' ELSE 'payment.paid' END,
       jsonb_build_object('appointment_id', p.appointment_id, 'amount', p.amount, 'method', p.method)
       || CASE WHEN p.status = 'failed' THEN jsonb_build_object('error_code',
              (ARRAY['card_declined','insufficient_funds','expired_card'])[1 + floor(random() * 3)::int])
          ELSE '{}' END,
       coalesce(p.paid_at, p.created_at)
FROM payments p
UNION ALL
-- payment.refunded (at cancellation time)
SELECT p.tenant_id, NULL, 'payment', p.id, 'payment.refunded',
       jsonb_build_object('appointment_id', p.appointment_id, 'amount', p.amount, 'reason', 'appointment_cancelled'),
       a.updated_at
FROM payments p JOIN appointments a ON a.id = p.appointment_id
WHERE p.status = 'refunded';

INSERT INTO audit_logs (tenant_id, actor_user_id, entity_type, entity_id, action, payload, created_at)
SELECT tenant_id, actor_user_id, entity_type, entity_id, action, payload, created_at
FROM tmp_audit
WHERE created_at <= timestamptz :'now_ts'
ORDER BY created_at, entity_type, entity_id, action;

-- ---------------------------------------------------------------------------
-- Keep identities in sync with explicitly inserted ids
-- ---------------------------------------------------------------------------
SELECT setval(pg_get_serial_sequence('tenants', 'id'),   (SELECT max(id) FROM tenants))   \gset
SELECT setval(pg_get_serial_sequence('customers', 'id'), (SELECT max(id) FROM customers)) \gset

DROP TABLE seed_words, seed_catalog, seed_notes, tp, tmp_customers, providers, tmp_slots,
           tmp_appt, cust_final, appt_r, tmp_payments, tmp_audit;
