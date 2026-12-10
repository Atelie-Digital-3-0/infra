# Progresso CI/CD — Ateliê Digital

## Estado

Implementação em andamento na branch `feature/continuous-delivery` dos quatro repositórios. Nenhuma alteração foi mesclada em `main`/`develop` e nenhum deploy foi iniciado na EC2.

## Alterações e validações

| Repositório | Alterações locais nesta etapa | Evidência local |
|---|---|---|
| `Atelie-Digital` | Valores fictícios de Melhor Envio; auditoria externa desligada nos testes; imagens por SHA depois de todos os testes | CI passou com 1.182 testes e publicou Core/Nginx: [run 48520855275](https://github.com/Atelie-Digital-3-0/Atelie-Digital/actions/runs/48520855275) |
| `front` | Correção de cancelamento Pix já previsto pela API; E2E usa a infraestrutura central e credenciais compatíveis; imagens por SHA | Push (tentativa 2) e PR passaram com Playwright, validação Compose e build GHCR: [push 48533156645](https://github.com/Atelie-Digital-3-0/front/actions/runs/48533156645), [PR 48533165337](https://github.com/Atelie-Digital-3-0/front/actions/runs/48533165337) |
| `review-service` | Imagem depois de lint/testes; CD usa digest, runner de produção e scripts de release/rollback | CI e build GHCR passaram: [run 48520858758](https://github.com/Atelie-Digital-3-0/review-service/actions/runs/48520858758); teste local: 1 passou |
| `infra` | Audit só publica após os jobs de Audit, observability e Compose; dispatcher central; documentação; Basic Auth habilitada apenas no smoke efêmero | CI passou no push e PR; 25 verificações observability e build GHCR: [push 48527494939](https://github.com/Atelie-Digital-3-0/infra/actions/runs/48527494939), [PR 48527507461](https://github.com/Atelie-Digital-3-0/infra/actions/runs/48527507461) |

## Publicações GHCR verificadas nos logs dos builds

- Core: `ghcr.io/atelie-digital-3-0/atelie-digital/core:97b3e7b2497b45cfdc4dedc7e666e2b13981e055` — `sha256:2915fe29d807f4221581f71deaf27c4b976f3d6d9c91ae753005ba78c716e4fd`.
- Nginx: `ghcr.io/atelie-digital-3-0/atelie-digital/nginx:97b3e7b2497b45cfdc4dedc7e666e2b13981e055` — `sha256:445899342f30ca3ebfc3117468eb0c633578bff3c6aee5b0b3395bd123d1c22a`.
- Front: `ghcr.io/atelie-digital-3-0/front/front:04758aeb779633b9811e0cf7eab47b1fb2ed445c` — `sha256:6cf733c0635d6cc24f675350b9dbcd977b3d59a65cf2b457fce44ae8a7a12e86`.
- Review: `ghcr.io/atelie-digital-3-0/review-service/review-service:f82c250cd2e45252bd9ae5b65cb0a8640d1aa8b9` — `sha256:d07095fd33bb39c04c51ae699a9d5c994e830b8ccd939ce7c0d0694cd1e3539f`.
- Audit: `ghcr.io/atelie-digital-3-0/infra/audit:535f1da27483c19fb88b80ed82ef34daa3597a98` — `sha256:7e206bbf93e0f706d2925b6b26c2a76494d626430df1b21f5e8081e7629158fb`.

## Falhas remotas examinadas

- `infra`, [run 48524041992](https://github.com/Atelie-Digital-3-0/infra/actions/runs/48524041992): o smoke test recebeu HTTP 401 no endpoint Grafana Tempo. Causa: `grafana.ini` desativa Basic Auth; o smoke usa credenciais locais. O Compose agora mapeia `GRAFANA_AUTH_BASIC_ENABLED` (default false) e o job CI o habilita somente no `.env` temporário. [Execução seguinte passou](https://github.com/Atelie-Digital-3-0/infra/actions/runs/48526566334).
- `front`, [run 48529801906](https://github.com/Atelie-Digital-3-0/front/actions/runs/48529801906): a readiness passou depois que o override E2E alinhou as credenciais MinIO com o `.env` central; o fixture seguinte chamou `compose.yaml` e falhou porque o projeto central fica em `infra/compose.yml`. Os helpers agora selecionam o Compose e projeto `atelie` explicitamente. O último erro de teste foi senha administrativa do Keycloak (`admin` versus `change-me-local`), corrigido no ambiente E2E. Os builds seguintes tiveram falha intermitente de download do Maven Wrapper e passaram ao repetir.

## Evidências pendentes

- Os logs dos builds confirmam o push das imagens SHA no GHCR. A listagem via REST de pacotes não está autorizada para o token de inspeção (`read:packages` ausente); a publicação foi validada pelo digest de cada `build-push-action`.
- Verificar o estado real da EC2, runner, Docker, DNS, HTTPS e containers. O ambiente de trabalho não possui AWS CLI nem SDK AWS instalado, então a inspeção da instância ainda não foi possível.
- Configurar e validar `CD_APP_ID`/`CD_APP_PRIVATE_KEY` e a instalação da GitHub App nos quatro repositórios antes de usar o orquestrador central.
- Não iniciar deploy de produção sem a revisão e aprovação operacional da sequência completa.
