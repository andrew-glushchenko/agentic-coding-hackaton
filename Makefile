export DOCKER_HOST ?= unix://$(HOME)/.rd/docker.sock

.PHONY: up down migrate build dev redis-up smoke-ui

build:
	docker compose build

up:
	docker compose up -d db redis
	docker compose run --rm migrate
	docker compose up app

down:
	docker compose down

migrate:
	docker compose run --rm migrate

dev:
	docker compose up -d db redis
	swift run App migrate --yes
	swift run App serve --hostname 0.0.0.0 --port 8080

redis-up:
	docker compose up -d redis

smoke-ui:
	framework/profiles/vapor/smoke_ui/run.sh
