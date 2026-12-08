# Infraestrutura compartilhada do Ateliê Digital

Este repositório concentra serviços de infraestrutura usados pelos repositórios `Atelie-Digital`, `front` e `review-service`: PostgreSQL, Redis, RabbitMQ, Keycloak, MinIO, Audit e observabilidade. Os serviços de aplicação continuam sendo construídos e implantados pelos respectivos repositórios.

## Repositórios incorporados

- `audit/`: serviço Audit, migrações, testes auxiliares e painel administrativo.
- `observability/`: Collector, Prometheus, Loki, Tempo, Pyroscope, Alloy, dashboards, alertas, testes e documentação existentes.

As referências `migration/audit-main` e `migration/observability-main` preservam os históricos Git de origem como ancestrais do histórico deste repositório. O conteúdo foi importado a partir dos commits HEAD, sem arquivos `.env` locais.

## Ordem de inicialização

1. Configure `.env`, `audit/.env` e `observability/.env` a partir dos respectivos exemplos.
2. Inicie as dependências compartilhadas: `docker compose up -d postgres redis rabbitmq rabbitmq-auth-init keycloak-db keycloak mailpit minio minio-init postgres-monitor-init`.
3. Inicie o Audit: `docker compose up -d log_service`.
4. Inicie a observabilidade com os perfis necessários (`infra`, `rum`, `profiling` ou `full`), seguindo `observability/README.md`.
5. Inicie `front` e `review-service`; depois inicie `Atelie-Digital` para que o Nginx resolva o alias DNS do frontend. Os Compose desses projetos usam as redes `atelie-shared` e `atelie-observability-net`.

`depends_on` só coordena serviços dentro de um mesmo projeto Compose. Cada aplicação deve repetir tentativas com backoff e tolerar falhas temporárias de banco, broker, cache e APIs internas. Healthchecks não substituem essa tolerância.

O volume PostgreSQL local mantém o nome `atelie_postgres-data`, e o volume de produção mantém `atelie-prod_postgres-data`. O volume de auditoria é o banco `mydatabase`, que corresponde ao `DATABASE_URL` já usado pelo Audit. A rotina `postgres/init-databases.sh` cria banco e papel apenas quando o volume é inicializado pela primeira vez. Em volumes já existentes, confira primeiro os bancos e papéis presentes e aplique a criação/migração do banco Audit sem remover o volume. `postgres-monitor-init` espera as migrações do Core antes de aplicar os grants de observabilidade; o entrypoint do Audit aplica os grants dele depois das migrações Alembic.

Se o Core entrar em restart loop com `password authentication failed for user "atelie"` após reutilizar um volume PostgreSQL antigo, sincronize a senha do papel com o `.env` atual sem apagar dados: `python3 scripts/sync-postgres-credentials.py`. O script aplica `ALTER ROLE` no container Postgres e reinicia Core e Nginx. Execute-o no host com acesso ao Docker, depois de iniciar a infraestrutura e confirmar que `infra/.env` e `Atelie-Digital/.env` usam as credenciais esperadas.

## Persistência e segurança

PostgreSQL, Redis, RabbitMQ, Keycloak e MinIO usam volumes nomeados. Não use `docker compose down -v` em ambientes que contenham dados que devam ser preservados. Em produção, bancos, cache e broker ficam apenas em redes Docker; somente o proxy do Core publica HTTP(S). Secrets são entregues no host no momento do deploy e nunca entram nas imagens.

## Produção e HTTPS

`prod.compose.yml` define os serviços compartilhados com imagens versionadas, reinicialização, healthchecks e persistência. O Nginx do Core atende `ateliedigital.dev.br` em HTTP para validação inicial e já reserva `/.well-known/acme-challenge/`. Para habilitar HTTPS depois, configure DNS, obtenha certificados Let's Encrypt no host, monte-os no Nginx e habilite o listener TLS e o redirecionamento HTTP→HTTPS. Nenhum certificado é necessário para iniciar o ambiente HTTP.

Os workflows de deploy são manuais (`workflow_dispatch`). Antes de usá-los, configure GHCR e os secrets/variables documentados no workflow, prepare as redes no servidor e confirme os caminhos de configuração. Nenhum workflow desta etapa executa deploy real automaticamente.

### Ordem da primeira implantação

Dispare os workflows manualmente pela aba **Actions**, usando a branch/release que deseja publicar. Rode um de cada vez e espere o workflow terminar antes do próximo:

1. No repositório `infra`, execute **Deploy Infra Component** com `stateful` (PostgreSQL, Redis, RabbitMQ, Keycloak e MinIO).
2. Execute o mesmo workflow com `observability` e depois com `audit`.
3. No repositório `review-service`, execute **Deploy Review Service**.
4. No repositório `front`, execute **Deploy Front**.
5. No repositório `Atelie-Digital`, execute **Deploy Atelie Digital** por último. O Nginx valida a página do Front durante o healthcheck.

No primeiro passo, `postgres-monitor-init` fica aguardando a tabela `integration.outbox_event`. Isso é esperado: o Core a cria pelo Flyway no último passo; então o init aplica os grants e encerra com código 0. O workflow de Infra não espera esse init específico, para evitar um ciclo de inicialização.

Configure `AUDIT_DATABASE_URL` em `AUDIT_PRODUCTION_ENV` como URL SQLAlchemy `postgresql+psycopg://...`, apontando para o banco e usuário próprios do Audit. `INFRA_PRODUCTION_ENV` também deve conter um valor válido de `AUDIT_IMAGE` (pode ser a imagem atual); o deploy `audit` publicará e substituirá por uma tag nova.

Depois da sequência, confira `docker compose ... ps -a` nos diretórios de deploy, em especial o código de saída 0 de `postgres-monitor-init`, `rabbitmq-auth-init` e `minio-init`. Valide também as URLs públicas `/`, `/api/products/search`, `/audit/`, `/realms/atelie` e `/grafana/`. Para publicar com HTTPS, conclua antes a configuração de DNS/certificado e o listener TLS descritos acima; o Nginx atual está preparado para validação HTTP.

## GitHub Actions

Os quatro repositórios usam `DEPLOY_HOST`, `DEPLOY_USER`, `DEPLOY_PORT`, `DEPLOY_KNOWN_HOSTS`, `GHCR_USERNAME` e um caminho de deploy específico como Actions Variables. Configure `DEPLOY_PRIVATE_KEY` e `GHCR_READ_TOKEN` como Actions Secrets; o token do host precisa ter somente leitura dos pacotes GHCR. Cada deploy de aplicação recebe seu próprio secret de ambiente (`CORE_PRODUCTION_ENV`, `REVIEW_PRODUCTION_ENV`); o workflow deste repositório usa `INFRA_PRODUCTION_ENV`, `AUDIT_PRODUCTION_ENV` e `OBSERVABILITY_PRODUCTION_ENV`. O deploy do frontend recebe `PUBLIC_ORIGIN`, `KEYCLOAK_REALM` e `KEYCLOAK_CLIENT_ID` como variables. `INFRA_PRODUCTION_ENV` deve conter um `AUDIT_IMAGE` válido; a variável Actions `AUDIT_IMAGE` pode sobrescrevê-lo nos deploys que não publicam uma imagem Audit nova.

Os workflows de CI validam Compose e constroem as imagens. Deploys são exclusivamente manuais e cada um atualiza apenas seus serviços; scripts guardam a imagem anterior e fazem rollback após falha de healthcheck. Eles nunca removem volumes. Prepare primeiro `infra`, depois `front` e `review-service`, e por último `Atelie-Digital` para que o Nginx encontre o alias DNS `atelie-front`.
