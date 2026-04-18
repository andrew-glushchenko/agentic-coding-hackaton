export DOCKER_HOST ?= unix://$(HOME)/.rd/docker.sock

.PHONY: up down migrate build

build:
	docker compose build

up:
	docker compose up -d db
	docker compose run --rm migrate
	docker compose up app

down:
	docker compose down

migrate:
	docker compose run --rm migrate
