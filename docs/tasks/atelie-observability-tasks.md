# Batch de Tarefas — Criação do serviço `atelie-observability`

> **Como executar:** `/executar-batch-tarefas @docs/tasks/atelie-observability-tasks.md`
>
> **Fontes normativas:** [`docs/observability-agent-spec.md`](../observability-agent-spec.md) (contrato, `MUST`/`MUST NOT`) e [`docs/observability-plan.md`](../observability-plan.md) (arquitetura completa).
>
> **Escopo deste batch:** criar, **dockerizado**, o repositório/stack de observabilidade (Fase 0, 1, 5 e a parte de infraestrutura da Fase 6 do plano). **Fora de escopo:** instrumentar `atelie-core`, `atelie-web`, `atelie-logs` ou `atelie-worker`. A conexão desses serviços será pedida depois; este batch deixa os **pontos de encaixe** prontos (rede, targets por arquivo, templates e guia de onboarding).

---

## 0. Formato deste arquivo (contrato com o orquestrador)

O comando `/executar-batch-tarefas` interpreta este arquivo assim:

| Elemento | Marcador | Significado |
|---|---|---|
| Preâmbulo global | bloco `~~~text` logo após `<!-- preamble -->` | Prefixado ao prompt de **todo** agente (executor e revisor) |
| Protocolo do executor | bloco após `<!-- executor-protocol -->` | Anexado ao final do prompt de cada tarefa |
| Protocolo do revisor | bloco após `<!-- reviewer-protocol -->` | Anexado ao final do prompt de cada revisão |
| Seção | `## SEÇÃO Sx — ...` | Unidade de execução; só começa quando a anterior foi aprovada |
| Tarefa | `### TAREFA Sx.Ty — ...` | Executada por agente **Sonnet / esforço medium** |
| Revisão | `### REVISÃO Sx.R — ...` | Executada por agente **Opus / esforço medium**, ao final da seção |
| `onda` | inteiro | Tarefas da mesma onda rodam **em paralelo**; ondas rodam em ordem crescente |
| `depende_de` | lista de IDs | Precisa estar concluída antes (sempre de onda menor) |
| `arquivos` | lista | Arquivos/dirs que a tarefa **possui**. Tarefas da mesma onda têm conjuntos **disjuntos** |
| Prompt | bloco `~~~text` após `- **prompt:**` | Texto enviado ao agente |

Placeholders substituídos pelo orquestrador: `{{REPO_ROOT}}` (caminho absoluto do repo), `{{RUN_DIR}}` (diretório de execução do batch), `{{TASK_ID}}`, `{{SECTION_ID}}`, `{{SECTION_TASK_IDS}}` (IDs das tarefas da seção).

---

## 1. Preâmbulo global (injetado em todos os agentes)

<!-- preamble -->
~~~text
Você está construindo o repositório `atelie-observability`, o microserviço central de observabilidade do ecossistema Ateliê Digital. Raiz do repositório: {{REPO_ROOT}} (é ESTE diretório; não crie um subdiretório `atelie-observability/`).

FONTES NORMATIVAS (leia as seções relevantes antes de escrever qualquer arquivo):
- {{REPO_ROOT}}/docs/observability-agent-spec.md  — contrato normativo (MUST / MUST NOT). Tem precedência.
- {{REPO_ROOT}}/docs/observability-plan.md        — arquitetura (§3.2 componentes, §3.3 estrutura, §6 segurança/LGPD/retenção/alertas, §7 compose/perfis/recursos).
- {{REPO_ROOT}}/docs/tasks/atelie-observability-tasks.md — este batch (contém as decisões globais abaixo).

DECISÕES GLOBAIS (valem para todas as tarefas; não as altere sem registrar em "Notas para revisão"):
1. Stack 100% Docker Compose (v2). Um único `compose.yaml` na raiz com todos os serviços; overrides `compose.prod.yaml` e `compose.prod-lite.yaml`.
2. Rede: `atelie-observability-net`, declarada no `compose.yaml` com `name: atelie-observability-net` (nome fixo, sem prefixo de projeto), driver bridge. Serviços de outros repositórios se conectam a ela como `external: true`.
3. Nomes de serviço no compose (são os hostnames DNS do contrato): `otel-collector`, `prometheus`, `loki`, `tempo`, `pyroscope`, `grafana`, `alloy`, `blackbox-exporter`, `cadvisor`, `node-exporter`, `postgres-exporter`, `redis-exporter`, `k6`.
4. Perfis do compose:
   - sem perfil (sempre sobem = "core"): otel-collector, prometheus, loki, tempo, grafana
   - `profiling` + `full`: pyroscope
   - `rum` + `full`: alloy
   - `infra` + `full`: blackbox-exporter, cadvisor, node-exporter, postgres-exporter, redis-exporter
   - `loadtest`: k6 (nunca sobe com `full`)
5. Portas em dev publicadas SOMENTE em `${OBS_BIND_ADDR:-127.0.0.1}`: 4317, 4318 (collector), 9090 (prometheus), 3100 (loki), 3200 (tempo HTTP), 4040 (pyroscope), 3000 (grafana), 12347 (alloy faro), 12345 (alloy UI), 9115 (blackbox). NUNCA `0.0.0.0`. NUNCA publicar a porta OTLP interna do Tempo (4317) no host.
6. Versões de imagem (pinadas; NÃO use `latest`). Use exatamente estas tags, cujo schema de configuração é conhecido. Só troque se a tag não existir (`docker manifest inspect <imagem:tag>`), escolhendo o patch existente mais próximo da mesma minor, e registre a troca:
   - otel/opentelemetry-collector-contrib:0.123.0
   - prom/prometheus:v3.3.0
   - grafana/loki:3.5.0
   - grafana/tempo:2.7.2
   - grafana/pyroscope:1.13.0
   - grafana/grafana:12.0.0
   - grafana/alloy:v1.8.2
   - prom/blackbox-exporter:v0.26.0
   - gcr.io/cadvisor/cadvisor:v0.52.1
   - prom/node-exporter:v1.9.1
   - prometheuscommunity/postgres-exporter:v0.17.1
   - oliver006/redis_exporter:v1.70.0
   - grafana/k6:1.0.0
   - ghcr.io/open-telemetry/opentelemetry-collector-contrib/telemetrygen:v0.123.0 (só para testes)
7. Configurações vivem em `config/<componente>/`. Parametrização por variáveis de ambiente (`.env`), com defaults seguros de dev. Loki, Tempo e Pyroscope rodam com `-config.expand-env=true`; o collector usa `${env:VAR}`.
8. Variáveis do `.env.example` (nomes fixos — use exatamente estes):
   COMPOSE_PROJECT_NAME=atelie-observability, OBS_ENV=dev, OBS_BIND_ADDR=127.0.0.1,
   OTELCOL_CONFIG=otel-collector.dev.yaml, OTELCOL_MEMORY_LIMIT_MIB=200,
   PROMETHEUS_RETENTION_TIME=7d, PROMETHEUS_RETENTION_SIZE=5GB,
   LOKI_RETENTION_PERIOD=72h, TEMPO_BLOCK_RETENTION=72h, PYROSCOPE_RETENTION_PERIOD=72h,
   GRAFANA_PORT=3000, GRAFANA_ROOT_URL=http://localhost:3000, GRAFANA_ADMIN_USER=admin, GRAFANA_ADMIN_PASSWORD=change-me,
   GRAFANA_OIDC_ENABLED=false, KEYCLOAK_URL=http://keycloak:8080, KEYCLOAK_PUBLIC_URL=http://localhost:8080, KEYCLOAK_REALM=atelie,
   GRAFANA_OIDC_CLIENT_ID=atelie-observability, GRAFANA_OIDC_CLIENT_SECRET=,
   ATELIE_WEB_ORIGIN=http://localhost:5173, FARO_API_KEY=change-me,
   POSTGRES_EXPORTER_DSN=postgresql://obs_monitor:change-me@postgres:5432/atelie?sslmode=disable,
   REDIS_EXPORTER_ADDR=redis://redis:6379, REDIS_EXPORTER_PASSWORD=,
   ALERT_SMTP_HOST=, ALERT_SMTP_FROM=, ALERT_EMAIL_TO=, ALERT_DISCORD_WEBHOOK_URL=, ALERT_SLACK_WEBHOOK_URL=, ALERT_TELEGRAM_BOT_TOKEN=, ALERT_TELEGRAM_CHAT_ID=,
   K6_TARGET_URL=http://grafana:3000/api/health
9. Descoberta de alvos externos (serviços que serão conectados no futuro) é feita por arquivos: `config/prometheus/targets/<job>.yml` (file_sd). O repositório versiona apenas `*.yml.example`; os `.yml` reais são criados na integração. Exceções por DNS (réplicas): `atelie-core` e `atelie-worker` via `dns_sd_configs` tipo A na porta 8081, `metrics_path: /actuator/prometheus`.
10. UIDs fixos dos datasources do Grafana: `prometheus`, `loki`, `tempo`, `pyroscope`. UIDs de dashboards: `atelie-00` … `atelie-09`.
11. LGPD: nenhum arquivo, exemplo, fixture ou teste pode conter PII real. Use apenas dados fictícios óbvios (CPF 123.456.789-09, e-mail fulano@example.com, token "Bearer eyFAKE.TOKEN.123").
12. Segredos: nunca em arquivos versionados. Somente placeholders em `.env.example`.

REGRAS DE EXECUÇÃO:
- Edite APENAS os arquivos listados em "arquivos" da sua tarefa. Se precisar mudar outro arquivo (principalmente `compose.yaml` depois da Seção S0), NÃO mude: descreva a mudança exata em "Notas para revisão" do seu relatório. O revisor da seção aplica.
- Agentes executores NÃO sobem a stack (`docker compose up`): outras tarefas rodam em paralelo e as portas colidiriam. Validação estática é permitida e esperada, via containers descartáveis (`docker run --rm ...`), por exemplo:
  - collector: docker run --rm -v "$PWD/config/otel-collector:/cfg:ro" otel/opentelemetry-collector-contrib:0.123.0 validate --config=/cfg/<arquivo>
  - prometheus: docker run --rm --entrypoint promtool -v "$PWD/config/prometheus:/etc/prometheus:ro" prom/prometheus:v3.3.0 check config /etc/prometheus/prometheus.yml
  - loki: docker run --rm -v "$PWD/config/loki:/etc/loki:ro" grafana/loki:3.5.0 -config.file=/etc/loki/loki-config.yaml -config.expand-env=true -verify-config
  - alloy: docker run --rm -v "$PWD/config/alloy:/etc/alloy:ro" grafana/alloy:v1.8.2 fmt /etc/alloy/config.alloy
  - compose: docker compose config -q (e com --profile full / -f overrides)
  - JSON/YAML: jq / docker run --rm mikefarah/yq
- Quando um validador acusar algo que contradiz a versão pinada (campo deprecado/renomeado), siga o validador e registre.
- Não crie arquivos fora da árvore planejada sem justificar no relatório.
- Comentários nos arquivos de configuração: curtos, em português, explicando o "porquê" de decisões não óbvias (ex.: por que um atributo vira structured metadata e não label).
~~~

### Árvore-alvo do repositório

```text
.
├── README.md
├── AGENT_INTEGRATION_SPEC.md            # espelho de docs/observability-agent-spec.md
├── .env.example  .gitignore  .editorconfig  Makefile
├── compose.yaml  compose.prod.yaml  compose.prod-lite.yaml
├── config/
│   ├── otel-collector/{otel-collector.dev.yaml, otel-collector.prod.yaml}
│   ├── alloy/config.alloy
│   ├── prometheus/{prometheus.yml, rules/, tests/, queries/postgres-custom.yml, targets/*.yml.example}
│   ├── loki/loki-config.yaml
│   ├── tempo/tempo-config.yaml
│   ├── pyroscope/pyroscope-config.yaml
│   ├── blackbox/blackbox.yml
│   └── grafana/{grafana.ini, provisioning/{datasources,dashboards/{dashboards.yaml,json/},alerting}}
├── load-tests/{heavy-processing.js, ACCEPTANCE.md, README.md, results/}
├── scripts/{validate.sh, smoke-test.sh, test-lgpd.sh, lint-dashboards.sh, run-load-test.sh, backup-configs.sh, lib/common.sh}
├── tests/lgpd/                          # fixtures OTLP fictícias
├── docs/{integrations/, keycloak-client.md, security.md, VERSIONS.md, ...}
└── .github/workflows/validate.yml
```

---

## 2. Protocolos de relatório

<!-- executor-protocol -->
~~~text
AO TERMINAR, escreva o relatório em {{RUN_DIR}}/reports/{{TASK_ID}}.md com EXATAMENTE estas seções:
# {{TASK_ID}} — <título>
STATUS: CONCLUIDA | PARCIAL | BLOQUEADA
## Arquivos criados/alterados
- caminho — 1 linha do que contém
## Validações executadas
- comando → resultado (OK/FALHA + trecho do erro se falhou)
## Decisões e desvios
- decisão não óbvia ou desvio das Decisões Globais, com motivo
## Notas para revisão
- mudanças necessárias em arquivos que não são seus (ex.: compose.yaml), riscos, pontos a testar com a stack de pé
Depois, responda ao orquestrador com no máximo 5 linhas: STATUS, nº de arquivos, validações OK/FALHA, e se há "Notas para revisão".
Não declare CONCLUIDA se alguma validação listada nos critérios de aceite falhou.
~~~

<!-- reviewer-protocol -->
~~~text
VOCÊ É O REVISOR DA SEÇÃO {{SECTION_ID}}. Tarefas da seção: {{SECTION_TASK_IDS}}.
Relatórios dos executores: {{RUN_DIR}}/reports/<ID>.md. Revisões anteriores (se houver ciclo de correção): {{RUN_DIR}}/reviews/.

PROCEDIMENTO OBRIGATÓRIO:
1. Leia todos os relatórios da seção e aplique as "Notas para revisão" que forem corretas (você PODE editar qualquer arquivo, inclusive compose.yaml).
2. Inspecione as mudanças: `git status --porcelain` e `git diff` (o índice do git contém o estado aprovado das seções anteriores; o que não está staged é desta seção). Leia os arquivos novos por inteiro.
3. Confira contra o contrato (docs/observability-agent-spec.md) e as Decisões Globais: rede, nomes de serviço, portas só em 127.0.0.1, versões pinadas, LGPD, cardinalidade, sem segredos.
4. Rode `scripts/validate.sh` (se já existir) e as validações estáticas da seção.
5. Rode os TESTES DINÂMICOS da seção (você é o único agente que pode subir a stack). Antes: `docker compose --profile full --profile loadtest down --remove-orphans`. Depois de terminar: deixe a stack derrubada do mesmo jeito.
6. Corrija o que estiver errado diretamente, com mudanças mínimas e dentro do escopo da seção. Re-execute os testes após cada correção. Não reescreva trabalho correto por preferência de estilo.
7. Se algo for impossível de testar no ambiente (ex.: métricas de host do node-exporter no Docker Desktop do macOS), registre como LIMITAÇÃO DE AMBIENTE, não como falha.

ESCREVA {{RUN_DIR}}/reviews/{{SECTION_ID}}.md (se já existir, crie {{SECTION_ID}}-cicloN.md) com:
# Revisão {{SECTION_ID}}
VEREDITO: APROVADO | APROVADO_COM_CORRECOES | REPROVADO
## Checklist da seção (cada item: OK / CORRIGIDO / FALHA / LIMITAÇÃO — evidência: comando + saída resumida)
## Correções aplicadas (arquivo — o quê — por quê)
## Pendências (somente se REPROVADO: o que falta, por que não foi possível corrigir, sugestão)
## Riscos para seções seguintes
Use REPROVADO apenas se, após suas correções, algum item obrigatório do checklist ainda falhar.
Responda ao orquestrador com no máximo 6 linhas: VEREDITO, nº de correções, testes dinâmicos OK/FALHA, pendências.
~~~

---

## SEÇÃO S0 — Fundação do repositório e Compose

**Objetivo:** esqueleto do repositório, `compose.yaml` completo com todos os serviços/perfis/rede, `.env.example` e validador estático.
**Pré-requisitos:** nenhum (o orquestrador já executou `git init` se necessário).

### TAREFA S0.T1 — Esqueleto do repositório, `.env.example`, Makefile e espelho do contrato
- **id:** S0.T1
- **onda:** 1
- **depende_de:** []
- **arquivos:** `.gitignore`, `.editorconfig`, `.env.example`, `Makefile`, `README.md`, `AGENT_INTEGRATION_SPEC.md`, `docs/VERSIONS.md`, `.gitkeep` nos diretórios da árvore-alvo
- **prompt:**

~~~text
TAREFA S0.T1 — Esqueleto do repositório.

Crie:
1. `.gitignore`: `.env`, `*.local.*`, `load-tests/results/*` (mantendo `load-tests/results/.gitkeep`), `config/prometheus/targets/*.yml` (mas NÃO `*.yml.example`), `.claude/batch-runs/`, arquivos de SO/IDE.
2. `.editorconfig`: utf-8, LF, 2 espaços para yaml/json/js/alloy, tabs no Makefile.
3. `.env.example` com TODAS as variáveis do item 8 das Decisões Globais, agrupadas por componente, cada uma com um comentário de 1 linha. Inclua no topo um aviso: "copie para .env; nunca versione .env".
4. `Makefile` com alvos (todos usando `docker compose`): `env` (copia .env.example para .env se não existir), `up` (core), `up-full` (`--profile full`), `up-infra`, `up-rum`, `up-profiling`, `down` (com `--profile full --profile loadtest --remove-orphans`), `ps`, `logs` (aceita `S=<servico>`), `validate` (scripts/validate.sh), `smoke` (scripts/smoke-test.sh), `lgpd` (scripts/test-lgpd.sh), `load-test` (scripts/run-load-test.sh, repassando variáveis), `prod-config` e `prod-lite-config` (rodam `docker compose -f compose.yaml -f <override> config -q`). Alvo `help` padrão listando os alvos.
5. Diretórios da árvore-alvo (seção "Árvore-alvo do repositório" do arquivo de tarefas) com `.gitkeep` onde ficarem vazios: config/otel-collector, config/alloy, config/prometheus/{rules,tests,queries,targets}, config/loki, config/tempo, config/pyroscope, config/blackbox, config/grafana/provisioning/{datasources,dashboards/json,alerting}, load-tests/results, scripts/lib, tests/lgpd, docs/integrations.
6. `AGENT_INTEGRATION_SPEC.md`: cópia fiel de docs/observability-agent-spec.md com um cabeçalho de 3 linhas dizendo que é espelho operacional e que a fonte é docs/observability-agent-spec.md (ajuste links relativos para continuarem funcionando a partir da raiz).
7. `README.md` ESQUELETO (será completado na S9): título, 1 parágrafo do propósito, seção "Início rápido" (make env && make up && make smoke), e títulos vazios marcados `<!-- TODO S9 -->` para: Arquitetura, Perfis, Portas, Conectando um serviço, Produção, prod-lite, Teste de carga, Troubleshooting.
8. `docs/VERSIONS.md`: tabela imagem | tag | motivo, com as tags das Decisões Globais. Verifique cada tag com `docker manifest inspect` (se o Docker estiver disponível) e marque a coluna "verificada" (sim/não).

Critérios de aceite:
- `make help` funciona; `make -n up-full` mostra o comando correto.
- `.env.example` contém exatamente os nomes de variável das Decisões Globais (nenhum faltando).
- Nenhum segredo real em nenhum arquivo.
~~~

### TAREFA S0.T2 — `compose.yaml` completo
- **id:** S0.T2
- **onda:** 1
- **depende_de:** []
- **arquivos:** `compose.yaml`
- **prompt:**

~~~text
TAREFA S0.T2 — Escreva `compose.yaml` com TODOS os serviços da stack, já referenciando os arquivos de configuração que outras tarefas vão criar (os bind mounts podem apontar para arquivos ainda inexistentes).

Requisitos:
- `name: atelie-observability`. Rede `atelie-observability-net` (Decisão Global 2); todo serviço nela.
- Volumes nomeados: prometheus-data, loki-data, tempo-data, pyroscope-data, grafana-data, alloy-data.
- Perfis, nomes de serviço e imagens EXATAMENTE como nas Decisões Globais 3, 4 e 6. Portas como na Decisão 5, sempre `"${OBS_BIND_ADDR:-127.0.0.1}:<porta>:<porta>"`.
- `restart: unless-stopped` em todos, exceto k6.
- Use extensões YAML (`x-logging`, `x-common`) para logging driver json-file com rotação (max-size 10m, max-file 3) e rede comum.
- otel-collector: monta `./config/otel-collector/${OTELCOL_CONFIG:-otel-collector.dev.yaml}` em `/etc/otelcol-contrib/config.yaml`; `command: ["--config=/etc/otelcol-contrib/config.yaml"]`; env OTELCOL_MEMORY_LIMIT_MIB, OBS_ENV; expõe 4317, 4318; portas internas 8888 (métricas) e 13133 (health) sem publicar. depends_on: loki, tempo, prometheus (service_started).
- prometheus: monta ./config/prometheus em /etc/prometheus (ro); flags: --config.file, --storage.tsdb.path=/prometheus, --storage.tsdb.retention.time=${PROMETHEUS_RETENTION_TIME:-7d}, --storage.tsdb.retention.size=${PROMETHEUS_RETENTION_SIZE:-5GB}, --web.enable-remote-write-receiver, --web.enable-lifecycle, --enable-feature=exemplar-storage, --enable-feature=native-histograms.
- loki: ./config/loki/loki-config.yaml; `-config.file=... -config.expand-env=true`; env LOKI_RETENTION_PERIOD.
- tempo: ./config/tempo/tempo-config.yaml; `-config.file=... -config.expand-env=true`; env TEMPO_BLOCK_RETENTION; publica só 3200.
- pyroscope: ./config/pyroscope/pyroscope-config.yaml; `-config.file=... -config.expand-env=true`; env PYROSCOPE_RETENTION_PERIOD.
- grafana: monta ./config/grafana/grafana.ini em /etc/grafana/grafana.ini e ./config/grafana/provisioning em /etc/grafana/provisioning (ro); env: GF_SECURITY_ADMIN_USER/PASSWORD a partir de GRAFANA_ADMIN_*, GF_SERVER_ROOT_URL, e TODAS as variáveis GRAFANA_OIDC_*, KEYCLOAK_*, ALERT_* repassadas (serão usadas por grafana.ini e provisioning via $__env). Publica `${GRAFANA_PORT:-3000}:3000`. depends_on: prometheus, loki, tempo.
- alloy: `run --server.http.listen-addr=0.0.0.0:12345 --storage.path=/var/lib/alloy/data /etc/alloy/config.alloy`; monta ./config/alloy (ro) e /var/run/docker.sock:/var/run/docker.sock:ro; env ATELIE_WEB_ORIGIN, FARO_API_KEY.
- blackbox-exporter: ./config/blackbox/blackbox.yml; `--config.file=...`.
- cadvisor: mounts padrão de leitura (/:/rootfs:ro, /var/run:/var/run:ro, /sys:/sys:ro, /var/lib/docker/:/var/lib/docker:ro, /dev/disk/:/dev/disk:ro), `privileged: true`, devices /dev/kmsg; flags `--docker_only=true --housekeeping_interval=15s --store_container_labels=false --whitelisted_container_labels=com.docker.compose.service,com.docker.compose.project`. Comente que no Docker Desktop alguns mounts podem não existir.
- node-exporter: `--path.rootfs=/host`, mount /:/host:ro,rslave (comente limitação no macOS).
- postgres-exporter: env DATA_SOURCE_NAME=${POSTGRES_EXPORTER_DSN}; flag `--extend.query-path=/etc/postgres-exporter/queries.yml` montando ./config/prometheus/queries/postgres-custom.yml (verifique se a flag existe em v0.17.1 com `docker run --rm <img> --help`; se não existir, use o mecanismo suportado e registre).
- redis-exporter: env REDIS_ADDR=${REDIS_EXPORTER_ADDR}, REDIS_PASSWORD=${REDIS_EXPORTER_PASSWORD}.
- k6: perfil `loadtest`, sem restart, monta ./load-tests em /scripts (ro), env K6_PROMETHEUS_RW_SERVER_URL=http://prometheus:9090/api/v1/write, K6_PROMETHEUS_RW_TREND_STATS="p(95),p(99),avg,max", K6_PROMETHEUS_RW_NATIVE_HISTOGRAM=false, K6_TARGET_URL. Sem command fixo (o script run-load-test.sh passa `run`).
- Healthchecks: só onde a imagem tem shell + wget/curl (verifique com `docker run --rm --entrypoint sh <img> -c 'command -v wget || command -v curl'`). Grafana e Prometheus normalmente têm wget. Não invente healthcheck para imagens distroless.
- Labels em todos os serviços: `com.atelie.observability.component=<nome>`.

Critérios de aceite:
- `docker compose config -q` OK (crie um `.env` temporário a partir dos defaults SE o .env.example ainda não existir — e apague esse .env temporário ao final; os defaults `${VAR:-x}` devem tornar o compose válido mesmo sem .env).
- `docker compose --profile full config -q` e `docker compose --profile loadtest config -q` OK.
- `docker compose --profile full config | grep -E '0\.0\.0\.0'` não retorna portas publicadas em 0.0.0.0 (o `host_ip` deve ser 127.0.0.1).
- Lista de serviços por perfil confere com a Decisão Global 4 (`docker compose config --services` com e sem perfis).
~~~

### TAREFA S0.T3 — Validador estático `scripts/validate.sh`
- **id:** S0.T3
- **onda:** 1
- **depende_de:** []
- **arquivos:** `scripts/validate.sh`, `scripts/lib/common.sh`
- **prompt:**

~~~text
TAREFA S0.T3 — Crie o validador estático único do repositório, usado por todas as seções seguintes e pelo CI.

`scripts/lib/common.sh` (bash, `set -euo pipefail` fica nos scripts chamadores): funções `log_info`, `log_ok`, `log_fail`, `log_skip` (com cores só se stdout for TTY), `require_cmd <cmd>`, `repo_root` (diretório raiz a partir do script), `wait_http <url> <timeout_s> [esperado_regex]` (loop com curl -fsS), `img <chave>` que devolve a imagem pinada lendo o compose (`docker compose config --format json | jq`) para que versões fiquem em um só lugar, e contadores PASS/FAIL com `summary_and_exit`.

`scripts/validate.sh`: executa CADA validação SOMENTE se o(s) arquivo(s) alvo existir(em); caso contrário imprime SKIP. Nunca sobe a stack. Validações:
1. compose: `docker compose config -q` para: base, `--profile full`, `--profile loadtest`, `-f compose.yaml -f compose.prod.yaml`, `-f compose.yaml -f compose.prod-lite.yaml`. Falha se houver porta publicada com host_ip vazio ou 0.0.0.0 no perfil base/full.
2. otel-collector: `validate --config` para cada `config/otel-collector/*.yaml` (passe envs dummy necessárias com -e).
3. prometheus: `promtool check config` (o prometheus.yml referencia rules e file_sd; monte config/prometheus inteiro); `promtool check rules config/prometheus/rules/*.yml`; `promtool test rules config/prometheus/tests/*.yml`.
4. loki: `-verify-config` com expand-env.
5. tempo: tente `-config.verify` (se a flag não existir na versão, faça o container subir por 10s com `--rm` em rede isolada, sem portas publicadas, e verifique que não saiu com erro; documente no script).
6. pyroscope: mesma estratégia do tempo (procure flag de verificação no `--help`).
7. alloy: `alloy fmt` (sintaxe) no config.alloy.
8. blackbox: `--config.check`.
9. grafana: todo JSON em config/grafana/provisioning/dashboards/json é válido (`jq empty`), tem `uid` começando com `atelie-`, `title`, sem `id` numérico diferente de null, e sem UIDs duplicados; todo YAML em provisioning é parseável (yq).
10. shellcheck em scripts/*.sh e scripts/lib/*.sh via `docker run --rm koalaman/shellcheck:stable` (se docker indisponível, SKIP).
11. LGPD estático: grep por padrões de CPF/e-mail/JWT reais nos arquivos versionados; permitir apenas os fictícios das Decisões Globais (123.456.789-09, *@example.com, eyFAKE).
12. segredos: falha se existir `.env` rastreado pelo git ou valores não vazios em chaves *_SECRET/*_PASSWORD/*_TOKEN do .env.example diferentes de `change-me`/vazio.
Saída: tabela final com PASS/FAIL/SKIP por item; exit 1 se qualquer FAIL. Flags: `--only <item>` e `--quiet`.
Se o Docker não estiver disponível, os itens dependentes de imagem viram SKIP com aviso (exit 0 apenas se nada falhou).

Critérios de aceite:
- `bash -n` nos dois arquivos OK; shellcheck sem erros (warnings justificados com disable inline comentado).
- Rodar `scripts/validate.sh` agora (repositório quase vazio) termina com exit 0 e majoritariamente SKIP.
~~~

### REVISÃO S0.R — Fundação
- **modelo:** opus / medium
- **prompt:**

~~~text
REVISÃO DA SEÇÃO S0 — Fundação do repositório e Compose.

Checklist obrigatório:
1. Árvore de diretórios conforme a árvore-alvo; .gitignore protege .env, targets reais e .claude/batch-runs/.
2. `.env.example` contém todas as variáveis da Decisão Global 8; compose usa apenas essas variáveis (procure `${` no compose e cruze).
3. `docker compose config -q` OK em: base, --profile full, --profile loadtest. `docker compose config --services` por perfil bate com a Decisão Global 4.
4. Nenhuma porta publicada fora de 127.0.0.1; a porta 4317 do Tempo NÃO está publicada.
5. Todas as imagens pinadas existem: `docker manifest inspect` em cada uma (registre a saída resumida). docs/VERSIONS.md coerente com o compose.
6. `scripts/validate.sh` roda com exit 0; shellcheck limpo.
7. `make help`, `make -n up-full`, `make -n down` coerentes.
8. AGENT_INTEGRATION_SPEC.md é espelho fiel do spec.
Testes dinâmicos: suba apenas `docker compose up -d prometheus grafana` com um provisioning vazio para garantir que as imagens e mounts funcionam (os configs de outros componentes ainda não existem — não suba esses). Verifique `curl -fsS http://127.0.0.1:9090/-/ready` (pode falhar se prometheus.yml ainda não existir: nesse caso pule e registre) e `curl -fsS http://127.0.0.1:3000/api/health`. Derrube tudo ao final.
~~~

---

## SEÇÃO S1 — Pipeline de ingestão (OTel Collector + LGPD)

**Objetivo:** collector dev e prod com redação LGPD, roteamento traces→Tempo, logs→Loki, métricas→Prometheus, e fixtures de teste LGPD.
**Pré-requisitos:** S0 aprovada.

### TAREFA S1.T1 — `otel-collector.dev.yaml` com redação LGPD
- **id:** S1.T1
- **onda:** 1
- **depende_de:** []
- **arquivos:** `config/otel-collector/otel-collector.dev.yaml`
- **prompt:**

~~~text
TAREFA S1.T1 — Configuração DEV do OpenTelemetry Collector Contrib 0.123.0.

Leia o spec §1–§6 e o plano §3.2 e §6.2. Escreva config/otel-collector/otel-collector.dev.yaml:

extensions: health_check (endpoint 0.0.0.0:13133).
receivers: otlp com grpc (0.0.0.0:4317) e http (0.0.0.0:4318, com CORS permitindo ${env:ATELIE_WEB_ORIGIN} caso algum front envie OTLP direto — default seguro).
processors (nesta ordem nos pipelines):
 1. memory_limiter: check_interval 1s, limit_mib ${env:OTELCOL_MEMORY_LIMIT_MIB}, spike_limit_mib ~20% do limite (calcule fixo para o default 200 e comente).
 2. resource/defaults: `insert` (só se ausente) service.namespace=atelie-digital e deployment.environment.name=${env:OBS_ENV}; também espelhe deployment.environment a partir de deployment.environment.name quando ausente (transform OTTL em resource). NUNCA sobrescreva valores enviados pela aplicação.
 3. attributes/strip-sensitive (ou transform): REMOVER atributos de span/log cujas chaves sejam (case-insensitive) authorization, cookie, set-cookie, x-webhook-secret, x-webhook-signature, http.request.header.authorization, http.request.header.cookie, http.request.header.x-webhook-secret, http.request.header.x-webhook-signature e quaisquer chaves contendo token, secret, password, api_key, apikey (use delete_matching_keys com regex em OTTL).
 4. transform/lgpd: mascarar com replace_pattern / replace_all_patterns, em: corpo de log (log.body string), atributos de log, atributos de span, nome de span NÃO (não altere span.name), eventos de span (exception.message). Padrões:
    - CPF: \b\d{3}\.?\d{3}\.?\d{3}-?\d{2}\b → "***.***.***-**"
    - CNPJ: \b\d{2}\.?\d{3}\.?\d{3}/?\d{4}-?\d{2}\b → "**.***.***/****-**"
    - E-mail: [A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,} → "[email-redacted]"
    - Bearer: (?i)bearer\s+[A-Za-z0-9\-._~+/]+=* → "Bearer [redacted]"
    - JWT solto: eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+ → "[jwt-redacted]"
    Atenção: ordem CNPJ antes de CPF; não mascarar trace_id/span_id (32/16 hex não casam com os padrões, mas confira); use `error_mode: ignore`. Inclua também a fixture fictícia "eyFAKE.TOKEN.123" no padrão Bearer (é sempre precedida de "Bearer " nos testes).
 5. batch (send_batch_size 8192, timeout 2s).
exporters:
 - otlp/tempo: endpoint tempo:4317, tls insecure.
 - otlphttp/loki: endpoint http://loki:3100/otlp (Loki 3 ingere OTLP nativo; NÃO use o exporter `loki`, que é deprecado).
 - prometheusremotewrite: endpoint http://prometheus:9090/api/v1/write, resource_to_telemetry_conversion desabilitado (cardinalidade; o target_info carrega os resource attrs), add_metric_suffixes true.
 - debug: verbosity basic (só ligado no pipeline se ${env:OTELCOL_DEBUG} — se condicional não for viável, deixe fora dos pipelines e comente como habilitar).
service:
 - pipelines traces, metrics, logs com os processadores acima (metrics não precisa de transform/lgpd sobre corpo, mas aplique strip-sensitive nos atributos de datapoint).
 - telemetry: logs level info; metrics via `readers: - pull: exporter: prometheus: host 0.0.0.0, port 8888` (formato da 0.123; confira com o validador).
Sampling em dev: 100% (sem tail_sampling).

Critérios de aceite:
- `docker run --rm -e OTELCOL_MEMORY_LIMIT_MIB=200 -e OBS_ENV=dev -e ATELIE_WEB_ORIGIN=http://localhost:5173 -v "$PWD/config/otel-collector:/cfg:ro" otel/opentelemetry-collector-contrib:0.123.0 validate --config=/cfg/otel-collector.dev.yaml` → OK.
- Comentário no topo do arquivo listando quais campos são mascarados e lembrando que a responsabilidade primária de não vazar PII é da aplicação (spec §5.2).
~~~

### TAREFA S1.T2 — Fixtures e teste LGPD (`scripts/test-lgpd.sh`)
- **id:** S1.T2
- **onda:** 1
- **depende_de:** []
- **arquivos:** `tests/lgpd/`, `scripts/test-lgpd.sh`
- **prompt:**

~~~text
TAREFA S1.T2 — Teste de conformidade LGPD de ponta a ponta (spec §10 último item). O script será executado pelo revisor com a stack de pé; você só escreve e valida estaticamente.

1. tests/lgpd/log.json.tmpl: payload OTLP/HTTP JSON (resourceLogs) de um log com service.name=lgpd-test, service.namespace=atelie-digital, deployment.environment.name=dev, service.instance.id=lgpd-1; body contendo "cliente CPF 123.456.789-09 email fulano@example.com auth Bearer eyFAKE.TOKEN.123 cnpj 12.345.678/0001-95"; atributos: user.email=fulano@example.com, http.request.header.authorization="Bearer eyFAKE.TOKEN.123", cpf="12345678909", e um atributo inofensivo checkout_id=<uuid fixo>. traceId/spanId como placeholders __TRACE_ID__/__SPAN_ID__ e timeUnixNano __TS__.
2. tests/lgpd/trace.json.tmpl: resourceSpans com 1 span (mesmo trace/span) cujo atributo `http.request.header.authorization` e `enduser.email` contenham os fictícios, e um evento `exception` com exception.message contendo o CPF fictício.
3. scripts/test-lgpd.sh (usa scripts/lib/common.sh; requer curl, jq, openssl ou od para gerar IDs):
   - gera trace_id (32 hex) e span_id (16 hex) aleatórios, preenche os templates, envia para http://127.0.0.1:4318/v1/logs e /v1/traces (variáveis OTLP_HTTP_URL, LOKI_URL=http://127.0.0.1:3100, TEMPO_URL=http://127.0.0.1:3200 sobrescrevíveis).
   - espera até 60s: Loki `GET /loki/api/v1/query_range` com `{service_name="lgpd-test"}` filtrando pelo trace_id (structured metadata: `| trace_id="<id>"`) e Tempo `GET /api/traces/<trace_id>`.
   - ASSERTS (cada um PASS/FAIL): log encontrado; trace encontrado; nenhuma ocorrência de "123.456.789-09", "12345678909", "fulano@example.com", "eyFAKE.TOKEN.123", "12.345.678/0001-95" no JSON bruto retornado por Loki e Tempo; atributo authorization ausente no span; checkout_id PRESERVADO (prova de que a redação não é destrutiva demais); trace_id do log == trace_id enviado (correlação).
   - exit 1 se qualquer FAIL; imprime resumo.
4. tests/lgpd/README.md: o que o teste prova e como rodar (`make up && make lgpd`).

Critérios de aceite: `bash -n` + shellcheck OK; `jq` valida os templates após substituição de placeholders com valores dummy (faça isso no próprio script com um modo `--dry-run` que só renderiza e valida os payloads, e rode-o).
~~~

### TAREFA S1.T3 — `otel-collector.prod.yaml` com tail sampling
- **id:** S1.T3
- **onda:** 2
- **depende_de:** [S1.T1]
- **arquivos:** `config/otel-collector/otel-collector.prod.yaml`
- **prompt:**

~~~text
TAREFA S1.T3 — Configuração PROD do collector. Parta de config/otel-collector/otel-collector.dev.yaml (já existe; NÃO o altere) e produza otel-collector.prod.yaml idêntico em receivers/exporters/redação LGPD, com as diferenças:
1. receivers.otlp.http: CORS removido (em prod o front fala com Alloy/Faro, não com o collector).
2. memory_limiter calculado para o limite de 512 MiB do plano §7.2 (limit_mib via env, default documentado 400; spike 80).
3. tail_sampling (antes do batch, somente no pipeline de traces) — plano §10 Prompt A:
   - decision_wait 10s, num_traces 50000, expected_new_traces_per_sec 100.
   - Políticas (OR): errors (status_code ERROR), http_5xx (numeric_attribute http.response.status_code 500–599), latency > 1500ms, rotas críticas 100% (string_attribute http.route com regex para /api/orders/checkouts.*, /api/orders/webhooks.*, /api/accounts/webhooks.*, /api/accounts/stores/.*/withdrawals.*), messaging/jobs 100% (span kind CONSUMER/PRODUCER via ottl_condition, ou atributo messaging.system existente), demais tráfego probabilístico 15%.
   - Comente que tail sampling exige que todos os spans do trace cheguem à MESMA instância do collector (ok com 1 réplica; para escalar, load-balancing exporter).
4. Debug exporter ausente; telemetry logs level warn.
5. Comentário no topo: o que muda em relação ao dev e por quê.
Critério de aceite: `validate --config` OK (mesmo comando da S1.T1, trocando o arquivo).
~~~

### REVISÃO S1.R — Pipeline de ingestão
- **modelo:** opus / medium
- **prompt:**

~~~text
REVISÃO DA SEÇÃO S1 — OTel Collector e LGPD.

Atenção: Loki, Tempo e Prometheus ainda não têm configuração própria (vêm na S2). Para o teste dinâmico, use configs MÍNIMOS TEMPORÁRIOS fora do repositório (em {{RUN_DIR}}/tmp/) montados via um arquivo compose override temporário em {{RUN_DIR}}/tmp/compose.s1.yaml — ou, se a S2 já existir por algum motivo, os reais. Não versione esses temporários.

Checklist obrigatório:
1. Ambos os configs passam em `validate`. Pipelines conferem: traces→otlp/tempo, logs→otlphttp/loki, metrics→prometheusremotewrite.
2. resource/defaults nunca sobrescreve atributos enviados (teste: envie service.namespace=outro e confira que permanece).
3. Redação: rode scripts/test-lgpd.sh com a stack mínima de pé → todos PASS. Se algum padrão vazar, corrija o transform.
4. Falsos positivos: envie um log com trace_id, UUIDs e um número de pedido "PED-2026-000123" e confira que nada disso foi mascarado.
5. tail_sampling (prod): suba o collector com OTELCOL_CONFIG=otel-collector.prod.yaml e use telemetrygen (imagem da Decisão Global 6, na rede atelie-observability-net) para enviar ~200 traces OK e ~20 com status error; confira no Tempo que todos os de erro chegaram e que os OK foram amostrados (~15%, tolerância ampla). Registre os números.
6. Métricas do próprio collector disponíveis em otel-collector:8888/metrics (curl de dentro da rede, ex.: `docker run --rm --network atelie-observability-net curlimages/curl ...`).
7. Health check em :13133 responde.
~~~

---

## SEÇÃO S2 — Backends de armazenamento (Prometheus, Loki, Tempo, Pyroscope)

**Objetivo:** configs dos quatro backends com retenções por ambiente, metrics generator do Tempo e scrape configs preparados para serviços futuros.
**Pré-requisitos:** S1 aprovada.

### TAREFA S2.T1 — Prometheus: `prometheus.yml` e targets por arquivo
- **id:** S2.T1
- **onda:** 1
- **depende_de:** []
- **arquivos:** `config/prometheus/prometheus.yml`, `config/prometheus/targets/*.yml.example`, `config/prometheus/targets/README.md`, `config/prometheus/rules/.gitkeep`, `config/prometheus/tests/.gitkeep`
- **prompt:**

~~~text
TAREFA S2.T1 — Configure o Prometheus v3.3.0 (spec §1, §7, §9; plano §3.2, §4.1, §7.3).

prometheus.yml:
- global: scrape_interval 15s, evaluation_interval 15s, external_labels {cluster: atelie, environment: ${OBS_ENV}} — ATENÇÃO: Prometheus não expande env no arquivo; use valores fixos `environment: dev` e documente que compose.prod.yaml sobrescreve via flag/arquivo, OU deixe sem external_labels de ambiente e explique. Escolha a opção mais simples e registre.
- rule_files: /etc/prometheus/rules/*.yml
- scrape_configs (job_name entre parênteses):
  * self (prometheus) localhost:9090
  * otel-collector (otel-collector:8888)
  * loki (loki:3100), tempo (tempo:3200), grafana (grafana:3000), pyroscope (pyroscope:4040), alloy (alloy:12345) — os que não estiverem de pé ficam down; aceitável.
  * cadvisor (cadvisor:8080), node-exporter (node-exporter:9100), postgres-exporter (postgres-exporter:9187), redis-exporter (redis-exporter:9121).
  * atelie-core: dns_sd_configs names [atelie-core], type A, port 8081, metrics_path /actuator/prometheus; relabel `instance` para `<ip>:8081` e label `service_name=atelie-core`.
  * atelie-worker: idem com names [atelie-worker] — réplicas aparecem como instâncias distintas (spec §6.3, §8.5).
  * rabbitmq: file_sd targets/rabbitmq.yml (porta 15692; metrics_path /metrics; também um segundo job rabbitmq-detailed em /metrics/detailed?family=queue_coarse_metrics para profundidade de fila por fila — necessário para `rabbitmq_queue_messages_ready`/`unacked` por fila, spec §8.5).
  * keycloak: file_sd targets/keycloak.yml, metrics_path /metrics (porta 9000).
  * minio: file_sd targets/minio.yml, metrics_path /minio/v2/metrics/cluster.
  * services-generic: file_sd targets/services.yml — para futuros microsserviços não-JVM; os labels do arquivo definem metrics_path via `__metrics_path__`.
  * blackbox-http: file_sd targets/blackbox-http.yml, metrics_path /probe, params module [http_2xx], relabel padrão do blackbox (__address__→__param_target, instance=target, __address__=blackbox-exporter:9115). Repita para blackbox-health (module http_health_up, targets/blackbox-health.yml) e blackbox-tls (module tls_expiry, targets/blackbox-tls.yml).
  * file_sd refresh_interval 30s em todos (adicionar arquivo = alvo novo sem restart).
- Em TODOS os jobs, um metric_relabel_configs de proteção de cardinalidade que DROPA labels proibidos pelo spec §6.2 se aparecerem (labeldrop regex `(user_id|actor_id|keycloak_id|account_id|store_id|product_id|checkout_id|order_id|payment_id|webhook_event_id|cpf|email|ip)`). Defina uma âncora YAML para não repetir.
- targets/*.yml.example: um por arquivo file_sd acima, com 1 alvo de exemplo comentado e labels sugeridos (service_name, env). Ex.: rabbitmq.yml.example com `rabbitmq:15692`.
- targets/README.md: como ativar (copiar .example → .yml), formato, e que o Prometheus recarrega sozinho.
- Para que `promtool check config` passe sem os .yml reais, confirme que file_sd com arquivo inexistente é aceito (é, apenas loga). Se não for, documente.

Critério de aceite: `promtool check config` OK (comando das Regras de Execução).
~~~

### TAREFA S2.T2 — Loki
- **id:** S2.T2
- **onda:** 1
- **depende_de:** []
- **arquivos:** `config/loki/loki-config.yaml`
- **prompt:**

~~~text
TAREFA S2.T2 — Loki 3.5.0 single-binary (plano §3.2, §6.3).

- auth_enabled false; server http 3100, grpc 9096, log_level info.
- common: path_prefix /loki, storage filesystem (chunks/rules), replication_factor 1, ring kvstore inmemory.
- schema_config: from 2024-01-01, store tsdb, object_store filesystem, schema v13, index prefix index_, period 24h.
- limits_config: retention_period ${LOKI_RETENTION_PERIOD:-72h}; allow_structured_metadata true; volume_enabled true; ingestion_rate_mb 8, burst 16; max_label_names_per_series 15; reject_old_samples true, 168h.
- otlp_config (em limits_config): índice SOMENTE para resource attributes de baixa cardinalidade: service.name, service.namespace, deployment.environment, deployment.environment.name. Todo o resto (inclusive service.instance.id, trace_id, span_id, atributos de log) como structured metadata. Comente o porquê (cardinalidade do índice).
- compactor: working_directory /loki/compactor, retention_enabled true, delete_request_store filesystem, compaction_interval 10m.
- pattern_ingester enabled (para Explore Logs/Drilldown no Grafana 12), query_range cache embutido pequeno (100MB).
- analytics reporting_enabled false.
Critério de aceite: `-verify-config` OK com expand-env (comando nas Regras de Execução, exporte LOKI_RETENTION_PERIOD=72h no docker run com -e).
~~~

### TAREFA S2.T3 — Tempo com metrics generator
- **id:** S2.T3
- **onda:** 1
- **depende_de:** []
- **arquivos:** `config/tempo/tempo-config.yaml`
- **prompt:**

~~~text
TAREFA S2.T3 — Tempo 2.7.2 single-binary (plano §3.2, §4; spec §1).

- server http_listen_port 3200.
- distributor receivers otlp: grpc 0.0.0.0:4317 e http 0.0.0.0:4318 (apenas rede interna).
- ingester: max_block_duration 5m.
- compactor: compaction block_retention ${TEMPO_BLOCK_RETENTION:-72h}.
- storage.trace: backend local, wal path /var/tempo/wal, local path /var/tempo/blocks.
- metrics_generator: registry external_labels {source: tempo}; storage path /var/tempo/generator/wal com remote_write para http://prometheus:9090/api/v1/write com send_exemplars true; traces_storage path /var/tempo/generator/traces; processor.service_graphs (dimensions: [deployment.environment.name]); processor.span_metrics (dimensions: [http.request.method, http.route, http.response.status_code, messaging.system, messaging.destination.name] — NUNCA IDs; enable_target_info true); processor.local_blocks (filter_server_spans false, flush_to_storage true) para TraceQL metrics.
- overrides.defaults.metrics_generator.processors: [service-graphs, span-metrics, local-blocks].
- query_frontend search duration_slo 5s; trace_by_id duration_slo 5s.
- usage_report reporting_enabled false.
Comente que as dimensões de span-metrics são labels Prometheus e, portanto, sujeitas à regra de cardinalidade do spec §6.2.
Critério de aceite: validar o YAML com yq e tentar `docker run --rm -v "$PWD/config/tempo:/etc/tempo:ro" -e TEMPO_BLOCK_RETENTION=72h grafana/tempo:2.7.2 -config.file=/etc/tempo/tempo-config.yaml -config.expand-env=true -config.verify` (se a flag não existir, rode o container por ~10s sem portas publicadas e confira nos logs que não há erro de parse; registre o método).
~~~

### TAREFA S2.T4 — Pyroscope
- **id:** S2.T4
- **onda:** 1
- **depende_de:** []
- **arquivos:** `config/pyroscope/pyroscope-config.yaml`
- **prompt:**

~~~text
TAREFA S2.T4 — Grafana Pyroscope 1.13.0 single-binary (plano §3.2, §6.3; spec §1, §8.1 item 7).
- server http 4040; storage filesystem em /data; self_profiling desabilitado (economia de recursos) — comente.
- limits: compactor_blocks_retention_period ${PYROSCOPE_RETENTION_PERIOD:-72h}; ingestion_rate_mb 4; max_label_names_per_series 30.
- analytics reporting_enabled false.
- Comente no topo: aplicações enviam para http://pyroscope:4040 com application name = service.name canônico (spec §2/§3).
Critério de aceite: YAML válido (yq) e verificação no container como na S2.T3 (procure no `--help` a flag de verificação; senão, subida curta sem portas). Registre o método.
~~~

### REVISÃO S2.R — Backends
- **modelo:** opus / medium
- **prompt:**

~~~text
REVISÃO DA SEÇÃO S2 — Prometheus, Loki, Tempo, Pyroscope.

Checklist obrigatório:
1. Validações estáticas da S2 OK via scripts/validate.sh.
2. `make up` (core) + `docker compose --profile profiling up -d pyroscope`. Todos ficam de pé por 2 minutos sem restart (`docker compose ps`, `docker inspect -f '{{.RestartCount}}'`).
3. Readiness: prometheus /-/ready, loki /ready, tempo /ready, pyroscope /ready (porta 127.0.0.1).
4. Prometheus /api/v1/targets: self, otel-collector, loki, tempo, grafana, pyroscope com health "up". Jobs de serviços futuros sem alvo é esperado.
5. Envie traces com telemetrygen (na rede atelie-observability-net, para otel-collector:4317, --otlp-insecure, --traces 50, --service lgpd-free-test) e verifique: (a) trace consultável no Tempo (/api/search?tags=service.name%3Dlgpd-free-test); (b) após ~1 min, `traces_spanmetrics_calls_total` e `traces_service_graph_request_total` (ou nomes equivalentes da versão) existem no Prometheus; (c) labels das span metrics não contêm IDs.
6. Envie logs com telemetrygen (--logs) e verifique no Loki que `service_name` é label e `service_instance_id`/`trace_id` são structured metadata (GET /loki/api/v1/labels não deve listar trace_id).
7. Envie métricas com telemetrygen (--metrics) e verifique chegada via remote write.
8. Rode scripts/test-lgpd.sh agora com os backends reais → todos PASS.
9. Crie temporariamente config/prometheus/targets/services.yml com um alvo fake, confirme que aparece em /api/v1/targets em ≤45s sem restart, e APAGUE o arquivo.
~~~

---

## SEÇÃO S3 — Grafana: autenticação, datasources correlacionados e provisionamento

**Objetivo:** Grafana provisionado com correlação completa Logs↔Traces↔Métricas↔Profiles e OIDC Keycloak alternável.
**Pré-requisitos:** S2 aprovada.

### TAREFA S3.T1 — `grafana.ini`, OIDC Keycloak e doc do client
- **id:** S3.T1
- **onda:** 1
- **depende_de:** []
- **arquivos:** `config/grafana/grafana.ini`, `docs/keycloak-client.md`
- **prompt:**

~~~text
TAREFA S3.T1 — Configuração do Grafana 12.0.0 (plano §6.1).

grafana.ini (use $__env{VAR} para variáveis):
- [server] root_url = $__env{GRAFANA_ROOT_URL}; enable_gzip true.
- [security] disable_initial_admin_creation false; cookie_secure (true quando root_url https — documente que em prod é sobrescrito por env GF_SECURITY_COOKIE_SECURE=true); cookie_samesite lax; content_security_policy true; strict_transport_security em prod via env; disable_gravatar true; x_content_type_options; x_xss_protection.
- [users] allow_sign_up false; allow_org_create false; default_theme system.
- [auth.anonymous] enabled false. [auth.basic] enabled true (desligável em prod).
- [auth] disable_login_form = false (comente: em prod com OIDC, setar GF_AUTH_DISABLE_LOGIN_FORM=true via override).
- [auth.generic_oauth]: enabled = $__env{GRAFANA_OIDC_ENABLED}; name Keycloak; client_id/secret de env; scopes openid email profile roles; auth_url = $__env{KEYCLOAK_PUBLIC_URL}/realms/$__env{KEYCLOAK_REALM}/protocol/openid-connect/auth; token_url e api_url usando KEYCLOAK_URL (rede interna); role_attribute_path = contains(realm_access.roles[*], 'ADMIN') && 'Admin' || ''; role_attribute_strict true; allow_assign_grafana_admin false; use_pkce true; login_attribute_path preferred_username; email_attribute_path email; signout_redirect_url para o logout do Keycloak.
- [analytics] reporting_enabled false, check_for_updates false, check_for_plugin_updates false.
- [feature_toggles]: habilite o que for necessário para correlações trace↔profile se a versão exigir (verifique; não habilite nada experimental sem necessidade).
- [unified_alerting] enabled true; [alerting] enabled false (se a chave ainda existir na v12; senão omita).
- [log] mode console, level info; [log.console] format json (logs do próprio Grafana em JSON).
- [plugins] sem instalação de plugins de terceiros.

docs/keycloak-client.md: passo a passo para criar o client confidencial `atelie-observability` no realm `atelie` (redirect URI https://<GRAFANA_HOST>/login/generic_oauth e http://localhost:3000/login/generic_oauth em dev, web origins, mapper de realm roles no token), snippet JSON para incluir em realm-atelie-dev.json/realm-atelie-prod.json do repositório Atelie-Digital (sem segredo real), variáveis .env necessárias e como testar (usuário com e sem role ADMIN). Deixe claro que esta integração será aplicada quando os outros serviços forem conectados.

Critério de aceite: rode um grafana descartável sem publicar portas: `docker run --rm -d --name gf-check -v "$PWD/config/grafana/grafana.ini:/etc/grafana/grafana.ini:ro" -e GRAFANA_ROOT_URL=http://localhost:3000 -e GRAFANA_OIDC_ENABLED=false -e KEYCLOAK_PUBLIC_URL=http://localhost:8080 -e KEYCLOAK_URL=http://keycloak:8080 -e KEYCLOAK_REALM=atelie -e GRAFANA_OIDC_CLIENT_ID=x -e GRAFANA_OIDC_CLIENT_SECRET=x grafana/grafana:12.0.0`, espere 15s, `docker logs gf-check` sem erros de config, `docker exec gf-check wget -qO- http://localhost:3000/api/health`, depois `docker rm -f gf-check`.
~~~

### TAREFA S3.T2 — Datasources com correlação cruzada
- **id:** S3.T2
- **onda:** 1
- **depende_de:** []
- **arquivos:** `config/grafana/provisioning/datasources/datasources.yaml`
- **prompt:**

~~~text
TAREFA S3.T2 — Datasources provisionados (spec §5.1 nota de correlação; plano §3.2, §10 Prompt A). UIDs fixos da Decisão Global 10. apiVersion 1, `deleteDatasources` não necessário, `editable: false`.

1. Prometheus (uid prometheus, default true, url http://prometheus:9090): jsonData httpMethod POST, prometheusType Prometheus, timeInterval 15s, exemplarTraceIdDestinations [{name: trace_id, datasourceUid: tempo}], incrementalQuerying true.
2. Loki (uid loki, url http://loki:3100): derivedFields:
   a) name TraceID, matcherType label, matcherRegex trace_id, datasourceUid tempo, url '${__value.raw}', urlDisplayLabel "Ver trace" — para logs OTLP onde trace_id é structured metadata.
   b) name TraceIDJson, matcherType regex, matcherRegex '"trace_id"\s*:\s*"([0-9a-f]{32})"', datasourceUid tempo — fallback para logs JSON no corpo (spec §5.1).
   maxLines 1000.
3. Tempo (uid tempo, url http://tempo:3200):
   - tracesToLogsV2: datasourceUid loki, spanStartTimeShift -5m, spanEndTimeShift 5m, filterByTraceID true, filterBySpanID false, customQuery false, tags [{key: service.name, value: service_name}].
   - tracesToMetrics: datasourceUid prometheus, tags [{key: service.name, value: service}], queries: "Taxa de requisições" sum(rate(traces_spanmetrics_calls_total{$$__tags}[5m])) e "p95" com histogram_quantile sobre traces_spanmetrics_latency_bucket (ATENÇÃO ao escape de $ em provisioning: use $$ quando necessário e verifique o que a versão espera).
   - tracesToProfiles: datasourceUid pyroscope, tags [{key: service.name, value: service_name}], profileTypeId process_cpu:cpu:nanoseconds:cpu:nanoseconds, customQuery false.
   - serviceMap: datasourceUid prometheus. nodeGraph enabled true. search hide false. lokiSearch datasourceUid loki. traceQuery timeShiftEnabled true, spanStartTimeShift 1h, spanEndTimeShift -1h. streamingEnabled search/metrics true.
4. Pyroscope (uid pyroscope, type grafana-pyroscope-datasource, url http://pyroscope:4040).
Comentários explicando cada correlação em 1 linha.

Critério de aceite: YAML válido (yq); rode um grafana descartável (mesmo padrão da S3.T1, sem portas) montando só este diretório de provisioning e confira nos logs que os 4 datasources foram provisionados sem erro (`docker logs` → "inserting datasource" ou equivalente, sem "error").
~~~

### TAREFA S3.T3 — Provider de dashboards e dashboard 00 (saúde da stack)
- **id:** S3.T3
- **onda:** 1
- **depende_de:** []
- **arquivos:** `config/grafana/provisioning/dashboards/dashboards.yaml`, `config/grafana/provisioning/dashboards/json/00-observability-self.json`
- **prompt:**

~~~text
TAREFA S3.T3 — Provisionamento de dashboards.

1. dashboards.yaml: provider "atelie" (orgId 1, type file, disableDeletion true, allowUiUpdates false, updateIntervalSeconds 30, options.path /etc/grafana/provisioning/dashboards/json, foldersFromFilesStructure false), pasta "Ateliê Digital".
2. 00-observability-self.json (uid atelie-00, título "00 · Saúde da Observabilidade", tags [atelie, observability], schemaVersion compatível com Grafana 12 (39+), refresh 30s, time now-1h, datasources referenciados por {type, uid} fixos — NUNCA por nome nem ${DS_...}):
   Linha "Stack": stat `up` por job (self, otel-collector, loki, tempo, grafana, pyroscope, alloy) com mapeamento 0=DOWN vermelho / 1=UP verde.
   Linha "Ingestão (OTel Collector)": taxa de spans/logs/metric points aceitos e recusados (otelcol_receiver_accepted_spans, otelcol_receiver_refused_spans, *_log_records, *_metric_points — confira sufixos _total da versão), falhas de envio por exporter (otelcol_exporter_send_failed_*), uso de memória (otelcol_process_memory_rss), fila do exporter (otelcol_exporter_queue_size).
   Linha "Backends": Prometheus séries na head (prometheus_tsdb_head_series), amostras ingeridas/s; Loki bytes recebidos/s (loki_distributor_bytes_received_total); Tempo spans recebidos/s (tempo_distributor_spans_received_total); remote write com falha (prometheus_remote_storage_* se existir no receptor ou tempo_metrics_generator_*).
   Linha "Correlação": painel de logs Loki `{service_namespace="atelie-digital"}` (últimos 50) e painel de tabela Tempo com busca TraceQL `{resource.service.namespace="atelie-digital"}`.
   Variável de template `env` (label deployment_environment_name, via label_values em target_info, includeAll).
Critério de aceite: `jq empty` OK; uid/título conforme; sem campo "id" numérico; `scripts/validate.sh --only grafana` PASS.
~~~

### REVISÃO S3.R — Grafana
- **modelo:** opus / medium
- **prompt:**

~~~text
REVISÃO DA SEÇÃO S3 — Grafana.

Checklist obrigatório:
1. `make up` (core) + profiling. Grafana sobe sem erros de provisioning (`docker compose logs grafana | grep -iE 'error|fail'` → nada relevante).
2. Login anônimo bloqueado: `curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:3000/api/dashboards/uid/atelie-00` → 401 sem credencial.
3. Com basic auth admin: GET /api/datasources lista os 4 UIDs; GET /api/datasources/uid/<uid>/health → OK para prometheus, loki, tempo, pyroscope.
4. Dashboard atelie-00 carregado (GET /api/dashboards/uid/atelie-00) e suas queries PromQL executam sem erro no Prometheus (extraia exprs com jq e chame /api/v1/query; `$__rate_interval`→5m, variáveis→.*).
5. Correlação: gere um trace + log correlacionado (scripts/test-lgpd.sh serve) e verifique via API do Grafana (/api/ds/query) que (a) a query Loki retorna o log e o campo trace_id está presente como structured metadata/label utilizável pelo derived field; (b) o Tempo retorna o trace pelo id. Inspecione a jsonData do Tempo e confirme tracesToLogsV2/tracesToMetrics/tracesToProfiles/serviceMap.
6. OIDC: com GRAFANA_OIDC_ENABLED=true e valores fictícios, o Grafana sobe e /login mostra o botão "Keycloak" (grep no HTML ou /api/frontend/settings → oauth); depois volte para false. Não é necessário Keycloak real.
7. docs/keycloak-client.md coerente com grafana.ini (mesmo client_id, redirect, role ADMIN, strict).
~~~

---

## SEÇÃO S4 — Smoke test ponta a ponta e CI (DoD da Fase 0)

**Objetivo:** `scripts/smoke-test.sh` verde prova a stack inteira; CI roda validação estática + smoke.
**Pré-requisitos:** S3 aprovada.

### TAREFA S4.T1 — `scripts/smoke-test.sh`
- **id:** S4.T1
- **onda:** 1
- **depende_de:** []
- **arquivos:** `scripts/smoke-test.sh`, `tests/smoke/`
- **prompt:**

~~~text
TAREFA S4.T1 — Smoke test E2E (plano §9 Fase 0 DoD: "span, log e métrica sintéticos visíveis e correlacionados no Grafana").

scripts/smoke-test.sh (bash, usa scripts/lib/common.sh; requer curl, jq; URLs sobrescrevíveis por env, defaults 127.0.0.1):
1. Pré-checagem: readiness de otel-collector (via http://127.0.0.1:4318 aceitando POST vazio ou porta aberta), prometheus /-/ready, loki /ready, tempo /ready, grafana /api/health; pyroscope e alloy apenas se estiverem rodando (detecte com `docker compose ps --services --status running`). Timeout configurável (SMOKE_TIMEOUT=120).
2. Gera trace_id/span_id; envia via OTLP HTTP JSON (templates em tests/smoke/*.json.tmpl):
   - 1 trace com 2 spans (SERVER pai /api/smoke/{id} + CLIENT filho) de service.name=smoke-test, service.namespace=atelie-digital, service.version=0.0.0-smoke, deployment.environment.name=dev, service.instance.id=smoke-1.
   - 1 log INFO com o mesmo trace_id/span_id, corpo JSON no schema do spec §5.1 (sem PII).
   - 1 métrica Sum monotônica `atelie.smoke.ping` (labels: outcome=ok) e 1 Histogram `atelie.smoke.duration`.
3. Se pyroscope estiver de pé: envia 1 perfil no formato folded para POST /ingest?name=smoke-test{service_name="smoke-test"}&format=folded&from=..&until=.. e consulta via API de labels/series do pyroscope.
4. Asserts com polling (até SMOKE_TIMEOUT): Tempo /api/traces/<id> tem 2 spans e resource attrs obrigatórios do spec §2; Loki retorna o log com trace_id igual; Prometheus tem `atelie_smoke_ping_total` (ou nome resultante — descubra o sufixo correto) e `target_info{service_name="smoke-test"}` com service_namespace; correlação via Grafana: POST /api/ds/query no datasource tempo pelo trace id retorna dados (basic auth com GRAFANA_ADMIN_* lidos de .env se existir).
5. Executa scripts/test-lgpd.sh como etapa final (pode pular com SKIP_LGPD=1).
6. Saída: tabela PASS/FAIL e exit code; `--keep-going` para não parar no primeiro FAIL; `--json` para emitir resultado em JSON (usado pelo CI).
Critério de aceite: bash -n + shellcheck OK; um modo `--dry-run` que renderiza e valida (jq) todos os payloads, executado com sucesso.
~~~

### TAREFA S4.T2 — CI GitHub Actions
- **id:** S4.T2
- **onda:** 1
- **depende_de:** []
- **arquivos:** `.github/workflows/validate.yml`
- **prompt:**

~~~text
TAREFA S4.T2 — Workflow `.github/workflows/validate.yml`:
- gatilhos: push e pull_request; concurrency por ref com cancel-in-progress.
- job `static`: ubuntu-latest, checkout, `cp .env.example .env`, `scripts/validate.sh`.
- job `smoke` (needs static): cp .env.example .env, `docker compose --profile full up -d` exceto serviços que não funcionam em runner (cadvisor/node-exporter/postgres-exporter/redis-exporter podem ficar fora: suba core + profiling + rum explicitamente), aguarda, `scripts/smoke-test.sh --json`, em caso de falha `docker compose logs --no-color > compose-logs.txt` e upload como artifact; sempre `docker compose down -v`.
- Actions pinadas por versão maior conhecida (actions/checkout@v4, actions/upload-artifact@v4). permissions: contents: read. timeout-minutes 20.
Critério de aceite: YAML válido; se `actionlint` estiver disponível via `docker run --rm -v "$PWD:/repo" -w /repo rhysd/actionlint:latest` rode-o (imagem de lint pode ser latest — é ferramenta, não parte da stack).
~~~

### REVISÃO S4.R — Fase 0 completa
- **modelo:** opus / medium
- **prompt:**

~~~text
REVISÃO DA SEÇÃO S4 — DoD da Fase 0.

Checklist obrigatório:
1. Com stack limpa (`down -v`), `make env` (se .env não existir) + `make up` + `--profile profiling up -d`: `scripts/smoke-test.sh` → todos PASS, incluindo LGPD. Rode DUAS vezes seguidas (idempotência).
2. Teste negativo: pare o tempo (`docker compose stop tempo`) e confirme que o smoke falha com mensagem clara e exit≠0; suba de novo.
3. `--json` produz JSON válido.
4. Itens do spec §10 aplicáveis à própria stack, verificados com evidência: Identidade (resource attrs do smoke-test em traces/métricas/logs), Correlação Logs↔Traces, Métricas sem IDs nas labels, Profiling (se pyroscope de pé), Conformidade LGPD.
5. Workflow de CI: revise lógica (não precisa executar no GitHub). Os comandos do job smoke devem funcionar localmente se copiados.
6. Atualize docs/VERSIONS.md se alguma tag foi trocada nas seções anteriores (cruze com compose).
~~~

---

## SEÇÃO S5 — Infraestrutura: exporters, Blackbox e RUM (Alloy/Faro)

**Objetivo:** probes sintéticos, queries customizadas do Postgres, receptor Faro RUM e guia de habilitação da infra compartilhada.
**Pré-requisitos:** S4 aprovada.

### TAREFA S5.T1 — Blackbox Exporter
- **id:** S5.T1
- **onda:** 1
- **depende_de:** []
- **arquivos:** `config/blackbox/blackbox.yml`
- **prompt:**

~~~text
TAREFA S5.T1 — config/blackbox/blackbox.yml (spec §7, §9.3; plano §3.2) para prom/blackbox-exporter v0.26.0.
Módulos:
- http_2xx: prober http, timeout 5s, valid_status_codes [] (2xx), method GET, preferred_ip_protocol ip4, follow_redirects true, fail_if_ssl false.
- http_health_up: GET, valid_status_codes [200], fail_if_body_not_matches_regexp ['"status"\s*:\s*"UP"'] — compatível com Spring Actuator /actuator/health/readiness; aceitar também `{"status":"ok"}` de serviços não-JVM via segundo regex alternativo (regex único com alternância).
- tls_expiry: prober http com fail_if_not_ssl true e tls_config insecure_skip_verify false (a métrica probe_ssl_earliest_cert_expiry é usada em alerta < 14d).
- tcp_connect: prober tcp, timeout 5s (para checar portas de infraestrutura como RabbitMQ 5672).
Comente que readiness NÃO deve depender de terceiros (spec §7) e que os alvos ficam em config/prometheus/targets/blackbox-*.yml.
Critério de aceite: `docker run --rm -v "$PWD/config/blackbox:/config:ro" prom/blackbox-exporter:v0.26.0 --config.file=/config/blackbox.yml --config.check` OK.
~~~

### TAREFA S5.T2 — Queries Postgres e guia de habilitação da infraestrutura
- **id:** S5.T2
- **onda:** 1
- **depende_de:** []
- **arquivos:** `config/prometheus/queries/postgres-custom.yml`, `docs/integrations/infra-compartilhada.md`
- **prompt:**

~~~text
TAREFA S5.T2 — Infraestrutura compartilhada (spec §9; plano §8.4, §4.1).

1. config/prometheus/queries/postgres-custom.yml (formato de queries customizadas do postgres_exporter):
   - atelie_outbox_events: contagem por status (PENDING/PROCESSING/DONE/DEAD — use os status reais se o plano os nomear; senão generalize com GROUP BY status) de integration.outbox_event; métrica gauge com label status.
   - atelie_outbox_oldest_pending_age_seconds: idade do PENDING mais antigo (EXTRACT(EPOCH FROM now() - min(created_at))) — coalesce 0.
   - atelie_webhook_events: contagem por status em orders.webhook_events.
   - atelie_withdrawal_events: contagem por status em accounts.withdrawal_events.
   Leia docs/observability-plan.md (procure por outbox_event, webhook_events, withdrawal_events) para nomes de colunas; se não houver, use nomes plausíveis (status, created_at) e marque com comentário `# CONFIRMAR NO SCHEMA DO atelie-core`. Nenhuma label com ID (spec §6.2). Cada query com `master: true` e `cache_seconds: 15`.
2. docs/integrations/infra-compartilhada.md: para cada componente do Atelie-Digital (PostgreSQL, Redis, RabbitMQ, Keycloak, MinIO), o que habilitar (plano §8.4): usuário `obs_monitor` com `pg_monitor` + GRANT SELECT nas 3 tabelas + pg_stat_statements; rabbitmq_prometheus na 15692 + DLQ padrão `<dominio>.<fluxo>.dead`; KC_METRICS_ENABLED/KC_HEALTH_ENABLED (porta 9000); MINIO_PROMETHEUS_AUTH_TYPE=public só na rede interna; conexão à rede externa `atelie-observability-net` (snippet compose com `networks: atelie-observability-net: external: true`); qual arquivo `config/prometheus/targets/*.yml` criar em cada caso e qual variável do .env preencher (POSTGRES_EXPORTER_DSN etc.). Inclua SQL de criação do usuário de monitoramento com senha placeholder.
Critério de aceite: YAML válido (yq); nenhuma PII/segredo.
~~~

### TAREFA S5.T3 — Grafana Alloy: Faro RUM + logs stdout de infraestrutura
- **id:** S5.T3
- **onda:** 1
- **depende_de:** []
- **arquivos:** `config/alloy/config.alloy`, `tests/rum/`
- **prompt:**

~~~text
TAREFA S5.T3 — config/alloy/config.alloy para grafana/alloy v1.8.2 (spec §1 linha Frontend RUM, §8.2; plano §3.2, §6.1, §6.2 camada 3).

1. faro.receiver "atelie_web": server listen_address 0.0.0.0, listen_port 12347, cors_allowed_origins [sys.env("ATELIE_WEB_ORIGIN")], api_key sys.env("FARO_API_KEY"), max_allowed_payload_size 5MiB, rate_limiting enabled (rate 50, burst_size 100). output: logs → loki.process "faro" ; traces → otelcol.exporter.otlp "collector" (endpoint otel-collector:4317, insecure) — os traces do front passam pelo collector para receber a redação LGPD.
2. loki.process "faro": stage para adicionar labels fixos de baixa cardinalidade (service_name="atelie-web", service_namespace="atelie-digital", source="faro"), e um stage.replace com os MESMOS padrões LGPD do collector (CPF, CNPJ, e-mail, Bearer, JWT) aplicados à linha de log (defesa em profundidade, plano §6.2). Encaminha para loki.write "default" (endpoint http://loki:3100/loki/api/v1/push).
3. Coleta de stdout de containers (fallback, spec §8): discovery.docker (host unix:///var/run/docker.sock) + discovery.relabel mantendo SOMENTE containers com label `com.atelie.observability.logs=stdout` (opt-in explícito), mapeando o label do compose service para service_name; loki.source.docker → loki.process "stdout" (mesma redação LGPD + stage.json opcional para extrair level, trace_id como structured metadata) → loki.write.
4. Comentários: por que opt-in (evitar duplicar logs de quem já exporta OTLP), por que traces vão ao collector.
5. tests/rum/faro-payload.json: payload Faro mínimo e fictício (1 log, 1 measurement web-vitals LCP, 1 exception com mensagem contendo CPF fictício) + tests/rum/README.md com o curl de envio (header x-api-key e Origin).
Critério de aceite: `alloy fmt` OK (comando das Regras de Execução); se a versão permitir, `alloy run` por 10s sem portas publicadas em container descartável SEM o docker.sock não deve dar erro de sintaxe (erro de conexão com docker é aceitável — registre).
~~~

### REVISÃO S5.R — Infraestrutura e RUM
- **modelo:** opus / medium
- **prompt:**

~~~text
REVISÃO DA SEÇÃO S5 — Blackbox, exporters, Alloy/Faro.

Checklist obrigatório:
1. `make up-full` sobe tudo. Exporters sem dependência real (postgres-exporter, redis-exporter) podem ficar com alvo indisponível — confirme que NÃO entram em crash loop e que expõem a própria métrica de erro (pg_up=0, redis_up=0).
2. Blackbox: crie temporariamente targets/blackbox-health.yml apontando para http://grafana:3000/api/health (ajuste: Grafana responde {"database":"ok"} — use blackbox-http com http_2xx para ele) e targets/blackbox-tcp com tcp_connect em loki:3100 (crie job se faltar). Confirme probe_success == 1 no Prometheus. Teste http_health_up contra um mock que responde {"status":"UP"} (ex.: container temporário `docker run --rm --network atelie-observability-net --name mock-health hashicorp/http-echo -text='{"status":"UP"}' -listen=:8081`). APAGUE os targets temporários ao final.
3. cAdvisor: `container_cpu_usage_seconds_total` e `container_memory_working_set_bytes` existem com label de nome do serviço compose (se não, ajuste flags/relabel). No macOS/Docker Desktop, registre limitações.
4. Alloy: POST de tests/rum/faro-payload.json para http://127.0.0.1:12347/collect com Origin=ATELIE_WEB_ORIGIN e x-api-key correto → 2xx; sem api key → 401/403; Origin diferente → CORS negado. O log aparece no Loki com service_name="atelie-web" e o CPF fictício MASCARADO.
5. Stdout opt-in: suba um container temporário com label com.atelie.observability.logs=stdout na rede que imprima uma linha JSON com trace_id fictício; confirme no Loki. Remova-o.
6. queries do postgres: valide pelo menos o parse subindo um postgres temporário (postgres:16-alpine) na rede com as 3 tabelas criadas por um SQL mínimo de teste e um usuário pg_monitor; aponte POSTGRES_EXPORTER_DSN para ele e confirme as métricas atelie_* no Prometheus. Remova o postgres temporário e restaure o .env.
7. Prometheus /api/v1/targets: os jobs do perfil infra aparecem.
~~~

---

## SEÇÃO S6 — Regras: SLOs, teste de carga e alertas

**Objetivo:** recording rules de SLI/SLO/Error Budget e de teste de carga, testes unitários de regras, e alertas P1/P2/P3 no Grafana com contact points agnósticos.
**Pré-requisitos:** S5 aprovada.

**Contrato de nomes desta seção (usado por S6.T1, S6.T2 e S7):**
- Fonte primária de SLI HTTP: Micrometer via `/actuator/prometheus` → `http_server_requests_seconds_count` / `_bucket` com labels `uri`, `status`, `method`, `outcome`, `job`, `service_name`.
- Recording rules: `slo:sli_requests:rate5m{slo}`, `slo:sli_errors:rate5m{slo}`, `slo:sli_error:ratio_rate{5m,30m,1h,6h,1d,3d}` (uma regra por janela, ex.: `slo:sli_error:ratio_rate1h`), `slo:error_budget:remaining{slo}`, `slo:objective:ratio{slo}` (constante). `slo` ∈ {`vitrine`, `checkout`, `webhooks`, `outbox`, `carrinho`}.
- Fila/carga: `atelie:queue_depth:sum{queue}` (= ready + unacked), `atelie:queue_drained{queue}` (1 quando depth == 0), `atelie:worker_jobs:rate1m{job_type,outcome}`, `atelie:worker_job_duration:p95_5m{job_type}`, `atelie:k6_http_req_duration:p95{testid}`.

### TAREFA S6.T1 — Recording rules + testes promtool
- **id:** S6.T1
- **onda:** 1
- **depende_de:** []
- **arquivos:** `config/prometheus/rules/slo-recording.yml`, `config/prometheus/rules/load-test.yml`, `config/prometheus/tests/`
- **prompt:**

~~~text
TAREFA S6.T1 — Recording rules (plano §6.4, §9 Fase 5/6; spec §6.3, §8.5). Siga EXATAMENTE o "Contrato de nomes desta seção" no arquivo de tarefas (seção S6).

slo-recording.yml — objetivos: vitrine 99.9% (GET em uri ~ "/api/(products|stores|catalog).*"), checkout 99.5% (uri ~ "/api/orders/checkouts.*"), webhooks 99.9% (uri ~ "/api/(orders|accounts)/webhooks.*"), outbox 99.9% (erro = outbox events DEAD / total processados; use atelie_outbox_events do postgres-exporter OU métrica atelie.outbox.* da app — escolha e comente), carrinho 99.9% (uri ~ "/api/cart.*"). Erro HTTP = status=~"5..". Defina janelas 5m, 30m, 1h, 6h, 1d, 3d; error budget remanescente na janela de 30d aproximada por 3d (comente a simplificação). Use `job=~"atelie-core"` como seletor base. Ajuste os regex de rota lendo o plano (procure por rotas /api/ no observability-plan.md) e marque os incertos com `# CONFIRMAR ROTA`.
load-test.yml — regras do contrato de fila/carga: profundidade a partir de rabbitmq_queue_messages_ready + rabbitmq_queue_messages_unacked (por queue), drenada, jobs do worker a partir de atelie_worker_job_processed_total / atelie_worker_job_duration_seconds_bucket, p95 do k6 a partir de k6_http_req_duration_p95 (nome gerado pelo k6 remote write com trend stats; confirme).
Testes: config/prometheus/tests/slo-recording.test.yml e load-test.test.yml com `promtool test rules` cobrindo: ratio de erro correto com séries sintéticas (ex.: 1000 req, 5 erros → 0.005), budget remanescente, queue_drained vira 1 quando ready+unacked chega a 0.
Critério de aceite: `promtool check rules` e `promtool test rules` OK (via docker, comando das Regras de Execução adaptado).
~~~

### TAREFA S6.T2 — Alertas Grafana P1/P2/P3 e contact points
- **id:** S6.T2
- **onda:** 1
- **depende_de:** []
- **arquivos:** `config/grafana/provisioning/alerting/alert-rules.yaml`, `config/grafana/provisioning/alerting/notification-policies.yaml`, `config/grafana/provisioning/alerting/contact-points.yaml.example`, `docs/alerting.md`
- **prompt:**

~~~text
TAREFA S6.T2 — Grafana Unified Alerting provisionado (plano §6.4 — implemente TODOS os alertas P1/P2/P3 listados lá). Use os nomes do "Contrato de nomes desta seção" (seção S6 do arquivo de tarefas) para tudo que depende de recording rules.

alert-rules.yaml (apiVersion 1; groups por severidade: "atelie-p1" intervalo 1m, "atelie-p2" 1m, "atelie-p3" 5m; pasta "Ateliê Alertas"):
- cada regra: uid estável `atelie-p1-<slug>`, title em português, condition com datasource uid prometheus (query A + reduce B + threshold C no formato de provisioning do Grafana 12), for conforme o plano, labels {severity: P1|P2|P3, team: atelie, service: <serviço>}, annotations summary/description (com valor via {{ $values }}), runbook_url apontando para docs/alerting.md#<slug>.
- noDataState: OK para alertas de serviços ainda não conectados (evita ruído antes da integração) — comente; execErrState: Error.
- Burn rate rápido: slo:sli_error:ratio_rate1h > 14.4 * (1 - slo:objective:ratio) AND slo:sli_error:ratio_rate5m > 14.4 * (1 - slo:objective:ratio).
notification-policies.yaml: rota raiz para contact point "atelie-default" agrupando por [alertname, severity]; P1 group_wait 10s repeat 1h; P2 1m/4h; P3 5m/24h.
Contact points: como provisionar contact point real exige segredos, crie:
- um contact point "atelie-default" INÓCUO provisionado diretamente dentro de notification-policies.yaml ou arquivo próprio (tipo webhook para http://127.0.0.1:9/ desativado ou e-mail sem destinatário? — escolha a forma que o Grafana aceita sem falhar e que não envia nada; comente) para que o provisioning carregue sem segredos;
- contact-points.yaml.example com receptores email (ALERT_SMTP_*, ALERT_EMAIL_TO), discord (ALERT_DISCORD_WEBHOOK_URL), slack (ALERT_SLACK_WEBHOOK_URL), telegram (ALERT_TELEGRAM_BOT_TOKEN/CHAT_ID) usando $__env{...}; instrução de ativação = copiar para contact-points.yaml.
docs/alerting.md: uma âncora por alerta (slug) com: o que significa, impacto, primeiros passos de diagnóstico (links para dashboards atelie-0X), e como ativar canais.
Critério de aceite: YAML válido; grafana descartável (padrão da S3.T1, montando config/grafana/provisioning inteiro + grafana.ini) sobe sem erro de provisioning de alerting nos logs.
~~~

### REVISÃO S6.R — Regras e alertas
- **modelo:** opus / medium
- **prompt:**

~~~text
REVISÃO DA SEÇÃO S6 — SLO, carga, alertas.

Checklist obrigatório:
1. promtool check/test rules OK; Prometheus recarregado (`curl -X POST 127.0.0.1:9090/-/reload`) mostra as regras em /api/v1/rules sem lastError.
2. Nomes conferem com o contrato da seção S6 (grep cruzado entre rules, alert-rules.yaml e o contrato).
3. Grafana carrega todas as regras: GET /api/v1/provisioning/alert-rules (basic auth) lista todas as do plano §6.4 (conte: P1, P2, P3). Nenhuma em estado Error após 2 minutos (GET /api/prometheus/grafana/api/v1/rules).
4. Disparo real de pelo menos 1 alerta: injete via remote write ou via telemetrygen/OTLP uma série que viole uma regra simples (ex.: DLQ > 0 usando métrica sintética rabbitmq_queue_messages_ready{queue="orders.payment.dead"} via OTLP para o collector, ou pela API de remote write) e confirme que a regra vai a Pending/Firing. Documente o método no review.
5. Cardinalidade: nenhuma regra/alerta usa label proibido do spec §6.2.
6. contact-points.yaml.example não contém segredo; docs/alerting.md tem âncora para cada uid.
~~~

---

## SEÇÃO S7 — Dashboards provisionados

**Objetivo:** dashboards 01–09 do plano §3.3 + lint automatizado de queries.
**Pré-requisitos:** S6 aprovada.

**Convenções obrigatórias para todos os dashboards (S7.T1–T4):** uid `atelie-0X`, título `0X · <Nome>`, tags `[atelie, <dominio>]`, datasources por `{type, uid}` fixos, variáveis `env` (deployment_environment_name), `service` e `instance` (label_values) com includeAll, `$__rate_interval` em rates, unidades corretas (s, ms, reqps, percentunit, bytes), descrição em cada painel (1 frase do que olhar), links para Explore/Tempo quando houver exemplars, nenhuma query agregando por labels proibidos (spec §6.2), painéis que dependem de serviços ainda não conectados mostram "No data" sem erro. Use as recording rules da S6 sempre que existirem. Antes de escrever, leia config/grafana/provisioning/dashboards/json/00-observability-self.json como referência de estilo e o plano §4 (pilares) para as métricas de cada domínio.

### TAREFA S7.T1 — Dashboards 01 (Executive SLO) e 02 (Core RED + JVM + Modulith)
- **id:** S7.T1
- **onda:** 1
- **depende_de:** []
- **arquivos:** `config/grafana/provisioning/dashboards/json/01-executive-slo.json`, `config/grafana/provisioning/dashboards/json/02-atelie-core-red-jvm.json`
- **prompt:**

~~~text
TAREFA S7.T1 — Siga as "Convenções obrigatórias para todos os dashboards" da seção S7 do arquivo de tarefas.
01-executive-slo.json: por SLO (vitrine, checkout, webhooks, outbox, carrinho): stat de disponibilidade atual vs objetivo, gauge de error budget remanescente, burn rate 1h/6h, timeseries de ratio de erro; linha de "alertas ativos" (painel alertlist); resumo de disponibilidade dos serviços (up por job) e probes blackbox (probe_success).
02-atelie-core-red-jvm.json: RED por rota (http_server_requests_seconds_*: taxa, % erro 5xx, p50/p95/p99 por uri top 10), por status; JVM (jvm_memory_used_bytes por área, jvm_gc_pause_seconds, jvm_threads_live_threads, process_cpu_usage, jvm_classes_loaded), HikariCP (hikaricp_connections_active/idle/pending/max), executores/tomcat ou jetty conforme disponível, Spring Modulith (métricas de observação entre módulos — nomes conforme plano §4; marque incertos na descrição do painel), cache Caffeine (cache_gets_total hit/miss → hit ratio), clientes HTTP externos (http_client_requests_seconds por client_name). Linha de traces: painel Tempo TraceQL `{resource.service.name="atelie-core" && status=error}`. Variável `uri` opcional.
Critério de aceite: `jq empty`, `scripts/validate.sh --only grafana` PASS.
~~~

### TAREFA S7.T2 — Dashboards 03 (Orders/PIX), 04 (Outbox/RabbitMQ/Jobs), 05 (Integrações externas)
- **id:** S7.T2
- **onda:** 1
- **depende_de:** []
- **arquivos:** `config/grafana/provisioning/dashboards/json/03-orders-pix-financial.json`, `config/grafana/provisioning/dashboards/json/04-outbox-rabbitmq-jobs.json`, `config/grafana/provisioning/dashboards/json/05-external-integrations.json`
- **prompt:**

~~~text
TAREFA S7.T2 — Siga as "Convenções obrigatórias para todos os dashboards" da seção S7 do arquivo de tarefas. Leia no plano §4 os nomes das métricas de negócio `atelie.*` (Micrometer → Prometheus troca '.' por '_' e adiciona _total/_seconds).
03-orders-pix-financial.json: checkouts criados (atelie_checkout_created_total por outcome), funil, liquidações de pagamento (atelie_payment_settlement_duration_seconds p95), webhooks recebidos por provider/outcome incluindo amount_mismatch destacado em vermelho, expirações de pagamento, saques; logs Loki do domínio orders com nível ERROR (`{service_name="atelie-core"} | json | event_domain="orders" | level="ERROR"` — adapte ao formato de structured metadata).
04-outbox-rabbitmq-jobs.json: backlog da outbox por status (atelie_outbox_events), idade do PENDING mais antigo, eventos DEAD; RabbitMQ (rabbitmq_queue_messages_ready/unacked por queue, publish/deliver rates, consumers por fila, DLQs `.*\.dead` destacadas), jobs Quartz (métricas do plano §4), auditoria logs.events (atelie_audit_ingested_total / rejected).
05-external-integrations.json: por provider (abacatepay, melhorenvio, keycloak, viacep, minio): taxa, % erro, p95 (atelie_external_call_* e/ou http_client_requests_seconds), timeouts, circuit/retry se existir; probes blackbox de dependências.
Critério de aceite: `jq empty`, `scripts/validate.sh --only grafana` PASS.
~~~

### TAREFA S7.T3 — Dashboards 06 (Infra) e 07 (Frontend RUM)
- **id:** S7.T3
- **onda:** 1
- **depende_de:** []
- **arquivos:** `config/grafana/provisioning/dashboards/json/06-infra-postgres-redis-minio-kc.json`, `config/grafana/provisioning/dashboards/json/07-frontend-rum-web-vitals.json`
- **prompt:**

~~~text
TAREFA S7.T3 — Siga as "Convenções obrigatórias para todos os dashboards" da seção S7 do arquivo de tarefas.
06-infra-postgres-redis-minio-kc.json: Postgres (pg_up, conexões por estado, tps commits/rollbacks, deadlocks, cache hit ratio, tamanho dos DBs, replication lag se houver, top queries via pg_stat_statements se disponível); Redis (redis_up, memória usada vs max com alerta 85%, aof_last_write_status, ops/s, keyspace hits/misses, clientes conectados); MinIO (cluster health, capacidade usada, requests/erros S3); Keycloak (logins/erros, http requests via métricas do KC 26 em :9000); Containers via cAdvisor (CPU e memória por container `name`/service compose, restarts); host via node-exporter (CPU, memória, disco % com limiar 80%, rede).
07-frontend-rum-web-vitals.json (fonte: Loki, logs do Faro com service_name="atelie-web"): Web Vitals (LCP, INP, CLS, FCP, TTFB) p75 via LogQL unwrap a partir das measurements do Faro (descubra o formato de linha gerado pelo faro.receiver: kind=measurement, type=web-vitals, campos lcp/inp/...; use tests/rum/faro-payload.json como referência), erros JS por mensagem (top 10), sessões, navegação por rota (page_url sem query string), traces do front no Tempo (`{resource.service.name="atelie-web"}`).
Critério de aceite: `jq empty`, `scripts/validate.sh --only grafana` PASS.
~~~

### TAREFA S7.T4 — Dashboards 08 (Teste de carga k6) e 09 (Worker pesado)
- **id:** S7.T4
- **onda:** 1
- **depende_de:** []
- **arquivos:** `config/grafana/provisioning/dashboards/json/08-load-test-k6.json`, `config/grafana/provisioning/dashboards/json/09-heavy-worker.json`
- **prompt:**

~~~text
TAREFA S7.T4 — Siga as "Convenções obrigatórias para todos os dashboards" da seção S7 do arquivo de tarefas. Leia spec §6.3 e §8.5.
08-load-test-k6.json: variável `testid` (label_values(k6_http_reqs_total, testid), multi-select para comparar 1 vs N instâncias lado a lado); painéis: VUs, req/s (k6_http_reqs_total), latência média e p95/p99 (k6_http_req_duration_*), taxa de erro (k6_http_req_failed_rate), checks; profundidade da fila (atelie:queue_depth:sum) e indicador drenada (atelie:queue_drained); TEMPO DE DRENAGEM: painel que lê anotações do Grafana com tag `drain` (criadas por scripts/run-load-test.sh com o tempo medido) + painel table que mostra a última anotação por testid; CPU/memória por contêiner (cAdvisor, filtro por service compose `atelie-worker`/`atelie-core`), réplicas ativas (count(up{job="atelie-worker"}==1)). Comparação: painéis em repeat por testid ou queries separadas A/B com legenda "{{testid}}". Annotations: anotação nativa com tag `loadtest` para início/fim do teste.
09-heavy-worker.json: métricas obrigatórias spec §6.3 — atelie_worker_job_received_total por outcome (accepted/duplicate/invalid), duração p50/p95 por job_type (atelie_worker_job_duration_seconds_bucket), processed por outcome (ok/retry/dead), queue_wait p95, inflight (gauge) — TODOS com quebra por instance (service.instance.id → label `instance` ou `service_instance_id`, conforme o scrape) para separar réplicas (spec §10 "Instâncias"); DLQ (rabbitmq_queue_messages_ready{queue=~".*\\.dead"}); traces do worker com erro (Tempo); logs do worker com nível ERROR (Loki).
Critério de aceite: `jq empty`, `scripts/validate.sh --only grafana` PASS.
~~~

### TAREFA S7.T5 — Lint de queries dos dashboards
- **id:** S7.T5
- **onda:** 1
- **depende_de:** []
- **arquivos:** `scripts/lint-dashboards.sh`
- **prompt:**

~~~text
TAREFA S7.T5 — scripts/lint-dashboards.sh (usa scripts/lib/common.sh): com a stack de pé, para cada JSON em config/grafana/provisioning/dashboards/json:
1. Extrai todas as queries (jq recursivo em panels[] e panels[].panels[]; targets[] com datasource.uid prometheus → expr; loki → expr; tempo → query).
2. Substitui macros/variáveis: $__rate_interval/$__interval/$__range → 5m; ${var}, $var, [[var]] → valor curinga adequado (em matcher regex use .*, em matcher de igualdade troque o operador = por =~ e use .*); $__all → .*.
3. PromQL: GET http://127.0.0.1:9090/api/v1/query?query=... → falha se status=error (bad_data/parse). LogQL: GET http://127.0.0.1:3100/loki/api/v1/query_range com limit 1 e janela 5m → falha em erro de parse (HTTP 400). TraceQL: GET http://127.0.0.1:3200/api/search?q=... → falha em 400.
4. Também falha se alguma query contiver labels proibidos do spec §6.2 em `by (...)`/`without`/matchers.
5. Relatório por dashboard/painel: OK / ERRO (mensagem) / SEM DADOS (só informativo). Exit 1 se houver ERRO. Flag `--file <json>` para lintar um só.
Critério de aceite: bash -n + shellcheck OK; inclua um modo `--self-test` que roda as substituições de variáveis sobre 6 exemplos embutidos e confere o resultado esperado (rode-o).
~~~

### REVISÃO S7.R — Dashboards
- **modelo:** opus / medium
- **prompt:**

~~~text
REVISÃO DA SEÇÃO S7 — Dashboards.

Checklist obrigatório:
1. `make up-full`, rode scripts/smoke-test.sh (para ter algum dado) e `scripts/lint-dashboards.sh` → zero ERRO. Corrija queries quebradas.
2. Grafana carrega os 10 dashboards (00–09): GET /api/search?tag=atelie retorna 10 uids atelie-00..09, todos na pasta "Ateliê Digital", sem erros de provisioning nos logs.
3. Convenções da seção S7 conferidas em amostragem (variáveis env/service/instance, unidades, descrições, datasources por uid).
4. Cardinalidade: lint confirma ausência de labels proibidos.
5. Coerência com recording rules/alertas: dashboards usam os nomes do contrato da S6; links runbook do docs/alerting.md apontam para dashboards existentes.
6. Renderização: abra (via API /api/dashboards/uid/<uid>) e confirme que painéis com `repeat`/variáveis têm as variáveis definidas. (Não é necessário screenshot.)
~~~

---

## SEÇÃO S8 — Teste de carga (k6) e medição de drenagem

**Objetivo:** infraestrutura do teste de carga exigido pelo PI (spec §8.5), executável já contra um alvo de dry-run e pronta para o `atelie-worker` futuro.
**Pré-requisitos:** S7 aprovada.

### TAREFA S8.T1 — Script k6, critério de aceitação e README
- **id:** S8.T1
- **onda:** 1
- **depende_de:** []
- **arquivos:** `load-tests/heavy-processing.js`, `load-tests/ACCEPTANCE.md`, `load-tests/README.md`
- **prompt:**

~~~text
TAREFA S8.T1 — (spec §8.5; plano §9 Fase 6).
load-tests/heavy-processing.js (k6 1.0, JS ES module):
- Config por env: K6_TARGET_URL (endpoint que dispara processamento assíncrono; default http://grafana:3000/api/health para dry-run), K6_METHOD (GET|POST), K6_BODY_FILE opcional, K6_AUTH_TOKEN opcional (NUNCA logar), SCENARIO (smoke|load|stress), DURATION, RATE.
- Cenários: smoke (1 VU, 30s), load (ramping-arrival-rate até RATE req/s, sustentado por DURATION), stress (degraus acima de RATE). Tags globais: testid (env TESTID obrigatório; aborta se ausente), scenario.
- thresholds lendo os valores de ACCEPTANCE.md espelhados em env com defaults (http_req_failed rate<0.01, http_req_duration p(95)<ACCEPT_P95_MS).
- checks de status 2xx/202; header `traceparent` gerado por requisição (W3C, aleatório) para permitir correlação com traces do backend.
- handleSummary: grava JSON em /scripts/results/<testid>.json (o diretório é montado; ajuste para k6 rodar com mount rw em results) e resumo no stdout.
load-tests/ACCEPTANCE.md: TEMPLATE a ser preenchido ANTES da primeira execução oficial (spec §8.5): hipótese, cenário, métricas e limites (p95, taxa de erro, vazão mínima, tempo máximo de drenagem, ganho esperado de N vs 1 instâncias), ambiente, data de definição, responsável; valores sugeridos marcados como "SUGESTÃO — revisar". Seção "Registro de execuções" com tabela vazia (testid, instâncias, p95, erro, vazão, drenagem, CPU/mem, aprovado?).
load-tests/README.md: como rodar 1 vs N (`docker compose up --scale atelie-worker=N` no repo do worker; aqui `scripts/run-load-test.sh`), convenção testid `<cenario>-<N>inst-<YYYYMMDD-HHMM>`, onde ver no dashboard 08, como medir drenagem.
Critério de aceite: `docker run --rm -v "$PWD/load-tests:/scripts:ro" grafana/k6:1.0.0 inspect /scripts/heavy-processing.js` (ou `k6 archive`) sem erro de sintaxe, com TESTID=dry definido via -e.
~~~

### TAREFA S8.T2 — `scripts/run-load-test.sh` com medição de drenagem
- **id:** S8.T2
- **onda:** 1
- **depende_de:** []
- **arquivos:** `scripts/run-load-test.sh`
- **prompt:**

~~~text
TAREFA S8.T2 — scripts/run-load-test.sh (usa scripts/lib/common.sh; spec §8.5).
Uso: run-load-test.sh --scenario load --instances N [--queue <nome>] [--target URL] [--rate R] [--duration D] [--testid X] [--no-drain].
1. Gera TESTID padrão `<scenario>-<N>inst-<YYYYMMDD-HHMM>` se não informado.
2. Cria anotação no Grafana (POST /api/annotations, basic auth de .env) tags [loadtest, testid:<id>] "início".
3. Roda `docker compose --profile loadtest run --rm -e TESTID -e SCENARIO ... k6 run -o experimental-prometheus-rw --tag testid=<id> /scripts/heavy-processing.js` com mount rw de load-tests/results (se o compose monta ro, use `-v` adicional no run).
4. Anotação "fim da carga". Se --queue informado e não --no-drain: faz polling no Prometheus de `atelie:queue_depth:sum{queue="<q>"}` (ou soma ready+unacked) a cada 2s até 0 (timeout DRAIN_TIMEOUT=900s), mede segundos do fim da carga até zero, cria anotação tags [drain, testid:<id>] com texto "drenagem=<s>s" e grava métrica de resultado: append em load-tests/results/<testid>.md (testid, instâncias, drenagem, link do dashboard 08 com var-testid).
5. Exit code do k6 é propagado (thresholds violados → ≠0), mas a drenagem é medida mesmo assim.
Critério de aceite: bash -n + shellcheck OK; `--help` documentado; modo `--dry-run` que imprime os comandos sem executar (rode-o).
~~~

### REVISÃO S8.R — Teste de carga
- **modelo:** opus / medium
- **prompt:**

~~~text
REVISÃO DA SEÇÃO S8 — k6 e drenagem.

Checklist obrigatório:
1. Stack core + infra de pé. Rode `scripts/run-load-test.sh --scenario smoke --instances 1` (alvo default de dry-run) → k6 termina, métricas `k6_*` com label testid aparecem no Prometheus, anotações início/fim no Grafana (GET /api/annotations?tags=loadtest).
2. Drenagem: simule uma fila sem RabbitMQ real — escreva séries sintéticas de rabbitmq_queue_messages_ready/unacked{queue="dryrun.jobs.request"} via remote write ou OTLP (decrescendo até 0 em ~30s, ex.: pequeno loop com telemetrygen/curl OTLP de gauge) e rode com `--queue dryrun.jobs.request`; confirme que o tempo de drenagem é medido, anotado (tag drain) e gravado em load-tests/results/<testid>.md. Se a simulação via remote write for inviável, faça via OTLP gauge no collector e documente.
3. Rode novamente com `--instances 2` (testid diferente) e confirme que o dashboard 08 (lint + /api/ds/query) retorna séries para os dois testids lado a lado.
4. ACCEPTANCE.md é um template claro, com aviso de que deve ser preenchido antes da execução oficial.
5. Nenhum token/segredo aparece no output do k6 ou nos resultados.
6. Apague resultados gerados pelos testes de revisão em load-tests/results (mantenha .gitkeep).
~~~

---

## SEÇÃO S9 — Produção, prod-lite, segurança e onboarding de serviços (aceite final)

**Objetivo:** overrides de produção, perfil mínimo do PI, documentação final e kit de conexão para os serviços que serão integrados depois.
**Pré-requisitos:** S8 aprovada.

### TAREFA S9.T1 — `compose.prod.yaml`
- **id:** S9.T1
- **onda:** 1
- **depende_de:** []
- **arquivos:** `compose.prod.yaml`
- **prompt:**

~~~text
TAREFA S9.T1 — Override de produção (plano §6.1, §6.3, §7.2; spec §1 regra de segurança). Uso: `docker compose -f compose.yaml -f compose.prod.yaml --profile full up -d`.
- Limites `deploy.resources.limits` (memory e cpus) E `mem_limit` equivalentes exatamente da tabela "prod VPS" do plano §7.2 para cada serviço; reservations razoáveis.
- Portas: REMOVA a publicação de 4317/4318/9090/3100/3200/4040/12345/9115 (use `ports: !reset []` — requer Compose ≥2.24; documente). Mantenha apenas Grafana em 127.0.0.1:3000 e Alloy Faro em 127.0.0.1:12347 para o proxy reverso local (comentário: o proxy HTTPS público fica fora deste repo; ver docs/security.md).
- Env de produção: OBS_ENV=prod, OTELCOL_CONFIG=otel-collector.prod.yaml, OTELCOL_MEMORY_LIMIT_MIB=400, PROMETHEUS_RETENTION_TIME=90d, PROMETHEUS_RETENTION_SIZE=20GB, LOKI_RETENTION_PERIOD=720h, TEMPO_BLOCK_RETENTION=720h, PYROSCOPE_RETENTION_PERIOD=720h — via `environment`/command com interpolação `${VAR:-valor-prod}` para ainda permitir ajuste por .env.
- Grafana: GF_SECURITY_COOKIE_SECURE=true, GF_AUTH_DISABLE_LOGIN_FORM=${GRAFANA_DISABLE_LOGIN_FORM:-true}, GF_AUTH_BASIC_ENABLED=false, GRAFANA_OIDC_ENABLED=true obrigatório (use `${GRAFANA_OIDC_CLIENT_SECRET:?defina o secret do client OIDC}` para falhar cedo), GF_SERVER_ENFORCE_DOMAIN=true.
- external_labels/ambiente do Prometheus como prod (conforme decisão registrada na S2.T1).
- logging com rotação maior (max-size 50m, max-file 5). restart: always.
- k6 continua apenas no perfil loadtest.
Adicione a variável GRAFANA_DISABLE_LOGIN_FORM ao final do relatório em "Notas para revisão" (deve entrar no .env.example).
Critério de aceite: `GRAFANA_OIDC_CLIENT_SECRET=x docker compose -f compose.yaml -f compose.prod.yaml --profile full config -q` OK; sem o secret, falha com a mensagem; `config` não mostra nenhuma porta publicada além de 3000 e 12347, ambas em 127.0.0.1.
~~~

### TAREFA S9.T2 — `compose.prod-lite.yaml`
- **id:** S9.T2
- **onda:** 1
- **depende_de:** []
- **arquivos:** `compose.prod-lite.yaml`
- **prompt:**

~~~text
TAREFA S9.T2 — Perfil mínimo do PI (plano §7.3; spec §8.5 "Ambientes limitados"). Uso documentado: `docker compose -f compose.yaml -f compose.prod-lite.yaml up -d` (sem --profile full) e, opcionalmente, `--profile tracing` para Tempo.
- Liga: prometheus (384M, retenção 15d/5GB), grafana (256M), loki (256M, 168h), otel-collector (192M, config prod, memory limit 150), cadvisor (128M) — o cadvisor normalmente está no perfil infra; aqui ele precisa subir sem perfil (redefina `profiles: !reset []` ou equivalente).
- Tempo vira opcional: `profiles: [tracing]`. Ajuste o collector para não falhar se o Tempo estiver fora: crie a variável OTELCOL_CONFIG apontando para um config que não exporte traces? NÃO crie novo config; em vez disso documente que no prod-lite sem tracing o exporter otlp/tempo apenas acumula retries/descartes (verifique o comportamento e registre) OU proponha em "Notas para revisão" um `otel-collector.prod-lite.yaml` se for necessário — o revisor decide.
- Pyroscope, alloy, blackbox, node-exporter, postgres/redis exporters desligados (mantêm seus perfis; nunca sobem sem perfil).
- Mesmas regras de portas do prod (somente Grafana 127.0.0.1) e OIDC ou basic auth forte (permitir basic auth aqui: GF_AUTH_BASIC_ENABLED=true, login form ligado, anônimo desligado — PI exige "nunca anônimo").
- Comentário no topo com total de RAM estimado (~1.2–1.5 GB) e quais dashboards são relevantes (01, 02, 04, 08, 09).
Critério de aceite: `docker compose -f compose.yaml -f compose.prod-lite.yaml config --services` lista exatamente prometheus, grafana, loki, otel-collector, cadvisor; com `--profile tracing` inclui tempo; `config -q` OK.
~~~

### TAREFA S9.T3 — Kit de onboarding para conectar serviços futuros
- **id:** S9.T3
- **onda:** 1
- **depende_de:** []
- **arquivos:** `docs/integrations/ONBOARDING.md`, `docs/integrations/templates/`
- **prompt:**

~~~text
TAREFA S9.T3 — Prepare a conexão dos outros serviços (será pedida depois). Baseie-se integralmente no spec (§1–§10) e no plano §8.

docs/integrations/ONBOARDING.md — guia passo a passo, por tipo de serviço (JVM/Spring Boot 4 `atelie-core`; worker escalável `atelie-worker`; `atelie-logs`; `atelie-web` Faro; Node/Python/Go genérico; gateway Nginx/Traefik/Caddy), cobrindo:
 1. Rede: snippet compose do serviço com `networks: [atelie-observability-net]` + `networks.atelie-observability-net.external: true`.
 2. Variáveis OTEL_* e PYROSCOPE_* (spec §3) com OTEL_RESOURCE_ATTRIBUTES incluindo service.instance.id derivado do hostname.
 3. Lado da observabilidade: qual arquivo config/prometheus/targets/*.yml criar (ou nenhum, para atelie-core/atelie-worker via DNS), qual target blackbox adicionar (readiness), em quais dashboards o serviço aparece.
 4. Verificação: checklist do spec §10 transformado em comandos concretos contra esta stack (curl Prometheus targets, consulta Tempo por service.name, Loki por service_name, scripts/test-lgpd.sh adaptado).
 5. Armadilhas do atelie-core do spec §8.1 resumidas com link para o spec (não copie tudo).
docs/integrations/templates/: compose-service.snippet.yaml, otel.env.example (sem segredos), prometheus-target.yml.example, blackbox-target.yml.example, spring-application-observability.yaml (propriedades Spring Boot 4: management.server.port=8081, exposure health,info,prometheus, probes, otlp endpoints, tracing sampling 1.0 em dev, logging structured ecs/logstash? — use o formato de log estruturado nativo do Spring Boot e mapeie trace_id/span_id conforme spec §5.1; marque com `# VALIDAR NA VERSÃO 4.1.1` o que não for certeza), application-test.yaml desabilitando exportação OTLP (spec §8.1 item 8), faro-init.ts.example (spec §8.2 com beforeSend mascarando PII).
Critério de aceite: todos os YAML válidos (yq); nenhum segredo; cada template referenciado no ONBOARDING.md.
~~~

### TAREFA S9.T4 — README final, segurança e backup
- **id:** S9.T4
- **onda:** 2
- **depende_de:** [S9.T1, S9.T2, S9.T3]
- **arquivos:** `README.md`, `docs/security.md`, `scripts/backup-configs.sh`, `.env.example`
- **prompt:**

~~~text
TAREFA S9.T4 — Documentação final. Leia TODOS os arquivos do repositório antes de escrever (compose*, config/, scripts/, docs/, load-tests/) e os relatórios em {{RUN_DIR}}/reports/ e {{RUN_DIR}}/reviews/ para capturar desvios registrados.
1. README.md completo (substitua os `<!-- TODO S9 -->`): visão geral + diagrama mermaid simplificado (serviços desta stack e fluxos de ingestão), pré-requisitos (Docker/Compose ≥2.24, curl, jq), início rápido, perfis (tabela perfil→serviços→RAM aproximada), portas (tabela dev/prod/prod-lite), endpoints de ingestão (copiar a tabela do spec §1), comandos make, conectando um serviço (link para docs/integrations/ONBOARDING.md), produção e prod-lite, alertas (link docs/alerting.md), teste de carga (link load-tests/README.md), testes (validate, smoke, lgpd, lint-dashboards, CI), troubleshooting (≥8 problemas comuns: porta ocupada, collector recusando por memory_limiter, Loki rejeitando labels/old samples, Tempo sem span metrics, dashboards "No data" antes da integração, OIDC redirect mismatch, cAdvisor no macOS, file_sd não recarregando), versões (link docs/VERSIONS.md).
2. docs/security.md: matriz de exposição (porta × dev × prod × prod-lite × pública?), regras MUST NOT do spec §1 e §5.2, camadas LGPD (plano §6.2) e onde cada uma está implementada neste repo (arquivo:trecho), recomendações do proxy reverso (rotas obs.<dominio> e rum.<dominio>/collect, rate limit, CORS), gestão de segredos.
3. scripts/backup-configs.sh: gera tar.gz datado de config/, compose*.yaml, .env (opcional com --include-env e aviso), em ./backups/ (adicione backups/ ao .gitignore via nota de revisão se não estiver); opção de snapshot do Prometheus via /api/v1/admin/tsdb/snapshot quando --with-prometheus-snapshot (requer --web.enable-admin-api; documente que não é habilitado por padrão).
4. .env.example: adicione GRAFANA_DISABLE_LOGIN_FORM e qualquer outra variável pedida em "Notas para revisão" das tarefas da S9 (verifique nos relatórios S9.T1–T3).
Critério de aceite: links relativos do README existem (verifique com um loop em bash); shellcheck no script; validate.sh PASS.
~~~

### REVISÃO S9.R — Aceite final do serviço
- **modelo:** opus / medium
- **prompt:**

~~~text
REVISÃO DA SEÇÃO S9 — ACEITE FINAL do repositório atelie-observability. Além do checklist da S9, esta revisão valida o projeto inteiro.

Checklist obrigatório:
1. `scripts/validate.sh` → PASS geral.
2. DEV completo: `down -v`, `make env`, `make up-full`; `scripts/smoke-test.sh` PASS (inclui LGPD); `scripts/lint-dashboards.sh` sem ERRO; 10 dashboards carregados; regras e alertas sem erro; `docker compose ps` sem restarts após 3 min.
3. Exposição de portas DEV: `docker compose ps --format json | jq` → todas as portas publicadas em 127.0.0.1.
4. PROD (config): `GRAFANA_OIDC_CLIENT_SECRET=x docker compose -f compose.yaml -f compose.prod.yaml --profile full config` → apenas 3000 e 12347 publicadas em 127.0.0.1; limites de memória batem com o plano §7.2; collector usa config prod; retenções prod. Suba de fato a variante prod por 2 minutos (com secret fictício e OIDC apontando para host inexistente — o Grafana deve subir mesmo assim) e rode o smoke test de dentro da rede (`docker run --rm --network atelie-observability-net ...` com as URLs internas) OU documente por que não é possível e valide ao menos o health de cada serviço. Derrube.
5. PROD-LITE: suba `-f compose.yaml -f compose.prod-lite.yaml`, espere 2 min, `docker stats --no-stream` → soma de memória ≤ 1.5 GB (registre os números); Grafana exige login (401 anônimo); Prometheus raspa cadvisor. Com `--profile tracing`, Tempo sobe. Verifique o comportamento do collector sem Tempo (decisão da S9.T2) e aplique a solução escolhida. Derrube.
6. Onboarding: siga docs/integrations/ONBOARDING.md com um serviço FICTÍCIO para provar o kit — container temporário (ex.: imagem do telemetrygen enviando OTLP com OTEL_SERVICE_NAME=atelie-demo, na rede externa via um compose temporário em {{RUN_DIR}}/tmp/ declarando a rede como external) + um alvo de métricas fake por file_sd. Confirme que aparece em Prometheus/Tempo/Loki. Remova tudo.
7. Spec §10 (Definition of Done) — para cada item, marque: APLICÁVEL A ESTE REPO e verificado (evidência) | DEPENDE DA INTEGRAÇÃO FUTURA (o que já está preparado no repo para ele).
8. README: siga o "Início rápido" literalmente numa stack limpa — deve funcionar sem passos ocultos.
9. Higiene: nenhum arquivo temporário dos revisores no repo (`git status --porcelain` só com arquivos legítimos); .gitignore cobre .env, targets reais, results, backups, .claude/batch-runs.

Além do review padrão, escreva {{REPO_ROOT}}/docs/tasks/RELATORIO-FINAL.md: resumo do que foi construído, como rodar, resultados dos testes de aceite com números (RAM prod-lite, tempos), desvios de versão/decisões registrados ao longo das seções (consolidando {{RUN_DIR}}/reviews/*), itens do spec §10 que dependem da integração futura e próximos passos sugeridos para conectar atelie-core, atelie-web, atelie-logs e atelie-worker.
~~~
