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

## Deploy na EC2 com GitHub Actions

### 1. Preparar a organização

Use uma EC2 Linux x86_64. Os builds atuais produzem imagens linux/amd64. Para Graviton adapte primeiro o build e valide todas as imagens de terceiros.

1. Em cada repositório, proteja a branch main, exija revisão das mudanças em workflows/scripts e crie o environment `production` limitado à main. Se quiser aprovação a cada entrega, configure revisores obrigatórios onde o plano permitir.
2. Em **Organization → Settings → Actions → Runner groups**, restrinja o grupo de produção aos quatro repositórios privados de confiança. Restrinja também aos workflows abaixo quando essa opção estiver disponível. A label sozinha não controla acesso. Quem controla o Docker pode administrar o host. Se houver código não confiável ou repositórios públicos sem isolamento, use um repositório privado exclusivo de deploy antes de conectar a EC2.
3. Configure as variáveis públicas do front descritas abaixo antes do primeiro push na main. Deixe a variável de repositório `AUTO_DEPLOY` ausente ou igual a `false`. Integre os arquivos de cada repositório à main, incluindo os scripts novos. Aguarde o CI de push passar no SHA atual. Os testes de PR continuam nos runners do GitHub.

```text
Atelie-Digital-3-0/Atelie-Digital/.github/workflows/deploy.yml@refs/heads/main
Atelie-Digital-3-0/front/.github/workflows/deploy.yml@refs/heads/main
Atelie-Digital-3-0/review-service/.github/workflows/deploy.yml@refs/heads/main
Atelie-Digital-3-0/infra/.github/workflows/deploy.yml@refs/heads/main
```

### 2. Preparar a instância

Exemplo para Ubuntu com systemd. Instale [Docker Engine e o plugin Compose](https://docs.docker.com/engine/install/ubuntu/) pelo repositório oficial. Use Compose atual com suporte a include, !reset, !override e up --wait. Mantenha acesso administrativo restrito. O runner inicia conexões de saída HTTPS e dispensa SSH do GitHub para o servidor. Reserve a porta 80 para o Nginx e configure TLS antes de receber dados reais.

```bash
uname -m
sudo apt-get update
sudo apt-get install -y git curl ca-certificates tar util-linux
sudo systemctl enable --now docker
sudo adduser --disabled-password --gecos "" atelie-runner
sudo usermod -aG docker atelie-runner
sudo install -d -m 700 -o atelie-runner -g atelie-runner /opt/atelie /opt/actions-runner
sudo -u atelie-runner -H docker info
sudo -u atelie-runner -H docker compose version
sudo -iu atelie-runner
cd /opt/actions-runner
```

Na organização, acesse **Settings → Actions → Runners → New runner**. Escolha Linux x64. No diretório acima, execute os comandos de download, validação do checksum e extração exibidos pelo GitHub. Use o comando de configuração fornecido pela página e adicione a label `atelie-production`. Escolha o grupo restrito criado anteriormente. O token de registro é temporário. Não o coloque no Git nem nos secrets de aplicação.

```bash
# Depois de concluir ./config.sh como atelie-runner
exit
```

Como administrador, instale o serviço no diretório protegido.

```bash
sudo bash -c 'cd /opt/actions-runner && ./svc.sh install atelie-runner && ./svc.sh start && ./svc.sh status'
```

Confirme o estado **Idle** e a label personalizada. Use somente um processo de runner para esta EC2.

### 3. Configurar cada repositório

Em **Settings → Environments → production → Environment secrets**, salve o conteúdo completo de cada arquivo, uma atribuição KEY=value por linha. Parta dos exemplos indicados, substitua os valores ilustrativos e confira os validadores em scripts/. Não envie arquivos reais para o Git.

| Repositório | Secret | Modelo |
|---|---|---|
| Atelie-Digital | CORE_PRODUCTION_ENV | .env.example |
| review-service | REVIEW_PRODUCTION_ENV | .env.example |
| infra | INFRA_PRODUCTION_ENV | .env.example |
| infra | AUDIT_PRODUCTION_ENV | audit/.env.example |
| infra | OBSERVABILITY_PRODUCTION_ENV | observability/.env.example |

No front, em **Settings → Secrets and variables → Actions → Variables**, crie as variáveis de **repositório** `PUBLIC_ORIGIN` (origem pública sem barra final), `KEYCLOAK_REALM=atelie` e `KEYCLOAK_CLIENT_ID=atelie-web`. O build lê essas variáveis antes de entrar no environment.

No environment `production` do repositório `infra`, configure `CD_APP_ID` e `CD_APP_PRIVATE_KEY`. Instale a GitHub App somente nos quatro repositórios e conceda `Contents: read` e `Actions: write`. O token curto da App é usado pelo orquestrador central para disparar e acompanhar os workflows de deploy. Mantenha `AUTO_DEPLOY` ausente ou `false` até revisar o primeiro deploy.

- Use a mesma origem pública em Keycloak, CORS, front e URLs de retorno. Confira DNS, HTTPS e os callbacks do Google. Configure o issuer com o caminho /realms/atelie.
- Mantenha banco, RabbitMQ, Redis, MinIO e KEYCLOAK_ROLES_CLIENT_SECRET coerentes entre serviços. Para o Nginx atual use MINIO_BUCKET=atelie no Core e na infra em uma instalação nova. Se já houver dados em outro bucket, ajuste o proxy antes de mudar o nome.
- Use AUDIT_DATABASE_URL com esquema postgresql+psycopg e credenciais próprias do Audit. No review use CATALOG_BASE_URL=http://atelie-core:8080/api.
- As referências de imagem são preenchidas pelo CD. Os três secrets da infra são exigidos em todas as execuções por causa dos arquivos incluídos pelo Compose.
- O GITHUB_TOKEN automático publica e lê imagens. Confira as políticas de pacotes da organização e, em pacotes preexistentes, conceda acesso ao respectivo repositório em **Package settings → Manage Actions access**. Dispensa chave de SSH e token permanente do GHCR.

### 4. Fazer a primeira implantação

Para coordenar toda a implantação, abra **Actions → Deploy Production Environment → Run workflow**, selecione `main` e `complete`. O orquestrador captura os SHAs de `main`, aguarda cada serviço na ordem e interrompe o fluxo se algum deploy falhar. Também é possível escolher um serviço individual. Para executar cada parte manualmente, selecione `main` em **Actions → nome do workflow → Run workflow** e siga a ordem abaixo.

| Ordem | Repositório | Workflow | Componente |
|---|---|---|---|
| 1 | infra | Deploy Infra Component | stateful |
| 2 | front | Deploy Front | |
| 3 | Atelie-Digital | Deploy Atelie Digital | |
| 4 | review-service | Deploy Review Service | |
| 5 | infra | Deploy Infra Component | audit |
| 6 | infra | Deploy Infra Component | observability |

postgres-monitor-init espera a tabela integration.outbox_event criada pelo Flyway do Core. Depois do Core, confirme que ele terminou com código 0, assim como rabbitmq-auth-init e minio-init. Nos serviços sem healthcheck, o CD verifica somente o estado running. Confira manualmente a chegada de dados no Grafana.

```bash
sudo -iu atelie-runner
docker ps -a --format 'table {{.Names}}\\t{{.Status}}'
curl -fsS http://127.0.0.1/healthz
curl -fsS -o /dev/null http://127.0.0.1/
curl -fsS -o /dev/null http://127.0.0.1/api/products/search
curl -fsS -o /dev/null http://127.0.0.1/realms/atelie/.well-known/openid-configuration
```

Valide também login, mídia, /audit/ e /grafana/ no domínio. Se o monitor continuar aguardando, verifique os logs do Flyway e do postgres-monitor-init.

### 5. Ativar e operar o CD

O job `build` depende das validações do CI. Em PRs e pushes para develop que acionam CI, ele apenas constrói as imagens. Em pushes na main, ele também publica no GHCR e salva o SHA e os digests no artefato `release-digests`, mesmo com deploy automático desligado.

O job `resolve` do CD lê o artefato do CI aprovado daquele commit. Se o artefato expirar ou faltar, reexecute o CI de push da main antes do deploy. Mudanças nas variáveis Vite também exigem nova build. Stateful e observability continuam exigindo CI aprovado, mas dispensam o artefato do Audit.

Defina `AUTO_DEPLOY=true` nas **variáveis de repositório** das aplicações desejadas. O próximo push na main com CI aprovado dispara o deploy daquele serviço. Em infra, o runner só aplica o Audit automaticamente se a árvore audit/ mudou desde a implantação anterior. Para alterações apenas de secrets, do Compose raiz ou da configuração externa, execute manualmente. Stateful e observability continuam manuais.

O runner usa um lock comum em /opt/atelie. As versões ficam em /opt/atelie/{core,front,review-service,infra/stateful,infra/audit,infra/observability}/releases. Cada componente mantém links current e previous. O Compose usa o nome de projeto declarado no YAML. Nos diretórios da infra, sempre especifique os serviços do componente ao executar comandos de atualização.

Se o start falhar, o script tenta reaplicar a versão anterior com as imagens locais e mantém o job vermelho. Na primeira implantação não há versão anterior. Volumes, dados e migrations não são revertidos. Faça backups independentes e planeje mudanças de banco compatíveis. Para desfazer uma publicação já aprovada, reverta o commit por PR e aguarde o CI. Evite limpeza indiscriminada das imagens e volumes. Monitore espaço com docker system df e df -h. As releases contêm secrets e permanecem no disco. Revise periodicamente a retenção, mantendo as versões em uso e a de recuperação.

Teste local em cada repositório com `bash scripts/test-deploy.sh`. Usa exemplos, valida Compose e simula Docker para testar deploy e rollback sem subir containers.
