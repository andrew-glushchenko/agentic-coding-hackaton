# Analyst — User Prompt Template

_Rendered by the driver at runtime. Placeholders in `{{...}}` are
substituted from the run context. Lines inside `{{#if}}` blocks are
omitted when the condition is false._

---

{{#if is_rerun}}
## Iteration context (re-run)

You previously produced `{{previous_spec_path}}`.

Human delta from the spec gate:

```
{{human_delta}}
```

Apply this delta and re-emit the spec. Record a row in §1 Iteration
History with trigger `spec-edited`.
{{/if}}

## Required output

Write `spec.md` to:
```
{{run_dir}}/spec.md
```

## Schema (required output shape)

Read and conform exactly to:
```
framework/templates/spec_schema.md
```

## Baseline NFRs and acceptance contract

The framework baseline NFRs are stated in spec schema §9.2 and expanded
in:
```
framework/policy/acceptance_contract.md
```

Inherit the baseline in §9.2 unless the FR overrides a clause. State
overrides explicitly.

{{#if has_wireframes}}
## UI wireframes (secondary input)

Wireframe images are attached for this run. Open each one with the
Read tool before writing the spec — Claude Code surfaces PNG/JPG
content visually.

{{wireframe_list}}

Use wireframes as a secondary input to the FR, not as a replacement:

- Derive FRs / ACs only for behaviors the FR actually requires or
  implies. A wireframe element that's not FR-supported is a §12 Open
  Question, not a silent new requirement (rule 2).
- When a wireframe clarifies ordering, grouping, or an observable UI
  state (empty, loading, error), fold it into the relevant FR or AC;
  do not invent a new "Screens" section.
- If a wireframe contradicts the FR text, the FR wins — flag the
  contradiction as a §12 Open Question with a proposed resolution.
- Never name a framework, component library, or CSS system based on
  the wireframe's visual style. Tech-neutrality (rule 1) still holds.
{{/if}}
{{#if extension_mode}}
## Extension context

This is an `--extend-with` run. Re-read the **Extension mode** section
of your system prompt before writing. You are producing a delta-only
spec. DO NOT paste the base spec into your output — the orchestrator
concatenates base + delta at resolution time.

- Base run dir: `{{base_run_dir}}`
- Base spec hash (for the `## Extends` header): `sha256:{{base_spec_hash}}`
- Highest existing IDs in the base (number above these):
  - FR: {{base_max_fr}}
  - AC: {{base_max_ac}}
  - US: {{base_max_us}}
  - EP: {{base_max_ep}}

Base spec (read-only reference — do not duplicate into output):

```
{{base_spec_content}}
```

The FR block below is the **delta** FR — the new capability to
integrate. Treat base ACs as immutable; cover only the delta's FRs/USs
with new ACs numbered above AC-{{base_max_ac}}.
{{/if}}
## Functional Requirements (source of truth)

Below is the FR document. Produce a complete spec.md that conforms to
the schema. Follow the hard rules in your system prompt. Run all
self-checks before emitting.

---

{{fr_content}}

---

Produce `spec.md` now.
