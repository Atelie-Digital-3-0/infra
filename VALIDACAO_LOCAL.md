# Validação local da reestruturação

Data: 2026-12-08. Nenhum deploy real foi executado.

## Verificações concluídas

- `docker compose config -q` passou para `compose.yml` e `prod.compose.yml` em `infra`, `Atelie-Digital`, `front` e `review-service`. Para arquivos de produção foram fornecidos nomes de imagem de validação via ambiente.
- `front`: `npm test` passou (7 testes), `npm run lint` passou e `npm run build` passou. O build informa que o bundle JavaScript excede 500 kB.
- `review-service`: `pytest -q` passou (1 teste) e `ruff check .` passou.
- `act -l` reconhece os workflows de CI e deploy manual dos quatro repositórios.
- Observabilidade: `make validate` passou nas 3 verificações executáveis, sem falhas, com 10 verificações ignoradas pelo script por indisponibilidade detectada do Docker. Os Compose foram validados separadamente.

## Verificações bloqueadas ou com falha preexistente

- Core: antes das alterações, `./mvnw test -q` executou 716 testes e terminou com 141 erros, incluindo falhas por RabbitMQ indisponível em `localhost:5672`. O cache Maven padrão não permitia escrita; ao usar cache em `/tmp`, a suíte rodou e revelou esses erros. A suíte precisa ser repetida com as dependências locais exigidas pelos testes.
- Audit: `uv sync --locked` não conseguiu baixar dependências porque a rede DNS estava indisponível. O teste novo de contrato não pôde ser executado; o Python disponível não tinha Pydantic.
- Act: `act -l` funcionou. A execução em dry-run (`act -n`) não passou da preparação do runner, que falhou ao resolver/abrir o listener local (`lookup <nil>: no such host`). A primeira tentativa interativa também pediu a seleção de uma imagem padrão e terminou sem executar jobs. Nenhum workflow foi executado por Act nesta sessão.
- As construções de imagens e os passos que publicam GHCR ou acessam servidores foram deixados para os workflows; não houve publicação, conexão SSH ou deploy.

## Próxima execução recomendada

Em um ambiente com Docker/Act configurado para iniciar containers e com acesso ao registry de dependências, rode `act pull_request` nos quatro repositórios. Execute a suíte Maven com PostgreSQL, Redis e RabbitMQ de teste disponíveis; rode `uv sync --locked` em `infra/audit` e então `uv run python -m unittest discover -s tests -v`. Os workflows `workflow_dispatch` devem continuar sem disparo até o host de produção estar preparado.
