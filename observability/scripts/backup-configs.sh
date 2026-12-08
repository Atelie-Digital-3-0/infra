#!/usr/bin/env bash
# Backup das configurações da stack (e, opcionalmente, snapshot do TSDB do Prometheus).
#
# Uso: scripts/backup-configs.sh [--include-env] [--with-prometheus-snapshot] [--out-dir DIR] [-h|--help]
#   --include-env                inclui o .env no tar.gz (CONTÉM SEGREDOS: guarde cifrado)
#   --with-prometheus-snapshot   pede um snapshot ao Prometheus (/api/v1/admin/tsdb/snapshot)
#                                e o copia para o diretório de backup. Exige que o Prometheus
#                                suba com --web.enable-admin-api, que NÃO é habilitado por padrão
#                                (a API de admin permite apagar séries). Habilite só pontualmente.
#   --out-dir DIR                destino (default: ./backups)
# Variáveis: PROMETHEUS_URL (default http://127.0.0.1:9090), PROM_SERVICE (default prometheus).
# Saída: backups/atelie-observability-configs-<UTC>.tar.gz
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

INCLUDE_ENV=0
WITH_SNAPSHOT=0
OUT_DIR="$ROOT/backups"
PROMETHEUS_URL="${PROMETHEUS_URL:-http://127.0.0.1:9090}"
PROM_SERVICE="${PROM_SERVICE:-prometheus}"

while [ $# -gt 0 ]; do
  case "$1" in
    --include-env) INCLUDE_ENV=1; shift ;;
    --with-prometheus-snapshot) WITH_SNAPSHOT=1; shift ;;
    --out-dir) OUT_DIR="${2:?--out-dir exige um diretório}"; shift 2 ;;
    -h|--help) sed -n '2,12p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "argumento desconhecido: $1" >&2; exit 2 ;;
  esac
done

STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$OUT_DIR"
ARCHIVE="$OUT_DIR/atelie-observability-configs-$STAMP.tar.gz"

# Só entra o que existe (compose.prod*.yaml podem não existir em checkouts antigos).
ITEMS=()
for p in config compose.yaml compose.prod.yaml compose.prod-lite.yaml .env.example; do
  [ -e "$p" ] && ITEMS+=("$p")
done

if [ "$INCLUDE_ENV" -eq 1 ]; then
  if [ -f .env ]; then
    echo "AVISO: o .env contém segredos (senhas, client secret OIDC, webhooks)." >&2
    echo "       Guarde este backup cifrado e fora do repositório." >&2
    ITEMS+=(.env)
  else
    echo "AVISO: --include-env pedido, mas .env não existe; ignorando." >&2
  fi
fi

tar -czf "$ARCHIVE" "${ITEMS[@]}"
chmod 600 "$ARCHIVE"
echo "backup de configs: $ARCHIVE"

if [ "$WITH_SNAPSHOT" -eq 1 ]; then
  command -v curl >/dev/null || { echo "curl é necessário para o snapshot" >&2; exit 1; }
  command -v jq >/dev/null || { echo "jq é necessário para o snapshot" >&2; exit 1; }

  RESP="$(curl -fsS -X POST "$PROMETHEUS_URL/api/v1/admin/tsdb/snapshot" 2>&1)" || {
    echo "FALHA no snapshot: $RESP" >&2
    echo "Dica: a admin API exige --web.enable-admin-api no Prometheus (desligado por padrão)." >&2
    exit 1
  }
  NAME="$(printf '%s' "$RESP" | jq -r '.data.name // empty')"
  [ -n "$NAME" ] || { echo "resposta inesperada do Prometheus: $RESP" >&2; exit 1; }

  SNAP_DIR="$OUT_DIR/prometheus-snapshot-$STAMP"
  mkdir -p "$SNAP_DIR"
  # O snapshot fica em /prometheus/snapshots/<nome> dentro do container.
  docker compose cp "$PROM_SERVICE:/prometheus/snapshots/$NAME" "$SNAP_DIR/$NAME"
  tar -czf "$SNAP_DIR.tar.gz" -C "$OUT_DIR" "prometheus-snapshot-$STAMP"
  rm -rf "$SNAP_DIR"
  # Remove o snapshot de dentro do container para não consumir o volume.
  docker compose exec -T "$PROM_SERVICE" rm -rf "/prometheus/snapshots/$NAME" 2>/dev/null || true
  echo "snapshot do Prometheus: $SNAP_DIR.tar.gz"
fi
