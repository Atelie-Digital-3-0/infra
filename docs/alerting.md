# Alertas do Ateliê Digital (Grafana Unified Alerting)

Regras provisionadas em `config/grafana/provisioning/alerting/alert-rules.yaml`; roteamento em `notification-policies.yaml`. Severidades: **P1** (ação imediata), **P2** (degradação), **P3** (preventivo). Alertas de serviços ainda não conectados usam `noDataState: OK` para não gerar ruído.

## Como ativar canais de notificação

1. Preencha no `.env` as variáveis do canal desejado: `ALERT_SMTP_HOST`/`ALERT_SMTP_FROM`/`ALERT_EMAIL_TO` (e-mail; em dev use Mailpit), `ALERT_DISCORD_WEBHOOK_URL`, `ALERT_SLACK_WEBHOOK_URL`, `ALERT_TELEGRAM_BOT_TOKEN`/`ALERT_TELEGRAM_CHAT_ID`.
2. Copie `config/grafana/provisioning/alerting/contact-points.yaml.example` para `contact-points.yaml` e apague os receptores que não for usar (destino vazio é rejeitado).
3. Remova o bloco `contactPoints` (webhook inócuo) de `notification-policies.yaml` para não duplicar o nome `atelie-default`.
4. `docker compose restart grafana` e teste em Alerting > Contact points > Test.

Roteamento: agrupamento por `alertname, severity`. P1: group_wait 10s, repetição 1h. P2: 1m / 4h. P3: 5m / 24h.

## Alertas

<a id="core-indisponivel"></a>
### P1 — atelie-core indisponível (scrape up == 0)

- **UID:** `atelie-p1-core-indisponivel` | **for:** `1m`
- **O que significa:** atelie-core indisponível (scrape up == 0). Consulta: `1 - max(up{job="atelie-core"})`.
- **Impacto:** Toda a API fora do ar: vitrine, checkout e webhooks indisponíveis.
- **Diagnóstico:** `docker ps`/logs do atelie-core; verifique Postgres/Redis/RabbitMQ; deploys recentes; JVM (OOM) no dashboard 02. Dashboard principal: `atelie-02`.

<a id="core-probe-falhando"></a>
### P1 — atelie-core falhando no Blackbox (health)

- **UID:** `atelie-p1-core-probe-falhando` | **for:** `1m`
- **O que significa:** atelie-core falhando no Blackbox (health). Consulta: `1 - min(probe_success{job="blackbox-health",instance=~".*atelie-core.*"})`.
- **Impacto:** Usuários externos não conseguem acessar o serviço (confirmado de fora pelo Blackbox).
- **Diagnóstico:** Compare com o alerta de `up`; teste `curl` do /actuator/health; DNS/rede `atelie-observability-net`; veja `probe_success` no dashboard 01. Dashboard principal: `atelie-01`.

<a id="erro-5xx-checkout-webhooks"></a>
### P1 — Taxa de erro 5xx > 5% em checkouts/webhooks

- **UID:** `atelie-p1-erro-5xx-checkout-webhooks` | **for:** `2m`
- **O que significa:** Taxa de erro 5xx > 5% em checkouts/webhooks. Consulta: `sum(rate(http_server_requests_seconds_count{job="atelie-core",status=~"5..",uri=~"/api/orders/checkouts.*|.*webhook.*"}[2m])) / sum(rate(http_server_requests_seconds_count{job="atelie-core",uri=~"/api/orders/checkouts.*|.*webhook.*"}[2m]))`.
- **Impacto:** Pedidos e pagamentos PIX falhando; risco de perda de receita e webhooks perdidos.
- **Diagnóstico:** Dashboard 03 (funil/webhooks) e 02 (erros por rota); logs com `level=ERROR` no Loki; traces com erro no Tempo; integrações no 05. Dashboard principal: `atelie-03`.

<a id="dlq-pagamento"></a>
### P1 — Mensagem na DLQ orders.payment.dead

- **UID:** `atelie-p1-dlq-pagamento` | **for:** `0s`
- **O que significa:** Mensagem na DLQ orders.payment.dead. Consulta: `sum(atelie:queue_depth:sum{queue="orders.payment.dead"})`.
- **Impacto:** Mensagens de expiração de pagamento não processadas; pedidos podem ficar com estoque reservado.
- **Diagnóstico:** Painel de filas no dashboard 04; inspecione a mensagem na UI do RabbitMQ; logs do consumer de expiração. Dashboard principal: `atelie-04`.

<a id="outbox-dead"></a>
### P1 — Eventos da Outbox em estado DEAD

- **UID:** `atelie-p1-outbox-dead` | **for:** `0s`
- **O que significa:** Eventos da Outbox em estado DEAD. Consulta: `sum(atelie_outbox_backlog{status="DEAD"})`.
- **Impacto:** Eventos (RabbitMQ/Keycloak/MinIO) nunca serão entregues sem ação manual.
- **Diagnóstico:** Dashboard 04 (Outbox por `event_type`); logs do dispatcher; reprocesse manualmente após corrigir a causa. Dashboard principal: `atelie-04`.

<a id="outbox-pending-antigo"></a>
### P1 — Backlog PENDING da Outbox mais antigo que 5m

- **UID:** `atelie-p1-outbox-pending-antigo` | **for:** `0s`
- **O que significa:** Backlog PENDING da Outbox mais antigo que 5m. Consulta: `max(atelie_outbox_oldest_pending_age_seconds)`.
- **Impacto:** Entrega assíncrona atrasada; efeitos colaterais de pedidos/contas não propagam.
- **Diagnóstico:** Dashboard 04; verifique se o scheduler da Outbox roda e se RabbitMQ/Keycloak/MinIO estão saudáveis (06). Dashboard principal: `atelie-04`.

<a id="redis-aof-falha"></a>
### P1 — Redis com falha de escrita AOF

- **UID:** `atelie-p1-redis-aof-falha` | **for:** `0s`
- **O que significa:** Redis com falha de escrita AOF. Consulta: `min(redis_aof_last_write_status)`.
- **Impacto:** Carrinhos (sem TTL) podem ser perdidos em reinício do Redis.
- **Diagnóstico:** Dashboard 06; disco do host (alerta de disco); logs do Redis; `INFO persistence`. Dashboard principal: `atelie-06`.

<a id="redis-memoria-alta"></a>
### P1 — Redis com memória acima de 85%

- **UID:** `atelie-p1-redis-memoria-alta` | **for:** `2m`
- **O que significa:** Redis com memória acima de 85%. Consulta: `max(redis_memory_used_bytes / (redis_memory_max_bytes > 0))`.
- **Impacto:** Risco de eviction/OOM e perda de carrinhos.
- **Diagnóstico:** Dashboard 06; `INFO memory`, maiores chaves, `maxmemory`. Dashboard principal: `atelie-06`.

<a id="webhook-divergencia-valor"></a>
### P1 — Divergência de valor financeiro em webhook

- **UID:** `atelie-p1-webhook-divergencia-valor` | **for:** `0s`
- **O que significa:** Divergência de valor financeiro em webhook. Consulta: `sum(increase(atelie_webhook_received_total{outcome="amount_mismatch"}[5m]))`.
- **Impacto:** Possível fraude ou erro financeiro: valor pago diferente do esperado.
- **Diagnóstico:** Dashboard 03; localize via logs/traces o `checkout_id` (nunca em labels); compare com o painel do AbacatePay. Dashboard principal: `atelie-03`.

<a id="slo-burn-rate-rapido"></a>
### P1 — Burn rate rápido de SLO (>14.4x em 1h)

- **UID:** `atelie-p1-slo-burn-rate-rapido` | **for:** `0s`
- **O que significa:** Burn rate rápido de SLO (>14.4x em 1h). Consulta: `(slo:sli_error:ratio_rate1h > 14.4 * (1 - slo:objective:ratio)) and (slo:sli_error:ratio_rate5m > 14.4 * (1 - slo:objective:ratio))`.
- **Impacto:** O error budget do SLO será esgotado em poucas horas se nada mudar.
- **Diagnóstico:** Dashboard 01 (SLO e error budget por `slo`); identifique a rota/serviço ofensor no 02 e 03. Dashboard principal: `atelie-01`.

<a id="auditoria-adulterada"></a>
### P1 — Registros de auditoria alterados ou removidos

- **UID:** `atelie-p1-auditoria-adulterada` | **for:** `0m`
- **O que significa:** UPDATE ou DELETE em `audit_log`, que é append-only (o atelie-logs só faz INSERT). Consulta: `increase(pg_stat_user_tables_n_tup_upd/n_tup_del{job="postgres-exporter-audit",relname="audit_log"}[10m])`.
- **Impacto:** Integridade da trilha de auditoria comprometida (compliance/LGPD); possível acesso indevido ao banco.
- **Diagnóstico:** Trate como incidente de segurança: identifique sessões e usuários com escrita no banco (`pg_stat_activity`, logs do Postgres com `log_statement=mod`), migrações recentes e acessos administrativos; preserve evidências antes de corrigir. Dashboard principal: `atelie-10`.

<a id="latencia-checkout"></a>
### P2 — Latência p95 do checkout > 2s

- **UID:** `atelie-p2-latencia-checkout` | **for:** `5m`
- **O que significa:** Latência p95 do checkout > 2s. Consulta: `histogram_quantile(0.95, sum by (le) (rate(http_server_requests_seconds_bucket{job="atelie-core",uri=~"/api/orders/checkouts.*"}[5m])))`.
- **Impacto:** Checkout lento reduz conversão e causa timeouts no gateway.
- **Diagnóstico:** Dashboard 02 (p95 por rota), exemplars -> traces no Tempo; Hikari e integrações externas (05). Dashboard principal: `atelie-02`.

<a id="latencia-vitrine"></a>
### P2 — Latência p95 da vitrine > 500ms

- **UID:** `atelie-p2-latencia-vitrine` | **for:** `5m`
- **O que significa:** Latência p95 da vitrine > 500ms. Consulta: `histogram_quantile(0.95, sum by (le) (rate(http_server_requests_seconds_bucket{job="atelie-core",uri=~"/api/products.*|/api/stores.*"}[5m])))`.
- **Impacto:** Navegação lenta degrada a experiência e o SEO.
- **Diagnóstico:** Dashboard 02; cache e consultas lentas (traces); profiles no Pyroscope. Dashboard principal: `atelie-01`.

<a id="hikari-saturacao"></a>
### P2 — Pool HikariCP saturado (> 85%)

- **UID:** `atelie-p2-hikari-saturacao` | **for:** `3m`
- **O que significa:** Pool HikariCP saturado (> 85%). Consulta: `max(hikaricp_connections_active / hikaricp_connections_max)`.
- **Impacto:** Pool próximo do limite; requisições começam a esperar conexão.
- **Diagnóstico:** Dashboard 02 (painel Hikari); consultas lentas, transações longas; considere ajustar o pool. Dashboard principal: `atelie-02`.

<a id="hikari-conexoes-pendentes"></a>
### P2 — Conexões aguardando no pool HikariCP

- **UID:** `atelie-p2-hikari-conexoes-pendentes` | **for:** `3m`
- **O que significa:** Conexões aguardando no pool HikariCP. Consulta: `max(hikaricp_connections_pending)`.
- **Impacto:** Requisições bloqueadas aguardando banco; latência e timeouts crescentes.
- **Diagnóstico:** Mesmo que saturação: veja vazamento de conexões e queries bloqueadas no Postgres (06). Dashboard principal: `atelie-02`.

<a id="integracao-externa-falhando"></a>
### P2 — Falhas em integração externa > 10%

- **UID:** `atelie-p2-integracao-externa-falhando` | **for:** `5m`
- **O que significa:** Falhas em integração externa > 10%. Consulta: `sum by (provider) (rate(atelie_external_call_seconds_count{outcome!="ok"}[5m])) / sum by (provider) (rate(atelie_external_call_seconds_count[5m]))`.
- **Impacto:** Funcionalidades dependentes do provedor degradadas (pagamento, frete, identidade, storage).
- **Diagnóstico:** Dashboard 05 por `provider`; status page do provedor; timeouts/circuit breaker. Dashboard principal: `atelie-05`.

<a id="fila-logs-crescendo"></a>
### P2 — Fila do serviço de logs crescendo / sem consumo

- **UID:** `atelie-p2-fila-logs-crescendo` | **for:** `10m`
- **O que significa:** Fila do serviço de logs crescendo / sem consumo. Consulta: `(deriv(atelie:queue_depth:sum{queue=~"logs.*"}[15m]) > 0) and (atelie:queue_depth:sum{queue=~"logs.*"} > 100)`.
- **Impacto:** Trilha de auditoria atrasada; risco de estourar a fila.
- **Diagnóstico:** Dashboard 04; confirme se o atelie-logs está ativo e `AUDIT_PUBLISH_ENABLED`; consumidores da fila `logs.events`. Dashboard principal: `atelie-04`.

<a id="banco-auditoria-indisponivel"></a>
### P2 — Banco de auditoria indisponível para o atelie-logs

- **UID:** `atelie-p2-banco-auditoria-indisponivel` | **for:** `2m`
- **O que significa:** O `SELECT 1` periódico do atelie-logs falha (`atelie_audit_db_up == 0`); `/health/readiness` responde 503. Consulta: `min(atelie_audit_db_up{service_name="atelie-logs"})`.
- **Impacto:** Nenhum log de auditoria é gravado; mensagens vão para a DLQ e se acumulam no RabbitMQ.
- **Diagnóstico:** Compare com `pg_up` do `postgres-exporter-audit` no dashboard 10: ambos DOWN = banco fora; só o serviço DOWN = rede, credencial (`DATABASE_URL`) ou pool esgotado. Veja conexões e `max_connections`. Dashboard principal: `atelie-10`.

<a id="dlq-auditoria-em-loop"></a>
### P2 — DLQ de auditoria reprocessando falhas em loop

- **UID:** `atelie-p2-dlq-auditoria-em-loop` | **for:** `10m`
- **O que significa:** Mensagens da `logs.receiver.dlq` falham ao gravar e voltam para a fila (`nack(requeue=True)`) continuamente. Consulta: `sum(rate(atelie_audit_db_write_duration_seconds_count{queue="dlq",outcome=~"error|integrity_error"}[5m]))`.
- **Impacto:** CPU e rollbacks constantes no banco de auditoria; o evento em questão nunca é auditado.
- **Diagnóstico:** Logs do atelie-logs (`Falha ao gravar AuditLog`) mostram o erro (ex.: valor maior que a coluna). Corrija o produtor ou mova a mensagem para análise manual no RabbitMQ. Dashboard principal: `atelie-10` (painel "Gravações por resultado").

<a id="quartz-sem-sucesso"></a>
### P2 — Job Quartz sem execução bem-sucedida há > 5m

- **UID:** `atelie-p2-quartz-sem-sucesso` | **for:** `1m`
- **O que significa:** Job Quartz sem execução bem-sucedida há > 5m. Consulta: `sum by (exported_job) (increase(atelie_job_execution_seconds_count{outcome="success"}[5m]))`.
- **Impacto:** Reconciliação de pagamentos/subcontas/saques parada; falhas de webhook não são compensadas.
- **Diagnóstico:** Dashboard 04 (jobs); logs do job (`job=...`); verifique se o scheduler está vivo. Dashboard principal: `atelie-04`.

<a id="certificado-tls-expirando"></a>
### P2 — Certificado TLS expira em menos de 14 dias

- **UID:** `atelie-p2-certificado-tls-expirando` | **for:** `5m`
- **O que significa:** Certificado TLS expira em menos de 14 dias. Consulta: `min by (instance) ((probe_ssl_earliest_cert_expiry{job="blackbox-tls"} - time()) / 86400)`.
- **Impacto:** Quando expirar, navegadores bloqueiam o acesso ao serviço.
- **Diagnóstico:** Dashboard 06/01 (probe TLS); renove o certificado (ACME/proxy) e confira a cadeia. Dashboard principal: `atelie-06`.

<a id="disco-host-alto"></a>
### P3 — Disco do host acima de 80%

- **UID:** `atelie-p3-disco-host-alto` | **for:** `10m`
- **O que significa:** Disco do host acima de 80%. Consulta: `max by (instance) (1 - node_filesystem_avail_bytes{mountpoint="/",fstype!~"tmpfs|overlay|squashfs"} / node_filesystem_size_bytes{mountpoint="/",fstype!~"tmpfs|overlay|squashfs"})`.
- **Impacto:** Risco de parada de PostgreSQL/volumes Docker por falta de espaço.
- **Diagnóstico:** Dashboard 06; `docker system df`, logs/volumes grandes, retenção do Prometheus/Loki. Dashboard principal: `atelie-06`.

<a id="disco-minio-alto"></a>
### P3 — Capacidade do MinIO acima de 80%

- **UID:** `atelie-p3-disco-minio-alto` | **for:** `10m`
- **O que significa:** Capacidade do MinIO acima de 80%. Consulta: `1 - minio_cluster_capacity_usable_free_bytes / minio_cluster_capacity_usable_total_bytes`.
- **Impacto:** Uploads de imagens/arquivos podem falhar.
- **Diagnóstico:** Dashboard 06; remover objetos órfãos, ampliar volume. Dashboard principal: `atelie-06`.

<a id="caffeine-hit-ratio-baixo"></a>
### P3 — Hit ratio do cache Caffeine abaixo de 70%

- **UID:** `atelie-p3-caffeine-hit-ratio-baixo` | **for:** `10m`
- **O que significa:** Hit ratio do cache Caffeine abaixo de 70%. Consulta: `sum(rate(cache_gets_total{job="atelie-core",result="hit"}[10m])) / sum(rate(cache_gets_total{job="atelie-core"}[10m]))`.
- **Impacto:** Mais consultas ao banco no interceptor de conta; carga extra no Postgres.
- **Diagnóstico:** Dashboard 02; revisar TTL/tamanho do cache; logs do `AccountCompletionInterceptor`. Dashboard principal: `atelie-02`.

<a id="carrinho-retries-anormais"></a>
### P3 — Aumento anormal de retries WATCH/MULTI/EXEC

- **UID:** `atelie-p3-carrinho-retries-anormais` | **for:** `10m`
- **O que significa:** Aumento anormal de retries WATCH/MULTI/EXEC. Consulta: `sum(rate(atelie_cart_watch_retries_total[10m]))`.
- **Impacto:** Contenção alta no carrinho Redis; possíveis falhas ao adicionar itens.
- **Diagnóstico:** Dashboard 06 e 03; pico de tráfego/contenção em itens populares; latência do Redis. Dashboard principal: `atelie-06`.

<a id="ingestao-auditoria-atrasada"></a>
### P3 — Atraso de ingestão da auditoria acima de 5 min

- **UID:** `atelie-p3-ingestao-auditoria-atrasada` | **for:** `10m`
- **O que significa:** p95 de `ingested_at - event_timestamp` dos logs gravados nos últimos 5 min acima de 300s. Consulta: `max(atelie_audit_db_ingestion_lag_5m_p95_seconds{job="postgres-exporter-audit"})`.
- **Impacto:** Trilha de auditoria atrasada; consultas no painel admin não refletem eventos recentes.
- **Diagnóstico:** Fila `logs.receiver.queue` e outbox do atelie-core no dashboard 04; duração da gravação e pool no dashboard 10; relógio dos produtores (atraso negativo indica relógio adiantado). Dashboard principal: `atelie-10`.
