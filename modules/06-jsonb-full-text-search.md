# Módulo 06 — JSONB e full-text search

Duas formas de guardar e consultar dados "menos estruturados": **JSONB** (o `payload` de `audit_logs`, que muda
de formato conforme o evento) e **busca textual** (as observações em `appointments.notes`, o catálogo de
`services` e os nomes de `customers`). Nos dois casos, o índice certo é quase sempre um **GIN**.

**Antes de começar:**

```bash
docker compose exec db psql -U postgres -d lab -f /sql/reset.sql
```

> **Depende de versão:** `JSON_TABLE`, `JSON_VALUE`, `JSON_QUERY` e `JSON_EXISTS` (SQL/JSON padrão) existem a
> partir do **PostgreSQL 17**. Os operadores JSONB (`->`, `@>`, `?`...) e jsonpath (`@?`, `@@`, PG 12+) valem
> para todas as versões atuais.

---

## 1. JSON × JSONB

A grosso modo: `json` guarda **o texto** como veio; `jsonb` converte para um formato binário, já interpretado.

```sql
SELECT '{"b": 1, "a": 2, "a": 3,   "c": [1, 2]}'::json  AS as_json,
       '{"b": 1, "a": 2, "a": 3,   "c": [1, 2]}'::jsonb AS as_jsonb;
```
```
                 as_json                 |           as_jsonb
-----------------------------------------+-------------------------------
 {"b": 1, "a": 2, "a": 3,   "c": [1, 2]} | {"a": 3, "b": 1, "c": [1, 2]}
```

`jsonb` descarta espaços, **reordena as chaves** e, com chave repetida, **fica com a última**. Em troca, tem
operadores de busca, comparação e índice. Use `jsonb`; `json` só se você precisa devolver o documento
byte a byte como recebeu.

O `payload` de `audit_logs` muda de forma conforme a `action`:

| action | payload (exemplo) |
|---|---|
| `appointment.created` | `{"price": 207.00, "source": "app", "request": {"ip": "...", "user_agent": "..."}, "staff_id": 1478, "starts_at": "...", "service_id": 1106}` |
| `appointment.status_changed` | `{"to": "cancelled", "from": "scheduled", "reason": "staff_unavailable"}` |
| `payment.failed` | `{"amount": 88.00, "method": "credit_card", "error_code": "insufficient_funds", "appointment_id": 2688}` |
| `payment.paid` | `{"amount": 75.00, "method": "pix", "appointment_id": 1606}` |
| `customer.created` | `{"fields": ["name", "email", "phone", "birth_date"], "source": "admin"}` |

É o caso típico para JSONB: cada evento tem campos próprios, e criar uma coluna para cada um deixaria a tabela
cheia de `NULL`. Os campos usados em `WHERE`/`JOIN` o tempo todo (`tenant_id`, `action`, `entity_id`,
`created_at`) continuam sendo colunas.

---

## 2. Consultando JSONB

### 2.1 Operadores de navegação

| Operador | Devolve | Exemplo |
|---|---|---|
| `->` | `jsonb` | `payload -> 'request'` → `{"ip": ..., "user_agent": ...}` |
| `->>` | `text` | `payload ->> 'method'` → `pix` |
| `#>` / `#>>` | `jsonb` / `text` por caminho | `payload #>> '{request,user_agent}'` |

```sql
SELECT id, action,
       payload -> 'amount'              AS amount_jsonb,
       payload ->> 'amount'             AS amount_text,
       pg_typeof(payload -> 'amount')   AS t1,
       pg_typeof(payload ->> 'amount')  AS t2
FROM audit_logs WHERE action = 'payment.failed' ORDER BY id LIMIT 1;
```
```
  id   |     action     | amount_jsonb | amount_text |  t1   |  t2
-------+----------------+--------------+-------------+-------+------
 95259 | payment.failed | 84.00        | 84.00       | jsonb | text
```

Parecem iguais na tela, mas são tipos diferentes, e isso importa (2.2). Navegando num objeto aninhado:

```sql
SELECT payload #>> '{request,user_agent}' AS user_agent, count(*)
FROM audit_logs WHERE action = 'appointment.created'
GROUP BY 1 ORDER BY 2 DESC;
```
```
                        user_agent                         | count
-----------------------------------------------------------+--------
                                                           | 379936
 AgendaApp/4.2.0 (iOS)                                     | 148480
 Mozilla/5.0 (Macintosh; Intel Mac OS X 14_5) Safari/605.1 | 148231
 AgendaApp/4.2.0 (Android)                                 | 148107
 Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/131.0    | 147874
 Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X)    | 147686
 Mozilla/5.0 (Linux; Android 15; SM-S921B)                 | 147618
```

Os 379.936 sem `request` são agendamentos criados pela recepção (telefone, balcão), sem requisição HTTP.
Caminho inexistente devolve `NULL`, sem erro.

### 2.2 `->>` devolve texto: cuidado ao comparar

```sql
SELECT count(*) FILTER (WHERE payload ->> 'amount' > '50')            AS text_compare,
       count(*) FILTER (WHERE (payload ->> 'amount')::numeric > 50)   AS numeric_compare,
       count(*) FILTER (WHERE payload -> 'amount' > '50')             AS jsonb_compare
FROM audit_logs WHERE action = 'payment.failed';
```
```
 text_compare | numeric_compare | jsonb_compare
--------------+-----------------+---------------
        14424 |           41608 |         41608
```

```sql
SELECT '100.00' > '50' AS text_compare, 100.00 > 50 AS numeric_compare, '100.00'::jsonb > '50'::jsonb AS jsonb_compare;
```
```
 text_compare | numeric_compare | jsonb_compare
--------------+-----------------+---------------
 f            | t               | t
```

Como texto, `'100.00' < '50'` (compara caractere a caractere: `'1' < '5'`). A consulta "pagamentos acima de 50"
com `->>` perdeu 27 mil linhas **sem erro nenhum**. Converta (`::numeric`) ou compare `jsonb` com `jsonb`
(números JSON são comparados como números).

### 2.3 Chave ausente × `null` do JSON

Só os cancelamentos têm `reason`:

```sql
SELECT count(*) AS status_changes,
       count(*) FILTER (WHERE payload ? 'reason')           AS has_reason_key,
       count(*) FILTER (WHERE payload ->> 'reason' IS NULL) AS reason_is_null
FROM audit_logs WHERE action = 'appointment.status_changed';
```
```
 status_changes | has_reason_key | reason_is_null
----------------+----------------+----------------
        1251480 |         163578 |        1087902
```

`?` testa se a **chave existe**. `->>` devolve SQL `NULL` tanto para chave ausente quanto para `"reason": null`:

```sql
SELECT '{"reason": null}'::jsonb ? 'reason' AS key_exists,
       '{"reason": null}'::jsonb ->> 'reason' IS NULL AS sql_null,
       '{"reason": null}'::jsonb -> 'reason' AS jsonb_value,
       jsonb_typeof('{"reason": null}'::jsonb -> 'reason') AS jsonb_type;
```
```
 key_exists | sql_null | jsonb_value | jsonb_type
------------+----------+-------------+------------
 t          | t        | null        | null
```

Se a diferença entre "não informado" e "informado como nulo" importa, use `?` ou `jsonb_typeof`.

### 2.4 Descobrindo o "schema" de um JSON

Sem schema fixo, a primeira pergunta é "que chaves existem?". `jsonb_object_keys` vira cada chave numa linha:

```sql
SELECT action, key, count(*) AS rows_with_key
FROM audit_logs, jsonb_object_keys(payload) AS key
WHERE created_at >= '2026-12-01'
GROUP BY action, key
ORDER BY action, key;
```
```
           action           |      key       | rows_with_key
----------------------------+----------------+---------------
 appointment.created        | price          |         32140
 appointment.created        | request        |         22621
 appointment.created        | service_id     |         32140
 ...
 appointment.status_changed | from           |         38056
 appointment.status_changed | reason         |          4809
 appointment.status_changed | to             |         38056
 ...
 payment.failed             | error_code     |          1115
 ...
```

### 2.5 SQL/JSON: `JSON_TABLE`, `JSON_VALUE` e jsonpath

`JSON_TABLE` (PG 17+) transforma JSON em colunas tipadas, como uma tabela:

```sql
SELECT jt.*
FROM audit_logs a,
     JSON_TABLE(a.payload, '$' COLUMNS (
       amount         numeric(10,2) PATH '$.amount',
       method         text          PATH '$.method',
       error_code     text          PATH '$.error_code',
       appointment_id bigint        PATH '$.appointment_id'
     )) AS jt
WHERE a.action = 'payment.failed'
ORDER BY a.id
LIMIT 3;
```
```
 amount |   method    |  error_code   | appointment_id
--------+-------------+---------------+----------------
  84.00 | credit_card | card_declined |          19482
 220.00 | credit_card | expired_card  |          18867
  92.00 | credit_card | card_declined |          15977
```

`JSON_VALUE` extrai um valor escalar já no tipo pedido; `JSON_EXISTS` testa um caminho:

```sql
SELECT JSON_VALUE(payload, '$.price' RETURNING numeric) AS price,
       JSON_VALUE(payload, '$.request.ip') AS ip,
       JSON_EXISTS(payload, '$.request') AS has_request
FROM audit_logs WHERE action = 'appointment.created' ORDER BY id LIMIT 2;
```
```
 price  |      ip       | has_request
--------+---------------+-------------
  75.00 | 187.22.34.217 | t
 106.00 | 112.32.59.172 | t
```

**jsonpath** é uma linguagem de consulta dentro do JSON. `@?` pergunta "o caminho encontra algo?":

```sql
SELECT count(*) FROM audit_logs WHERE payload @? '$.amount ? (@ > 500)';          -- 16239  (504 ms)
SELECT count(*) FROM audit_logs WHERE (payload ->> 'amount')::numeric > 500;      -- 16239  (352 ms)
```

Mesmo resultado. A comparação no jsonpath é numérica, sem o problema da seção 2.2. Para condições simples,
os operadores clássicos são mais diretos (e aqui, mais rápidos); jsonpath brilha com arrays e filtros
aninhados (`'$.items[*] ? (@.qty > 2 && @.sku like_regex "^A")'`).

---

## 3. Indexando JSONB

### 3.1 GIN: um índice para o documento inteiro

Sem índice, buscar pagamentos recusados por cartão vencido varre os 3,8 milhões de eventos:

```sql
SET max_parallel_workers_per_gather = 0;   -- para comparar planos simples
EXPLAIN (ANALYZE, BUFFERS) SELECT count(*) FROM audit_logs WHERE payload @> '{"error_code": "expired_card"}';
```
```
 Aggregate  (cost=149138.85..149138.86 rows=1 width=8) (actual time=864.969..864.971 rows=1.00 loops=1)
   ->  Seq Scan on audit_logs  (cost=0.00..149138.25 rows=240 width=0) (actual time=20.170..863.474 rows=16629.00 loops=1)
         Filter: (payload @> '{"error_code": "expired_card"}'::jsonb)
         Rows Removed by Filter: 3790664
         Buffers: shared hit=15973 read=85500
 Execution Time: 864.999 ms
```

`@>` é **contém**: "o payload contém `{"error_code": "expired_card"}`?". Um índice GIN guarda, para cada chave e
cada valor de todos os documentos, a lista das linhas que o contêm (um *índice invertido*, como o índice
remissivo de um livro):

```sql
SET maintenance_work_mem = '256MB';
CREATE INDEX audit_logs_payload_idx ON audit_logs USING gin (payload);   -- 12,1 s
SELECT pg_size_pretty(pg_relation_size('audit_logs_payload_idx'));      -- 176 MB
```
```
-- 2ª execução (cache quente)
 Aggregate  (cost=964.63..964.64 rows=1 width=8) (actual time=21.684..21.686 rows=1.00 loops=1)
   Buffers: shared hit=14125
   ->  Bitmap Heap Scan on audit_logs  (cost=39.85..964.04 rows=239 width=0) (actual time=5.373..21.044 rows=16629.00 loops=1)
         Recheck Cond: (payload @> '{"error_code": "expired_card"}'::jsonb)
         Heap Blocks: exact=14090
         ->  Bitmap Index Scan on audit_logs_payload_idx  (cost=0.00..39.79 rows=239 width=0) (actual time=3.193..3.194 rows=16629.00 loops=1)
               Index Cond: (payload @> '{"error_code": "expired_card"}'::jsonb)
               Buffers: shared hit=35
 Execution Time: 21.718 ms
```

865 ms → 22 ms. O mesmo índice atende **qualquer** chave e valor, sem saber de antemão o que será buscado:

| Consulta | Plano | Linhas | Tempo |
|---|---|---:|---:|
| `payload @> '{"method": "cash"}'` | Bitmap (GIN) | 93.297 | 376 ms (1ª execução) |
| `payload ? 'error_code'` | Bitmap (GIN) | 49.710 | 360 ms (1ª execução) |
| `payload ->> 'error_code' = 'expired_card'` | **Seq Scan** | 16.629 | 721 ms |
| `payload @? '$.amount ? (@ > 500)'` | **Seq Scan** | 16.239 | 1.054 ms |

Os dois últimos não usam o GIN: ele responde a **operadores** específicos (`@>`, `?`, `?|`, `?&`, `@?` e `@@`
com jsonpath de igualdade), não a expressões como `->> ... =`, nem a comparações de intervalo (`> 500`).
**Escreva a consulta no formato que o índice entende**: `payload @> '{"error_code": "expired_card"}'` em vez de
`payload ->> 'error_code' = 'expired_card'`.

> Na 1ª execução depois de criar o índice, o plano mostrou `Buffers: shared hit=21 read=14104 written=13904`:
> o processo precisou **gravar** páginas sujas do índice recém-criado para abrir espaço no cache. É o
> `written` do `BUFFERS` (módulo 03) que costuma aparecer em consultas de leitura logo depois de cargas grandes.

### 3.2 `jsonb_path_ops`: menor, só para `@>`

```sql
CREATE INDEX audit_logs_payload_path_idx ON audit_logs USING gin (payload jsonb_path_ops);   -- 7,3 s
SELECT pg_size_pretty(pg_relation_size('audit_logs_payload_path_idx'));                    -- 142 MB
```

| Operator class | Tamanho | Build | Suporta |
|---|---:|---:|---|
| `jsonb_ops` (padrão) | 176 MB | 12,1 s | `@>`, `?`, `?|`, `?&`, `@?`, `@@` |
| `jsonb_path_ops` | 142 MB | 7,3 s | `@>`, `@?`, `@@` |

`jsonb_path_ops` indexa o **caminho até cada valor** (um hash de `error_code → expired_card`), não chaves
soltas. Fica menor e geralmente mais rápido para `@>`, mas não responde "a chave existe?":

```sql
DROP INDEX audit_logs_payload_idx;   -- fica só o jsonb_path_ops
EXPLAIN (COSTS OFF) SELECT count(*) FROM audit_logs WHERE payload ? 'error_code';
```
```
 Aggregate
   ->  Seq Scan on audit_logs
         Filter: (payload ? 'error_code'::text)
```

### 3.3 Quando a chave é sempre a mesma: B-tree de expressão

Se a aplicação filtra sempre pelo mesmo campo do mesmo tipo de evento, um índice B-tree **de expressão** e
**parcial** (módulo 02) é ordens de grandeza menor:

```sql
CREATE INDEX audit_logs_failed_error_code_idx ON audit_logs ((payload ->> 'error_code')) WHERE action = 'payment.failed';
SELECT pg_size_pretty(pg_relation_size('audit_logs_failed_error_code_idx'));   -- 360 kB
```
```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*) FROM audit_logs WHERE action = 'payment.failed' AND payload ->> 'error_code' = 'expired_card';
```
```
-- 2ª execução
 Aggregate  (cost=905.45..905.46 rows=1 width=8) (actual time=29.858..29.860 rows=1.00 loops=1)
   Buffers: shared hit=14106
   ->  Bitmap Heap Scan on audit_logs  (cost=6.09..904.87 rows=232 width=0) (actual time=8.643..28.404 rows=16629.00 loops=1)
         Recheck Cond: (((payload ->> 'error_code'::text) = 'expired_card'::text) AND (action = 'payment.failed'::text))
         Heap Blocks: exact=14090
         ->  Bitmap Index Scan on audit_logs_failed_error_code_idx  (cost=0.00..6.03 rows=232 width=0) (actual time=3.508..3.508 rows=16629.00 loops=1)
               Index Cond: ((payload ->> 'error_code'::text) = 'expired_card'::text)
               Buffers: shared hit=16
 Execution Time: 29.909 ms
```

O mesmo desempenho do GIN (20–30 ms, porque o custo está em visitar as mesmas 14.090 páginas da tabela) com um
índice **500 vezes menor** (360 kB × 176 MB), que só cresce com falhas de pagamento, e não a cada evento.

| | GIN no documento | B-tree de expressão |
|---|---|---|
| Consultas atendidas | qualquer chave/valor, ad hoc | uma expressão específica |
| Operadores | `@>`, `?`, jsonpath | `=`, `<`, `>`, `BETWEEN`, `ORDER BY` |
| Tamanho / custo de escrita | grande, toda escrita atualiza várias entradas | pequeno (ainda mais se parcial) |

**As estimativas.** Repare em `rows=232` (real: 16.629). O planner multiplicou P(`action = 'payment.failed'`) ≈
1,3% por P(`error_code = 'expired_card'`) ≈ 0,44%, como se fossem independentes. Mas `error_code` **só existe**
em falhas. É o problema de colunas correlacionadas do módulo 03 (seção 6.4), agora dentro de um JSON. Para `@>`,
o planner não tem estatística por chave: na execução acima estimou 239; depois de um novo `ANALYZE`, 24.334.
Estimativas de JSONB são aproximações grosseiras; confira com `EXPLAIN ANALYZE` quando o plano importar.

---

## 4. Alterando JSONB

`jsonb` é imutável: toda "alteração" gera um documento novo, que substitui o anterior. As funções e operadores
montam esse documento novo:

```sql
BEGIN;
UPDATE audit_logs
SET payload = jsonb_set(payload, '{request,ip}', '"0.0.0.0"')
WHERE id = (SELECT min(id) FROM audit_logs WHERE action = 'appointment.created')
RETURNING payload;
```
```
 {"price": 75.00, "source": "web", "request": {"ip": "0.0.0.0", "user_agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/131.0"}, "staff_id": 1070, "starts_at": "2025-01-01T09:00:00-03:00", "service_id": 770}
```

`||` junta (sobrescrevendo chaves iguais) e `-` remove uma chave. Combinados, cuidado com a precedência:

```sql
UPDATE audit_logs SET payload = payload || '{"reviewed": true, "source": "support"}' - 'price' WHERE ...;
```
```
ERROR:  operator is not unique: unknown - unknown
DETAIL:  Could not choose a best candidate operator.
```

O `-` foi aplicado primeiro, entre duas strings sem tipo. O erro abortou a transação (módulo 04), então
recomece e use parênteses:

```sql
ROLLBACK;
BEGIN;
UPDATE audit_logs
SET payload = (payload || '{"reviewed": true, "source": "support"}') - 'price'
WHERE id = (SELECT min(id) FROM audit_logs WHERE action = 'appointment.created')
RETURNING payload;
```
```
 {"source": "support", "request": {"ip": "187.22.34.217", "user_agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/131.0"}, "reviewed": true, "staff_id": 1070, "starts_at": "2025-01-01T09:00:00-03:00", "service_id": 770}
```

`source` foi sobrescrito, `reviewed` entrou e `price` saiu (o `ip` é o original: o `jsonb_set` foi desfeito
pelo `ROLLBACK`). `#-` remove por caminho:

```sql
UPDATE audit_logs
SET payload = payload #- '{request,user_agent}'
WHERE id = (SELECT min(id) FROM audit_logs WHERE action = 'appointment.created')
RETURNING payload;
ROLLBACK;
```
```
 {"source": "support", "request": {"ip": "187.22.34.217"}, "reviewed": true, "staff_id": 1070, "starts_at": "2025-01-01T09:00:00-03:00", "service_id": 770}
```

Como o documento inteiro é regravado, JSONs grandes atualizados com frequência (um contador dentro de um JSON de
50 kB) geram muito WAL e muitas versões mortas (módulo 10). Campos que mudam muito merecem uma coluna própria.

---

## 5. Full-text search

### 5.1 Por que não `LIKE`

```sql
SELECT count(*) FILTER (WHERE notes LIKE '%alergia%')  AS like_lower,
       count(*) FILTER (WHERE notes ILIKE '%alergia%') AS ilike,
       count(*) FILTER (WHERE notes ILIKE '%amonia%')  AS ilike_no_accent
FROM appointments;
```
```
 like_lower | ilike | ilike_no_accent
------------+-------+-----------------
      23397 | 38359 |               0
```

`LIKE` diferencia maiúsculas ("Alergia a amônia..." fica de fora); `ILIKE` resolve isso, mas não entende
**acentos** (quem digita "amonia" não acha "amônia"), nem **variações** da palavra ("aulas" × "aula"), e
`'%...%'` não usa índice B-tree. Full-text search trata o texto como **palavras normalizadas**.

### 5.2 `tsvector` e `tsquery`

```sql
SELECT to_tsvector('portuguese', 'Alergia a amônia, usar tinta sem amônia') AS pt,
       to_tsvector('simple', 'Alergia a amônia, usar tinta sem amônia') AS simple;
```
```
                   pt                   |                          simple
----------------------------------------+-----------------------------------------------------------
 'alerg':1 'amôn':3,7 'tint':5 'usar':4 | 'a':2 'alergia':1 'amônia':3,7 'sem':6 'tinta':5 'usar':4
```

Um `tsvector` é a lista de **lexemas** (palavras reduzidas ao radical, *stemming*) com as posições. A
configuração `portuguese` remove *stopwords* ("a", "sem") e reduz "alergia" a `alerg`; a `simple` só passa
para minúsculas. Uma `tsquery` passa pela mesma normalização, e `@@` testa se o documento atende à busca:

```sql
SELECT to_tsvector('portuguese', 'Aluna gestante, segundo trimestre') @@ to_tsquery('portuguese', 'gestantes') AS plural,
       to_tsvector('portuguese', 'Prefere aulas pela manhã') @@ to_tsquery('portuguese', 'aula') AS singular,
       to_tsvector('portuguese', 'Paciente com alergia a dipirona') @@ to_tsquery('portuguese', 'alergias & dipirona') AS and_,
       to_tsvector('portuguese', 'Paciente com alergia a dipirona') @@ to_tsquery('portuguese', 'alergia & !dipirona') AS not_;
```
```
 plural | singular | and_ | not_
--------+----------+------+------
 t      | t        | t    | f
```

Para montar a `tsquery` a partir do que o usuário digita, use as funções tolerantes, nunca `to_tsquery` com
texto livre:

```sql
SELECT plainto_tsquery('portuguese', 'alergia a amônia') AS plain,
       phraseto_tsquery('portuguese', 'tinta sem amônia') AS phrase,
       websearch_to_tsquery('portuguese', 'alergia -dipirona "sem amônia"') AS websearch,
       websearch_to_tsquery('portuguese', 'joelho or lombar') AS web_or;
```
```
      plain       |      phrase       |           websearch           |      web_or
------------------+-------------------+-------------------------------+------------------
 'alerg' & 'amôn' | 'tint' <2> 'amôn' | 'alerg' & !'dipiron' & 'amôn' | 'joelh' | 'lomb'
```
```sql
SELECT to_tsquery('portuguese', 'alergia & dipirona &');
```
```
ERROR:  no operand in tsquery: "alergia & dipirona &"
```

`websearch_to_tsquery` aceita a sintaxe de buscadores (`-palavra`, `"frase"`, `or`) e nunca dá erro de sintaxe.
`<2>` na busca por frase é "a 2 posições de distância" (a stopword "sem" ocupava a posição do meio).

```sql
SELECT count(*) FILTER (WHERE to_tsvector('portuguese', notes) @@ websearch_to_tsquery('portuguese', 'alergia')) AS alergia,
       count(*) FILTER (WHERE to_tsvector('portuguese', notes) @@ websearch_to_tsquery('portuguese', 'alergia -dipirona')) AS alergia_not_dipirona,
       count(*) FILTER (WHERE to_tsvector('portuguese', notes) @@ websearch_to_tsquery('portuguese', 'amonia')) AS amonia_no_accent
FROM appointments WHERE notes IS NOT NULL;
```
```
 alergia | alergia_not_dipirona | amonia_no_accent
---------+----------------------+------------------
   38359 |                14962 |                0
```

Maiúsculas resolvidas (38.359, como o `ILIKE`), mas "amonia" sem acento ainda não acha nada: o stemmer gera
`amôn`, com acento.

### 5.3 Ignorando acentos: `unaccent`

```sql
CREATE EXTENSION unaccent;
SELECT unaccent('Recuperação de lesão no joelho, amônia');   -- Recuperacao de lesao no joelho, amonia

CREATE TEXT SEARCH CONFIGURATION pt_unaccent (COPY = portuguese);
ALTER TEXT SEARCH CONFIGURATION pt_unaccent
  ALTER MAPPING FOR hword, hword_part, word WITH unaccent, portuguese_stem;

SELECT to_tsvector('pt_unaccent', 'Alergia a amônia, usar tinta sem amônia');
-- 'alerg':1 'amon':3,7 'tint':5 'usar':4
```

A configuração nova passa cada palavra primeiro pelo `unaccent` e depois pelo stemmer do português. Com ela,
acento deixa de importar nos dois lados:

```
 amonia | amonia_accent | pressao
--------+---------------+---------
  14962 |         14962 |   23375
```

### 5.4 Índice GIN para texto

As contagens acima levaram ~3,3 s: `to_tsvector` foi recalculado para cada uma das 316 mil notas, em cada
contagem. Um
índice GIN de expressão guarda os lexemas prontos. Primeiro, um erro comum:

```sql
CREATE INDEX appointments_notes_fts_bad ON appointments USING gin (to_tsvector(notes));
```
```
ERROR:  functions in index expression must be marked IMMUTABLE
```

`to_tsvector(notes)` sem configuração usa o parâmetro `default_text_search_config`, que pode mudar por sessão:
o mesmo texto geraria lexemas diferentes, e o índice ficaria inconsistente. Com a configuração explícita:

```sql
CREATE INDEX appointments_notes_fts_idx ON appointments USING gin (to_tsvector('pt_unaccent', notes));   -- 1,6 s, 4.512 kB
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*) FROM appointments
WHERE to_tsvector('pt_unaccent', notes) @@ websearch_to_tsquery('pt_unaccent', 'joelho');
```
```
-- sem índice
 Finalize Aggregate (...) (actual time=998.424..1001.602 rows=1.00 loops=1)
   ->  Gather (...)
         ->  Parallel Seq Scan on appointments (...) (actual time=1.496..990.103 rows=6601.33 loops=3)
               Filter: (to_tsvector('pt_unaccent'::regconfig, notes) @@ '''joelh'''::tsquery)
 Execution Time: 1001.685 ms

-- com índice (2ª execução)
 Aggregate  (cost=15233.47..15233.48 rows=1 width=8) (actual time=25.648..25.651 rows=1.00 loops=1)
   Buffers: shared hit=12842
   ->  Bitmap Heap Scan on appointments  (cost=66.57..15217.62 rows=6340 width=0) (actual time=4.618..24.357 rows=19804.00 loops=1)
         Recheck Cond: (to_tsvector('pt_unaccent'::regconfig, notes) @@ '''joelh'''::tsquery)
         Heap Blocks: exact=12834
         ->  Bitmap Index Scan on appointments_notes_fts_idx  (cost=0.00..64.99 rows=6340 width=0) (actual time=2.420..2.421 rows=19804.00 loops=1)
               Index Cond: (to_tsvector('pt_unaccent'::regconfig, notes) @@ '''joelh'''::tsquery)
               Buffers: shared hit=8
 Execution Time: 25.685 ms
```

1 s → 26 ms, com um índice de 4,5 MB (as notas têm poucas palavras distintas). A consulta precisa repetir a
**mesma expressão** do índice, inclusive a configuração:

```sql
EXPLAIN (COSTS OFF)
SELECT count(*) FROM appointments
WHERE to_tsvector('portuguese', notes) @@ websearch_to_tsquery('portuguese', 'joelho');
```
```
 Finalize Aggregate
   ->  Gather
         ->  Partial Aggregate
               ->  Parallel Seq Scan on appointments
                     Filter: (to_tsvector('portuguese'::regconfig, notes) @@ '''joelh'''::tsquery)
```

### 5.5 Coluna gerada, pesos e ranking

Para buscar em várias colunas com relevância diferente, uma **coluna gerada** guarda o `tsvector` pronto (sem
repetir a expressão em cada consulta) e `setweight` marca de onde veio cada palavra:

```sql
ALTER TABLE services ADD COLUMN search tsvector GENERATED ALWAYS AS (
  setweight(to_tsvector('pt_unaccent', name), 'A') ||
  setweight(to_tsvector('pt_unaccent', coalesce(description, '')), 'B')
) STORED;
CREATE INDEX services_search_idx ON services USING gin (search);

SELECT name, description, search FROM services WHERE id = 1;
```
```
          name          |             description              |                         search
------------------------+--------------------------------------+---------------------------------------------------------
 Consulta clínica geral | Consulta de rotina com clínico geral | 'clinic':2A,8B 'consult':1A,4B 'geral':3A,9B 'rotin':6B
```

`ts_rank` pontua cada resultado (palavras com peso A valem mais que B) e `ts_headline` destaca o trecho
encontrado:

```sql
SELECT s.name, s.description,
       round(ts_rank(s.search, q)::numeric, 4) AS rank,
       ts_headline('pt_unaccent', s.name || ' — ' || coalesce(s.description, ''), q,
                   'StartSel=[, StopSel=]') AS headline
FROM services s, websearch_to_tsquery('pt_unaccent', 'pele') AS q
WHERE s.tenant_id = 1 AND s.search @@ q
ORDER BY rank DESC, s.name;
```
```
          name          |              description              |  rank  |                           headline
------------------------+---------------------------------------+--------+--------------------------------------------------------------
 Limpeza de pele        | Limpeza de pele profunda com extração | 0.6687 | Limpeza de [pele] — Limpeza de [pele] profunda com extração
 Consulta dermatológica | Avaliação de pele, cabelo e unhas     | 0.2432 | Consulta dermatológica — Avaliação de [pele], cabelo e unhas
```

Numa barbearia (tenant 8), buscando `barba or navalha`:

```
     name      |                  description                  |  rank
---------------+-----------------------------------------------+--------
 Barba         | Barba com toalha quente, navalha e hidratação | 0.4559
 Corte + barba | Combo de corte masculino e barba completa     | 0.3344
 Sobrancelha   | Design de sobrancelha masculina na navalha    | 0.1216
```

"Barba" tem as duas palavras e uma delas no nome (peso A); "Sobrancelha" só tem "navalha" na descrição.

`ts_headline` é caro (reprocessa o texto original): aplique-o só às linhas já filtradas e limitadas, nunca à
tabela toda.

### 5.6 Nomes e erros de digitação: `pg_trgm`

Full-text search trabalha com palavras de um idioma. Para **nomes** ("Olivera" em vez de "Oliveira") e buscas
por pedaço ("nascim"), a ferramenta é `pg_trgm`, que quebra o texto em trigramas (sequências de 3 letras):

```sql
CREATE EXTENSION pg_trgm;
SELECT show_trgm('Oliveira');
-- {"  o"," ol",eir,ira,ive,liv,oli,"ra ",vei}
SELECT similarity('Oliveira', 'Olivera') AS sim_typo, similarity('Oliveira', 'Silveira') AS sim_other;
-- 0.54545456 | 0.2857143
```

Um índice GIN de trigramas torna `ILIKE '%...%'` indexável:

```sql
EXPLAIN (ANALYZE, BUFFERS) SELECT count(*) FROM customers WHERE name ILIKE '%nascim%';   -- sem paralelismo
```
```
-- sem índice
 Seq Scan on customers  (...) (actual time=0.020..81.308 rows=4000.00 loops=1)
   Filter: (name ~~* '%nascim%'::text)
 Execution Time: 81.524 ms

-- CREATE INDEX customers_name_trgm_idx ON customers USING gin (name gin_trgm_ops);   -- 337 ms, 5.000 kB
 Bitmap Heap Scan on customers  (...) (actual time=1.188..5.969 rows=4000.00 loops=1)
   Recheck Cond: (name ~~* '%nascim%'::text)
   ->  Bitmap Index Scan on customers_name_trgm_idx  (...)
         Index Cond: (name ~~* '%nascim%'::text)
 Execution Time: 6.170 ms
```

E busca por semelhança, tolerante a erros (`%` = similaridade acima de `pg_trgm.similarity_threshold`, padrão
0,3; `<%` compara com a palavra mais parecida dentro do texto):

```sql
SELECT name, round(similarity(name, 'Gabriela Olivera')::numeric, 3) AS sim
FROM customers
WHERE tenant_id = 2 AND name % 'Gabriela Olivera'
ORDER BY sim DESC, name
LIMIT 5;
```
```
       name        |  sim
-------------------+-------
 Gabriela Oliveira | 0.750
 Gabriela Moreira  | 0.417
 Gabriela Moreira  | 0.417
 Gabriela Gomes    | 0.409
 Gabriela Lima     | 0.409
```
```sql
SELECT name, round(word_similarity('olivera', name)::numeric, 3) AS wsim
FROM customers
WHERE tenant_id = 2 AND 'olivera' <% name
ORDER BY wsim DESC, name
LIMIT 5;
```
```
       name       | wsim
------------------+-------
 Laura Oliveira   | 0.750
 Amanda Oliveira  | 0.625
 Ana Oliveira     | 0.625
 Beatriz Oliveira | 0.625
 Bruno Oliveira   | 0.625
```

| Necessidade | Ferramenta |
|---|---|
| Texto em linguagem natural (observações, descrições, artigos) | full-text (`tsvector`, GIN) |
| Nomes, códigos, e-mails; busca por pedaço; erros de digitação | `pg_trgm` (GIN `gin_trgm_ops`) |
| Busca por significado ("dor nas costas" ≈ "lombalgia") | embeddings (módulo 13) |

---

## 6. Armadilhas comuns

1. Comparar `->>` (texto) com números (2.2).
2. Confundir chave ausente com `null` do JSON (2.3).
3. Escrever `payload ->> 'k' = 'v'` esperando usar o GIN: use `@>` (3.1).
4. GIN no documento inteiro de uma tabela enorme quando só uma chave é consultada: um B-tree de expressão
   parcial custa uma fração (3.3).
5. Esquecer parênteses ao combinar `||` e `-` (4).
6. Guardar em JSON um campo que muda o tempo todo: cada alteração regrava o documento (4).
7. `to_tsvector` sem configuração em índice (erro de `IMMUTABLE`), ou consulta com configuração diferente da do
   índice (5.4).
8. `to_tsquery` com texto digitado pelo usuário: use `websearch_to_tsquery` (5.2).
9. Esquecer acentos em português (5.3).
10. `ts_headline` sobre milhares de linhas (5.5).

## 7. Desfazendo o que este módulo criou

```sql
DROP INDEX IF EXISTS audit_logs_payload_idx, audit_logs_payload_path_idx, audit_logs_failed_error_code_idx,
                     appointments_notes_fts_idx, services_search_idx, customers_name_trgm_idx;
ALTER TABLE services DROP COLUMN IF EXISTS search;
DROP TEXT SEARCH CONFIGURATION IF EXISTS pt_unaccent;
DROP EXTENSION IF EXISTS unaccent;
DROP EXTENSION IF EXISTS pg_trgm;
```

As alterações de `payload` (seção 4) terminaram em `ROLLBACK`.

## 8. Documentação oficial

- [JSON types](https://www.postgresql.org/docs/current/datatype-json.html) (inclui indexação GIN e
  `jsonb_path_ops`) · [JSON functions and operators](https://www.postgresql.org/docs/current/functions-json.html)
  (operadores, jsonpath, `JSON_TABLE`)
- [Full text search](https://www.postgresql.org/docs/current/textsearch.html) ·
  [Controlling text search (ranking, headline)](https://www.postgresql.org/docs/current/textsearch-controls.html) ·
  [Configuration example](https://www.postgresql.org/docs/current/textsearch-configuration.html)
- [unaccent](https://www.postgresql.org/docs/current/unaccent.html) ·
  [pg_trgm](https://www.postgresql.org/docs/current/pgtrgm.html)
- [GIN indexes](https://www.postgresql.org/docs/current/gin.html) ·
  [Generated columns](https://www.postgresql.org/docs/current/ddl-generated-columns.html)

## 9. Exercícios

[exercises/06-jsonb-full-text-search.md](../exercises/06-jsonb-full-text-search.md) · soluções em
[exercises/solutions/06-jsonb-full-text-search.md](../exercises/solutions/06-jsonb-full-text-search.md)
