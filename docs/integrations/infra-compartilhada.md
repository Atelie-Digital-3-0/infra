# Habilitação da infraestrutura compartilhada

Passos a executar nos repositórios do Atelie-Digital (plano §8.4, spec §9) para que
o `atelie-observability` consiga coletar métricas de PostgreSQL, Redis, RabbitMQ,
Keycloak e MinIO. Todos os valores abaixo são placeholders.

## 0. Rede compartilhada (todos os componentes)

Cada serviço a ser observado precisa estar na rede `atelie-observability-net`:

```yaml
services:
  postgres:   # repetir para redis, rabbitmq, keycloak, minio, atelie-core, atelie-worker
    networks: [default, atelie-observability-net]

networks:
  atelie-observability-net:
    external: true
    name: atelie-observability-net
```

A rede é criada ao subir a stack de observabilidade. Os arquivos de targets
ficam em `config/prometheus/targets/`; copie o `*.yml.example` correspondente para
`*.yml` (o Prometheus recarrega em até 30s).

## 1. PostgreSQL

- Habilitar `pg_stat_statements` (`shared_preload_libraries = 'pg_stat_statements'`,
  reiniciar e `CREATE EXTENSION IF NOT EXISTS pg_stat_statements;`).
- Criar o usuário somente leitura de monitoramento:

```sql
CREATE ROLE obs_monitor WITH LOGIN PASSWORD 'change-me';
GRANT pg_monitor TO obs_monitor;
GRANT CONNECT ON DATABASE atelie TO obs_monitor;

-- Backlog usado por config/prometheus/queries/postgres-custom.yml
GRANT USAGE ON SCHEMA integration, orders, accounts TO obs_monitor;
GRANT SELECT ON integration.outbox_event  TO obs_monitor;
GRANT SELECT ON orders.webhook_events     TO obs_monitor;
GRANT SELECT ON accounts.withdrawal_events TO obs_monitor;
```

- `.env`: `POSTGRES_EXPORTER_DSN=postgresql://obs_monitor:<senha>@postgres:5432/atelie?sslmode=disable`
- Perfil `infra`/`full` (`postgres-exporter`). Scrape é estático no `prometheus.yml`;
  não há arquivo de targets.
- Revisar os nomes de coluna marcados `CONFIRMAR NO SCHEMA` em `postgres-custom.yml`.
- Para o `keycloak-db`, usar um segundo exporter ou DSN próprio (fora deste escopo).

## 2. Redis

- Nenhuma alteração no Redis; apenas conectar à rede compartilhada.
- `.env`: `REDIS_EXPORTER_ADDR=redis://redis:6379` e, se houver senha,
  `REDIS_EXPORTER_PASSWORD=<senha>`.
- Perfil `infra`/`full` (`redis-exporter`). Sem arquivo de targets.

## 3. RabbitMQ

- Habilitar o plugin: `rabbitmq-plugins enable rabbitmq_prometheus` (porta interna `15692`).
  Não publicar a porta no host.
- Declarar filas duráveis com DLQ no padrão `<dominio>.<fluxo>.dead`
  (ex.: `orders.payment.dead`); o plugin descobre as filas automaticamente.
- Targets: copiar `config/prometheus/targets/rabbitmq.yml.example` para `rabbitmq.yml`
  (`rabbitmq:15692`).

## 4. Keycloak

- Variáveis: `KC_METRICS_ENABLED=true` e `KC_HEALTH_ENABLED=true`. Métricas e health
  são servidos na porta de gerenciamento `9000` (`/metrics`, `/health`), só na rede interna.
- Targets: copiar `config/prometheus/targets/keycloak.yml.example` para `keycloak.yml`
  (`keycloak:9000`).
- Para o login OIDC do Grafana: `GRAFANA_OIDC_ENABLED`, `KEYCLOAK_URL`, `KEYCLOAK_REALM`,
  `GRAFANA_OIDC_CLIENT_ID`, `GRAFANA_OIDC_CLIENT_SECRET` no `.env`.

## 5. MinIO

- Variável: `MINIO_PROMETHEUS_AUTH_TYPE=public`, somente porque o MinIO fica na rede
  interna Docker, sem exposição pública. Fora disso, usar token JWT
  (`mc admin prometheus generate`) no scrape.
- Métricas em `/minio/v2/metrics/cluster`.
- Targets: copiar `config/prometheus/targets/minio.yml.example` para `minio.yml`
  (`minio:9000`).

## 6. Aplicação (atelie-core / atelie-worker)

- Réplicas descobertas por DNS (`dns_sd_configs` tipo A, porta `8081`,
  `/actuator/prometheus`); basta estar na rede compartilhada com os nomes
  `atelie-core` e `atelie-worker`.
- Para serviços externos (blackbox), usar os `blackbox-*.yml.example` e `services.yml.example`.

## Checklist

| Componente | Habilitar | Arquivo de targets | Variável `.env` |
|---|---|---|---|
| PostgreSQL | `obs_monitor`, `pg_monitor`, GRANTs, `pg_stat_statements` | nenhum | `POSTGRES_EXPORTER_DSN` |
| Redis | rede compartilhada | nenhum | `REDIS_EXPORTER_ADDR`, `REDIS_EXPORTER_PASSWORD` |
| RabbitMQ | `rabbitmq_prometheus`, DLQ `.dead` | `rabbitmq.yml` | nenhuma |
| Keycloak | `KC_METRICS_ENABLED`, `KC_HEALTH_ENABLED` | `keycloak.yml` | `KEYCLOAK_*` (OIDC) |
| MinIO | `MINIO_PROMETHEUS_AUTH_TYPE=public` (só interno) | `minio.yml` | nenhuma |
