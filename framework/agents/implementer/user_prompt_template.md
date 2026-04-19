# Implementer — User Prompt Template

_Rendered by the driver at runtime. Placeholders in `{{...}}` are
substituted from the run context. Lines inside `{{#if}}` blocks are
omitted when the condition is false._

---

{{#if is_retry}}
## Retry context (QA failure)

A previous implementation failed QA on attempt #{{qa_attempt}}. The
failure summary (from `{{qa_report_path}}`):

```
{{qa_failure_summary}}
```

Fix the failing ACs and the failing commands without regressing what
is already green. Follow the retry behavior from your system prompt:

- Scope fixes narrowly to the failing AC set.
- If a failure traces to a plan flaw (missing migration, impossible
  ordering, contradictory conventions), stop and log to
  `{{run_dir}}/implementer_deviations.md`; the driver will escalate
  to the Architect rather than loop you.

Do not start over from TASK-1. Resume where the failures are.
{{/if}}
{{#if is_ui_refresh}}
## UI-refresh context (wireframes against an already-green build)

The backend is implemented and green (QA passed in a prior run). This
pass exists to refine the **UI layer only** against the wireframes
below. Open each image with the Read tool — Claude Code surfaces
PNG/JPG content visually.

{{wireframe_list}}

Constraints:

- **Scope:** touch UI files only — typically the plan's TASK-15
  output (`Public/index.html` and anything it loads). Do not modify
  Swift controllers, models, migrations, auth, or tests for backend
  behavior. If a wireframe implies a missing backend endpoint, stop
  and log it to `{{run_dir}}/implementer_deviations.md` with
  "proposed fix: …" — the driver will route it to the Architect.
- **No regressions.** After your changes, `typecheck` and `test` must
  still pass. Run them.
- **Wireframes are secondary to the spec.** If a wireframe contradicts
  a green AC, the AC wins. Log the contradiction as a deviation.
- **Tech-neutrality still applies to styling choices.** Use plain CSS
  over a named component library unless `conventions.md` calls for one.
- **Small diffs.** A refresh, not a rebuild. Don't restructure the
  working tree; extend the existing UI skeleton.

Do not start over from TASK-1; do not touch backend files. Read the
wireframes, then edit the UI files.
{{/if}}
{{#if extension_mode}}
## Extension context

This is an `--extend-with` run. Re-read the **Extension mode** section
of your system prompt before writing any code. The working tree
already contains a green app satisfying the base ACs.

- Base run: `{{base_run_dir}}`
- Highest base AC number: AC-{{base_max_ac}}
- Plan §3b "Touched files" is your allow-list for editing existing
  base files. Any base file not listed there is off-limits. New files
  (plan §3 rows numbered above the base max) are unconstrained.

After each new TASK-N from the delta plan, run typecheck and test —
every base-AC test must still pass. A base-test regression is a
blocker for the Reviewer's §13 Regression Coverage check.
{{/if}}
{{#if is_review_retry}}
## Review-retry context (closing Reviewer blockers)

QA was green on a previous run; the working tree already has the
implementation. The Reviewer returned **CONDITIONAL** with explicit
blocking issues that must be closed to reach PASS. Full review:

```
{{review_path}}
```

Blocking issues to close (extracted from §3 of the review):

```
{{review_blockers_summary}}
```

Constraints:

- Treat every currently-green AC as a regression risk; do not break
  what already passes. Re-run `typecheck` and `test` after each change.
- Close each blocker with the minimum code change. Blockers are
  scoped items that were deliberately deferred — you're doing them
  now, not re-doing the whole build order.
- The existing `implementer_deviations.md` (if present) is stale
  once a blocker is closed; overwrite the corresponding line with
  "resolved in review-retry" rather than deleting the file.
- If a blocker genuinely requires a plan change (e.g., the Architect
  specified a wrong abstraction), stop and log to
  `{{run_dir}}/implementer_deviations.md` with "proposed fix: …" so
  the driver can route it to the Architect.

Do not start over from TASK-1. Touch only files involved in the
blockers and their tests.
{{/if}}

## Required output

You write code and tests in-place in the working tree at:
```
{{repo_root}}
```

There is no deliverable document. The driver captures your work via
`git diff`. Your success signal is: every AC in plan §11's map has a
green test under the profile's `commands.json.test`, and `typecheck`
and `lint` are clean.

## Spec (immutable)

The approved spec from the Analyst is at:
```
{{spec_path}}
```

Read it end to end before you touch a file.

## Plan (your execution queue)

The approved plan from the Architect is at:
```
{{plan_path}}
```

Plan §14 Open Items has already been stripped — every decision you
need was resolved at the plan gate. §12 Build Order is your task
queue; execute TASK-1, TASK-2, … in order. After each TASK-N, run
`typecheck` and `test`; do not advance with a red build.

## Acceptance Contract (rubric)

Every clause marked `planned` in plan §9 must hold in the shipped
code:
```
framework/policy/acceptance_contract.md
```

## Stack profile

Active profile: `{{profile}}`. Read the full bundle before writing
code:
```
framework/profiles/{{profile}}/conventions.md
framework/profiles/{{profile}}/stack_addendum.md
framework/profiles/{{profile}}/acceptance_extras.md
framework/profiles/{{profile}}/commands.json
```

Follow `conventions.md` exactly — layout, file naming, idiomatic
patterns. Locked choices in `stack_addendum.md` are not renegotiable.
The commands in `commands.json` are what you run to verify.

## Run directory

Auxiliary files you may write during the run (deviations log, etc.):
```
{{run_dir}}
```

Only two files belong in `{{run_dir}}` from you:

- `implementer_deviations.md` — one line per deviation, only if you
  hit one. Omit the file if you had none.
- No other artifacts. The driver writes `qa/report.json` and
  `review.md` separately.

---

Begin now. Read spec.md, then plan.md, then the profile bundle. Then
execute TASK-1. Do not summarize your intentions first; start by
reading the inputs.
