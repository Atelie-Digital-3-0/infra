# Teste manual do receptor Faro (Alloy)

Payload ficticio em `faro-payload.json` (sem PII real; CPF de exemplo 123.456.789-09).
Requer a stack com o perfil `rum` (ou `full`) no ar.

```bash
curl -i -X POST http://127.0.0.1:12347/collect \
  -H "Content-Type: application/json" \
  -H "x-api-key: ${FARO_API_KEY:-change-me}" \
  -H "Origin: ${ATELIE_WEB_ORIGIN:-http://localhost:5173}" \
  --data @tests/rum/faro-payload.json
```

Esperado: HTTP 200/202. No Grafana (Loki), `{source="faro"}` deve mostrar a
mensagem com o CPF mascarado (`***.***.***-**`).
