# Review Schema

Artifact produced by the Reviewer. The final sign-off document for a run.
Every section must cite specific evidence — commit SHAs, file:line
references, test names — not prose judgments.

**Format:** Markdown, UTF-8, single file. No frontmatter.

## Vocabulary

- **Acceptance Contract** — universal "done" checklist at
  `framework/policy/acceptance_contract.md` plus the active profile's
  `acceptance_extras.md`.
- **Drift** — any mismatch between spec and implementation, or between
  plan and implementation. Either an unmet requirement (missing behavior)
  or an unmotivated behavior (implemented but not in any requirement).
- **Backlink** — every verdict row references a spec/plan item by its ID
  (FR-N, US-N, AC-N, EP-N, WS-N, ENT-N, TASK-N, etc.).

## Rules the Reviewer must follow

- **Evidence or silence.** Every verdict must cite a file:line, test name,
  or commit SHA. A verdict with no evidence is invalid.
- **No LLM judgment on test output.** QA has already run tests
  deterministically; cite the QA report's `report.json`, don't re-read
  output.
- **Don't grade what you weren't told to check.** The rubric is: spec
  ACs + Acceptance Contract + Acceptance Extras. Anything else is §11.
- **Coverage check.** Every AC-N from spec §10 MUST appear in §4. Every
  item in the Acceptance Contract MUST appear in §5. Every NFR-N / NFR-B*
  from spec §9 MUST appear in §6. Every AUTH-N and PERM-N from spec §8
  MUST appear in §7. Missing rows = FAIL.
- **Missing rubric files = FAIL, not skip.** If
  `framework/policy/acceptance_contract.md` or the profile's
  `acceptance_extras.md` cannot be read, §5 is an explicit FAIL with
  evidence `rubric file not found: <path>`. Never silently pass because
  the rubric vanished.

---

## 0. Glossary (optional)

## 1. Metadata

_Required. Enables reproducibility._

- Run ID / timestamp:
- Commit SHA reviewed:
- Profile used:
- Reviewer agent model/version:
- Spec hash: _(git blob SHA: `git hash-object spec.md`)_
- Plan hash: _(git blob SHA: `git hash-object plan.md`)_
- QA report path:

## 2. Iteration History

| Iter | Timestamp | Trigger | Summary |
| ---- | --------- | ------- | ------- |
| 1    |           | initial review | — |

## 3. Verdict

- **Overall:** PASS / CONDITIONAL / FAIL
- **One-sentence rationale:**

### Blocking issues (must fix before ship)
_Each line: short description + reference to the §4/§5/§6/§7/§9/§10
row that failed._
- …

### Non-blocking issues (should fix soon)
- …

### Exit criteria (CONDITIONAL only)
_Explicit conditions under which CONDITIONAL → PASS._
- …

## 4. Acceptance Criteria Verdicts

_Every AC-N from spec §10. A missing AC is itself a FAIL._

| AC ID | Verdict | Evidence | FAIL rationale (if FAIL) |
| ----- | ------- | -------- | ------------------------ |
| AC-1  | PASS    | Tests/AuthTests.swift:SignInRejectsBadCredentials | — |
| AC-5  | FAIL    | Tests/AuthTests.swift:SignInMissingToken | expected 401 on missing token, got 500 |

## 5. Acceptance Contract Verification

_Every item from `framework/policy/acceptance_contract.md` plus the
profile's `acceptance_extras.md`. Merged list below._

| Contract ID | Verdict | Evidence | Notes |
| ----------- | ------- | -------- | ----- |
| STRUCT-1    | PASS    | Sources/App/ tree matches conventions.md | |
| CORRECT-2   | PASS    | runs/.../report.json → tests: 42/42 | |
| SEC-1       | PASS    | User.swift:53 password stored as digest | |
| STACK-1     | PASS    | … | |

## 6. NFR Verification

_Every clause from spec §9.1 and §9.2._

| Spec clause | Verdict | Evidence |
| ----------- | ------- | -------- |
| §9.1 "300 concurrent users" | … | load test or reasoned declaration |
| §9.2 stateless app servers | … | no in-memory session state (file:line) |
| §9.2 WS fan-out across instances | … | Redis pub/sub wired at file:line |

## 7. Auth & Permission Verification

_Every AUTH-N and PERM-N from spec §8. This is complementary to §5's
AC-SEC-* rows (the contract is generic; this section is spec-specific)._

| ID     | Verdict | Evidence |
| ------ | ------- | -------- |
| AUTH-1 | PASS    | AuthController.swift:signIn |
| AUTH-3 | PASS    | User.swift:53 (password stored as one-way digest) |
| AUTH-4 | PASS    | routes.swift:88 (auth check on WS upgrade) |
| PERM-1 | PASS    | Tests/RoomTests.swift:AnyAuthedUserCanCreateRoom |
| PERM-2 | FAIL    | Tests/MessageTests.swift:NonAdminDeletesOthersMessage — non-admin was allowed to delete another user's message |

## 8. Test Coverage Summary

- AC coverage: _(N of M ACs from spec §10 have ≥1 test)_
- Test run status: _(PASS/FAIL summary from `report.json`)_
- Skipped or quarantined tests: _(list by name + reason)_
- Integration vs unit ratio: _(approximate — informs AC-CORRECT-6)_

## 9. Plan-vs-Impl Drift

_Did the Implementer follow plan §12 Build Order? Any TASK-N deviations?_

| TASK ID | Followed? | Deviation (if any) | Impact |
| ------- | --------- | ------------------ | ------ |

## 10. Spec-vs-Impl Drift

_Any implemented behavior that does not trace back to an FR, US, or AC?
Unmotivated code is a drift signal even when tests pass._

| File/function | Behavior | Nearest spec ref (or "none") |
| ------------- | -------- | ---------------------------- |

## 11. Concerns for Human Review

_Things the Reviewer cannot verify mechanically. Keep specific; vague
warnings are noise._

| Severity | Category | Concern | Location |
| -------- | -------- | ------- | -------- |
| blocker / warning / nit | security / perf / UX / correctness / other | … | file:line |

## 12. UI Surface Coverage

_Fill only if plan §3 File Tree contains user-facing UI files
(e.g., `Public/*.{js,html,css}`, `web/`, `src/client/`, or the
profile's equivalent). Otherwise write `N/A — no UI surface in
scope` and skip the table._

_For each US-N in spec §10, decide whether the user story requires a
UI affordance (a form, button, visible list, etc.). If yes, grep the
shipped UI for a reachable affordance and cite file:line. If the UI
file exists but the affordance is missing, that row is FAIL. If the
US is backend-only (e.g., "server enforces rate limit"), mark N/A._

_Any FAIL row here promotes §3 Verdict to FAIL unless the gap is
explicitly deferred in plan §9._

| US ID | UI-facing? | UI evidence (file:line) | Status |
| ----- | ---------- | ----------------------- | ------ |
| US-1  | yes        | `Public/index.html:42` (`data-testid="sign-in-submit"`) | PASS |
| US-12 | yes        | —                       | FAIL (no file-upload affordance on composer) |
| US-27 | no         | —                       | N/A  |

## 13. Regression Coverage

_Fill only when `spec.md` begins with a `## Extends` header (an
`--extend-with` run). Otherwise write `N/A — not an extension run`
and skip the table._

_For each base AC (read from the base spec §10, linked from the
`## Extends` header), emit one row. Test ref comes from the base
plan §11 AC→test map. "Still present" means the test file/function
exists in the current tree. "Still passing" means `qa/report.json`
shows the test green in this run._

_Any FAIL row here forces §3 Verdict to FAIL — base-AC regression
is non-deferrable, even if delta ACs are all green._

| Base AC | Test ref (from base plan §11) | Still present? | Still passing? | Status |
| ------- | ----------------------------- | -------------- | -------------- | ------ |
| AC-1    | `Tests/AuthTests.swift:testRegister` | yes | yes | PASS |
| AC-14   | `Tests/RoomTests.swift:testJoinPublic` | yes | no (assertion failed line 47) | FAIL |
| AC-22   | `Tests/MessageTests.swift:testEditWindow` | no (deleted) | — | FAIL |

---

## Appendix A — Minimal worked example

**§3 Verdict**
- Overall: CONDITIONAL
- Rationale: all ACs pass but SEC-5 rate limiting is declared in plan §8
  but not wired for password reset endpoint (EP-4).

**Blocking issues**
- SEC-5: EP-4 password reset has no rate limit (plan §8 row 3, not
  implemented). See §5 and §11.

**Exit criteria**
- Add rate-limit middleware to EP-4; re-run QA; SEC-5 row moves to PASS.

**§4 AC verdicts (excerpt)**
| AC ID | Verdict | Evidence | FAIL rationale |
| ----- | ------- | -------- | -------------- |
| AC-3  | PASS    | Tests/RoomTests.swift:JoinPublicRoom | — |
| AC-7  | FAIL    | Tests/RoomTests.swift:BannedUserCannotRejoin | banned user was allowed to rejoin; fix expected at RoomController.swift:142 |
