# atelie-observability

Microserviço central de observabilidade do ecossistema Ateliê Digital: stack Docker Compose com OpenTelemetry Collector, Prometheus, Loki, Tempo, Pyroscope e Grafana, que recebe métricas, logs, traces e profiles dos demais serviços. O contrato de integração está em [AGENT_INTEGRATION_SPEC.md](./AGENT_INTEGRATION_SPEC.md); o plano completo em [docs/observability-plan.md](./docs/observability-plan.md).

## Pré-requisitos

- Docker Engine/Docker Desktop com Docker Compose **>= 2.24** (os overrides de produção usam `!reset` e `!override`).
- `curl` e `jq` (smoke test, lint de dashboards, scripts de verificação).
- `make` e `bash`.

## Como iniciar os dois projetos (`Atelie-Digital-observability` + `Atelie-Digital`)

> **Prioridade para a configuração de produção:** sempre dê preferência a subir os dois projetos com os overrides de produção (`compose.prod.yaml` — ou `compose.prod-lite.yaml` em VPS com pouca memória), pois eles aplicam isolamento de portas (somente loopback para proxy reverso HTTPS), limites de CPU/RAM, retenção adequada, `OBS_ENV=prod`, collector sem CORS aberto e autenticação OIDC no Grafana.
>
> **Ordem obrigatória:** suba **primeiro** este repositório (`Atelie-Digital-observability`), pois ele cria a rede Docker externa `atelie-observability-net` na qual o `Atelie-Digital` se conecta.

### 1. Modo Produção — Recomendado (prioritário)

#### Passo A — Subir a observabilidade (`Atelie-Digital-observability`)

1. Crie e configure o `.env` de produção (mantenha comentadas as variáveis de dev como `OBS_ENV`, `OTELCOL_CONFIG` e `*_RETENTION_*` para não sobrescrever os defaults de produção):
   ```bash
   cp .env.example .env
   ```
   Preencha no `.env`:
   - `GRAFANA_ROOT_URL=https://obs.<dominio>`
   - `GRAFANA_ADMIN_PASSWORD=<senha-forte>`
   - `GRAFANA_OIDC_CLIENT_SECRET=<secret-do-client-no-keycloak>` (ver [docs/keycloak-client.md](./docs/keycloak-client.md); mantenha `GRAFANA_DISABLE_LOGIN_FORM=false` até validar o login OIDC)
   - `KEYCLOAK_PUBLIC_URL=https://auth.<dominio>`
   - `ATELIE_WEB_ORIGIN=https://<dominio-do-front>` e `FARO_API_KEY=<chave-forte>`
   - `POSTGRES_EXPORTER_DSN=postgresql://obs_monitor:<senha-obs-monitor>@postgres:5432/atelie?sslmode=disable`
   - `AUDIT_POSTGRES_EXPORTER_DSN=postgresql://obs_monitor:<senha-obs-monitor>@<host>:5432/<banco-auditoria>?sslmode=disable` (banco do serviço de auditoria; ver Passo C)
   - `REDIS_EXPORTER_PASSWORD=<senha-do-redis>` (se houver autenticação no Redis)

2. Ative os alvos de scrape do Prometheus em `config/prometheus/targets/` copiando os `.yml.example` correspondentes (`rabbitmq.yml`, `keycloak.yml`, `minio.yml`, `blackbox-health.yml`, `blackbox-tcp.yml`, `blackbox-tls.yml`) e ajustando `env: prod` (detalhes em [config/prometheus/targets/README.md](./config/prometheus/targets/README.md)).

3. Valide a configuração e suba a stack completa de produção:
   ```bash
   make prod-config
   docker compose -f compose.yaml -f compose.prod.yaml --profile full up -d
   ```
   *(Em VPS enxuta de ~1,2 a 1,5 GB de RAM, use o `prod-lite` no lugar do comando acima: `docker compose -f compose.yaml -f compose.prod-lite.yaml --profile tracing up -d` — veja a seção [prod-lite](#prod-lite)).*

4. Exponha apenas `127.0.0.1:3000` (Grafana) e `127.0.0.1:12347/collect` (Faro RUM) atrás do proxy reverso com TLS ([docs/security.md](./docs/security.md)). Nenhuma outra porta é publicada no host em produção.

#### Passo B — Subir o sistema principal (`../Atelie-Digital`)

1. No repositório `../Atelie-Digital`, configure o `.env` de produção com os segredos obrigatórios (`DATABASE_USERNAME`, `DATABASE_PASSWORD`, `KEYCLOAK_ADMIN`, `KEYCLOAK_ADMIN_PASSWORD`, `KEYCLOAK_DB_PASSWORD`, `KEYCLOAK_HOSTNAME`, `KEYCLOAK_ROLES_CLIENT_SECRET`, `MINIO_ACCESS_KEY`, `MINIO_SECRET_KEY`, `SMTP_*`, `ATELIE_WEB_ORIGIN`, `GOOGLE_CLIENT_*`) e alinhe as variáveis de observabilidade:
   - `DEPLOYMENT_ENVIRONMENT=prod`
   - `OBS_MONITOR_PASSWORD=<mesma-senha-do-POSTGRES_EXPORTER_DSN>`
   - `PYROSCOPE_ENABLED=true`

2. Suba a infraestrutura de produção conectada à rede `atelie-observability-net`:
   ```bash
   cd ../Atelie-Digital
   docker compose -f compose.prod.yaml -f compose.prod.observability.yaml --env-file .env up -d
   ```

3. Construa e suba o container do `atelie-core` na mesma rede com alias DNS `atelie-core` (a porta `8081` do Actuator fica restrita à rede interna para o Prometheus raspar `/actuator/prometheus`):
   ```bash
   docker build -t atelie-core:prod .
   docker run -d --name atelie-core --restart unless-stopped \
     --env-file .env \
     --network atelie-prod_default \
     -p 127.0.0.1:8080:8080 \
     -e DEPLOYMENT_ENVIRONMENT=prod \
     -e OTEL_SERVICE_NAME=atelie-core \
     -e OTEL_RESOURCE_ATTRIBUTES=service.namespace=atelie-digital,deployment.environment.name=prod,deployment.environment=prod \
     -e OTEL_EXPORTER_OTLP_ENDPOINT=http://otel-collector:4317 \
     -e OTEL_EXPORTER_OTLP_PROTOCOL=grpc \
     -e OTEL_TRACES_EXPORTER=otlp \
     -e OTEL_LOGS_EXPORTER=otlp \
     -e OTEL_METRICS_EXPORTER=none \
     -e PYROSCOPE_ENABLED=true \
     -e PYROSCOPE_APPLICATION_NAME=atelie-core \
     -e PYROSCOPE_SERVER_ADDRESS=http://pyroscope:4040 \
     -e PYROSCOPE_LABELS=service.namespace=atelie-digital,deployment.environment=prod \
     atelie-core:prod
   docker network connect --alias atelie-core atelie-observability-net atelie-core
   ```

#### Passo C — Subir o serviço de auditoria (`../Audit`)

1. No `.env` do `Audit`, aponte `DATABASE_URL`/`DATABASE_SCHEMA` para o banco de auditoria e suba com o override de observabilidade (alias `atelie-logs`, porta de gerenciamento `8081` só na rede interna):
   ```bash
   cd ../Audit
   docker compose -f docker-compose.yaml -f docker-compose.observability.yaml up -d --build
   ```
2. Com as migrações aplicadas (o `entrypoint.sh` roda `alembic upgrade head`), crie o usuário de monitoramento no banco de auditoria com `scripts/observability/setup-obs-monitor.sql` do `Audit` (detalhes em [infra compartilhada §1.1](./docs/integrations/infra-compartilhada.md#11-banco-do-serviço-de-auditoria-atelie-logs-repositório-audit)).
3. Nesta stack, ative `config/prometheus/targets/services.yml` e `blackbox-health.yml` com os modelos do `atelie-logs` em [docs/integrations/templates/](./docs/integrations/templates/) e confira o dashboard **10 · Saúde do banco de auditoria**.

### 2. Modo Desenvolvimento Local (alternativa para ambiente local)

1. Suba o aplicativo para criar `atelie_default`:
   ```bash
   cd ../Atelie-Digital
   docker compose up -d --build
   ```
2. Suba a observabilidade com os alvos de dev:
   ```bash
   cd ../observability
   make env && make targets-dev && make up-full
   ```
3. Conecte o aplicativo à rede de métricas e confira os alvos:
   ```bash
   cd ../Atelie-Digital
   docker compose -f compose.yaml -f compose.observability.yaml up -d --no-build
   cd ../observability
   make smoke
   ```

No desenvolvimento local, suba primeiro `../Atelie-Digital` para criar a rede
`atelie_default`, usada pelo Grafana para acessar o Keycloak e pelo Nginx para
acessar o Grafana. Abra o painel em http://localhost/grafana/ e entre com um
usuário do Keycloak que tenha a role `ADMIN`. Rode `make help` para ver os alvos.

## Status dos Dashboards

Os dashboards são provisionados automaticamente em `config/grafana/provisioning/dashboards/json/`. Estado atual da integração com o `Atelie-Digital`:

### Funcionando

| Dashboard | O que exibe hoje | Observações |
|---|---|---|
| **00 · Saúde da Observabilidade** (`00-observability-self.json`) | Saúde (`up`) de Prometheus, Collector, Loki, Tempo, Grafana, Pyroscope e Alloy; taxas de ingestão/falha OTLP; filas/RSS do Collector; séries TSDB; logs e traces recentes de `atelie-digital`. | 100% operacional. |
| **01 · Executive SLO** (`01-executive-slo.json`) | Disponibilidade, objetivo, error budget remanescente, burn rate (1h/6h), razão de erro (5m/1h), `up` por job e `probe_success` (Blackbox) para `vitrine`, `checkout`, `webhooks`, `outbox` e `carrinho`. | Calcula assim que há tráfego nas respectivas rotas (sem tráfego exibe *No data* por design para não tratar ociosidade como erro). |
| **02 · Core RED + JVM + Modulith** (`02-atelie-core-red-jvm.json`) | Taxa, % erro 5xx e latência (`p50`/`p95`/`p99`) HTTP por rota; memória JVM, GC, threads, CPU e classes; pool HikariCP; threads Tomcat e executores; invocações/eventos do Spring Modulith; cache Caffeine e traces com erro. | Painéis de `http_client` populam quando o `atelie-core` executa chamadas HTTP de saída. |
| **04 · Outbox / RabbitMQ / Jobs** (`04-outbox-rabbitmq-jobs.json`) | Backlog da Outbox por status, eventos `DEAD`, idade do `PENDING` mais antigo, taxa de processamento da Outbox, filas/mensagens/consumers do RabbitMQ e execuções/duração `p95` dos jobs Quartz (`payment_reconciliation`, `subaccount_reconciliation`, `withdrawal_event_recovery`). | Painéis específicos de `atelie_job_items_recovered_total`, `atelie_worker_*` e `atelie_audit_*` aguardam instrumentação/serviços correspondentes. |
| **06 · Infraestrutura (Postgres, Redis, MinIO, Keycloak)** (`06-infra-postgres-redis-minio-kc.json`) | PostgreSQL (`pg_up`, cache hit, deadlocks, conexões, TPS, tamanho dos bancos e top queries via `pg_stat_statements`), Redis (`redis_up`, AOF, clientes, memória, ops/s, hits/misses), MinIO (nós, capacidade, S3), Keycloak (HTTP e logins/erros), Containers (`cAdvisor`) e Host (`node-exporter`). | `Memória usada / max` do Redis requer `--maxmemory` configurado; `Replication lag` só popula se houver réplica PostgreSQL. |
| **10 · Saúde do banco de auditoria** (`10-audit-database-health.json`) | Banco do `atelie-logs` (repo `Audit`): disponibilidade vista pelo exporter e pelo serviço, tempo desde o último log, atraso evento → gravação (p50/p95/p99), volume por serviço de origem e ação, detecção de `UPDATE`/`DELETE` na trilha append-only, revisão Alembic, tamanho/crescimento/índices/vacuum de `audit_log`, duração das gravações por fila, pool de conexões do serviço, conexões, transações e locks. | Requer as migrações e o `setup-obs-monitor.sql` do `Audit`, `AUDIT_POSTGRES_EXPORTER_DSN` e perfil `infra`/`full`; os painéis do serviço exigem os targets `services.yml`/`blackbox-health.yml` do `atelie-logs`. Alertas `atelie-*-auditoria-*` em [docs/alerting.md](./docs/alerting.md). |

### Parciais ou não funcionando (por recurso/serviço pendente)

| Dashboard | Status | O que está pendente |
|---|---|---|
| **05 · Integrações externas** (`05-external-integrations.json`) | **Parcial** | Probes HTTP/TCP do Blackbox funcionam, e `atelie_external_call_*` / `http_client_requests_*` populam quando há chamadas a ViaCEP, Melhor Envio, AbacatePay ou Keycloak Admin. **Pendente:** dependência `resilience4j` no backend (painéis de Circuit Breaker/Retries) e domínio HTTPS em `targets/blackbox-tls.yml` (expiração TLS). |
| **03 · Orders / PIX / Financeiro** (`03-orders-pix-financial.json`) | **Não funcionando** | Instrumentação das métricas de domínio no `Atelie-Digital` (`atelie.checkout.*`, `atelie.payment.*`, `atelie.webhook.received`, `atelie.withdrawal.requested`, `atelie.subaccount.provisioning`). |
| **07 · Frontend RUM (Web Vitals)** (`07-frontend-rum-web-vitals.json`) | **Não funcionando** | Aplicação frontend (`atelie-web`) instrumentada com `@grafana/faro-web-sdk` e `@grafana/faro-web-tracing` apontando para o Alloy (`:12347/collect`). |
| **08 · Teste de carga k6** (`08-load-test-k6.json`) | **Sob demanda / Parcial** | Profundidade/drenagem de fila e CPU/memória do `atelie-core` funcionam. **Pendente:** séries `k6_*` só existem ao executar `make load-test`, e a contagem de réplicas do worker depende da criação do `atelie-worker`. |
| **09 · Worker pesado** (`09-heavy-worker.json`) | **Não funcionando** | Implementação e deploy do serviço `atelie-worker` na rede `atelie-observability-net` expondo `/actuator/prometheus` e métricas `atelie_worker_*`. |

## Arquitetura

```mermaid
flowchart LR
  subgraph Apps["Serviços (outros repositórios)"]
    BE["Backends JVM/Node/Python"]
    WEB["atelie-web (Faro SDK)"]
    K6["k6 (perfil loadtest)"]
  end
  BE -- "OTLP :4317/:4318" --> OC["OTel Collector<br/>(LGPD + memory_limiter)"]
  BE -- "Pyroscope :4040" --> PY["Pyroscope"]
  WEB -- "Faro /collect :12347" --> AL["Alloy"]
  K6 -- "remote write" --> PR
  OC --> PR["Prometheus"]
  OC --> LK["Loki"]
  OC --> TP["Tempo"]
  AL --> LK
  AL --> TP
  AL --> PR
  PR -. "scrape /actuator/prometheus,<br/>exporters, blackbox" .-> BE
  TP -- "span metrics" --> PR
  PR --> GF["Grafana"]
  LK --> GF
  TP --> GF
  PY --> GF
  GF -- "alertas" --> NT["E-mail / Discord / Slack / Telegram"]
```

Fluxos de ingestão: sinais OTLP entram pelo Collector (que redige PII e roteia para Prometheus, Loki e Tempo); RUM entra pelo Alloy (Faro); profiles vão direto ao Pyroscope; métricas pull (`/actuator/prometheus`, exporters, Blackbox) são raspadas pelo Prometheus; o k6 escreve no Prometheus por remote write. Configs em `config/<serviço>/`.

## Perfis

Sem perfil, sobe o **core**. Perfis se somam (`docker compose --profile infra --profile rum up -d`). RAM aproximada, somando os limites dos overrides de prod (uso real costuma ser menor):

| Perfil | Serviços adicionados | Alvo make | RAM aproximada |
|---|---|---|---|
| (core) | otel-collector, prometheus, loki, tempo, grafana | `make up` | ~2,5 GB (limites prod 3,5 GB) |
| `profiling` | pyroscope | `make up-profiling` | +0,3 a 0,5 GB |
| `rum` | alloy (Faro) | `make up-rum` | +0,2 a 0,4 GB |
| `infra` | blackbox, cadvisor, node-exporter, postgres-exporter, postgres-exporter-audit, redis-exporter | `make up-infra` | +0,3 a 0,4 GB |
| `full` | profiling + rum + infra (sem k6) | `make up-full` | ~4 a 5 GB |
| `loadtest` | k6 (nunca sobe com `full`) | `scripts/run-load-test.sh` | efêmero |

`prod-lite` não é um perfil: é o override [compose.prod-lite.yaml](./compose.prod-lite.yaml) (~1,2 a 1,5 GB), descrito abaixo.

## Portas

Todas publicadas em `127.0.0.1` (`OBS_BIND_ADDR`). Detalhes e política em [docs/security.md](./docs/security.md).

| Porta | Serviço | dev | prod | prod-lite |
|---|---|---|---|---|
| 3000 | Grafana | host | host (atrás do proxy) | host (atrás do proxy) |
| 4317 / 4318 | OTel Collector (OTLP gRPC/HTTP) | host | só rede Docker | só rede Docker |
| 9090 | Prometheus (inclui remote write do k6) | host | só rede Docker | só rede Docker |
| 3100 | Loki | host | só rede Docker | só rede Docker |
| 3200 | Tempo (HTTP) | host | só rede Docker | só rede Docker (perfil `tracing`) |
| 4040 | Pyroscope | host (`profiling`/`full`) | só rede Docker | não sobe |
| 12347 | Alloy Faro (RUM) | host (`rum`/`full`) | host (atrás do proxy, só `/collect`) | não sobe |
| 12345 | UI do Alloy | host | removida | não sobe |
| 9115 | Blackbox Exporter | host (`infra`/`full`) | só rede Docker | não sobe |

## Endpoints de ingestão

Contrato do [spec §1](./AGENT_INTEGRATION_SPEC.md). Serviços containerizados entram na rede externa `atelie-observability-net`.

| Sinal | Protocolo | Endpoint interno (Docker) | Endpoint local dev (host) | Destino |
|---|---|---|---|---|
| Traces, métricas e logs | OTLP gRPC (preferencial) | `http://otel-collector:4317` | `http://127.0.0.1:4317` | Collector, depois Tempo/Prometheus/Loki |
| Traces, métricas e logs | OTLP HTTP | `http://otel-collector:4318` | `http://127.0.0.1:4318` | idem |
| Continuous profiling | Pyroscope HTTP | `http://pyroscope:4040` | `http://127.0.0.1:4040` | Pyroscope |
| Frontend RUM | Grafana Faro HTTP | `http://alloy:12347/collect` | `http://127.0.0.1:12347/collect` (prod: `https://rum.<dominio>/collect`) | Alloy, depois Loki/Tempo/Prometheus |
| Scrape de métricas (pull) | HTTP GET `/actuator/prometheus` | `http://<servico>:8081/actuator/prometheus` | n/a | Prometheus (job por serviço, réplicas via DNS SD) |
| Métricas do teste de carga | Prometheus remote write | `http://prometheus:9090/api/v1/write` | `http://127.0.0.1:9090/api/v1/write` | Prometheus |
| Health / probes sintéticos | HTTP GET | porta de management do serviço (ex.: `:8081`) | n/a | Blackbox Exporter |

## Comandos make

| Comando | O que faz |
|---|---|
| `make env` | Cria `.env` a partir de `.env.example` (se não existir) |
| `make targets-dev` | Ativa os targets `file_sd` padrão de dev (`rabbitmq`, `keycloak`, `minio`, `blackbox-health`, `blackbox-tcp`) |
| `make up` / `up-full` / `up-infra` / `up-rum` / `up-profiling` | Sobe o core ou o perfil indicado |
| `make down` | Derruba tudo (todos os perfis) e remove órfãos |
| `make ps` / `make logs S=<servico>` | Lista containers / segue logs |
| `make validate` | Validação estática das configs (`scripts/validate.sh`) |
| `make smoke` | Smoke test ponta a ponta com a stack de pé |
| `make lgpd` | Teste de redação de PII |
| `make load-test` | Teste de carga k6 (veja a seção própria) |
| `make prod-config` / `make prod-lite-config` | Valida os overrides de produção |

## Conectando um serviço

Guia completo, com contrato OTel, targets do Prometheus, gateways e receitas por stack: [docs/integrations/ONBOARDING.md](./docs/integrations/ONBOARDING.md). Templates em [docs/integrations/templates/](./docs/integrations/templates/) (compose, `.env` OTel, targets file_sd, Faro, gateway). Para verificar a integração, use `docs/integrations/templates/verify-service.sh`. Alvos externos (RabbitMQ, Keycloak, MinIO, serviços, blackbox) entram como arquivos em `config/prometheus/targets/` (copie os `.yml.example`; veja o [README dos targets](./config/prometheus/targets/README.md)).

## Detalhes do override de produção

[compose.prod.yaml](./compose.prod.yaml) (passo a passo de subida em [Modo Produção](#1-modo-produção--recomendado-prioritário)) aplica limites de memória/CPU, retenção longa (Prometheus 90d/20GB; Loki, Tempo e Pyroscope 720h), restart `always`, logs 50m x 5, `OBS_ENV=prod`, collector com `otel-collector.prod.yaml` (sem CORS) e **remove as portas** exceto Grafana (`127.0.0.1:3000`) e Faro (`127.0.0.1:12347`). Grafana sobe com OIDC/Keycloak, cookie `secure` e `enforce_domain`.

Validação adicional e backup antes do go-live: `make prod-config` (com `GRAFANA_OIDC_CLIENT_SECRET` definido) e `scripts/backup-configs.sh`. Segurança, matriz de exposição e LGPD: [docs/security.md](./docs/security.md).

## prod-lite

Perfil mínimo para VPS/Raspberry Pi (~1,2 a 1,5 GB): [compose.prod-lite.yaml](./compose.prod-lite.yaml).

```bash
docker compose -f compose.yaml -f compose.prod-lite.yaml up -d                      # sem traces
docker compose -f compose.yaml -f compose.prod-lite.yaml --profile tracing up -d    # com Tempo
```

Sobe prometheus (384M, 15d/5GB), grafana (256M, login básico, sem anônimo), loki (256M, 168h), otel-collector (192M, `memory_limit` 150) e cAdvisor (128M); Tempo é opcional (`tracing`, 384M). Sem Pyroscope, Alloy e exporters extras. Dashboards úteis: 01, 02, 04, 08 e 09. Sem `--profile tracing` o collector enfileira os traces para o Tempo ausente, tenta de novo por até ~5 min e então os descarta, registrando avisos `failed to connect to tempo:4317` (esperado; logs e métricas seguem normais; ver Troubleshooting). Medido na revisão S9 (Docker Desktop, ocioso após 2 min): ~345 MiB somados sem Tempo, ~572 MiB com Tempo (limites: 1,2 GB / 1,6 GB).

## Alertas

Regras, contact points e política de notificação (Grafana Unified Alerting): [docs/alerting.md](./docs/alerting.md). Regras de SLO e de teste de carga ficam em `config/prometheus/rules/`.

## Teste de carga

k6 contra o endpoint de processamento pesado, com anotações no Grafana, métricas no Prometheus (`testid`) e medição de drenagem de fila:

```bash
scripts/run-load-test.sh --scenario smoke --instances 1 --queue <fila>
```

Passo a passo, cenários (`smoke`, `load`, `stress`) e como ler o dashboard 08: [load-tests/README.md](./load-tests/README.md). Critérios de aceite a preencher antes da execução oficial: [load-tests/ACCEPTANCE.md](./load-tests/ACCEPTANCE.md).

## Testes

| Teste | Comando | Exige stack de pé? |
|---|---|---|
| Validação estática (compose, collector, Prometheus, Loki, Tempo, Pyroscope, Alloy, Blackbox, Grafana, shellcheck, LGPD, segredos) | `make validate` ou `scripts/validate.sh --only <item>` | Não (usa containers descartáveis) |
| Smoke ponta a ponta (trace, log, métrica e profile sintéticos) | `make smoke` (`--dry-run`, `--json`) | Sim |
| Redação de PII (LGPD) | `make lgpd` (`--dry-run`) | Sim |
| Lint das queries dos dashboards | `scripts/lint-dashboards.sh` (`--self-test` sem stack) | Sim |
| CI | [.github/workflows/validate.yml](./.github/workflows/validate.yml): `validate.sh`, depois smoke com core + profiling + rum | n/a |

## Backup

`scripts/backup-configs.sh` gera `backups/atelie-observability-configs-<UTC>.tar.gz` com `config/`, `compose*.yaml` e `.env.example`. `--include-env` inclui o `.env` (contém segredos; cifre). `--with-prometheus-snapshot` também tira um snapshot do TSDB via `/api/v1/admin/tsdb/snapshot`, o que exige `--web.enable-admin-api` no Prometheus (desligado por padrão; habilite só pontualmente).

## Troubleshooting

| Problema | Causa provável | O que fazer |
|---|---|---|
| `port is already allocated` ao subir | Outro processo usa 3000, 9090, 4317 etc. | `lsof -nP -iTCP:3000 -sTCP:LISTEN`; pare o processo ou mude `GRAFANA_PORT` no `.env` |
| Apps recebem erro/`UNAVAILABLE` e o collector loga `data refused due to high memory usage` | `memory_limiter` do collector atingido | Aumente `OTELCOL_MEMORY_LIMIT_MIB` (e o `mem_limit` do override); reduza volume (amostragem, `batch`) |
| Loki devolve 400 `entry too far behind` / `timestamp too old` | `reject_old_samples_max_age: 168h`: log mais antigo que 7 dias | Reenvie só dados recentes; ajuste o limite em `config/loki/loki-config.yaml` se for backfill deliberado |
| Loki rejeita com `max label names per series` ou `stream limit` | Atributo de alta cardinalidade virou label | Mantenha-o como structured metadata (ver `config.alloy` e collector); não promova `trace_id`, `user_id` etc. a label |
| Painéis de RED/serviço sem dados vindos de traces (Tempo sem span metrics) | `metrics_generator` do Tempo sem remote write ou sem tráfego com spans | Confirme `processors: [service-graphs, span-metrics, ...]` em `config/tempo/tempo-config.yaml` e que `traces_spanmetrics_calls_total` existe no Prometheus; envie spans de servidor com `service.name` |
| Dashboards "No data" logo após subir | Serviços ainda não integrados (jobs `atelie-core`, `atelie-worker`, RabbitMQ etc. sem alvo) | Esperado antes da integração; siga o [ONBOARDING](./docs/integrations/ONBOARDING.md) e confira `up` em Prometheus > Status > Targets |
| OIDC: `redirect_uri` inválido / loop de login | `GRAFANA_ROOT_URL` difere da URL pública ou do redirect cadastrado no Keycloak | Alinhe `GRAFANA_ROOT_URL`, `KEYCLOAK_PUBLIC_URL` e o redirect `https://obs.<dominio>/login/generic_oauth` no client ([docs/keycloak-client.md](./docs/keycloak-client.md)) |
| cAdvisor com métricas incompletas ou erro de mount no macOS | Docker Desktop roda numa VM; `/dev/disk` e outros mounts não existem | Aceite métricas reduzidas ou remova os mounts ausentes; node-exporter também mostra a VM, não o host |
| Alvo novo em `config/prometheus/targets/*.yml` não aparece | `file_sd` só lê arquivos YAML válidos com extensão `.yml`/`.yaml` no padrão do job; o aviso de mudança (inotify) pode não atravessar o bind mount no Docker Desktop, e a releitura periódica é lenta (padrão 5m) | Confira a extensão e a sintaxe (`yq`), aguarde o refresh ou rode `curl -X POST http://127.0.0.1:9090/-/reload` (lifecycle habilitado); em último caso `docker compose restart prometheus` |
| prod-lite: logs de retry do collector para o Tempo | Sem `--profile tracing`, o exporter de traces não tem destino | Suba com `--profile tracing` ou aceite o ruído (ver nota no compose.prod-lite.yaml) |
| `docker compose` acusa `!reset`/`!override` inválido | Compose < 2.24 | Atualize o Docker Compose |

## Versões

Imagens pinadas e justificativas: [docs/VERSIONS.md](./docs/VERSIONS.md).
