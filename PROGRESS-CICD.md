# Progresso CI/CD — Ateliê Digital

## Estado

Implementação em andamento na branch `feature/continuous-delivery` dos quatro repositórios. Nenhuma alteração foi mesclada em `main`/`develop` e nenhum deploy foi iniciado na EC2.

## Alterações e validações

| Repositório | Alterações locais nesta etapa | Evidência local |
|---|---|---|
| `Atelie-Digital` | Valores fictícios de Melhor Envio no job de testes; eventos de auditoria externos desabilitados nos testes de integração; publica imagens por SHA após os testes | CI passou, incluindo 1.182 testes e builds GHCR: [run 48520855275](https://github.com/Atelie-Digital-3-0/Atelie-Digital/actions/runs/48520855275) |
| `front` | Corrigido caminho Compose; cancelamento Pix usa endpoint existente; E2E sobe dependências reais da infraestrutura | `npm test`, lint e build passaram no CI; E2E ainda bloqueado pela readiness do backend. Último diagnóstico: [run 48524795666](https://github.com/Atelie-Digital-3-0/front/actions/runs/48524795666) |
| `review-service` | CI publica imagem após qualidade/testes; CD usa digest, runner de produção e scripts de release/rollback | CI e build GHCR passaram: [run 48520858758](https://github.com/Atelie-Digital-3-0/review-service/actions/runs/48520858758); teste local: 1 passou |
| `infra` | CI publica Audit só após Audit, observability e Compose; overlay Compose reproduzível; dispatcher central e docs; autenticação Basic habilitada somente no stack efêmero de smoke | CI completo passou, incluindo 25 verificações de observability e build GHCR: [run 48526566334](https://github.com/Atelie-Digital-3-0/infra/actions/runs/48526566334) |

## Falhas remotas examinadas

- `infra`, [run 48524041992](https://github.com/Atelie-Digital-3-0/infra/actions/runs/48524041992): o smoke test recebeu HTTP 401 no endpoint Grafana Tempo. Causa: `grafana.ini` desativa Basic Auth; o smoke usa credenciais locais. O Compose agora mapeia `GRAFANA_AUTH_BASIC_ENABLED` (default false) e o job CI o habilita somente no `.env` temporário. [Execução seguinte passou](https://github.com/Atelie-Digital-3-0/infra/actions/runs/48526566334).
- `front`, [run 48524795666](https://github.com/Atelie-Digital-3-0/front/actions/runs/48524795666): o Core iniciou, mas `/actuator/health/readiness` ficou `DOWN`; logs mostraram somente falhas de exportação OTEL para `otel-collector` ausente, que não explicam a readiness. O workflow passou a imprimir detalhes do health group para localizar o componente. Um run seguinte falhou antes no download do Maven Wrapper (`wget` para Maven Central); isso parece falha transitória de rede e não mascarou o E2E.

## Evidências pendentes

- Concluir o E2E do `front` e confirmar run verde de push e PR.
- Conferir no GHCR as tags SHA publicadas nas branches de feature; essas imagens não são usadas no deploy de produção.
- Verificar o estado real da EC2, runner, Docker, DNS, HTTPS e containers. O ambiente de trabalho não possui AWS CLI nem SDK AWS instalado, então a inspeção da instância ainda não foi possível.
- Configurar e validar `CD_APP_ID`/`CD_APP_PRIVATE_KEY` e a instalação da GitHub App nos quatro repositórios antes de usar o orquestrador central.
- Não iniciar deploy de produção sem a revisão e aprovação operacional da sequência completa.
