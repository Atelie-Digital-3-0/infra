# Relatório final — atelie-observability

Este relatório fecha o batch `docs/tasks/atelie-observability-tasks.md` (seções S0 a S9). Todas as seções foram aprovadas: S3 e S5 sem correções, as demais com correções do revisor. Data do aceite: 2026-12-01.

## 1. O que foi construído

Stack central de observabilidade do Ateliê Digital, 100% Docker Compose, na rede fixa `atelie-observability-net`.

- **Core.** Sempre sobe:
  - **OpenTelemetry Collector** 0.123.0, com config dev e prod. Faz a redação LGPD (CPF, CNPJ, e-mail, Bearer, JWT), remove atributos sensíveis, aplica `memory_limiter` e, em prod, tail sampling.
  - **Prometheus** v3.3.0, com remote write, exemplars, histogramas nativos, file_sd e DNS SD para `atelie-core` e `atelie-worker`, além das regras de SLO e de teste de carga.
  - **Loki** 3.5.0, com TSDB v13, structured metadata e retenção.
  - **Tempo** 2.7.2, com metrics_generator (span metrics e service graphs).
  - **Grafana** 12.0.0, com datasources de UID fixo e correlação Loki↔Tempo↔Prometheus↔Pyroscope, 10 dashboards de `atelie-00` a `atelie-09`, Unified Alerting (22 regras, contact points de e-mail, Discord, Slack e Telegram) e OIDC/Keycloak opcional.
- **Perfis.**
  - `profiling`: Pyroscope 1.13.0.
  - `rum`: Alloy v1.8.2, com receptor Faro e logs de infra.
  - `infra`: blackbox, cAdvisor, node, postgres e redis exporters.
  - `full`: soma dos três acima.
  - `loadtest`: k6 1.0.0, nunca sobe com `full`.
- **Overrides.**
  - `compose.prod.yaml`: limites do plano §7.2, só 3000 e 12347 em loopback, retenção longa, OIDC obrigatório.
  - `compose.prod-lite.yaml`: perfil do PI, Tempo opcional via `--profile tracing`.
- **Scripts.**
  - `validate.sh`: validação estática, usada no CI.
  - `smoke-test.sh`: ponta a ponta, inclui LGPD.
  - `test-lgpd.sh`.
  - `lint-dashboards.sh`.
  - `run-load-test.sh`: k6, com anotações e medição de drenagem de fila.
  - `backup-configs.sh`.
- **Documentação.**
  - `README.md`.
  - `docs/security.md`, `docs/alerting.md`, `docs/keycloak-client.md`, `docs/VERSIONS.md`.
  - `load-tests/README.md` e `ACCEPTANCE.md`.
  - **Kit de onboarding:** `docs/integrations/ONBOARDING.md` mais 14 templates (compose, env OTel, targets file_sd, Spring, Faro, gateways, `verify-service.sh`).
- **CI.** `.github/workflows/validate.yml` roda validate e depois smoke, com core + profiling + rum.

## 2. Como rodar

```bash
make env && make up && make smoke          # dev core
make up-full                                # tudo exceto k6
docker compose -f compose.yaml -f compose.prod.yaml --profile full up -d        # prod (exige GRAFANA_OIDC_CLIENT_SECRET)
docker compose -f compose.yaml -f compose.prod-lite.yaml [--profile tracing] up -d  # prod-lite
make down
```

Grafana: http://127.0.0.1:3000. Em prod, o `.env` não deve definir as linhas de dev, que vêm comentadas no `.env.example`.

## 3. Resultados dos testes de aceite (revisão S9, macOS + Docker Desktop, Compose v5.8.1)

| Teste | Resultado |
|---|---|
| `scripts/validate.sh` | PASS=21 FAIL=0 SKIP=0 |
| README "Início rápido" em stack limpa (`down -v`, sem `.env`) | rc=0; smoke PASS=23 FAIL=0 SKIP=2 (pyroscope e alloy fora do core); **42 s** de ponta a ponta |
| `make up-full` + `smoke-test.sh` (com LGPD) | PASS=27 FAIL=0 SKIP=0; **58 s** do `up` até o fim do smoke |
| `lint-dashboards.sh` | PASS=27 FAIL=0 (164 SKIP "sem dados", esperado antes da integração) |
| Dashboards / regras | 10 dashboards (atelie-00..09); 51 regras Prometheus ok; 22 regras Grafana ok |
| Estabilidade dev (> 3 min) | 12 containers Up, RestartCount=0 |
| Portas dev | todas em 127.0.0.1 (3000, 3100, 3200, 4040, 4317, 4318, 9090, 9115, 12345, 12347) |
| Prod (config) | só 127.0.0.1:3000 e 127.0.0.1:12347; limites = plano §7.2; collector prod; 90d/20GB e 720h |
| Prod (execução, > 3,5 min, OIDC apontando para host inexistente) | 12 containers running, 0 restarts; Grafana 200 em `/api/health`, 401 anônimo; todos os health internos 200; traces de erro chegam ao Tempo (tail sampling) |
| **RAM prod-lite** (`docker stats`, 2 min, ocioso) | **≈345 MiB** (grafana 116,6 + loki 85,7 + prometheus 77,1 + collector 46,4 + cadvisor 19,4); com Tempo **≈572 MiB** (tempo 216,1). Limites: 1,2 GB / 1,6 GB |
| Prod-lite: segurança e scrape | Grafana 401 anônimo, 200 com login; `up{job="cadvisor"}=1` |
| Prod-lite sem Tempo | logs e métricas normais; traces enfileirados (retry de cerca de 5 min e depois descarte); ao subir `--profile tracing`, os 50 traces da fila foram entregues |
| Onboarding com serviço fictício `atelie-demo` (rede external + file_sd) | Prometheus `up`, 5 traces no Tempo, 5 logs no Loki, span metrics presentes, `verify-service.sh` 4/4 OK |
| Backup | tar de configs OK; snapshot do TSDB OK com `--web.enable-admin-api`; sem ela, falha com dica clara |

## 4. Desvios e decisões registrados ao longo das seções

**Versões:** todas as tags pinadas nas Decisões Globais existiam e foram usadas sem troca. Veja `docs/VERSIONS.md`.

**Decisões e correções relevantes, consolidando `reviews/S0`–`S9`:**

- **S1.** O collector recebe `ATELIE_WEB_ORIGIN`, usado no CORS do receiver OTLP/HTTP em dev.
- **S2.** `validate.sh`:
  - nomes reais dos configs (`tempo-config.yaml` e `pyroscope-config.yaml`);
  - `-config.verify=true` no Tempo 2.7.2;
  - o boot de teste do Pyroscope precisa de rede, por causa do ring.
- **S2.T1.** O Prometheus usa `external_labels` só com `cluster: atelie`. O ambiente vem dos sinais (`OBS_ENV` no collector).
- **S3.** O Grafana recebe `GRAFANA_ROOT_URL`. Nomes reais das métricas: `otelcol_process_memory_rss_bytes` e `tempo_metrics_generator_spans_discarded_total`.
- **S4.** Correções no smoke:
  - precedência no jq;
  - `target_info` com job `namespace/name`;
  - nome do perfil Pyroscope;
  - consulta do Tempo por `traceId`, porque TraceQL com id puro não retorna no 2.7.2.
- **S5.**
  - node-exporter sem `rslave`, que o Docker Desktop recusa (em Linux pode voltar no prod);
  - cAdvisor com mount explícito de `docker.sock`;
  - job novo `blackbox-tcp`;
  - queries do postgres-exporter renomeadas;
  - CI com `--profile profiling --profile rum`.
- **S6.** `validate.sh` mapeia os arquivos de regras e testes para o `promtool`, já que o glob não expande no `docker run`.
- **S7.** `lint-dashboards.sh` passou a tratar a macro `$__auto`.
- **S8.** Ajustes no k6 e no script de carga:
  - k6 smoke com `sleep(1)`, porque sem pausa gerava cerca de 8,9 mil req/s;
  - `run-load-test.sh` repassa as variáveis de aceite e auth e trata fila inexistente como vazio.
- **S9.**
  - Linhas de dev comentadas no `.env.example`, para não rebaixarem prod e prod-lite.
  - prod-lite com `OBS_ENV=prod` e com as flags completas do Prometheus.
  - Tempo opcional no prod-lite **sem** config extra do collector: fila e retry limitados, comportamento verificado.
  - Templates corrigidos: Caddyfile válido, `apiKey` do Faro, Spring com OTLP e log estruturado.
- **Requisito de Compose ≥ 2.24.** Os overrides usam `!reset` e `!override`.
- **Limitações de ambiente (macOS).** cAdvisor e node-exporter refletem a VM do Docker Desktop. O inotify do file_sd pode não atravessar o bind mount: use `/-/reload`.

## 5. Spec §10 (Definition of Done): classificação

| Item | Classificação | Evidência / o que já está preparado |
|---|---|---|
| Identidade (`service.*`, `deployment.environment.name`) | APLICÁVEL, verificado (lado da stack) + DEPENDE DA INTEGRAÇÃO | O collector insere `service.namespace` e `deployment.environment.name` (`resource/defaults`) e espelha `deployment.environment`. O smoke verifica `target_info` com job, versão e ambiente. Para os serviços, os templates `env.otel.example` e `compose-*.yaml` trazem `OTEL_RESOURCE_ATTRIBUTES` |
| Zero quebra de testes | DEPENDE DA INTEGRAÇÃO | `templates/application-test.yaml` (exportação OTLP desligada); ONBOARDING §2 e §5 item 8 |
| Tracing ponta a ponta | DEPENDE DA INTEGRAÇÃO | Pipeline OTLP→Tempo verificado (smoke e `atelie-demo`); armadilhas do `RestClient`/`RabbitTemplate` resumidas no ONBOARDING §5 |
| Propagação assíncrona (Outbox/RabbitMQ) | DEPENDE DA INTEGRAÇÃO | `application-observability.yaml` com `observation-enabled`; a política `messaging_jobs` do tail sampling mantém spans de mensageria |
| Correlação Logs↔Traces | APLICÁVEL, verificado (datasources) + DEPENDE DA INTEGRAÇÃO (formato do log) | Derived fields e `tracesToLogs` provisionados; o smoke consulta o trace via Grafana. Template Spring com `trace_id`/`span_id` |
| Métricas e cardinalidade | APLICÁVEL, verificado | `validate.sh` (LGPD e cardinalidade), redação no collector, IDs como structured metadata no Loki; ONBOARDING §4 tem o comando de verificação |
| Profiling | APLICÁVEL, verificado (stack) + DEPENDE DA INTEGRAÇÃO | O smoke envia um profile e confere no Pyroscope; javaagent descrito no ONBOARDING |
| Health checks na porta interna | DEPENDE DA INTEGRAÇÃO | `management.server.port=8081` no template; targets blackbox-health prontos; os gateways bloqueiam `/actuator` |
| CORS (traceparent / X-Trace-Id) | DEPENDE DA INTEGRAÇÃO | Templates de gateway nginx, Caddy e Traefik e verificação por curl no ONBOARDING §4 |
| Métricas expostas (`up == 1`) | APLICÁVEL, verificado (mecanismo) + DEPENDE DA INTEGRAÇÃO | Jobs DNS `atelie-core`/`atelie-worker` (8081, `/actuator/prometheus`) prontos; file_sd provado com `atelie-demo` (`up`) |
| Instâncias distintas | DEPENDE DA INTEGRAÇÃO | `service.instance.id=$(hostname)` nos templates; DNS SD gera uma série por réplica; `verify-service.sh` conta as instâncias |
| Worker (`atelie.worker.*`, DLQ, AMQP) | DEPENDE DA INTEGRAÇÃO | Dashboard 09, regras e alertas de DLQ, `compose-atelie-worker.yaml` |
| Teste de carga | APLICÁVEL, verificado (S8) | Script k6 versionado, `ACCEPTANCE.md` (critérios prévios), remote write com `testid`, dashboard 08 (1 vs N e drenagem) |
| Ambiente publicado (prod-lite) | APLICÁVEL, verificado (portas) + DEPENDE (URL pública) | Prod-lite publica só o Grafana em 127.0.0.1, com 401 anônimo. As rotas do proxy HTTPS estão em `docs/security.md` |
| Conformidade LGPD | APLICÁVEL, verificado | `test-lgpd.sh` PASS (CPF, e-mail e token fictícios ausentes no Loki e nos spans do Tempo), também dentro do smoke |

## 6. Próximos passos sugeridos

1. **atelie-core** (Spring Boot 4):
   - aplicar `templates/compose-atelie-core.yaml` (rede external, `OTEL_*`, javaagent do Pyroscope, porta 8081 não publicada);
   - aplicar `application-observability.yaml`, conferindo as linhas `VALIDAR NA VERSÃO 4.1.1`, e `application-test.yaml`;
   - corrigir as armadilhas do spec §8.1 (Builder do `RestClient`, `RabbitTemplate`, Modulith, CORS, Caffeine);
   - criar `targets/blackbox-health.yml`;
   - validar com `SERVICE=atelie-core verify-service.sh` e com o `test-lgpd.sh` adaptado;
   - criar o usuário `obs_monitor` com `pg_monitor` e ligar o perfil `infra`.
2. **atelie-worker:**
   - usar `compose-atelie-worker.yaml` com N réplicas;
   - conferir `service.instance.id` distinto e o dashboard 09;
   - declarar as DLQs `<dominio>.<fluxo>.dead`;
   - rodar o teste de carga 1 vs N (`run-load-test.sh --instances`), preenchendo antes o `ACCEPTANCE.md`.
3. **atelie-logs:**
   - copiar `prometheus-target-services.yml` para `config/prometheus/targets/services.yml`;
   - configurar OTLP via `env.otel.example`;
   - confirmar logs JSON com `trace_id` propagado do AMQP.
4. **atelie-web:**
   - adotar `faro-init.ts`, com `VITE_OBS_FARO_URL` e `VITE_OBS_FARO_API_KEY` iguais ao `FARO_API_KEY`;
   - subir o perfil `rum`;
   - criar `targets/blackbox-http.yml`;
   - definir o `ATELIE_WEB_ORIGIN` de prod;
   - publicar `rum.<dominio>/collect` no proxy.
5. **Infra de produção:**
   - proxy HTTPS (`obs.<dominio>`, `rum.<dominio>/collect`);
   - client Keycloak conforme `docs/keycloak-client.md`;
   - contact points de alerta reais no `.env`;
   - testar `GRAFANA_DISABLE_LOGIN_FORM=true` só depois do OIDC;
   - backups agendados com `scripts/backup-configs.sh`.
