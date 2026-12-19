# Módulo 03 — EXPLAIN ANALYZE

Como ler um plano de execução: tipos de scan, algoritmos de join, custos, memória, `BUFFERS` e as estatísticas
que o planner usa para decidir. Tudo sobre as tabelas do [modelo central](../00-schema.md).

**Antes de começar:**

```bash
docker compose exec db psql -U postgres -d lab -f /sql/reset.sql
```

> **Sobre os números.** Tempos variam com a máquina e até entre execuções na mesma máquina. Para comparar,
> olhe `Buffers`, `rows` e o formato do plano. **As estimativas (`rows=` da parte `cost`) podem diferir um pouco
> das suas**: o `ANALYZE` lê uma *amostra aleatória* da tabela, então as estatísticas mudam levemente a cada
> reset (seção 6). Planos curtos aparecem inteiros; nos longos, `...` marca cortes.

> **Depende de versão:** `rows=` fracionário (`rows=39.67`) e `Index Searches` existem a partir do
> **PostgreSQL 18**, e o `BUFFERS` passou a ser padrão no `EXPLAIN ANALYZE` também no 18. As opções
> `SERIALIZE` e `MEMORY` existem desde o 17, `GENERIC_PLAN` desde o 16 e a estatística de spill do
> HashAggregate (`Disk Usage`) desde o 13.

---

## 1. EXPLAIN × EXPLAIN ANALYZE e a anatomia de um nó

A grosso modo: `EXPLAIN` mostra o que o planner **pretende** fazer e quanto ele **acha** que vai custar.
`EXPLAIN ANALYZE` **executa** a consulta e acrescenta o que **realmente** aconteceu. Ler um plano é,
principalmente, comparar as duas coisas.

```sql
EXPLAIN SELECT * FROM customers WHERE tenant_id = 2;
```
```
 Seq Scan on customers  (cost=0.00..4211.14 rows=968 width=88)
   Filter: (tenant_id = 2)
```

| Campo | Significado |
|---|---|
| `Seq Scan on customers` | tipo do nó (operação) e tabela |
| `cost=0.00..4211.14` | custo de **início** (até a 1ª linha) .. custo **total**, em unidades arbitrárias |
| `rows=968` | linhas que o planner **estima** que o nó vai devolver |
| `width=88` | tamanho médio estimado de cada linha, em bytes |
| `Filter` | condição aplicada a cada linha lida (as que falham são descartadas) |

### 1.1 De onde vem o custo

O custo não está em milissegundos; ele é uma soma ponderada de páginas lidas e linhas processadas, com pesos
configuráveis:

| Parâmetro | Padrão | Custo de... |
|---|---:|---|
| `seq_page_cost` | 1 | ler uma página em sequência |
| `random_page_cost` | 4 | ler uma página fora de ordem (acesso aleatório) |
| `cpu_tuple_cost` | 0,01 | processar uma linha |
| `cpu_index_tuple_cost` | 0,005 | processar uma entrada de índice |
| `cpu_operator_cost` | 0,0025 | avaliar um operador ou função (ex.: o `=` do filtro) |

Para um seq scan, o custo é *páginas × 1 + linhas × 0,01* (+ *linhas × 0,0025* por operador do filtro). Com o
tamanho que o planner conhece (`pg_class`):

```sql
SELECT relpages, reltuples::bigint FROM pg_class WHERE relname = 'customers';
```
```
 relpages | reltuples
----------+-----------
     2227 |    158731
```

```sql
SELECT 2227 * 1.0 + 158731 * 0.01 AS seq_cost,
       2227 * 1.0 + 158731 * 0.01 + 158731 * 0.0025 AS seq_filter_cost;
```
```
 seq_cost | seq_filter_cost
----------+-----------------
  3814.31 |       4211.1375
```

Exatamente o `cost=0.00..3814.31` de `EXPLAIN SELECT * FROM customers` e o `4211.14` do plano com filtro. O
planner faz essa conta para cada alternativa (seq scan, cada índice, cada ordem e algoritmo de join) e escolhe
a mais barata. **Se as estimativas de entrada estão erradas, a escolha também fica.**

### 1.2 O que o ANALYZE acrescenta

```sql
EXPLAIN ANALYZE SELECT * FROM customers WHERE tenant_id = 2;
```
```
 Seq Scan on customers  (cost=0.00..4211.14 rows=968 width=88) (actual time=6.423..23.054 rows=988.00 loops=1)
   Filter: (tenant_id = 2)
   Rows Removed by Filter: 157743
   Buffers: shared read=2227
   I/O Timings: shared read=1.033
 Planning Time: 0.075 ms
 Execution Time: 23.131 ms
```

| Campo | Significado |
|---|---|
| `actual time=6.423..23.054` | ms até a 1ª linha .. ms até a última, **por execução do nó** |
| `rows=988.00` | linhas reais devolvidas, **média por execução** do nó |
| `loops=1` | quantas vezes o nó foi executado |
| `Rows Removed by Filter` | linhas lidas e descartadas pelo `Filter` |
| `Buffers` | páginas tocadas (seção 5) |
| `I/O Timings` | tempo esperando leitura (só com `track_io_timing = on`, ligado neste lab) |

Estimado 968, real 988: ótima estimativa. **A primeira pergunta diante de um plano lento é: onde o `rows`
estimado diverge muito do real?** O erro costuma começar ali.

### 1.3 Cuidado: ANALYZE executa de verdade

```sql
BEGIN;
EXPLAIN ANALYZE UPDATE services SET price = price * 2 WHERE tenant_id = 2;
SELECT name, price FROM services WHERE tenant_id = 2 ORDER BY id LIMIT 2;
ROLLBACK;
```
```
 Update on services  (cost=0.00..34.41 rows=0 width=0) (actual time=1.643..1.644 rows=0.00 loops=1)
   ->  Seq Scan on services  (cost=0.00..34.41 rows=5 width=22) (actual time=0.325..0.901 rows=4.00 loops=1)
         Filter: (tenant_id = 2)
 ...
        name        | price
--------------------+--------
 Pilates individual | 250.00      ← o preço dobrou de fato (era 125.00)
 Pilates em dupla   | 160.00
```

`EXPLAIN ANALYZE` de `INSERT`/`UPDATE`/`DELETE` **altera os dados**. Sempre entre `BEGIN` e `ROLLBACK`
(depois do `ROLLBACK`, os preços voltaram a 125.00 e 80.00).

### 1.4 Como ler a árvore

O plano é uma árvore: cada nó recebe linhas dos filhos (mais indentados) e entrega ao pai. Leia **de dentro
para fora, de cima para baixo**. Os tempos de um nó **incluem** os dos filhos. Quando `loops > 1`, `actual time`
e `rows` são **por loop**; o total é o valor × `loops` (seção 3.1).

---

## 2. Tipos de scan

| Nó | O que faz | Bom quando |
|---|---|---|
| `Seq Scan` | lê a tabela inteira, em ordem física | grande parte da tabela é necessária |
| `Index Scan` | percorre o índice e, para cada entrada, busca a linha no heap | poucas linhas, ou ordem do índice útil |
| `Index Only Scan` | responde só com o índice (visibility map permitindo) | colunas necessárias estão no índice |
| `Bitmap Index Scan` + `Bitmap Heap Scan` | coleta os ponteiros num bitmap, ordena por página e lê cada página uma vez | número intermediário de linhas espalhadas |

### 2.1 A mesma consulta, três tamanhos de intervalo

Com um índice em `starts_at`:

```sql
CREATE INDEX appointments_starts_at_idx ON appointments (starts_at);
EXPLAIN (ANALYZE, BUFFERS) SELECT id, price FROM appointments WHERE starts_at >= ... AND starts_at < ...;
```

| Intervalo | Linhas | Plano | Buffers | Tempo |
|---|---:|---|---:|---:|
| 1 hora (14/12 09h–10h) | 128 | Index Scan | 123 | 1,9 ms |
| 2 semanas (1–14/12) | 27.342 | Index Scan | 22.478 | 44,3 ms |
| 6 meses (15/06–14/12) | 344.749 | Index Scan | 292.647 | 434,2 ms |
| 6 meses, seq scan forçado | 344.749 | Seq Scan | 20.677 | 229,4 ms |

```
-- 6 meses
 Index Scan using appointments_starts_at_idx on appointments  (cost=0.43..14061.11 rows=345322 width=13) (actual time=0.082..413.848 rows=344749.00 loops=1)
   Index Cond: ((starts_at >= '2026-06-15 00:00:00-03'::timestamp with time zone) AND (starts_at < '2026-12-15 00:00:00-03'::timestamp with time zone))
   Buffers: shared hit=287488 read=5159
 Execution Time: 434.171 ms

-- 6 meses, com SET enable_indexscan = off; SET enable_bitmapscan = off;
 Seq Scan on appointments  (cost=0.00..39695.98 rows=345322 width=13) (actual time=158.197..221.753 rows=344749.00 loops=1)
   Filter: ((starts_at >= ...) AND (starts_at < ...))
   Rows Removed by Filter: 923183
   Buffers: shared hit=6975 read=13702
 Execution Time: 229.449 ms
```

Dois aprendizados:

1. **Buffers contam visitas, não páginas distintas.** O Index Scan de 6 meses fez 292 mil acessos a páginas
   numa tabela de 20.677 páginas: a mesma página é visitada várias vezes (uma por linha). Quase todos foram
   `hit` (cache), mas cada acesso custa CPU.
2. O planner errou aqui: estimou o Index Scan em 14.061 contra 39.696 do seq scan, mas na prática ele foi
   quase 2× mais lento. O motivo é a próxima seção.

### 2.2 Correlação: a ordem física importa

```sql
SELECT attname, correlation FROM pg_stats
WHERE tablename = 'appointments' AND attname IN ('id', 'created_at', 'starts_at', 'tenant_id')
ORDER BY correlation DESC;
```
```
  attname   | correlation
------------+-------------
 id         |           1
 created_at |           1
 starts_at  |   0.9979528
 tenant_id  | 0.013727216
```

`correlation` mede o quanto a ordem física das linhas acompanha a ordem da coluna (1 = idêntica, 0 = aleatória).
O seed inseriu os agendamentos em ordem de `created_at`, que anda junto com `starts_at`. Para o planner,
correlação alta significa que o Index Scan vai ler páginas **em sequência**, e ele custeia essas leituras
quase como `seq_page_cost`. É por isso que estimou o Index Scan de 6 meses tão barato.

Agora uma coluna com correlação ~0, `tenant_id` (agendamentos de um tenant espalhados pela tabela inteira):

```sql
CREATE INDEX appointments_tenant_id_idx ON appointments (tenant_id);
```

| Consulta | Linhas | Plano | Heap Blocks | Tempo |
|---|---:|---|---:|---:|
| `tenant_id = 200` | 1.046 | Bitmap | 1.028 | 28,8 ms |
| `tenant_id = 2` | 8.850 | Bitmap | 7.120 | 66,4 ms |
| `tenant_id = 1` | 125.531 | Bitmap | 20.638 | 92,0 ms |
| `tenant_id = 1`, seq scan forçado | 125.531 | Seq Scan | (20.677 páginas) | 90,9 ms |

```
 Bitmap Heap Scan on appointments  (cost=17.64..3836.50 rows=1189 width=13) (actual time=1.470..28.644 rows=1046.00 loops=1)
   Recheck Cond: (tenant_id = 200)
   Heap Blocks: exact=1028
   Buffers: shared hit=358 read=676
   ->  Bitmap Index Scan on appointments_tenant_id_idx  (cost=0.00..17.34 rows=1189 width=0) (actual time=0.422..0.423 rows=1046.00 loops=1)
         Index Cond: (tenant_id = 200)
         Buffers: shared hit=6
```

As 1.046 linhas do tenant 200 estão em 1.028 páginas diferentes, quase uma por linha. Com dados espalhados, o
planner prefere o **bitmap**: primeiro o `Bitmap Index Scan` coleta todos os ponteiros, depois o
`Bitmap Heap Scan` lê as páginas **em ordem física**, cada uma uma vez só. No tenant 1, o bitmap tocou 20.638
das 20.677 páginas, e o seq scan empata (91–92 ms). O planner está na fronteira entre os dois, e acertou.

### 2.3 Index Only Scan

```sql
EXPLAIN (ANALYZE, BUFFERS) SELECT count(*) FROM appointments WHERE starts_at >= '2026-12-01' AND starts_at < '2026-12-15';
```
```
 Aggregate  (cost=695.89..695.90 rows=1 width=8) (actual time=2.766..2.768 rows=1.00 loops=1)
   Buffers: shared hit=27
   ->  Index Only Scan using appointments_starts_at_idx on appointments  (...) (actual time=0.030..1.813 rows=27342.00 loops=1)
         Index Cond: (...)
         Heap Fetches: 0
         Buffers: shared hit=27
 Execution Time: 2.804 ms
```

Para o mesmo intervalo de 2 semanas, o Index Scan que buscava `id, price` leu 22.478 buffers; o
`count(*)` não precisa de nenhuma coluna da tabela, então foram 27 páginas de índice. Ver módulo 02, seção 6.

### 2.4 Bitmap lossy: quando falta memória para o bitmap

O bitmap guarda um bit por linha enquanto couber em `work_mem`. Se não couber, ele passa a guardar um bit **por
página** (*lossy*), e cada linha da página precisa ser reconferida:

```sql
SET work_mem = '64kB';
EXPLAIN (ANALYZE, BUFFERS) SELECT id, price FROM appointments WHERE tenant_id = 2;
RESET work_mem;
```
```
 Gather  (...) (actual time=2.529..39.211 rows=8850.00 loops=1)
   Workers Planned: 2
   ->  Parallel Bitmap Heap Scan on appointments  (...) (actual time=0.810..29.736 rows=2950.00 loops=3)
         Recheck Cond: (tenant_id = 2)
         Rows Removed by Index Recheck: 124913
         Heap Blocks: exact=355 lossy=2365
 ...
```

`lossy=2365` páginas foram marcadas inteiras, e 124.913 linhas de outros tenants foram lidas e descartadas no
recheck (`Rows Removed by Index Recheck`). (Mudar `work_mem` também mudou o custo das alternativas, e o planner
ainda paralelizou o scan. Note `rows=2950.00 loops=3`: são 3 processos, média de 2.950 linhas cada.)

---

## 3. Algoritmos de join

```sql
CREATE INDEX appointments_customer_id_idx ON appointments (customer_id);
CREATE INDEX payments_appointment_id_idx ON payments (appointment_id);
```

| Algoritmo | Como funciona | Bom quando |
|---|---|---|
| Nested Loop | para cada linha de fora, procura as de dentro (idealmente por índice) | lado de fora pequeno |
| Hash Join | monta uma tabela hash com o lado menor, percorre o maior consultando o hash | junções grandes por igualdade, sem ordem útil |
| Merge Join | percorre os dois lados **já ordenados** pela chave, em paralelo | entradas já ordenadas (índice) ou ordem útil depois |

### 3.1 Nested Loop e a multiplicação por `loops`

Pagamentos dos agendamentos de um cliente:

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT a.starts_at, p.status, p.amount
FROM appointments a
JOIN payments p ON p.appointment_id = a.id
WHERE a.customer_id = 43776;
```
```
 Nested Loop  (cost=4.95..153.26 rows=10 width=17) (actual time=0.093..2.439 rows=106.00 loops=1)
   Buffers: shared hit=349 read=232
   ->  Bitmap Heap Scan on appointments a  (cost=4.52..51.80 rows=12 width=16) (actual time=0.065..0.590 rows=119.00 loops=1)
         Recheck Cond: (customer_id = 43776)
         ->  Bitmap Index Scan on appointments_customer_id_idx  (...)
   ->  Index Scan using payments_appointment_id_idx on payments p  (cost=0.43..8.45 rows=1 width=17) (actual time=0.014..0.015 rows=0.89 loops=119)
         Index Cond: (appointment_id = a.id)
         Index Searches: 119
         Buffers: shared hit=232 read=228
 Execution Time: 2.589 ms
```

O nó de dentro rodou **119 vezes** (`loops=119`), uma por agendamento, devolvendo em média 0,89 pagamento por
vez (106 no total; alguns agendamentos não têm pagamento). O tempo real gasto nele é
`0.015 ms × 119 ≈ 1,8 ms`, a maior parte dos 2,4 ms. **Ao procurar o nó caro, multiplique por `loops`.**

Repare na estimativa: 12 agendamentos estimados contra 119 reais. Esse cliente é muito mais frequente que a
média, e o planner não sabe (seção 6.3).

### 3.2 Hash Join

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT s.name, count(*)
FROM appointments a
JOIN services s ON s.id = a.service_id
WHERE a.tenant_id = 2
GROUP BY s.name;
```
```
 HashAggregate  (...) (actual time=60.921..60.927 rows=4.00 loops=1)
   Group Key: s.name
   Batches: 1  Memory Usage: 32kB
   ->  Hash Join  (cost=148.08..16204.66 rows=8580 width=16) (actual time=9.032..47.269 rows=8850.00 loops=1)
         Hash Cond: (a.service_id = s.id)
         ->  Bitmap Heap Scan on appointments a  (...) (actual time=7.969..39.944 rows=8850.00 loops=1)
               Recheck Cond: (tenant_id = 2)
         ->  Hash  (cost=32.96..32.96 rows=1296 width=24) (actual time=1.007..1.008 rows=1231.00 loops=1)
               Buckets: 2048  Batches: 1  Memory Usage: 87kB
               ->  Seq Scan on services s  (...) (actual time=0.265..0.741 rows=1231.00 loops=1)
 Execution Time: 61.021 ms
```

O nó `Hash` lê `services` inteira (1.231 linhas, 87 kB) e monta a tabela hash **uma vez**; depois cada um dos
8.850 agendamentos consulta o hash. `Batches: 1` significa que coube em `work_mem` (seção 4.3). Repare que o
`Hash` aparece como filho de baixo, mas é executado **primeiro**: o `Hash Join` precisa dele pronto antes de
ler o lado de cima.

Com tabelas grandes, o hash join pode ser **paralelo**: cada worker lê uma parte das duas tabelas, e o hash é
compartilhado.

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*), sum(p.amount)
FROM appointments a
JOIN payments p ON p.appointment_id = a.id
WHERE a.id <= 200000;
```
```
 Finalize Aggregate  (...) (actual time=443.209..461.731 rows=1.00 loops=1)
   ->  Gather  (...) (actual time=443.074..461.713 rows=3.00 loops=1)
         Workers Planned: 2
         Workers Launched: 2
         ->  Partial Aggregate  (...) (actual time=426.057..426.062 rows=1.00 loops=3)
               ->  Parallel Hash Join  (...) (actual time=78.273..412.836 rows=58437.33 loops=3)
                     Hash Cond: (p.appointment_id = a.id)
                     ->  Parallel Seq Scan on payments p  (...) (actual time=1.073..121.116 rows=363346.67 loops=3)
                     ->  Parallel Hash  (...) (actual time=70.902..70.903 rows=66666.67 loops=3)
                           Buckets: 262144  Batches: 1  Memory Usage: 9952kB
                           ->  Parallel Index Only Scan using appointments_pkey on appointments a  (...)
                                 Index Cond: (id <= 200000)
 Execution Time: 461.862 ms
```

`Gather` junta o trabalho de 2 workers + o processo principal (`loops=3`). `Partial Aggregate` soma dentro de
cada processo e `Finalize Aggregate` soma os parciais. Aqui `rows` é por processo: 58.437,33 × 3 = 175.312
pares agendamento-pagamento.

### 3.3 Merge Join

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT a.id, a.starts_at, p.status, p.amount
FROM appointments a
JOIN payments p ON p.appointment_id = a.id
ORDER BY a.id
LIMIT 10;
```
```
 Limit  (cost=1.57..2.58 rows=10 width=25) (actual time=0.130..0.193 rows=10.00 loops=1)
   Buffers: shared hit=8 read=8
   ->  Merge Join  (cost=1.57..109930.41 rows=1090040 width=25) (actual time=0.128..0.190 rows=10.00 loops=1)
         Merge Cond: (a.id = p.appointment_id)
         ->  Index Scan using appointments_pkey on appointments a  (...) (actual time=0.047..0.050 rows=12.00 loops=1)
         ->  Index Scan using payments_appointment_id_idx on payments p  (...) (actual time=0.021..0.072 rows=10.00 loops=1)
 Execution Time: 0.227 ms
```

Os dois índices entregam as linhas já ordenadas pela chave do join; o merge avança os dois lados como num
"zíper". Como a saída já sai em ordem de `a.id`, o `LIMIT 10` para depois de 10 linhas: o join "inteiro"
custaria 109.930, mas o `Limit` custa 2,58. O planner calcula o custo do `LIMIT` como a fração do custo total
necessária para produzir as primeiras linhas, por isso o custo de *início* de cada nó importa.

---

## 4. Memória: `work_mem`, sorts e hashes que vão para o disco

`work_mem` (padrão 4 MB) é o limite de memória de **cada** operação de sort ou hash, **por processo**. Quando a
operação não cabe, ela usa arquivos temporários (`temp read/written` em `Buffers`). Nos exemplos abaixo, o
paralelismo está desligado (`SET max_parallel_workers_per_gather = 0`) para isolar o efeito.

### 4.1 Sort

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, customer_id, starts_at FROM appointments WHERE tenant_id = 1 ORDER BY customer_id, starts_at;
```
```
-- work_mem = 4MB (padrão)
 Sort  (...) (actual time=799.180..814.595 rows=125531.00 loops=1)
   Sort Key: customer_id, starts_at
   Sort Method: external merge  Disk: 4184kB
   Buffers: shared hit=5129 read=15617, temp read=523 written=524
 Execution Time: 820.138 ms

-- SET work_mem = '64MB'
 Sort  (...) (actual time=496.540..543.528 rows=125531.00 loops=1)
   Sort Key: customer_id, starts_at
   Sort Method: quicksort  Memory: 7976kB
 Execution Time: 574.514 ms
```

`external merge Disk: 4184kB`: o sort precisou de ~8 MB, não coube em 4 MB e foi para disco. Com 64 MB,
`quicksort` em memória. Com `LIMIT`, o sort só precisa guardar as N melhores linhas:

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT id, customer_id, starts_at FROM appointments WHERE tenant_id = 1 ORDER BY price DESC LIMIT 10;
```
```
 Limit  (...) (actual time=452.025..452.029 rows=10.00 loops=1)
   ->  Sort  (...) (actual time=452.023..452.025 rows=10.00 loops=1)
         Sort Key: price DESC
         Sort Method: top-N heapsort  Memory: 26kB
```

### 4.2 Agregação: quando o planner foge do hash

`GROUP BY customer_id` sobre a tabela inteira (156.705 grupos):

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT customer_id, count(*), sum(price) FROM appointments GROUP BY customer_id;
```
```
-- work_mem = 4MB: o planner escolheu ler a tabela PELO ÍNDICE para receber as linhas já agrupadas
 GroupAggregate  (cost=0.43..118207.06 rows=103180 width=48) (actual time=0.099..11769.836 rows=156705.00 loops=1)
   Group Key: customer_id
   Buffers: shared hit=1039982 read=229039
   I/O Timings: shared read=2841.013
   ->  Index Scan using appointments_customer_id_idx on appointments  (...) (actual time=0.067..9568.845 rows=1267932.00 loops=1)
 Execution Time: 11836.846 ms

-- work_mem = 4MB, SET enable_indexscan = off: HashAggregate transbordando para o disco
 HashAggregate  (cost=117753.04..131424.94 rows=103180 width=48) (actual time=3351.193..4495.557 rows=156705.00 loops=1)
   Group Key: customer_id
   Planned Partitions: 4  Batches: 21  Memory Usage: 8249kB  Disk Usage: 40448kB
   Buffers: shared hit=16212 read=4465, temp read=6193 written=9978
   ->  Seq Scan on appointments  (...)
 Execution Time: 4514.894 ms

-- SET work_mem = '64MB'
 HashAggregate  (cost=42865.81..44155.56 rows=103180 width=48) (actual time=2254.611..2412.369 rows=156705.00 loops=1)
   Group Key: customer_id
   Batches: 1  Memory Usage: 65553kB
   Buffers: shared hit=16184 read=4493
   ->  Seq Scan on appointments  (...)
 Execution Time: 2428.627 ms
```

Com pouca memória, o hash precisaria transbordar, e o planner achou mais barato ler 1,27 milhão de linhas pelo
índice (já ordenadas por cliente). Foram **1,27 milhão de acessos a páginas e 11,8 s**, 2,6× pior que o hash
com spill e 4,9× pior que o hash em memória. Dois erros se somaram: o planner estimou 103.180 grupos (são
156.705, seção 6.3) e subestimou o custo do acesso aleatório pelo índice (a correlação de `customer_id` é baixa, ~0,08).

> Os tempos desta seção variaram bastante entre execuções na mesma máquina. Numa execução anterior, o hash
> com spill e o hash em memória ficaram muito mais próximos (1,3 s × 1,4 s), porque os arquivos temporários
> cabiam no cache do SO. O sinal estável é `temp read/written`: quando aparece, a operação foi para o disco.

### 4.3 Hash Join em lotes (batches)

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*) FROM payments p JOIN appointments a ON a.id = p.appointment_id WHERE a.status = 'completed';
```
```
-- work_mem = 4MB
 Aggregate  (...) (actual time=2600.551..2600.556 rows=1.00 loops=1)
   Buffers: shared hit=16166 read=15683, temp read=6228 written=6228
   ->  Hash Join  (...)
         Hash Cond: (p.appointment_id = a.id)
         ->  Seq Scan on payments p  (...)
         ->  Hash  (...) (actual time=844.023..844.025 rows=990605.00 loops=1)
               Buckets: 262144  Batches: 8  Memory Usage: 6895kB
 Execution Time: 2600.664 ms

-- SET work_mem = '64MB'
         ->  Hash  (...) (actual time=582.696..582.697 rows=990605.00 loops=1)
               Buckets: 1048576  Batches: 1  Memory Usage: 46888kB
 Execution Time: 1426.416 ms
```

`Batches: 8`: o hash de 990 mil agendamentos não coube, então as duas tabelas foram particionadas em 8 lotes
gravados em disco e processados um de cada vez. Com memória suficiente, ficou 1 lote, e o tempo caiu
quase pela metade.

**Por que não aumentar `work_mem` para 1 GB e pronto?** Porque o limite vale por operação e por processo: uma
consulta com 3 hashes e 2 sorts, em 100 conexões simultâneas, pode usar 5 × 100 × `work_mem`. O caminho seguro
é aumentar por sessão ou transação (`SET LOCAL work_mem = '256MB'`) para os relatórios que precisam, ou por
role (`ALTER ROLE reports SET work_mem = ...`).

---

## 5. BUFFERS: cache do Postgres, cache do SO e o ring buffer

| Campo | Significado |
|---|---|
| `shared hit` | página encontrada no cache do Postgres (`shared_buffers`, 128 MB neste lab) |
| `shared read` | página pedida ao sistema operacional, que pode vir do **cache do SO** ou do disco |
| `shared dirtied` / `written` | páginas modificadas / gravadas por este processo |
| `temp read` / `written` | arquivos temporários (sorts e hashes que não couberam em `work_mem`) |

Depois de reiniciar o container (`docker compose restart db`), o cache do Postgres fica vazio:

```sql
EXPLAIN (ANALYZE, BUFFERS) SELECT count(*) FROM customers;   -- 2 vezes
```
```
-- 1ª
   Buffers: shared read=2227
   I/O Timings: shared read=1.575
 Execution Time: 14.934 ms
-- 2ª
   Buffers: shared hit=2227
 Execution Time: 8.980 ms
```

`read=2227` com só 1,6 ms de I/O: as páginas vieram do cache do **SO** (o restart do container não o limpa).
`shared read` não quer dizer "leu do disco"; `I/O Timings` mostra quanto custou.

Agora uma tabela maior que o cache, `audit_logs` (793 MB):

```sql
EXPLAIN (ANALYZE, BUFFERS) SELECT count(*) FROM audit_logs WHERE action = 'payment.refunded';   -- 2 vezes
```
```
-- 1ª
   Buffers: shared read=101473
   I/O Timings: shared read=107.843
 Execution Time: 553.156 ms
-- 2ª
   Buffers: shared hit=94 read=101379
   I/O Timings: shared read=5.348
 Execution Time: 438.724 ms
```

Na 2ª execução, quase tudo continua `read`. Um seq scan de tabela grande (maior que 1/4 de `shared_buffers`)
usa um **ring buffer** de 256 kB, que reaproveita sempre as mesmas poucas páginas do cache. Assim, uma varredura
de relatório não expulsa do cache as páginas quentes das outras consultas. O I/O caiu de 108 ms para 5 ms
porque, desta vez, o SO tinha as páginas.

Consequências práticas:
- **Compare execuções "quentes"**: a 1ª execução depois de um restart, ou de dados novos, mede o disco.
- Em produção, `shared hit` alto é o normal para consultas frequentes. Muitos `read` numa consulta curta e
  frequente indicam que o conjunto de trabalho não cabe em memória.

---

## 6. Estatísticas: de onde vem o `rows` estimado

O `ANALYZE` (manual ou pelo autovacuum) lê uma amostra de cada tabela (300 × `default_statistics_target` = 30 mil
linhas) e grava, por coluna, em `pg_statistic`, legível pela view `pg_stats`.

### 6.1 Valores mais comuns (MCV)

```sql
SELECT null_frac, n_distinct, most_common_vals, most_common_freqs
FROM pg_stats WHERE tablename = 'appointments' AND attname = 'status';
```
```
null_frac         | 0
n_distinct        | 5
most_common_vals  | {completed,cancelled,no_show,scheduled,confirmed}
most_common_freqs | {0.7834,0.12766667,0.067933336,0.011933333,0.0090666665}
```

```sql
EXPLAIN SELECT * FROM appointments WHERE status = 'no_show';
```
```
 Seq Scan on appointments  (cost=0.00..36526.15 rows=86135 width=125)
   Filter: (status = 'no_show'::appointment_status)
```

A estimativa é `frequência × reltuples` = 0,067933336 × 1.267.932 = 86.135. O real é 86.800 (diferença de
0,8%, por causa da amostra). Como a amostra é aleatória, a sua frequência deve ser um pouco diferente.

### 6.2 Histograma (para intervalos)

Para colunas com muitos valores distintos, o `ANALYZE` guarda um histograma com 101 limites que dividem a
amostra em 100 faixas com o mesmo número de linhas:

```sql
SELECT array_length(histogram_bounds, 1) AS bounds, (histogram_bounds::text::timestamptz[])[1:3] AS first_bounds
FROM pg_stats WHERE tablename = 'appointments' AND attname = 'starts_at';
```
```
 bounds |                                 first_bounds
--------+------------------------------------------------------------------------------
    101 | {"2025-01-01 09:00:00-03","2025-01-09 17:00:00-03","2025-01-18 11:00:00-03"}
```

Um filtro `starts_at >= X AND starts_at < Y` é estimado contando quantas faixas o intervalo cobre (com
interpolação nas pontas). Foi assim que a seção 2.1 estimou 26.643 linhas para "2 semanas" (reais: 27.342).

### 6.3 `n_distinct` subestimado e valores frequentes fora do MCV

```sql
SELECT n_distinct FROM pg_stats WHERE tablename = 'appointments' AND attname = 'customer_id';   -- 103180
SELECT count(DISTINCT customer_id) FROM appointments;                                             -- 156705
```

Com uma amostra de 30 mil linhas, estimar quantos valores distintos existem em 1,27 milhão é difícil. O
planner acha que há 103 mil clientes; então, para um cliente qualquer fora da lista de MCV, estima
`1.267.932 / 103.180 ≈ 12` agendamentos. O cliente 43776 tem 119:

```sql
EXPLAIN ANALYZE SELECT id FROM appointments WHERE customer_id = 43776;
```
```
 Bitmap Heap Scan on appointments  (cost=4.52..51.80 rows=12 width=8) (actual time=0.378..2.455 rows=119.00 loops=1)
```

Aumentar a amostra só desta coluna:

```sql
ALTER TABLE appointments ALTER COLUMN customer_id SET STATISTICS 1000;   -- amostra de 300 mil linhas
ANALYZE appointments;                                                    -- Time: 2536.168 ms
SELECT n_distinct FROM pg_stats WHERE tablename = 'appointments' AND attname = 'customer_id';
```
```
 n_distinct
-------------
 -0.10799238
```

Valor negativo = **fração** do número de linhas: 0,108 × 1.267.932 ≈ 136.927 distintos. Esse formato é usado
quando o planner conclui que os distintos crescem junto com a tabela. Mais perto dos 156.705 reais; e, com
1.000 entradas no MCV, os clientes mais frequentes entram na lista:

```
 Bitmap Heap Scan on appointments  (cost=5.25..407.81 rows=106 width=8) (actual time=0.051..0.703 rows=119.00 loops=1)
```

12 → 106 (real: 119). O preço: `ANALYZE` mais lento e planejamento um pouco mais caro para essa coluna. Use em
colunas específicas, não no `default_statistics_target` global. Quando você sabe o valor certo, dá para
fixá-lo: `ALTER TABLE ... ALTER COLUMN ... SET (n_distinct = ...)`.

### 6.4 Colunas correlacionadas: `CREATE STATISTICS`

O planner assume que colunas são **independentes** e multiplica as seletividades. Mas `staff_id` determina
`tenant_id` (um profissional pertence a um só tenant):

```sql
EXPLAIN ANALYZE SELECT id FROM appointments WHERE tenant_id = 1 AND staff_id = 18;
```
```
 Bitmap Heap Scan on appointments  (cost=1377.91..23945.84 rows=82 width=8) (actual time=14.240..303.206 rows=1284.00 loops=1)
   Recheck Cond: (tenant_id = 1)
   Filter: (staff_id = 18)
   Rows Removed by Filter: 124247
```

A conta foi: P(tenant 1) ≈ 10% × P(staff 18) ≈ 0,07% → 82 linhas. Mas todo agendamento do staff 18 já é do
tenant 1: o filtro `tenant_id = 1` não reduz nada. Uma estatística estendida ensina isso ao planner:

```sql
CREATE STATISTICS appointments_tenant_staff_stats (dependencies) ON tenant_id, staff_id FROM appointments;
ANALYZE appointments;
SELECT statistics_name, dependencies FROM pg_stats_ext WHERE statistics_name = 'appointments_tenant_staff_stats';
```
```
         statistics_name         |                                                     dependencies
---------------------------------+----------------------------------------------------------------------------------------------------------------------
 appointments_tenant_staff_stats | [{"attributes": [2], "dependency": 4, "degree": 0.048070}, {"attributes": [4], "dependency": 2, "degree": 1.000000}]
```

Os números são as posições das colunas na tabela (2 = `tenant_id`, 4 = `staff_id`): `staff_id → tenant_id`
com grau 1,0 (dependência total); `tenant_id → staff_id` quase nula, porque um tenant tem muitos profissionais.

```
 Bitmap Heap Scan on appointments  (cost=1376.78..23941.80 rows=1378 width=8) (actual time=9.049..78.408 rows=1284.00 loops=1)
```

82 → 1.378 (real: 1.284). Aqui o plano não mudou, porque não há índice em `staff_id`. Mas em consultas com joins
uma subestimativa de 15× é o tipo de erro que leva o planner a escolher Nested Loop onde deveria haver Hash Join.
Existem também `ndistinct` (para `GROUP BY a, b`) e `mcv` (combinações frequentes).

### 6.5 Estatísticas desatualizadas

O autovacuum roda `ANALYZE` numa tabela quando o número de linhas modificadas passa de
`autovacuum_analyze_threshold + autovacuum_analyze_scale_factor × reltuples` = 50 + 0,1 × 1.267.932 ≈ 126.843.
Até lá, o planner trabalha com a foto antiga. Simulando uma carga de 300 mil agendamentos futuros dentro de uma
transação:

```sql
BEGIN;
INSERT INTO appointments (tenant_id, customer_id, staff_id, service_id, starts_at, ends_at, status, price, created_at, updated_at)
SELECT tenant_id, customer_id, staff_id, service_id, starts_at + interval '730 days', ends_at + interval '730 days',
       'scheduled', price, created_at, updated_at
FROM appointments WHERE id <= 300000;

EXPLAIN (ANALYZE, BUFFERS OFF) SELECT count(*) FROM appointments WHERE status = 'scheduled';
ANALYZE appointments;
EXPLAIN (ANALYZE, BUFFERS OFF) SELECT count(*) FROM appointments WHERE status = 'scheduled';
ROLLBACK;
```
```
-- antes do ANALYZE
               ->  Parallel Seq Scan on appointments  (cost=0.00..33372.39 rows=8220 width=0) (actual time=49.994..65.537 rows=105484.00 loops=3)
-- depois do ANALYZE
               ->  Parallel Seq Scan on appointments  (cost=0.00..33460.31 rows=131937 width=0) (actual time=55.392..68.607 rows=105484.00 loops=3)
```

Estimativa de 8.220 por processo contra 105.484 reais: 13× menor, até o `ANALYZE`. (Em nós paralelos, `rows`
estimado também é por processo.) Aqui o plano era um seq scan de qualquer jeito; em joins, a estimativa velha
poderia escolher outro algoritmo. **Depois de cargas grandes (importação, backfill, migração), rode `ANALYZE`
na hora**, sem esperar o autovacuum.

Dois detalhes do `ANALYZE` dentro de transação:
- As estatísticas por coluna (`pg_statistic`) são desfeitas no `ROLLBACK`.
- `reltuples`/`relpages` em `pg_class` **não** são: são atualizados *in-place*. Depois do `ROLLBACK` acima,
  `reltuples` ficou em 1.567.932, uma tabela que não existe. O próximo `ANALYZE` ou `VACUUM` corrige isso.

---

## 7. Custos de I/O e o perigo de "ajustar o planner"

`random_page_cost = 4` vem da época dos discos giratórios. Em SSD, é comum ver a recomendação de 1,1. Isso torna
os acessos por índice mais baratos para o planner. Testando num join:

```sql
EXPLAIN (ANALYZE, BUFFERS)
SELECT a.id FROM appointments a JOIN customers c ON c.id = a.customer_id WHERE c.tenant_id = 1;
```
```
-- random_page_cost = 4 (padrão), 2ª execução
 Gather  (cost=4470.08..40066.86 rows=82499 width=8) (actual time=7.799..92.796 rows=125531.00 loops=1)
   ->  Parallel Hash Join  (...)
         Hash Cond: (a.customer_id = c.id)
         ->  Parallel Seq Scan on appointments a  (...)
         ->  Parallel Hash  (...)
               ->  Parallel Seq Scan on customers c  (...)
                     Filter: (tenant_id = 1)
   Buffers: shared hit=15961 read=6943
 Execution Time: 96.207 ms

-- SET random_page_cost = 1.1, 2ª execução
 Gather  (cost=1000.43..31070.61 rows=82499 width=8) (actual time=0.391..276.632 rows=125531.00 loops=1)
   ->  Nested Loop  (...)
         ->  Parallel Seq Scan on customers c  (...)
               Filter: (tenant_id = 1)
         ->  Index Scan using appointments_customer_id_idx on appointments a  (...) (actual time=0.006..0.040 rows=12.22 loops=10269)
               Index Cond: (customer_id = c.id)
   Buffers: shared hit=120456 read=38061
 Execution Time: 283.635 ms
```

Com o custo aleatório mais baixo, o planner trocou para Nested Loop com 10.269 buscas no índice. Ficou **~3×
mais lento** (284 ms × 96 ms; a 1ª execução de cada um deu 205 × 144 ms) e tocou 7× mais buffers. O
`random_page_cost` não modela o custo de CPU de visitar a mesma página repetidas vezes.

O ponto não é "1,1 é ruim": em muitos sistemas com SSD, ele melhora a média. O ponto é que **parâmetros de custo
são globais**. Mude, meça uma carga representativa (não uma consulta) e mantenha só se a média melhorar. Para
investigar um plano, `SET enable_* = off` numa sessão é uma ferramenta de diagnóstico, nunca uma configuração
de produção.

---

## 8. Outras opções do EXPLAIN

```sql
SET work_mem = '16MB';
EXPLAIN (VERBOSE, SETTINGS, COSTS OFF)
SELECT s.name, a.price FROM appointments a JOIN services s ON s.id = a.service_id WHERE a.id = 10;
```
```
 Nested Loop
   Output: s.name, a.price
   Inner Unique: true
   ->  Index Scan using appointments_pkey on public.appointments a
         Output: a.id, a.tenant_id, a.customer_id, a.staff_id, a.service_id, a.starts_at, a.ends_at, a.status, a.price, a.notes, a.created_at, a.updated_at
         Index Cond: (a.id = 10)
   ->  Index Scan using services_pkey on public.services s
         Output: s.id, s.tenant_id, s.name, s.description, s.price, s.duration_minutes, s.is_active, s.created_at
         Index Cond: (s.id = a.service_id)
 Settings: work_mem = '16MB'
 Query Identifier: 5292141067439577651
```

- `VERBOSE`: colunas que cada nó produz (`Output`), nomes qualificados e o `Query Identifier`, o mesmo id usado
  por `pg_stat_statements` (módulo 09). `Inner Unique: true`: o planner sabe que cada linha de fora casa com no
  máximo uma de dentro (`services.id` é PK).
- `SETTINGS`: parâmetros de planejamento diferentes do padrão. Essencial ao comparar planos de ambientes diferentes.

```sql
BEGIN;
EXPLAIN (ANALYZE, WAL, BUFFERS, COSTS OFF) UPDATE appointments SET notes = 'x' WHERE customer_id = 43776;
ROLLBACK;
```
```
 Update on appointments (actual time=12.319..12.320 rows=0.00 loops=1)
   Buffers: shared hit=1921 read=291 dirtied=343 written=2
   WAL: records=693 fpi=341 bytes=2648183 fpi bytes=2591820
 ...
```

- `WAL`: quanto log de transação a escrita gerou (módulo 12). Atualizar 119 linhas gerou 2,6 MB de WAL, quase
  tudo em `fpi` (*full page images*: a primeira alteração de cada página após um checkpoint grava a página
  inteira).

```sql
EXPLAIN (ANALYZE, SERIALIZE, MEMORY, COSTS OFF, BUFFERS OFF)
SELECT * FROM audit_logs WHERE tenant_id = 200 AND created_at >= '2026-12-01';
```
```
 Gather (actual time=251.581..260.115 rows=103.00 loops=1)
   ...
 Planning:
   Memory: used=21kB  allocated=72kB
 Planning Time: 0.177 ms
 Serialization: time=0.239 ms  output=21kB  format=text
 Execution Time: 260.393 ms
```

- `SERIALIZE` (PG 17+): mede a conversão do resultado para envio ao cliente, que o `EXPLAIN ANALYZE` normal
  ignora. Com colunas grandes (JSONB, TOAST), pode ser boa parte do tempo real.
- `MEMORY` (PG 17+): memória usada pelo **planejamento**.

```sql
EXPLAIN (GENERIC_PLAN, COSTS OFF) SELECT * FROM appointments WHERE customer_id = $1 AND starts_at >= $2;
```
```
 Index Scan using appointments_customer_id_idx on appointments
   Index Cond: (customer_id = $1)
   Filter: (starts_at >= $2)
```

- `GENERIC_PLAN` (PG 16+): mostra o plano genérico de uma consulta parametrizada, como a que um ORM envia, sem
  precisar de `PREPARE` nem de valores.
- `FORMAT JSON` (ou `YAML`, `XML`) gera o plano estruturado para ferramentas de visualização.

### 8.1 O custo de medir

```sql
SET max_parallel_workers_per_gather = 0;
SELECT sum(price) FROM appointments;                                         -- Time: 243.754 ms / 246.996 ms
EXPLAIN (ANALYZE, BUFFERS OFF) SELECT sum(price) FROM appointments;          -- Execution Time: 300.939 ms
EXPLAIN (ANALYZE, TIMING OFF, BUFFERS OFF) SELECT sum(price) FROM appointments;   -- Execution Time: 296.399 ms
```

O `EXPLAIN ANALYZE` instrumenta cada linha que passa por cada nó: aqui, 1,27 milhão de linhas custaram ~20% a
mais. Nesta máquina o relógio é barato, e desligar o cronômetro por nó (`TIMING OFF`) quase não mudou nada. Em
máquinas com relógio lento (algumas VMs), a diferença é grande, e o PostgreSQL fornece `pg_test_timing` para
medir. Ao comparar planos, compare `EXPLAIN ANALYZE` com `EXPLAIN ANALYZE`, não com o tempo da consulta pura.

---

## 9. Roteiro para ler um plano lento

1. Rode `EXPLAIN (ANALYZE, BUFFERS)` duas vezes e use a 2ª (cache quente), a menos que o problema seja o frio.
   Para DML, entre `BEGIN`/`ROLLBACK`.
2. Ache o nó que concentra o tempo: `actual time` total × `loops`, de dentro para fora.
3. Nesse nó, compare `rows` estimado × real. Erro de 10× ou mais é a pista principal: estatística velha
   (`ANALYZE`), colunas correlacionadas (`CREATE STATISTICS`), distribuição enviesada (`SET STATISTICS`), ou
   expressão sem estatística (índice de expressão).
4. Olhe `Rows Removed by Filter` (índice faltando ou não usado, módulo 02), `temp read/written` e
   `external merge`/`Batches > 1` (`work_mem`), e `Heap Fetches` (VACUUM).
5. Só então pense em mudar a consulta, criar índice ou ajustar parâmetros, e meça de novo.

## 10. Armadilhas comuns

1. `EXPLAIN ANALYZE` em DML executa a alteração (1.3).
2. Esquecer de multiplicar por `loops`; em nós paralelos, `rows` também é por processo (3.1, 3.2).
3. Medir com cache frio sem perceber; e achar que `shared read` é disco (5).
4. Comparar tempos de execuções isoladas: a variação entre execuções pode ser maior que o efeito medido (4.2).
5. Confiar no plano sem olhar a estimativa: o planner escolhe bem com números certos e mal com números errados (6).
6. Rodar carga grande e não rodar `ANALYZE` depois (6.5).
7. Ajustar custo global (`random_page_cost`, `enable_*`) com base em uma consulta (7).
8. Aumentar `work_mem` globalmente sem considerar conexões × operações (4.3).
9. Achar que `cost` é tempo: é uma unidade relativa, útil para comparar alternativas do mesmo plano.

## 11. Desfazendo o que este módulo criou

```sql
DROP INDEX IF EXISTS appointments_starts_at_idx,
                     appointments_tenant_id_idx,
                     appointments_customer_id_idx,
                     payments_appointment_id_idx;
DROP STATISTICS IF EXISTS appointments_tenant_staff_stats;
ALTER TABLE appointments ALTER COLUMN customer_id SET STATISTICS -1;   -- volta ao padrão
ANALYZE appointments;                                                  -- refaz estatísticas e reltuples
```
```sql
SELECT count(*) AS indexes FROM pg_indexes WHERE schemaname = 'public';       -- 7
SELECT count(*) AS ext_stats FROM pg_statistic_ext;                           -- 0
SELECT reltuples::bigint FROM pg_class WHERE relname = 'appointments';         -- 1267932
```

Os INSERTs desfeitos da seção 6.5 deixaram 300 mil tuplas mortas no fim da tabela. O autovacuum as limpa, mas
para voltar exatamente ao estado inicial rode `sql/reset.sql`.

## 12. Documentação oficial

- [Using EXPLAIN](https://www.postgresql.org/docs/current/using-explain.html) ·
  [EXPLAIN (comando)](https://www.postgresql.org/docs/current/sql-explain.html)
- [Planner cost constants](https://www.postgresql.org/docs/current/runtime-config-query.html#RUNTIME-CONFIG-QUERY-CONSTANTS) ·
  [work_mem](https://www.postgresql.org/docs/current/runtime-config-resource.html#GUC-WORK-MEM)
- [Statistics used by the planner](https://www.postgresql.org/docs/current/planner-stats.html) ·
  [How the planner uses statistics (exemplos de estimativa)](https://www.postgresql.org/docs/current/planner-stats-details.html)
- [pg_stats](https://www.postgresql.org/docs/current/view-pg-stats.html) ·
  [CREATE STATISTICS](https://www.postgresql.org/docs/current/sql-createstatistics.html) ·
  [ANALYZE](https://www.postgresql.org/docs/current/sql-analyze.html)
- [Autovacuum (thresholds)](https://www.postgresql.org/docs/current/routine-vacuuming.html#AUTOVACUUM)
- [pg_test_timing](https://www.postgresql.org/docs/current/pgtesttiming.html)

## 13. Exercícios

[exercises/03-explain-analyze.md](../exercises/03-explain-analyze.md) · soluções em
[exercises/solutions/03-explain-analyze.md](../exercises/solutions/03-explain-analyze.md)
