# Framework Extend Mode — Design

Status: **proposed**, not yet implemented.
Author: planning session 2026-04-19.
Motivating request: fine-tune a delivered app by adding a new capability
(e.g. "paid private rooms") without rebuilding the 29 existing US set
from scratch and without risking regressions on the already-green
acceptance criteria.

---

## 1. Problem

Today the framework has two continuation paths past a green run:

- `--resume-from <run-dir>` — reuse an approved spec+plan, start at
  Implementer. No new requirements.
- `--close-blockers <review.md>` — feed a Reviewer's `### Blocking issues`
  back to a fresh Implementer run. Closes gaps against the *existing*
  spec.

Neither path supports adding genuinely new requirements on top of an
already-green baseline. The only current option is:

- Write a fresh FR that repeats the entire 29 USs plus the new ones,
  re-run Analyst+Architect from scratch.

That path works but has three real costs:

1. **Analyst drift.** The Analyst may silently reword or renumber
   already-approved ACs when asked to regenerate them. We have no
   mechanism to detect this.
2. **No regression-of-AC enforcement.** QA catches broken tests, but
   "broken test" ≠ "AC was deleted from the spec by the Analyst." The
   Reviewer has no pressure to verify that base ACs survived.
3. **Token + wall-clock cost.** Analyst+Architect re-derive decisions
   they already made. The 013 run spent ~15 minutes of Analyst+Architect
   on content that was, in fact, unchanged from 012.

Net: the framework lacks a first-class "add capability to a green app"
mode that preserves the base spec immutably and proves base ACs still
pass.

---

## 2. Non-goals

- Not supporting **modifications** to existing ACs in v1. Strict
  additive only. If a user needs to change AC-N's behavior, they edit
  the base spec by hand (or re-run from scratch). A v2 could add
  `[MODIFIES AC-N]` markers; out of scope here.
- Not supporting extension **chains of depth > 1** in v1 (run C
  extending run B extending run A). v1 supports exactly one extension
  hop. Chain resolution is called out as open question Q3.
- Not changing the human gate model. Analyst and Architect gates still
  fire; the human reviews the extension deltas.
- Not changing QA's deterministic command set or Reviewer's other
  sections (§1–§12 unchanged).
- Not adding a new phase.

---

## 3. Change set

### 3.1 CLI surface

**File:** `framework/driver/cli.py`

Add a new flag to the `run` subcommand:

```
--extend-with <delta-fr.md>
```

Semantics:

- **Requires `--resume-from <base-run>`.** Error out if `--extend-with`
  is given without `--resume-from`. (The base run is the source of the
  spec and plan to extend.)
- Presence of `--extend-with` re-enables Analyst and Architect phases
  (which `--resume-from` alone skips), but in **extension mode** (see
  §3.3 below). Both human gates still fire on the extended artifacts.
- `--close-blockers` and `--extend-with` are mutually exclusive — they
  mean different things. Error out if both are given.

No new env flag. Presence of `--extend-with` IS the opt-in; there is no
dark-launch risk because it's a distinct code path.

### 3.2 Hybrid spec/plan model

New run dir layout when `--extend-with` is used:

```
runs/<new-run-name>/
  fr.md                  # original FR (copied from base)
  delta_fr.md            # NEW: the delta FR (copied from --extend-with arg)
  spec.md                # extension-mode spec: header + new FRs/ACs only
  spec_resolved.md       # NEW: orchestrator-written concatenation (humans-only view)
  plan.md                # extension-mode plan: header + new sections only
  plan_resolved.md       # NEW: orchestrator-written concatenation
  ...                    # implementer_*, qa/, review.md as usual
```

`spec.md` starts with an `## Extends:` provenance block:

```markdown
## Extends

- Base run: `runs/013-close-ui-blockers`
- Base spec hash: `sha256:abc123…` (computed at write time; verified on read)
- Mode: additive-only (no modifications permitted)

---

(delta content below this line: new FRs starting at FR-N+1, new ACs at
AC-M+1, new USs at US-K+1, where N/M/K are the highest IDs in the base
spec)
```

**Resolution rule.** Whenever an agent (Analyst after it writes,
Architect, Implementer, Reviewer) needs the full spec, the orchestrator
calls a helper:

```python
def resolve_spec(run_dir: Path) -> str:
    """Concatenate base + delta. One hop only in v1.
    Raises if `## Extends:` base hash doesn't match current base spec.
    """
```

The resolved text is written to `spec_resolved.md` once after each
Analyst save and passed to downstream agents via the user-prompt
template variable `{{spec}}`. Agents never need to chase the `## Extends`
pointer themselves.

Same pattern for `plan.md` → `plan_resolved.md`.

**Why a hash?** If the user hand-edits the base spec after an extension
was scoped, the extension is no longer valid (base ACs may have moved).
The hash fails loudly rather than silently building on drifted content.

### 3.3 Analyst in extension mode

**Files:** `framework/agents/analyst/system_prompt.md`,
`framework/agents/analyst/user_prompt_template.md`

System prompt gains a conditional block (rendered only when the
orchestrator passes `extension_mode: true`):

> **Extension mode.** You are extending an already-approved spec with
> additional capability. The base spec is attached verbatim. You MUST:
>
> 1. NOT modify or remove any existing FR, AC, US, or EP from the base.
>    These are immutable.
> 2. Number new FRs starting at FR-{base_max_fr + 1}. Same for
>    AC-{base_max_ac + 1}, US-{base_max_us + 1}, EP-{base_max_ep + 1}.
> 3. Write your output as a delta-only file. Do NOT paste the base spec
>    into your output. Start with the `## Extends:` header, then add
>    only the new sections.
> 4. If the delta FR would require modifying existing behavior, stop
>    and write `ERROR: modification required; rerun without
>    --extend-with` into your output. Strict additive only.

User-prompt template gains:

```handlebars
{{#if extension_mode}}
## Extension context

- Base run: {{base_run_dir}}
- Base spec (read-only, DO NOT COPY INTO OUTPUT):

{{base_spec_content}}

- Highest existing IDs:
  - FR: {{base_max_fr}}
  - AC: {{base_max_ac}}
  - US: {{base_max_us}}
  - EP: {{base_max_ep}}

- Delta FR (new capability to integrate):

{{delta_fr_content}}
{{/if}}
```

Gate fires after Analyst as usual, on the *resolved* spec (human sees
full text).

### 3.4 Architect in extension mode

Analogous to Analyst. New system-prompt block:

> **Extension mode.** Base plan is attached verbatim. Plan sections
> §1–§N of the base are immutable. Your delta plan MUST:
>
> 1. Add new entries to existing tables (§3 File Tree, §11 AC→test)
>    via an "additions" sub-table format.
> 2. Not remove or renumber anything from the base plan.
> 3. Enumerate every existing file your additions touch in §3b
>    "Touched files" — the Implementer uses this to scope regressions.

User-prompt template gets a `{{base_plan_content}}` block and an
explicit list of touched-file constraints.

Gate fires after Architect on the resolved plan.

### 3.5 Implementer in extension mode

**File:** `framework/agents/implementer/system_prompt.md`

Minimal change: one paragraph appended to the prompt, rendered when
`extension_mode: true`:

> **Extension mode.** The working tree already contains a green app
> satisfying ACs 1–{{base_max_ac}}. Do NOT delete or rewrite existing
> files wholesale. Add new files and amend existing ones surgically.
> After your changes, existing tests MUST still pass. The plan's §3b
> "Touched files" lists everything you're allowed to modify in the
> base; adding new files is unconstrained.

The Implementer already has tools (Read, Edit, Grep) to respect this.

### 3.6 Reviewer in extension mode — §13 Regression Coverage

**Files:** `framework/agents/reviewer/system_prompt.md`,
`framework/templates/review_schema.md`

Add a new §13 "Regression Coverage" section, filled only in extension
mode:

```markdown
## 13. Regression Coverage

_Fill only in extension mode (spec.md has `## Extends:` header)._

For each base AC (AC-1 through AC-{{base_max_ac}}):

| Base AC | Test ref (from base plan §11) | Test still present? | Still passing in this run? | Status |
| ------- | ----------------------------- | ------------------- | -------------------------- | ------ |
| AC-1    | Tests/AppTests/AuthTests.swift:163 | yes | yes (report.json §tests) | PASS |
| AC-17   | Tests/AppTests/RoomTests.swift:88  | yes | **no — 1 failure**       | FAIL  |
| AC-22   | *(deleted)*                         | **no**              | n/a                        | FAIL  |
```

**Effect on §3 Verdict:** any FAIL row in §13 forces §3 Verdict to FAIL.
This is the key regression gate.

The Reviewer gets the base AC list + test refs by reading the base
spec.md + base plan.md (paths passed as user-prompt template vars).

### 3.7 Orchestrator wiring

**File:** `framework/driver/orchestrator.py`

Changes:

1. Parse new CLI args: `extend_with: Path | None`.
2. Validate mutual exclusion with `--close-blockers`; validate that
   `--resume-from` is also present.
3. When `extend_with` is set:
   - Copy base `fr.md` → new run dir as `fr.md`.
   - Copy `extend_with` arg → new run dir as `delta_fr.md`.
   - Set `ctx.extension_mode = True`, `ctx.base_run_dir = resume_from`.
   - Compute base-spec ID maxes (new helper
     `parse_base_ids(base_spec_path)` → `{fr: int, ac: int, us: int, ep: int}`).
   - Run `phase_analyst(...)` (would normally be skipped by
     `--resume-from`).
   - After Analyst save: write `spec_resolved.md`.
   - Gate on resolved spec.
   - Run `phase_architect(...)`.
   - After Architect save: write `plan_resolved.md`.
   - Gate on resolved plan.
   - Run Implementer/QA/Reviewer as usual, passing resolved content.
4. The verdict-enforcement path (from coverage-enforcement feature)
   also applies — a §13 FAIL promotes §3 Verdict to FAIL, and that
   triggers the same close-blockers retry if
   `FRAMEWORK_ENFORCE_REVIEWER=on`.

New `RunContext` fields:
- `extension_mode: bool = False`
- `base_run_dir: Path | None = None`
- `base_id_maxes: dict | None = None`

### 3.8 Resolver helper + tests

**New file:** `framework/driver/spec_resolver.py`

```python
def resolve(spec_path: Path) -> str:
    """Concatenate a delta spec with its base spec.
    Verifies `## Extends:` base-spec hash.
    Returns full resolved text. Raises SpecResolutionError on hash mismatch."""

def base_ids(spec_path: Path) -> dict:
    """Scan a spec and return highest FR/AC/US/EP IDs."""
```

**New test file:** `framework/driver/tests/test_spec_resolver.py`

Fixtures cover:
- Resolve delta → concatenated output ordering
- Hash mismatch raises
- Missing `## Extends` falls back to returning file as-is (non-extension
  run)
- `base_ids` on a 29-US / 75-AC spec returns correct max values
- `base_ids` on an empty spec returns all zeros

---

## 4. Feature flags & defaults

None new. Presence of `--extend-with` is the opt-in. The existing
`FRAMEWORK_ENFORCE_REVIEWER` flag still controls whether a §13 FAIL
triggers an auto-retry (exactly the same semantics as §12/§3 today).

---

## 5. Validation before shipping

Required before merging:

1. **Resolver unit tests** (§3.8) pass.
2. **Analyst extension fixture.** Build a tiny delta FR (e.g., "add
   endpoint EP-42 returning server version + build SHA; one new AC") and
   verify:
   - Analyst output starts with `## Extends:` header.
   - New ACs are numbered above the base max.
   - Base spec text is NOT duplicated in the delta `spec.md`.
3. **End-to-end dry run.** Run `--extend-with` with the tiny delta
   against `runs/013-close-ui-blockers` and confirm:
   - `spec_resolved.md` contains both base and delta content.
   - QA green (no base ACs regressed by accident).
   - Reviewer §13 lists all ~75 base ACs as PASS.
   - §3 Verdict is PASS or CONDITIONAL.
4. **Regression-detection smoke.** Intentionally break one base file
   (e.g., delete a test) in the working tree before `--extend-with` runs.
   Confirm:
   - QA fails OR
   - Reviewer §13 flags the deleted test as FAIL → §3 Verdict FAIL.

Only after 1–4 pass: use the feature on a real FR.

---

## 6. Risk matrix

| Risk | Likelihood | Impact | Mitigation |
| --- | --- | --- | --- |
| Analyst paraphrases base ACs despite strict prompt | medium | Silent spec drift | Resolver asserts `## Extends:` + hash on every resolution; delta file contains *only* deltas (structural invariant, not prompt-obedience) |
| Architect modifies base plan sections | medium | Plan drift, Implementer confusion | Same structural invariant: delta plan is delta-only; resolver concatenates |
| Delta FR implicitly requires modifying existing behavior | medium | Analyst writes `ERROR: modification required` | User sees the error in the gate, falls back to whole-pipeline rerun or hand-edits base spec |
| Implementer deletes/rewrites existing code to "simplify" | medium | Regression, caught at QA | QA + Reviewer §13 catch it; Implementer prompt explicitly forbids it |
| Reviewer misses a base AC regression | low | §13 FAIL missed → green extension on broken base | Reviewer §13 is a mechanical table; the list of base ACs is deterministic from base spec |
| Base run dir deleted after hash taken | low | Resolver raises → pipeline errors out loudly | That's the correct behavior; user re-runs from a preserved base |
| Cost blow-out (base spec re-read on every agent call) | low | Token cost scales with spec size × N agents | Cache-friendly (same content each call); measured against fresh-rerun cost we save |

---

## 7. Rollout order

1. **Commit A:** resolver module + unit tests. No CLI/orchestrator
   wiring yet. Resolver is callable but unused.
2. **Commit B:** Analyst + Architect extension-mode prompt blocks
   (conditional on `extension_mode` template var). Schema unchanged.
3. **Commit C:** Reviewer §13 prompt + template schema addition.
   Rendered only when `spec.md` has `## Extends:` header.
4. **Commit D:** CLI flag + orchestrator extension branch. Wires it all
   together.
5. **Validation run** per §5.
6. **First real use** — e.g., an `--extend-with paid-rooms.md` against
   the current app.

---

## 8. Rollback

- **Per-commit:** `git revert` commits A–D in reverse. All additive.
- **Feature disable:** `--extend-with` is opt-in; simply not passing it
  restores pre-feature behavior. No global kill switch needed.
- **Per-run escape hatch:** if an extension run goes wrong, the user can
  always `--resume-from <base-run>` (without `--extend-with`) to get back
  to the pre-extension state, or hand-edit the base spec and run fresh.

---

## 9. Files touched

```
+ framework/driver/cli.py                              (edit: add --extend-with flag)
+ framework/driver/orchestrator.py                     (edit: extension branch + resolved artifacts)
+ framework/driver/spec_resolver.py                    (new: concat + hash + base_ids)
+ framework/driver/tests/test_spec_resolver.py         (new)
+ framework/agents/analyst/system_prompt.md            (edit: add extension-mode block)
+ framework/agents/analyst/user_prompt_template.md     (edit: add {{#if extension_mode}} block)
+ framework/agents/architect/system_prompt.md          (edit: same)
+ framework/agents/architect/user_prompt_template.md   (edit: same)
+ framework/agents/implementer/system_prompt.md        (edit: one extension paragraph)
+ framework/agents/reviewer/system_prompt.md           (edit: §13 Regression Coverage step)
+ framework/templates/review_schema.md                 (edit: §13 placeholder)
+ framework/docs/framework-extend-mode.md              (this doc)
```

---

## 10. Explicit non-regressions

The change MUST NOT:

- Alter behavior of any run without `--extend-with`. Resume-from-only,
  close-blockers-only, and fresh runs must behave bit-identically to
  today.
- Change the content of `spec.md` or `plan.md` on non-extension runs.
  The `spec_resolved.md` / `plan_resolved.md` files are extension-mode
  only.
- Change QA's command set or the Reviewer's §1–§12 rubric. §13 is
  additive and conditional.
- Re-use Analyst/Architect prompts on fresh runs in extension mode —
  the conditional template block must be fully gated so it is invisible
  to fresh runs.

---

## 11. Resolved decisions

All open questions from the design pass are locked. Revisit only if
validation (§5) or first-use feedback surfaces a concrete failure.

- **D1: Hash strategy — byte hash (sha256).** Resolver computes sha256
  of the base spec file bytes and stores it in the `## Extends:` header.
  Any change to the base (including whitespace or typo fixes) invalidates
  the extension and forces a rescope. Simpler than a structural
  normalizer; "don't edit the base after extending" is a fair rule.
  Revisit if benign edits prove painful.
- **D2: `spec_resolved.md` / `plan_resolved.md` are gitignored.** They're
  derived files (base + delta, recomputable). Add to
  `framework/.gitignore` in Commit A. Durable record is `spec.md` (delta)
  + `## Extends:` pointer to the base run.
- **D3: v1 errors out on extension chains.** If the base run dir's
  `spec.md` itself has a `## Extends:` header, the orchestrator raises
  before invoking Analyst. v1 supports exactly one extension hop. v2
  could walk the chain; deferred. Users who want to compose can
  hand-flatten (copy resolved spec into a new fresh FR, treat as base).
- **D4: `--close-blockers` composes with extension runs.** Pointing
  `--close-blockers` at an extension run's `review.md` works with no new
  plumbing — the resolved spec is read the same way, blocker-summary
  plumbing is unchanged. Documented in `framework/README.md` next to
  `--close-blockers` and `--extend-with`. Code: zero.
- **D5: `--wireframes` + `--extend-with` = delta-only.** When both
  flags are passed, the Analyst folds wireframes into the **delta** FR
  only; the Implementer builds UI for the new capability only. Existing
  29-US UI is not refreshed. If the user wants a full UI refresh *plus*
  a feature add, that's two sequential runs: `--resume-from + --wireframes`
  first, then `--extend-with` on the refreshed run. One-line
  clarification added to the Analyst extension-mode prompt block (§3.3).
