# Online Chat Server

A Vapor-based chat server supporting registration, personal dialogs, rooms,
attachments, presence, and realtime updates via WebSockets.

## Prerequisites

- Swift 6.0+ toolchain
- Docker + Docker Compose
- Postgres 16 (provided by the compose stack)
- Redis 7 (provided by the compose stack)

## Setup

```bash
docker compose build
docker compose up -d db redis
make migrate
```

## Run

Full stack (db + redis + app) in Docker:

```bash
make up
```

The app listens on `http://localhost:8080/`. The static SPA is served from
`Public/` via `FileMiddleware`; the JSON API lives under `/api/`; WebSocket
channels attach to `/ws/realtime`.

Local (host-side) binary against the Dockerized services:

```bash
make dev
```

Shut everything down:

```bash
make down
```

## Test

Tests are integration-level and run against a real Postgres (and Redis
where the suite exercises realtime fan-out). Start the backing services,
then run the suite:

```bash
docker compose up -d db redis
swift test
```

## API summary

See `framework/runs/011-hackathon-resume2/spec.md` §6 for the complete surface.
Every endpoint lives under `/api/`; WebSocket channels (WS-1..WS-6) are
defined in §6.2 and reachable at `/ws/realtime`. The handshake authenticates
via `?token=<access-jwt>` (browsers cannot set headers on `new WebSocket`).

Error responses follow the spec §6.3 envelope:
`{ "error": { "code": string, ... } }`.

## Auth model

- Short-lived JWT access tokens (HS256, 15 min TTL) embed `sessionId` and
  are verified against the server-side `Session` row on every request.
  A revoked session fails the next request within 5 s (AC-16, FR-21).
- Refresh is long-lived: `POST /api/auth/refresh` with the opaque
  `sessionSecret` returned once at sign-in mints a new access token.
- Persistent sessions never auto-sign-out from inactivity alone
  (AC-48, FR-7).

## UI smoke (Playwright)

End-to-end UI coverage lives in the Vapor profile's smoke harness:

```bash
framework/profiles/vapor/smoke_ui/run.sh
```

It builds the full compose stack, boots the app, waits for readiness on
`http://localhost:8080`, and runs Playwright specs against the rendered
SPA. Specs in `_stack/` are profile-owned; specs in `app/` belong to
this run and assert AC-45 (scroll pinning) / AC-46 (multi-line composer).

## Load test (opt-in)

AC-49 (95% of room-message fan-out within 3 s for a 50-member room
under 300 concurrent tabs) is gated to avoid flakiness in the default
test run. To execute it:

```bash
LOAD_TEST=1 swift test --filter RealtimeDelivery
```

## Graceful shutdown (OPS-5)

`Sources/App/entrypoint.swift` installs `WebSocketDrainLifecycle` on
`app.lifecycle`. On `SIGTERM` / `SIGINT` Vapor drives the lifecycle
shutdown chain before closing the HTTP server, and the drain handler
closes every registered WebSocket with code `.goingAway` (≤ 5 s
timeout). Clients observe a clean close frame rather than a socket
reset and reconnect on the next page load.

## Configuration

All configuration is read from environment variables — see
`.env.example` for the complete list. No secrets are committed.

| Variable                       | Default                        |
| ------------------------------ | ------------------------------ |
| `DATABASE_HOST`                | `localhost`                    |
| `DATABASE_PORT`                | `5432`                         |
| `DATABASE_NAME`                | `vapor_db`                     |
| `DATABASE_USERNAME`            | `vapor`                        |
| `DATABASE_PASSWORD`            | `vapor_password`               |
| `JWT_SECRET`                   | dev default                    |
| `REDIS_URL`                    | `redis://localhost:6379`       |
| `REDIS_HOST` / `REDIS_PORT`    | `localhost` / `6379`           |
| `REALTIME_BROKER_SUBSCRIBE`    | unset (set to `1` in multi-instance deploys) |
| `CORS_ALLOWED_ORIGINS`         | (empty ⇒ CORS disabled)        |
| `MAIL_DELIVERY`                | `file`                         |
| `MAIL_FILE_DIR`                | `var/mail`                     |
| `ATTACHMENT_DIR`               | `var/attachments`              |
| `ACCESS_TOKEN_TTL_MINUTES`     | `15`                           |
| `SESSION_REFRESH_WINDOW_HOURS` | `24`                           |
| `AUTH_RATE_LIMIT_PER_MINUTE`   | `10`                           |
| `PASSWORD_RESET_TTL_MINUTES`   | `30`                           |
| `LOG_LEVEL`                    | Vapor default                  |
| `LOAD_TEST`                    | unset (set to `1` to run AC-49) |
| `SMOKE_UI_BASE_URL`            | `http://localhost:8080`        |
