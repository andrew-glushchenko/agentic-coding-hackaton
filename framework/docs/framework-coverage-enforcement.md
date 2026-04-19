# Framework Coverage Enforcement — Design

Status: **proposed**, not yet implemented.
Author: planning session 2026-04-19.
Motivating run: `framework/runs/011-hackathon-resume2`.

---

## 1. Problem

The 011 run produced a Vapor chat app whose plan scoped 29 user stories
(US-1..US-29) across the SPA, but the Implementer shipped UI for roughly
5 (auth + basic messaging). The pipeline reported green.

Root cause (confirmed by reading `orchestrator.py`, `qa.py`,
`reviewer/system_prompt.md`):

- **QA is deterministic** but its only structural check is plan §3 File
  Tree existence (`qa.py:_run_plan_compliance_check`). It validates that
  Implementer-authored smoke tests pass — not that those tests cover the
  plan's scope.
- **Reviewer has the coverage rubric** (`reviewer/system_prompt.md` §4
  AC coverage, §5 contract coverage, hard-rule #3 "Full coverage.") and
  would have caught the gap.
- **Reviewer's verdict is never read.** `orchestrator.py:561` calls
  `phase_reviewer(...)` and returns. The verdict is diagnostic only.
- **Specs don't mark UI-facing vs backend-only ACs**, so a backend-only
  test can satisfy an AC that a human would expect to be UI-testable.

Net: the framework has the judgment (Reviewer) but no enforcement wire.

---

## 2. Non-goals

- Not introducing a new phase.
- Not changing the gate model (analyst/architect human gates unchanged).
- Not changing QA's deterministic command set (`typecheck / lint /
  test / smoke_ui`).
- Not changing plan schema.

---

## 3. Change set

Two tiers, landed together, Tier 2 flag-gated OFF until offline-validated.

### Tier 1 — sharpen Reviewer prompt (§12 UI Surface Coverage)

**File:** `framework/agents/reviewer/system_prompt.md`
**Also:** `framework/templates/review_schema.md` (add §12 placeholder)

Add a new §12 section "UI Surface Coverage" that the Reviewer fills for
any run whose plan §3 File Tree contains frontend files
(`Public/*.{js,html,css}`, `web/`, `src/client/`, or equivalent — the
Reviewer decides per profile conventions).

**New section body (draft):**

```markdown
## 12. UI Surface Coverage

_Fill only if plan §3 File Tree contains user-facing UI files.
For each US-N in spec §10 whose behavior requires a UI affordance
(e.g., "user submits a form", "user sees a list"), confirm the
affordance is reachable through the shipped UI. Cite file:line in
the UI source._

| US ID | UI-facing? | UI evidence (file:line) | Status |
| ----- | ---------- | ----------------------- | ------ |
| US-1  | yes        | Public/index.html:42 (`data-testid="sign-in-submit"`) | PASS |
| US-12 | yes        | — | FAIL (no composer file upload affordance) |
| US-27 | no         | — (server-only behavior) | N/A |
```

**Effect on §3 Verdict:** add to rubric — any FAIL row in §12
promotes §3 Verdict to FAIL unless explicitly deferred in plan §9.

**Prompt instructions (inserted after step 14 "Fill §11 Concerns"):**

> 14a. **Fill §12 UI Surface Coverage.** Only if plan §3 lists
>      frontend files. For each US-N from spec §10, decide whether the
>      user story requires a UI affordance (a form, button, visible
>      list, etc.). If yes, grep the shipped UI for a reachable
>      affordance and cite file:line. If the UI file exists but the
>      affordance is missing, that row is FAIL. If the US is
>      backend-only (e.g., "server enforces rate limit"), mark N/A.

### Tier 2 — enforce Reviewer verdict in orchestrator

**File:** `framework/driver/orchestrator.py`

After `phase_reviewer(...)` at line 561, add a verdict-driven retry:

```python
phase_reviewer(ctx, spec_path, plan_path, qa_report_path)

if os.environ.get("FRAMEWORK_ENFORCE_REVIEWER", "off") == "on":
    review_path = ctx.run_dir / "review.md"
    verdict = _parse_review_verdict(review_path)  # new helper
    budget = int(os.environ.get("FRAMEWORK_REVIEWER_RETRY_BUDGET", "1"))
    if verdict == "FAIL" and budget > 0 and not ctx.review_retry_used:
        ctx.review_retry_used = True
        blockers = _extract_review_blockers(review_path)  # reuse existing logic
        # Write a telemetry artifact
        (ctx.run_dir / "review_retry_reason.md").write_text(
            f"Auto-retry triggered by Reviewer FAIL.\n\n{blockers}",
            encoding="utf-8",
        )
        # Re-run implementer with the blockers summary (reuses the
        # same plumbing --close-blockers already uses)
        phase_implementer(
            ctx, spec_path, plan_path,
            review_path=review_path,
            review_blockers_summary=blockers,
        )
        qa_report_path = phase_qa(ctx)
        phase_reviewer(ctx, spec_path, plan_path, qa_report_path)
```

**New helper `_parse_review_verdict(path)`:**

```python
_VERDICT_RE = re.compile(
    r"^[-*]?\s*\*\*Overall[:\*]*\s*(PASS|CONDITIONAL|FAIL)\b",
    re.MULTILINE | re.IGNORECASE,
)

def _parse_review_verdict(path: Path) -> str:
    """Returns PASS | CONDITIONAL | FAIL | UNKNOWN. Fails-open to PASS
    behavior (caller treats UNKNOWN as no-retry)."""
    if not path.exists():
        return "UNKNOWN"
    text = path.read_text(encoding="utf-8")
    m = _VERDICT_RE.search(text)
    if not m:
        return "UNKNOWN"
    return m.group(1).upper()
```

**New field on `RunContext`:** `review_retry_used: bool = False` (guards
against accidental cascades from future edits).

**New usage.json field:** `review_driven_retries: int` in `totals`,
incremented when the Tier 2 path fires.

### Tier 3 (deferred)

A deterministic plan §11 AC→test file-existence check in `qa.py`. Not
included in this change. Re-open if 012 or 013 still ship with coverage
gaps after Tiers 1+2.

---

## 4. Feature flags & defaults

| Flag | Default | Effect |
| --- | --- | --- |
| `FRAMEWORK_REVIEWER_UI_COVERAGE` | `on` | Reviewer fills §12. If `off`, §12 is skipped; rest of prompt unchanged. |
| `FRAMEWORK_ENFORCE_REVIEWER` | `off` | Orchestrator acts on verdict. Flip to `on` after offline validation. |
| `FRAMEWORK_REVIEWER_RETRY_BUDGET` | `1` | Max review-driven implementer retries. `0` disables Tier 2 even if `ENFORCE_REVIEWER=on`. |

The Tier 1 flag defaults ON so we gather §12 data on 012 without
changing outcomes. The Tier 2 flag defaults OFF so 012 behaves
identically to 011 from the orchestrator's perspective.

---

## 5. Validation before enabling Tier 2

Prerequisites for flipping `FRAMEWORK_ENFORCE_REVIEWER=on`:

1. **Offline re-review of 011.** Re-run `phase_reviewer` against 011
   artifacts (spec, plan, qa report, repo state at SHA
   `713c015`) with new prompt. Expected: verdict flips from whatever
   011 produced (documented silently) to `FAIL`, and §12 table lists
   at least 10 UI-facing USs with missing affordances.
2. **Baseline green regression.** Pick one earlier known-green run (the
   first successful 00X run in `framework/runs/`). Re-run reviewer with
   new prompt. Expected: verdict stays `PASS` or `CONDITIONAL`. If it
   flips to `FAIL`, prompt is too strict; iterate.
3. **Parser unit tests.** Add `framework/driver/tests/test_verdict_parser.py`
   with six fixtures:
   - `- **Overall:** PASS` → `PASS`
   - `- **Overall:** CONDITIONAL` → `CONDITIONAL`
   - `**Overall:** FAIL` → `FAIL`
   - Empty file → `UNKNOWN`
   - File without verdict line → `UNKNOWN`
   - Verdict line malformed (`Overall: pass!` with lowercase) → `PASS`
     (case-insensitive match)
4. **Budget telemetry check.** Confirm `usage.json` correctly reports
   `review_driven_retries: 0` on a PASS run and `1` on a simulated
   FAIL run (fixture).

Only after 1–4 pass: enable `FRAMEWORK_ENFORCE_REVIEWER=on` for the
next real run (012).

---

## 6. Risk matrix

| Risk | Likelihood | Impact | Mitigation |
| --- | --- | --- | --- |
| Reviewer false-FAIL (prompt too strict) | medium on first run | 1 wasted implementer cycle (~$25) | Budget cap = 1; user can `--resume-from` past |
| Reviewer false-PASS (UI gap missed) | medium | No regression vs today | Tier 1 §12 table exposes what Reviewer saw; iterate prompt |
| Verdict parser regresses (schema drift) | low | Fail-open → behaves like today | Unit tests + fail-open default |
| Review-driven retry itself fails | medium | FAIL persists in artifacts; run ends with non-zero exit | Single-retry budget; manual `--close-blockers` path still works |
| Implementer can't close gap in 1 retry | high when gap is large (011-scale) | FAIL persists; user sees it | That's the *correct* outcome — better than silent pass. User decides whether to re-plan or expand scope. |
| Cost blow-out | low | +~$25 worst-case | Existing `FRAMEWORK_*_WALL_CLOCK_SECONDS` cap each phase; run cost ceiling ~2x baseline |

---

## 7. Rollout order

1. **Commit A:** Add Tier 1 prompt changes + §12 to review schema
   template. No orchestrator changes. Ship with
   `FRAMEWORK_REVIEWER_UI_COVERAGE=on` default.
2. **Commit B:** Add verdict parser + unit tests. No orchestrator
   behavior change yet (parser is unused).
3. **Commit C:** Wire verdict parser into orchestrator behind
   `FRAMEWORK_ENFORCE_REVIEWER` flag. Default `off`. Add
   `review_driven_retries` to usage.json.
4. **Run 012** with defaults (Tier 1 on, Tier 2 off). Inspect §12 table
   in review.md. Run offline validation steps §5.1 and §5.2.
5. **If validation passes:** enable `FRAMEWORK_ENFORCE_REVIEWER=on` for
   run 013.
6. **Tier 3 decision point:** after 013, evaluate whether additional
   deterministic plan §11 file-existence check is needed.

---

## 8. Rollback

- **Tier 1:** set `FRAMEWORK_REVIEWER_UI_COVERAGE=off` — prompt skips
  §12. No code change.
- **Tier 2:** set `FRAMEWORK_ENFORCE_REVIEWER=off` — orchestrator
  reverts to diagnostic-only reviewer. No code change.
- **Full revert:** `git revert` commits A/B/C in reverse. All changes
  are additive (new prompt section, new function, new flag-gated block)
  so revert is clean.

---

## 9. Files touched

```
+ framework/agents/reviewer/system_prompt.md        (edit: add §12 step + verdict rubric)
+ framework/templates/review_schema.md              (edit: add §12 placeholder)
+ framework/driver/orchestrator.py                  (edit: add verdict parser + enforce block)
+ framework/driver/tests/test_verdict_parser.py     (new: parser fixtures)
+ framework/docs/framework-coverage-enforcement.md  (this doc)
```

---

## 10. Explicit non-regressions

The change MUST NOT:

- Change behavior of any run with `FRAMEWORK_ENFORCE_REVIEWER=off`
  (default). If a 012 run with defaults behaves differently from 011 in
  any way other than the presence of §12 in review.md, the change is
  rejected.
- Change QA's pass/fail logic. QA still uses its existing
  `_COMMANDS = ["typecheck", "lint", "test", "smoke_ui"]` and
  `_run_plan_compliance_check`.
- Change the human gate protocol (analyst / architect gates unchanged).
- Strip or rewrite any existing section of `review.md`. §12 is additive.

---

## 11. Open questions

- **Q1:** Should §12 also grep `*.spec.ts` UI smoke tests, to catch the
  case where UI exists but has no smoke coverage? Tentatively no —
  that's AC→test coverage, already handled in §4. §12 is
  does-the-button-exist, not is-it-tested.
- **Q2:** How does §12 handle profiles without a frontend (e.g., a pure
  API profile)? By the conditional check in the prompt: if plan §3
  doesn't list frontend files, §12 is omitted or trivially PASS with
  "no UI surface in scope". Needs a line in the prompt making this
  explicit.
- **Q3:** Should Tier 2 also trigger on `CONDITIONAL` when the
  conditions include UI gaps? No — CONDITIONAL by definition means the
  Reviewer accepts a deferral in plan §9. Only `FAIL` triggers retry.
