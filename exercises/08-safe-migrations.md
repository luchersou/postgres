# Exercícios — Módulo 08 (Safe migrations)

Comece com o reset (`sql/reset.sql`). Soluções em [solutions/08-safe-migrations.md](solutions/08-safe-migrations.md).

## 1. Classifique as migrations

Para cada comando, diga (a) qual lock ele pega na tabela, (b) se bloqueia `SELECT`, (c) se bloqueia escritas e (d) se reescreve ou varre a tabela. Depois confira no container com `BEGIN; <comando>; SELECT mode FROM pg_locks ...; ROLLBACK;` e com `pg_relation_filenode`.

1. `ALTER TABLE payments ADD COLUMN refunded_at timestamptz;`
2. `ALTER TABLE payments ADD COLUMN external_id uuid DEFAULT gen_random_uuid();`
3. `CREATE INDEX CONCURRENTLY payments_paid_at_idx ON payments (paid_at);`
4. `ALTER TABLE appointments ALTER COLUMN notes TYPE varchar(200);`
5. `ALTER TABLE payments VALIDATE CONSTRAINT payments_amount_check;`

## 2. CHECK em tabela com dados antigos inválidos

A equipe quer garantir que `customers.email` seja sempre minúsculo (`email = lower(email)`).

1. Conte quantos clientes violam a regra hoje.
2. Publique a regra **sem varrer a tabela** e sem corrigir os dados antes.
3. Mostre que um `INSERT` novo com e-mail em maiúsculas é rejeitado.
4. Tente validar a constraint. O que acontece?
5. Faça um `UPDATE` que mude **só o `name`** de um cliente antigo com e-mail em maiúsculas. O que acontece e por quê?
6. Corrija os dados e valide.

## 3. Coluna com default e default para linhas novas

Adicione `appointments.channel text NOT NULL DEFAULT 'web'`. Linhas antigas devem ficar como `'web'`, mas agendamentos novos devem nascer com `'app'`. Prove que nenhuma das etapas reescreveu a tabela e mostre onde o PostgreSQL guarda o `'web'` das linhas antigas.

## 4. Limpando um índice que falhou

Tente criar, sem bloquear escritas, um índice único que impeça dois clientes do mesmo tenant com o mesmo e-mail, sem diferenciar maiúsculas de minúsculas. Ele vai falhar (há duplicados). Escreva a query que lista todos os índices inválidos do banco (nome do índice e da tabela) e remova o que sobrou, também sem bloquear escritas.

## 5. Diagnóstico da fila de locks

Escreva uma query que, para cada sessão esperando lock, mostre: pid e query de quem espera, pid, estado e query de quem bloqueia, e há quantos segundos a transação bloqueadora está aberta. Teste com três sessões (`psql` em três terminais):

- T1: `BEGIN; SELECT count(*) FROM payments WHERE id = 1;` (não faça commit)
- T2: `ALTER TABLE payments ADD COLUMN refunded_at timestamptz;`
- T3: `SELECT count(*) FROM payments WHERE id = 2;`

Rode a sua query em um quarto terminal. Depois faça `COMMIT` em T1 e `ALTER TABLE payments DROP COLUMN refunded_at;`.

## 6. Planejamento: `integer` → `bigint`

`services.duration_minutes` é `integer`. Suponha que fosse uma tabela de 500 milhões de linhas com tráfego 24/7. Descreva, passo a passo e com SQL, como mudar o tipo para `bigint` sem janela de manutenção. Indique em cada passo qual lock é pego e por quanto tempo.
