#!/bin/sh
set -eu

audit_db=${AUDIT_DATABASE:-atelie_audit}
audit_user=${AUDIT_DATABASE_USERNAME:-audit_user}
audit_password=${AUDIT_DATABASE_PASSWORD:?AUDIT_DATABASE_PASSWORD is required}
monitor_password=${OBS_MONITOR_PASSWORD:?OBS_MONITOR_PASSWORD is required}
case "$audit_db" in
  *[!a-zA-Z0-9_]*|'') echo 'AUDIT_DATABASE must contain only letters, digits and underscores' >&2; exit 1 ;;
esac
case "$audit_user" in
  *[!a-zA-Z0-9_]*|'') echo 'AUDIT_DATABASE_USERNAME must contain only letters, digits and underscores' >&2; exit 1 ;;
esac
psql --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" <<'SQL'
\getenv audit_user AUDIT_DATABASE_USERNAME
\getenv audit_password AUDIT_DATABASE_PASSWORD
\getenv monitor_password OBS_MONITOR_PASSWORD
SELECT format('CREATE ROLE %I WITH LOGIN PASSWORD %L', :'audit_user', :'audit_password')
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'audit_user')
\gexec
SELECT format('CREATE ROLE %I WITH LOGIN PASSWORD %L', 'obs_monitor', :'monitor_password')
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'obs_monitor')
\gexec
SQL

if [ "$audit_db" != "$POSTGRES_DB" ]; then
  exists=$(psql --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" --tuples-only --no-align \
    --command="SELECT 1 FROM pg_database WHERE datname = '$audit_db'")
  if [ "$exists" != 1 ]; then
    createdb --username "$POSTGRES_USER" --maintenance-db "$POSTGRES_DB" --owner "$audit_user" "$audit_db"
  fi
fi
