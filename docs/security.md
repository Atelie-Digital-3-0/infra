# Segurança, LGPD e segredos

Complementa o contrato normativo em [AGENT_INTEGRATION_SPEC.md](../AGENT_INTEGRATION_SPEC.md) (§1 e §5.2) e o plano em [observability-plan.md](./observability-plan.md) (§6).

## 1. Matriz de exposição

"Host" é a porta publicada na máquina que roda o Compose. Em todos os casos o bind é `127.0.0.1` (`OBS_BIND_ADDR`); nenhuma porta é publicada em `0.0.0.0` por padrão. "Pública?" diz se a porta pode ser alcançada pela internet, via proxy reverso.

| Porta | Serviço | dev (`compose.yaml`) | prod (`+ compose.prod.yaml`) | prod-lite (`+ compose.prod-lite.yaml`) | Pública? |
|---|---|---|---|---|---|
| 3000 | Grafana | host 127.0.0.1 | host 127.0.0.1 (fixo, atrás do proxy) | host 127.0.0.1 (fixo) | Sim, só via proxy `obs.<dominio>` com TLS e login (OIDC ou basic) |
| 12347 | Alloy (Faro/RUM) | host 127.0.0.1 (perfil `rum`/`full`) | host 127.0.0.1 | não sobe (fora do perfil mínimo) | Sim, só `rum.<dominio>/collect` pelo proxy |
| 12345 | Alloy (UI) | host 127.0.0.1 | removida | não sobe | Não |
| 4317 / 4318 | OTel Collector (OTLP) | host 127.0.0.1 | rede Docker apenas | rede Docker apenas | Não |
| 9090 | Prometheus | host 127.0.0.1 | rede Docker apenas | rede Docker apenas | Não |
| 3100 | Loki | host 127.0.0.1 | rede Docker apenas | rede Docker apenas | Não |
| 3200 | Tempo (HTTP) | host 127.0.0.1 | rede Docker apenas | rede Docker apenas (perfil `tracing`) | Não |
| 4040 | Pyroscope | host 127.0.0.1 (perfil `profiling`/`full`) | rede Docker apenas | não sobe | Não |
| 9115 | Blackbox Exporter | host 127.0.0.1 (perfil `infra`) | rede Docker apenas | não sobe | Não |
| 8080 / 9100 / 9187 / 9121 | cAdvisor / node / postgres / redis exporters | rede Docker apenas | rede Docker apenas | só cAdvisor | Não |
| 8081 | `/actuator` dos serviços | fora deste repo | fora deste repo | fora deste repo | Não (spec §1) |

Em prod e prod-lite, aplicações de outros repositórios chegam ao collector pela rede externa `atelie-observability-net`, não por porta de host. Confirme o estado real com `docker compose -f compose.yaml -f compose.prod.yaml --profile full config` (ou `make prod-config`) e procure por `published`.

## 2. Regras MUST NOT

Do spec §1 (rede):

- Nunca expor `:4317`, `:4318`, `:4040`, `:9090`, `:3100`, `:3200` ou `:8081` (`/actuator`) na internet pública.
- Nunca publicar a porta OTLP interna do Tempo (4317) no host; só o HTTP 3200, e só em dev.

Do spec §5.2 (privacidade), válidas para logs técnicos, atributos de spans, mensagens de erro e tags de métricas:

- Nenhum CPF/CNPJ em texto claro.
- Nenhum e-mail, telefone ou endereço residencial completo (identifique o usuário por `actor_id`, o `sub` do Keycloak, ou `"system"`).
- Nenhuma senha, JWT (`Authorization: Bearer ...`), cookie de sessão ou refresh token.
- Nenhum segredo de webhook ou chave de API (`X-Webhook-Secret`, `X-Webhook-Signature`, `ABACATEPAY_TOKEN`, `MELHORENVIO_TOKEN`, `KEYCLOAK_ROLES_CLIENT_SECRET`, `MINIO_SECRET_KEY`).
- Nenhuma chave PIX, dado bancário ou payload bruto completo de webhook/pagamento.
- Nenhum conteúdo de arquivo multipart.

A redação do Collector é a segunda linha de defesa. A responsabilidade primária de não vazar PII é da aplicação.

## 3. Camadas LGPD e onde estão implementadas

| Camada | O que faz | Onde |
|---|---|---|
| 1. Aplicação | Não emitir PII (spec §5.2); usar `actor_id`/UUID | Fora deste repo; checklist em AGENT_INTEGRATION_SPEC.md §10 |
| 2a. Collector: remoção de chaves | Apaga atributos cujo nome casa `authorization`, `cookie`, `set-cookie`, `x-webhook-*`, `token`, `secret`, `password`, `api_key` etc. em spans, span events, métricas e logs | `config/otel-collector/otel-collector.dev.yaml` e `otel-collector.prod.yaml`, bloco `transform/strip-sensitive` |
| 2b. Collector: mascaramento de valores | Regex para Bearer, JWT (`eyJ...`), e-mail, CNPJ e CPF em atributos, `exception.message` e corpo do log | Mesmos arquivos, bloco `transform/lgpd` (ordem importa: CNPJ antes de CPF) |
| 2c. Pipelines | `memory_limiter` primeiro; `transform/lgpd` em traces e logs, `strip-sensitive` também em métricas | Mesmos arquivos, `service.pipelines` |
| 3. Frontend RUM | Alloy mascara Bearer, JWT, e-mail, CNPJ e CPF em eventos Faro e em logs de containers; o SDK deve usar `beforeSend` e nunca capturar valores de inputs | `config/alloy/config.alloy`, blocos `loki.process "faro"` e `loki.process "stdout"` (`stage.replace`); SDK: `docs/integrations/templates/faro-init.ts` |
| 4. Armazenamento | Retenção curta e limites de ingestão; labels de alta cardinalidade barrados | `config/loki/loki-config.yaml` (`retention_period`, `reject_old_samples`, `max_label_names_per_series`); `LOKI_RETENTION_PERIOD`, `TEMPO_BLOCK_RETENTION`, `PROMETHEUS_RETENTION_*` no `.env` |
| 5. Acesso | Login OIDC (Keycloak), papel `ADMIN`, sem acesso anônimo | `config/grafana/grafana.ini` (`[auth.generic_oauth]`, `[auth.anonymous]`); `compose.prod.yaml` e `compose.prod-lite.yaml` (variáveis `GF_AUTH_*`); [keycloak-client.md](./keycloak-client.md) |
| Verificação | Envia PII fictícia e confirma que nada chega ao Loki/Tempo | `scripts/test-lgpd.sh` (`make lgpd`); fixtures em `tests/lgpd/`; checagem estática em `scripts/validate.sh --only lgpd` |

Limites conhecidos: regex não pega nome, endereço e telefone em texto livre; por isso a camada 1 é obrigatória. Dashboards são lintados contra labels de alta cardinalidade (`scripts/lint-dashboards.sh`).

## 4. Proxy reverso

Dois hostnames, ambos com TLS terminado no proxy e HSTS:

| Host | Destino | Notas |
|---|---|---|
| `obs.<dominio>` | `127.0.0.1:3000` (Grafana) | `GRAFANA_ROOT_URL=https://obs.<dominio>` obrigatório em prod (`GF_SERVER_ENFORCE_DOMAIN=true` e cookie `secure`); repassar `Host` e `X-Forwarded-Proto`; WebSocket habilitado para o Grafana Live |
| `rum.<dominio>` | `127.0.0.1:12347` (Alloy Faro) | Expor **somente** o caminho `/collect` (demais caminhos 404); métodos `POST` e `OPTIONS` |

Recomendações para `rum.<dominio>/collect` (endpoint anônimo por natureza, pois roda no navegador):

- Rate limit por IP no proxy (ex.: 10 req/s com burst 20), além do `rate_limiting` do receiver no `config.alloy`.
- Limite de corpo (o receiver aceita até 5 MiB; o proxy pode ser mais restrito, ex.: 1 MiB).
- CORS com **uma única origem**: `https://<dominio-do-front>`, a mesma de `ATELIE_WEB_ORIGIN`. Nunca `*`.
- A `FARO_API_KEY` é um identificador, não um segredo (vai no bundle do front); não confie nela como controle de acesso.
- Em `obs.<dominio>`, não exponha `/metrics`, `/api/admin` nem `/api/snapshots` publicamente se o login for só básico; prefira restringir por IP/VPN quando possível.

Exemplos prontos: `docs/integrations/templates/gateway-nginx.conf`, `gateway-Caddyfile` e `gateway-traefik.yml`. Nenhuma outra porta deve ter rota no proxy.

## 5. Gestão de segredos

- `.env` nunca é versionado (`.gitignore`); `.env.example` só contém placeholders, e `scripts/validate.sh` (item `secrets`) falha se uma variável `*SECRET*`, `*PASSWORD*` ou `*TOKEN*` tiver valor diferente de vazio ou `change-me`.
- Segredos de produção: `GRAFANA_ADMIN_PASSWORD`, `GRAFANA_OIDC_CLIENT_SECRET`, `FARO_API_KEY`, `POSTGRES_EXPORTER_DSN` (senha do usuário `obs_monitor`, somente leitura), `AUDIT_POSTGRES_EXPORTER_DSN` (mesmo `obs_monitor` no banco de auditoria, só com SELECT nas views agregadas `obs_audit_*`), `REDIS_EXPORTER_PASSWORD` e webhooks/tokens de alerta (`ALERT_*`). Guarde-os em um cofre (ou no `.env` do servidor com `chmod 600`) e nunca em issues, logs ou imagens.
- O `compose.prod.yaml` exige `GRAFANA_OIDC_CLIENT_SECRET` (falha se vazio). Troque `change-me` antes de subir.
- O `.env` copiado de `.env.example` traz valores de dev (retenção 7d, `OTELCOL_CONFIG=otel-collector.dev.yaml`, `OTELCOL_MEMORY_LIMIT_MIB=200`). Em prod, remova ou ajuste essas linhas para que os defaults do override valham (ver README, seção Produção).
- Rotação: troque o segredo no `.env` e recrie só o serviço afetado (`docker compose up -d grafana`). Para o client OIDC, rotacione primeiro no Keycloak.
- `contact-points.yaml.example` (alertas) é copiado para `.yaml` localmente; o arquivo real contém webhooks e fica fora do git (`*.local.*` e `.env`). Variáveis `ALERT_*` são lidas do ambiente.
- Backup: `scripts/backup-configs.sh` não inclui o `.env` por padrão. Com `--include-env`, o arquivo gerado contém segredos: cifre-o e guarde fora do servidor.
- Docker: o Alloy monta `/var/run/docker.sock` somente leitura (descoberta de containers) e o cAdvisor roda `privileged`. Ambos equivalem a acesso root ao host; por isso não têm porta pública e só rodam nos perfis `rum`/`infra`.
- A API de admin do Prometheus (`--web.enable-admin-api`) **não** é habilitada. Ligue-a só pontualmente para snapshots (`scripts/backup-configs.sh --with-prometheus-snapshot`) e desligue em seguida.
