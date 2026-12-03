# Versões de imagens

Tags pinadas (nunca `latest`). Coluna "verificada": resultado de `docker manifest inspect` em 2026-11-30.

| imagem | tag | motivo | verificada |
|---|---|---|---|
| `otel/opentelemetry-collector-contrib` | `0.123.0` | Collector OTLP único; schema de config conhecido | sim |
| `prom/prometheus` | `v3.3.0` | TSDB de métricas, remote-write, exemplars, native histograms | sim |
| `grafana/loki` | `3.5.0` | Logs com structured metadata | sim |
| `grafana/tempo` | `2.7.2` | Traces e metrics-generator | sim |
| `grafana/pyroscope` | `1.13.0` | Continuous profiling | sim |
| `grafana/grafana` | `12.0.0` | UI, provisioning, alerting, OIDC | sim |
| `grafana/alloy` | `v1.8.2` | Receiver Faro (RUM) | sim |
| `prom/blackbox-exporter` | `v0.26.0` | Probes HTTP/TCP | sim |
| `gcr.io/cadvisor/cadvisor` | `v0.55.1` | Métricas de containers (compatível com Docker Engine 29+ / containerd snapshotter) | sim |
| `prom/node-exporter` | `v1.9.1` | Métricas de host | sim |
| `prometheuscommunity/postgres-exporter` | `v0.17.1` | Métricas do PostgreSQL | sim |
| `oliver006/redis_exporter` | `v1.70.0` | Métricas do Redis | sim |
| `grafana/k6` | `1.0.0` | Teste de carga (perfil loadtest) | sim |
| `ghcr.io/open-telemetry/opentelemetry-collector-contrib/telemetrygen` | `v0.123.0` | Geração de telemetria sintética nos testes | sim |
