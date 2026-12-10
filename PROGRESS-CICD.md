# Progresso CI/CD — Ateliê Digital

## Estado

Implementação em andamento na branch `feature/continuous-delivery` dos quatro repositórios. Nenhuma alteração foi mesclada em `main`/`develop` e nenhum deploy foi iniciado na EC2.

## Alterações e validações locais

| Repositório | Alterações locais nesta etapa | Evidência local |
|---|---|---|
| `Atelie-Digital` | Valores fictícios de Melhor Envio no job de testes; execução manual do CI | `git diff --check` pendente após commit; a suíte precisa de Docker e será validada no Actions |
| `front` | Corrigido caminho `compose.yaml` → `compose.yml`; tela passou a acionar o endpoint de cancelamento que já existia; revisão do CD recebe SHA do orquestrador | `npm test`: 7/7; `npm run lint`: passou; `npm run build`: passou; `bash scripts/test-deploy.sh`: passou |
| `review-service` | CI publica imagem depois das validações; CD usa digest e runner de produção; scripts de release/rollback; input para orquestração | `bash scripts/test-deploy.sh`: passou; execução CI do branch pendente |
| `infra` | CI publica Audit após as validações; Compose full reproduzível sem arquivo local ignorado; lint ShellCheck corrigido; OIDC Audit refatorado sem mudança de regra; dispatcher central e docs | `bash scripts/test-deploy.sh`: passou para stateful/Audit/observability; Ruff check Audit passou |

## Falhas remotas examinadas

- `Atelie-Digital`, [CI run 48512839301](https://github.com/Atelie-Digital-3-0/Atelie-Digital/actions/runs/48512839301), SHA `e6ad8f0`: o primeiro contexto Spring parou em `ordersShippingGateway` com `Melhor Envio configuration required`. O teste copia `.env.example` para `.env`, e o Spring importa esse arquivo; os valores em branco sobrepunham defaults. O job agora define URL sandbox, token e User-Agent fictícios. Reexecução pendente.
- `front`, [Front CI run 48496313371](https://github.com/Atelie-Digital-3-0/front/actions/runs/48496313371), SHA `fce01a5`: quality/build passaram; 38 E2E passaram. O teste Pix falhou nos dois browsers porque a tela não exibia o botão de cancelamento, apesar de o cliente e backend já oferecerem o endpoint. A tela agora o chama e distingue solicitação pendente de cancelamento confirmado. Reexecução pendente.
- `infra`, [Infra CI run 48099303165](https://github.com/Atelie-Digital-3-0/infra/actions/runs/48099303165): Ruff encontrou seis erros existentes no Audit; a validação Compose apontou `observability/compose.local.full.yaml`, arquivo local ignorado; ShellCheck alertou sobre pipelines com `grep -q` sob `pipefail`. Os erros Ruff foram corrigidos sem remover testes, o overlay agora é versionado como `compose.full.yaml` e o shell foi ajustado. Reexecução pendente.
- `review-service`: ainda não havia execução de CI para a branch `feature/continuous-delivery` no histórico consultado.

## Evidências pendentes

- Enviar os commits desta branch aos quatro repositórios e executar os workflows no GitHub Actions. O CI deve passar antes de considerar as imagens/builds aprovados.
- Confirmar no GHCR a disponibilidade de cada pacote/digest publicado em `main`; branches de feature não publicam imagens de produção.
- Verificar o estado real da EC2, runner, Docker, DNS, HTTPS e containers. O ambiente de trabalho não possui AWS CLI nem SDK AWS instalado, então a inspeção da instância ainda não foi possível.
- Configurar e validar `CD_APP_ID`/`CD_APP_PRIVATE_KEY` e a instalação da GitHub App nos quatro repositórios antes de usar o orquestrador central.
- Não iniciar deploy de produção sem a revisão e aprovação operacional da sequência completa.
