# Plano de Observabilidade — Ecossistema Ateliê Digital (`atelie-observability`)

> **Escopo deste documento:** Estudo completo de todos os elementos do projeto `Atelie-Digital` (`atelie-core`), arquitetura do microserviço dedicado de observabilidade (`atelie-observability`) conectado ao `atelie-core` e aos demais serviços do ecossistema, plano de integração ponta a ponta e prompts prontos para execução.
>
> **Documento complementar para agentes de IA:** Consulte [observability-agent-spec.md](./observability-agent-spec.md) para a especificação operacional enxuta e padronizada destinada à leitura por agentes de IA durante a integração de qualquer serviço ao `atelie-observability`.

---

## Sumário

1. [Estudo Completo dos Elementos do Projeto (`atelie-core`)](#1-estudo-completo-dos-elementos-do-projeto-atelie-core)
2. [Diagnóstico Atual de Observabilidade e Armadilhas no Código](#2-diagnóstico-atual-de-observabilidade-e-armadilhas-no-código)
3. [Arquitetura do Microserviço de Observabilidade (`atelie-observability`)](#3-arquitetura-do-microserviço-de-observabilidade-atelie-observability)
4. [Projeto dos 7 Pilares de Observabilidade](#4-projeto-dos-7-pilares-de-observabilidade)
5. [Relação com o Serviço de Auditoria (`logs.events`)](#5-relação-com-o-serviço-de-auditoria-logsevents)
6. [Segurança, Autenticação Keycloak OIDC, LGPD e Retenção](#6-segurança-autenticação-keycloak-oidc-lgpd-e-retenção)
7. [Infraestrutura, Deploy Docker Compose (Dev vs Prod) e Orçamento de Recursos](#7-infraestrutura-deploy-docker-compose-dev-vs-prod-e-orçamento-de-recursos)
8. [Plano de Integração Multi-Serviço](#8-plano-de-integração-multi-serviço)
9. [Roadmap de Implementação em Fases](#9-roadmap-de-implementação-em-fases)
10. [Prompts Prontos para Execução](#10-prompts-prontos-para-execução)
11. [Rastreabilidade com o Projeto Integrador (DSC 2026.2) e Estratégia de Corte](#11-rastreabilidade-com-o-projeto-integrador-dsc-20262-e-estratégia-de-corte)

> Seções relacionadas ao Projeto Integrador: [4.7 Teste de Carga (k6)](#47-observabilidade-do-teste-de-carga-k6--requisito-do-projeto-integrador-5), [4.8 Microsserviço Pesado](#48-microsserviço-de-processamento-pesado-atelie-worker--requisito-do-projeto-integrador-41), [4.9 Scrape Actuator/Prometheus](#49-exposição-de-métricas-via-actuatorprometheus-scrape-pull-complementar) e [7.3 Perfil Mínimo de Produção](#73-perfil-mínimo-de-produção-prod-lite).

---

## 1. Estudo Completo dos Elementos do Projeto (`atelie-core`)

### 1.1 Identidade e Stack Tecnológica

| Atributo | Valor observado no repositório |
|---|---|
| Aplicação | `atelie-core` (`br.com.ateliedigital.AtelieDigitalApplication`) |
| Linguagem & Runtime | Java 21 |
| Framework | Spring Boot `4.1.1` (Jackson 3 em `tools.jackson.databind.*`, `SNAKE_CASE` global na API) |
| Arquitetura Interna | Monólito Modular com **Spring Modulith `2.1.1`** (`spring-modulith-starter-core` + `runtime`) |
| Segurança | Spring Security + OAuth2 Resource Server (JWT validado contra Keycloak 26.2, audiência `atelie-core`) |
| Persistência Relacional | PostgreSQL 16 + Spring Data JPA (`open-in-view: false`, `ddl-auto: validate`, TZ `UTC`) + Flyway |
| Persistência em Memória / Cache | Redis `7.4-alpine` (AOF ligado, carrinhos sem TTL) + Caffeine in-memory (`AccountCompletionInterceptor`) |
| Mensageria | RabbitMQ `4-management-alpine` (`publisher-confirm-type: correlated`, `publisher-returns: true`, `mandatory: true`) |
| Storage de Objetos | MinIO (API S3, SDK `io.minio:minio:9.0.4` + `okhttp-jvm:5.5.1`, bucket `atelie-media`) |
| Agendamento / Jobs | Quartz (`RAMJobStore`, 3 jobs a cada 60s) + Spring `@Scheduled` (Outbox 5s + Limpeza de Auditoria 60s) |
| Documentação API | `springdoc-openapi-starter-webmvc-ui:3.1.0` (`/swagger-ui/**`, `/v3/api-docs/**`) |
| Qualidade / CI | GitHub Actions (`./mvnw -B verify`, Testcontainers PostgreSQL/Redis, JaCoCo `0.8.14`, Pitest `1.30.2` no módulo `cart`) |

### 1.2 Módulos de Domínio e Infraestrutura (`src/main/java/br/com/ateliedigital`)

| Módulo | Responsabilidade Principal | Controllers / Entrypoints | Persistência / Estado | Processos Assíncronos / Integrações |
|---|---|---|---|---|
| `accounts` | Cadastro de contas, endereços, subcontas de recebimento (vendedores), saques PIX e controle de completude cadastral (`AccountCompletionInterceptor`) | `AccountController` (`/api/accounts`), `AddressController` (`/api/accounts/me/addresses`), `SubAccountController` (`/api/accounts/stores/{storeId}/subaccount`), `WithdrawalController` (`/api/accounts/stores/{storeId}/withdrawals`), `WithdrawalWebhookController` (`/api/accounts/webhooks/abacatepay/withdrawals`) | Postgres schema `accounts` (`accounts`, `addresses`, `sub_accounts`, `withdrawals`, `withdrawal_events`); Cache Caffeine (`existingAccounts`, TTL 5m, max 10k) | `KeycloakAdminClient`, `ViaCepClient`, `AbacatePaySubAccountGateway`, `AbacatePayWithdrawalGateway`, `AccountAuditTrail`, Quartz `SubAccountReconciliationJob` (60s) e `WithdrawalEventReconciliationJob` (60s) |
| `audit` | Auditoria de negócio via Outbox -> RabbitMQ (`logs.events` / `logs.register`) e expurgo de eventos já entregues | Nenhum HTTP (consumido internamente via `AuditManagement`; rota `/api/audit/**` reservada para `ADMIN` na segurança) | Reaproveita `integration.outbox_event`; tabelas Envers (`audit.*`) removidas na `V15` | `AuditLogPublishHandler` (`AUDIT_LOG_REGISTER`, `retryUntilDelivered=true`), `AuditCleanupScheduler` (`@Scheduled` 60s), `CurrentActor` (JWT `sub` ou `system`) |
| `cart` | Carrinho de compras persistente por usuário autenticado (`cart:{keycloakId}`) com controle otimista `WATCH/MULTI/EXEC` (até 10 tentativas + backoff aleatório) | `CartController` (`/api/carts`, `/api/carts/items`, `/api/carts/items/{productVariantId}`) | Redis (hash por usuário, sem TTL, AOF ligado; limites: 99 un/item, 50 itens distintos) | `CartManagement` (interface interna usada por outros módulos) |
| `orders` | Cotação de frete, criação idempotente de checkout (`Idempotency-Key`), reserva de estoque, cobrança PIX transparente com split por loja, ingestão de webhook financeiro, liquidação/cancelamento e consulta de pedidos/fretes | `CheckoutApiController` (`/api/orders/checkouts`, `/quotes`, `/{id}/cancel`), `OrderReadController` (`/api/orders`, `/{id}`, `/{id}/shipment`), `AbacatePayWebhookController` (`/api/orders/webhooks/abacatepay`) | Postgres schema `orders` (`checkouts`, `payments`, `orders`, `order_items`, `shipments`, `payment_splits`, `shipping_quotes`, `webhook_events`) | `AbacatePayPaymentGateway`, `MelhorEnvioShippingGateway`, Quartz `PaymentReconciliationJob` (60s), RabbitMQ Delay/Ready/Dead (`orders.payment.delay` -> `orders.payment.expiration` -> `orders.payment.dead`) + `PaymentExpirationConsumer` (`ackMode=MANUAL`, até 3 retries) |
| `outbox` | Transactional Outbox genérica para entrega garantida de eventos assíncronos | Nenhum HTTP | Postgres schema `integration` (`outbox_event` com status `PENDING`, `PROCESSING`, `PROCESSED`, `DEAD`, backoff exponencial 30s..3600s, lock otimista `locked_until`) | `OutboxEventProcessor` (`@Scheduled` 5s, lote de 20 eventos), despacha para implementações de `OutboxEventHandler` |
| `product` | Catálogo de produtos, variações, imagens (multipart até 5MB/arquivo e 32MB/request), busca paginada e reservas de estoque para checkout | `ProductController` (`/api/stores/{storeId}/products`, `/api/products/{productId}`, `/variations/...`, `/images`, `/api/products/search`) | Postgres schema `product` (`products`, `product_variations`, `product_images`, `stock_reservations`, `stock_reservation_items`) | `StorageService` (upload imediato; exclusão assíncrona via Outbox), `ProductOrdersAdapter` (contrato com `orders`) |
| `storage` | Abstração de armazenamento de arquivos/imagens sobre MinIO S3 | Nenhum HTTP direto | MinIO bucket `atelie-media` | `MinioObjectStorage` (upload/download/delete/exists/URL pública), `StorageObjectDeletionHandler` (Outbox `STORAGE_OBJECT_DELETION_REQUESTED`) |
| `store` | Cadastro/edição/remoção de lojas de artesãos, categorias, endereços de loja e concessão assíncrona do papel `ARTISAN` | `StoreController` (`/api/stores`, `/{storeId}`, `/me`, `/categories`), `StoreAddressController` (`/api/stores/addresses/zip-code/{zipCode}`) | Postgres schema `store` (`stores`, `store_addresses`, `categories`) | `ViaCepStoreClient`, `StoreCreatedHandler` (Outbox `STORE_CREATED` -> `AccountManagement.grantArtisanRole` -> Keycloak Admin), `StoreOwnership`, `StoreShippingOrigins` |
| `security` / `exceptions` / `config` | Validação JWT Keycloak (`realm_access` + `resource_access`), CORS para `atelie-web`, tratamento global de exceções (`GlobalExceptionHandler` + `ApiError`), OpenAPI | Cross-cutting em todas as rotas HTTP | Stateless | `SecurityFilterChain`, `RestControllerAdvice` |

### 1.3 Inventário Completo de Persistência (PostgreSQL + Redis + MinIO + Caffeine)

- **PostgreSQL 16 (Flyway gerencia schemas `outbox,accounts,product,orders,store,integration,audit`):**
  - `accounts`: `accounts`, `addresses`, `sub_accounts`, `withdrawals`, `withdrawal_events`
  - `store`: `categories`, `store_addresses`, `stores`
  - `product`: `products`, `product_variations`, `product_images`, `stock_reservations`, `stock_reservation_items`
  - `orders`: `checkouts`, `payments`, `orders`, `order_items`, `shipments`, `payment_splits`, `shipping_quotes`, `webhook_events`
  - `integration`: `outbox_event`
  - `audit`: vazio após `V15__drop_envers_tables.sql` (Envers removido em favor do serviço externo de logs)
  - Em produção (`compose.prod.yaml`), existe ainda uma instância PostgreSQL dedicada `keycloak-db` para o Keycloak.
- **Redis 7.4 (`compose.yaml`):**
  - Chave `cart:{keycloakId}` (Hash JSON), **sem TTL** — a durabilidade depende 100% de AOF (`--appendonly yes`), tornando falhas de persistência/memória no Redis críticas para a experiência de compra.
- **MinIO (S3):**
  - Bucket `atelie-media` (criado via `minio-init`). Uploads síncronos nas rotas multipart de lojas/produtos; deleções assíncronas via Outbox.
- **Caffeine (in-memory):**
  - Cache local `existingAccounts` no `AccountCompletionInterceptor` (TTL `5m`, máx `10.000` entradas; só cacheia existência, nunca ausência).

### 1.4 Inventário de Mensageria, Jobs e Processamento em Segundo Plano

| Mecanismo | Componente | Frequência / Fila | Risco Operacional se Falhar |
|---|---|---|---|
| `@Scheduled` (5s) | `OutboxEventProcessor` | Polling em `integration.outbox_event` (20/ciclo) | Acúmulo de eventos `PENDING`, eventos indo para `DEAD`, artesão sem role `ARTISAN`, imagens órfãs no MinIO, auditoria represada |
| `@Scheduled` (60s) | `AuditCleanupScheduler` | Expurgo de `AUDIT_LOG_REGISTER` já `PROCESSED` | Crescimento indefinido da tabela `integration.outbox_event` |
| Quartz (`RAMJobStore`, 60s) | `PaymentReconciliationJob` | Varredura de até 50 pagamentos pendentes/desconhecidos + webhooks pendentes | Pedidos pagos no AbacatePay sem confirmação no sistema ou estoque preso indefinidamente |
| Quartz (`RAMJobStore`, 60s) | `SubAccountReconciliationJob` | Reconciliação de até 50 subcontas em estado incerto | Lojas bloqueadas sem poder receber split de pagamento |
| Quartz (`RAMJobStore`, 60s) | `WithdrawalEventReconciliationJob` | Recuperação de até 50 eventos de webhook de saque pendentes | Saldo/status de saque desatualizado para artesãos |
| RabbitMQ Producer (Outbox) | `AuditLogPublishHandler` | Exchange `logs.events` (topic), RK `logs.register`, `mandatory=true`, confirm 5s | Se não houver fila vinculada ou broker rejeitar, evento fica em retry infinito na Outbox |
| RabbitMQ Delay/Consumer | `RabbitPaymentExpirationPublisher` + `PaymentExpirationConsumer` | `orders.payment.delay` (TTL) -> `orders.payment.ready` -> fila `orders.payment.expiration` -> DLQ `orders.payment.dead` | Pagamentos expirados não liberando reserva de estoque; mensagens caindo na DLQ silenciosamente |

### 1.5 Integrações Externas e Dependências Críticas

| Integração | Protocolo / Endpoints | Timeout Atual | Impacto de Indisponibilidade / Latência |
|---|---|---|---|
| **AbacatePay v2** | REST HTTPS (`/transparents/create`, `/transparents/check`, subcontas, saques) + Webhooks de entrada com `X-Webhook-Secret` e `X-Webhook-Signature` (HMAC) | Padrão `RestClient.builder()` (**atenção:** timeouts globais de `spring.http.clients` podem não ser aplicados se instanciado via `RestClient.builder()` estático!) | Bloqueio de checkout PIX, estados `CREATION_UNKNOWN`, atraso em liquidação/saques |
| **Melhor Envio v2** | REST HTTPS (`/shipment/calculate`) | Mesmo risco acima (`RestClient.builder()` estático) | Falha na cotação de frete durante o checkout |
| **Keycloak 26.2** | OIDC JWKS (validação JWT) + Admin REST API (`/admin/realms/atelie/users...`, `client_credentials` via `atelie-core-roles`) + SMTP/Mailpit | `connect-timeout: 2s`, `read-timeout: 3s` (usa `RestClient.Builder` injetado) | Falha de login, cadastro de conta, e-mail de verificação e promoção para `ARTISAN` |
| **ViaCEP** | REST HTTPS (`https://viacep.com.br`) | `connect-timeout: 2s`, `read-timeout: 3s` (usa `RestClient.Builder` injetado) | Erro `502 Bad Gateway` (`ZipCodeLookupException`) no cadastro de endereços |
| **MinIO S3** | HTTP/HTTPS S3 API via `MinioClient` | Configuração padrão OkHttp | Erro `503 Service Unavailable` (`StorageException`) no upload/download de mídia |

### 1.6 Ecossistema de Serviços Conectados

Além do `atelie-core`, o ecossistema mapeado inclui:
1. **`atelie-web` (Frontend SPA):** Client público no Keycloak (`CORS_ALLOWED_ORIGINS`, `ATELIE_WEB_ORIGIN`), consome `/api/**` com Bearer JWT e `Idempotency-Key`.
2. **Serviço de Logs / Auditoria (`atelie-logs`):** Serviço externo já previsto no `atelie-core`, responsável por declarar e consumir a fila ligada ao exchange `logs.events` (`logs.register`) e persistir a trilha de auditoria (`AuditLogPayload` em `snake_case`).
3. **Infraestrutura Compartilhada:** PostgreSQL (`atelie` e `keycloak-db`), Redis, RabbitMQ, Keycloak, MinIO e containers/host Docker.
4. **Futuros Microserviços Backend e Gateway:** Serviços planejados (ex.: Notificações, Chat, Recomendações) e proxy reverso/API Gateway (Nginx/Caddy/Traefik já previsto nos comentários do `compose.prod.yaml`).

---

## 2. Diagnóstico Atual de Observabilidade e Armadilhas no Código

O estudo direto do código-fonte revelou **gaps críticos** e **armadilhas sutis** que precisam ser endereçadas na integração:

1. **Ausência total de telemetria nativa no `pom.xml`:**
   - Não existem `spring-boot-starter-actuator`, `micrometer-*`, `opentelemetry-*` nem encoder JSON de logs (ex.: Logstash Logback Encoder ou Structured Logging nativo do Spring Boot 3.4+/4).
   - Não há endpoints de `liveness`/`readiness` para orquestradores/healthchecks.
2. **Armadilha #1 — `RestClient.builder()` estático em 4 gateways financeiros/logísticos:**
   - `KeycloakAdminClient`, `ViaCepClient` e `ViaCepStoreClient` injetam `RestClient.Builder` gerenciado pelo Spring Boot (recebendo timeouts globais e instrumentação automática de tracing/métricas).
   - **Porém**, `OrdersCheckoutConfiguration` (`AbacatePayPaymentGateway`, `MelhorEnvioShippingGateway`) e `SubAccountConfiguration` (`AbacatePaySubAccountGateway`, `AbacatePayWithdrawalGateway`) chamam **`RestClient.builder()` estaticamente**. Isso **burla** a instrumentação automática do Spring Boot/Micrometer e os timeouts configurados em `spring.http.clients`! Na integração, será obrigatório injetar `RestClient.Builder` (clonando via `.clone()`) nessas configurações.
3. **Armadilha #2 — `new RabbitTemplate(connectionFactory)` manual na expiração de pagamentos:**
   - `PaymentExpirationRabbitConfiguration` instancia `new RabbitTemplate(connectionFactory)` diretamente em vez de usar/derivar o bean configurado pelo Spring (`RabbitTemplate` com `observationEnabled = true`). Sem habilitar observação nesse template e no `SimpleRabbitListenerContainerFactory`, o trace distribuído quebrará entre `CheckoutPixService` -> `orders.payment.delay` -> `PaymentExpirationConsumer`.
4. **Armadilha #3 — Quebra de Distributed Tracing na fronteira da Transactional Outbox:**
   - Eventos gravados em `integration.outbox_event` são processados em outra thread e segundos depois pelo `OutboxEventProcessor`. Sem capturar o `traceparent`/`tracestate` no `OutboxManagement.enqueue(...)` e restaurá-lo (como span link ou parent context) no `OutboxEventProcessor`, os traces de criação de loja -> concessão de role `ARTISAN`, exclusão de produto -> remoção no MinIO, e eventos de auditoria ficarão órfãos.
5. **Armadilha #4 — CORS bloqueando Distributed Tracing do Frontend (`atelie-web`):**
   - `SecurityConfiguration.corsConfigurationSource` permite apenas os headers `Authorization`, `Content-Type` e `Idempotency-Key`. Quando `atelie-web` enviar `traceparent`, `tracestate` e `baggage` (W3C Trace Context), o browser falhará no preflight CORS se esses headers não forem liberados.
6. **Armadilha #5 — Logs escassos, não estruturados e sem `trace_id` no `ApiError`:**
   - Poucas classes possuem logger (ex.: `OutboxEventProcessor`, `GlobalExceptionHandler`, `PaymentReconciliationSweepImpl`, `ViaCepClient`, `AccountService`).
   - `PaymentExpirationConsumer` faz `channel.basicNack(tag, false, false)` no `catch (RuntimeException)` **sem logar o erro**, enviando mensagens silenciosamente para a DLQ `orders.payment.dead`!
   - `GlobalExceptionHandler` retorna `ApiError(timestamp, status, message, path)` sem um identificador de correlação (`trace_id` via header `X-Trace-Id` ou campo), dificultando o suporte ao usuário.
7. **Armadilha #6 — `compose.prod.yaml` incompleto em relação às dependências:**
   - Em `compose.prod.yaml`, existem `postgres`, `keycloak-db`, `keycloak`, `minio` e `minio-init`, mas `redis` e `rabbitmq` ainda só constam em `compose.yaml` (dev). O plano de observabilidade precisa prever a rede compartilhada e a descoberta de todos os componentes tanto em `dev` quanto em `prod`.
8. **Armadilha #7 — Exposição potencial de PII/segredos:**
   - Apenas `AccountAuditTrail` mascara CPF (`CpfMask`). Logs técnicos, exceções de parsing de webhook, payloads de erro do AbacatePay/Melhor Envio, e-mails, tokens JWT e headers `X-Webhook-Secret` / `X-Webhook-Signature` exigem sanitização em duas camadas (na aplicação e no OpenTelemetry Collector).

---

## 3. Arquitetura do Microserviço de Observabilidade (`atelie-observability`)

O microserviço `atelie-observability` será um **serviço dedicado e desacoplado** (repositório/stack próprio em Docker Compose) baseado no ecossistema **OpenTelemetry + Grafana LGTM+P** (Loki, Grafana, Tempo, Prometheus/Mimir, Pyroscope) + **Blackbox Exporter** + **Exporters de Infraestrutura**.

### 3.1 Topologia Completa Multi-Serviço

```mermaid
flowchart LR
    subgraph Clients["Frontend e Acessos"]
        WEB["atelie-web (SPA)<br/>Grafana Faro / OTel Web<br/>RUM + Web Vitals + traceparent"]
        ADMIN["Time / Admin<br/>Navegador"]
    end

    subgraph Edge["Borda / Proxy Reverso"]
        PROXY["Nginx / Traefik / Caddy<br/>(HTTPS + Access Logs + OTel)"]
    end

    subgraph Services["Servicos de Aplicacao"]
        CORE["atelie-core<br/>Java 21 / Spring Boot 4<br/>Actuator + Micrometer OTel<br/>+ Pyroscope Agent"]
        LOGS_SVC["atelie-logs<br/>Servico de Auditoria<br/>(Consome logs.events)"]
        FUTURE["Futuros Microservicos<br/>Notificacoes / Chat /<br/>Recomendacoes"]
    end

    subgraph SharedInfra["Infraestrutura Compartilhada"]
        PG["PostgreSQL 16<br/>(atelie + keycloak-db)"]
        REDIS["Redis 7.4 (AOF)"]
        RMQ["RabbitMQ 4<br/>(Plugin Prometheus :15692)"]
        KC["Keycloak 26.2<br/>(OIDC + /metrics :9000)"]
        MINIO["MinIO S3<br/>(/minio/v2/metrics)"]
        HOST["Docker Host / Containers"]
    end

    subgraph ObsService["Microservico: atelie-observability (Rede: atelie-observability-net)"]
        OTEL["OTel Collector Contrib<br/>:4317 gRPC | :4318 HTTP<br/>(Redacao LGPD + Tail Sampling)"]
        ALLOY["Grafana Alloy<br/>(Faro RUM Receiver +<br/>Docker stdout fallback)"]
        EXPORTERS["Exporters<br/>postgres_exporter, redis_exporter,<br/>cAdvisor, node_exporter"]
        BLACKBOX["Blackbox Exporter<br/>(Synthetic Probes HTTP/TLS)"]

        PROM["Prometheus<br/>(Metricas 90d + Recording Rules)"]
        LOKI["Loki<br/>(Logs JSON 15-30d)"]
        TEMPO["Tempo<br/>(Traces 15-30d + Span Metrics)"]
        PYRO["Pyroscope<br/>(Continuous Profiling 14-30d)"]
        GRAFANA["Grafana<br/>(Dashboards, SLOs, Alerting,<br/>Explore Traces/Logs/Profiles)"]
    end

    WEB -->|"HTTP API + traceparent"| PROXY
    WEB -->|"RUM / Web Vitals / JS Errors"| ALLOY
    PROXY --> CORE
    PROXY --> FUTURE
    CORE -->|"Outbox -> logs.events"| RMQ
    RMQ -->|"logs.register"| LOGS_SVC

    CORE -->|"OTLP gRPC (Traces, Metrics, Logs)"| OTEL
    CORE -->|"Continuous Profiles"| PYRO
    LOGS_SVC -->|"OTLP gRPC"| OTEL
    FUTURE -->|"OTLP gRPC"| OTEL
    PROXY -->|"OTLP / Metrics"| OTEL

    ALLOY --> LOKI
    ALLOY --> TEMPO
    ALLOY --> PROM

    OTEL -->|"Remote Write / Scrape"| PROM
    OTEL -->|"OTLP Logs"| LOKI
    OTEL -->|"OTLP Traces"| TEMPO

    EXPORTERS --> PG
    EXPORTERS --> REDIS
    EXPORTERS --> HOST
    PROM -->|"Scrape"| EXPORTERS
    PROM -->|"Scrape :15692"| RMQ
    PROM -->|"Scrape :9000"| KC
    PROM -->|"Scrape S3 metrics"| MINIO
    PROM -->|"Scrape Probes"| BLACKBOX
    BLACKBOX -->|"HTTP/TLS Checks"| CORE
    BLACKBOX -->|"OIDC/Live Checks"| KC
    BLACKBOX -->|"Health Check"| MINIO

    TEMPO -->|"Metrics Generator (RED / Service Graph)"| PROM
    GRAFANA --> PROM
    GRAFANA --> LOKI
    GRAFANA --> TEMPO
    GRAFANA --> PYRO
    ADMIN -->|"Login OIDC (Role ADMIN)"| KC
    ADMIN --> GRAFANA
```

### 3.2 Componentes do `atelie-observability` e Suas Responsabilidades

| Componente | Imagem Recomendada | Papel no Microserviço | Portas Internas (Rede Docker) |
|---|---|---|---|
| **OpenTelemetry Collector (Contrib)** | `otel/opentelemetry-collector-contrib` | Porta única de entrada OTLP (`gRPC` e `HTTP`) para todos os serviços. Executa sanitização LGPD/PII (`transform`/`attributes` processor), enriquecimento de metadados, batching, proteção de memória (`memory_limiter`) e **Tail-Based Sampling** de traces | `4317` (OTLP gRPC), `4318` (OTLP HTTP), `8888` (métricas próprias), `13133` (health) |
| **Grafana Alloy** | `grafana/alloy` | Receptor **Faro RUM** para o frontend `atelie-web` (Web Vitals, sessões, erros JS) + coleta opcional de `stdout` de containers que ainda não exportam logs via OTLP (ex.: Nginx, RabbitMQ, Postgres, Keycloak) | `12347` (Faro HTTP receiver via proxy), `12345` (UI interna) |
| **Prometheus** | `prom/prometheus` | Armazenamento de séries temporais (TSDB), avaliação de **Recording Rules** (SLIs/SLOs), scrape de exporters de infraestrutura, RabbitMQ, Keycloak, MinIO, OTel Collector e Blackbox; recebe `remote_write` do OTel Collector e do Tempo Metrics Generator | `9090` |
| **Grafana Loki** | `grafana/loki` | Armazenamento indexado por labels de baixa cardinalidade para logs estruturados JSON de todos os serviços, com suporte a LogQL e correlação direta via `trace_id` | `3100` |
| **Grafana Tempo** | `grafana/tempo` | Backend de Distributed Tracing OTLP, geração automática de **Service Graph** e **Span Metrics** (RED por serviço/operação), além de ligação nativa com **Pyroscope** (Span Profiles) e **Loki** (Traces-to-Logs) | `3200` (HTTP), `4317` (OTLP interno) |
| **Grafana Pyroscope** | `grafana/pyroscope` | Armazenamento e visualização de perfis contínuos de CPU, alocação de memória, locks e goroutines/threads, integrado ao Grafana e aos spans do Tempo | `4040` |
| **Blackbox Exporter** | `prom/blackbox-exporter` | Monitoramento sintético (probes HTTP/HTTPS/TLS/TCP) verificando disponibilidade real, tempo de resposta e validade de certificados SSL | `9115` |
| **Exporters de Infra** | `postgres_exporter`, `redis_exporter`, `cAdvisor`, `node_exporter` | Coleta de métricas de banco (incluindo queries customizadas de Outbox/Webhooks), Redis AOF/memória, containers Docker e SO host | `9187`, `9121`, `8080` (interno), `9100` |
| **Grafana** | `grafana/grafana` | Camada única de visualização, correlação (Logs <-> Traces <-> Metrics <-> Profiles), painéis de SLO/Error Budget, Unified Alerting e autenticação OIDC via Keycloak (role `ADMIN`) | `3000` (exposta via loopback/proxy reverso) |

> **Nota sobre Prometheus vs Mimir:** Para operação em VPS/servidor dedicado via Docker Compose, **Prometheus local com TSDB + retenção de 90d** oferece o melhor equilíbrio entre simplicidade operacional e consumo de RAM. O desenho via `remote_write` no OTel Collector permite migrar futuramente para **Grafana Mimir** (com backend S3/MinIO) sem alterar nenhuma linha nos serviços instrumentados.

### 3.3 Estrutura Sugerida do Repositório `atelie-observability`

```text
atelie-observability/
├── README.md
├── AGENT_INTEGRATION_SPEC.md          # Espelho operacional de docs/observability-agent-spec.md
├── .env.example
├── compose.yaml                       # Perfil base / dev leve
├── compose.prod.yaml                  # Override prod (limites RAM/CPU, OIDC obrigatório, retenção 30d/90d)
├── config/
│   ├── otel-collector/
│   │   ├── otel-collector.dev.yaml    # Sampling 100%, logs debug opcionais
│   │   └── otel-collector.prod.yaml   # Redação LGPD, memory_limiter, tail_sampling, batch
│   ├── alloy/
│   │   └── config.alloy               # Receptor Faro RUM + coleta de logs de containers infra
│   ├── prometheus/
│   │   ├── prometheus.yml             # Scrape configs (exporters, RabbitMQ, Keycloak, MinIO, Blackbox)
│   │   ├── rules/
│   │   │   ├── slo-recording.yml      # Recording rules de SLI / Error Budget
│   │   │   ├── infra-alerts.yml       # Regras de alerta de infra (se usado Alertmanager/Grafana)
│   │   │   └── load-test.yml          # Recording rules do teste de carga (fila drenada, vazão, p95 k6)
│   │   └── queries/
│   │       └── postgres-custom.yml    # Queries de backlog Outbox, WebhookEvents e WithdrawalEvents
│   ├── loki/
│   │   └── loki-config.yaml           # Schema TSDB v13, retenção 15-30d, compaction
│   ├── tempo/
│   │   └── tempo-config.yaml          # OTLP ingest, metrics_generator (service-graphs + span-metrics), retenção
│   ├── pyroscope/
│   │   └── pyroscope-config.yaml      # Retenção 14-30d, limites de ingestão
│   ├── blackbox/
│   │   └── blackbox.yml               # Módulos http_2xx, http_health_up, tls_expiry
│   └── grafana/
│       ├── grafana.ini                # OIDC Keycloak, role mapping ADMIN, security headers
│       └── provisioning/
│           ├── datasources/
│           │   └── datasources.yaml   # Prometheus, Loki, Tempo, Pyroscope já correlacionados!
│           ├── dashboards/
│           │   ├── dashboards.yaml
│           │   └── json/
│           │       ├── 01-executive-slo.json
│           │       ├── 02-atelie-core-red-jvm.json
│           │       ├── 03-orders-pix-financial.json
│           │       ├── 04-outbox-rabbitmq-jobs.json
│           │       ├── 05-external-integrations.json
│           │       ├── 06-infra-postgres-redis-minio-kc.json
│           │       ├── 07-frontend-rum-web-vitals.json
│           │       ├── 08-load-test-k6.json        # Teste de carga (PI §5): latência, vazão, erro, fila, drenagem, 1 vs N
│           │       └── 09-heavy-worker.json        # Microsserviço pesado: jobs, duração, queue_wait, DLQ, réplicas
│           └── alerting/
│               ├── alert-rules.yaml   # Regras P1/P2/P3 pré-provisionadas
│               └── contact-points.yaml.example  # Templates agnósticos (E-mail / Discord / Slack / Telegram)
├── load-tests/                        # (ou no repositório da aplicação) scripts k6 versionados
│   ├── heavy-processing.js            # Cenário obrigatório: dispara processamento assíncrono sustentado
│   ├── ACCEPTANCE.md                  # Critério de aceitação definido ANTES da execução
│   └── README.md                      # Como rodar 1 instância vs N (docker compose --scale)
└── scripts/
    ├── run-load-test.sh               # Executa k6 com -o experimental-prometheus-rw e testid
    ├── smoke-test.sh                  # Envia span/log/métrica sintéticos e valida a stack end-to-end
    └── backup-configs.sh
```

---

## 4. Projeto dos 7 Pilares de Observabilidade

### 4.1 Pilar 1 — Métricas de Aplicação e Infraestrutura

1. **Aplicação (`atelie-core` via Spring Boot Actuator + Micrometer OTLP):**
   - **HTTP RED:** taxa de requisições, taxa de erros (`4xx`/`5xx`), latência (`p50`, `p95`, `p99`) por `http.route` (template de rota, nunca URL com UUID!) e `http.request.method`.
   - **JVM & Runtime (Java 21):** heap/non-heap, pausas GC (G1GC/ZGC), threads, CPU do processo, file descriptors.
   - **Banco & Pool (HikariCP / JPA):** conexões ativas/ociosas/pendentes, tempo de aquisição de conexão (`hikaricp_connections_acquire_seconds`), timeouts de pool.
   - **Cache Local (Caffeine no `AccountCompletionInterceptor`):** habilitar `.recordStats()` e registrar no `MeterRegistry` para observar hit ratio, miss rate e evictions (fundamental para detectar sobrecarga no Postgres em rotas autenticadas).
   - **Spring Modulith Observability:** adicionar `spring-modulith-starter-observability` para medir automaticamente latência e volume de chamadas entre os módulos (`orders -> product`, `orders -> accounts`, `orders -> store`, `store -> accounts`, `product -> storage`).
2. **Infraestrutura Compartilhada:**
   - **PostgreSQL (`postgres_exporter`):** conexões por banco (`atelie` e `keycloak-db`), locks/deadlocks, cache hit ratio, dead tuples/autovacuum, tamanho de tabelas, `pg_stat_statements` (top queries lentas).
   - **Redis (`redis_exporter`):** uso de memória, `aof_last_bgrewrite_status` / `aof_last_write_status` (**crítico** pois carrinhos não têm TTL), total de chaves `cart:*`, latência de comandos, conexões recusadas.
   - **RabbitMQ (`rabbitmq_prometheus` na porta `15692`):** profundidade de filas (`orders.payment.delay`, `orders.payment.expiration`, `orders.payment.dead`, fila do serviço de logs), mensagens `unacked`, taxa de publish/ack/nack/unroutable no exchange `logs.events`, número de consumidores ativos.
   - **Keycloak 26.2 (`KC_METRICS_ENABLED=true` na porta `9000`):** logins bem-sucedidos/falhos, emissões de token, falhas de SMTP/verificação de e-mail, pool JDBC do `keycloak-db`, JVM.
   - **MinIO (`/minio/v2/metrics/cluster` e `/bucket`):** espaço livre em disco, latência e erros de `PutObject`/`GetObject`/`RemoveObject` no bucket `atelie-media`.
   - **Host & Containers (`cAdvisor` + `node_exporter`):** CPU, RAM, disco, I/O, reinícios e OOMKills de containers.

### 4.2 Pilar 2 — Métricas de Negócio e Domínio (`atelie.*`)

Todas as métricas customizadas devem seguir **baixa cardinalidade** (proibido colocar `user_id`, `checkout_id`, `order_id`, `cpf` ou `product_id` como labels!).

| Domínio | Nome da Métrica | Tipo | Labels Permitidas | Por que importa |
|---|---|---|---|---|
| **Checkout & Pedidos** | `atelie.checkout.created` | Counter | `outcome` (`created`, `idempotent_replay`, `rejected`, `creation_unknown`) | Mede conversão real e incidentes de estado incerto |
| **Checkout & Pedidos** | `atelie.checkout.cancelled` | Counter | `reason` (`user_request`, `expired`, `payment_failed`) | Detecta abandono ou falhas no funil |
| **Pagamentos PIX** | `atelie.payment.transition` | Counter | `from_status`, `to_status` | Rastreia máquina de estados (`CREATING` -> `PENDING` -> `PAID`/`EXPIRED`/`FAILED`) |
| **Pagamentos PIX** | `atelie.payment.amount.cents` | DistributionSummary | `status` (`paid`, `expired`) | Monitora volume financeiro processado sem expor dados sensíveis |
| **Pagamentos PIX** | `atelie.payment.settlement.duration` | Timer | `source` (`webhook`, `reconciliation_job`, `expiration_consumer`) | Mede tempo entre criação do PIX e liquidação efetiva |
| **Webhooks** | `atelie.webhook.received` | Counter | `provider` (`abacatepay`), `kind` (`payment`, `withdrawal`), `outcome` (`accepted`, `duplicate`, `auth_failed`, `invalid_payload`, `amount_mismatch`, `pending_payment`) | Detecta ataques/erros de assinatura HMAC, divergência financeira ou webhooks duplicados |
| **Reconciliação (Quartz)** | `atelie.job.execution` | Timer + Counter | `job` (`payment_reconciliation`, `subaccount_reconciliation`, `withdrawal_event_recovery`), `outcome` (`success`, `error`) | Visibilidade real dos 3 jobs Quartz (`RAMJobStore`) |
| **Reconciliação (Quartz)** | `atelie.job.items.recovered` | Counter | `job` | Mede quantos itens o mecanismo de fallback precisou corrigir (sinal precoce de falha em webhooks!) |
| **Subcontas & Saques** | `atelie.withdrawal.requested` | Counter | `outcome` (`accepted`, `rejected`, `gateway_error`) | Saúde do fluxo financeiro dos artesãos |
| **Subcontas & Saques** | `atelie.subaccount.provisioning` | Counter | `outcome` (`created`, `reconciled`, `failed`) | Garante onboarding financeiro de novas lojas |
| **Outbox** | `atelie.outbox.backlog` | Gauge (via query/scheduler) | `event_type`, `status` (`PENDING`, `PROCESSING`, `DEAD`) | **Crítico:** alerta imediato se eventos travarem ou morrerem em `DEAD` |
| **Outbox** | `atelie.outbox.oldest_pending.age.seconds` | Gauge | `event_type` | Detecta atraso na entrega para RabbitMQ/Keycloak/MinIO |
| **Outbox** | `atelie.outbox.processed` | Counter + Timer | `event_type`, `outcome` (`success`, `retry`, `dead`) | Taxa e duração de despacho da Outbox |
| **Carrinho & Estoque** | `atelie.cart.watch.retries` | Counter | `outcome` (`recovered`, `conflict_exhausted`) | Monitora contenção concorrente no `WATCH/MULTI/EXEC` do Redis |
| **Carrinho & Estoque** | `atelie.stock.reservation` | Counter | `action` (`reserved`, `confirmed`, `released`, `insufficient`) | Detecta ruptura de estoque ou vazamento de reservas |
| **Integrações Externas** | `atelie.external.call` | Timer + Counter | `provider` (`abacatepay`, `melhorenvio`, `keycloak_admin`, `viacep`, `minio`), `operation`, `outcome` (`ok`, `client_error`, `server_error`, `timeout`) | Isola rapidamente se a lentidão/falha é nossa ou de terceiros |
| **Auditoria** | `atelie.audit.cleanup.purged` | Counter | — | Confirma saúde do expurgo de `AUDIT_LOG_REGISTER` entregues |

### 4.3 Pilar 3 — Logs Estruturados Centralizados (JSON + MDC + Correlação)

- **Formato:** JSON em uma linha por evento (via Structured Logging nativo do Spring Boot 4 / ECS ou Logstash format) enviado via **OTLP Logs** diretamente para o OTel Collector (e mantido em `stdout` em JSON para diagnóstico de emergência via `docker logs`).
- **Campos obrigatórios em todo log (MDC automático + Resource Attributes):**
  - `timestamp` (ISO-8601 UTC), `level`, `logger`, `message`
  - `service.name` (`atelie-core`), `deployment.environment` (`dev`/`prod`), `service.version`
  - `trace_id`, `span_id`, `trace_flags` (injetados automaticamente pelo Micrometer Tracing / OTel)
  - `http.method`, `http.route`, `http.status_code` (em contexto web)
  - `actor_id` (UUID `sub` do JWT ou `system` — **nunca** e-mail ou CPF!)
  - `module` (ex.: `orders`, `accounts`, `outbox`, `cart`) e `event_id` / `job_name` em execuções assíncronas
- **Correções pontuais de logging planejadas no `atelie-core`:**
  - Adicionar logging estruturado em `PaymentExpirationConsumer` antes de enviar para DLQ (`basicNack`), em `PaymentWebhookIngestionImpl` e `WithdrawalWebhookIngestionImpl` (falhas de verificação HMAC/secret, divergência de valor, eventos pendentes), nos 3 Quartz Jobs e no `MinioObjectStorage`.
  - Expor o `trace_id` no header HTTP de resposta `X-Trace-Id` (e opcionalmente no `ApiError`, respeitando compatibilidade retroativa com o front-end).

### 4.4 Pilar 4 — Distributed Tracing Ponta-a-Ponta

- **Padrão de Propagação:** **W3C Trace Context** (`traceparent`, `tracestate`) + **W3C Baggage** (`baggage`).
- **Fluxos críticos rastreados de ponta a ponta:**
  1. **Jornada de Checkout PIX:** `atelie-web` (Faro/OTel Web) -> Proxy Reverso -> `CheckoutApiController` -> `AccountCompletionInterceptor` (Caffeine/Postgres) -> `CheckoutDraftService` (Postgres + `ProductOrdersAdapter` reserva estoque) -> `AbacatePayPaymentGateway` (HTTP externo) -> `RabbitPaymentExpirationPublisher` (`orders.payment.delay`) -> `PaymentExpirationConsumer` (`orders.payment.expiration`) -> `PaymentSettlementService`.
  2. **Jornada de Webhook de Pagamento:** `AbacatePayWebhookController` -> validação HMAC -> persistência `orders.webhook_events` -> `PaymentSettlementService.reconcile` -> `AbacatePayPaymentGateway.get` -> atualização de pedido/estoque.
  3. **Jornada Assíncrona via Transactional Outbox:**
     - **Ação na API** (ex.: `POST /api/stores` ou atualização de conta) grava `traceparent` e `tracestate` junto ao registro da Outbox (preferencialmente em coluna dedicada nullable `trace_context VARCHAR(512)` em `integration.outbox_event`, preservando o JSON `payload` 100% intacto e compatível com contratos existentes!).
     - **`OutboxEventProcessor`** lê `trace_context` e cria um span filho (ou `Span Link` conforme convenção OTel Messaging) para cada handler:
       - `StoreCreatedHandler` -> `KeycloakAdminClient.grantArtisanRole`
       - `StorageObjectDeletionHandler` -> `MinioObjectStorage.delete`
       - `AuditLogPublishHandler` -> injeta `traceparent`/`tracestate` nos **headers AMQP** da mensagem publicada em `logs.events` (sem alterar o JSON de `AuditLogPayload`!) -> `atelie-logs` continua o trace ao consumir a mensagem!
- **Tail-Based Sampling no OTel Collector (Produção):**
  - **100% retidos:** todos os traces com erro (`status.code == ERROR` ou HTTP `>= 500`), todos os traces lentos (`latência > 1.5s`), e **100%** dos traces de fluxos financeiros/críticos (`/api/orders/checkouts/**`, `/api/orders/webhooks/**`, `/api/accounts/webhooks/**`, `/api/accounts/stores/*/withdrawals`, jobs Quartz e consumo RabbitMQ).
  - **10%–20% amostrados:** leituras de vitrine pública de alto volume (`GET /api/products/**`, `GET /api/stores/**`, `GET /api/home/**`).
  - Em `dev`: **100%** dos traces retidos.

### 4.5 Pilar 5 — Health Checks, Probes e Monitoramento Sintético

1. **Actuator isolado em porta de gestão dedicada (`management.server.port=8081`):**
   - Impede exposição pública de `/actuator/**` na porta `8080` e evita interferência de autenticação JWT/CORS.
   - Probes habilitadas:
     - `/actuator/health/liveness` (`livenessState`)
     - `/actuator/health/readiness` (`readinessState` + `db` + `redis` + `rabbit` + custom `HealthIndicator` para **MinIO** e **Keycloak JWKS**, marcados com cuidado para que uma queda transitória do ViaCEP/Melhor Envio **não** derrube o container no readiness — dependências terceiras entram em um grupo separado `/actuator/health/dependencies`!).
2. **Monitoramento Sintético via Prometheus Blackbox Exporter:**
   - Probes periódicos (30s–60s):
     - `atelie-core`: `GET http://atelie-core:8081/actuator/health/readiness` e `GET /api/stores/categories` (vitrine pública real)
     - `keycloak`: `GET /realms/atelie/.well-known/openid-configuration` e `/health/ready`
     - `minio`: `GET /minio/health/live`
     - **Borda HTTPS (prod):** verificação de TLS e vencimento de certificado (alerta < 14 dias) no domínio da API, do Keycloak e do `atelie-web`.
     - **Webhooks:** probe sintético de alcançabilidade HTTP/TLS da borda (sem payloads reais), combinado com alerta de silêncio/erro nas métricas `atelie.webhook.received`.

### 4.6 Pilar 6 — Continuous Profiling (Grafana Pyroscope)

- **Como funciona no `atelie-core` (Java 21):**
  - Acoplar o **Pyroscope Java Agent** (`pyroscope.jar` via `-javaagent`, baseado em `async-profiler`, overhead típico `< 1%–2%` de CPU) apontando para `http://pyroscope:4040`.
  - Habilitar a integração **OTel Span Profiles** (`otel-profiling-java`): cada span do OpenTelemetry recebe referência ao perfil contínuo correspondente.
- **Valor prático imediato:**
  - Ao detectar um pico de latência no `POST /api/orders/checkouts` ou no `GET /api/products/search` no Grafana Tempo, basta clicar em **"View Profile"** no span para abrir o flamegraph exato de CPU/alocações/locks do Pyroscope naquele milissegundo.
  - Em `dev`, o profiling pode ser ligado sob demanda (via variável de ambiente `PROFILING_ENABLED=true`) para economizar RAM local.

### 4.7 Pilar 7 — SLOs, SLIs e Error Budgets

Definidos como **Recording Rules** no Prometheus e exibidos no dashboard executivo `01-executive-slo.json` com alertas de **Multi-Window Burn Rate** (estilo Google SRE):

| Jornada Crítica | SLI (Indicador) | SLO Alvo (30 dias) | Error Budget (30d) |
|---|---|---|---|
| **API Vitrine & Catálogo** (`GET /api/products/**`, `/api/stores/**`) | % requisições sem `5xx` + latência `p95 < 400ms` | `99.9%` disponibilidade | ~43 min |
| **Checkout & Criação PIX** (`POST /api/orders/checkouts`) | % criações sem `5xx` nem `CREATION_UNKNOWN` não reconciliado + `p95 < 2.0s` | `99.5%` sucesso | ~3h 36min |
| **Ingestão de Webhooks Financeiros** (Pagamentos & Saques) | % webhooks válidos processados sem `5xx` em `< 2s` | `99.9%` disponibilidade | ~43 min |
| **Entrega da Transactional Outbox** (`STORE_CREATED`, `STORAGE_OBJECT_DELETION_REQUESTED`, `AUDIT_LOG_REGISTER`) | % eventos entregues em `< 60s` e `0` eventos em `DEAD` | `99.9%` entrega no prazo | ~43 min |
| **Carrinho (Redis)** (`/api/carts/**`) | % operações sem `5xx` e sem exaustão de retry `WATCH` + `p95 < 200ms` | `99.9%` disponibilidade | ~43 min |

### 4.7 Observabilidade do Teste de Carga (k6) — Requisito do Projeto Integrador (§5)

O Projeto Integrador exige **comprovar por medição** que o microsserviço de processamento pesado melhora ao escalar horizontalmente (1 instância vs N instâncias). A stack de observabilidade é a fonte de evidência dessa comprovação.

**Ferramenta:** **k6** (script versionado em `load-tests/` do repositório da aplicação). Execução em contêiner, na rede `atelie-observability-net`, enviando métricas ao Prometheus via **remote write** (`K6_PROMETHEUS_RW_SERVER_URL=http://prometheus:9090/api/v1/write`, `K6_PROMETHEUS_RW_TREND_STATS=p(95),p(99),avg,max`, `k6 run -o experimental-prometheus-rw`). Requer `--web.enable-remote-write-receiver` no Prometheus.

**Mapeamento Métrica exigida pelo PI -> Fonte na stack:**

| Métrica exigida (PI §5.2) | Fonte | Consulta / Série |
|---|---|---|
| Tempo de resposta da API (média e p95) | k6 (visão do cliente) + `http.server.request.duration` (visão do servidor) | `k6_http_req_duration_p95`, `histogram_quantile(0.95, ...)` |
| Vazão (req/s) | k6 | `rate(k6_http_reqs_total[30s])` |
| Taxa de erro | k6 + RED do `atelie-core` | `k6_http_req_failed_rate`, `5xx / total` |
| Profundidade da fila ao longo do tempo | `rabbitmq_prometheus` | `rabbitmq_queue_messages_ready{queue="<fila-do-worker>"}` e `rabbitmq_queue_messages_unacked` |
| **Tempo de drenagem da fila** | Recording rule + anotação do Grafana | Ver abaixo |
| CPU e memória dos contêineres | `cAdvisor` | `rate(container_cpu_usage_seconds_total{name=~"atelie-worker.*"}[1m])`, `container_memory_working_set_bytes` |
| Comparação 1 vs N instâncias | Label `service.instance.id` + `scale` anotado na execução | Painéis lado a lado por execução (`testid`) |

**Tempo de drenagem da fila (definição operacional):** tempo decorrido entre o fim da carga (`k6_vus == 0`) e o instante em que `rabbitmq_queue_messages_ready + rabbitmq_queue_messages_unacked == 0` na fila do worker. Implementação:
- Recording rule `atelie:queue:drained` = `(rabbitmq_queue_messages_ready{queue="<fila>"} + rabbitmq_queue_messages_unacked{queue="<fila>"}) == bool 0`.
- Métrica de negócio `atelie.worker.queue.drain.seconds` (Gauge) opcional emitida pelo worker, ou cálculo manual no relatório a partir do painel (timestamp de fim da carga -> timestamp em que a fila zera).
- O script k6 deve emitir um **marcador de fim de teste** (`handleSummary` + anotação Grafana via API) para delimitar visualmente o início da drenagem.

**Rastreabilidade de execuções:** toda execução usa a tag `testid=<cenario>-<N>inst-<data>` (ex.: `heavy-report-1inst-2026-12-05`), propagada como label **de baixa cardinalidade e domínio fechado** nas métricas do k6 (nunca em métricas de negócio da aplicação). Isso permite comparar os dois cenários obrigatórios no mesmo dashboard.

**Dashboard dedicado `08-load-test-k6.json`:** painéis de (1) latência média/p95 da API, (2) vazão (req/s), (3) taxa de erro, (4) VUs ativos, (5) profundidade da fila ready/unacked, (6) mensagens publicadas vs consumidas por segundo, (7) CPU/memória por instância do worker, (8) tempo de drenagem (stat), (9) comparação `1inst` vs `Ninst` (variável de dashboard `testid`), (10) anotações de início/fim de carga e de escala (`docker compose up --scale atelie-worker=N`).

**Critério de aceitação (definido antes dos testes, PI §5.3):** documentado em `load-tests/ACCEPTANCE.md`, por exemplo: `p95 da API < 500 ms`, `taxa de erro < 1%`, e `tempo de drenagem com N instâncias <= 60% do tempo com 1 instância`. Os valores devem ser fixados antes da primeira execução oficial.

**Identificação do gargalo:** o dashboard `08` deve permitir distinguir rapidamente entre gargalo no worker (CPU saturada, fila crescendo), no broker (publicação lenta, `unacked` alto), no banco (`hikaricp` pendentes, locks) ou na API (latência alta com fila vazia). Painéis `04` e `06` complementam a análise.

### 4.8 Microsserviço de Processamento Pesado (`atelie-worker`) — Requisito do Projeto Integrador (§4.1)

O Projeto Integrador exige ao menos um microsserviço de alto custo de processamento (relatório pesado, imagem, vídeo, lote, exportação) comunicando-se por mensageria e escalável de forma independente. Do ponto de vista de observabilidade, ele é tratado como **cidadão de primeira classe**, seguindo o contrato de [observability-agent-spec.md](./observability-agent-spec.md).

| Item | Definição |
|---|---|
| `service.name` | `atelie-worker` (substituir por `atelie-<dominio>` se o worker tiver domínio específico, ex.: `atelie-reports`) |
| Instâncias | Várias réplicas; **`service.instance.id` é obrigatório** (hostname do container) para distinguir réplicas nos dashboards e no teste de carga |
| Fila de entrada | `<dominio>.<fluxo>.request` (durável) com DLQ `<dominio>.<fluxo>.dead` e, opcionalmente, fila de resultado `<dominio>.<fluxo>.result` |
| Propagação de trace | `traceparent`/`tracestate` nos headers AMQP: `atelie-core` (publica) -> `atelie-worker` (consome, span `CONSUMER`) -> persistência do resultado / MinIO |
| Idempotência | Consumidor idempotente; duplicatas contabilizadas em `outcome=duplicate` |

**Métricas obrigatórias do worker (baixa cardinalidade):**

| Nome | Tipo | Labels Permitidas | Por que importa |
|---|---|---|---|
| `atelie.worker.job.received` | Counter | `job_type`, `outcome` (`accepted`, `duplicate`, `invalid`) | Taxa de admissão no consumidor |
| `atelie.worker.job.duration` | Timer (histograma) | `job_type`, `outcome` (`ok`, `error`, `timeout`) | Custo real de processamento por tipo de tarefa |
| `atelie.worker.job.processed` | Counter | `job_type`, `outcome` (`ok`, `retry`, `dead`) | Vazão e taxa de falha do worker |
| `atelie.worker.job.queue_wait.duration` | Timer | `job_type` | Tempo entre publicação e início do processamento (latência de fila) |
| `atelie.worker.inflight` | Gauge | `job_type` | Concorrência efetiva por instância |
| `atelie.worker.result.size.bytes` | DistributionSummary | `job_type` | Tamanho de saída (relatórios/exportações) |

**Dashboard `09-heavy-worker.json`:** taxa de jobs recebidos/processados/falhos, p50/p95/p99 de `job.duration`, `queue_wait`, inflight por instância, DLQ (`<fila>.dead`), reprocessamentos e saturação de CPU/memória por réplica.

**Alertas (P2):** `queue_wait p95 > limiar` por 10 min; DLQ do worker com mensagens `> 0`; worker sem consumidores ativos (`rabbitmq_queue_consumers == 0`) por 2 min.

### 4.9 Exposição de Métricas via Actuator/Prometheus (scrape pull complementar)

O Projeto Integrador cita explicitamente **Actuator + Micrometer + Prometheus + Grafana** e exige "métricas expostas". Além do envio via OTLP (push), **todo serviço JVM DEVE expor também `/actuator/prometheus`** na **porta de gestão interna (`:8081`)**, nunca na porta pública:

- Dependência: `io.micrometer:micrometer-registry-prometheus`.
- Propriedades: `management.endpoints.web.exposure.include=health,info,prometheus` e `management.endpoint.prometheus.access=read-only` (ou equivalente do Spring Boot 4.1.1) com `management.server.port=${MANAGEMENT_PORT:8081}`.
- Prometheus adiciona um job de scrape (`job_name: atelie-core`, `metrics_path: /actuator/prometheus`, `targets: ['atelie-core:8081']`; idem `atelie-worker` por service discovery DNS para enxergar todas as réplicas, `dns_sd_configs` sobre `tasks.atelie-worker`/nome do serviço no Compose).
- Evitar contagem duplicada: usar **um único caminho por métrica** por serviço. Padrão adotado: métricas de **runtime/HTTP/negócio via scrape** em serviços JVM; **traces e logs via OTLP**. O Collector não deve reexportar as mesmas séries se o Prometheus já faz scrape (ou usar `OTEL_METRICS_EXPORTER=none` no serviço quando o scrape estiver ativo).

---

## 5. Relação com o Serviço de Auditoria (`logs.events`)

Conforme definido, **`atelie-observability` e o serviço de auditoria (`atelie-logs`) coexistem com responsabilidades estritamente separadas**:

| Aspecto | Serviço de Auditoria (`atelie-logs`) | Microserviço de Observabilidade (`atelie-observability`) |
|---|---|---|
| **Natureza dos dados** | Trilha imutável de **negócio/compliance** ("quem alterou qual registro, de X para Y, e por quê") | **Telemetria técnica e operacional** (métricas, logs técnicos, traces, profiles, saúde, SLOs) |
| **Transporte** | RabbitMQ exchange `logs.events`, RK `logs.register`, contrato `AuditLogPayload` (`snake_case`) | OTLP (`gRPC :4317` / `HTTP :4318`), Pyroscope (`:4040`), Faro RUM e Prometheus Scrape |
| **Persistência / Retenção** | Banco próprio de auditoria (longo prazo / legal) | Loki/Tempo/Pyroscope (15–30d) + Prometheus (90d) |
| **Como se conectam** | O `atelie-logs` **envia sua própria telemetria** (métricas, logs técnicos e traces) para o OTel Collector do `atelie-observability` | O `atelie-observability` **monitora a saúde do pipeline de auditoria**: fila de `AUDIT_LOG_REGISTER` na Outbox do `atelie-core`, taxa de publish/unroutable no exchange `logs.events`, profundidade e consumidores ativos da fila do `atelie-logs` no RabbitMQ, e o trace contínuo via header AMQP `traceparent` |

> **Observação importante:** Quando o serviço `atelie-logs` estiver corrigido e `AUDIT_PUBLISH_ENABLED=true` for ativado no `atelie-core`, o dashboard `04-outbox-rabbitmq-jobs.json` mostrará imediatamente o escoamento do backlog represado na Outbox, o throughput de consumo do `atelie-logs` e o funcionamento do `AuditCleanupScheduler`.

---

## 6. Segurança, Autenticação Keycloak OIDC, LGPD e Retenção

### 6.1 Autenticação e Controle de Acesso (Keycloak OIDC)

- **Client dedicado no Keycloak (realm `atelie`):** criar o client confidencial `atelie-observability` (em `realm-atelie-dev.json` e `realm-atelie-prod.json`) com redirect URI apontando para `https://<GRAFANA_HOST>/login/generic_oauth`.
- **Mapeamento de papéis no Grafana (`grafana.ini`):**
  - `role_attribute_path`: permite acesso **exclusivo** a usuários com a role `ADMIN` do realm `atelie` (`contains(realm_access.roles[*], 'ADMIN') && 'Admin' || ''`, com `role_attribute_strict = true`).
  - Desabilitar cadastro público (`allow_sign_up = false`) e login anônimo (`auth.anonymous.enabled = false`).
- **Isolamento de rede:**
  - Portas de ingestão (`4317`, `4318`, `4040`, `9090`, `3100`, `3200`, `8081` do Actuator) **nunca** são expostas publicamente na internet — ficam apenas na rede interna Docker `atelie-observability-net` (ou loopback `127.0.0.1` em dev).
  - Apenas duas rotas saem pelo proxy reverso HTTPS em produção:
    1. `https://obs.<dominio>` -> Grafana (`:3000`), protegido por Keycloak OIDC (`ADMIN`).
    2. `https://rum.<dominio>/collect` -> Grafana Alloy Faro Receiver (`:12347`), com CORS restrito exclusivamente a `ATELIE_WEB_ORIGIN`, rate-limiting no proxy reverso e validação de `app_key`.

### 6.2 Privacidade e Mascaramento LGPD (Defesa em Profundidade)

| Camada | Dados Protegidos | Ação Obrigatória |
|---|---|---|
| **Camada 1 — Aplicação (`atelie-core` e demais serviços)** | CPF, e-mail, telefone, chave PIX, tokens JWT (`Authorization`), `X-Webhook-Secret`, `X-Webhook-Signature`, payloads brutos de pagamento/webhook | Nunca logar bodies brutos de request/webhook nem headers sensíveis; usar `actor_id` (UUID do Keycloak) em vez de e-mail/CPF; manter `CpfMask` na auditoria; nunca colocar PII em labels de métricas ou atributos de spans |
| **Camada 2 — OTel Collector (`transform` / `redaction` processor)** | Regex de CPF (`\d{3}\.?\d{3}\.?\d{3}-?\d{2}`), e-mails, `Bearer <token>`, `Authorization`, `Cookie`, `X-Webhook-Secret`, `X-Webhook-Signature`, chaves de API (`ABACATEPAY_*`, `MELHORENVIO_*`) | Mascaramento/remoção automática em atributos de spans, bodies de logs e headers HTTP antes de gravar em Loki ou Tempo |
| **Camada 3 — Frontend RUM (`atelie-web` / Faro)** | Inputs de formulário (CPF, senha, endereço, chave PIX), query strings com tokens | `beforeSend` no Faro SDK mascarando textos/atributos sensíveis e bloqueando captura de valores de inputs |

### 6.3 Política de Retenção Balanceada

| Sinal | Backend | Retenção (Prod) | Retenção (Dev) | Armazenamento |
|---|---|---|---|---|
| **Métricas** | Prometheus | **90 dias** (ou limite de disco ex.: `10GB`) | 7 dias | Volume Docker `prometheus-data` |
| **Logs Técnicos** | Loki | **30 dias** (mín. 15 dias configurável via env) | 3 dias | Volume Docker `loki-data` (TSDB + chunks compactados) |
| **Traces** | Tempo | **15–30 dias** (com Tail Sampling em prod) | 3 dias | Volume Docker `tempo-data` |
| **Profiles** | Pyroscope | **14–30 dias** | 3 dias | Volume Docker `pyroscope-data` |

### 6.4 Estratégia de Alerting (Grafana Unified Alerting)

Como os canais de notificação ainda estão em aberto, o `atelie-observability` será provisionado com **regras de alerta prontas** e um arquivo `contact-points.yaml.example` agnóstico pronto para ativar **E-mail (SMTP / Mailpit)**, **Discord**, **Slack** ou **Telegram** apenas configurando variáveis no `.env`:

- **Alertas P1 (Críticos — ação imediata):**
  - `atelie-core` indisponível (`up == 0` ou Blackbox failing por `> 1m`)
  - Taxa de erro `5xx > 5%` por `2m` em `/api/orders/checkouts/**` ou webhooks
  - Qualquer mensagem entrando na DLQ `orders.payment.dead` (`> 0`)
  - Eventos da Outbox em estado `DEAD` (`> 0`) ou backlog `PENDING` mais antigo que `5m`
  - Redis com falha de escrita AOF (`redis_aof_last_write_status == 0`) ou memória `> 85%`
  - Divergência de valor financeiro em webhook (`atelie.webhook.received{outcome="amount_mismatch"} > 0`)
  - Burn rate rápido de SLO (>14.4x em janela de 1h)
- **Alertas P2 (Atenção — degradação):**
  - Latência `p95 > 2s` no checkout ou `p95 > 500ms` na vitrine por `5m`
  - Pool HikariCP com saturação `> 85%` ou conexões aguardando (`pending > 0`) por `3m`
  - Falhas recorrentes em integrações externas (AbacatePay, Melhor Envio, Keycloak Admin, MinIO `> 10%` por `5m`)
  - Fila do serviço de logs (`logs.events`) sem consumidores ativos quando `AUDIT_PUBLISH_ENABLED=true` ou crescendo continuamente
  - Qualquer job Quartz (`payment_reconciliation`, `subaccount_reconciliation`, `withdrawal_event_recovery`) sem execução bem-sucedida há `> 5m`
  - Certificado TLS expirando em `< 14 dias`
- **Alertas P3 (Preventivos):**
  - Disco do host/PostgreSQL/MinIO `> 80%`
  - Hit ratio do cache Caffeine (`AccountCompletionInterceptor`) abaixo de `70%`
  - Aumento anormal de retries `WATCH/MULTI/EXEC` no carrinho Redis

---

## 7. Infraestrutura, Deploy Docker Compose (Dev vs Prod) e Orçamento de Recursos

### 7.1 Rede Compartilhada Entre Composições

O `atelie-observability` deve criar (ou aderir a) uma rede Docker externa nomeada **`atelie-observability-net`**:
- Em `atelie-observability/compose.yaml`: declara a rede `atelie-observability-net`.
- Nos repositórios dos serviços (`Atelie-Digital`, `atelie-logs`, futuros serviços): conecta cada container à rede externa `atelie-observability-net` (e aponta `OTEL_EXPORTER_OTLP_ENDPOINT=http://otel-collector:4317`).
- Quando `atelie-core` roda fora do Docker em desenvolvimento (IDE / `./mvnw spring-boot:run`), conecta via `http://localhost:4317` (portas expostas apenas em `127.0.0.1` no perfil `dev`).

### 7.2 Orçamento de Recursos (Perfis `dev` vs `prod` em VPS)

| Container | Memória Limit (`dev` leve) | Memória Limit (`prod` VPS) | CPU Limit (`prod`) | Notas |
|---|---|---|---|---|
| `otel-collector` | 256 MB | 512 MB | 1.0 | `memory_limiter` configurado em 80% do limite |
| `prometheus` | 384 MB | 1024 MB | 1.0 | Retenção controlada por tempo + `--storage.tsdb.retention.size` |
| `loki` | 256 MB | 768 MB | 1.0 | Modo single-binary (`-target=all`), TSDB v13 |
| `tempo` | 256 MB | 768 MB | 1.0 | Modo single-binary, `metrics_generator` ligado |
| `pyroscope` | 256 MB (opcional via profile `profiling`) | 512 MB | 0.5 | Pode ser ativado com `--profile profiling` em dev |
| `grafana` | 256 MB | 512 MB | 0.5 | Provisionamento 100% declarativo em arquivos |
| `alloy` | 192 MB | 384 MB | 0.5 | Receptor Faro RUM + logs de infra |
| `blackbox-exporter` + exporters (`postgres`, `redis`, `cadvisor`, `node`) | ~256 MB total | ~384 MB total | 0.5 total | Footprint mínimo |
| **Total Estimado** | **~1.6 GB – 2.1 GB RAM** | **~4.5 GB – 5.0 GB RAM** | **~4–5 vCPU burst** | Recomendado VPS dedicada ou 8GB+ compartilhada com margem |

> **Dica de DX em `dev`:** Usar **Docker Compose Profiles** (`core`, `infra`, `profiling`, `rum`) para que o desenvolvedor possa subir apenas `otel-collector + prometheus + loki + tempo + grafana` (~1.3 GB RAM) no dia a dia, e ligar `profiling` / `infra` / `rum` sob demanda com `--profile full`.

### 7.3 Perfil Mínimo de Produção (`prod-lite`)

O Projeto Integrador exige ambiente publicado por URL, normalmente em free tier ou VPS pequena (Oracle Cloud Free Tier, Render, Railway, Fly.io etc.), onde ~4,5–5 GB de RAM só para observabilidade é inviável. Para isso existe o perfil **`prod-lite`** (`compose.prod-lite.yaml` ou `--profile lite`), que cobre **todos os requisitos obrigatórios do PI** (logs estruturados, health checks, métricas expostas, painel funcionando) com footprint reduzido:

| Container | Perfil `prod-lite` | Memória Limit | Observação |
|---|---|---|---|
| `prometheus` | **Sim** | 384 MB | Retenção 7–15d, scrape de `atelie-core`, `atelie-worker`, RabbitMQ, cAdvisor |
| `grafana` | **Sim** | 256 MB | Dashboards `01`, `02`, `04`, `08`, `09` provisionados; auth básica ou OIDC |
| `loki` | **Sim** | 256 MB | Retenção 7d, apenas logs JSON dos serviços |
| `otel-collector` | **Sim** (opcional se logs via Alloy/Promtail) | 192 MB | Pode ser dispensado se logs forem enviados direto ao Loki |
| `cadvisor` | **Sim** | 128 MB | Necessário para CPU/memória por contêiner (PI §5.2) |
| `tempo` | Opcional (`--profile tracing`) | 256 MB | Ligar para a demonstração ao vivo se houver RAM |
| `pyroscope`, `alloy`/Faro, `blackbox`, `node_exporter` | **Desligados** | — | Fora do escopo mínimo do PI |
| **Total** | **~1.2 GB – 1.5 GB RAM** (sem Tempo) | | Cabe em VM ARM 6–24 GB da Oracle Free Tier ou VPS de 2–4 GB |

**Regras:** (1) o `docker compose up` local completo (perfil `full`) continua funcionando para avaliação offline (PI §6.4); (2) Grafana público somente com autenticação (nunca anônimo com permissão de edição); (3) portas de ingestão e Prometheus nunca expostas publicamente.

---

## 8. Plano de Integração Multi-Serviço

### 8.1 Integração no `atelie-core` (Java 21 / Spring Boot 4.1.1 / Spring Modulith 2.1.1)

1. **Dependências (`pom.xml`):**
   - `spring-boot-starter-actuator`
   - `spring-boot-starter-opentelemetry` (ou `micrometer-tracing-bridge-otel` + `opentelemetry-exporter-otlp` + `micrometer-registry-otlp` — validar artefato exato da BOM do Spring Boot `4.1.1`)
   - `spring-modulith-starter-observability` (tracing e métricas automáticas entre módulos Modulith)
   - Exportador de logs via OTLP (`opentelemetry-logback-appender-1.0` ou Structured Logging JSON nativo + Alloy)
2. **Correções estruturais necessárias no código para não perder telemetria:**
   - **Corrigir `OrdersCheckoutConfiguration` e `SubAccountConfiguration`:** substituir `RestClient.builder()` estático pela injeção de `RestClient.Builder` do Spring Boot (usando `builder.clone()` por gateway) — isso ativa automaticamente spans HTTP cliente, propagação de headers, métricas e os timeouts globais de `spring.http.clients`!
   - **Corrigir `PaymentExpirationRabbitConfiguration`:** construir o `RabbitTemplate` usando `RabbitTemplateConfigurer` (ou `setObservationEnabled(true)`) e habilitar `spring.rabbitmq.template.observation-enabled=true` e `spring.rabbitmq.listener.simple.observation-enabled=true`.
   - **Propagação na Transactional Outbox:** adicionar coluna nullable `trace_context VARCHAR(512)` em `integration.outbox_event` (nova migration Flyway `V20__add_outbox_trace_context.sql`), salvar `traceparent`/`tracestate` no `OutboxManagement.enqueue`, restaurar contexto/link no `OutboxEventProcessor` e injetar `traceparent`/`tracestate` nos headers AMQP em `AuditLogPublishHandler` (sem tocar no schema JSON de `AuditLogPayload`).
   - **CORS para Tracing do Frontend:** em `SecurityConfiguration`, adicionar `traceparent`, `tracestate`, `baggage` em `allowedHeaders` e `X-Trace-Id` em `exposedHeaders`.
   - **Actuator isolado:** configurar `management.server.port=8081` com `/actuator/health/liveness`, `/actuator/health/readiness`, `/actuator/health/dependencies`, `/actuator/info` e **`/actuator/prometheus`** (scrape pull exigido pelo PI; ver [4.9](#49-exposição-de-métricas-via-actuatorprometheus-scrape-pull-complementar)).
   - **Caffeine Stats:** ativar `.recordStats()` em `AccountCompletionInterceptor` e registrar no `MeterRegistry`.
   - **Métricas de negócio `atelie.*`:** criar classe/facade dedicada por domínio (ou módulo `observability` interno enxuto no Spring Modulith) encapsulando `MeterRegistry` e `ObservationRegistry` sem acoplar regras de domínio a bibliotecas externas.
   - **Logs + `X-Trace-Id`:** filtro servlet que adiciona `X-Trace-Id` na resposta HTTP e `actor_id` no MDC; adicionar logs estruturados nos pontos silenciosos (`PaymentExpirationConsumer`, webhooks e jobs Quartz).
   - **Profiling:** incluir `-javaagent:/opt/agents/pyroscope.jar` no Dockerfile/comando de execução com `PYROSCOPE_SERVER_ADDRESS=http://pyroscope:4040`.
   - **Garantia nos testes (`./mvnw verify`):** desabilitar exportação OTLP nos testes (`management.otlp.*.enabled=false` ou perfil `test`) para que nenhum teste unitário ou Testcontainers tente enviar dados a um collector externo.

### 8.2 Integração no `atelie-web` (Frontend SPA — RUM & Web Vitals)

- Instalar **Grafana Faro Web SDK** (`@grafana/faro-web-sdk` + `@grafana/faro-web-tracing`):
  - Coleta automática de **Core Web Vitals** (LCP, INP, CLS, FCP, TTFB), erros JS não tratados, rejeições de Promise, navegação de rotas e sessões.
  - Instrumentação de `fetch`/`XMLHttpRequest` com `propagateTraceHeaderCorsUrls` apontando para a URL da API `atelie-core`, injetando W3C `traceparent` em toda chamada autenticada/pública.
  - Hook `beforeSend` para remover CPF/senhas/tokens de breadcrumbs e URLs.
  - Envio para o endpoint público do Grafana Alloy (`https://rum.<dominio>/collect`).

### 8.3 Integração no Serviço de Logs / Auditoria (`atelie-logs`)

- Instrumentar com OpenTelemetry SDK da stack em que `atelie-logs` estiver escrito (Node/Java/Go/Python), configurando `OTEL_SERVICE_NAME=atelie-logs` e `OTEL_EXPORTER_OTLP_ENDPOINT=http://otel-collector:4317`.
- Extrair o contexto W3C (`traceparent`/`tracestate`) dos **headers AMQP** ao consumir mensagens da fila vinculada a `logs.events` (`logs.register`), conectando o span de consumo diretamente ao span de publicação do `AuditLogPublishHandler` no `atelie-core`.
- Expor métricas de consumo (`atelie.audit.ingested`, `atelie.audit.rejected`, latência de escrita no banco de auditoria) e health checks.

### 8.4 Integração da Infraestrutura Compartilhada (`compose.yaml` e `compose.prod.yaml` do `Atelie-Digital`)

Quando a implementação ocorrer (não agora):
- Conectar os containers de infraestrutura à rede `atelie-observability-net`.
- Habilitar no **Keycloak**: `KC_METRICS_ENABLED=true` e `KC_HEALTH_ENABLED=true`.
- Habilitar no **RabbitMQ**: plugin `rabbitmq_prometheus` (porta `15692` interna).
- Habilitar no **PostgreSQL**: extensão `pg_stat_statements` e usuário somente-leitura (`pg_monitor`) para o `postgres_exporter` + permissão de leitura em `integration.outbox_event`, `orders.webhook_events` e `accounts.withdrawal_events` para métricas de backlog.
- Habilitar no **MinIO**: `MINIO_PROMETHEUS_AUTH_TYPE=public` (apenas na rede interna Docker, sem exposição pública) ou token JWT para scrape de `/minio/v2/metrics/cluster`.
- Adicionar `redis` e `rabbitmq` também ao `compose.prod.yaml` para paridade com produção.

### 8.5 Integração de Futuros Microserviços (Notificações, Chat, Recomendações, Gateway)

Qualquer novo serviço do ecossistema precisa seguir exatamente o contrato em [observability-agent-spec.md](./observability-agent-spec.md):
1. Conectar-se à rede `atelie-observability-net`.
2. Configurar as variáveis padrão `OTEL_SERVICE_NAME`, `OTEL_RESOURCE_ATTRIBUTES`, `OTEL_EXPORTER_OTLP_ENDPOINT=http://otel-collector:4317` e `PYROSCOPE_SERVER_ADDRESS=http://pyroscope:4040`.
3. Propagar W3C `traceparent`/`tracestate` em todas as chamadas HTTP e mensagens AMQP/filas.
4. Emitir logs em JSON com `trace_id`/`span_id` e sem PII.
5. Expor health checks (`/health/liveness` e `/health/readiness`) em porta interna para o Blackbox Exporter.

---

## 9. Roadmap de Implementação em Fases

| Fase | Entregas Principais | Critério de Pronto (DoD) |
|---|---|---|
| **Fase 0 — Fundação do Microserviço** | Criar repositório `atelie-observability` com Docker Compose (`dev`/`prod`), OTel Collector (com redação LGPD), Prometheus, Loki, Tempo, Grafana provisionado e `AGENT_INTEGRATION_SPEC.md` | `./scripts/smoke-test.sh` verde: span, log e métrica sintéticos visíveis e correlacionados no Grafana |
| **Fase 1 — Infraestrutura & Probes** | Plugar `postgres_exporter`, `redis_exporter`, `rabbitmq_prometheus`, Keycloak `/metrics`, MinIO `/metrics`, `cAdvisor`, `node_exporter` e `Blackbox Exporter` | Dashboard `06-infra-postgres-redis-minio-kc.json` populado com dados reais de todos os serviços de infra |
| **Fase 2 — Instrumentação Base do `atelie-core`** | Actuator na porta `8081`, Micrometer/OTel OTLP, Spring Modulith Observability, Logs JSON + MDC + `X-Trace-Id`, correção dos 4 `RestClient.builder()` e do `RabbitTemplate` manual, CORS `traceparent` | `./mvnw verify` 100% verde; requisição HTTP gera trace completo até Postgres/Redis/RabbitMQ/AbacatePay e correlaciona com logs no Loki |
| **Fase 3 — Outbox Tracing, Métricas de Negócio e Profiling** | Migration `V20` (`trace_context` na Outbox), propagação W3C no `OutboxEventProcessor` e `AuditLogPublishHandler`, métricas `atelie.*`, Caffeine stats, Pyroscope Java Agent com Span Profiles | Dashboards `03-orders-pix-financial.json` e `04-outbox-rabbitmq-jobs.json` completos; clique de span no Tempo abre flamegraph no Pyroscope |
| **Fase 4 — Frontend RUM, `atelie-logs` e Keycloak OIDC** | Grafana Alloy + Faro SDK no `atelie-web`, OTel no `atelie-logs` (consumindo `traceparent` AMQP), autenticação OIDC no Grafana com role `ADMIN` | Trace único atravessa `atelie-web` -> `atelie-core` -> Outbox -> RabbitMQ -> `atelie-logs`; acesso ao Grafana exige role `ADMIN` no Keycloak |
| **Fase 5 — SLOs, Alerting e Validação de Produção** | Recording rules de SLO/Error Budget, alertas P1/P2/P3, configuração dos Contact Points escolhidos, teste de carga/falha (simulação de DLQ, Outbox travada e erro 5xx) | Todos os alertas P1 disparam e resolvem conforme esperado; consumo de RAM dentro do orçamento da VPS |
| **Fase 6 — Requisitos do PI: Worker, Teste de Carga e `prod-lite`** | `atelie-worker` instrumentado (métricas `atelie.worker.*`, `traceparent` AMQP, `service.instance.id`), `/actuator/prometheus` e job de scrape, Prometheus com remote write receiver, scripts k6 + `ACCEPTANCE.md`, dashboards `08` e `09`, recording rule de fila drenada, perfil `prod-lite` publicado | Execução k6 com 1 e N instâncias visível lado a lado no dashboard `08`; tempo de drenagem medido; ambiente `prod-lite` acessível por URL |

---

## 10. Prompts Prontos para Execução

Os prompts abaixo foram escritos para serem colados diretamente em sessões futuras de um agente de IA, em duas etapas independentes e sequenciais.

### Prompt A — Criar o Microserviço `atelie-observability`

```markdown
Crie um novo repositório/serviço chamado `atelie-observability` responsável pela observabilidade centralizada de todo o ecossistema Ateliê Digital (`atelie-core`, `atelie-web`, `atelie-logs`, infraestrutura compartilhada e futuros microserviços).

### Requisitos de Arquitetura e Stack
1. Empacote a stack **OpenTelemetry + Grafana LGTM+P** em Docker Compose com dois perfis:
   - `compose.yaml` (desenvolvimento leve, usando Docker Compose profiles `core`, `infra`, `profiling`, `rum`, portas de ingestão e UI em `127.0.0.1`).
   - `compose.prod.yaml` (produção para VPS/servidor dedicado com limites explícitos de CPU/RAM `deploy.resources.limits` / `mem_limit`, sem exposição pública de portas internas e integração pronta com proxy reverso).
2. Crie a rede Docker compartilhada `atelie-observability-net`.
3. Inclua e configure declarativamente os seguintes serviços:
   - **OpenTelemetry Collector Contrib** (`:4317` gRPC, `:4318` HTTP):
     - `memory_limiter` e `batch` processor;
     - `transform` / `redaction` processor para conformidade **LGPD** mascarando automaticamente CPF (`\d{3}\.?\d{3}\.?\d{3}-?\d{2}`), e-mails, `Authorization`/`Bearer`, `Cookie`, `X-Webhook-Secret`, `X-Webhook-Signature` e chaves de API em logs e spans;
     - `tail_sampling` em produção (100% erros `>=500`/`ERROR`, 100% latência `>1500ms`, 100% rotas `/api/orders/checkouts/**`, `/api/orders/webhooks/**`, `/api/accounts/webhooks/**`, `/api/accounts/stores/*/withdrawals` e spans de messaging/jobs; 15% nas leituras públicas de vitrine); 100% em dev;
     - Exportação de traces -> Tempo, logs -> Loki, métricas -> Prometheus (`remote_write`).
   - **Grafana Alloy**: receptor **Faro RUM** para o frontend `atelie-web` (com CORS restrito via `${ATELIE_WEB_ORIGIN}`) + pipeline opcional para coletar logs `stdout` de containers de infraestrutura.
   - **Prometheus**: retenção de 90 dias (prod) / 7 dias (dev) + limite de disco configurável; scrape de `postgres_exporter` (incluindo `postgres-custom.yml` para consultar backlog de `integration.outbox_event`, `orders.webhook_events` e `accounts.withdrawal_events`), `redis_exporter`, RabbitMQ (`:15692`), Keycloak (`:9000/metrics`), MinIO (`/minio/v2/metrics/cluster`), `cAdvisor`, `node_exporter`, `blackbox_exporter`, OTel Collector e serviços internos.
   - **Grafana Loki** (TSDB v13, retenção 30d prod / 3d dev).
   - **Grafana Tempo** (OTLP ingest, retenção 30d prod / 3d dev, `metrics_generator` com `service-graphs` e `span-metrics` enviando para o Prometheus).
   - **Grafana Pyroscope** (continuous profiling, retenção 14-30d prod / 3d dev).
   - **Blackbox Exporter**: módulos `http_2xx`, `http_health_up` e `tls_expiry` para probes sintéticos de `atelie-core`, Keycloak, MinIO e URLs HTTPS de produção.
   - **Grafana**:
     - Autenticação via **Keycloak OIDC** (`generic_oauth`) exigindo estritamente a role `ADMIN` do realm `atelie` (`role_attribute_strict = true`, `allow_sign_up = false`); em dev, permitir alternar facilmente via `.env`.
     - Datasources provisionados automaticamente (Prometheus, Loki, Tempo, Pyroscope) com **correlação cruzada completa** já configurada (`tracesToLogsV2`, `tracesToMetrics`, `tracesToProfiles`, `derivedFields` de `trace_id` no Loki -> Tempo, `serviceMap` e `nodeGraph`).
     - Recording Rules de **SLI/SLO e Error Budget** para: Vitrine (99.9%), Checkout/PIX (99.5%), Webhooks Financeiros (99.9%), Outbox (99.9%) e Carrinho Redis (99.9%).
     - Dashboards JSON provisionados (mínimo 7 dashboards: Executive SLO, Atelie Core RED+JVM+Modulith, Orders/PIX/Financeiro, Outbox/RabbitMQ/Quartz/Auditoria, Integrações Externas, Infraestrutura Postgres/Redis/MinIO/Keycloak, Frontend RUM/Web Vitals).
     - Regras de alerta P1/P2/P3 pré-provisionadas no Grafana Alerting + `contact-points.yaml.example` agnóstico com templates para E-mail (SMTP/Mailpit), Discord, Slack e Telegram.
4. Copie/inclua na raiz do repositório o arquivo `AGENT_INTEGRATION_SPEC.md` baseado em `docs/observability-agent-spec.md` para que qualquer agente de IA consiga integrar novos serviços sem ambiguidades.
5. Crie `scripts/smoke-test.sh` para validar de ponta a ponta que a stack sobe saudável, ingere um trace + log correlacionado + métrica + profile de teste e mascara um CPF de teste antes de persistir no Loki/Tempo.
6. Documente tudo no `README.md` com instruções de execução `dev`, `prod`, configuração do client `atelie-observability` no Keycloak e troubleshooting.
```

---

### Prompt B — Instrumentar o `atelie-core` e Conectá-lo ao `atelie-observability`

```markdown
Instrumente o projeto `Atelie-Digital` (`atelie-core` — Java 21, Spring Boot 4.1.1, Spring Modulith 2.1.1) para se conectar ao microserviço `atelie-observability` seguindo rigorosamente o plano em `docs/observability-plan.md` e a especificação em `docs/observability-agent-spec.md`.

### Regras Inegociáveis
- Não quebre nenhum teste existente: ao final, `./mvnw -B verify` (unitários + integração com Testcontainers + Spring Modulith) deve passar 100%.
- Em ambiente de teste, a exportação OTLP deve ficar desabilitada por padrão para não depender de serviços externos.
- Não altere o formato JSON (`snake_case`) do contrato `AuditLogPayload` enviado para o RabbitMQ (`logs.events` / `logs.register`).
- Nunca exponha CPF, e-mail, tokens JWT, `X-Webhook-Secret` ou `X-Webhook-Signature` em logs técnicos, spans ou labels de métricas.
- Nunca use labels de alta cardinalidade (`user_id`, `checkout_id`, `order_id`, `product_id`, `cpf`) em métricas Prometheus/Micrometer.

### Tarefas a Implementar
1. **Dependências (`pom.xml`):**
   - Adicione `spring-boot-starter-actuator`, o suporte nativo OpenTelemetry/Micrometer do Spring Boot 4.1.1 (traces, métricas e logs via OTLP) e `spring-modulith-starter-observability`.
2. **Actuator e Probes (`application.yml` + HealthIndicators):**
   - Exponha Actuator na porta interna isolada `management.server.port=${MANAGEMENT_PORT:8081}` com `/actuator/health/liveness`, `/actuator/health/readiness`, `/actuator/health/dependencies` e `/actuator/info`.
   - Adicione `HealthIndicator` customizado para MinIO (bucket `atelie-media`) e verifique saúde de Postgres, Redis e RabbitMQ no readiness sem derrubar o readiness por falhas transitórias em terceiros (ViaCEP/Melhor Envio).
3. **Correção das Armadilhas de Instrumentação:**
   - Em `OrdersCheckoutConfiguration` (`AbacatePayPaymentGateway`, `MelhorEnvioShippingGateway`) e `SubAccountConfiguration` (`AbacatePaySubAccountGateway`, `AbacatePayWithdrawalGateway`), substitua o uso de `RestClient.builder()` estático pela injeção de `RestClient.Builder` do Spring Boot (usando `.clone()`), garantindo tracing, métricas e timeouts globais.
   - Em `PaymentExpirationRabbitConfiguration`, habilite observação no `RabbitTemplate` (`observationEnabled=true`) e no listener container do RabbitMQ (`spring.rabbitmq.template.observation-enabled=true`, `spring.rabbitmq.listener.simple.observation-enabled=true`).
   - Em `SecurityConfiguration`, libere `traceparent`, `tracestate` e `baggage` em `allowedHeaders` do CORS e `X-Trace-Id` em `exposedHeaders`.
4. **Propagação W3C na Transactional Outbox:**
   - Crie migration Flyway (`V20__add_outbox_trace_context.sql` no schema `integration`) adicionando coluna nullable `trace_context VARCHAR(512)` em `integration.outbox_event`.
   - Capture o contexto W3C atual ao enfileirar em `OutboxManagement.enqueue(...)`, restaure/vincule o contexto no `OutboxEventProcessor` ao despachar cada handler, e injete `traceparent`/`tracestate` nos **headers AMQP** da mensagem em `AuditLogPublishHandler`.
5. **Logs Estruturados JSON, MDC e Correlação:**
   - Configure structured logging em JSON com `trace_id`, `span_id`, `service.name=atelie-core`, `actor_id` (UUID do JWT ou `system`).
   - Adicione filtro HTTP para incluir `actor_id` no MDC e devolver o header `X-Trace-Id` nas respostas.
   - Adicione logs estruturados (sem PII) nos pontos hoje silenciosos: `PaymentExpirationConsumer` (antes de enviar à DLQ), `PaymentWebhookIngestionImpl`, `WithdrawalWebhookIngestionImpl`, 3 Quartz Jobs e `MinioObjectStorage`.
6. **Métricas de Domínio (`atelie.*`) e Cache:**
   - Ative `.recordStats()` no cache Caffeine de `AccountCompletionInterceptor` e registre no `MeterRegistry`.
   - Implemente as métricas de domínio definidas na Seção 4.2 de `docs/observability-plan.md` (checkout, transições/valores/liquidação PIX, webhooks, jobs Quartz, saques, subcontas, backlog/idade da Outbox, retries `WATCH` do carrinho Redis, reservas de estoque, chamadas externas e cleanup de auditoria).
7. **Continuous Profiling (Pyroscope) & Compose:**
   - Documente/configure o suporte opcional ao Pyroscope Java Agent (`-javaagent`) via variáveis de ambiente (`PYROSCOPE_SERVER_ADDRESS`, `PYROSCOPE_APPLICATION_NAME=atelie-core`).
   - Atualize `.env.example`, `compose.yaml` e `compose.prod.yaml` (incluindo conexão à rede externa `atelie-observability-net`, `KC_METRICS_ENABLED=true`, `KC_HEALTH_ENABLED=true`, plugin `rabbitmq_prometheus`, `MINIO_PROMETHEUS_AUTH_TYPE=public` interno, e `redis`/`rabbitmq` no `compose.prod.yaml`).
8. **Testes:**
   - Adicione testes verificando: propagação de `trace_context` na Outbox, header `X-Trace-Id`, CORS aceitando `traceparent`, registro das métricas críticas e manutenção de 100% da suíte `./mvnw -B verify`.
```

---

## 11. Rastreabilidade com o Projeto Integrador (DSC 2026.2) e Estratégia de Corte

### 11.1 Matriz Requisito do PI -> Onde está coberto

| Requisito do PI | Seção do PI | Cobertura neste plano |
|---|---|---|
| Logs estruturados | §4.3 | [4.3](#4-projeto-dos-7-pilares-de-observabilidade) e spec §5 |
| Health checks | §4.3 | Spec §7, plano 4.5 e 8.1 |
| Métricas expostas (Actuator + Micrometer + Prometheus) | §4.3, §6.2 | [4.1](#41-pilar-1--métricas-de-aplicação-e-infraestrutura), [4.9](#49-exposição-de-métricas-via-actuatorprometheus-scrape-pull-complementar) |
| Painel funcionando no Grafana com a aplicação sob uso | §4.3, §9.4 | Dashboards `01`–`09` (seção 3.3) |
| Microsserviço de processamento pesado escalável | §4.1 | [4.8](#48-microsserviço-de-processamento-pesado-atelie-worker--requisito-do-projeto-integrador-41) |
| Teste de carga com k6 (latência, vazão, erro, fila, drenagem, CPU/mem, 1 vs N) | §5 | [4.7](#47-observabilidade-do-teste-de-carga-k6--requisito-do-projeto-integrador-5) |
| Fila no broker, consumo e DLQ visíveis | §9.4 | Dashboards `04` e `09`, alertas de DLQ |
| Trilha de auditoria consultável | §4.2, §9.4 | Seção 5 (`logs.events`) |
| LGPD | §4.3 | Seção 6 e spec §5.2 |
| Ambiente publicado por URL | §6.4 | [7.3 `prod-lite`](#73-perfil-mínimo-de-produção-prod-lite) |
| `docker compose up` local funcional | §6.4 | Perfis `dev`/`full` (seção 7.2) |
| CI executando build/testes sem depender da stack | §6.3 | Propriedades de teste com OTLP desabilitado (8.1) |

### 11.2 Ordem de Prioridade e Estratégia de Corte

Prazos do PI: Checkpoint 2 em **26/11/2026** (segurança, integração, mensageria) e banca final em **16 e 17/12/2026**. Se o tempo apertar, implemente nesta ordem e **corte do fim para o começo**:

| Prioridade | Item | Necessário para o PI? |
|---|---|---|
| P0 | Logs JSON + health checks + `/actuator/prometheus` + Prometheus + Grafana (dashboards `01`, `02`) | **Obrigatório** |
| P0 | cAdvisor + `rabbitmq_prometheus` + dashboards `04`, `08`, `09` + k6 (`load-tests/`) | **Obrigatório** (teste de carga) |
| P0 | Perfil `prod-lite` publicado | **Obrigatório** (URL pública) |
| P1 | Loki + correlação `trace_id` nos logs | Fortemente recomendado |
| P1 | Tempo + propagação W3C pelo Outbox/AMQP (trace ponta a ponta na demo) | Recomendado (diferencial na banca) |
| P2 | Alertas P1/P2/P3 e SLOs (recording rules) | Opcional |
| P3 | Grafana com OIDC/Keycloak | Opcional |
| P3 | Faro RUM / Alloy no `atelie-web` | Opcional |
| P3 | Pyroscope | Opcional |

**Ordem de corte sugerida:** Pyroscope -> Faro RUM -> SLOs/alertas avançados -> OIDC no Grafana -> Tempo. Os itens P0 **nunca** podem ser cortados.

### 11.3 Plano de Demonstração (banca)

1. Abrir o Grafana (URL publicada) com a aplicação sob uso: dashboards `02` (RED/JVM) e `04` (Outbox/RabbitMQ).
2. Disparar o processamento pesado: resposta imediata da API, fila crescendo (`08`), jobs sendo consumidos (`09`).
3. Derrubar/forçar falha do consumidor: mensagens na DLQ e reprocessamento visíveis.
4. Mostrar o relatório de teste de carga e o dashboard `08` com a comparação `1inst` vs `Ninst`, identificando o gargalo.
5. Opcional: abrir um trace ponta a ponta no Tempo e saltar para os logs correlacionados no Loki.
