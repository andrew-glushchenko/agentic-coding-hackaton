# Vapor Profile — Acceptance Extras

_Merged with the universal acceptance contract when the Reviewer runs._

- [ ] All route handlers are `async` (no completion-handler style)
- [ ] DTOs live in the same file as their controller (not in separate files)
- [ ] Models + their migrations live in one file
- [ ] `swift build` produces zero warnings
- [ ] `swift test` passes against a real Postgres (not mocked)
- [ ] `docker compose up` brings the full stack (db + migrate + app) to healthy
- [ ] `make dev` works on the host against the Dockerized DB
- [ ] If WS is used across multiple instances: Redis pub/sub is wired, not
      in-memory fan-out
- [ ] `FileMiddleware` is registered before route handlers so `/` serves
      `Public/index.html`
- [ ] `framework/profiles/vapor/smoke_ui/run.sh` exits 0 (Playwright green)
- [ ] UI flow ACs in the spec are covered by the profile's Playwright specs;
      every user-facing element those specs select carries a `data-testid`
      matching the table in `conventions.md`
- [ ] `smoke_ui` resets Docker state (`docker compose down -v`) before booting
      so schema drift between runs cannot mask a failure
