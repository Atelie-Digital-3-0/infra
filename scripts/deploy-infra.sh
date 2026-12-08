#!/bin/sh
set -eu
component=${1:?component required}
sha=${2:?deployment SHA required}
case "$component" in
  audit) services='log_service'; health_services='log_service';;
  stateful)
    services='postgres postgres-monitor-init redis rabbitmq rabbitmq-auth-init keycloak-db keycloak minio minio-init'
    # This init waits for the Core Flyway migration; don't block the first Core deploy on it.
    health_services='postgres redis rabbitmq rabbitmq-auth-init keycloak-db keycloak minio minio-init'
    ;;
  observability)
    services='otel-collector prometheus loki tempo grafana pyroscope alloy blackbox-exporter cadvisor node-exporter postgres-exporter postgres-exporter-audit redis-exporter'
    health_services=$services
    ;;
  *) echo 'Unknown infrastructure component.' >&2; exit 2;;
esac
compose() {
  docker compose --env-file .env -f prod.compose.yml --profile full --profile infra --profile rum "$@"
}

docker network inspect atelie-shared >/dev/null 2>&1 || docker network create atelie-shared >/dev/null
docker network inspect atelie-observability-net >/dev/null 2>&1 || docker network create atelie-observability-net >/dev/null
compose config -q
backup=".backups/$sha.tar.gz"
previous_audit_file=".backups/$sha.audit-image"
if [ "$component" = audit ] && [ -s "$previous_audit_file" ]; then
  previous_audit_image=$(cat "$previous_audit_file")
else
  previous_audit_image=
fi

compose pull $services
compose up -d --no-deps $services

healthy() {
  for service in $health_services; do
    id=$(compose ps -q "$service")
    [ -n "$id" ] || return 1
    status=$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$id")
    if [ "$status" = exited ]; then
      [ "$(docker inspect --format '{{.State.ExitCode}}' "$id")" = 0 ] || return 1
    else
      [ "$status" = healthy ] || return 1
    fi
  done
}

attempt=0
until healthy; do
  attempt=$((attempt + 1))
  if [ "$attempt" -ge 48 ]; then
    echo 'Infrastructure healthcheck failed; attempting Compose configuration rollback.' >&2
    if [ -s "$backup" ]; then
      tar -xzf "$backup" -C .
      if [ "$component" = audit ] && [ -n "$previous_audit_image" ]; then
        tmp=$(mktemp .env.XXXXXX)
        awk -v image="$previous_audit_image" 'BEGIN{found=0} index($0,"AUDIT_IMAGE=")==1{print "AUDIT_IMAGE=" image;found=1;next}{print} END{if(!found)print "AUDIT_IMAGE=" image}' .env > "$tmp"
        chmod 600 "$tmp"; mv "$tmp" .env
      fi
      compose up -d --no-deps --pull never $services || true
    else
      echo 'No previous Compose snapshot exists; this was the first deployment.' >&2
    fi
    exit 1
  fi
  sleep 5
done

compose ps $services
