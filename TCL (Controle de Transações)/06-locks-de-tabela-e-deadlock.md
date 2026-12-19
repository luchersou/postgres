# 06 — Locks de tabela e deadlock

Todo comando trava as tabelas que usa, num **modo** que depende do comando. Quase sempre os modos convivem (vários `SELECT` e `UPDATE` ao mesmo tempo); o problema aparece com `ALTER TABLE`, `LOCK TABLE` e transações que ficam abertas.

**Como rodar:** abra **três terminais** do psql no banco `loja` e rode cada bloco no terminal indicado (`-- Sessão A`, `B` ou `C`), na ordem do arquivo. Os dados não mudam.

---

## Os modos mais comuns

| Modo | Pego por | Bloqueia |
|---|---|---|
| `ACCESS SHARE` | `SELECT` | só `ACCESS EXCLUSIVE` |
| `ROW EXCLUSIVE` | `INSERT`, `UPDATE`, `DELETE`, `MERGE` | `SHARE` e os mais fortes |
| `SHARE UPDATE EXCLUSIVE` | `VACUUM`, `ANALYZE`, `CREATE INDEX CONCURRENTLY` | ele mesmo e os mais fortes |
| `SHARE` | `CREATE INDEX` | escrita (`ROW EXCLUSIVE`) |
| `EXCLUSIVE` | `REFRESH MATERIALIZED VIEW CONCURRENTLY` | tudo, menos `SELECT` |
| `ACCESS EXCLUSIVE` | `ALTER TABLE` (a maioria), `DROP`, `TRUNCATE`, `VACUUM FULL`, `REFRESH MATERIALIZED VIEW` | **tudo**, até `SELECT` |

O lock de tabela dura até o fim da **transação**, não do comando.

---

## LOCK TABLE: travar a tabela à mão

Fechamento do estoque: ninguém altera produtos enquanto a contagem roda, mas consultas continuam liberadas.

```sql
-- Sessão A
BEGIN;
LOCK TABLE produtos IN EXCLUSIVE MODE;
SELECT sum(estoque) AS itens_em_estoque FROM produtos;
```

Resultado:

```text
 itens_em_estoque 
------------------
               68
(1 row)
```

```sql
-- Sessão B
SELECT nome, estoque FROM produtos WHERE id = 2;   -- leitura: passa

SET lock_timeout = '1s';
UPDATE produtos SET estoque = estoque - 1 WHERE id = 2;   -- escrita: espera 1 s e desiste
RESET lock_timeout;
```

Resultado:

```text
 nome  | estoque 
-------+---------
 Mouse |      30
(1 row)

ERROR:  canceling statement due to lock timeout
LINE 1: UPDATE produtos SET estoque = estoque - 1 WHERE id = 2;
               ^
CONTEXT:  waiting for RowExclusiveLock on relation 17803 of database 16384
```

`lock_timeout` limita quanto tempo um comando espera por um lock. Sem ele, a sessão B esperaria até o fim da transação da sessão A.

```sql
-- Sessão A
COMMIT;
```

---

## A fila atrás do ALTER TABLE

Uma transação esquecida aberta segura um `ACCESS SHARE` em `produtos`:

```sql
-- Sessão A
BEGIN;
SELECT count(*) FROM produtos;
```

Resultado:

```text
 count 
-------
     6
(1 row)
```

Alguém roda um `ALTER TABLE`. Ele precisa de `ACCESS EXCLUSIVE` e **fica esperando** a sessão A:

```sql
-- Sessão B
BEGIN;
ALTER TABLE produtos ADD COLUMN peso_kg numeric(6,3);
```

Agora uma consulta simples chega. Ela **também fica esperando**, na fila atrás do `ALTER TABLE`:

```sql
-- Sessão C
SELECT count(*) AS consulta_da_sessao_c FROM produtos;
```

Resultado:

```text
 consulta_da_sessao_c 
----------------------
                    6
(1 row)
```

O resultado da sessão C só aparece no fim do exemplo. É assim que um `ALTER TABLE` inofensivo derruba um sistema: todas as consultas da tabela param atrás dele.

A sessão A termina, o `ALTER TABLE` passa, mas a sessão C continua esperando, agora pela transação da sessão B:

```sql
-- Sessão A
COMMIT;
```

```sql
-- Sessão B
ROLLBACK;     -- desiste da coluna: só agora a sessão C responde
```

Em produção, rode DDL com `lock_timeout` curto e tente de novo se falhar:

```sql
-- Sessão B
SET lock_timeout = '2s';
ALTER TABLE produtos ADD COLUMN peso_kg numeric(6,3);
ALTER TABLE produtos DROP COLUMN peso_kg;
RESET lock_timeout;
```

---

## Deadlock

Dois vendedores fecham pedidos com os mesmos produtos, mas em ordem diferente.

```sql
-- Sessão A
BEGIN;
UPDATE produtos SET estoque = estoque - 1 WHERE id = 1;   -- trava o Notebook
```

```sql
-- Sessão B
BEGIN;
UPDATE produtos SET estoque = estoque - 1 WHERE id = 2;   -- trava o Mouse
```

A sessão A quer o Mouse, que está com B. Ela **fica esperando**; o resultado aparece só depois do próximo passo:

```sql
-- Sessão A
UPDATE produtos SET estoque = estoque - 1 WHERE id = 2 RETURNING nome, estoque;
```

Resultado:

```text
 nome  | estoque 
-------+---------
 Mouse |      29
(1 row)
```

A sessão B quer o Notebook, que está com A. Uma espera a outra para sempre:

```sql
-- Sessão B
UPDATE produtos SET estoque = estoque - 1 WHERE id = 1;
```

Resultado:

```text
ERROR:  deadlock detected
DETAIL:  Process 220 waits for ShareLock on transaction 1041; blocked by process 212.
Process 212 waits for ShareLock on transaction 1042; blocked by process 220.
HINT:  See server log for query details.
CONTEXT:  while updating tuple (0,1) in relation "produtos"
```

Depois de `deadlock_timeout` (1 segundo, por padrão), o PostgreSQL percebe o ciclo e cancela uma das transações. A outra segue normalmente (o `RETURNING` da sessão A, acima).

```sql
-- Sessão A
ROLLBACK;
```

```sql
-- Sessão B
ROLLBACK;
```

Como evitar:

- travar sempre **na mesma ordem**, por exemplo pelo id:

```sql
-- Sessão A
BEGIN;
SELECT id FROM produtos WHERE id IN (2, 1) ORDER BY id FOR UPDATE;
UPDATE produtos SET estoque = estoque - 1 WHERE id IN (1, 2);
ROLLBACK;
```

Resultado:

```text
 id 
----
  1
  2
(2 rows)
```

- transações curtas;
- tratar o erro `40P01` (deadlock) repetindo a transação.

---

## Ver os locks de uma transação

```sql
-- Sessão A
BEGIN;
UPDATE produtos SET preco = preco WHERE id = 1;
LOCK TABLE categorias IN SHARE MODE;

SELECT relation::regclass AS tabela, mode, granted
FROM pg_locks
WHERE pid = pg_backend_pid()
  AND locktype = 'relation'
  AND relation::regclass::text NOT LIKE 'pg_%'
ORDER BY 1, 2;

ROLLBACK;
```

Resultado:

```text
         tabela          |       mode       | granted 
-------------------------+------------------+---------
 categorias              | ShareLock        | t
 produtos                | RowExclusiveLock | t
 produtos_pkey           | RowExclusiveLock | t
 ix_produtos_categoria   | RowExclusiveLock | t
 ix_produtos_ativos_nome | RowExclusiveLock | t
 ix_produtos_tags        | RowExclusiveLock | t
(6 rows)
```

O `UPDATE` também trava os índices da tabela. O arquivo 08 mostra como descobrir quem está bloqueando quem.
