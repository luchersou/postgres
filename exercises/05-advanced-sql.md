# Exercícios — Módulo 05 (SQL avançado)

Faça depois do módulo (os números das soluções foram obtidos com o banco no estado em que a seção 4 o deixa,
mas só o exercício 2 depende disso: a mescla de clientes muda alguns totais). Use a data de referência
2026-12-15 00:00 -03 como "hoje".

Soluções: [solutions/05-advanced-sql.md](solutions/05-advanced-sql.md)

---

### 1. Participação de cada profissional

Para o tenant 2, em novembro de 2026 (atendimentos `completed`): para cada profissional, o nome, o número de
atendimentos, a receita (`appointments.price`), a **porcentagem da receita do tenant** e a posição no ranking.
Uma consulta, sem subconsultas para o total.

### 2. Melhor cliente de cada tenant

Para os tenants 1 a 5: o cliente que mais **pagou** (`payments.status = 'paid'`, soma de `amount`), um por
tenant. Em caso de empate, o cadastro mais antigo. Resolva com `row_number()` e depois com `DISTINCT ON`, e
compare.

### 3. Taxa de cancelamento com média móvel

Para o tenant 1, de janeiro a novembro de 2026 (por `starts_at`): a porcentagem de agendamentos cancelados por
mês, a média móvel de 3 meses dessa taxa e a variação em **pontos percentuais** em relação ao mês anterior.

### 4. Clientes "atrasados"

Cada cliente tem o seu ritmo: um volta a cada 15 dias, outro a cada 3 meses. Para o tenant 2, considere clientes
com pelo menos 5 atendimentos concluídos antes de 2026-12-15. Calcule, para cada um, a **mediana** do intervalo
entre visitas e há quantos dias foi a última. Liste os 5 com a maior razão
`dias desde a última / mediana do intervalo`: os que mais passaram do próprio ritmo.

### 5. Calendário com CTE recursiva

Gere com `WITH RECURSIVE` os dias de 2026-12-15 a 2026-12-28, sem os domingos, e mostre quantos agendamentos
não cancelados o tenant 2 tem em cada um (dias sem agendamento devem aparecer com 0). Qual função tornaria a
recursão desnecessária?

### 6. Estatística diária idempotente

Crie a tabela

```sql
CREATE TABLE tenant_daily_stats (
  tenant_id     bigint NOT NULL REFERENCES tenants (id),
  day           date NOT NULL,
  appointments  integer NOT NULL,
  revenue       numeric(12,2) NOT NULL,
  refreshed_at  timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, day)
);
```

e escreva **um** comando que grava, para todos os tenants, o número de atendimentos concluídos e a receita de
2026-12-14. Requisitos: pode ser rodado várias vezes; na segunda vez, sem mudança nos dados, não deve gravar
nada (`INSERT 0 0`); quando um agendamento muda depois, a próxima execução atualiza só o tenant afetado e mostra
os valores antigo e novo. Para simular a mudança, dentro de uma transação que termina em `ROLLBACK`, marque como
`completed` o primeiro `no_show` do tenant 2 em 2026-12-14. Apague a tabela no final.
