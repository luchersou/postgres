# Exercícios — Módulo 02: Indexes

Comece com o banco no estado inicial (`sql/reset.sql`) e faça os exercícios **em ordem, sem apagar os índices
entre eles**: alguns planos dependem dos índices criados antes (as soluções foram obtidas assim). Para cada
índice criado, mostre o plano antes e depois com `EXPLAIN (ANALYZE, BUFFERS)`.
Soluções em [solutions/02-indexes.md](solutions/02-indexes.md).

1. **A outra FK.** A tela de um agendamento lista seus pagamentos (`payments.appointment_id`). Meça a consulta
   para o agendamento de menor id que tem uma tentativa `failed`, crie o índice adequado e compare buffers e tempo.

2. **Agenda do dia por tenant.** O painel mostra os agendamentos de um tenant em um dia, ordenados por horário
   (use tenant 1 e o dia 2026-12-14). Compare um índice `(starts_at, tenant_id)` com um `(tenant_id, starts_at)`.
   Qual você manteria e por quê? Rode também para o tenant 200.

3. **Últimas falhas de pagamento.** O suporte quer as 10 falhas de pagamento mais recentes de um tenant
   (tenant 22), lidas de `audit_logs` (`action = 'payment.failed'`), com o `error_code` do payload.
   Crie o menor índice que resolva isso sem ordenar e compare o tamanho dele com o de `audit_logs_pkey`.

4. **Busca por telefone.** Os telefones estão em dois formatos (`+55 81 929539640` e `(81) 98601-4192`).
   Crie uma busca por telefone, dentro do tenant 2, que ignore a formatação (compare os últimos 11 dígitos)
   e um índice que a atenda. O que acontece se a consulta usar uma expressão equivalente, mas escrita de outro jeito?

5. **Receita do mês sem tocar na tabela.** Faça `sum(amount)` dos pagamentos `paid` do tenant 22 em novembro de
   2026 (por `paid_at`) ser respondido por um **Index Only Scan**. Depois avalie: o índice parcial valeu a pena aqui?

6. **Vai usar o índice?** Crie `appointments (staff_id, starts_at)` e `appointments (status)`. Para cada
   consulta, preveja o plano e depois confira com `EXPLAIN (COSTS OFF)`:
   - a) `WHERE staff_id = 18 AND date_trunc('day', starts_at) = '2026-12-14'`
   - b) `WHERE staff_id IN (18, 19) AND starts_at >= '2026-12-01' AND starts_at < '2026-12-15'`
   - c) `SELECT count(*) ... WHERE status <> 'completed'`
   - d) `WHERE status IN ('scheduled', 'confirmed')`
   - e) `WHERE staff_id = 18 OR status = 'confirmed'`
   - f) `WHERE staff_id = 18 + 0 AND starts_at > '2026-12-01'` e depois `WHERE staff_id + 0 = 18 AND starts_at > '2026-12-01'`

7. **Índice redundante.** Crie `appointments (staff_id)`. Escreva uma consulta ao catálogo (`pg_index`) que
   aponte índices não únicos cujas colunas-chave são prefixo de outro índice da mesma tabela. Prove que remover
   o redundante não piora a consulta `count(*) WHERE staff_id = 18`.

Ao final, desfaça tudo (os comandos estão no fim das soluções) ou rode `sql/reset.sql`.
