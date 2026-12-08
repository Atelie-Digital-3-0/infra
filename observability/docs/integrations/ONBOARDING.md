# Onboarding de serviços no atelie-observability

Guia passo a passo para conectar um serviço à stack. Contrato normativo: [`../observability-agent-spec.md`](../observability-agent-spec.md) (§1–§10); arquitetura: [`../observability-plan.md`](../observability-plan.md) §8. Em caso de divergência, o spec prevalece.

Templates em [`templates/`](templates/): todos usam apenas placeholders (sem segredos nem PII).

## Visão geral dos serviços

| Serviço (`service.name`) | Tipo | Scrape de métricas | Template principal |
|---|---|---|---|
| `atelie-core` | JVM / Spring Boot 4 | DNS `atelie-core:8081` (job `atelie-core`, nenhum arquivo de target) | [`compose-atelie-core.yaml`](templates/compose-atelie-core.yaml) |
| `atelie-worker` | JVM, escalável (N réplicas) | DNS `atelie-worker:8081` (job `atelie-worker`, nenhum arquivo de target) | [`compose-atelie-worker.yaml`](templates/compose-atelie-worker.yaml) |
| `atelie-logs` | consumidor RabbitMQ (auditoria) | `targets/services.yml` | [`prometheus-target-services.yml`](templates/prometheus-target-services.yml) |
| `atelie-web` | SPA + Faro | sem scrape; RUM via Alloy | [`faro-init.ts`](templates/faro-init.ts) |
| Node/Python/Go | genérico | `targets/services.yml` | [`compose-service.yaml`](templates/compose-service.yaml) |
| `atelie-gateway` | Nginx/Traefik/Caddy | blackbox (opcional) | [`gateway-nginx.conf`](templates/gateway-nginx.conf), [`gateway-traefik.yml`](templates/gateway-traefik.yml), [`gateway-Caddyfile`](templates/gateway-Caddyfile) |

## Passos comuns (todos os serviços backend)

### 1. Rede

Suba antes a stack (`docker compose up -d`), que cria a rede `atelie-observability-net` com nome fixo. No compose do serviço:

```yaml
services:
  meu-servico:
    networks: [default, atelie-observability-net]
networks:
  atelie-observability-net:
    external: true
```

Template completo: [`compose-service.yaml`](templates/compose-service.yaml). Sem isso o DNS `otel-collector`, `pyroscope`, etc. não resolve.

### 2. Variáveis OTEL_* e PYROSCOPE_* (spec §3)

Referência: [`env.otel.example`](templates/env.otel.example). Pontos obrigatórios:

- `OTEL_SERVICE_NAME` com o nome canônico (spec §2).
- `OTEL_RESOURCE_ATTRIBUTES` com `service.namespace=atelie-digital`, `service.version`, `deployment.environment.name` (e `deployment.environment`) e **`service.instance.id`** (MUST).
- `service.instance.id` deve ser derivado do hostname do container, por isso é montado no entrypoint (veja os templates de compose): `service.instance.id=$$(hostname)`. Isso garante um ID distinto por réplica do worker (teste de carga 1 vs N).
- OTLP: `http://otel-collector:4317` (gRPC) ou `http://otel-collector:4318` (HTTP). Do host: `127.0.0.1`.
- Em testes/CI: `OTEL_SDK_DISABLED=true` (Spring: [`application-test.yaml`](templates/application-test.yaml)). A suíte nunca pode depender da stack.

### 3. Lado da observabilidade (este repositório)

| Serviço | Target de métricas | Target blackbox (readiness) | Dashboards |
|---|---|---|---|
| `atelie-core` | nenhum (DNS já configurado, porta 8081) | `targets/blackbox-health.yml`: `http://atelie-core:8081/actuator/health/readiness` | 01, 02, 03, 04, 05 |
| `atelie-worker` | nenhum (DNS, uma série por réplica) | `targets/blackbox-health.yml`: `http://atelie-worker:8081/actuator/health/readiness` | 04, 08, 09 |
| `atelie-logs` | `targets/services.yml` ([modelo](templates/prometheus-target-services.yml)) | `targets/blackbox-health.yml` ([modelo](templates/prometheus-target-blackbox-health.yml)) | 01, 04 |
| `atelie-web` | nenhum | `targets/blackbox-http.yml` ([modelo](templates/prometheus-target-blackbox-http.yml)) | 07 |
| Node/Python/Go | `targets/services.yml` com `__metrics_path__` | `targets/blackbox-health.yml` | 01 |
| `atelie-gateway` | n/a | `targets/blackbox-http.yml` | 01 |

Os arquivos de `config/prometheus/targets/*.yml` são lidos por `file_sd` e recarregados em até 30s (sem restart). Veja `config/prometheus/targets/*.example`. Os nomes dos dashboards seguem `config/grafana/provisioning/dashboards/json/` (prefixos `00` a `09`).

Novas dependências de infraestrutura (spec §9): conceder `pg_monitor` ao usuário do postgres-exporter; declarar filas duráveis com DLQ `<dominio>.<fluxo>.dead`.

### 4. Verificação (checklist do spec §10 em comandos)

Script: [`verify-service.sh`](templates/verify-service.sh) (`SERVICE=atelie-core ./verify-service.sh`). Manualmente:

```bash
# Prometheus: target raspado (up == 1) e réplicas distintas
curl -s 'http://127.0.0.1:9090/api/v1/targets?state=active' | jq '.data.activeTargets[] | select(.labels.job=="atelie-core") | {instance:.labels.instance, health}'
curl -sG 'http://127.0.0.1:9090/api/v1/query' --data-urlencode 'query=up{job="atelie-core"}' | jq '.data.result'

# Tempo: traces por service.name (identidade e tracing ponta a ponta)
curl -sG 'http://127.0.0.1:3200/api/search' --data-urlencode 'q={resource.service.name="atelie-core"}' --data-urlencode limit=5 | jq '.traces[].traceID'

# Loki: logs JSON por service_name (correlação: trace_id e span_id presentes)
curl -sG 'http://127.0.0.1:3100/loki/api/v1/query_range' --data-urlencode 'query={service_name="atelie-core"} | json | trace_id!=""' --data-urlencode limit=5 | jq '.data.result[].values[0]'

# Cardinalidade: nenhuma label com IDs/CPF
curl -s 'http://127.0.0.1:9090/api/v1/label/__name__/values' | jq -r '.data[]' | grep '^atelie_'

# Health e CORS (porta interna isolada; /actuator nunca no proxy público)
docker run --rm --network atelie-observability-net curlimages/curl -s http://atelie-core:8081/actuator/health/readiness
curl -si -X OPTIONS http://127.0.0.1:8080/api/health -H 'Origin: http://localhost:5173' -H 'Access-Control-Request-Method: GET' -H 'Access-Control-Request-Headers: traceparent,tracestate,baggage' | grep -i 'access-control'

# Pyroscope (se aplicável)
curl -s 'http://127.0.0.1:4040/pyroscope/label-values?label=service_name' | jq .
```

LGPD: use `scripts/test-lgpd.sh` como base. Ele envia CPF/e-mail/token fictícios (`123.456.789-09`, `fulano@example.com`, `Bearer eyFAKE.TOKEN.123`) via OTLP e confirma ausência no Loki e no Tempo. Para o seu serviço, gere uma requisição real com esses dados fictícios e rode as mesmas consultas Loki/Tempo, trocando o `service_name` consultado pelo do serviço. O resultado esperado é zero ocorrências dos valores sensíveis.

Testes: `./mvnw -B verify` (ou equivalente) deve passar com a stack **desligada**.

### 5. Armadilhas do atelie-core (spec §8.1)

Resumo; **detalhes e correções obrigatórias no spec §8.1**:

1. Jackson 3 (`tools.jackson.databind.*`): não misturar Jackson 2.
2. `RestClient.builder()` estático em `OrdersCheckoutConfiguration` e `SubAccountConfiguration`: injetar `RestClient.Builder` e usar `builder.clone()`, senão os spans HTTP cliente somem.
3. `new RabbitTemplate(connectionFactory)` manual em `PaymentExpirationRabbitConfiguration`: habilitar observation (e `spring.rabbitmq.*.observation-enabled=true`).
4. Spring Modulith: incluir `spring-modulith-starter-observability`.
5. CORS: `traceparent`, `tracestate`, `baggage` em `allowedHeaders`; `X-Trace-Id` em `exposedHeaders`.
6. Caffeine: `.recordStats()` e registro no `MeterRegistry`.
7. Pyroscope: `-javaagent:/opt/agents/pyroscope.jar` com `PYROSCOPE_SERVER_ADDRESS`/`PYROSCOPE_APPLICATION_NAME`.
8. Testes: exportação OTLP desabilitada ([`application-test.yaml`](templates/application-test.yaml)).

Configuração Spring de referência: [`application-observability.yaml`](templates/application-observability.yaml) (actuator em `:8081` com `health,info,prometheus`).

## Por tipo de serviço

### JVM / Spring Boot 4: `atelie-core`

1. Compose: [`compose-atelie-core.yaml`](templates/compose-atelie-core.yaml) (rede, OTEL_*, Pyroscope, `:8081` não publicada).
2. Aplicar `application-observability.yaml` e `application-test.yaml`.
3. Corrigir as armadilhas da seção 5 acima.
4. Prometheus já raspa por DNS (job `atelie-core`); adicionar apenas o blackbox de readiness.
5. Verificar: seção 4 com `SERVICE=atelie-core`.

### Worker escalável: `atelie-worker`

1. Compose: [`compose-atelie-worker.yaml`](templates/compose-atelie-worker.yaml). Sem `container_name` fixo; escale com `docker compose up -d --scale atelie-worker=N`.
2. `service.instance.id` por hostname (distingue réplicas nos dashboards 08 e 09).
3. Métricas `atelie.worker.*` (spec §6.3): `job_id` e `report_id` nunca em labels, apenas em logs e atributos de span.
4. Propagar `traceparent`/`tracestate` nas mensagens AMQP; declarar DLQ `<dominio>.<fluxo>.dead`.
5. Prometheus raspa por DNS (`atelie-worker:8081`, uma série por réplica).
6. Teste de carga: k6 com `K6_PROMETHEUS_RW_SERVER_URL=http://prometheus:9090/api/v1/write` e `testid=<cenario>-<N>inst-<data>` (spec §8.5; dashboard `08-load-test-k6`).

### Auditoria: `atelie-logs`

Implementado no repositório `Audit` (FastAPI + FastStream, Python):

1. Suba com o override `docker-compose.observability.yaml` do `Audit`: o container entra na rede `atelie-observability-net` com alias `atelie-logs` e porta de gerenciamento `8081` (não publicada no host).
2. Porta `8081`: `/metrics` (Prometheus), `/health/liveness` e `/health/readiness` (200 com `{"status":"UP"}` só se o banco de auditoria responde ao `SELECT 1`; 503 em até `HEALTH_DB_TIMEOUT_SECONDS`).
3. Métricas `atelie_audit_ingested_total` e `atelie_audit_rejected_total` (labels `microservice`, `outcome`; sem `log_id`/`resource_id`), `atelie_audit_db_write_duration_seconds` (labels `queue`, `outcome`), `atelie_audit_db_up` e `atelie_audit_db_pool_*`.
4. Targets: copie os dois modelos `prometheus-target-*.yml` para `config/prometheus/targets/` (`services.yml` e `blackbox-health.yml`).
5. Banco de auditoria: `alembic upgrade head` (cria as views agregadas `obs_audit_*`) e `scripts/observability/setup-obs-monitor.sql` do `Audit` (usuário `obs_monitor` só com acesso às views); depois defina `AUDIT_POSTGRES_EXPORTER_DSN` nesta stack e suba o perfil `infra`/`full` (`postgres-exporter-audit`). Dashboard: **10 · Saúde do banco de auditoria**.
6. Pendente (spec §8.3): span `CONSUMER` com `traceparent` dos headers AMQP e logs via OTLP.

### Frontend: `atelie-web` (Faro)

1. Template: [`faro-init.ts`](templates/faro-init.ts). Pacotes `@grafana/faro-web-sdk` e `@grafana/faro-web-tracing`.
2. `VITE_OBS_FARO_URL`: `http://127.0.0.1:12347/collect` em dev; `https://rum.<dominio>/collect` em prod (perfil `rum`/`full` da stack, serviço `alloy`). `VITE_OBS_FARO_API_KEY` = `FARO_API_KEY` do `.env` desta stack (o receptor Faro responde 401 sem ela).
3. `beforeSend` remove CPF, e-mail e query params sensíveis; nunca incluir segredos de API no bundle.
4. A API chamada pelo browser precisa do CORS do passo 5.5 acima.
5. Origem permitida no collector RUM: variável `ATELIE_WEB_ORIGIN` da stack.

### Node.js, Python e Go (spec §8.4)

Use [`compose-service.yaml`](templates/compose-service.yaml) e [`env.otel.example`](templates/env.otel.example).

- Node: `@opentelemetry/sdk-node`, `auto-instrumentations-node`, exporters OTLP gRPC (traces, métricas, logs), `@pyroscope/nodejs`, logger `pino` com `trace_id`/`span_id`.
- Python: `opentelemetry-distro`, `opentelemetry-exporter-otlp-proto-grpc`, execução via `opentelemetry-instrument`, `pyroscope-io`, `structlog` em JSON.
- Go: `go.opentelemetry.io/otel` com `otlptracegrpc`/`otlpmetricgrpc`/`otlploggrpc`, `slog.NewJSONHandler` com `trace_id`/`span_id`, `grafana/pyroscope-go`.

Métricas via OTLP chegam ao Prometheus pelo collector; se o serviço expõe `/metrics`, use `targets/services.yml` com `__metrics_path__`.

### Gateway: Nginx, Traefik e Caddy

O gateway deve propagar `traceparent`/`tracestate`/`baggage`, responder CORS conforme o spec §4.1 e **nunca** publicar `/actuator`. Templates: [`gateway-nginx.conf`](templates/gateway-nginx.conf), [`gateway-traefik.yml`](templates/gateway-traefik.yml), [`gateway-Caddyfile`](templates/gateway-Caddyfile). `OTEL_SERVICE_NAME=atelie-gateway`. Adicione o endpoint público em `targets/blackbox-http.yml`.

## Checklist final

Percorra o spec §10 item a item (identidade, testes sem stack, tracing, propagação assíncrona, correlação Loki↔Tempo, cardinalidade, health, CORS, `up == 1`, instâncias, worker, carga, LGPD). A seção 4 traz o comando de cada item.
