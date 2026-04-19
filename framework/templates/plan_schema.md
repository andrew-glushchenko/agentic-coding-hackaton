# Plan Schema

Artifact produced by the Architect. Consumed by the Implementer and later
cross-checked by the Reviewer. The plan is the bridge between neutral
requirements (spec.md) and stack-specific code.

**Format:** Markdown, UTF-8, single file. No frontmatter.

## Vocabulary

- **Profile** — a directory under `framework/profiles/` describing a
  target stack: scaffold, conventions, commands, addendum, acceptance
  extras.
- **Acceptance Contract** — the universal "done" checklist at
  `framework/policy/acceptance_contract.md`, merged with the active
  profile's `acceptance_extras.md`.
- **Backlink** — a parenthetical reference to the spec item a plan item
  derives from, e.g., `(from spec §6 EP-3)` or `(from spec §5 ENT-2)`.
  Every non-boilerplate plan item MUST backlink.
- **ID prefixes introduced here:** TASK-N (build order steps),
  MIG-N (migrations), DEP-N (dependency additions), ENV-N (env/config
  changes), RISK-N (risks).

## Rules the Architect must follow

- **Commit to technology choices.** The spec forbids them; this plan
  requires them. Every stack decision is declared here once, explicitly.
- **Backlink every item** to the spec section that drove it, or mark it
  as an Architect-driven addition with a one-line rationale.
- **Plumbing files** (e.g., `configure.swift`, `Package.swift`,
  `docker-compose.yml`) that have no spec clause driving them are tagged
  `(plumbing)` in lieu of a backlink.
- **Do not re-litigate the spec.** If a spec section is ambiguous, add
  to §14 Open Items — do not patch in a guess.
- **Declare green-state checkpoints.** Every TASK-N in §12 must state
  which ACs (from spec §10) pass after that step. "Green" is provable,
  not aspirational.
- **Every NFR and security clause from spec §8/§9 must be addressed**
  in §8, §9, or marked deferred with a reason.

---

## 0. Glossary (optional)

_Planning-specific terms. One line each. Skip if not needed._

## 1. Iteration History

_Append one row per time this plan is (re)produced. Triggers include
initial run, spec edited at gate, retry from QA failure._

| Iter | Timestamp | Trigger | Summary of changes |
| ---- | --------- | ------- | ------------------ |
| 1    |           | initial run | — |

## 2. Stack Profile

- Profile: _(e.g., `vapor`)_
- Profile overrides: _any deviations from the profile's defaults, with
  rationale. Each override must backlink to a spec clause._

## 3. File Tree

_Every file that will be created, modified, or deleted. Format: one file
per line, prefixed with `+` (create), `~` (modify), `-` (delete). Each
entry ends with `→ purpose (from spec §...)`._

```
+ Sources/App/Message.swift       → ENT-3 Message model + migration (from spec §5 ENT-3)
~ Sources/App/routes.swift        → register MessageController (from spec §6 EP-7..EP-9)
```

## 4. Dependencies

_Every package added, removed, or version-pinned._

| ID    | Package | Version | Action | Why | Backlink |
| ----- | ------- | ------- | ------ | --- | -------- |
| DEP-1 | example | 1.2.x   | add    | provides X required by Y | spec §7 WS-1 |

## 5. Data Model → Migrations

_One migration per logical change. Ordered. Each MIG-N declares which
ENT-N from spec §5 it realizes._

| ID    | Migration file | Realizes | Notes |
| ----- | -------------- | -------- | ----- |
| MIG-1 | CreateUser.swift | ENT-1 | password stored as digest only (spec §5 sensitive handling) |

## 6. HTTP Implementation Mapping

_Every EP-N from spec §6.1 → implementation file + test file._

| EP ID | File | Handler | Test file | Notes |
| ----- | ---- | ------- | --------- | ----- |
| EP-1  | AuthController.swift | signIn | Tests/AuthTests.swift | |

## 7. Real-time Implementation

_Every WS-N from spec §6.2 → handler file + fan-out strategy + auth._

| WS ID | Handler file | Fan-out | Auth on upgrade | Scope enforcement |
| ----- | ------------ | ------- | --------------- | ----------------- |
| WS-1  | | in-memory / Redis pub/sub / … | how the handshake authenticates | how scope (room membership, role) is checked before delivery |

## 8. Auth Implementation Plan

_How spec §8 is realized. One row per distinct mechanism._

- **Identity** — _how credentials are collected and verified; file(s)_
- **Session storage** — _server-side rows, stateless token, or hybrid;
  file(s); lifetime enforcement_
- **Credential storage** — _digest algorithm family (one-way,
  memory-hard); no bare library name needed, but the choice is declared_
- **Permission enforcement** — _middleware/guard file, how the matrix
  from spec §8 is checked per endpoint_
- **Real-time connection auth** — _where the handshake check lives;
  failure behavior_

## 9. NFR & Security Compliance

_Every NFR-N / NFR-B* from spec §9 gets one row. Every AC-SEC-* in the
Acceptance Contract gets one row. Status values: `planned`, `satisfied`,
`deferred (<reason>)`._

| ID | How satisfied | File/artifact | Status |
| -- | ------------- | ------------- | ------ |
| NFR-B1 | … | … | planned |
| NFR-B2 | … | … | planned |
| AC-SEC-5 | … | … | planned |

## 10. Environment & Configuration

_New env vars, docker-compose changes, service additions, migration
ordering across services._

| ID    | Change | Why | Backlink |
| ----- | ------ | --- | -------- |
| ENV-1 | add REDIS_URL | WS fan-out | spec §9.2 |

## 11. Test Strategy

- Integration vs unit split — _what is covered where; default bias
  toward integration for web-app behavior (AC-CORRECT-6)_
- AC coverage mapping — _table: AC-N from spec §10 → test file(s)_
- Fixture data — _how the test DB is seeded, reset between tests_

| AC ID | Test file | Test name |
| ----- | --------- | --------- |

## 12. Build Order

_Ordered task list. Each TASK-N is independently runnable and leaves the
repo in a green state, defined by which ACs pass after that step._

| ID     | Task | Files touched | ACs passing after | Notes |
| ------ | ---- | ------------- | ----------------- | ----- |
| TASK-1 | scaffold User model + sign-up | Sources/App/User.swift, … | AC-1, AC-2 | |

## 13. Risks & Rollback

_For each TASK-N that could leave the repo in a bad state, how to
recover. Not every task needs a row — only those with non-obvious
failure modes._

| ID     | Task   | Failure mode | Recovery |
| ------ | ------ | ------------ | -------- |
| RISK-1 | TASK-4 | migration fails mid-apply | revert; re-run from TASK-3 checkpoint |

## 14. Open Items Raised During Planning

_Ambiguities the Architect discovered that weren't in spec §12. These
block implementation of the affected tasks until resolved at the plan
gate._

- Q-P1: <question> — blocks: TASK-N; proposed default: <default>

---

## Appendix A — Minimal worked example

_Reference shape. Skim before filling in. Not a template to copy verbatim._

**§3 File Tree**
```
+ Sources/App/Room.swift           → ENT-2 Room model + migration (from spec §5 ENT-2)
+ Sources/App/RoomController.swift → EP-3..EP-5 room CRUD (from spec §6.1)
~ Sources/App/routes.swift         → register RoomController
```

**§5 Migrations**
| ID    | Migration file | Realizes | Notes |
| ----- | -------------- | -------- | ----- |
| MIG-2 | CreateRoom.swift | ENT-2 | unique constraint on `name` (spec §5 ENT-2) |

**§12 Build Order**
| ID     | Task | Files touched | ACs passing after |
| ------ | ---- | ------------- | ----------------- |
| TASK-1 | user registration | User.swift, AuthController.swift, tests | AC-1 |
| TASK-2 | sign-in + session | AuthController.swift, tests | AC-1, AC-2 |
