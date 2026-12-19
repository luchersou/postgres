-- postgres-lab: central schema
-- Multi-tenant SaaS for service scheduling (barbershops, clinics, studios, salons).
--
-- Rules for this file:
--   * Only PRIMARY KEY, FOREIGN KEY, CHECK and NOT NULL constraints.
--   * No secondary indexes and no UNIQUE constraints (they create indexes):
--     the modules create them to compare plans before/after.

-- ---------------------------------------------------------------------------
-- Enum types
-- ---------------------------------------------------------------------------
CREATE TYPE business_type      AS ENUM ('barbershop', 'clinic', 'studio', 'salon');
CREATE TYPE tenant_plan        AS ENUM ('free', 'pro', 'enterprise');
CREATE TYPE user_role          AS ENUM ('owner', 'admin', 'staff');
CREATE TYPE appointment_status AS ENUM ('scheduled', 'confirmed', 'completed', 'cancelled', 'no_show');
CREATE TYPE payment_status     AS ENUM ('pending', 'paid', 'failed', 'refunded');
CREATE TYPE payment_method     AS ENUM ('pix', 'credit_card', 'debit_card', 'cash');

-- ---------------------------------------------------------------------------
-- tenants: companies that subscribe to the SaaS
-- ---------------------------------------------------------------------------
CREATE TABLE tenants (
    id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name          text          NOT NULL,
    slug          text          NOT NULL CHECK (slug ~ '^[a-z0-9-]+$'),
    business_type business_type NOT NULL,
    plan          tenant_plan   NOT NULL DEFAULT 'free',
    timezone      text          NOT NULL DEFAULT 'America/Sao_Paulo',
    created_at    timestamptz   NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------------
-- users: employees of a tenant (they log in to the SaaS)
-- ---------------------------------------------------------------------------
CREATE TABLE users (
    id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    tenant_id  bigint      NOT NULL REFERENCES tenants (id),
    name       text        NOT NULL,
    email      text        NOT NULL,
    role       user_role   NOT NULL DEFAULT 'staff',
    is_active  boolean     NOT NULL DEFAULT true,
    created_at timestamptz NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------------
-- customers: end customers of a tenant (people who book appointments)
-- ---------------------------------------------------------------------------
CREATE TABLE customers (
    id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    tenant_id  bigint      NOT NULL REFERENCES tenants (id),
    name       text        NOT NULL,
    email      text,                       -- optional: not every walk-in customer leaves one
    phone      text,
    birth_date date,
    created_at timestamptz NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------------
-- services: what each tenant sells
-- ---------------------------------------------------------------------------
CREATE TABLE services (
    id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    tenant_id        bigint        NOT NULL REFERENCES tenants (id),
    name             text          NOT NULL,
    description      text,
    price            numeric(10,2) NOT NULL CHECK (price >= 0),
    duration_minutes integer       NOT NULL CHECK (duration_minutes > 0),
    is_active        boolean       NOT NULL DEFAULT true,
    created_at       timestamptz   NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------------
-- appointments: a customer booked a service with a staff member
-- ---------------------------------------------------------------------------
CREATE TABLE appointments (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    tenant_id   bigint             NOT NULL REFERENCES tenants (id),
    customer_id bigint             NOT NULL REFERENCES customers (id),
    staff_id    bigint             NOT NULL REFERENCES users (id),
    service_id  bigint             NOT NULL REFERENCES services (id),
    starts_at   timestamptz        NOT NULL,
    ends_at     timestamptz        NOT NULL,
    status      appointment_status NOT NULL DEFAULT 'scheduled',
    price       numeric(10,2)      NOT NULL CHECK (price >= 0),  -- price snapshot at booking time
    notes       text,
    created_at  timestamptz        NOT NULL DEFAULT now(),
    updated_at  timestamptz        NOT NULL DEFAULT now(),
    CONSTRAINT appointments_time_order CHECK (ends_at > starts_at)
);

-- ---------------------------------------------------------------------------
-- payments: payment attempts for an appointment (0..N per appointment)
-- ---------------------------------------------------------------------------
CREATE TABLE payments (
    id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    tenant_id      bigint         NOT NULL REFERENCES tenants (id),
    appointment_id bigint         NOT NULL REFERENCES appointments (id),
    amount         numeric(10,2)  NOT NULL CHECK (amount > 0),
    method         payment_method NOT NULL,
    status         payment_status NOT NULL DEFAULT 'pending',
    paid_at        timestamptz,
    created_at     timestamptz    NOT NULL DEFAULT now(),
    -- paid_at is filled exactly when money actually moved
    CONSTRAINT payments_paid_at_consistency CHECK (
        (status IN ('paid', 'refunded')) = (paid_at IS NOT NULL)
    )
);

-- ---------------------------------------------------------------------------
-- audit_logs: append-only event log (large; partitioned in module 11)
-- No foreign keys on purpose: logs must outlive the rows they describe
-- and the write path must stay cheap.
-- ---------------------------------------------------------------------------
CREATE TABLE audit_logs (
    id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    tenant_id     bigint      NOT NULL,
    actor_user_id bigint,                  -- NULL = customer/self-service or system
    entity_type   text        NOT NULL,
    entity_id     bigint      NOT NULL,
    action        text        NOT NULL,
    payload       jsonb       NOT NULL DEFAULT '{}',
    created_at    timestamptz NOT NULL DEFAULT now()
);
