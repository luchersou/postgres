# Módulo 08 — Safe migrations

> PostgreSQL 19.0 (imagem `pgvector/pgvector:1.0.0-pg19`). Todos os comandos e saídas abaixo foram executados no container `postgres-lab`. Tempos são da máquina de desenvolvimento e servem para comparação, não como referência absoluta.

Antes de começar, rode o reset:

```bash
MSYS_NO_PATHCONV=1 docker compose exec -T db psql -U postgres -d lab -f /sql/reset.sql
```

## 0. A grosso modo

Uma migration "perigosa" quase nunca é perigosa por ser lenta. O problema é o **lock** que ela pega e **quanto tempo** fica com ele. Em uma tabela com 1,2 milhão de linhas e tráfego constante, um `ALTER TABLE` que segura um `ACCESS EXCLUSIVE` por 4 segundos significa 4 segundos em que **nenhuma** query (nem `SELECT`) consegue tocar na tabela, e as requisições vão se empilhando.

Uma migration segura tem três características:

1. pega o lock **mais fraco** possível;
2. segura esse lock pelo **menor tempo** possível (de preferência só alterando o catálogo, sem ler nem reescrever a tabela);
3. **desiste rápido** quando não consegue o lock (`lock_timeout`) em vez de entrar na fila e bloquear todo mundo atrás dela.

Tamanho das tabelas envolvidas neste módulo:

| tabela | linhas | tamanho total |
|---|---|---|
| audit_logs | 3.807.293 | 875 MB |
| appointments | 1.267.932 | 192 MB |
| payments | 1.090.040 | 111 MB |
| customers | 158.731 | 21 MB |

## 1. Os modos de lock que importam

Cada comando DDL pega um modo de lock na tabela. Dá para ver qual abrindo uma transação, rodando o comando e olhando `pg_locks` antes do `ROLLBACK`:

```sql
BEGIN;
ALTER TABLE appointments ADD COLUMN source text;
SELECT relation::regclass, mode FROM pg_locks
WHERE pid = pg_backend_pid() AND locktype = 'relation' AND relation = 'appointments'::regclass;
ROLLBACK;
```

Resultados obtidos, um comando por vez:

| comando | lock na tabela |
|---|---|
| `ALTER TABLE appointments ADD COLUMN source text` | `AccessExclusiveLock` |
| `CREATE INDEX ... ON appointments (staff_id)` | `ShareLock` |
| `ALTER TABLE payments ADD CONSTRAINT ... CHECK (...) NOT VALID` | `AccessExclusiveLock` |
| `ALTER TABLE payments VALIDATE CONSTRAINT ...` | `ShareUpdateExclusiveLock` |

O que cada um bloqueia (resumo da [tabela de conflitos](https://www.postgresql.org/docs/current/explicit-locking.html#LOCKING-TABLES)):

| modo | bloqueia `SELECT`? | bloqueia `INSERT/UPDATE/DELETE`? | quem pega |
|---|---|---|---|
| `AccessExclusiveLock` | **sim** | **sim** | maioria dos `ALTER TABLE`, `DROP`, `TRUNCATE`, `VACUUM FULL` |
| `ShareLock` | não | **sim** | `CREATE INDEX` (sem CONCURRENTLY) |
| `ShareRowExclusiveLock` | não | **sim** | `ADD FOREIGN KEY` (nas duas tabelas), `CREATE TRIGGER` |
| `ShareUpdateExclusiveLock` | não | não | `VALIDATE CONSTRAINT`, `CREATE INDEX CONCURRENTLY`, `VACUUM`, `ANALYZE` |

Repare que `ADD CONSTRAINT ... NOT VALID` também pega `AccessExclusiveLock`. Isso não é problema, porque ele só mexe no catálogo e termina em ~1 ms. O que importa é a combinação "lock forte × duração".

## 2. A fila de locks: por que um `ALTER` "instantâneo" derruba a aplicação

Esse é o problema mais importante do módulo. Cenário com três sessões:

- **A** abre uma transação, faz um `SELECT` em `appointments` (pega `AccessShareLock`) e fica parada 4 s (simula um relatório lento ou um `idle in transaction`);
- **B**, 1 s depois, roda `ALTER TABLE appointments ADD COLUMN source text`, um comando que sozinho leva ~1 ms;
- **C**, 2 s depois, roda um `SELECT` simples por PK.

No terceiro segundo, uma quarta sessão olha `pg_stat_activity`:

```sql
SELECT pid, wait_event_type AS wait_type, wait_event, pg_blocking_pids(pid) AS blocked_by, state,
       round(extract(epoch FROM now() - query_start)::numeric, 1) AS waiting_s, left(query, 50) AS query
FROM pg_stat_activity
WHERE datname = 'lab' AND backend_type = 'client backend' AND pid <> pg_backend_pid()
ORDER BY query_start;
```

```
 pid  | wait_type | wait_event | blocked_by | state  | waiting_s |                       query
------+-----------+------------+------------+--------+-----------+----------------------------------------------------
 6682 | Timeout   | PgSleep    | {}         | active |       6.5 | SELECT pg_sleep_until(to_timestamp(1797646451 + 4)
 6683 | Lock      | relation   | {6682}     | active |       2.0 | ALTER TABLE appointments ADD COLUMN source text;
 6684 | Lock      | relation   | {6683}     | active |       1.0 | SELECT id, status FROM appointments WHERE id = 10;
```

O `SELECT` da sessão C (6684) está bloqueado **pelo ALTER** (6683), e não pela sessão A. O `ALTER` está na fila esperando um `AccessExclusiveLock`, e todo pedido de lock que chega depois e conflita com ele entra na fila **atrás** dele. Como `AccessExclusiveLock` conflita até com `AccessShareLock`, qualquer `SELECT` novo passa a esperar.

Tempos medidos:

```
-- sessão B
ALTER TABLE appointments ADD COLUMN source text;
Time: 3022.223 ms (00:03.022)

-- sessão C
SELECT id, status FROM appointments WHERE id = 10;
Time: 2023.768 ms (00:02.024)
```

Um `SELECT` por PK, que leva menos de 1 ms, levou 2 s. Em produção, com centenas de requisições por segundo, isso esgota o pool de conexões em pouco tempo.

### 2.1 A defesa: `lock_timeout`

Mesmo cenário, mas a sessão B faz `SET lock_timeout = '500ms'` antes do `ALTER`:

```
-- sessão B
SET lock_timeout = '500ms';
ALTER TABLE appointments ADD COLUMN source text;
Time: 501.610 ms
ERROR:  canceling statement due to lock timeout
CONTEXT:  waiting for AccessExclusiveLock on relation 21866 of database 16384

-- sessão C (chegou depois que B desistiu)
SELECT id, status FROM appointments WHERE id = 10;
Time: 1.920 ms
```

A migration falhou, e isso é o comportamento desejado: falhar e tentar de novo é muito melhor do que derrubar a aplicação. O `lock_timeout` limita só a **espera pelo lock**. Ele não interrompe um comando que já conseguiu o lock e está trabalhando (para isso existe `statement_timeout`). O padrão no PG 19 é `0`, ou seja, esperar para sempre.

### 2.2 Retry automático

Um bloco `DO` que tenta até 5 vezes, com 200 ms de espera máxima por tentativa:

```sql
DO $$
DECLARE attempt int := 0;
BEGIN
  LOOP
    attempt := attempt + 1;
    BEGIN
      SET LOCAL lock_timeout = '200ms';
      ALTER TABLE customers ADD COLUMN m08_flag boolean;
      RAISE NOTICE 'ok on attempt %', attempt;
      EXIT;
    EXCEPTION WHEN lock_not_available THEN
      RAISE NOTICE 'attempt % timed out', attempt;
      IF attempt >= 5 THEN RAISE; END IF;
      PERFORM pg_sleep(0.5);
    END;
  END LOOP;
END $$;
```

Com outra sessão segurando um `AccessShareLock` em `customers` por ~1,3 s:

```
NOTICE:  attempt 1 timed out
NOTICE:  attempt 2 timed out
NOTICE:  ok on attempt 3
DO
```

Cada tentativa bloqueia os outros por no máximo 200 ms. Ferramentas de migration (e o próprio script de deploy) podem fazer o mesmo loop por fora: rodar com `lock_timeout` baixo e repetir em caso de erro `55P03` (`lock_not_available`).

```sql
ALTER TABLE customers DROP COLUMN m08_flag;
```

## 3. `ADD COLUMN`: quando é instantâneo e quando reescreve a tabela

Para saber se houve reescrita, compare o `pg_relation_filenode`: quando o PostgreSQL reescreve a tabela, ele cria um arquivo novo.

```sql
SELECT pg_relation_filenode('appointments') AS filenode_before;            -- 21866
ALTER TABLE appointments ADD COLUMN source text;                          -- Time: 10.276 ms
ALTER TABLE appointments ADD COLUMN reminder_sent boolean NOT NULL DEFAULT false;  -- Time: 23.193 ms
SELECT pg_relation_filenode('appointments') AS filenode_after_constant_default;    -- 21866
```

Os dois `ADD COLUMN` foram só catálogo: mesmo filenode e ~10–20 ms em uma tabela de 1,2 milhão de linhas. O valor default constante fica guardado em `pg_attribute`, e as linhas antigas "herdam" esse valor na leitura:

```sql
SELECT attname, atthasmissing, attmissingval FROM pg_attribute
WHERE attrelid = 'appointments'::regclass AND attname IN ('source', 'reminder_sent');
```

```
    attname    | atthasmissing | attmissingval
---------------+---------------+---------------
 reminder_sent | t             | {f}
 source        | f             |
```

```sql
SELECT reminder_sent, count(*) FROM appointments GROUP BY 1;
```

```
 reminder_sent |  count
---------------+---------
 f             | 1267932
```

Agora um default **volátil**, que precisa de um valor diferente por linha:

```sql
ALTER TABLE appointments ADD COLUMN imported_at timestamptz DEFAULT clock_timestamp();
-- Time: 3297.149 ms (00:03.297)
SELECT pg_relation_filenode('appointments');                    -- 22039 (mudou: reescrita)
SELECT count(DISTINCT imported_at) FROM appointments;           -- 940393
```

3,3 s com `AccessExclusiveLock`: a tabela inteira foi reescrita e ficou inacessível durante esse tempo.

> **Versão:** "ADD COLUMN com default não volátil sem reescrita" existe desde o **PostgreSQL 11**. Antes disso, qualquer `DEFAULT` reescrevia a tabela, e por isso guias antigos ainda recomendam "adicione sem default e preencha depois". No PG 11+ isso só é necessário para defaults voláteis (`clock_timestamp()`, `random()`, `gen_random_uuid()`). `now()` é *stable*, não volátil: avaliado uma vez, gera o mesmo valor para todas as linhas e não reescreve.

Alternativa segura para o caso volátil: adicionar a coluna sem default (instantâneo), definir o default só para linhas novas (`ALTER COLUMN ... SET DEFAULT`, também instantâneo) e preencher as antigas em lotes (seção 7).

```sql
ALTER TABLE appointments DROP COLUMN source, DROP COLUMN reminder_sent, DROP COLUMN imported_at;
```

## 4. Mudança de tipo: algumas são grátis, outras reescrevem tudo

Mesma técnica do filenode, em `appointments` (192 MB):

| mudança | tempo | reescreveu? |
|---|---|---|
| `price` `numeric(10,2)` → `numeric(12,2)` | 233 ms | não |
| `notes` `text` → `varchar(500)` | 3.789 ms | **sim** |
| `notes` `varchar(500)` → `varchar(1000)` | 7,8 ms | não |
| `notes` `varchar(1000)` → `text` | 7,4 ms | não |
| `price` `numeric(12,2)` → `numeric(10,2)` | 5.876 ms | **sim** |
| `services.duration_minutes` `integer` → `bigint` | 12,8 ms (tabela pequena) | **sim** (filenode mudou) |

A regra: se o formato binário é compatível e todo valor antigo cabe no tipo novo, só o catálogo muda. **Aumentar** um limite (precisão de `numeric`, tamanho de `varchar`) ou remover o limite é grátis. **Diminuir** ou **adicionar** um limite exige ler e verificar tudo (e aqui também reescrever). Mudar a representação (`int` → `bigint`) sempre reescreve, e é exatamente a migration que todo mundo precisa fazer quando um `id serial` chega perto de 2,1 bilhões.

Para trocas que reescrevem em tabelas grandes, o caminho seguro é o *expand/contract* da seção 7 (coluna nova do tipo novo, sincronizada por trigger, backfill em lotes e troca).

## 5. `CREATE INDEX` vs `CREATE INDEX CONCURRENTLY`

Sessão A cria um índice em `audit_logs` (3,8 milhões de linhas). Sessão B tenta inserir uma linha 1 s depois. Sessão C olha os locks.

### 5.1 Sem CONCURRENTLY

```
-- A
CREATE INDEX audit_logs_entity_idx ON audit_logs (entity_type, entity_id);
Time: 4642.719 ms (00:04.643)

-- B
INSERT INTO audit_logs (tenant_id, entity_type, entity_id, action, created_at)
VALUES (2, 'customer', 32575, 'customer.viewed', '2026-12-15 08:00-03');
Time: 3646.047 ms (00:03.646)

-- C
       mode       | granted | wait_event_type |                            query
------------------+---------+-----------------+--------------------------------------------------------------
 ShareLock        | t       |                 | CREATE INDEX audit_logs_entity_idx ON audit_logs (entity_typ
 ShareLock        | t       |                 | CREATE INDEX audit_logs_entity_idx ON audit_logs (entity_typ
 RowExclusiveLock | f       | Lock            | INSERT INTO audit_logs (tenant_id, entity_type, entity_id, a
```

(As duas linhas `ShareLock` são o processo líder e um *parallel worker* do build.) O `INSERT` esperou 3,6 s. Leituras continuam funcionando, mas **toda escrita** na tabela para durante o build.

### 5.2 Com CONCURRENTLY

```
-- A
CREATE INDEX CONCURRENTLY audit_logs_entity_idx ON audit_logs (entity_type, entity_id);
Time: 5349.901 ms (00:05.350)

-- B
INSERT INTO audit_logs (...) VALUES (...);
Time: 12.505 ms

-- C
           mode           | granted | wait_event_type |                            query
--------------------------+---------+-----------------+--------------------------------------------------------------
 ShareUpdateExclusiveLock | t       |                 | CREATE INDEX CONCURRENTLY audit_logs_entity_idx ON audit_log
 ShareUpdateExclusiveLock | t       |                 | CREATE INDEX CONCURRENTLY audit_logs_entity_idx ON audit_log
```

O build demorou um pouco mais (5,3 s contra 4,6 s), porque faz duas passadas na tabela e espera transações antigas terminarem. Em troca, o `INSERT` não esperou nada.

### 5.3 Armadilhas do CONCURRENTLY

**Não roda dentro de transação.** Isso importa para ferramentas que envolvem toda migration em `BEGIN/COMMIT` (Prisma Migrate, Rails, Flyway por padrão):

```
BEGIN;
CREATE INDEX CONCURRENTLY customers_email_idx ON customers (email);
ERROR:  CREATE INDEX CONCURRENTLY cannot run inside a transaction block
```

**Se falhar, deixa um índice INVALID para trás.** Exemplo: um índice único em `customers (tenant_id, email)`, sendo que existem 48 pares duplicados:

```sql
CREATE UNIQUE INDEX CONCURRENTLY customers_tenant_email_key ON customers (tenant_id, email);
```

```
ERROR:  could not create unique index "customers_tenant_email_key"
DETAIL:  Key (tenant_id, email)=(1, Gabriela.Lima@Uol.Com.Br) is duplicated.
CONTEXT:  parallel worker
```

```sql
SELECT indexrelid::regclass, indisvalid, indisready, pg_size_pretty(pg_relation_size(indexrelid))
FROM pg_index WHERE indrelid = 'customers'::regclass;
```

```
         indexrelid         | indisvalid | indisready | pg_size_pretty
----------------------------+------------+------------+----------------
 customers_pkey             | t          | t          | 3504 kB
 customers_tenant_email_key | f          | f          | 0 bytes
```

O `\d customers` mostra `"customers_tenant_email_key" UNIQUE, btree (tenant_id, email) INVALID`. O planner ignora esse índice (o `EXPLAIN` de uma busca por `tenant_id, email` continua em `Seq Scan`) e ele não garante unicidade: um `INSERT` com e-mail duplicado passou normalmente (`INSERT 0 1`). Mesmo assim, o nome fica ocupado e, se o build tivesse passado da fase em que o índice fica `indisready`, ele ainda seria atualizado a cada escrita sem servir para nada. Depois de uma falha, procure e remova:

```sql
SELECT indexrelid::regclass FROM pg_index WHERE NOT indisvalid;
DROP INDEX CONCURRENTLY customers_tenant_email_key;
```

Para limpar o teste: `DELETE FROM customers WHERE name = 'Dup Test';`

### 5.4 UNIQUE sem lock longo: `USING INDEX`

`ALTER TABLE ... ADD CONSTRAINT ... UNIQUE` constrói o índice segurando `AccessExclusiveLock`. A forma segura é criar o índice com CONCURRENTLY e depois "promovê-lo" a constraint, o que é só catálogo:

```sql
CREATE UNIQUE INDEX CONCURRENTLY services_tenant_name_key ON services (tenant_id, name);
ALTER TABLE services ADD CONSTRAINT services_tenant_name_key UNIQUE USING INDEX services_tenant_name_key;
-- Time: 1.347 ms
```

O `\d services` passa a mostrar `"services_tenant_name_key" UNIQUE CONSTRAINT, btree (tenant_id, name)`, e um insert duplicado é rejeitado:

```
ERROR:  duplicate key value violates unique constraint "services_tenant_name_key"
DETAIL:  Key (tenant_id, name)=(1, Consulta clínica geral) already exists.
```

O mesmo vale para PRIMARY KEY (`ADD CONSTRAINT ... PRIMARY KEY USING INDEX`).

```sql
ALTER TABLE services DROP CONSTRAINT services_tenant_name_key;
```

## 6. Constraints: `NOT VALID` + `VALIDATE CONSTRAINT`

Adicionar uma constraint "normal" faz duas coisas sob o mesmo lock: registra a regra e varre a tabela inteira para verificar as linhas existentes. `NOT VALID` separa essas duas etapas:

1. `ADD CONSTRAINT ... NOT VALID`: registra a regra e passa a valer para **linhas novas/alteradas**. É só catálogo (~1 ms).
2. `VALIDATE CONSTRAINT`: varre as linhas antigas com um lock fraco (`ShareUpdateExclusiveLock`), que não bloqueia leitura nem escrita.

### 6.1 Foreign key

Para a demo, a FK `payments_appointment_id_fkey` foi removida e recriada. Sessão A cria a FK. Sessão B tenta inserir um pagamento 0,3 s depois.

**Direto:**

```
-- A
ALTER TABLE payments ADD CONSTRAINT payments_appointment_id_fkey
  FOREIGN KEY (appointment_id) REFERENCES appointments (id);
Time: 2235.863 ms (00:02.236)

-- B
INSERT INTO payments (tenant_id, appointment_id, amount, method) VALUES (2, 1257392, 125.00, 'pix');
Time: 1939.751 ms (00:01.940)
```

**Em duas etapas** (o `NOT VALID` roda antes; o `VALIDATE` coincide com o `INSERT`):

```
-- A
ALTER TABLE payments ADD CONSTRAINT payments_appointment_id_fkey
  FOREIGN KEY (appointment_id) REFERENCES appointments (id) NOT VALID;
Time: 3.180 ms
ALTER TABLE payments VALIDATE CONSTRAINT payments_appointment_id_fkey;
Time: 1136.191 ms (00:01.136)

-- B
INSERT INTO payments (...) VALUES (...);
Time: 1.305 ms
```

```
           conname            | convalidated
------------------------------+--------------
 payments_appointment_id_fkey | t
```

Detalhe: `ADD FOREIGN KEY` pega `ShareRowExclusiveLock` **nas duas tabelas** (`payments` e `appointments`), então a FK direta também bloqueia escritas em `appointments`.

### 6.2 CHECK com dados antigos inválidos

`NOT VALID` também permite publicar uma regra **antes** de corrigir os dados antigos. Mas, enquanto a constraint não for validada, qualquer `UPDATE` em uma linha antiga inválida falha, mesmo que mexa em outra coluna. O exercício 2 mostra isso com um caso real.

## 7. `NOT NULL` em tabela grande

`SET NOT NULL` pega `AccessExclusiveLock` e varre a tabela para garantir que não há nulos:

```sql
ALTER TABLE audit_logs ALTER COLUMN entity_type DROP NOT NULL;
ALTER TABLE audit_logs ALTER COLUMN entity_type SET NOT NULL;
-- Time: 724.079 ms
```

Em 3,8 milhões de linhas foram 0,7 s com a tabela totalmente bloqueada. Se houver nulos, a varredura termina em erro:

```
ALTER TABLE customers ALTER COLUMN phone SET NOT NULL;
ERROR:  column "phone" of relation "customers" contains null values
```

### 7.1 Truque clássico (PG 12+): CHECK validado antes

Se existe uma CHECK constraint **validada** que já prova `coluna IS NOT NULL`, o `SET NOT NULL` pula a varredura:

```sql
ALTER TABLE audit_logs ALTER COLUMN entity_type DROP NOT NULL;
ALTER TABLE audit_logs ADD CONSTRAINT audit_logs_entity_type_nn CHECK (entity_type IS NOT NULL) NOT VALID;  -- 3.9 ms
ALTER TABLE audit_logs VALIDATE CONSTRAINT audit_logs_entity_type_nn;   -- 589 ms, lock fraco
ALTER TABLE audit_logs ALTER COLUMN entity_type SET NOT NULL;           -- 2.8 ms (sem varredura)
ALTER TABLE audit_logs DROP CONSTRAINT audit_logs_entity_type_nn;       -- a CHECK não é mais necessária
```

O `SET NOT NULL` caiu de 724 ms para 2,8 ms.

### 7.2 Forma nativa (PG 18+): `NOT NULL ... NOT VALID`

> **Versão:** desde o **PostgreSQL 18**, constraints `NOT NULL` ficam registradas em `pg_constraint` (`contype = 'n'`) e aceitam `NOT VALID`. Em versões anteriores, use o truque da 7.1.

```sql
ALTER TABLE audit_logs ALTER COLUMN entity_type DROP NOT NULL;
ALTER TABLE audit_logs ADD CONSTRAINT audit_logs_entity_type_not_null NOT NULL entity_type NOT VALID;  -- 12.6 ms
SELECT conname, contype, convalidated FROM pg_constraint WHERE conname = 'audit_logs_entity_type_not_null';
```

```
             conname             | contype | convalidated
---------------------------------+---------+--------------
 audit_logs_entity_type_not_null | n       | f
```

```sql
ALTER TABLE audit_logs VALIDATE CONSTRAINT audit_logs_entity_type_not_null;   -- 754.9 ms, lock fraco
```

```
             conname             | contype | convalidated
---------------------------------+---------+--------------
 audit_logs_entity_type_not_null | n       | t
```

## 8. Renomear coluna: expand/contract

`RENAME COLUMN` é instantâneo, mas quebra na hora todo código que ainda usa o nome antigo:

```
BEGIN;
ALTER TABLE customers RENAME COLUMN phone TO phone_number;
SELECT id, phone FROM customers WHERE id = 1;
ERROR:  column "phone" does not exist
ROLLBACK;
```

Como o deploy da aplicação e a migration nunca acontecem no mesmo instante (e com várias réplicas da aplicação há versões velhas e novas rodando juntas), a troca precisa de fases em que **as duas versões funcionem**. Isso é o *expand/contract* (ou *parallel change*):

**Expand:** coluna nova + trigger que mantém as duas sincronizadas.

```sql
ALTER TABLE customers ADD COLUMN phone_number text;    -- 1.7 ms

CREATE FUNCTION customers_sync_phone() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'INSERT' OR NEW.phone IS DISTINCT FROM OLD.phone THEN
    NEW.phone_number := NEW.phone;
  ELSIF NEW.phone_number IS DISTINCT FROM OLD.phone_number THEN
    NEW.phone := NEW.phone_number;
  END IF;
  RETURN NEW;
END $$;

CREATE TRIGGER customers_sync_phone BEFORE INSERT OR UPDATE ON customers
FOR EACH ROW EXECUTE FUNCTION customers_sync_phone();
```

**Backfill em lotes** (transações curtas: cada lote trava só as próprias linhas e por pouco tempo):

```sql
UPDATE customers SET phone_number = phone WHERE id BETWEEN 1 AND 50000      AND phone_number IS DISTINCT FROM phone;  -- UPDATE 48493, 887 ms
UPDATE customers SET phone_number = phone WHERE id BETWEEN 50001 AND 100000 AND phone_number IS DISTINCT FROM phone;  -- UPDATE 48509, 504 ms
UPDATE customers SET phone_number = phone WHERE id BETWEEN 100001 AND 160000 AND phone_number IS DISTINCT FROM phone; -- UPDATE 56998, 621 ms
SELECT count(*) FILTER (WHERE phone IS DISTINCT FROM phone_number) AS out_of_sync FROM customers;  -- 0
```

(As contagens ficam abaixo de 50.000 porque os ids têm lacunas e porque `NULL IS DISTINCT FROM NULL` é falso: linhas sem telefone não precisam ser atualizadas.)

A sincronização funciona nos dois sentidos, ou seja, para código velho e código novo:

```sql
UPDATE customers SET phone = '+55 11 900000000' WHERE id = 1 RETURNING phone, phone_number;
--  +55 11 900000000 | +55 11 900000000
UPDATE customers SET phone_number = '+55 11 911111111' WHERE id = 1 RETURNING phone, phone_number;
--  +55 11 911111111 | +55 11 911111111
```

**Migrar a aplicação:** deploy da versão que lê/escreve só `phone_number`.

**Contract:** quando nenhuma versão antiga estiver rodando:

```sql
DROP TRIGGER customers_sync_phone ON customers;
DROP FUNCTION customers_sync_phone();
ALTER TABLE customers DROP COLUMN phone;     -- 3.3 ms
```

`DROP COLUMN` também é só catálogo: a coluna vira `........pg.dropped.5........` em `pg_attribute` e o espaço só é recuperado quando as linhas forem reescritas (por `UPDATE` ou `VACUUM FULL`).

A mesma receita serve para trocar `int` por `bigint`, mudar o formato de um dado ou dividir uma coluna em duas.

## 9. Checklist de migration segura

| quero... | evite | faça |
|---|---|---|
| adicionar coluna | default volátil em tabela grande | coluna sem default / default constante (PG 11+) |
| criar índice | `CREATE INDEX` | `CREATE INDEX CONCURRENTLY`, fora de transação, e verificar `indisvalid` |
| UNIQUE / PK | `ADD CONSTRAINT UNIQUE` | índice CONCURRENTLY + `ADD CONSTRAINT ... USING INDEX` |
| FK / CHECK | constraint direta | `NOT VALID` e depois `VALIDATE CONSTRAINT` |
| NOT NULL | `SET NOT NULL` direto | `NOT NULL ... NOT VALID` + VALIDATE (PG 18+) ou CHECK validada + SET NOT NULL |
| mudar tipo / renomear | `ALTER TYPE` que reescreve, `RENAME` com app rodando | expand/contract com trigger e backfill em lotes |
| qualquer DDL | esperar lock para sempre | `SET lock_timeout` baixo + retry |

E um ponto que vale para todos: uma migration com vários passos dentro de **uma** transação acumula os locks de todos os passos até o `COMMIT`. Um `ADD COLUMN` rápido seguido de um backfill de 2 minutos na mesma transação segura o `AccessExclusiveLock` pelos 2 minutos.

## 10. Armadilhas

- **`lock_timeout` não é `statement_timeout`.** O primeiro limita a espera pelo lock; o segundo limita a execução inteira. Para DDL, o que importa é o primeiro.
- **`idle in transaction` é o vilão comum da fila de locks.** Uma conexão esquecida com `BEGIN` aberto segura `AccessShareLock` indefinidamente. `idle_in_transaction_session_timeout` (padrão `0`) protege contra isso.
- **ORMs que embrulham a migration em transação** impedem `CREATE INDEX CONCURRENTLY`. Coloque o índice em uma migration separada e confira na documentação da ferramenta como rodá-la sem transação (ou rode o comando por fora).
- **Índice INVALID não some sozinho.** Rodar o `CREATE INDEX CONCURRENTLY` de novo com o mesmo nome falha. Use `DROP INDEX CONCURRENTLY` antes.
- **`NOT VALID` não é "ignorar".** Enquanto a constraint não estiver validada, `UPDATE` em linha antiga inválida falha (veja o exercício 2).
- **Aumentar `varchar(n)` é grátis; trocar `text` por `varchar(n)` não é.** Na demo, foram 3,8 s com reescrita.

## Como desfazer

Os passos que criaram objetos já mostraram o `DROP` correspondente. A seção 8 (contract) removeu a coluna `customers.phone` e alterou o telefone do cliente 1. Para voltar ao estado original, rode o reset:

```bash
MSYS_NO_PATHCONV=1 docker compose exec -T db psql -U postgres -d lab -f /sql/reset.sql
```

Para conferir que não sobrou nada:

```sql
SELECT count(*) FROM pg_indexes WHERE schemaname = 'public';            -- 7 (só PKs)
SELECT count(*) FROM pg_index WHERE NOT indisvalid;                      -- 0
SELECT column_name FROM information_schema.columns WHERE table_name = 'customers' AND column_name LIKE 'phone%';  -- phone
```

## Documentação

- [ALTER TABLE](https://www.postgresql.org/docs/current/sql-altertable.html) (lock de cada subcomando, NOT VALID, USING INDEX, reescritas)
- [Explicit Locking](https://www.postgresql.org/docs/current/explicit-locking.html) (tabela de conflitos)
- [CREATE INDEX — Building Indexes Concurrently](https://www.postgresql.org/docs/current/sql-createindex.html#SQL-CREATEINDEX-CONCURRENTLY)
- [lock_timeout / statement_timeout / idle_in_transaction_session_timeout](https://www.postgresql.org/docs/current/runtime-config-client.html)
- [pg_stat_activity e pg_blocking_pids](https://www.postgresql.org/docs/current/monitoring-stats.html#MONITORING-PG-STAT-ACTIVITY-VIEW)

Exercícios: [exercises/08-safe-migrations.md](../exercises/08-safe-migrations.md)
