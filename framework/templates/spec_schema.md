# Spec Schema

This is the artifact the Analyst agent produces from an FR. It is the single
source of truth for every downstream phase. The Architect reads it to plan;
the Implementer reads it to build; the Reviewer reads it to sign off.

## Vocabulary used in this document

- **Gate** — a point in the pipeline where a human reviews and approves,
  edits, or rejects the current artifact. In shepherd mode there is a gate
  after the spec and after the plan.
- **FR / US / AC / ENT / EP / WS / AUTH / PERM / NFR** — stable ID prefixes
  used throughout the spec so downstream artifacts can trace back to a
  specific requirement, story, criterion, entity, endpoint, channel,
  auth mechanism, permission matrix row, or non-functional requirement.

## Rules the Analyst must follow when filling this in

- **Do not choose technology.** No framework names, protocol names, library
  names, or URL conventions. If a section asks for implementation detail,
  reframe it as observable behavior.
- **Do not invent features** that are not implied by the FR.
- If the FR is ambiguous, **do not guess** — add it to §12 Open Questions
  with a proposed default.
- Use neutral domain terms (e.g. "user", "message") — avoid framework-
  specific names.
- Every FR must be covered by at least one AC in §10. Every AC must trace
  back to an FR, US, or explicit FR clause. Verify this before publishing.

---

## 0. Glossary (optional)

_Domain terms specific to this app. Skip if not needed. One line each._

- **term** — definition

## 1. Summary

_One paragraph: what this app does and why it exists. No implementation._

## 2. Users & Roles

_Each role: name, one-line description, high-level capabilities._

- **role-name** — description
  - capability bullet
  - capability bullet

## 3. User Stories

_Format: "As a <role>, I want <capability>, so that <outcome>." Every US
must be covered by ≥1 AC in §10._

- US-1: As a …
- US-2: As a …

## 4. Functional Requirements

_Numbered, atomic, concrete. One behavior per item. "The system MUST …"
Every FR must be covered by ≥1 AC in §10._

- FR-1: The system MUST …
- FR-2: The system MUST …

## 5. Data Model

_Entities and relationships. **Logical types only** — use `string`,
`integer`, `boolean`, `timestamp`, `enum(a,b,c)`, `bytes`. No SQL types,
no ORM types, no language-native types._

### ENT-1: <entity name>

| Field | Type | Required | Unique | Sensitive |
| ----- | ---- | -------- | ------ | --------- |
| field_name | string | yes | yes | no |

- Relationships: _(e.g., ENT-1 belongs to ENT-2; ENT-1 has many ENT-3)_

### Sensitive field handling

_For each field marked sensitive, state the handling rule as observable
behavior — not algorithm choice. Examples: "never returned by any API",
"stored only as a one-way digest", "never written to logs", "encrypted at
rest". No specific hash functions, no specific ciphers._

- ENT-1.field_name — _handling rule_

## 6. API Surface

### 6.1 HTTP endpoints

_One row per endpoint. Paths are neutral (no framework prefix conventions).
Request and response describe the shape, not the wire format._

| ID   | Method | Path | Purpose | Auth | Request | Response |
| ---- | ------ | ---- | ------- | ---- | ------- | -------- |
| EP-1 | POST   | /example | short purpose | public / authed / role:X | `{ field: string, ... }` | `{ id: string, ... }` |

### 6.2 Real-time channels

_Every channel: direction, payload shape, auth, delivery scope (who receives
it). Neutral phrasing — no protocol names._

| ID   | Channel | Direction | Payload | Auth | Scope |
| ---- | ------- | --------- | ------- | ---- | ----- |
| WS-1 | example-channel | server → client | `{ event: string, data: {...} }` | authed | users with role:X |

### 6.3 Error conventions

_Standing rules for every HTTP endpoint unless overridden on a specific row._

- 204 — success with no body (idempotent actions, DELETE)
- 400 — request validation failure (shape, types, ranges)
- 401 — missing or invalid credentials
- 403 — authenticated but not authorized for this resource/action
- 404 — resource does not exist OR exists but caller is not allowed to
  know it exists (state which rule applies per-endpoint if it matters)
- 409 — conflict with current state (e.g., uniqueness violation)
- 422 — semantically invalid request (shape was OK, meaning is not)
- 429 — rate limit exceeded
- 5xx — server fault; response body contains no internal details

_All error responses share one body shape — specify it here:_
`{ error: string, details?: {...} }`

## 7. Real-time Behavior

_For every WS channel in §6.2: what triggers a broadcast, delivery scope,
ordering/delivery guarantees, reconnection expectations. If unclear, list
as an open question in §12._

- **WS-1** — trigger: _what happens on the server_; scope: _who receives_;
  ordering: _(e.g., per-channel ordered; per-recipient unspecified)_;
  reconnection: _(e.g., client re-subscribes on reconnect; server does
  not replay missed messages)_.

## 8. Auth & Permissions

_Each mechanism gets an AUTH-N ID. Each permission matrix row gets a
PERM-N ID._

- **AUTH-1** Identity factors required: _(e.g., email + password; one-time
  code; third-party provider — describe as observable, not by library name)_
- **AUTH-2** Session lifetime: _(e.g., "session remains valid until user
  signs out or ≤24h of inactivity"; phrase as user-visible behavior)_
- **AUTH-3** Credential storage: _(e.g., "passwords stored only as
  one-way digests")_
- **AUTH-4** Real-time connection auth: _(state whether authentication is
  required to establish the connection itself, vs. on first message)_

### Permission matrix

_Cell values: ✓ (allowed), ✗ (denied), c:<condition> (conditional on
<condition>). Every non-trivial action gets a row with a stable PERM-N ID._

| ID     | Action             | role-1 | role-2 | role-3 |
| ------ | ------------------ | ------ | ------ | ------ |
| PERM-1 | create room        | ✓      | ✓      | ✗      |
| PERM-2 | delete any message | ✓      | c:own  | ✗      |

## 9. Non-Functional Requirements

_Each clause gets a stable NFR-N ID. Plan and review backlink to these IDs,
not to prose text or section numbers._

### 9.1 Cross-cutting requirements (from the FR)

_What the system must achieve. Override the baseline below as needed._

- **NFR-1** _e.g., "The service must handle N concurrent users."_
- **NFR-2** _e.g., "Message delivery must occur within T seconds after send."_

### 9.2 Framework baseline (inherited unless overridden)

_These are observable system properties, not technology choices._

- **NFR-B1** Stateless app servers — any instance can serve any request.
- **NFR-B2** Real-time message fan-out works across horizontally scaled
  instances.
- **NFR-B3** Session tokens have a bounded lifetime ≤24h; if longer
  sessions are required, a refresh mechanism exists.
- **NFR-B4** No secrets appear in logs or client-visible error responses.
- **NFR-B5** Cross-origin requests are allowed only from an explicit
  allowlist.
- **NFR-B6** Authentication endpoints are rate-limited to mitigate brute
  force.
- **NFR-B7** All database queries use parametrized input — no query
  construction from string concatenation.

## 10. Acceptance Criteria

_Numbered, testable, each references the FR/US it comes from. This is the
contract the Reviewer checks against. If a criterion can't be turned into
a test, rewrite it until it can._

**Coverage check (perform before publishing):**
- Every FR-N in §4 appears in ≥1 AC below.
- Every US-N in §3 appears in ≥1 AC below.
- Every AC below references at least one FR-N or US-N.

- AC-1: (from FR-1) Given <state>, when <action>, then <observable outcome>.
- AC-2: (from US-2, FR-3) …

## 11. Out of Scope

_Explicit list of things the app does NOT do. Prevents scope creep
downstream._

- …

## 12. Open Questions

_Things the Analyst could not resolve from the FR alone. Each item gets a
proposed default the human can accept or override at the spec gate._

- Q-1: <question> — proposed default: <default>
- Q-2: <question> — proposed default: <default>

---

## Appendix A — Minimal worked example

_A reference shape. The Analyst may skim this before filling in the main
sections. Not a template to copy verbatim._

**§3 User Stories**
- US-1: As a registered user, I want to sign in, so that I can access my account.

**§4 Functional Requirements**
- FR-1: The system MUST reject sign-in attempts with an invalid email/password pair.
- FR-2: The system MUST issue a session on a successful sign-in.

**§5 Data Model — ENT-1 User**
| Field | Type | Required | Unique | Sensitive |
| ----- | ---- | -------- | ------ | --------- |
| email | string | yes | yes | no |
| password | string | yes | no | yes |

Sensitive handling: ENT-1.password — stored only as a one-way digest;
never returned by any API; never written to logs.

**§6.1 HTTP**
| ID | Method | Path | Purpose | Auth | Request | Response |
| -- | ------ | ---- | ------- | ---- | ------- | -------- |
| EP-1 | POST | /auth/sign-in | authenticate an existing user | public | `{ email: string, password: string }` | `{ userId: string, sessionExpiresAt: timestamp }` |

**§10 Acceptance Criteria**
- AC-1: (from FR-1, US-1) Given an unregistered email, when the client calls
  EP-1 with any password, then the response is 401 and no session is issued.
- AC-2: (from FR-2, US-1) Given a registered user, when the client calls
  EP-1 with the correct password, then the response is 200 with a session
  that expires ≤24h from now.
