#!/bin/sh
set -eu

echo 'Waiting for Flyway to create integration.outbox_event...'
until psql -h postgres -v ON_ERROR_STOP=1 -Atc \
  "SELECT to_regclass('integration.outbox_event')" | grep -qx 'integration.outbox_event'; do
  sleep 5
done

echo 'Applying idempotent PostgreSQL observability grants...'
exec psql -h postgres -v ON_ERROR_STOP=1 -f /scripts/observability-core.sql
