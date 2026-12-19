# 08 — Monitorar transações e locks

Quando o sistema "trava", a pergunta é sempre a mesma: **quem está esperando quem?** As respostas estão em `pg_stat_activity` (as conexões) e `pg_locks` (os locks).

**Como rodar:** abra **três terminais** do psql no banco `loja`. As sessões A e B criam o problema; a sessão C investiga e resolve. Os dados não mudam.

---

## Criando o problema

Cada sessão se identifica com `application_name`, o que facilita achar ela depois. Aplicações costumam fazer o mesmo na string de conexão.

```sql
-- Sessão A
SET application_name = 'sessao_a';
BEGIN;
UPDATE produtos SET estoque = estoque - 1 WHERE id = 1;
-- ... e a transação fica aberta, esquecida
```

```sql
-- Sessão B
SET application_name = 'sessao_b';
UPDATE produtos SET estoque = 0 WHERE id = 1;    -- fica esperando a sessão A
```

Resultado:

```text
ERROR:  canceling statement due to user request
CONTEXT:  waiting for ShareLock on transaction 1137
while updating tuple (0,1) in relation "produtos"
```

O resultado da sessão B só aparece mais abaixo, quando ela é cancelada.

---

## pg_stat_activity: o que cada conexão está fazendo

```sql
-- Sessão C
SET application_name = 'sessao_c';

SELECT application_name, state, wait_event_type, wait_event, left(query, 45) AS query
FROM pg_stat_activity
WHERE application_name LIKE 'sessao_%'
ORDER BY application_name;
```

Resultado:

```text
 application_name |        state        | wait_event_type |  wait_event   |                     query                     
------------------+---------------------+-----------------+---------------+-----------------------------------------------
 sessao_a         | idle in transaction | Client          | ClientRead    | UPDATE produtos SET estoque = estoque - 1 WHE
 sessao_b         | active              | Lock            | transactionid | UPDATE produtos SET estoque = 0 WHERE id = 1;
 sessao_c         | active              |                 |               | SELECT application_name, state, wait_event_ty
(3 rows)
```

| `state` | Significado |
|---|---|
| `active` | rodando um comando (ou esperando um lock: veja `wait_event_type = Lock`) |
| `idle` | conectada, sem transação aberta |
| `idle in transaction` | transação aberta, **parada**: o suspeito de sempre |
| `idle in transaction (aborted)` | transação com erro, esperando o `ROLLBACK` |

Colunas úteis para medir tempo: `xact_start` (início da transação), `query_start`, `state_change`.

```sql
-- Sessão C
SELECT application_name,
       now() - xact_start   > interval '1 second' AS transacao_ha_mais_de_1s,
       now() - state_change > interval '1 second' AS parada_ha_mais_de_1s
FROM pg_stat_activity
WHERE state = 'idle in transaction'
  AND application_name LIKE 'sessao_%';
```

Resultado:

```text
 application_name | transacao_ha_mais_de_1s | parada_ha_mais_de_1s 
------------------+-------------------------+----------------------
 sessao_a         | t                       | t
(1 row)
```

Em produção, troque o `1 second` por algo como `5 minutes` e o `LIKE` por `datname = 'loja'`.

---

## pg_blocking_pids: quem bloqueia quem

```sql
-- Sessão C
SELECT bloqueada.application_name AS esperando,
       bloqueadora.application_name AS bloqueada_por,
       bloqueadora.state           AS estado_de_quem_bloqueia,
       left(bloqueada.query, 45)   AS comando_parado
FROM pg_stat_activity bloqueada
JOIN pg_stat_activity bloqueadora
  ON bloqueadora.pid = ANY (pg_blocking_pids(bloqueada.pid))
WHERE bloqueada.application_name LIKE 'sessao_%';
```

Resultado:

```text
 esperando | bloqueada_por | estado_de_quem_bloqueia |                comando_parado                 
-----------+---------------+-------------------------+-----------------------------------------------
 sessao_b  | sessao_a      | idle in transaction     | UPDATE produtos SET estoque = 0 WHERE id = 1;
(1 row)
```

---

## pg_locks: os locks em detalhe

```sql
-- Sessão C
SELECT a.application_name,
       l.locktype,
       coalesce(l.relation::regclass::text, '') AS tabela,
       l.mode,
       l.granted
FROM pg_locks l
JOIN pg_stat_activity a ON a.pid = l.pid
WHERE a.application_name IN ('sessao_a', 'sessao_b')
  AND (l.relation = 'produtos'::regclass OR l.locktype IN ('transactionid', 'tuple'))
ORDER BY a.application_name, l.locktype, l.mode;
```

Resultado:

```text
 application_name |   locktype    |  tabela  |       mode       | granted 
------------------+---------------+----------+------------------+---------
 sessao_a         | relation      | produtos | RowExclusiveLock | t
 sessao_a         | transactionid |          | ExclusiveLock    | t
 sessao_b         | relation      | produtos | RowExclusiveLock | t
 sessao_b         | transactionid |          | ExclusiveLock    | t
 sessao_b         | transactionid |          | ShareLock        | f
 sessao_b         | tuple         | produtos | ExclusiveLock    | t
(6 rows)
```

Como ler: a sessão B tem o lock da tabela (`RowExclusiveLock`, concedido), mas **não** recebeu o `ShareLock` no `transactionid` da sessão A (`granted = f`). Para alterar uma linha travada, ela espera a transação que travou terminar.

---

## Resolver: cancelar ou derrubar

| Função | Efeito |
|---|---|
| `pg_cancel_backend(pid)` | cancela o **comando** atual; a conexão continua |
| `pg_terminate_backend(pid)` | derruba a **conexão**; a transação aberta é desfeita |

Primeiro, cancelar o `UPDATE` que está esperando:

```sql
-- Sessão C
SELECT application_name, pg_cancel_backend(pid) AS cancelado
FROM pg_stat_activity
WHERE application_name = 'sessao_b';
```

Resultado:

```text
 application_name | cancelado 
------------------+-----------
 sessao_b         | t
(1 row)
```

O resultado da sessão B, lá em cima, mostra o erro que ela recebeu: `canceling statement due to user request`.

Cancelar não adianta para a sessão A: ela não está rodando nada. Para liberar os locks dela, é preciso derrubar a conexão:

```sql
-- Sessão C
SELECT application_name, pg_terminate_backend(pid) AS derrubada
FROM pg_stat_activity
WHERE application_name = 'sessao_a';
```

Resultado:

```text
 application_name | derrubada 
------------------+-----------
 sessao_a         | t
(1 row)
```

Na sessão A, o próximo comando descobre que a conexão caiu:

```sql
-- Sessão A
SELECT 1;
```

Resultado:

```text
FATAL:  terminating connection due to administrator command
server closed the connection unexpectedly
	This probably means the server terminated abnormally
	before or while processing the request.
connection to server was lost
```

O `UPDATE` da sessão A foi desfeito:

```sql
-- Sessão C
SELECT id, nome, estoque FROM produtos WHERE id = 1;
```

Resultado:

```text
 id |   nome   | estoque 
----+----------+---------
  1 | Notebook |       5
(1 row)
```

Só superusuários, o próprio usuário da conexão ou membros de `pg_signal_backend` podem cancelar e derrubar conexões.

---

## Atalhos para o dia a dia

Transações abertas há mais tempo:

```sql
-- Sessão C
SELECT pid, usename, application_name, state,
       now() - xact_start AS duracao,
       left(query, 40)    AS ultimo_comando
FROM pg_stat_activity
WHERE xact_start IS NOT NULL
  AND pid <> pg_backend_pid()
ORDER BY xact_start
LIMIT 5;
```

Resultado:

```text
 pid | usename | application_name | state | duracao | ultimo_comando 
-----+---------+------------------+-------+---------+----------------
(0 rows)
```

Nenhuma, depois de resolver o problema. No psql, `\watch 2` logo depois de uma consulta repete ela a cada 2 segundos, para acompanhar ao vivo.
