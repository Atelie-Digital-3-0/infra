# Teste LGPD ponta a ponta

Prova que a redação de PII do OTel Collector funciona do envio ao armazenamento:

- envia um log e um trace OTLP/HTTP com PII fictícia (CPF, CNPJ, e-mail, Bearer token);
- lê de volta do Loki e do Tempo e confirma que **nenhum** valor sensível sobrou no JSON bruto;
- confirma que o header `authorization` sumiu do span;
- confirma que `checkout_id` (atributo inofensivo) foi **preservado** (redação não destrutiva);
- confirma a correlação: o `trace_id` do log no Loki é o enviado.

## Como rodar

```bash
make up && make lgpd
```

Variáveis sobrescrevíveis: `OTLP_HTTP_URL` (padrão `http://127.0.0.1:4318`), `LOKI_URL` (`http://127.0.0.1:3100`), `TEMPO_URL` (`http://127.0.0.1:3200`), `WAIT_TIMEOUT` (60s).

`scripts/test-lgpd.sh --dry-run` apenas renderiza e valida os payloads com `jq` (não precisa da stack).

Requer `curl`, `jq` e `openssl` (ou `od`). Todos os dados são fictícios.
