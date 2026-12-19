# 00 — Modelo de dados central

Domínio: **SaaS multi-tenant de agendamento de serviços** (barbearias, clínicas, estúdios, salões).
Cada empresa cliente é um *tenant*; seus funcionários (*users*) atendem clientes finais (*customers*)
em *appointments* de um *service*, que geram *payments*. Tudo que acontece vira evento em *audit_logs*.

Arquivos: [sql/00-schema.sql](sql/00-schema.sql) · [sql/01-seed.sql](sql/01-seed.sql) · [sql/reset.sql](sql/reset.sql)

## Diagrama ER

```mermaid
erDiagram
    tenants   ||--o{ users        : employs
    tenants   ||--o{ customers    : serves
    tenants   ||--o{ services     : offers
    tenants   ||--o{ appointments : owns
    tenants   ||--o{ payments     : receives
    customers ||--o{ appointments : books
    users     ||--o{ appointments : "performs (staff_id)"
    services  ||--o{ appointments : "is booked in"
    appointments ||--o{ payments  : "is paid by"
    tenants   ||..o{ audit_logs   : "logs (no FK)"

    tenants      { bigint id PK
                   text slug
                   business_type business_type
                   tenant_plan plan
                   text timezone }
    users        { bigint id PK
                   bigint tenant_id FK
                   text email
                   user_role role
                   boolean is_active }
    customers    { bigint id PK
                   bigint tenant_id FK
                   text email
                   text phone }
    services     { bigint id PK
                   bigint tenant_id FK
                   numeric price
                   int duration_minutes }
    appointments { bigint id PK
                   bigint tenant_id FK
                   bigint customer_id FK
                   bigint staff_id FK
                   bigint service_id FK
                   timestamptz starts_at
                   timestamptz ends_at
                   appointment_status status }
    payments     { bigint id PK
                   bigint tenant_id FK
                   bigint appointment_id FK
                   numeric amount
                   payment_status status }
    audit_logs   { bigint id PK
                   bigint tenant_id
                   text action
                   jsonb payload
                   timestamptz created_at }
```

## Tipos enum

| Tipo | Valores |
|---|---|
| `business_type` | `barbershop`, `clinic`, `studio`, `salon` |
| `tenant_plan` | `free`, `pro`, `enterprise` |
| `user_role` | `owner`, `admin`, `staff` |
| `appointment_status` | `scheduled`, `confirmed`, `completed`, `cancelled`, `no_show` |
| `payment_status` | `pending`, `paid`, `failed`, `refunded` |
| `payment_method` | `pix`, `credit_card`, `debit_card`, `cash` |

## Entidades

Todas as PKs são `bigint GENERATED ALWAYS AS IDENTITY`. "FK →" indica `REFERENCES`.

### tenants — empresas que assinam o SaaS

| Coluna | Tipo | Constraint | Descrição |
|---|---|---|---|
| id | bigint | PK | identificador |
| name | text | NOT NULL | nome fantasia |
| slug | text | NOT NULL, CHECK `^[a-z0-9-]+$` | identificador para URL |
| business_type | business_type | NOT NULL | ramo do negócio |
| plan | tenant_plan | NOT NULL, default `free` | plano contratado |
| timezone | text | NOT NULL, default `America/Sao_Paulo` | fuso do horário comercial |
| created_at | timestamptz | NOT NULL | data de adesão |

### users — funcionários de um tenant

| Coluna | Tipo | Constraint | Descrição |
|---|---|---|---|
| id | bigint | PK | identificador |
| tenant_id | bigint | NOT NULL, FK → tenants | empresa |
| name | text | NOT NULL | nome |
| email | text | NOT NULL | login |
| role | user_role | NOT NULL, default `staff` | `owner` e `staff` atendem; `admin` só administra |
| is_active | boolean | NOT NULL, default true | desligado = false |
| created_at | timestamptz | NOT NULL | contratação |

### customers — clientes finais de um tenant

| Coluna | Tipo | Constraint | Descrição |
|---|---|---|---|
| id | bigint | PK | identificador |
| tenant_id | bigint | NOT NULL, FK → tenants | empresa |
| name | text | NOT NULL | nome |
| email | text | — (nullable) | nem todo cliente informa |
| phone | text | — (nullable) | dois formatos misturados (de propósito) |
| birth_date | date | — (nullable) | aniversário |
| created_at | timestamptz | NOT NULL | cadastro (sempre antes do 1º agendamento) |

### services — catálogo de cada tenant

| Coluna | Tipo | Constraint | Descrição |
|---|---|---|---|
| id | bigint | PK | identificador |
| tenant_id | bigint | NOT NULL, FK → tenants | empresa |
| name | text | NOT NULL | nome do serviço |
| description | text | — | descrição (busca textual no módulo 06) |
| price | numeric(10,2) | NOT NULL, CHECK ≥ 0 | preço atual |
| duration_minutes | integer | NOT NULL, CHECK > 0 | 15, 30, 45 ou 60 |
| is_active | boolean | NOT NULL, default true | ainda é oferecido |
| created_at | timestamptz | NOT NULL | criação |

### appointments — agendamentos

| Coluna | Tipo | Constraint | Descrição |
|---|---|---|---|
| id | bigint | PK | identificador (em ordem de `created_at`) |
| tenant_id | bigint | NOT NULL, FK → tenants | empresa |
| customer_id | bigint | NOT NULL, FK → customers | quem agendou |
| staff_id | bigint | NOT NULL, FK → users | quem atende |
| service_id | bigint | NOT NULL, FK → services | o quê |
| starts_at | timestamptz | NOT NULL | início |
| ends_at | timestamptz | NOT NULL, CHECK `ends_at > starts_at` | fim |
| status | appointment_status | NOT NULL, default `scheduled` | ciclo de vida |
| price | numeric(10,2) | NOT NULL, CHECK ≥ 0 | preço no momento da reserva |
| notes | text | — | observações livres (≈25% preenchidas) |
| created_at | timestamptz | NOT NULL | quando foi reservado |
| updated_at | timestamptz | NOT NULL | última mudança de status |

### payments — tentativas de pagamento (0..N por agendamento)

| Coluna | Tipo | Constraint | Descrição |
|---|---|---|---|
| id | bigint | PK | identificador |
| tenant_id | bigint | NOT NULL, FK → tenants | empresa |
| appointment_id | bigint | NOT NULL, FK → appointments | agendamento pago |
| amount | numeric(10,2) | NOT NULL, CHECK > 0 | valor |
| method | payment_method | NOT NULL | meio de pagamento |
| status | payment_status | NOT NULL, default `pending` | resultado |
| paid_at | timestamptz | CHECK: preenchido ⇔ status `paid`/`refunded` | quando o dinheiro entrou |
| created_at | timestamptz | NOT NULL | criação da cobrança |

### audit_logs — log de eventos (append-only, sem FKs)

| Coluna | Tipo | Constraint | Descrição |
|---|---|---|---|
| id | bigint | PK | identificador |
| tenant_id | bigint | NOT NULL | empresa |
| actor_user_id | bigint | — | funcionário; NULL = cliente/sistema |
| entity_type | text | NOT NULL | `customer`, `appointment`, `payment` |
| entity_id | bigint | NOT NULL | id da entidade |
| action | text | NOT NULL | ex.: `appointment.status_changed` |
| payload | jsonb | NOT NULL, default `{}` | detalhes; formato varia por `action` |
| created_at | timestamptz | NOT NULL | quando ocorreu |

## Tabela → módulos que a usam

| Tabela | Módulos |
|---|---|
| tenants | 01, 07, 09 |
| users | 01, 04, 05, 07 |
| customers | 01, 02, 05, 07, 08 |
| services | 01, 05, 06 |
| appointments | 01, 02, 03, 04, 05, 06, 07, 08, 09, 10 |
| payments | 01, 02, 04, 05, 08 |
| audit_logs | 03, 06, 10, 11, 12 |

Tabelas exclusivas de um módulo avançado (ex.: embeddings no 13) são criadas dentro do próprio módulo.

## Decisões de modelagem

- **`tenant_id` em todas as tabelas**, mesmo onde daria para chegar nele por join (ex.: `payments` → `appointments`).
  Isso deixa a política de RLS (módulo 07) ser um simples `tenant_id = current_setting(...)` sem join,
  permite índices compostos começando por `tenant_id` (módulo 02) e facilita particionar/shardear por tenant.
  O custo é a desnormalização: hoje nada impede um `appointment` do tenant 1 apontar para um `customer` do tenant 2.
  Isso se resolve com FK composta `(tenant_id, customer_id) → customers (tenant_id, id)`, que exige um
  `UNIQUE (tenant_id, id)`, ou seja, um índice. Fica fora do schema central de propósito (veja a regra abaixo).
- **Só PKs indexadas.** Nenhum `UNIQUE`, nenhum índice secundário, nem nas colunas de FK. Os módulos criam os índices
  para comparar o plano antes/depois. FK sem índice é, inclusive, uma das armadilhas do módulo 02.
- **`bigint` identity em vez de UUID**: 8 bytes, inserção sempre no fim da B-tree, fácil de ler nos exemplos.
  Se precisar de ids não sequenciais/gerados no cliente, prefira `uuidv7()` (nativa a partir do PG 18) a UUID v4.
- **Enums para conjuntos fechados** (status, método, role). Adicionar valor é barato (`ALTER TYPE ... ADD VALUE`),
  remover não é; isso aparece no módulo 08.
- **Dinheiro em `numeric(10,2)`**: nunca `float` (arredondamento binário) nem o tipo `money` (depende de `lc_monetary`).
- **Sempre `timestamptz`.** O banco exibe em `America/Sao_Paulo` (`ALTER DATABASE ... SET timezone` no reset);
  `tenants.timezone` define o horário comercial local (há tenants em Manaus, UTC−4).
- **`ends_at` armazenado**, não calculado: permite `tstzrange(starts_at, ends_at)` e a `EXCLUDE constraint` do módulo 04.
- **`appointments.price` é um snapshot**: o preço de `services` muda com o tempo; o do agendamento não.
- **`payments` é 1:N** com `appointments`: tentativa recusada + tentativa paga, estorno, taxa de no-show.
- **`audit_logs` sem FKs**: log precisa sobreviver à exclusão do que descreve, e o caminho de escrita deve ser barato.
  É a maior tabela e será particionada por mês no módulo 11.

## Seed

Gerado com `generate_series` + `random()`, **determinístico** (`setseed(0.42)`, sem paralelismo): toda execução
de `reset.sql` gera exatamente os mesmos dados, então suas saídas devem bater com as do material.

**Relógio do dataset: `2026-12-15 00:00 -03`.** Agendamentos antes disso são passados, depois são futuros
(até 2027-01-31). Nos exemplos, use esse literal no lugar de `now()`.

| Tabela | Linhas | Tamanho (heap + PK) |
|---|---:|---:|
| tenants | 200 | 80 kB |
| users | 1.586 | 288 kB |
| customers | 158.731 | 21 MB |
| services | 1.231 | 240 kB |
| appointments | 1.267.932 | 189 MB |
| payments | 1.090.040 | 111 MB |
| audit_logs | 3.807.293 | 875 MB |
| **banco `lab`** | | **≈1,2 GB** |

Distribuições que os módulos exploram:

- **Tenants desiguais**: o tenant 1 (“Rede Vida Clínicas”, 100 profissionais) tem 9,9% dos agendamentos;
  a mediana por tenant é ~3,3 mil. Planos: 109 `free`, 54 `pro`, 37 `enterprise`.
- **users**: 200 `owner`, 121 `admin`, 1.265 `staff` (104 inativos, sem agendamentos após 2026-06).
- **appointments.status**: `completed` 78,1% · `cancelled` 12,9% · `no_show` 6,8% · `scheduled` 1,3% · `confirmed` 0,8%.
  30.017 agendamentos futuros; 316.839 com `notes`. Grade de 1 h (09–18 h, seg–sáb), sem sobreposição
  de agendamentos não cancelados do mesmo profissional.
- **payments.status**: `paid` 961.381 · `failed` 49.710 · `pending` 39.784 · `refunded` 39.165.
- **audit_logs.action**: `appointment.created` 1.267.932 · `appointment.status_changed` 1.251.480 ·
  `payment.paid` 1.000.491 · `customer.created` 158.731 · `payment.failed` 49.710 · `payment.created` 39.784 ·
  `payment.refunded` 39.165. Eventos de 2023-01-07 a 2026-12-14 (94.310 antes de 2025).

“Sujeira” proposital em `customers`, para exercícios: 18% sem e-mail, 11.018 e-mails com maiúsculas,
552 grupos de e-mails duplicados no mesmo tenant (ignorando caixa), telefones em dois formatos
(`+55 11 9…` e `(11) 9….-….`).
