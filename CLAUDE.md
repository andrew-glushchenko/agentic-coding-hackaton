# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview
Swift Vapor web application with PostgreSQL, JWT auth, and WebSocket support. Containerized with Docker.

## Build & Run Commands
- `swift build` — compile the project
- `swift run App serve` — run locally (needs PostgreSQL running)
- `swift run App migrate --yes` — run database migrations
- `make up` — start full Docker stack (db + migrate + app)
- `make down` — stop Docker stack
- `make migrate` — run migrations via Docker
- `make build` — rebuild Docker images
- `swift test` — run tests (needs test database)

## Architecture
- **6 source files** in `Sources/App/` — intentionally flat, no nested folders
- `entrypoint.swift` — `@main` entry point
- `configure.swift` — database, JWT, middleware setup
- `routes.swift` — all route registration + WebSocket echo endpoint
- `User.swift` — Fluent model AND migration in one file
- `AuthController.swift` — register/login + JWT payload + request/response DTOs inline
- `UserController.swift` — protected user endpoints + response DTO inline
- DTOs live inside their controller files, not in separate files
- Uses Vapor's built-in `JWTPayloadAuthenticator` — no custom middleware

## Key Conventions
- Modern Swift concurrency (async/await) throughout
- All API routes prefixed with `/api/`
- WebSocket routes prefixed with `/ws/`
- Database config via environment variables: `DATABASE_HOST`, `DATABASE_NAME`, `DATABASE_USERNAME`, `DATABASE_PASSWORD`
- JWT secret via `JWT_SECRET` environment variable
- Static frontend served from `Public/` directory via `FileMiddleware`

## Dependencies
- vapor/vapor, vapor/fluent, vapor/fluent-postgres-driver, vapor/jwt
