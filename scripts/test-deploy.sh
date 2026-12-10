#!/bin/bash
set -euo pipefail
# Use real Compose interpolation. Simulate operations that require a Docker daemon.
ATELIE_ROOT=$(mktemp -d)
export ATELIE_ROOT
REAL_DOCKER=$(command -v docker)
export REAL_DOCKER
trap 'rm -rf "$ATELIE_ROOT"' EXIT
cat > "$ATELIE_ROOT/docker" <<'EOF'
#!/bin/bash
case " $* " in
  *" config -q "*) exec "$REAL_DOCKER" "$@";;
  *" up "*) echo "$PWD" >> "$ATELIE_ROOT/up"
    if [[ -f $ATELIE_ROOT/fail ]]; then rm "$ATELIE_ROOT/fail"; exit 1; fi;;
  *" ps --all -q "*) echo "${!#}";;
  *" inspect -f "*) case "${!#}" in
    minio-init|rabbitmq-auth-init) echo exited:0:;;
    otel-collector|pyroscope|alloy|redis-exporter) echo running:0:;;
    *) echo running:0:healthy;;
  esac;;
  *" network inspect "*|*" pull "*|*" ps --all "*) ;;
  *) exit 50;;
esac
EOF
chmod +x "$ATELIE_ROOT/docker"
export PATH="$ATELIE_ROOT:$PATH" GITHUB_EVENT_NAME=workflow_dispatch
[[ $(command -v docker) == "$ATELIE_ROOT/docker" ]] || exit 1
fake_env() { sed -E 's/^([A-Z0-9_]+)=$/\1=placeholder/' "$1"; }
export AUDIT_ENV_FILE="$(fake_env audit/.env.example)"
export OBSERVABILITY_ENV_FILE="$(fake_env observability/.env.example)"
export REVISION="$(git rev-parse HEAD)"
export PROD_ENV_FILE="$(fake_env .env.example)"
export AUDIT_REF="ghcr.io/example/test@sha256:$(printf '%064d' 1)"
for component in stateful audit observability; do
 export COMPONENT=$component
 echo "Testing $COMPONENT"
 bash scripts/deploy-infra.sh
 old=$(tail -1 "$ATELIE_ROOT/up")
 touch "$ATELIE_ROOT/fail"
 if bash scripts/deploy-infra.sh; then exit 2; fi
 test "$(tail -1 "$ATELIE_ROOT/up")" = "$old"
 test ! -f "$ATELIE_ROOT/fail"
 test "$(readlink -e "$(dirname "$(dirname "$old")")/current")" = "$old"
 echo 'Rollback OK'
 bash scripts/deploy-infra.sh
 test "$(readlink -e "$(dirname "$(dirname "$old")")/previous")" = "$old"
done
export COMPONENT=audit GITHUB_EVENT_NAME=workflow_run
before=$(wc -l < "$ATELIE_ROOT/up")
bash scripts/deploy-infra.sh
test "$(wc -l < "$ATELIE_ROOT/up")" = "$before"
