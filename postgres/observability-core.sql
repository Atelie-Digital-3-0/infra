-- Usuario somente leitura do postgres_exporter (atelie-observability). Idempotente: roda a cada `up`.
-- pg_monitor da acesso as views de estatistica; SELECT so nas 3 tabelas de backlog (sem dados pessoais).
-- As tabelas sao criadas pelo Flyway do atelie-core: se ainda nao existirem, rode este script de novo depois.
\set ON_ERROR_STOP on
\getenv monitor_password OBS_MONITOR_PASSWORD

SELECT format('CREATE ROLE obs_monitor LOGIN PASSWORD %L', :'monitor_password')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'obs_monitor') \gexec

SELECT format('ALTER ROLE obs_monitor WITH LOGIN PASSWORD %L', :'monitor_password') \gexec

GRANT pg_monitor TO obs_monitor;

-- Extensao para metricas de top queries no postgres_exporter (--collector.stat_statements).
-- Depende de shared_preload_libraries=pg_stat_statements (definido em compose.*observability.yaml).
DO $$
BEGIN
    IF EXISTS (
        SELECT 1 FROM pg_settings
        WHERE name = 'shared_preload_libraries' AND setting LIKE '%pg_stat_statements%'
    ) THEN
        CREATE EXTENSION IF NOT EXISTS pg_stat_statements WITH SCHEMA public;
    ELSE
        RAISE NOTICE 'shared_preload_libraries sem pg_stat_statements; extensao ignorada';
    END IF;
END $$;

DO $$
DECLARE
    target text;
BEGIN
    FOREACH target IN ARRAY ARRAY['integration.outbox_event', 'orders.webhook_events', 'accounts.withdrawal_events']
    LOOP
        IF to_regclass(target) IS NOT NULL THEN
            EXECUTE format('GRANT USAGE ON SCHEMA %I TO obs_monitor', split_part(target, '.', 1));
            EXECUTE format('GRANT SELECT ON %s TO obs_monitor', target);
        ELSE
            RAISE NOTICE 'Tabela % ainda nao existe (Flyway do atelie-core nao rodou); grant ignorado', target;
        END IF;
    END LOOP;
END $$;
