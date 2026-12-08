.PHONY: network up down logs ps

network:
	docker network inspect atelie-shared >/dev/null 2>&1 || docker network create atelie-shared
	docker network inspect atelie-observability-net >/dev/null 2>&1 || docker network create atelie-observability-net

up: network
	docker compose up -d --build --wait

down:
	docker compose down

logs:
	docker compose logs -f

ps:
	docker compose ps
