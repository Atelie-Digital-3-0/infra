#!/usr/bin/env bash
set -euo pipefail
umask 077
root=${ATELIE_ROOT:-/opt/atelie}
exec 9>"$root/.deploy.lock"
flock -w 600 9
[[ $REVISION == "$(git rev-parse HEAD)" ]] || exit 1

case "$COMPONENT" in
  stateful)
    services=(postgres postgres-monitor-init redis rabbitmq rabbitmq-auth-init keycloak-db keycloak minio minio-init)
    ;;
  observability)
    services=(otel-collector prometheus loki tempo grafana pyroscope alloy blackbox-exporter cadvisor node-exporter postgres-exporter postgres-exporter-audit redis-exporter)
    ;;
  audit) services=(log_service) ;;
  *) exit 2 ;;
esac
base="$root/infra/$COMPONENT"
if [[ $COMPONENT == audit && $GITHUB_EVENT_NAME == workflow_run ]]; then
  [[ -f "$base/current/audit-tree" ]] || { echo 'Deploy Audit manually first.' >&2; exit 1; }
  if [[ $(cat "$base/current/audit-tree") == "$(git rev-parse HEAD:audit)" ]]; then
    echo 'Audit unchanged.'
    exit 0
  fi
fi

mkdir -p "$base/releases"
release=$(mktemp -d "$base/releases/$REVISION.XXXXXXXX")
previous=$(readlink -e "$base/current" || true)

# Preserve read permissions on bind-mounted files used by non-root containers.
git archive HEAD prod.compose.yml audit/prod.compose.yml observability postgres rabbitmq keycloak |
  tar -xp -C "$release"
git rev-parse HEAD:audit > "$release/audit-tree"
printf '%s\n' "${AUDIT_ENV_FILE:?}" > "$release/audit/.env"
printf '%s\n' "${OBSERVABILITY_ENV_FILE:?}" > "$release/observability/.env"
printf '%s\n' "${PROD_ENV_FILE:?}" | sed -E '/^(AUDIT)_IMAGE=/d' > "$release/.env"
if [[ $COMPONENT != audit ]]; then
  # Compose interpolates all includes even when only stateful services are selected.
  AUDIT_REF=$(sed -n 's/^AUDIT_IMAGE=//p' "$root/infra/audit/current/.env" 2>/dev/null || true)
  AUDIT_REF=${AUDIT_REF:-ghcr.io/atelie/unused:bootstrap}
else
  [[ $AUDIT_REF =~ @sha256:[0-9a-f]{64}$ ]] || exit 1
fi
printf 'AUDIT_IMAGE=%s\n' "$AUDIT_REF" >> "$release/.env"
validator="$PWD/scripts/validate-prod-env.sh"
(cd "$release" && sh "$validator")

compose() {
  docker compose --env-file .env -f prod.compose.yml --profile full "$@"
}

cd "$release"
compose config -q
for network in atelie-shared atelie-observability-net; do
  docker network inspect "$network" >/dev/null 2>&1 || docker network create "$network" >/dev/null
done
compose pull "${services[@]}"


healthy() {
  local service id state
  for service in "${services[@]}"; do
    # Flyway creates the required table on first Core startup.
    [[ $service != postgres-monitor-init ]] || continue
    id=$(compose ps --all -q "$service") || return 1
    [[ -n $id ]] || return 1
    state=$(docker inspect -f '{{.State.Status}}:{{.State.ExitCode}}:{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$id") || return 1
    case "$service" in
      rabbitmq-auth-init|minio-init) [[ $state == exited:0:* ]] || return 1 ;;
      otel-collector|pyroscope|alloy|redis-exporter)
        [[ $state == running:0: || $state == running:0:healthy ]] || return 1 ;;
      *) [[ $state == running:0:healthy ]] || return 1 ;;
    esac
  done
}

start() {
  local deadline=$((SECONDS + 360))
  compose up -d --pull never "${services[@]}" || return 1
  until healthy; do
    (( SECONDS < deadline )) || return 1
    sleep 5
  done
}

link_release() {
  ln -sfn "$1" "$base/.$2.new"
  mv -Tf "$base/.$2.new" "$base/$2"
}

if start; then
  if [[ -f $previous/prod.compose.yml ]]; then
    link_release "$previous" previous
  fi
  link_release "$release" current
  echo "Deployed $REVISION"
else
  compose ps --all "${services[@]}" || true
  if [[ -f $previous/prod.compose.yml ]]; then
    echo 'Restoring previous configuration and images.' >&2
    cd "$previous"
    start || echo 'Rollback failed. Manual recovery required.' >&2
  else
    echo 'No previous release. Inspect the first deployment.' >&2
  fi
  exit 1
fi
