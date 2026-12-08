#!/usr/bin/env bash
# Verificação de um serviço integrado (spec §10). Uso: SERVICE=atelie-core ./verify-service.sh
set -euo pipefail
SERVICE="${SERVICE:?defina SERVICE (ex.: atelie-core)}"
PROM_URL="${PROM_URL:-http://127.0.0.1:9090}"
LOKI_URL="${LOKI_URL:-http://127.0.0.1:3100}"
TEMPO_URL="${TEMPO_URL:-http://127.0.0.1:3200}"
fail=0
ok() { echo "OK    $*"; }
ko() { echo "FALHA $*"; fail=1; }

# Prometheus: target raspado (up == 1)
up="$(curl -fsS -G "$PROM_URL/api/v1/query" --data-urlencode "query=(up{job=\"$SERVICE\"} or up{service_name=\"$SERVICE\"})" | jq '[.data.result[]|select(.value[1]=="1")]|length')"
[ "$up" -ge 1 ] && ok "prometheus: $up target(s) up" || ko "prometheus: nenhum target up para job=$SERVICE"

# Réplicas distintas (service.instance.id)
inst="$(curl -fsS -G "$PROM_URL/api/v1/query" --data-urlencode "query=count(count by (instance)((up{job=\"$SERVICE\"} or up{service_name=\"$SERVICE\"})))" | jq -r '.data.result[0].value[1] // "0"')"
ok "instâncias distintas: $inst"

# Tempo: traces recentes por service.name
n="$(curl -fsS -G "$TEMPO_URL/api/search" --data-urlencode "q={resource.service.name=\"$SERVICE\"}" --data-urlencode "limit=5" | jq '.traces|length')"
[ "$n" -ge 1 ] && ok "tempo: $n trace(s)" || ko "tempo: sem traces para $SERVICE"

# Loki: logs JSON recentes por service_name
l="$(curl -fsS -G "$LOKI_URL/loki/api/v1/query_range" --data-urlencode "query={service_name=\"$SERVICE\"}" --data-urlencode "limit=5" | jq '[.data.result[]?.values[]?]|length')"
[ "$l" -ge 1 ] && ok "loki: $l linha(s)" || ko "loki: sem logs para $SERVICE"

exit "$fail"
