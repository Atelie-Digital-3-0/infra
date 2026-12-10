# Especificação CI/CD — Ateliê Digital

## Escopo

Os quatro repositórios mantêm CI próprio, executado em GitHub-hosted runners. Cada CI valida a aplicação e o Compose e constrói a imagem correspondente. Em um push aprovado na `main`, a imagem é publicada no GHCR com tag baseada no SHA e o digest é salvo no artefato `release-digests`. O CD implanta o digest do mesmo commit, sem compilar na EC2.

```mermaid
flowchart LR
  subgraph CI[GitHub-hosted runners]
    CORE[Atelie-Digital CI]
    FRONT[Front CI]
    REVIEW[Review Service CI]
    INFRA[Infra CI]
  end
  CORE -->|core e nginx: SHA + digest| GHCR[(GHCR)]
  FRONT -->|front: SHA + digest| GHCR
  REVIEW -->|review-service: SHA + digest| GHCR
  INFRA -->|audit: SHA + digest| GHCR
  CORE -->|release-digests| ART[(Actions artifacts)]
  FRONT -->|release-digests| ART
  REVIEW -->|release-digests| ART
  INFRA -->|release-digests| ART
  ORCH[Infra: Deploy Production Environment] -->|GitHub App, Actions API| DEP[Deploy workflows dos quatro repos]
  DEP -->|fila única e Docker Compose| EC2[EC2 de produção]
  GHCR --> EC2
```

## Pipelines de CI

| Repositório | Validações obrigatórias | Imagens publicadas após sucesso |
|---|---|---|
| `Atelie-Digital` | Maven verify, Compose dev/prod, rollback simulado, cobertura e mutação | `core`, `nginx` |
| `front` | ESLint, testes unitários, build web, Playwright com Core/Keycloak reais em Compose, rollback simulado, Compose dev/prod | `front` |
| `review-service` | Ruff, pytest, Compose dev/prod, rollback simulado | `review-service` |
| `infra` | testes/lint do Audit, validação e smoke de observabilidade, Compose central, rollback simulado | `audit` |

Os jobs de build dependem das validações anteriores. Em PRs, pushes de branches de desenvolvimento e execução manual, as imagens são construídas sem publicação. Apenas pushes de `main` publicam no GHCR. Cada tag SHA aponta para um artefato imutável por convenção e cada CD usa o digest registrado pelo build.

## CD coordenado

`infra/.github/workflows/deploy-environment.yml` é o ponto de entrada para deploy completo ou atualização individual. Ele registra os SHAs de `main` dos repositórios, dispara o workflow de deploy do serviço com esses SHAs, aguarda a conclusão e para no primeiro erro. A sequência completa é:

1. Infra `stateful`: PostgreSQL, Redis, RabbitMQ, Keycloak e MinIO.
2. Front.
3. Core e Nginx.
4. Review Service.
5. Audit.
6. Observabilidade.

O `postgres-monitor-init` depende da migration do Core e só deve ser validado após a implantação do Core. Os deploys individuais também podem ser iniciados nos workflows próprios. `AUTO_DEPLOY=true` habilita a atualização automática do serviço após o CI da `main`.

O orquestrador usa uma GitHub App instalada somente nos quatro repositórios, com `Contents: read` e `Actions: write`. O token de instalação é curto e criado para cada execução. Os secrets `CD_APP_ID` e `CD_APP_PRIVATE_KEY` ficam no environment `production` do repositório `infra`. O próprio environment pode exigir aprovação antes do orquestrador iniciar.

Cada deploy confirma novamente que o SHA solicitado ainda é o topo de `main`, baixa o artefato do CI daquele SHA, valida os digests e atualiza apenas os serviços selecionados. A EC2 tem um lock compartilhado em `/opt/atelie/.deploy.lock`; os workflows também têm grupos de concorrência. Deploys criam releases com `current` e `previous`. Se health checks falham, o script tenta restaurar a versão anterior. Volumes e dados não são apagados nem revertidos.

## Segurança e configurações

- Os jobs de build usam `GITHUB_TOKEN` com `packages: write`; os jobs de deploy usam `packages: read`. Configure o acesso do repositório a cada pacote GHCR.
- O deploy requer a label `atelie-production` em um runner Linux instalado na EC2, Docker Compose com suporte a `include`, `!reset`, `!override` e `up --wait`, e o environment `production` nos quatro repositórios.
- Secrets de ambiente: `CORE_PRODUCTION_ENV`, `REVIEW_PRODUCTION_ENV`, `INFRA_PRODUCTION_ENV`, `AUDIT_PRODUCTION_ENV` e `OBSERVABILITY_PRODUCTION_ENV`. O Front recebe configuração pública de build pelas variables `PUBLIC_ORIGIN`, `KEYCLOAK_REALM` e `KEYCLOAK_CLIENT_ID`.
- O E2E do Front precisa de `BACKEND_REPO_TOKEN`, com leitura dos repositórios privados `Atelie-Digital` e `infra`, pois usa o Compose compartilhado para iniciar as dependências reais do backend.
- `AUTO_DEPLOY` é uma variable de repositório e permanece ausente ou `false` até a operação automática ser habilitada deliberadamente.
- `.env` reais não são versionados. As releases na EC2 contêm os arquivos de ambiente com permissões restritas; planeje retenção segura.

## AWS, SSM e Parameter Store

A solução mantém o runner self-hosted na EC2 já prevista pelos workflows. Isso evita introduzir uma segunda via de deploy, mas deixa o host de produção executando jobs de Actions e exige limitar rigorosamente o runner group aos quatro workflows de deploy. A label sozinha não concede nem restringe acesso.

SSM Run Command e Parameter Store são uma possível evolução: um GitHub-hosted runner autenticado via OIDC poderia enviar a ordem ao SSM e a instância poderia ler parâmetros com um instance profile, removendo o runner self-hosted. Essa mudança exige uma role IAM confiável para os repositórios e branches corretos, SSM Agent conectado, instance profile com acesso mínimo aos parâmetros, políticas de KMS se aplicável e novos procedimentos de diagnóstico. Ela não é ativada nesta implementação sem leitura do ambiente AWS e validação da role/instância existentes.

## Decisões de operação

- Não usar `docker compose down -v`, limpeza de volumes ou rollback de migrations.
- Atualizações de configuração externa/secrets não recriam artefatos; faça deploy manual do componente correspondente.
- Mantenha branches protegidas e integre esta branch somente por PR aprovado. Nenhuma mudança é feita diretamente em `main` ou `develop`.
- O primeiro deploy e qualquer deploy real precisam ser executados em ordem, com validação HTTP e autenticação no domínio após o health check.
