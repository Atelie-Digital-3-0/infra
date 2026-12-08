> Espelho operacional de `docs/observability-agent-spec.md`; a fonte da verdade é esse arquivo.
> Não edite aqui: altere a fonte e sincronize esta cópia.
> Links relativos ajustados para funcionar a partir da raiz do repositório.

# AI Agent Integration Spec — `atelie-observability`

> **Audiência:** Agentes de IA e engenheiros integrando qualquer serviço (atual ou futuro) ao microserviço central de observabilidade **`atelie-observability`** do ecossistema **Ateliê Digital**.
>
> **Documento de arquitetura completo:** [observability-plan.md](./docs/observability-plan.md)
>
> **Regra de ouro:** Este contrato é normativo. Antes de escrever código de instrumentação em qualquer repositório do ecossistema, siga todas as seções `MUST` / `MUST NOT` abaixo e valide contra o [Checklist de Verificação](#10-checklist-de-verificação-para-agentes-definition-of-done).

---

## 1. Contrato de Rede e Endpoints de Ingestão

Todos os serviços containerizados do ecossistema **DEVEM (`MUST`)** conectar-se à rede Docker externa **`atelie-observability-net`**.

| Sinal | Protocolo | Endpoint Interno (Docker) | Endpoint Local Dev (Host -> Compose) | Destino Interno |
|---|---|---|---|---|
| **Traces, Métricas e Logs** | OTLP gRPC (preferencial) | `http://otel-collector:4317` | `http://127.0.0.1:4317` | OTel Collector -> Tempo / Prometheus / Loki |
| **Traces, Métricas e Logs** | OTLP HTTP (alternativa) | `http://otel-collector:4318` | `http://127.0.0.1:4318` | OTel Collector -> Tempo / Prometheus / Loki |
| **Continuous Profiling** | Pyroscope HTTP | `http://pyroscope:4040` | `http://127.0.0.1:4040` | Grafana Pyroscope |
| **Frontend RUM (`atelie-web`)** | Grafana Faro HTTP | `http://alloy:12347/collect` | `http://127.0.0.1:12347/collect` (Prod: `https://rum.<dominio>/collect`) | Grafana Alloy -> Loki / Tempo / Prometheus |
| **Scrape de métricas (pull)** | HTTP GET `/actuator/prometheus` | `http://<servico>:8081/actuator/prometheus` | — | Prometheus (job por serviço; réplicas via DNS service discovery) |
| **Métricas do teste de carga (k6)** | Prometheus remote write | `http://prometheus:9090/api/v1/write` | `http://127.0.0.1:9090/api/v1/write` | Prometheus (`--web.enable-remote-write-receiver`) |
| **Health / Synthetic Probes** | HTTP GET | Porta de management interna do serviço (ex.: `:8081`) | — | Prometheus Blackbox Exporter |

> **Regra de segurança (`MUST NOT`):** Nunca exponha `:4317`, `:4318`, `:4040`, `:9090`, `:3100`, `:3200` ou a porta de gestão `/actuator` (`:8081`) na internet pública.

---

## 2. Registro Oficial de Serviços e Atributos de Recurso Obrigatórios

Todo sinal emitido via OTLP (traces, métricas e logs) e profiling **DEVE (`MUST`)** declarar os seguintes **OpenTelemetry Resource Attributes**:

| Atributo | Obrigatório | Regra / Valores Permitidos |
|---|---|---|
| `service.name` | Sim | Nome canônico em `kebab-case` (ver tabela abaixo) |
| `service.namespace` | Sim | Sempre `atelie-digital` |
| `service.version` | Sim | Versão semântica do artefato ou commit SHA curto (ex.: `0.0.1-SNAPSHOT`, `1.4.2`) |
| `deployment.environment.name` | Sim | `dev`, `staging` ou `prod` (espelhar também em `deployment.environment` por compatibilidade) |
| `service.instance.id` | **Sim** (`MUST`) | Hostname / ID do container ou UUID da instância. Obrigatório para distinguir réplicas (ex.: 1 vs N instâncias do worker no teste de carga) |

### Nomes Canônicos de Serviços (`service.name`)

| Serviço | `service.name` | Stack / Papel |
|---|---|---|
| Core Backend (`Atelie-Digital`) | `atelie-core` | Java 21 / Spring Boot 4 / Spring Modulith |
| Frontend Web | `atelie-web` | SPA / Browser RUM (Grafana Faro) |
| Serviço de Auditoria (consumidor `logs.events`) | `atelie-logs` | Consumidor RabbitMQ de auditoria de negócio |
| Proxy Reverso / API Gateway | `atelie-gateway` | Nginx / Traefik / Caddy |
| Microsserviço de processamento pesado (relatório, imagem, lote, exportação; exigido pelo Projeto Integrador) | `atelie-worker` (ou `atelie-<dominio>`, ex.: `atelie-reports`) | Consumidor RabbitMQ escalável horizontalmente (várias réplicas) |
| Futuros Microserviços | `atelie-<dominio>` | Ex.: `atelie-notifications`, `atelie-chat`, `atelie-recommendations` |

---

## 3. Variáveis de Ambiente Padronizadas

Qualquer serviço conectado ao `atelie-observability` **DEVE (`MUST`)** aceitar configuração via variáveis padrão OpenTelemetry e Pyroscope:

```dotenv
# OpenTelemetry (padrão cross-language)
OTEL_SERVICE_NAME=atelie-core
OTEL_RESOURCE_ATTRIBUTES=service.namespace=atelie-digital,deployment.environment.name=dev,deployment.environment=dev
OTEL_EXPORTER_OTLP_ENDPOINT=http://otel-collector:4317
OTEL_EXPORTER_OTLP_PROTOCOL=grpc
OTEL_TRACES_EXPORTER=otlp
OTEL_METRICS_EXPORTER=otlp
OTEL_LOGS_EXPORTER=otlp
OTEL_PROPAGATORS=tracecontext,baggage

# Em testes automatizados (unitários / integração / CI), SEMPRE desabilitar exportação:
# OTEL_SDK_DISABLED=true (ou equivalente do framework)

# Continuous Profiling (Grafana Pyroscope)
PYROSCOPE_ENABLED=true
PYROSCOPE_APPLICATION_NAME=atelie-core
PYROSCOPE_SERVER_ADDRESS=http://pyroscope:4040
```

---

## 4. Contrato de Propagação de Contexto (Distributed Tracing)

### 4.1 HTTP Síncrono (Frontend -> Gateway -> Backends -> Backends)
- **Propagador obrigatório (`MUST`):** **W3C Trace Context** (`traceparent`, `tracestate`) e **W3C Baggage** (`baggage`).
- **CORS (`MUST`):** Qualquer API chamada pelo browser (`atelie-web`) deve liberar `traceparent`, `tracestate` e `baggage` em `Access-Control-Allow-Headers` e expor `X-Trace-Id` em `Access-Control-Expose-Headers`.
- **Resposta HTTP (`SHOULD`):** Retornar o header `X-Trace-Id: <32-hex-trace-id>` em todas as respostas HTTP (incluindo respostas de erro `4xx`/`5xx`) para facilitar suporte e depuração.

### 4.2 Mensageria Assíncrona (RabbitMQ / AMQP)
- **Produtores (`MUST`):** Injetar `traceparent` e `tracestate` nos **headers AMQP** (`MessageProperties.headers`), **nunca** modificando o schema JSON do payload de negócio.
- **Consumidores (`MUST`):** Extrair `traceparent` e `tracestate` dos headers AMQP antes de executar a lógica de consumo, criando um span `CONSUMER` vinculado ao produtor.
- **Contrato imutável `logs.events` (`MUST NOT`):** O payload JSON (`snake_case`) de `AuditLogPayload` (`log_id`, `timestamp`, `microservice`, `actor`, `action`, `resource`, `resource_id`, `changes`, `reason`) **NÃO PODE** ser alterado para carregar metadados de tracing. O tracing entre `atelie-core` e `atelie-logs` **DEVE** trafegar exclusivamente nos **headers AMQP**.

### 4.3 Transactional Outbox (`integration.outbox_event`)
- **Gravação (`MUST`):** Persistir o contexto W3C em coluna dedicada nullable (`trace_context VARCHAR(512)`) na tabela da outbox no momento do `enqueue(...)`, mantendo o `payload` JSONB intocado.
- **Processamento (`MUST`):** Ao reivindicar o evento (`OutboxEventProcessor`), extrair `trace_context` e abrir um span filho ou `Span Link` antes de chamar `handler.handle(...)`.

---

## 5. Contrato de Logs Estruturados e Regras de LGPD / PII

### 5.1 Schema JSON Obrigatório
Todo log técnico emitido por qualquer serviço **DEVE (`MUST`)** ser JSON de uma linha (UTC ISO-8601) contendo:

```json
{
  "timestamp": "2026-11-30T19:20:00.123Z",
  "level": "INFO",
  "service.name": "atelie-core",
  "deployment.environment": "prod",
  "trace_id": "4bf92f3577b34da6a3ce929d0e0e4736",
  "span_id": "00f067aa0ba902b7",
  "actor_id": "550e8400-e29b-41d4-a716-446655440000",
  "logger": "br.com.ateliedigital.orders.services.CheckoutPixServiceImpl",
  "message": "PIX charge created successfully",
  "event.domain": "orders",
  "checkout_id": "9b1deb4d-3b7d-4bad-9bdd-2b0d7b3dcb6d"
}
```

> **Nota sobre correlação:** `trace_id` e `span_id` **DEVEM** usar nomes exatamente em `snake_case` (`trace_id`, `span_id`) ou o campo nativo OTLP `TraceId`/`SpanId` para que a regra `derivedFields` do Grafana Loki -> Tempo funcione automaticamente sem customização por serviço.

### 5.2 Regras Estritas de Privacidade (LGPD) — `MUST NOT`
Nenhum serviço **PODE (`MUST NOT`)** registrar em logs técnicos, atributos de spans, mensagens de erro ou tags de métricas:
- **CPF / CNPJ** em texto claro (usar máscara ou omitir; nunca em logs técnicos)
- **E-mail, telefone ou endereço residencial completo** (identificar o usuário sempre pelo `actor_id` = UUID `sub` do Keycloak, ou `"system"`)
- **Senhas, JWTs (`Authorization: Bearer ...`), cookies de sessão, refresh tokens**
- **Segredos de webhook e chaves de API** (`X-Webhook-Secret`, `X-Webhook-Signature`, `ABACATEPAY_TOKEN`, `MELHORENVIO_TOKEN`, `KEYCLOAK_ROLES_CLIENT_SECRET`, `MINIO_SECRET_KEY`)
- **Chaves PIX, dados bancários ou payloads brutos completos de webhooks/pagamentos**
- **Conteúdo de arquivos multipart**

> Mesmo com o processor de redação LGPD ativo no OTel Collector, **a responsabilidade primária de não vazar PII é da aplicação**.

---

## 6. Convenção de Métricas de Negócio e Proteção contra Cardinalidade

### 6.1 Nomenclatura
- Padrão: `atelie.<dominio>.<substantivo_ou_acao>[.<unidade>]` (tudo em minúsculas; Micrometer converte pontos `.` para `_` no Prometheus automaticamente).
- Exemplos: `atelie.checkout.created`, `atelie.payment.settlement.duration`, `atelie.outbox.backlog`, `atelie.webhook.received`, `atelie.external.call`.

### 6.2 Regra Crítica de Cardinalidade (`MUST NOT`)
**NUNCA** coloque valores ilimitados/únicos como labels/tags de métricas Prometheus/OTel:
- **PROIBIDO em labels:** `user_id`, `actor_id`, `keycloak_id`, `account_id`, `store_id`, `product_id`, `checkout_id`, `order_id`, `payment_id`, `webhook_event_id`, `cpf`, `email`, `ip`, URL bruta com UUID (`/api/products/550e8400-...`).
- **PERMITIDO em labels (domínio fechado e pequeno):** `service.name`, `http.route` (template `/api/products/{productId}`), `http.request.method`, `outcome` (`ok`, `error`, `timeout`, `duplicate`), `provider` (`abacatepay`, `melhorenvio`, `keycloak`, `viacep`, `minio`), `event_type`, `status`, `job`.
- **Onde colocar IDs de negócio (`checkout_id`, `order_id`, `actor_id`)?** Exclusivamente em **Logs estruturados** e **Atributos de Span** (Tempo), nunca em labels de métricas!

### 6.3 Métricas Obrigatórias do Microsserviço Pesado (`atelie-worker`)

Todo worker de processamento assíncrono **DEVE (`MUST`)** emitir, com labels de domínio fechado (`job_type`, `outcome`):

| Métrica | Tipo | Labels |
|---|---|---|
| `atelie.worker.job.received` | Counter | `job_type`, `outcome` (`accepted`, `duplicate`, `invalid`) |
| `atelie.worker.job.duration` | Timer | `job_type`, `outcome` (`ok`, `error`, `timeout`) |
| `atelie.worker.job.processed` | Counter | `job_type`, `outcome` (`ok`, `retry`, `dead`) |
| `atelie.worker.job.queue_wait.duration` | Timer | `job_type` |
| `atelie.worker.inflight` | Gauge | `job_type` |

`job_id`, `report_id` e similares **NUNCA** em labels; apenas em logs e atributos de span.

---

## 7. Health Checks e Probes

Todo serviço backend **DEVE (`MUST`)** expor em porta interna isolada (preferencialmente `:8081` para serviços JVM ou rota interna não exposta no proxy público):
- **Liveness (`/actuator/health/liveness` ou `/health/liveness`):** verifica apenas se o processo está vivo (sem depender de terceiros).
- **Readiness (`/actuator/health/readiness` ou `/health/readiness`):** verifica dependências locais essenciais (DB, Redis, RabbitMQ, Storage). **NÃO DEVE (`MUST NOT`)** falhar por instabilidade transitória de APIs de terceiros (ViaCEP, Melhor Envio, AbacatePay), para evitar restart/remoção em cascata.
- **Dependencies (`/actuator/health/dependencies` ou `/health/dependencies`):** grupo informativo opcional para status de integrações externas.
- **Métricas Prometheus (`/actuator/prometheus` ou `/metrics`) (`MUST`):** serviços JVM expõem `/actuator/prometheus` na mesma porta interna (`:8081`), com `micrometer-registry-prometheus` e `management.endpoints.web.exposure.include=health,info,prometheus`. Nunca na porta pública. Evitar exportar a mesma série por OTLP **e** scrape (usar `OTEL_METRICS_EXPORTER=none` quando o scrape estiver ativo).

---

## 8. Guias de Integração Plug-and-Play por Stack

### 8.1 Java 21 / Spring Boot 4 (`atelie-core` e futuros serviços JVM)

#### Armadilhas específicas já mapeadas no `atelie-core` (OBRIGATÓRIO corrigir)
1. **Jackson 3:** Spring Boot 4 usa `tools.jackson.databind.*` (não `com.fasterxml.jackson.*`). Não introduza dependência conflitante de Jackson 2 para logs/serialização sem validar compatibilidade.
2. **`RestClient.builder()` estático:** Em `OrdersCheckoutConfiguration` (`AbacatePayPaymentGateway`, `MelhorEnvioShippingGateway`) e `SubAccountConfiguration` (`AbacatePaySubAccountGateway`, `AbacatePayWithdrawalGateway`), o código atual chama `RestClient.builder()` diretamente. **Substitua** pela injeção do bean `RestClient.Builder` do Spring Boot e chame `builder.clone().baseUrl(...)` para cada client — sem isso, spans HTTP cliente, métricas e timeouts globais ficam **invisíveis**!
3. **`new RabbitTemplate(connectionFactory)` manual:** Em `PaymentExpirationRabbitConfiguration`, o template é criado manualmente com `new RabbitTemplate(connectionFactory)`. Configure `observationEnabled = true` nesse template (ou use `RabbitTemplateConfigurer`) e ative `spring.rabbitmq.template.observation-enabled=true` + `spring.rabbitmq.listener.simple.observation-enabled=true`.
4. **Spring Modulith:** Inclua `spring-modulith-starter-observability` para instrumentação automática de fronteiras entre módulos.
5. **CORS:** Em `SecurityConfiguration`, adicione `traceparent`, `tracestate`, `baggage` a `allowedHeaders` e `X-Trace-Id` a `exposedHeaders`.
6. **Cache Caffeine:** Em `AccountCompletionInterceptor`, adicione `.recordStats()` ao `Caffeine.newBuilder()` e registre o cache no `MeterRegistry` (`CaffeineCacheMetrics.monitor(...)`).
7. **Continuous Profiling (Pyroscope):** Em execução de container/produção, adicione `-javaagent:/opt/agents/pyroscope.jar` com `PYROSCOPE_SERVER_ADDRESS=http://pyroscope:4040` e `PYROSCOPE_APPLICATION_NAME=atelie-core`, mais bridge OTel Span Profiles para vincular spans do Tempo aos flamegraphs.
8. **Testes:** Crie/atualize propriedades de teste para desabilitar exportação OTLP (`management.otlp.metrics.export.enabled=false`, `management.otlp.tracing.export.enabled=false`, `management.otlp.logging.export.enabled=false` ou equivalente do Spring Boot 4.1.1) para que `./mvnw -B verify` jamais tente contatar `otel-collector`.

### 8.2 Frontend Web (`atelie-web` — TypeScript / SPA)
- Utilizar **Grafana Faro Web SDK** (`@grafana/faro-web-sdk` + `@grafana/faro-web-tracing`):
  - `url`: `${VITE_OBS_FARO_URL}` (ex.: `http://127.0.0.1:12347/collect` em dev; `https://rum.<dominio>/collect` em prod).
  - `app`: `{ name: 'atelie-web', version: <appVersion>, environment: <env> }`.
  - `TracingInstrumentation({ instrumentationOptions: { propagateTraceHeaderCorsUrls: [new RegExp(API_BASE_URL)] } })`.
  - Implementar `beforeSend` removendo CPF, e-mail, query params sensíveis e valores de inputs antes de enviar.
  - Nunca incluir segredos de API no bundle público.

### 8.3 Serviço de Auditoria (`atelie-logs`) e Workers RabbitMQ
- Configurar `OTEL_SERVICE_NAME=atelie-logs` (ou `atelie-<dominio>`).
- Ao consumir mensagens AMQP:
  1. Ler headers `traceparent` e `tracestate` das propriedades da mensagem.
  2. Extrair o contexto com o propagador W3C do SDK OTel e iniciar span `SpanKind.CONSUMER` com atributos `messaging.system=rabbitmq`, `messaging.destination.name=<fila>`, `messaging.operation.type=process`.
  3. Registrar métricas `atelie.audit.ingested` / `atelie.audit.rejected` (labels: `microservice`, `outcome`) — **sem** colocar `log_id` ou `resource_id` como label.
  4. Logar falhas de desserialização/persistência em JSON com `trace_id` e `log_id` (sem PII) antes de enviar para retry/DLQ.

### 8.4 Outros Microserviços Backend (Node.js / Python / Go)
- **Node.js / TypeScript:** `@opentelemetry/sdk-node` + `@opentelemetry/auto-instrumentations-node` + `@opentelemetry/exporter-trace-otlp-grpc` + `@opentelemetry/exporter-metrics-otlp-grpc` + `@opentelemetry/exporter-logs-otlp-grpc` + `@pyroscope/nodejs` + logger estruturado (`pino`) com `trace_id`/`span_id`.
- **Python (FastAPI/Django):** `opentelemetry-distro` + `opentelemetry-exporter-otlp-proto-grpc` + `opentelemetry-instrument` + `pyroscope-io` + `structlog` em JSON com `trace_id`/`span_id`.
- **Go:** `go.opentelemetry.io/otel` + `otlptracegrpc` + `otlpmetricgrpc` + `otlploggrpc` + `slog.NewJSONHandler` com `trace_id`/`span_id` + `grafana/pyroscope-go`.

### 8.5 Microsserviço de Processamento Pesado (`atelie-worker`) e Teste de Carga (k6)

- **Worker:** `OTEL_SERVICE_NAME=atelie-worker`, `service.instance.id` = hostname do container; consumir `<dominio>.<fluxo>.request` com DLQ `<dominio>.<fluxo>.dead`, extrair `traceparent`/`tracestate` dos headers AMQP (span `CONSUMER`), ser idempotente e emitir as métricas da seção 6.3. Deve funcionar com `docker compose up --scale atelie-worker=N`, sem estado local compartilhado.
- **Teste de carga (k6):** script versionado em `load-tests/`, executado com `k6 run -o experimental-prometheus-rw` e `K6_PROMETHEUS_RW_SERVER_URL=http://prometheus:9090/api/v1/write`, tag `testid=<cenario>-<N>inst-<data>`. Critério de aceitação em `load-tests/ACCEPTANCE.md` **definido antes** da primeira execução oficial. Medir: latência média/p95, vazão, taxa de erro, profundidade da fila (`rabbitmq_queue_messages_ready`/`unacked`), **tempo de drenagem da fila** (do fim da carga até `ready + unacked == 0`), CPU/memória por contêiner (cAdvisor) e comparação 1 vs N instâncias no dashboard `08-load-test-k6`.
- **Ambientes limitados (`prod-lite`):** em hospedagem com pouca RAM, o mínimo é Prometheus + Grafana + Loki + cAdvisor (~1,2–1,5 GB); Tempo, Pyroscope, Alloy/Faro e Blackbox são opcionais. Ver plano §7.3.

---

## 9. Contrato de Consulta e Monitoramento da Infraestrutura

Caso um novo serviço introduza nova dependência de infraestrutura (ex.: novo banco Postgres, novo schema, nova fila RabbitMQ, novo bucket MinIO):
1. **PostgreSQL:** conceder role `pg_monitor` ao usuário do `postgres_exporter`.
2. **RabbitMQ:** declarar filas duráveis com DLQ explícita seguindo o padrão `<dominio>.<fluxo>.dead`; o `rabbitmq_prometheus` descobrirá automaticamente as novas filas na porta `15692`.
3. **Blackbox Exporter:** adicionar o endpoint de readiness do novo serviço na lista `targets` em `atelie-observability/config/prometheus/prometheus.yml`.

---

## 10. Checklist de Verificação para Agentes (Definition of Done)

Antes de considerar a integração de qualquer serviço concluída, o agente **DEVE (`MUST`)** verificar todos os itens abaixo:

- [ ] **Identidade:** `service.name`, `service.namespace=atelie-digital`, `service.version` e `deployment.environment.name` aparecem corretamente em traces, métricas e logs.
- [ ] **Zero quebra de testes:** toda a suíte de testes automatizados do serviço passa sem depender do `atelie-observability` estar rodando.
- [ ] **Tracing ponta a ponta:** uma requisição HTTP gera trace completo no **Tempo**, incluindo spans de banco de dados, cache, mensageria e clientes HTTP externos (nenhum `RestClient`/`HttpClient` ou `RabbitTemplate` manual fora da instrumentação).
- [ ] **Propagação assíncrona:** eventos via Outbox e mensagens RabbitMQ propagam `traceparent`/`tracestate` sem alterar payloads de negócio (em especial `AuditLogPayload`).
- [ ] **Correlação Logs <-> Traces:** logs aparecem no **Loki** em JSON com `trace_id` e `span_id`, e o botão de salto `Loki -> Tempo` / `Tempo -> Loki` funciona no Grafana.
- [ ] **Métricas e Cardinalidade:** métricas HTTP RED, runtime e `atelie.*` aparecem no **Prometheus** sem nenhum ID de usuário/pedido/CPF nas labels.
- [ ] **Profiling (se aplicável):** perfis do serviço aparecem no **Pyroscope** sob o mesmo `service.name`.
- [ ] **Health Checks:** endpoints de `liveness` e `readiness` respondem `200 OK` na porta interna isolada, sem expor `/actuator` publicamente.
- [ ] **CORS (se API consumida por browser):** preflight `OPTIONS` aceita `traceparent`, `tracestate`, `baggage` e expõe `X-Trace-Id`.
- [ ] **Métricas expostas (PI):** `/actuator/prometheus` na porta interna é raspado pelo Prometheus (`up == 1`) e aparece no painel do Grafana.
- [ ] **Instâncias (se escalável):** `service.instance.id` distinto por réplica; dashboards separam réplicas.
- [ ] **Worker (se aplicável):** métricas `atelie.worker.*`, DLQ declarada e propagação `traceparent` AMQP funcionando.
- [ ] **Teste de carga (se aplicável):** script k6 versionado, critério de aceitação prévio, métricas no Prometheus e dashboard `08` mostrando 1 vs N instâncias e tempo de drenagem.
- [ ] **Ambiente publicado:** perfil `prod-lite` acessível por URL, sem expor portas de ingestão, Prometheus ou `/actuator`.
- [ ] **Conformidade LGPD:** teste enviando CPF/e-mail/token fictício confirma ausência de vazamento nos logs no Loki e nos atributos de spans no Tempo.
