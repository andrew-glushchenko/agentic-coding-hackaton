# Architect — User Prompt Template

_Rendered by the driver at runtime. Placeholders in `{{...}}` are
substituted from the run context. Lines inside `{{#if}}` blocks are
omitted when the condition is false._

---

{{#if is_rerun}}
## Iteration context (re-run)

You previously produced `{{previous_plan_path}}`.

{{#if is_plan_edit}}
Human delta from the plan gate:

```
{{human_delta}}
```

Apply this delta and re-emit the plan. Record a row in §1 Iteration
History with trigger `plan-edited`.
{{/if}}

{{#if is_qa_retry}}
QA failed on a previous implementation. Failing evidence (from
`runs/.../qa/report.json`, attempt #{{qa_attempt}}):

```
{{qa_failure_summary}}
```

Decide whether the failure traces to a plan flaw (missed migration,
wrong handler wiring, infra gap) or purely to an Implementer defect.
- If plan flaw: revise the responsible TASK-N and any dependents.
- If Implementer defect only: leave the plan unchanged and note it in
  §1 Iteration History anyway (trigger `qa-retry`, summary: "no plan
  change; implementer-only defect").

Record a row in §1 Iteration History with trigger `qa-retry`.
{{/if}}
{{/if}}

## Required output

Write `plan.md` to:
```
{{run_dir}}/plan.md
```

## Schema (required output shape)

Read and conform exactly to:
```
framework/templates/plan_schema.md
```

{{#if extension_mode}}
## Extension context

This is an `--extend-with` run. Re-read the **Extension mode** section
of your system prompt before writing. You are producing a delta-only
plan. DO NOT paste the base plan into your output.

- Base run dir: `{{base_run_dir}}`
- Base plan hash (for the `## Extends` header): `sha256:{{base_plan_hash}}`
- Highest existing IDs in the base plan (number above these):
  - TASK: {{base_max_task}}
  - MIG: {{base_max_mig}}
  - DEP: {{base_max_dep}}
  - ENV: {{base_max_env}}
  - RISK: {{base_max_risk}}

Base plan (read-only reference — do not duplicate into output):

```
{{base_plan_content}}
```

The spec path below points at the **resolved** extension spec (base +
delta already concatenated). Base ACs are already green; your plan
must add the delta without touching base plan entries.
{{/if}}
## Spec (immutable input)

The approved spec from the Analyst is at:
```
{{spec_path}}
```

Read it end to end. Do not re-litigate it.

## Acceptance Contract (rubric)

Your plan must satisfy every clause or mark it deferred with a reason:
```
framework/policy/acceptance_contract.md
```

## Stack profile

Active profile: `{{profile}}`. Read the full bundle:
```
framework/profiles/{{profile}}/conventions.md
framework/profiles/{{profile}}/stack_addendum.md
framework/profiles/{{profile}}/acceptance_extras.md
framework/profiles/{{profile}}/commands.json
```

The stack addendum's committed choices are locked. Do not re-decide them.

## Run directory

```
{{run_dir}}
```

Produce `plan.md` now. Run all self-checks from your system prompt
before emitting.
