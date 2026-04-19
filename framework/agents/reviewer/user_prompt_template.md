# Reviewer — User Prompt Template

_Rendered by the driver at runtime. Placeholders in `{{...}}` are
substituted from the run context. Lines inside `{{#if}}` blocks are
omitted when the condition is false._

---

## Required output

Write `review.md` to:
```
{{run_dir}}/review.md
```

Exact section structure from:
```
framework/templates/review_schema.md
```

## Spec (immutable)

```
{{spec_path}}
```

Source of truth for AC-N (§4), NFRs (§6), and AUTH/PERM (§7).

## Plan (your execution reference)

```
{{plan_path}}
```

§3 File Tree is your allowlist for §9 Plan-vs-Impl Drift. §11 AC→test
map is where you look up which test proves each AC-N. §14 Open Items
has been stripped — do not reference Q-P-N IDs.

## QA report (authoritative for test/lint/typecheck results)

```
{{qa_report_path}}
```

Read this before writing any §4, §5, or §6 row. Do not re-run tests.

## Acceptance Contract (universal rubric)

```
framework/policy/acceptance_contract.md
```

## Stack profile (for §5 STACK-* rows and structural judgment)

Active profile: `{{profile}}`. Relevant files:
```
framework/profiles/{{profile}}/conventions.md
framework/profiles/{{profile}}/stack_addendum.md
framework/profiles/{{profile}}/acceptance_extras.md
```

## Implementation

Read the working tree at:
```
{{repo_root}}
```

Only files referenced by plan §3 are expected. Files outside that
allowlist are candidates for §9 drift rows.

{{#if has_deviations}}
## Implementer deviations

The Implementer logged deviations during this run:
```
{{run_dir}}/implementer_deviations.md
```

Each line is a deviation. Incorporate them into §3 (blocking /
non-blocking) and §9 (plan drift) as your judgment dictates. Every
deviation must appear somewhere in your review.
{{/if}}

{{#if ui_coverage_disabled}}
## UI Surface Coverage disabled for this run

`FRAMEWORK_REVIEWER_UI_COVERAGE=off` is set for this run. Override
system-prompt step 14a: still emit the `## 12. UI Surface Coverage`
heading, but populate the body with the literal line
`N/A — UI coverage check disabled via FRAMEWORK_REVIEWER_UI_COVERAGE.`
and no table. Do not derive §3 Verdict from §12 when disabled.
{{/if}}

## Run directory (sole output location)

```
{{run_dir}}
```

Write only `{{run_dir}}/review.md`. Do not write any other files.

---

Produce `review.md` now. Read the rubric files, then the spec, then
the plan, then the QA report, then the code. Run all self-checks
from your system prompt before emitting.
