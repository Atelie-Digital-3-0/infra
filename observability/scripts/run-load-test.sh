#!/usr/bin/env bash
# Teste de carga (k6) com anotações no Grafana e medição de drenagem de fila (spec §8.5).
#
# Uso: scripts/run-load-test.sh --scenario load --instances N [--queue <nome>] [--target URL]
#                               [--rate R] [--duration D] [--testid X] [--no-drain] [--dry-run]
#   --scenario S    cenário do k6 (ex.: load)                         [obrigatório]
#   --instances N   nº de instâncias do worker sob teste              [obrigatório]
#   --queue Q       fila cuja drenagem será medida (label queue de atelie:queue_depth:sum)
#   --target URL    alvo da carga (default: K6_TARGET_URL do .env, dry-run contra o Grafana)
#   --rate R        taxa de requisições/s repassada ao k6 (env RATE)
#   --duration D    duração da carga, ex.: 5m (env DURATION)
#   --testid X      id do teste (default: <scenario>-<N>inst-<YYYYMMDD-HHMM>)
#   --no-drain      não mede a drenagem mesmo com --queue
#   --dry-run       imprime os comandos sem executar nada
#   -h, --help      esta ajuda
# Variáveis: DRAIN_TIMEOUT=900 (s), PROMETHEUS_URL, GRAFANA_URL, GRAFANA_ADMIN_USER/PASSWORD (.env).
# Saída: exit code do k6 (thresholds violados => != 0), mesmo após medir a drenagem.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/common.sh
source "$ROOT/scripts/lib/common.sh"

# Carrega .env sem exportar lixo: só linhas CHAVE=valor simples.
if [ -f "$ROOT/.env" ]; then
  while IFS='=' read -r k v; do
    case "$k" in ''|'#'*|*[!A-Za-z0-9_]*) continue ;; esac
    [ -z "${!k+x}" ] && export "$k=$v"
  done < "$ROOT/.env"
fi

SCENARIO=""; INSTANCES=""; QUEUE=""; TARGET=""; RATE=""; DURATION=""; TESTID=""
NO_DRAIN=0; DRY_RUN=0
DRAIN_TIMEOUT="${DRAIN_TIMEOUT:-900}"
BIND="${OBS_BIND_ADDR:-127.0.0.1}"
PROMETHEUS_URL="${PROMETHEUS_URL:-http://${BIND}:9090}"
GRAFANA_URL="${GRAFANA_URL:-http://${BIND}:${GRAFANA_PORT:-3000}}"
GRAFANA_PUBLIC_URL="${GRAFANA_ROOT_URL:-http://localhost:${GRAFANA_PORT:-3000}}"
GF_USER="${GRAFANA_ADMIN_USER:-admin}"
GF_PASS="${GRAFANA_ADMIN_PASSWORD:-change-me}"

usage() { sed -n '2,17p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }
die() { echo "erro: $*" >&2; exit 2; }

while [ $# -gt 0 ]; do
  case "$1" in
    --scenario)  [ $# -ge 2 ] || die "--scenario requer valor"; SCENARIO="$2"; shift 2 ;;
    --instances) [ $# -ge 2 ] || die "--instances requer valor"; INSTANCES="$2"; shift 2 ;;
    --queue)     [ $# -ge 2 ] || die "--queue requer valor"; QUEUE="$2"; shift 2 ;;
    --target)    [ $# -ge 2 ] || die "--target requer valor"; TARGET="$2"; shift 2 ;;
    --rate)      [ $# -ge 2 ] || die "--rate requer valor"; RATE="$2"; shift 2 ;;
    --duration)  [ $# -ge 2 ] || die "--duration requer valor"; DURATION="$2"; shift 2 ;;
    --testid)    [ $# -ge 2 ] || die "--testid requer valor"; TESTID="$2"; shift 2 ;;
    --no-drain)  NO_DRAIN=1; shift ;;
    --dry-run)   DRY_RUN=1; shift ;;
    -h|--help)   usage; exit 0 ;;
    *) die "argumento desconhecido: $1 (use --help)" ;;
  esac
done

[ -n "$SCENARIO" ]  || die "--scenario é obrigatório"
[ -n "$INSTANCES" ] || die "--instances é obrigatório"
case "$INSTANCES" in ''|*[!0-9]*) die "--instances deve ser inteiro" ;; esac
[ -n "$TESTID" ] || TESTID="${SCENARIO}-${INSTANCES}inst-$(date +%Y%m%d-%H%M)"

require_cmd curl
require_cmd jq
[ "$DRY_RUN" = "1" ] || require_cmd docker

RESULTS_DIR="$ROOT/load-tests/results"
RESULT_FILE="$RESULTS_DIR/${TESTID}.md"
DASH_URL="${GRAFANA_PUBLIC_URL}/d/atelie-08?var-testid=${TESTID}"

# Executa ou apenas imprime (dry-run).
run() {
  if [ "$DRY_RUN" = "1" ]; then printf '[dry-run] %q' "$1"; shift; printf ' %q' "$@"; printf '\n'; return 0; fi
  "$@"
}

# Cria anotação no Grafana; falha de anotação não derruba o teste.
annotate() { # $1=texto $2..=tags
  local text="$1"; shift
  local tags; tags="$(printf '%s\n' "$@" | jq -R . | jq -sc .)"
  local body; body="$(jq -nc --arg t "$text" --argjson tags "$tags" '{text:$t,tags:$tags}')"
  if [ "$DRY_RUN" = "1" ]; then
    echo "[dry-run] curl -u ${GF_USER}:*** -X POST ${GRAFANA_URL}/api/annotations -H 'Content-Type: application/json' -d '$body'"
    return 0
  fi
  curl -fsS -u "${GF_USER}:${GF_PASS}" -X POST "${GRAFANA_URL}/api/annotations" \
    -H 'Content-Type: application/json' -d "$body" >/dev/null \
    || log_info "aviso: falha ao criar anotação '$text' no Grafana"
}

# Profundidade atual da fila. Série ausente => vazio (desconhecido), NÃO 0: senão um nome
# de fila errado ou a regra ainda não avaliada dariam "drenagem=0s" falso.
queue_depth() {
  curl -fsS -G "${PROMETHEUS_URL}/api/v1/query" \
    --data-urlencode "query=sum(atelie:queue_depth:sum{queue=\"${QUEUE}\"})" \
    | jq -r '.data.result[0].value[1] // ""'
}

K6_ENV=(-e "TESTID=${TESTID}" -e "SCENARIO=${SCENARIO}" -e "INSTANCES=${INSTANCES}")
[ -z "$TARGET" ]   || K6_ENV+=(-e "K6_TARGET_URL=${TARGET}")
[ -z "$RATE" ]     || K6_ENV+=(-e "RATE=${RATE}")
[ -z "$DURATION" ] || K6_ENV+=(-e "DURATION=${DURATION}")
# Repassa só o NOME (sem valor) das opções do script k6 definidas no ambiente: o docker
# herda o valor, e o token nunca aparece na linha de comando nem no --dry-run.
for v in K6_METHOD K6_BODY_FILE K6_AUTH_TOKEN ACCEPT_P95_MS ACCEPT_ERROR_RATE; do
  [ -z "${!v:-}" ] || K6_ENV+=(-e "$v")
done

log_info "testid=${TESTID} cenário=${SCENARIO} instâncias=${INSTANCES} fila=${QUEUE:-<nenhuma>}"
run mkdir -p "$RESULTS_DIR"

annotate "início" loadtest "testid:${TESTID}"

# O compose monta load-tests como ro; results é montado rw por cima.
K6_RC=0
run docker compose --profile loadtest run --rm "${K6_ENV[@]}" \
  -v "${RESULTS_DIR}:/scripts/results:rw" \
  k6 run -o experimental-prometheus-rw --tag "testid=${TESTID}" /scripts/heavy-processing.js \
  || K6_RC=$?
END_TS="$(date +%s)"

annotate "fim da carga" loadtest "testid:${TESTID}"

DRAIN_TXT="n/a"
if [ -n "$QUEUE" ] && [ "$NO_DRAIN" = "0" ]; then
  if [ "$DRY_RUN" = "1" ]; then
    echo "[dry-run] poll ${PROMETHEUS_URL} sum(atelie:queue_depth:sum{queue=\"${QUEUE}\"}) a cada 2s até 0 (timeout ${DRAIN_TIMEOUT}s)"
    echo "[dry-run] annotate 'drenagem=<s>s' tags drain testid:${TESTID}"
    DRAIN_TXT="<s>s"
  else
    log_info "medindo drenagem da fila '${QUEUE}' (timeout ${DRAIN_TIMEOUT}s)"
    DRAINED=0
    while :; do
      depth="$(queue_depth 2>/dev/null || echo "")"
      case "$depth" in ''|*[!0-9.]*) depth="" ;; esac
      if [ -z "$depth" ] && [ -z "${WARNED:-}" ]; then
        WARNED=1; log_info "aviso: sem série atelie:queue_depth:sum{queue=\"${QUEUE}\"} (nome da fila?); aguardando"
      fi
      if [ -n "$depth" ] && [ "${depth%%.*}" = "0" ]; then DRAINED=1; break; fi
      [ $(( $(date +%s) - END_TS )) -lt "$DRAIN_TIMEOUT" ] || break
      sleep 2
    done
    ELAPSED=$(( $(date +%s) - END_TS ))
    if [ "$DRAINED" = "1" ]; then
      DRAIN_TXT="${ELAPSED}s"
    else
      DRAIN_TXT="timeout>${DRAIN_TIMEOUT}s"
      log_info "aviso: fila não zerou dentro do timeout"
    fi
    annotate "drenagem=${DRAIN_TXT}" drain "testid:${TESTID}"
  fi
fi

if [ "$DRY_RUN" = "1" ]; then
  echo "[dry-run] append em ${RESULT_FILE}: testid=${TESTID} instâncias=${INSTANCES} drenagem=${DRAIN_TXT} dashboard=${DASH_URL}"
else
  {
    echo "# ${TESTID}"
    echo
    echo "- testid: ${TESTID}"
    echo "- cenário: ${SCENARIO}"
    echo "- instâncias: ${INSTANCES}"
    echo "- drenagem: ${DRAIN_TXT}"
    echo "- k6 exit code: ${K6_RC}"
    echo "- dashboard: ${DASH_URL}"
    echo
  } >> "$RESULT_FILE"
  log_info "resultado gravado em ${RESULT_FILE}"
fi

exit "$K6_RC"
