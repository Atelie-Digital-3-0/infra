#!/usr/bin/env bash
# Smoke test ponta a ponta da stack (DoD da Fase 0): envia trace, log, métrica e perfil
# sintéticos ao collector/Pyroscope e verifica Tempo, Loki, Prometheus, Pyroscope e Grafana.
#
# Uso: scripts/smoke-test.sh [--dry-run] [--keep-going] [--json] [-h|--help]
#   --dry-run     renderiza e valida (jq) os payloads, sem tocar na rede
#   --keep-going  não para no primeiro FAIL
#   --json        emite o resultado em JSON no stdout (usado pelo CI); logs vão para stderr
# Variáveis: SMOKE_TIMEOUT=120, SKIP_LGPD=1, e as URLs abaixo (defaults 127.0.0.1).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/common.sh
source "$ROOT/scripts/lib/common.sh"

OTLP_HTTP_URL="${OTLP_HTTP_URL:-http://127.0.0.1:4318}"
PROMETHEUS_URL="${PROMETHEUS_URL:-http://127.0.0.1:9090}"
LOKI_URL="${LOKI_URL:-http://127.0.0.1:3100}"
TEMPO_URL="${TEMPO_URL:-http://127.0.0.1:3200}"
GRAFANA_URL="${GRAFANA_URL:-http://127.0.0.1:3000}"
PYROSCOPE_URL="${PYROSCOPE_URL:-http://127.0.0.1:4040}"
ALLOY_URL="${ALLOY_URL:-http://127.0.0.1:12345}"
SMOKE_TIMEOUT="${SMOKE_TIMEOUT:-120}"
SKIP_LGPD="${SKIP_LGPD:-0}"
TPL_DIR="$ROOT/tests/smoke"

DRY_RUN=0; KEEP_GOING=0; JSON_OUT=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    --keep-going) KEEP_GOING=1 ;;
    --json) JSON_OUT=1 ;;
    -h|--help) sed -n '2,9p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "argumento desconhecido: $arg" >&2; exit 2 ;;
  esac
done

require_cmd curl
require_cmd jq

# Com --json o stdout só carrega o JSON final: os logs de progresso vão para stderr.
if [ "$JSON_OUT" = "1" ]; then exec 3>&1 1>&2; else exec 3>&1; fi

finish() {
  if [ "$JSON_OUT" = "1" ]; then
    printf '%s\n' "${RESULTS[@]+"${RESULTS[@]}"}" | jq -R -s \
      --argjson pass "$PASS" --argjson fail "$FAIL" --argjson skip "$SKIP" --arg trace "${TRACE_ID:-}" '
      {trace_id: $trace, pass: $pass, fail: $fail, skip: $skip, ok: ($fail == 0),
       results: [split("\n")[] | select(length > 0) | {status: split("|")[0], item: (split("|")[1:] | join("|"))}]}' >&3
  fi
  # Quando o JSON é a saída principal, a tabela vai para stderr e o exit code segue FAIL.
  summary_and_exit
}

# stop_if_failed: sem --keep-going, encerra no primeiro FAIL.
stop_if_failed() {
  if [ "$FAIL" -gt 0 ] && [ "$KEEP_GOING" != "1" ]; then finish; fi
}

rand_hex() {
  if have_cmd openssl; then openssl rand -hex "$1"
  else od -An -N"$1" -tx1 /dev/urandom | tr -d ' \n'; fi
}

TRACE_ID="$(rand_hex 16)"
SPAN_ID="$(rand_hex 8)"
CHILD_SPAN_ID="$(rand_hex 8)"
# date +%s%N não existe no macOS; usa segundos * 1e9 (precisão suficiente).
NOW_S="$(date +%s)"
TS="$((NOW_S * 1000000000))"
TS_MID="$((TS + 500000))"
TS_END="$((TS + 1000000))"
TS_START="$((TS - 60000000000))"
ISO_TS="$(date -u +%Y-%m-%dT%H:%M:%S.000Z)"

# render <template>: substitui os placeholders (TS_END/TS_MID/TS_START antes de TS).
render() {
  sed -e "s/__TRACE_ID__/$TRACE_ID/g" -e "s/__CHILD_SPAN_ID__/$CHILD_SPAN_ID/g" \
      -e "s/__SPAN_ID__/$SPAN_ID/g" -e "s/__TS_END__/$TS_END/g" -e "s/__TS_MID__/$TS_MID/g" \
      -e "s/__TS_START__/$TS_START/g" -e "s/__ISO_TS__/$ISO_TS/g" -e "s/__PING_VALUE__/1/g" \
      -e "s/__SAMPLES_A__/70/g" -e "s/__SAMPLES_B__/30/g" -e "s/__TS__/$TS/g" "$1"
}

TRACE_BODY="$(render "$TPL_DIR/trace.json.tmpl")"
LOG_BODY="$(render "$TPL_DIR/log.json.tmpl")"
METRIC_BODY="$(render "$TPL_DIR/metrics.json.tmpl")"
PROFILE_BODY="$(render "$TPL_DIR/profile.folded.tmpl")"

validate_payload() { # validate_payload <nome> <json>
  if printf '%s' "$2" | jq -e . >/dev/null 2>&1; then log_ok "payload $1 é JSON válido"
  else log_fail "payload $1 é JSON inválido"; fi
}
validate_payload trace "$TRACE_BODY"
validate_payload log "$LOG_BODY"
validate_payload métricas "$METRIC_BODY"

# Verificações semânticas dos payloads (2 spans, pai/filho, trace_id no corpo do log).
if printf '%s' "$TRACE_BODY" | jq -e '[.resourceSpans[].scopeSpans[].spans[]] | length == 2 and (.[1].parentSpanId == .[0].spanId)' >/dev/null 2>&1; then
  log_ok "payload de trace tem 2 spans (pai SERVER + filho CLIENT)"
else log_fail "payload de trace não tem a estrutura pai/filho esperada"; fi
if printf '%s' "$LOG_BODY" | jq -e '.resourceLogs[0].scopeLogs[0].logRecords[0].body.stringValue | fromjson | (.trace_id and .span_id and .level and .message and .["service.name"])' >/dev/null 2>&1; then
  log_ok "corpo do log segue o schema do spec §5.1"
else log_fail "corpo do log fora do schema do spec §5.1"; fi
if printf '%s' "$METRIC_BODY" | jq -e '[.resourceMetrics[].scopeMetrics[].metrics[].name] == ["atelie.smoke.ping","atelie.smoke.duration"]' >/dev/null 2>&1; then
  log_ok "payload de métricas tem ping (Sum) e duration (Histogram)"
else log_fail "payload de métricas sem as métricas esperadas"; fi
if grep -Eq '^[^ ]+ [0-9]+$' <<<"$PROFILE_BODY"; then log_ok "perfil folded bem formado"
else log_fail "perfil folded malformado"; fi
stop_if_failed

if [ "$DRY_RUN" = "1" ]; then
  log_info "dry-run: nada enviado (trace_id=$TRACE_ID span_id=$SPAN_ID)"
  finish
fi

# ---------------------------------------------------------------------------
# Credenciais do Grafana: env > .env (lido por grep, sem executar o arquivo).
env_file_get() {
  if [ -f "$ROOT/.env" ]; then grep -E "^$1=" "$ROOT/.env" | tail -n1 | cut -d= -f2- || true; fi
}
GRAFANA_ADMIN_USER="${GRAFANA_ADMIN_USER:-$(env_file_get GRAFANA_ADMIN_USER)}"
GRAFANA_ADMIN_PASSWORD="${GRAFANA_ADMIN_PASSWORD:-$(env_file_get GRAFANA_ADMIN_PASSWORD)}"
GRAFANA_ADMIN_USER="${GRAFANA_ADMIN_USER:-admin}"
GRAFANA_ADMIN_PASSWORD="${GRAFANA_ADMIN_PASSWORD:-change-me}"

# running_services: serviços em execução; vazio se docker/compose indisponível.
running_services() {
  have_cmd docker || return 0
  docker compose -f "$ROOT/compose.yaml" --profile '*' ps --services --status running 2>/dev/null || true
}
RUNNING="$(running_services)"
is_running() { grep -qx -- "$1" <<<"$RUNNING"; }

# ---------------------------------------------------------------------------
# 1. Pré-checagem de readiness
log_info "pré-checagem de readiness (timeout ${SMOKE_TIMEOUT}s)"

# O collector não tem /ready exposto: um POST OTLP vazio devolve 200 quando está de pé.
wait_otlp() {
  local deadline=$((SECONDS + SMOKE_TIMEOUT))
  while [ "$SECONDS" -lt "$deadline" ]; do
    if curl -fsS --max-time 5 -H 'Content-Type: application/json' -d '{}' -o /dev/null "$OTLP_HTTP_URL/v1/traces" 2>/dev/null; then return 0; fi
    sleep 2
  done
  return 1
}

if wait_otlp; then log_ok "otel-collector pronto ($OTLP_HTTP_URL)"; else log_fail "otel-collector não respondeu em ${SMOKE_TIMEOUT}s"; fi
check_ready() { # check_ready <nome> <url> [regex]
  if wait_http "$2" "$SMOKE_TIMEOUT" "${3:-}"; then log_ok "$1 pronto"; else log_fail "$1 não ficou pronto em ${SMOKE_TIMEOUT}s ($2)"; fi
}
check_ready prometheus "$PROMETHEUS_URL/-/ready"
check_ready loki "$LOKI_URL/ready" 'ready'
check_ready tempo "$TEMPO_URL/ready" 'ready'
check_ready grafana "$GRAFANA_URL/api/health" '"database": *"ok"'

PYRO_UP=0
if is_running pyroscope; then PYRO_UP=1; check_ready pyroscope "$PYROSCOPE_URL/ready" 'ready'; else log_skip "pyroscope não está rodando"; fi
if is_running alloy; then check_ready alloy "$ALLOY_URL/-/ready"; else log_skip "alloy não está rodando"; fi
stop_if_failed

# ---------------------------------------------------------------------------
# 2. Envio dos sinais sintéticos via OTLP HTTP JSON
post_otlp() { # post_otlp <path> <body>
  curl -fsS --max-time 10 -H 'Content-Type: application/json' -d "$2" -o /dev/null "$OTLP_HTTP_URL$1"
}
if post_otlp /v1/traces "$TRACE_BODY"; then log_ok "trace enviado (trace_id=$TRACE_ID)"; else log_fail "falha ao enviar trace"; fi
if post_otlp /v1/logs "$LOG_BODY"; then log_ok "log enviado"; else log_fail "falha ao enviar log"; fi
if post_otlp /v1/metrics "$METRIC_BODY"; then log_ok "métricas enviadas"; else log_fail "falha ao enviar métricas"; fi
stop_if_failed

# ---------------------------------------------------------------------------
# 3. Perfil no Pyroscope (formato folded; from/until em segundos)
if [ "$PYRO_UP" = "1" ]; then
  # Ingest legado: o app name (antes de ".cpu") vira service_name; labels com aspas viram parte do valor.
  PROFILE_NAME='smoke-test.cpu'
  if printf '%s\n' "$PROFILE_BODY" | curl -fsS --max-time 10 -X POST --data-binary @- -o /dev/null \
      "$PYROSCOPE_URL/ingest?name=$PROFILE_NAME&format=folded&from=$((NOW_S - 10))&until=$NOW_S"; then
    log_ok "perfil enviado ao pyroscope"
  else log_fail "falha ao enviar perfil ao pyroscope"; fi
  stop_if_failed
fi

# ---------------------------------------------------------------------------
# 4. Asserts com polling
loki_query() {
  local end start
  end="$(($(date +%s) * 1000000000 + 60000000000))"
  start="$((end - 900000000000))"
  curl -fsS --max-time 10 -G "$LOKI_URL/loki/api/v1/query_range" \
    --data-urlencode "query={service_name=\"smoke-test\"} | trace_id=\"$TRACE_ID\"" \
    --data-urlencode "start=$start" --data-urlencode "end=$end" --data-urlencode "limit=10" 2>/dev/null
}
prom_query() { # prom_query <promql>: resultado instantâneo
  curl -fsS --max-time 10 -G "$PROMETHEUS_URL/api/v1/query" --data-urlencode "query=$1" 2>/dev/null
}
# O sufixo depende da tradução do exporter: counter vira *_total; histograma com unidade "s" vira *_seconds_*.
PING_Q='{__name__=~"atelie_smoke_ping(_total)?",outcome="ok"}'
HIST_Q='{__name__=~"atelie_smoke_duration(_seconds)?_count",outcome="ok"}'
# Resource attrs não viram labels (resource_to_telemetry_conversion off): target_info
# identifica o serviço por job=<service.namespace>/<service.name> (convenção OTel→Prometheus).
INFO_Q='target_info{job="atelie-digital/smoke-test",instance="smoke-1"}'

TEMPO_JSON=""; LOKI_JSON=""; PING_JSON=""; HIST_JSON=""; INFO_JSON=""; PYRO_JSON=""
deadline=$((SECONDS + SMOKE_TIMEOUT))
while [ "$SECONDS" -lt "$deadline" ]; do
  if [ -z "$TEMPO_JSON" ]; then
    out="$(curl -fsS --max-time 10 "$TEMPO_URL/api/traces/$TRACE_ID" 2>/dev/null || true)"
    if [ -n "$out" ] && printf '%s' "$out" | jq -e '[(.batches // .resourceSpans // [])[].scopeSpans[]?.spans[]?] | length >= 2' >/dev/null 2>&1; then TEMPO_JSON="$out"; fi
  fi
  if [ -z "$LOKI_JSON" ]; then
    out="$(loki_query || true)"
    if [ -n "$out" ] && [ "$(printf '%s' "$out" | jq '[.data.result[]?.values[]?] | length' 2>/dev/null || echo 0)" -gt 0 ]; then LOKI_JSON="$out"; fi
  fi
  if [ -z "$PING_JSON" ]; then
    out="$(prom_query "$PING_Q" || true)"
    if [ -n "$out" ] && printf '%s' "$out" | jq -e '.data.result | length > 0' >/dev/null 2>&1; then PING_JSON="$out"; fi
  fi
  if [ -z "$HIST_JSON" ]; then
    out="$(prom_query "$HIST_Q" || true)"
    if [ -n "$out" ] && printf '%s' "$out" | jq -e '.data.result | length > 0' >/dev/null 2>&1; then HIST_JSON="$out"; fi
  fi
  if [ -z "$INFO_JSON" ]; then
    out="$(prom_query "$INFO_Q" || true)"
    if [ -n "$out" ] && printf '%s' "$out" | jq -e '.data.result | length > 0' >/dev/null 2>&1; then INFO_JSON="$out"; fi
  fi
  if [ "$PYRO_UP" = "1" ] && [ -z "$PYRO_JSON" ]; then
    out="$(curl -fsS --max-time 10 -H 'Content-Type: application/json' -d '{"name":"service_name"}' \
      "$PYROSCOPE_URL/querier.v1.QuerierService/LabelValues" 2>/dev/null || true)"
    if [ -n "$out" ] && printf '%s' "$out" | jq -e '(.names // []) | index("smoke-test") != null' >/dev/null 2>&1; then PYRO_JSON="$out"; fi
  fi
  if [ -n "$TEMPO_JSON" ] && [ -n "$LOKI_JSON" ] && [ -n "$PING_JSON" ] && [ -n "$HIST_JSON" ] && [ -n "$INFO_JSON" ] \
     && { [ "$PYRO_UP" != "1" ] || [ -n "$PYRO_JSON" ]; }; then break; fi
  sleep 3
done

# Tempo: 2 spans e atributos de recurso obrigatórios do spec §2.
if [ -n "$TEMPO_JSON" ]; then
  log_ok "Tempo retornou os 2 spans do trace"
  missing="$(printf '%s' "$TEMPO_JSON" | jq -r '
    [(.batches // .resourceSpans // [])[].resource.attributes[]? | {(.key): (.value.stringValue // "")}] | (add // {}) as $a
    | ["service.name","service.namespace","service.version","deployment.environment.name","service.instance.id"]
    | map(select(($a[.] // "") == "")) | join(",")')"
  if [ -z "$missing" ]; then log_ok "Tempo: atributos de recurso obrigatórios presentes (spec §2)"
  else log_fail "Tempo: atributos de recurso ausentes: $missing"; fi
else log_fail "Tempo não retornou 2 spans para o trace $TRACE_ID em ${SMOKE_TIMEOUT}s"; fi
stop_if_failed

if [ -n "$LOKI_JSON" ]; then log_ok "Loki retornou o log com trace_id=$TRACE_ID"; else log_fail "Loki não retornou o log com trace_id=$TRACE_ID"; fi
if [ -n "$PING_JSON" ]; then
  log_ok "Prometheus: $(printf '%s' "$PING_JSON" | jq -r '.data.result[0].metric.__name__') presente"
else log_fail "Prometheus: atelie_smoke_ping(_total) ausente"; fi
if [ -n "$HIST_JSON" ]; then
  log_ok "Prometheus: $(printf '%s' "$HIST_JSON" | jq -r '.data.result[0].metric.__name__') presente"
else log_fail "Prometheus: histograma atelie_smoke_duration ausente"; fi
if [ -n "$INFO_JSON" ] && printf '%s' "$INFO_JSON" | jq -e '.data.result[0].metric | .job == "atelie-digital/smoke-test" and .deployment_environment_name == "dev" and .service_version == "0.0.0-smoke"' >/dev/null 2>&1; then
  log_ok "Prometheus: target_info com job=atelie-digital/smoke-test, environment e version"
else log_fail "Prometheus: target_info{job=\"atelie-digital/smoke-test\"} ausente ou sem atributos de recurso"; fi
if [ "$PYRO_UP" = "1" ]; then
  if [ -n "$PYRO_JSON" ]; then log_ok "Pyroscope: service_name=smoke-test listado"; else log_fail "Pyroscope: perfil do smoke-test não encontrado"; fi
fi
stop_if_failed

# Correlação via Grafana: consulta o datasource Tempo (uid fixo "tempo") pelo trace id.
# queryType "traceId" (lookup direto); "traceql" com um id puro não retorna frames no Tempo 2.7.
gf_body="$(jq -n --arg id "$TRACE_ID" --arg from "$(( (NOW_S - 900) * 1000 ))" --arg to "$(( (NOW_S + 300) * 1000 ))" \
  '{queries: [{refId: "A", datasource: {type: "tempo", uid: "tempo"}, queryType: "traceId", query: $id, limit: 20}], from: $from, to: $to}')"
GF_OK=0
deadline=$((SECONDS + SMOKE_TIMEOUT))
gf_status=""
while [ "$SECONDS" -lt "$deadline" ]; do
  gf_response="$(curl -sS --max-time 15 -u "$GRAFANA_ADMIN_USER:$GRAFANA_ADMIN_PASSWORD" -H 'Content-Type: application/json' \
    -d "$gf_body" -w $'\n__HTTP_STATUS__%{http_code}' "$GRAFANA_URL/api/ds/query" 2>/dev/null || true)"
  gf_status="${gf_response##*$'\n__HTTP_STATUS__'}"
  out="${gf_response%$'\n__HTTP_STATUS__'*}"
  if [ -n "$out" ] && printf '%s' "$out" | jq -e '[.results.A.frames[]?.data.values[]?[]?] | length > 0' >/dev/null 2>&1; then GF_OK=1; break; fi
  sleep 3
done
if [ "$GF_OK" = "1" ]; then
  log_ok "Grafana /api/ds/query (tempo) retornou dados do trace"
else
  printf 'Grafana Tempo query HTTP status: %s\n' "${gf_status:-unavailable}" >&2
  [ -z "$out" ] || printf 'Grafana Tempo query response: %s\n' "$out" >&2
  log_fail "Grafana /api/ds/query (tempo) sem dados para o trace"
fi
stop_if_failed

# ---------------------------------------------------------------------------
# 5. Teste LGPD como etapa final
if [ "$SKIP_LGPD" = "1" ]; then
  log_skip "test-lgpd.sh (SKIP_LGPD=1)"
elif QUIET=1 "$ROOT/scripts/test-lgpd.sh" >/dev/null 2>&1; then
  log_ok "scripts/test-lgpd.sh passou"
else
  log_fail "scripts/test-lgpd.sh falhou (rode-o isoladamente para detalhes)"
fi

finish
