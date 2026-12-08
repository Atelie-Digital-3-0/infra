#!/bin/sh
set -e

echo "Executando migrações do banco de dados..."
attempt=0
until alembic upgrade head; do
    attempt=$((attempt + 1))
    if [ "$attempt" -ge "${MIGRATION_RETRY_ATTEMPTS:-30}" ]; then
        echo "Falha ao executar migrations após $attempt tentativas." >&2
        exit 1
    fi
    echo "Banco ainda indisponível; nova tentativa em ${MIGRATION_RETRY_DELAY_SECONDS:-5}s ($attempt/${MIGRATION_RETRY_ATTEMPTS:-30})." >&2
    sleep "${MIGRATION_RETRY_DELAY_SECONDS:-5}"
done

if [ -n "${OBS_MONITOR_PASSWORD:-}" ]; then
    echo "Sincronizando permissões do usuário obs_monitor..."
    python scripts/observability/setup_obs_monitor.py || true
fi

echo "Iniciando o FastAPI..."
exec uvicorn --host 0.0.0.0 --port 8000 src.main:app --proxy-headers --forwarded-allow-ips=*
