# Infraestrutura compartilhada do Ateliê Digital

Este repositório concentra serviços de infraestrutura usados pelos repositórios `Atelie-Digital`, `front` e `review-service`: PostgreSQL, Redis, RabbitMQ, Keycloak, MinIO, Audit e observabilidade. Os serviços de aplicação continuam sendo construídos e implantados pelos respectivos repositórios.

## Repositórios incorporados

- `audit/`: serviço Audit, migrações, testes auxiliares e painel administrativo.
- `observability/`: Collector, Prometheus, Loki, Tempo, Pyroscope, Alloy, dashboards, alertas, testes e documentação existentes.

As referências `migration/audit-main` e `migration/observability-main` preservam os históricos Git de origem como ancestrais do histórico deste repositório. O conteúdo foi importado a partir dos commits HEAD, sem arquivos `.env` locais.

## Ordem de inicialização

1. Configure os arquivos de ambiente conforme `.env.example`, `audit/.env.example` e `observability/.env.example`.
2. Inicie a infraestrutura compartilhada: `docker compose up -d postgres redis rabbitmq keycloak minio`.
3. Inicie o Audit: `docker compose up -d log_service`.
4. Inicie a observabilidade com os perfis necessários (`infra`, `rum`, `profiling` ou `full`), seguindo `observability/README.md`.
5. Inicie `Atelie-Digital`, depois `review-service` e `front`. Os Compose desses projetos usam DNS Docker nas redes `atelie-shared` e `atelie-observability-net`.

`depends_on` só coordena serviços dentro de um mesmo projeto Compose. Cada aplicação deve repetir tentativas com backoff e tolerar falhas temporárias de banco, broker, cache e APIs internas. Healthchecks não substituem essa tolerância.

## Persistência e segurança

PostgreSQL, Redis, RabbitMQ, Keycloak e MinIO usam volumes nomeados. Não use `docker compose down -v` em ambientes que contenham dados que devam ser preservados. Em produção, bancos, cache e broker ficam apenas em redes Docker; somente o proxy do Core publica HTTP(S). Secrets são entregues no host no momento do deploy e nunca entram nas imagens.

## Produção e HTTPS

`prod.compose.yml` define os serviços compartilhados com imagens versionadas, reinicialização, healthchecks e persistência. O Nginx do Core atende `ateliedigital.dev.br` em HTTP para validação inicial e já reserva `/.well-known/acme-challenge/`. Para habilitar HTTPS depois, configure DNS, obtenha certificados Let's Encrypt no host, monte-os no Nginx e habilite o listener TLS e o redirecionamento HTTP→HTTPS. Nenhum certificado é necessário para iniciar o ambiente HTTP.

Os workflows de deploy são manuais (`workflow_dispatch`). Antes de usá-los, configure GHCR e os secrets/variables documentados no workflow, prepare as redes no servidor e confirme os caminhos de configuração. Nenhum workflow desta etapa executa deploy real automaticamente.
