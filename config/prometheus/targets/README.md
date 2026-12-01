# Alvos por arquivo (file_sd)

Serviços externos são descobertos por arquivos `targets/<job>.yml`. O repositório versiona
apenas `*.yml.example`; os `.yml` reais são criados na integração de cada serviço.

## Como ativar
1. Copie `<job>.yml.example` para `<job>.yml`.
2. Descomente o alvo e ajuste host:porta e labels (`service_name`, `env`).
3. Não é preciso reiniciar: o Prometheus relê os arquivos a cada 30s (`refresh_interval`).

## Formato
```yaml
- targets: ["host:porta"]
  labels:
    service_name: nome
    env: dev
```
Arquivos: rabbitmq (também usado por rabbitmq-detailed), keycloak, minio, services,
blackbox-http, blackbox-health, blackbox-tls, blackbox-tcp. Nos jobs blackbox o alvo é a
URL sondada (em blackbox-tcp, `host:porta`).
Se o `.yml` não existir, o Prometheus apenas registra aviso em log.
