# Vapor Stack Addendum

_Passed to the Architect agent at runtime alongside `spec.md`. Explains the
specific choices available in this stack so the Architect can commit to them
without inventing alternatives._

## Committed choices (do not re-decide)

- Language: Swift 5.9+
- Web framework: Vapor 4
- ORM: Fluent with `fluent-postgres-driver`
- Database: PostgreSQL 16
- Auth: JWT via `vapor/jwt`, HMAC-SHA256
- WebSockets: Vapor's built-in `webSocket` route
- Static files: `FileMiddleware` from `Public/`
- Containerization: Docker + `docker-compose.yml`

## Scaling additions the Architect MUST include when the spec requires multi-instance WS

- Redis (via `swift-redis` or `vapor/redis`) as WS pub/sub backplane
- `REDIS_URL` environment variable
- Document in `plan.md` explicitly

## Things NOT in this stack (choose not to use)

- GraphQL (use REST)
- Server-rendered HTML for app pages (static frontend from `Public/`)
- Third-party auth libraries beyond `vapor/jwt`

## Migration file pattern

One migration per logical change. Name: `Create<Entity>.swift` or
`Add<Field>To<Entity>.swift`. Both `prepare` and `revert` implemented.

## UI smoke harness (profile-owned)

- Location: `framework/profiles/vapor/smoke_ui/` (run.sh, playwright.config.ts,
  tests/).
- Invoked by QA via `commands.json` key `smoke_ui`.
- UI-framework-agnostic: specs select by `data-testid` only (see
  `conventions.md` §UI element tagging). The Architect may pick any UI stack
  (plain HTML, React, Vue, Svelte, …) in `plan.md §5`; the Implementer is
  responsible for rendering the required testids regardless of that choice.
- State reset: `run.sh` calls `docker compose down -v` before boot so DB
  schema drift between runs never masks a failure.
