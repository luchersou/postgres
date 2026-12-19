-- postgres-lab: bring the database back to its initial state
-- (central schema + seed, primary keys only, fresh statistics).
--
-- Usage (from the repo root):
--   docker compose exec db psql -U postgres -d lab -f /sql/reset.sql
--
-- Takes a few minutes: it regenerates the whole dataset.

\set ON_ERROR_STOP on
\timing off
SET client_min_messages = warning;

-- Everything the modules create lives in schema "public" (tables, indexes,
-- extensions, functions, policies...) and goes away with it.
DROP SCHEMA IF EXISTS public CASCADE;
-- Same ownership/privileges as a fresh PG 15+ database
CREATE SCHEMA public AUTHORIZATION pg_database_owner;
GRANT USAGE ON SCHEMA public TO PUBLIC;

-- Display timestamps in the dataset's local time (takes effect on new sessions)
SELECT format('ALTER DATABASE %I SET timezone TO %L', current_database(), 'America/Sao_Paulo') \gexec
SET timezone = 'America/Sao_Paulo';

\echo '==> schema'
\ir 00-schema.sql
\echo '==> seed (this takes a while)'
\ir 01-seed.sql

\echo '==> vacuum + analyze'
-- Fresh visibility map (index-only scans) and planner statistics
VACUUM (ANALYZE);
-- Zero the cumulative statistics (pg_stat_user_tables etc.) used by the modules
SELECT pg_stat_reset() \gset
CHECKPOINT;

\echo '==> done'
SELECT 'tenants' AS table_name, count(*) AS rows FROM tenants
UNION ALL SELECT 'users', count(*) FROM users
UNION ALL SELECT 'customers', count(*) FROM customers
UNION ALL SELECT 'services', count(*) FROM services
UNION ALL SELECT 'appointments', count(*) FROM appointments
UNION ALL SELECT 'payments', count(*) FROM payments
UNION ALL SELECT 'audit_logs', count(*) FROM audit_logs;
