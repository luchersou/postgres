# Soluções — Módulo 08 (Safe migrations)

Todas as saídas foram obtidas no container (PostgreSQL 19.0).

## 1. Classifique as migrations

Padrão usado para conferir:

```sql
SELECT pg_relation_filenode('payments');   -- 22288 antes
BEGIN;
ALTER TABLE payments ADD COLUMN refunded_at timestamptz;
SELECT mode FROM pg_locks WHERE pid = pg_backend_pid() AND relation = 'payments'::regclass;
SELECT pg_relation_filenode('payments');
ROLLBACK;
```

| comando | lock observado | bloqueia SELECT | bloqueia escrita | trabalho na tabela | tempo |
|---|---|---|---|---|---|
| 1. `ADD COLUMN refunded_at timestamptz` | `AccessExclusiveLock` | sim (por ~3 ms) | sim (por ~3 ms) | nenhum (filenode igual) | 3,4 ms |
| 2. `ADD COLUMN external_id uuid DEFAULT gen_random_uuid()` | `AccessExclusiveLock` (+ `ShareLock`) | **sim** | **sim** | **reescrita** (filenode 22288 → 22418) | 4.082 ms |
| 3. `CREATE INDEX CONCURRENTLY ... (paid_at)` | `ShareUpdateExclusiveLock` | não | não | lê a tabela (duas passadas) | 830 ms |
| 4. `ALTER COLUMN notes TYPE varchar(200)` | `AccessExclusiveLock` (+ `ShareLock`) | **sim** | **sim** | **reescrita** (filenode 22244 → 22428) | 3.424 ms |
| 5. `VALIDATE CONSTRAINT payments_amount_check` | `ShareUpdateExclusiveLock` | não | não | nenhum aqui | 0,5 ms |

Comentários:

- **1** é seguro desde que tenha `lock_timeout`: o lock é o mais forte, mas dura milissegundos. O risco é a fila de locks (módulo, seção 2).
- **2** é o caso "default volátil": `gen_random_uuid()` precisa de um valor por linha, e a tabela é reescrita com tudo bloqueado. Versão segura: `ADD COLUMN external_id uuid;` + `ALTER COLUMN external_id SET DEFAULT gen_random_uuid();` (ambos só catálogo) + backfill em lotes.
- **4** reescreve mesmo que nenhuma nota passe de 200 caracteres (o maior valor tem 92). Adicionar um limite exige verificar todas as linhas, e aqui a verificação veio junto com uma reescrita. Uma alternativa sem reescrita é uma `CHECK (length(notes) <= 200) NOT VALID` + `VALIDATE`.
- **5** levou 0,5 ms porque `payments_amount_check` foi criada junto com a tabela e já está validada: o comando não tem nada a fazer. Em uma constraint `NOT VALID`, ele varreria a tabela, mas com o mesmo lock fraco.

## 2. CHECK em tabela com dados antigos inválidos

```sql
SELECT count(*) AS not_lowercase FROM customers WHERE email <> lower(email);
```

```
 not_lowercase
---------------
         11018
```

```sql
ALTER TABLE customers ADD CONSTRAINT customers_email_lowercase CHECK (email = lower(email)) NOT VALID;
-- Time: 27.078 ms
```

Linhas novas já são verificadas:

```sql
INSERT INTO customers (tenant_id, name, email) VALUES (2, 'Ex Test', 'Ex.Test@Mail.com');
```

```
ERROR:  new row for relation "customers" violates check constraint "customers_email_lowercase"
DETAIL:  Failing row contains (158732, 2, Ex Test, Ex.Test@Mail.com, null, null, 2026-12-18 23:19:50.15939-03).
```

Validar agora falha, porque existem linhas antigas inválidas:

```sql
ALTER TABLE customers VALIDATE CONSTRAINT customers_email_lowercase;
```

```
ERROR:  check constraint "customers_email_lowercase" of relation "customers" is violated by some row
```

A pegadinha: um `UPDATE` que nem toca no e-mail também falha:

```sql
UPDATE customers SET name = name || ''
WHERE id = (SELECT id FROM customers WHERE email <> lower(email) ORDER BY id LIMIT 1);
```

```
ERROR:  new row for relation "customers" violates check constraint "customers_email_lowercase"
DETAIL:  Failing row contains (12, 189, Juliana Ribeiro, Juliana.Ribeiro9990@Yahoo.Com.Br, +55 11 940589204, null, 2023-01-17 11:37:26.254603-03).
```

No PostgreSQL, um `UPDATE` grava uma **nova versão** da linha inteira, e a CHECK é avaliada sobre essa nova versão. `NOT VALID` só dispensa a verificação das linhas **já existentes**; qualquer versão nova precisa obedecer à regra. Ou seja: depois de publicar a constraint, a aplicação não consegue mais editar esses 11.018 clientes até os dados serem corrigidos. Por isso, na prática, a correção deve vir logo em seguida (ou antes).

```sql
UPDATE customers SET email = lower(email) WHERE email <> lower(email);   -- UPDATE 11018, 184 ms
ALTER TABLE customers VALIDATE CONSTRAINT customers_email_lowercase;     -- 64 ms
SELECT conname, convalidated FROM pg_constraint WHERE conname = 'customers_email_lowercase';
```

```
          conname          | convalidated
---------------------------+--------------
 customers_email_lowercase | t
```

Em uma tabela grande, o `UPDATE` de correção também deve ser feito em lotes. Este exercício altera dados; desfaça com o reset.

## 3. Coluna com default e default para linhas novas

```sql
ALTER TABLE appointments ADD COLUMN channel text NOT NULL DEFAULT 'web';   -- 3.2 ms
SELECT attname, atthasmissing, attmissingval FROM pg_attribute
WHERE attrelid = 'appointments'::regclass AND attname = 'channel';
```

```
 attname | atthasmissing | attmissingval
---------+---------------+---------------
 channel | t             | {web}
```

O `'web'` das linhas antigas não está nelas: está em `pg_attribute.attmissingval`. Quando uma linha gravada antes da coluna existir é lida, o PostgreSQL completa o valor que falta com esse.

```sql
ALTER TABLE appointments ALTER COLUMN channel SET DEFAULT 'app';   -- 2.1 ms
SELECT channel, count(*) FROM appointments GROUP BY 1;
```

```
 channel |  count
---------+---------
 web     | 1267932
```

Trocar o default não mexe no `attmissingval`: as linhas antigas continuam `'web'`. Só as novas usam `'app'`:

```sql
INSERT INTO appointments (tenant_id, customer_id, staff_id, service_id, starts_at, ends_at, price)
SELECT tenant_id, customer_id, staff_id, service_id, starts_at + interval '1 year', ends_at + interval '1 year', price
FROM appointments WHERE id = 1
RETURNING id, channel;
```

```
   id    | channel
---------+---------
 1267933 | app
```

Para provar que não houve reescrita, compare `pg_relation_filenode('appointments')` antes e depois: é o mesmo método da seção 3 do módulo, onde o filenode ficou em 21866 depois de um `ADD COLUMN ... NOT NULL DEFAULT false`.

Desfazer: `DELETE FROM appointments WHERE id = 1267933; ALTER TABLE appointments DROP COLUMN channel;`

## 4. Limpando um índice que falhou

```sql
CREATE UNIQUE INDEX CONCURRENTLY customers_tenant_lower_email_key ON customers (tenant_id, lower(email));
```

```
ERROR:  could not create unique index "customers_tenant_lower_email_key"
DETAIL:  Key (tenant_id, lower(email))=(1, andre.nascimento4293@uol.com.br) is duplicated.
```

```sql
SELECT c.relname AS index, t.relname AS table
FROM pg_index i
JOIN pg_class c ON c.oid = i.indexrelid
JOIN pg_class t ON t.oid = i.indrelid
WHERE NOT i.indisvalid;
```

```
              index               |   table
----------------------------------+-----------
 customers_tenant_lower_email_key | customers
```

```sql
DROP INDEX CONCURRENTLY customers_tenant_lower_email_key;
SELECT count(*) AS invalid_left FROM pg_index WHERE NOT indisvalid;   -- 0
```

A solução de verdade é deduplicar os clientes antes (como no módulo 05) e só então criar o índice. Essa query de índices inválidos vale como verificação pós-deploy em qualquer pipeline que use CONCURRENTLY.

## 5. Diagnóstico da fila de locks

```sql
SELECT w.pid AS waiting_pid, left(w.query, 45) AS waiting_query,
       b.pid AS blocking_pid, b.state AS blocking_state, left(b.query, 45) AS blocking_query,
       round(extract(epoch FROM now() - b.xact_start)::numeric, 1) AS blocking_xact_s
FROM pg_stat_activity w
CROSS JOIN LATERAL unnest(pg_blocking_pids(w.pid)) AS bp(pid)
JOIN pg_stat_activity b ON b.pid = bp.pid
ORDER BY w.pid;
```

Saída obtida (o T1 foi simulado com `pg_sleep_until` dentro da transação, por isso aparece `active` com essa query; com um `psql` parado você veria `idle in transaction` e a última query executada):

```
 waiting_pid |                 waiting_query                 | blocking_pid | blocking_state |                blocking_query                 | blocking_xact_s
-------------+-----------------------------------------------+--------------+----------------+-----------------------------------------------+-----------------
        7434 | ALTER TABLE payments ADD COLUMN refunded_at t |         7433 | active         | SELECT pg_sleep_until(to_timestamp(1797646732 |             5.6
        7435 | SELECT count(*) FROM payments WHERE id = 2;   |         7434 | active         | ALTER TABLE payments ADD COLUMN refunded_at t |             1.5
```

Lendo de baixo para cima: o `SELECT` (7435) está bloqueado pelo `ALTER` (7434), que está bloqueado pela transação aberta (7433). A raiz é a sessão que bloqueia mas não espera ninguém. Em um incidente, as saídas são: matar a raiz (`SELECT pg_terminate_backend(7433)`) ou cancelar o `ALTER` (`pg_cancel_backend(7434)`), o que libera a fila na hora.

## 6. Planejamento: `integer` → `bigint`

Expand/contract, nunca `ALTER COLUMN ... TYPE bigint` direto (que reescreve a tabela inteira com `AccessExclusiveLock`; no módulo, `services` mudou de filenode).

```sql
SET lock_timeout = '1s';

-- 1. Expand: coluna nova (AccessExclusive por ms, só catálogo)
ALTER TABLE services ADD COLUMN duration_minutes_new bigint;

-- 2. Trigger de sincronização (CREATE TRIGGER pega ShareRowExclusive por ms)
CREATE FUNCTION services_sync_duration() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  NEW.duration_minutes_new := NEW.duration_minutes;
  RETURN NEW;
END $$;
CREATE TRIGGER services_sync_duration BEFORE INSERT OR UPDATE ON services
FOR EACH ROW EXECUTE FUNCTION services_sync_duration();

-- 3. Backfill em lotes (RowExclusive, só trava as linhas do lote; transações curtas)
UPDATE services SET duration_minutes_new = duration_minutes
WHERE id BETWEEN :start AND :start + 10000 AND duration_minutes_new IS NULL;
-- ...repetir até cobrir tudo, com pausa entre lotes

-- 4. NOT NULL sem varredura com lock forte (PG 18+)
ALTER TABLE services ADD CONSTRAINT services_duration_new_not_null NOT NULL duration_minutes_new NOT VALID;
ALTER TABLE services VALIDATE CONSTRAINT services_duration_new_not_null;   -- ShareUpdateExclusive

-- 5. CHECKs equivalentes às da coluna antiga
ALTER TABLE services ADD CONSTRAINT services_duration_new_check CHECK (duration_minutes_new > 0) NOT VALID;
ALTER TABLE services VALIDATE CONSTRAINT services_duration_new_check;

-- 6. Troca de nomes em uma transação curta (AccessExclusive por ms)
BEGIN;
DROP TRIGGER services_sync_duration ON services;
ALTER TABLE services RENAME COLUMN duration_minutes TO duration_minutes_old;
ALTER TABLE services RENAME COLUMN duration_minutes_new TO duration_minutes;
COMMIT;

-- 7. Contract (depois de garantir que nada usa a antiga)
ALTER TABLE services DROP COLUMN duration_minutes_old;
DROP FUNCTION services_sync_duration();
```

Pontos de atenção:

- O passo 6 é uma troca "atômica" do ponto de vista do SQL, mas statements preparados e caches de ORM podem guardar o tipo antigo. Planeje um restart ou um deploy logo depois.
- Se a coluna fosse uma PK (o caso clássico de `id serial` perto de 2^31), seria preciso também: criar o índice único da coluna nova com CONCURRENTLY, trocar a PK com `ADD CONSTRAINT ... PRIMARY KEY USING INDEX` e tratar as FKs que apontam para ela (cada uma com seu próprio expand/contract e `NOT VALID` + `VALIDATE`).
- O plano foi executado no container sobre `services` (1.231 linhas, então um único lote com `:start = 1` cobriu tudo: `UPDATE 1231`, `missing = 0`). Todos os passos rodaram sem erro e, no fim:

```
   column_name    | data_type | is_nullable
------------------+-----------+-------------
 duration_minutes | bigint    | NO
```

  A coluna nova fica no fim da tabela (a ordem das colunas muda) e a CHECK passa a se chamar `services_duration_new_check`. Desfaça com o reset.
