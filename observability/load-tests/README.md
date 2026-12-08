# Teste de carga (k6)

Script: `heavy-processing.js`. Critério de aceitação: `ACCEPTANCE.md` (definir antes de rodar oficialmente).

## Dry-run (sem o worker)
O alvo padrão é `http://grafana:3000/api/health`. A stack precisa estar de pé; o k6 sobe só com o perfil `loadtest`.

```bash
scripts/run-load-test.sh --scenario smoke --instances 1            # recomendado
# equivalente manual (o compose monta load-tests ro; results/ precisa de mount rw):
docker compose --profile loadtest run --rm \
  -e TESTID=smoke-1inst-$(date +%Y%m%d-%H%M) -e SCENARIO=smoke \
  -v "$PWD/load-tests/results:/scripts/results:rw" k6 \
  run -o experimental-prometheus-rw /scripts/heavy-processing.js
```
(`scripts/run-load-test.sh --help` lista as opções; ele também cria as anotações `loadtest` no Grafana e repassa `K6_METHOD`, `K6_BODY_FILE`, `K6_AUTH_TOKEN`, `ACCEPT_*` do ambiente sem expor valores.) As métricas vão ao Prometheus via `K6_PROMETHEUS_RW_SERVER_URL=http://prometheus:9090/api/v1/write`. O diretório `results/` precisa estar montado com escrita para gravar `results/<testid>.json`.

## Variáveis
`K6_TARGET_URL`, `K6_METHOD` (GET|POST), `K6_BODY_FILE`, `K6_AUTH_TOKEN` (nunca é logado), `SCENARIO` (smoke|load|stress), `DURATION`, `RATE`, `TESTID` (obrigatório), `ACCEPT_P95_MS`, `ACCEPT_ERROR_RATE`.

## Convenção de testid
`<cenario>-<N>inst-<YYYYMMDD-HHMM>`, ex.: `load-3inst-20260101-1200`.

## Comparar 1 vs N instâncias
No repositório do worker: `docker compose up -d --scale atelie-worker=N`. Aqui, rode o mesmo cenário com `scripts/run-load-test.sh --scenario load --instances 1` e depois `--instances N` (testids distintos gerados automaticamente) e compare no dashboard `08-load-test-k6` (filtro `testid`, multi-seleção).

## Medir drenagem
Drenagem = tempo entre o fim da carga e `atelie:queue_depth:sum{queue=...}` (ready + unacked) chegar a 0. Com `--queue <fila>`, `scripts/run-load-test.sh` faz polling no Prometheus a cada 2s (timeout `DRAIN_TIMEOUT=900`), cria a anotação `drain` (`drenagem=<s>s`) e grava o resultado em `results/<testid>.md`. A resolução é limitada pelo intervalo da regra (15s) e pelo scrape do RabbitMQ.

## Validação estática
```bash
docker run --rm -v "$PWD/load-tests:/scripts:ro" grafana/k6:1.0.0 inspect -e TESTID=dry /scripts/heavy-processing.js
```
