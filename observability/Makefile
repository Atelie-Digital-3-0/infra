.DEFAULT_GOAL := help
DC := docker compose
S ?=

.PHONY: help env targets-dev up up-full up-infra up-rum up-profiling down ps logs validate smoke lgpd load-test prod-config prod-lite-config

help: ## Lista os alvos disponíveis
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  %-18s %s\n", $$1, $$2}'

env: ## Copia .env.example para .env se não existir
	@test -f .env || (cp .env.example .env && echo ".env criado")

targets-dev: ## Ativa targets file_sd padrão de dev (rabbitmq, keycloak, minio, blackbox-health, blackbox-tcp)
	@for j in rabbitmq keycloak minio blackbox-health blackbox-tcp; do \
		dst="config/prometheus/targets/$$j.yml"; \
		if [ ! -f "$$dst" ] || ! grep -q '^[[:space:]]*-[[:space:]]*targets:' "$$dst"; then \
			sed -E '2,$$s/^# (- targets:|  labels:|    )/\1/' "config/prometheus/targets/$$j.yml.example" > "$$dst"; \
			echo "$$dst ativado"; \
		fi; \
	done

up: ## Sobe o core (collector, prometheus, loki, tempo, grafana)
	$(DC) up -d

up-full: ## Sobe tudo exceto k6 (--profile full)
	$(DC) --profile full up -d

up-infra: ## Sobe core + exporters de infra
	$(DC) --profile infra up -d

up-rum: ## Sobe core + Alloy (Faro/RUM)
	$(DC) --profile rum up -d

up-profiling: ## Sobe core + Pyroscope
	$(DC) --profile profiling up -d

down: ## Derruba a stack (todos os perfis) e remove órfãos
	$(DC) --profile full --profile loadtest down --remove-orphans

ps: ## Lista os containers
	$(DC) --profile full --profile loadtest ps

logs: ## Logs; use S=<servico> para filtrar
	$(DC) --profile full logs -f --tail=200 $(S)

validate: ## Validação estática das configs
	./scripts/validate.sh

smoke: ## Smoke test com a stack de pé
	./scripts/smoke-test.sh

lgpd: ## Teste de redação de PII (LGPD)
	./scripts/test-lgpd.sh

load-test: ## Teste de carga k6 (repassa K6_TARGET_URL, VUS, DURATION)
	K6_TARGET_URL="$(K6_TARGET_URL)" VUS="$(VUS)" DURATION="$(DURATION)" ./scripts/run-load-test.sh

prod-config: ## Valida compose.yaml + compose.prod.yaml
	$(DC) -f compose.yaml -f compose.prod.yaml config -q

prod-lite-config: ## Valida compose.yaml + compose.prod-lite.yaml
	$(DC) -f compose.yaml -f compose.prod-lite.yaml config -q
