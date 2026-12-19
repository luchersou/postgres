# Exercícios — Módulo 01: SQL fundamentals

Comece com o banco no estado inicial (`sql/reset.sql`). Lembre: o "hoje" do dataset é `2026-12-15 00:00 -03`.
Soluções em [solutions/01-sql-fundamentals.md](solutions/01-sql-fundamentals.md).

1. **Serviços e agenda futura.** Para a Barbearia Prime (tenant 9), liste **todos** os serviços, inclusive os
   inativos, com a quantidade de agendamentos futuros não cancelados (`starts_at >= '2026-12-15'`) e a receita
   esperada (soma de `appointments.price`). Serviços sem agendamento devem aparecer com 0, não com NULL.

2. **Clientes perdidos.** Quantos clientes do tenant 2 tiveram algum agendamento em 2025 e nenhum a partir de
   2026-01-01? Resolva de duas formas: com `EXISTS`/`NOT EXISTS` e com `EXCEPT`.

3. **No-show por profissional.** No tenant 1, para cada profissional, calcule o total de agendamentos entre
   2026-01-01 e 2026-12-15, quantos foram `no_show` e a taxa em % (2 casas). Mostre só quem tem pelo menos 600
   agendamentos e os 5 com maior taxa.

4. **Mix de pagamento.** Para os pagamentos `paid` de novembro de 2026 (`paid_at`), mostre por método: quantidade,
   valor total e o percentual do valor sobre o total do mês, sem usar window functions.

5. **Atendido e não pago.** Quantos agendamentos `completed` não têm nenhum pagamento com status `paid`?
   Depois, liste os 5 tenants com mais casos e o valor em risco (soma dos preços).

6. **Horário local.** O tenant 118 fica em Manaus. Mostre quantos agendamentos ele tem por hora **local**
   e, ao lado, a hora correspondente em São Paulo. Qual é a hora local de menor movimento e por quê?

7. **Constraints novas.**
   a) Garanta que `services.duration_minutes` seja múltiplo de 15 e prove que o banco rejeita 50.
   b) Impeça dois serviços com o mesmo nome no mesmo tenant e prove que funciona.
   c) Desfaça as duas.

8. **Planejando a deduplicação.** Considere duplicados os clientes do mesmo tenant com o mesmo `lower(email)`;
   em cada grupo, o de menor `id` fica. Sem alterar dados, calcule quantos clientes seriam removidos e quantos
   agendamentos precisariam ser reapontados para o cliente que fica. Atenção ao tempo de execução: se passar de
   alguns segundos, repense a consulta.

9. **Fan-out.** Liste os 5 tenants com maior receita recebida em 2026 (`payments` `paid`, por `paid_at`) e, na
   mesma linha, o número de agendamentos `completed` em 2026 (por `starts_at`). Antes, explique por que
   juntar `tenants`, `payments` e `appointments` diretamente e agrupar por tenant dá um resultado errado, e
   meça o erro no tenant 200.
