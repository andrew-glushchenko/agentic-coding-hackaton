# Agentic Development Framework

Takes a functional requirement (FR) document and drives it through a 5-phase pipeline
to a testable, maintainable web app. Built on the Claude Agent SDK. Operates in
"shepherd" mode — a developer approves at key gates.

## Pipeline

```
  fr.md
    │
    ▼
[1] Analyst     ── spec.md      ◀── (gate: dev approves / edits)
    │
    ▼
[2] Architect   ── plan.md      ◀── (gate: dev approves / edits)
    │
    ▼
[3] Implementer ── code + tests
    │
    ▼
[4] QA runner   ── report.json  (deterministic: lint, typecheck, tests, smoke_ui)
    │
    ├── pass → [5] Reviewer ── review.md
    │              │
    │              └── FAIL verdict + FRAMEWORK_ENFORCE_REVIEWER=on
    │                     → one review-driven retry of [3]→[4]→[5]
    └── fail → back to [3] with error report (max 3 retries)
```

## Layout

```
framework/
  agents/       stack-agnostic agent prompts (one dir per phase)
  profiles/     stack profiles (one dir per stack: vapor, ...)
  templates/    artifact schemas (spec, plan, review)
  driver/       orchestrator + approval gates + QA runner
  docs/         design notes for framework features
  fixtures/     sample FRs used as evals
  runs/         per-invocation output (gitignored)
```

## Running

```
python3 framework/driver/cli.py run <fr.md> --profile vapor [--run-name NAME]
```

Useful flags:
- `--resume-from <run-dir>` — skip Analyst + Architect, reuse approved spec/plan
- `--close-blockers <review.md>` — feed a prior Reviewer's `### Blocking issues` back
  to the Implementer (defaults `--resume-from` to the review's own run dir)
- `--wireframes <dir>` — PNG/JPG wireframes. Fresh runs fold UI behaviors into
  FRs/ACs; `--resume-from` runs treat them as a UI-refresh pass

Each run creates `runs/<name>/` holding every artifact produced: `spec.md`, `plan.md`,
`qa/report.json`, `review.md`, per-phase session transcripts, and `usage.json` with
token/cost totals.

## Feature flags (env vars)

- `FRAMEWORK_ENFORCE_REVIEWER` (`off`/`on`, default `off`) — when `on`, the driver
  parses the Reviewer's §3 verdict; a `FAIL` triggers one automatic retry with the
  §3 blocker list fed to the Implementer. `UNKNOWN` (schema drift) is fail-open.
- `FRAMEWORK_REVIEWER_UI_COVERAGE` (`on`/`off`, default `on`) — when `on`, the
  Reviewer fills §12 "UI Surface Coverage" with a per-US affordance table whenever
  plan §3 lists UI files. Flip to `off` to restore pre-feature Reviewer scope.
- `FRAMEWORK_REVIEWER_RETRY_BUDGET` (int, default `1`) — cap on verdict-driven retries.
- `FRAMEWORK_*_WALL_CLOCK_SECONDS` — per-phase hard deadline (implementer/qa/reviewer).
- `FRAMEWORK_ACTIVITY_TIMEOUT_SECONDS` (default `300`) — stall detector; bump for
  phases that run long silent subprocesses (Docker builds, Playwright).

See `docs/framework-coverage-enforcement.md` for the design rationale behind the UI
coverage rubric and verdict enforcement.

## Testing the driver

Driver is stdlib-only. Unit tests:

```
python3 framework/driver/tests/test_verdict_parser.py
```
