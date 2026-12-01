# atelie-observability

Microserviço central de observabilidade do ecossistema Ateliê Digital: stack Docker Compose com OpenTelemetry Collector, Prometheus, Loki, Tempo, Pyroscope e Grafana, que recebe métricas, logs, traces e profiles dos demais serviços. O contrato de integração está em [AGENT_INTEGRATION_SPEC.md](./AGENT_INTEGRATION_SPEC.md); o plano completo em [docs/observability-plan.md](./docs/observability-plan.md).

## Pré-requisitos

- Docker Engine/Docker Desktop com Docker Compose **>= 2.24** (os overrides de produção usam `!reset` e `!override`).
- `curl` e `jq` (smoke test, lint de dashboards, scripts de verificação).
- `make` e `bash`.

## Início rápido

```bash
make env && make up && make smoke
```

Grafana em http://127.0.0.1:3000 (usuário `admin`, senha de `GRAFANA_ADMIN_PASSWORD` no `.env`; padrão `change-me`). Rode `make help` para ver todos os alvos.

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
| `infra` | blackbox, cadvisor, node-exporter, postgres-exporter, redis-exporter | `make up-infra` | +0,3 a 0,4 GB |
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

## Produção

```bash
docker compose -f compose.yaml -f compose.prod.yaml --profile full up -d
```

[compose.prod.yaml](./compose.prod.yaml) aplica limites de memória/CPU, retenção longa (Prometheus 90d/20GB; Loki, Tempo e Pyroscope 720h), restart `always`, logs 50m x 5, `OBS_ENV=prod`, collector com `otel-collector.prod.yaml` (sem CORS) e **remove as portas** exceto Grafana (`127.0.0.1:3000`) e Faro (`127.0.0.1:12347`). Grafana sobe com OIDC/Keycloak, cookie `secure` e `enforce_domain`.

Checklist:

1. `.env` de prod: defina `GRAFANA_ROOT_URL=https://obs.<dominio>`, `GRAFANA_OIDC_CLIENT_SECRET`, `GRAFANA_ADMIN_PASSWORD`, `FARO_API_KEY` e `ATELIE_WEB_ORIGIN`. As linhas de dev (`OTELCOL_CONFIG`, `OTELCOL_MEMORY_LIMIT_MIB`, `*_RETENTION_*`, `OBS_ENV`) vêm **comentadas** no `.env.example`; mantenha-as assim (ou ausentes) no `.env` de prod, senão sobrescrevem os defaults de prod/prod-lite.
2. Proxy reverso com TLS: `obs.<dominio>` para o Grafana e `rum.<dominio>/collect` para o Alloy ([docs/security.md](./docs/security.md), seção Proxy reverso).
3. Keycloak: client conforme [docs/keycloak-client.md](./docs/keycloak-client.md); `GRAFANA_DISABLE_LOGIN_FORM=true` só depois de testar o OIDC.
4. Valide: `make prod-config` (com `GRAFANA_OIDC_CLIENT_SECRET` definido) e `scripts/backup-configs.sh` para o primeiro backup.

Segurança, matriz de exposição e LGPD: [docs/security.md](./docs/security.md).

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
