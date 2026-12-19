# Exercícios — Módulo 06 (JSONB e full-text search)

Faça depois do módulo, **antes** do "Desfazendo": os exercícios usam o índice GIN `audit_logs_payload_idx`
(`jsonb_ops`), a configuração `pt_unaccent`, o índice `appointments_notes_fts_idx` e o `pg_trgm`. Se você seguiu
o módulo à risca, o GIN que sobrou foi o `jsonb_path_ops`; recrie o padrão com
`CREATE INDEX audit_logs_payload_idx ON audit_logs USING gin (payload);` (as soluções foram obtidas com ele).

Soluções: [solutions/06-jsonb-full-text-search.md](solutions/06-jsonb-full-text-search.md)

---

### 1. Reembolsos

Usando só `audit_logs` (eventos `payment.refunded`), mostre para cada `reason` do payload o número de
reembolsos, o total reembolsado e o valor médio. Faça a conversão de `amount` de duas formas diferentes.

### 2. Taxa de falha por meio de pagamento

Com os eventos `payment.failed` e `payment.paid`, calcule por `method` (do payload) o número de falhas, de
pagamentos e a porcentagem de falha. Algo chama a atenção?

### 3. JSON aninhado + filtros comuns

Conte os eventos do tenant 2 criados entre 2026-12-01 e 2026-12-14 cujo payload tem
`request.user_agent = 'AgendaApp/4.2.0 (iOS)'`. Use `@>` com o objeto aninhado. Analise o plano: o índice GIN
ajuda? Que índice ajudaria de verdade? Teste e desfaça.

### 4. Montando um JSON de resposta

Gere, numa única consulta, este documento para o tenant 2 em novembro de 2026 (atendimentos concluídos):

```json
{
  "tenant_id": 2,
  "month": "2026-11",
  "by_service": { "<nome do serviço>": <quantidade>, ... },
  "top_customers": [ { "name": "...", "visits": N }, ... 3 itens ]
}
```

### 5. Busca nas observações

Quantos agendamentos do tenant 2 desde 2026-01-01 têm a palavra "gestantes" (no plural, como o usuário digitou)
nas observações, e de quantas clientes diferentes? Use a configuração sem acentos e confira no plano que o índice
de texto foi usado.

### 6. Recepção com pressa

A recepcionista do tenant 2 digitou "Isabela Soars". Encontre os 3 cadastros mais parecidos, com o e-mail, e
mostre que a busca usou índice.
