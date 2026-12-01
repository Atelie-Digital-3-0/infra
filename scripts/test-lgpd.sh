#!/usr/bin/env bash
# Teste LGPD ponta a ponta: envia PII fictícia ao collector e verifica Loki/Tempo.
# Uso: scripts/test-lgpd.sh [--dry-run]   (dry-run só renderiza e valida os payloads)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/common.sh
source "$ROOT/scripts/lib/common.sh"

OTLP_HTTP_URL="${OTLP_HTTP_URL:-http://127.0.0.1:4318}"
LOKI_URL="${LOKI_URL:-http://127.0.0.1:3100}"
TEMPO_URL="${TEMPO_URL:-http://127.0.0.1:3200}"
WAIT_TIMEOUT="${WAIT_TIMEOUT:-60}"
TPL_DIR="$ROOT/tests/lgpd"
DRY_RUN=0
[ "${1:-}" = "--dry-run" ] && DRY_RUN=1

require_cmd curl
require_cmd jq

# rand_hex <n_bytes>: hex aleatório (openssl ou od).
rand_hex() {
  if have_cmd openssl; then openssl rand -hex "$1"
  else od -An -N"$1" -tx1 /dev/urandom | tr -d ' \n'; fi
}

# render <template>: substitui os placeholders.
render() {
  sed -e "s/__TRACE_ID__/$TRACE_ID/g" -e "s/__SPAN_ID__/$SPAN_ID/g" \
      -e "s/__TS_END__/$TS_END/g" -e "s/__TS__/$TS/g" "$1"
}

TRACE_ID="$(rand_hex 16)"
SPAN_ID="$(rand_hex 8)"
# date +%s%N não existe no macOS; usa segundos * 1e9 (precisão suficiente).
TS="$(($(date +%s) * 1000000000))"
TS_END="$((TS + 1000000))"

LOG_BODY="$(render "$TPL_DIR/log.json.tmpl")"
TRACE_BODY="$(render "$TPL_DIR/trace.json.tmpl")"

if printf '%s' "$LOG_BODY" | jq -e . >/dev/null; then log_ok "payload de log é JSON válido"; else log_fail "payload de log inválido"; fi
if printf '%s' "$TRACE_BODY" | jq -e . >/dev/null; then log_ok "payload de trace é JSON válido"; else log_fail "payload de trace inválido"; fi

if [ "$DRY_RUN" = "1" ]; then
  log_info "dry-run: nada enviado (trace_id=$TRACE_ID span_id=$SPAN_ID)"
  summary_and_exit
fi

post() { # post <path> <body>
  curl -fsS --max-time 10 -H 'Content-Type: application/json' -d "$2" "$OTLP_HTTP_URL$1" >/dev/null
}
if post /v1/logs "$LOG_BODY"; then log_ok "log enviado ao collector"; else log_fail "falha ao enviar log"; summary_and_exit; fi
if post /v1/traces "$TRACE_BODY"; then log_ok "trace enviado ao collector"; else log_fail "falha ao enviar trace"; summary_and_exit; fi

# Consulta Loki (últimos 15 min) filtrando pelo trace_id (structured metadata).
loki_query() {
  local start end
  end="$(($(date +%s) * 1000000000 + 60000000000))"
  start="$((end - 900000000000))"
  curl -fsS --max-time 10 -G "$LOKI_URL/loki/api/v1/query_range" \
    --data-urlencode "query={service_name=\"lgpd-test\"} | trace_id=\"$TRACE_ID\"" \
    --data-urlencode "start=$start" --data-urlencode "end=$end" --data-urlencode "limit=10" 2>/dev/null
}

LOKI_JSON=""; TEMPO_JSON=""
deadline=$((SECONDS + WAIT_TIMEOUT))
while [ "$SECONDS" -lt "$deadline" ]; do
  if [ -z "$LOKI_JSON" ]; then
    out="$(loki_query || true)"
    if [ -n "$out" ] && [ "$(printf '%s' "$out" | jq '[.data.result[]?.values[]?] | length' 2>/dev/null || echo 0)" -gt 0 ]; then LOKI_JSON="$out"; fi
  fi
  if [ -z "$TEMPO_JSON" ]; then
    out="$(curl -fsS --max-time 10 "$TEMPO_URL/api/traces/$TRACE_ID" 2>/dev/null || true)"
    if [ -n "$out" ] && printf '%s' "$out" | jq -e . >/dev/null 2>&1; then TEMPO_JSON="$out"; fi
  fi
  [ -n "$LOKI_JSON" ] && [ -n "$TEMPO_JSON" ] && break
  sleep 3
done

if [ -n "$LOKI_JSON" ]; then log_ok "log encontrado no Loki"; else log_fail "log NÃO encontrado no Loki em ${WAIT_TIMEOUT}s"; fi
if [ -n "$TEMPO_JSON" ]; then log_ok "trace encontrado no Tempo"; else log_fail "trace NÃO encontrado no Tempo em ${WAIT_TIMEOUT}s"; fi

SENSITIVE=("123.456.789-09" "12345678909" "fulano@example.com" "eyFAKE.TOKEN.123" "12.345.678/0001-95")
check_absent() { # check_absent <nome> <json>
  local name="$1" json="$2" s
  [ -n "$json" ] || { log_fail "$name: sem dados para verificar PII"; return; }
  for s in "${SENSITIVE[@]}"; do
    if printf '%s' "$json" | grep -qF -- "$s"; then log_fail "$name contém PII: $s"; else log_ok "$name sem '$s'"; fi
  done
}
check_absent "Loki" "$LOKI_JSON"
check_absent "Tempo" "$TEMPO_JSON"

if [ -n "$TEMPO_JSON" ]; then
  # Atributo authorization não pode existir em nenhum span (chave presente = FAIL).
  if printf '%s' "$TEMPO_JSON" | jq -e '[.. | objects | select(.key? == "http.request.header.authorization")] | length == 0' >/dev/null; then
    log_ok "atributo authorization ausente no span"
  else log_fail "atributo authorization presente no span"; fi
  if printf '%s' "$TEMPO_JSON" | grep -qF "3f8a1c2e-7b4d-4e6a-9c15-0d2b8e7f4a61"; then
    log_ok "checkout_id preservado no trace"
  else log_fail "checkout_id removido do trace (redação destrutiva)"; fi
fi
if [ -n "$LOKI_JSON" ]; then
  if printf '%s' "$LOKI_JSON" | grep -qF "3f8a1c2e-7b4d-4e6a-9c15-0d2b8e7f4a61"; then
    log_ok "checkout_id preservado no log"
  else log_fail "checkout_id removido do log (redação destrutiva)"; fi
  # Correlação: trace_id aparece como valor (metadata/label) no resultado do Loki.
  if printf '%s' "$LOKI_JSON" | jq -e --arg id "$TRACE_ID" '[.. | strings | select(. == $id)] | length > 0' >/dev/null; then
    log_ok "trace_id do log no Loki == trace_id enviado"
  else log_fail "trace_id do log no Loki difere do enviado"; fi
fi

summary_and_exit
