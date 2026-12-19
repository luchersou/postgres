# Exercícios — Módulo 03 (EXPLAIN ANALYZE)

Comece do estado limpo (`sql/reset.sql`) e faça os exercícios **em ordem**: o exercício 1 cria um índice usado
até o 7. Os números das suas execuções vão diferir um pouco (tempos, e as estimativas por causa da amostra do
`ANALYZE`); compare o formato dos planos e as ordens de grandeza.

Soluções: [solutions/03-explain-analyze.md](solutions/03-explain-analyze.md)

---

### 1. Lendo um plano de baixo para cima

Crie o índice `appointments_customer_id_idx` em `appointments (customer_id)`. Depois rode
`EXPLAIN (ANALYZE, BUFFERS)` na consulta abaixo (os 5 clientes do tenant 3 com mais agendamentos de 1 a 14/12/2026):

```sql
SELECT c.name, count(*) AS december_visits
FROM customers c
JOIN appointments a ON a.customer_id = c.id
WHERE c.tenant_id = 3
  AND a.starts_at >= '2026-12-01' AND a.starts_at < '2026-12-15'
GROUP BY c.id
ORDER BY december_visits DESC
LIMIT 5;
```

Responda: (a) Em que ordem os nós são executados? (b) Qual nó lê mais páginas? (c) Quantas linhas o join produziu
no total? (d) O índice que você criou foi usado? Por quê?

### 2. Calculando uma estimativa à mão

Sem executar a consulta, preveja o `rows` estimado de
`EXPLAIN SELECT * FROM payments WHERE status = 'pending' AND method = 'pix'` usando `pg_stats` e `pg_class`.
Depois confira com o `EXPLAIN` e com a contagem real. O que explica a diferença?

### 3. Estimativas com `IN` e `<>`

Usando o MCV de `appointments.status`, calcule as estimativas para `status IN ('scheduled', 'confirmed')` e
`status <> 'completed'`. Confira com `EXPLAIN` e com as contagens reais.

### 4. Corrigindo uma estimativa de 1 linha

Pegue o primeiro serviço (menor `id`) do tenant 9 e rode `EXPLAIN ANALYZE` de
`SELECT count(*) FROM appointments WHERE tenant_id = 9 AND service_id = <id>`. Compare estimado × real.
Corrija a estimativa sem criar índices e sem mudar a consulta. Desfaça o objeto criado no final.

### 5. "Planned Partitions"

Com `SET max_parallel_workers_per_gather = 0`, rode `EXPLAIN (ANALYZE, BUFFERS)` do faturamento por cliente do
tenant 1:

```sql
SELECT customer_id, sum(price) AS revenue FROM appointments
WHERE tenant_id = 1 AND status = 'completed'
GROUP BY customer_id ORDER BY revenue DESC;
```

O `HashAggregate` mostra `Planned Partitions`. O que isso significa, e a agregação foi para o disco? Rode de
novo com `work_mem` maior **só dentro de uma transação** e confirme que, depois dela, o valor voltou ao padrão.

### 6. Cache: por que a 2ª execução continua lendo?

Ainda sem paralelismo, rode duas vezes `EXPLAIN (ANALYZE, BUFFERS)` de
`SELECT count(*) FROM payments WHERE method = 'cash'` e duas vezes o de
`SELECT count(*) FROM services WHERE price > 100`. Compare `hit` e `read` nas duas tabelas e explique.
Volte o paralelismo ao padrão no final.

### 7. Do plano ao índice

Um suporte precisa ver o histórico de um agendamento: os eventos de `audit_logs` com
`entity_type = 'appointment'` e um `entity_id`, em ordem cronológica. Use o menor `id` de agendamento cancelado
com `starts_at >= '2026-12-01'`. Analise o plano, crie o índice certo, compare antes × depois (buffers e tempo)
e anote o tamanho do índice. No final, desfaça tudo o que foi criado nesta lista de exercícios.
