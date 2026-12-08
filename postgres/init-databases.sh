#!/bin/sh
set -eu

audit_db=${AUDIT_DATABASE:-atelie_audit}
if [ "$audit_db" != "$POSTGRES_DB" ]; then
  psql --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" --set=ON_ERROR_STOP=1 \
    --command="SELECT 'CREATE DATABASE \"$audit_db\"' WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = '$audit_db')\gexec"
fi
