# postgres-lab

Material de estudo prático de PostgreSQL, do básico ao avançado.

A ideia: **um único banco central**, com dados realistas em volume (≈1,2 GB, milhões de linhas), e módulos que
ensinam cada tópico manipulando *essas mesmas tabelas*. Todo SQL e todo `EXPLAIN` do material foi executado no
container deste repositório, e as saídas mostradas são as obtidas de verdade.

- Domínio: SaaS multi-tenant de agendamento de serviços (barbearias, clínicas, estúdios, salões).
- Modelo de dados explicado em **[00-schema.md](00-schema.md)**. Leia antes do módulo 01.
- Explicações em português; código, nomes e comentários SQL em inglês.

## Versões usadas

| Componente | Versão |
|---|---|
| PostgreSQL | **19.0** (`PostgreSQL 19.0 (Debian 19.0-2.pgdg13+1) on x86_64-pc-linux-gnu`) |
| Imagem Docker | `pgvector/pgvector:1.0.0-pg19` |
| pgvector | 1.0.0 |
| Outras extensões disponíveis | `pg_stat_statements` 1.13 (pré-carregada), `btree_gist` 1.9, `pg_trgm` 1.6, `unaccent` 1.1 |

Quando um comportamento depender de versão, o módulo diz isso explicitamente.

## Como rodar

Pré-requisitos: Docker com Compose v2 e ~2 GB livres em disco.

```bash
# 1. Sobe o Postgres (porta 5440 no host, para não colidir com um Postgres local na 5432)
docker compose up -d --wait

# 2. Cria o schema e gera os dados (~3–4 min). Rode isto também no início de CADA módulo.
docker compose exec db psql -U postgres -d lab -f /sql/reset.sql

# 3. Abre um psql dentro do container
docker compose exec db psql -U postgres -d lab
```

Pelo host (DBeaver, pgAdmin, Prisma...): `postgresql://postgres:postgres@localhost:5440/lab`.

> No Git Bash do Windows, prefixe os comandos com `MSYS_NO_PATHCONV=1` para o caminho `/sql/reset.sql` não ser
> convertido em caminho do Windows.

Configurações do container (ver [docker-compose.yml](docker-compose.yml)): parâmetros padrão do Postgres
(`shared_buffers = 128MB` etc.), mais `shared_preload_libraries = pg_stat_statements` e `track_io_timing = on`.
O banco exibe datas em `America/Sao_Paulo`.

Para apagar tudo, inclusive o volume: `docker compose down -v`.

## Convenções do material

- **Cada módulo começa com `reset.sql`** e termina explicando como desfazer o que criou.
- O `reset.sql` recria o schema `public` (o que apaga tabelas, índices, extensões, funções e políticas criadas nos
  módulos), regera o seed, roda `VACUUM (ANALYZE)` e zera as estatísticas cumulativas (`pg_stat_reset()`).
- **O seed é determinístico**: os mesmos dados em toda execução, então suas saídas devem bater com as do material.
  Tempos de execução (`Execution Time`) variam com a máquina; planos e contagens não deveriam variar.
- **Relógio do dataset: `2026-12-15 00:00 -03`.** Use esse literal em vez de `now()` nos exemplos.
- O schema central só tem PKs como índices: os índices são criados nos módulos, para comparar antes/depois.

## Estrutura

```
├── README.md            ← este arquivo
├── docker-compose.yml
├── 00-schema.md         ← modelo de dados central (ER, entidades, decisões, volumes)
├── sql/
│   ├── 00-schema.sql    ← tabelas, tipos e constraints
│   ├── 01-seed.sql      ← dados de teste (generate_series, determinístico)
│   └── reset.sql        ← volta ao estado inicial (schema + seed, sem índices extras)
├── modules/             ← teoria + exemplos com saídas reais
└── exercises/           ← enunciados; soluções em exercises/solutions/
```

## Módulos

| # | Módulo | Conteúdo | Status |
|---|---|---|---|
| 00 | [Modelo de dados](00-schema.md) | schema, seed, decisões de modelagem | ✅ feito |
| 01 | [SQL fundamentals](modules/01-sql-fundamentals.md) | joins, agregações, GROUP BY/HAVING, constraints · [exercícios](exercises/01-sql-fundamentals.md) | ✅ feito |
| 02 | [Indexes](modules/02-indexes.md) | B-tree, composto (ordem das colunas), parcial, de expressão, covering (INCLUDE); quando um índice não é usado · [exercícios](exercises/02-indexes.md) | ✅ feito |
| 03 | [EXPLAIN ANALYZE](modules/03-explain-analyze.md) | seq scan vs index scan vs bitmap, joins, work_mem, custos, BUFFERS, estatísticas · [exercícios](exercises/03-explain-analyze.md) | ✅ feito |
| 04 | [Transactions & concurrency](modules/04-transactions-concurrency.md) | níveis de isolamento, FOR UPDATE, SKIP LOCKED, deadlocks, EXCLUDE com tstzrange · [exercícios](exercises/04-transactions-concurrency.md) | ✅ feito |
| 05 | [Advanced SQL](modules/05-advanced-sql.md) | CTEs, CTE recursiva, window functions, UPSERT (ON CONFLICT), MERGE · [exercícios](exercises/05-advanced-sql.md) | ✅ feito |
| 06 | [JSONB & full-text search](modules/06-jsonb-full-text-search.md) | operadores, índice GIN, tsvector · [exercícios](exercises/06-jsonb-full-text-search.md) | ✅ feito |
| 07 | [Row Level Security & multi-tenancy](modules/07-rls-multi-tenancy.md) | políticas por tenant_id, current_setting, integração com Supabase · [exercícios](exercises/07-rls-multi-tenancy.md) | ✅ feito |
| 08 | [Safe migrations](modules/08-safe-migrations.md) | ADD COLUMN com default, CREATE INDEX CONCURRENTLY, NOT VALID + VALIDATE, locks · [exercícios](exercises/08-safe-migrations.md) | ✅ feito |
| 09 | Connection pooling & ORMs | serverless e conexões, PgBouncer/Supavisor, SQL gerado pelo Prisma | ⏳ pendente |
| 10 | MVCC, VACUUM & bloat | versões de linha, dead tuples, autovacuum, pg_stat_user_tables | ⏳ pendente |
| 11 | Partitioning | audit_logs particionada por mês, partition pruning | ⏳ pendente |
| 12 | WAL, replication & backup | pg_dump vs backup físico, replicação lógica vs física | ⏳ pendente |
| 13 | pgvector & HNSW | embeddings, operadores de distância, HNSW vs IVFFlat, recall | ⏳ pendente |

Cada módulo segue o mesmo padrão: conceito → exemplos nas tabelas centrais (SQL + saída real) → comparações
antes/depois → armadilhas → links da documentação oficial → exercícios em `exercises/`.
