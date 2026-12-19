# Exercícios — Módulo 07 (RLS e multi-tenancy)

Faça depois do módulo, **antes** do "Desfazendo": os exercícios partem das políticas, funções e da role
`app_user` criadas nele. Rode como `postgres` e use `SET ROLE app_user` / `RESET ROLE` para alternar.

Soluções: [solutions/07-rls-multi-tenancy.md](solutions/07-rls-multi-tenancy.md)

---

### 1. Falha fechada

Numa sessão nova, como `app_user` e **sem** definir nenhum parâmetro, conte as linhas de cada uma das 7 tabelas
numa única consulta. Depois tente inserir um serviço para o tenant 2. O que acontece, e por quê?

### 2. O custo de uma função barata

No fim do módulo, a política de `appointments` lê o tenant do JWT. Troque-a para usar `current_tenant_id()`
diretamente e meça `SELECT count(*) FROM appointments WHERE status = 'completed'` para o tenant 1 (como
`app_user`, sem paralelismo, duas execuções). Depois troque para `(SELECT current_tenant_id())` e meça de novo.
Compare com o 1,15 s × 103 ms da versão com JWT.

### 3. Pagamentos visíveis por papel

Hoje qualquer usuário do tenant vê todos os pagamentos (`all_rows`). Troque por duas políticas permissive em
`payments`: donos/admins veem todos os do tenant; `staff` vê só os pagamentos dos **próprios** agendamentos.
Teste com os usuários 104 (admin) e 105 (staff) no tenant 2 e confira o número do staff com uma consulta como
`postgres`. Olhe o plano.

### 4. Relatório que vaza

Como `postgres`, crie a view

```sql
CREATE VIEW tenant_revenue AS
SELECT tenant_id, sum(amount) FILTER (WHERE status = 'paid') AS paid
FROM payments GROUP BY tenant_id;
GRANT SELECT ON tenant_revenue TO app_user;
```

Consulte-a como `app_user` no tenant 2 (usuário 104). Quantos tenants aparecem? Corrija e confira. Apague a
view no final.

### 5. Duas requisições, uma conexão

Simule, como `app_user`, duas requisições na mesma conexão: a primeira é do tenant 2 e define o tenant; a
segunda é do tenant 3, e o código esqueceu de definir. Faça uma vez com `SET` e outra com
`set_config(..., true)` dentro de transações. Compare o que a segunda requisição vê.
