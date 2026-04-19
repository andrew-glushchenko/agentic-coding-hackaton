"""
Orchestrator for the agentic pipeline.

Pipeline:
    fr.md
      -> [1] analyst     -> spec.md      (gate)
      -> [2] architect   -> plan.md      (gate)
      -> [3] implementer -> code + tests
      -> [4] qa          -> report.json
        pass -> [5] reviewer -> review.md
        fail -> back to [3] with report (max 3 retries); on exhausted
                 retries the orchestrator escalates to the human
                 operator rather than looping forever.

Token-budget note:
    Some artifact sections are gate-only — phrased for a human reviewer,
    not needed by downstream agents. The driver strips those sections
    before rendering the artifact into an agent prompt. See
    `_artifact_for_downstream`. Currently applies to plan §14 Open
    Items; may extend to spec §12 pre-gate blocks if they ever grow.

Design constraints this orchestrator respects:

- **Shepherd mode.** The developer approves at the spec and plan gates
  (see `gate.py`). Between plan-approved and Reviewer, the pipeline is
  autonomous.
- **Artifact-based inter-agent communication.** Each phase reads files
  written by the previous phase; there is no in-memory state passed
  between agents. This keeps the pipeline reproducible and allows
  replaying from any phase.
- **Deterministic QA.** Test/lint/typecheck results come from a
  subprocess runner (see `qa.py`), not from an LLM. The Reviewer cites
  `qa/report.json`; it does not re-judge test output.
"""

from __future__ import annotations

import json
import os
import re
import shutil
import sys
import time
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path

from agent_runner import AgentResult, run_agent
from gate import GateOutcome, prompt_gate
from qa import render_failure_summary, run_qa
from render import render_file
from review_verdict import extract_blockers, parse_verdict
from spec_resolver import (
    SpecResolutionError,
    base_ids,
    base_plan_ids,
    compute_spec_hash,
    resolve,
)

MAX_QA_RETRIES = 3

# Per-phase wall-clock ceilings (seconds). Defaults tuned for notes-sized
# FRs; hackathon-sized FRs with wireframes blow past these. Override via
# env so operators can tune without code edits:
#   FRAMEWORK_ANALYST_WALL_CLOCK_SECONDS
#   FRAMEWORK_ARCHITECT_WALL_CLOCK_SECONDS
#   FRAMEWORK_IMPLEMENTER_WALL_CLOCK_SECONDS
#   FRAMEWORK_REVIEWER_WALL_CLOCK_SECONDS
_WALL_CLOCK_DEFAULTS = {
    "analyst": 900,
    "architect": 900,
    "implementer": 1800,
    "reviewer": 900,
}


def _wall_clock(phase: str) -> int:
    env_key = f"FRAMEWORK_{phase.upper()}_WALL_CLOCK_SECONDS"
    raw = os.environ.get(env_key)
    if raw is None:
        return _WALL_CLOCK_DEFAULTS[phase]
    try:
        return int(raw)
    except ValueError:
        return _WALL_CLOCK_DEFAULTS[phase]


def _log(msg: str) -> None:
    """Timestamped, flushed progress line. One line per meaningful event.
    Goes to stderr so stdout stays clean for artifacts/piping."""
    ts = datetime.now().strftime("%H:%M:%S")
    print(f"[{ts}] {msg}", file=sys.stderr, flush=True)


def _record_usage(run_dir: Path, phase_label: str, result: AgentResult) -> None:
    """Append a per-phase usage entry to `run_dir/usage.json` and log a
    one-liner. File shape:

        {
          "run_id": "...",
          "phases": [{phase, cost_usd, input_tokens, ...}, ...],
          "totals": {cost_usd, input_tokens, ...}
        }

    Rewritten atomically after every phase so a mid-run `cat usage.json`
    shows partial state. `phase_label` is the human-facing name (e.g.
    `analyst`, `implementer attempt_0`); identical labels from retries
    are kept as separate rows so per-attempt cost is visible.
    """
    usage_path = run_dir / "usage.json"
    try:
        existing = json.loads(usage_path.read_text(encoding="utf-8"))
    except (FileNotFoundError, json.JSONDecodeError):
        existing = {"run_id": run_dir.name, "phases": [], "totals": {}}

    phases = existing.get("phases", [])
    phases.append(
        {
            "phase": phase_label,
            "duration_seconds": round(result.duration_seconds, 2),
            "num_turns": result.num_turns,
            "cost_usd": round(result.cost_usd, 6),
            "input_tokens": result.input_tokens,
            "output_tokens": result.output_tokens,
            "cache_read_tokens": result.cache_read_tokens,
            "cache_creation_tokens": result.cache_creation_tokens,
            "model_usage": result.model_usage,
        }
    )

    totals = {
        "cost_usd": round(sum(p["cost_usd"] for p in phases), 6),
        "input_tokens": sum(p["input_tokens"] for p in phases),
        "output_tokens": sum(p["output_tokens"] for p in phases),
        "cache_read_tokens": sum(p["cache_read_tokens"] for p in phases),
        "cache_creation_tokens": sum(p["cache_creation_tokens"] for p in phases),
        "num_turns": sum(p["num_turns"] for p in phases),
    }
    # Preserve non-standard totals fields (e.g., review_driven_retries)
    # written by sibling code paths, so they aren't wiped on rewrite.
    for k, v in existing.get("totals", {}).items():
        if k not in totals:
            totals[k] = v
    payload = {"run_id": run_dir.name, "phases": phases, "totals": totals}
    tmp = usage_path.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
    tmp.replace(usage_path)

    _log(
        f"  ${result.cost_usd:.4f} · "
        f"in={result.input_tokens} out={result.output_tokens} "
        f"cache_r={result.cache_read_tokens} cache_w={result.cache_creation_tokens} "
        f"turns={result.num_turns} "
        f"(run total ${totals['cost_usd']:.4f})"
    )


@dataclass
class RunContext:
    run_dir: Path
    profile_dir: Path
    fr_path: Path
    repo_root: Path
    profile: str  # e.g. "vapor"
    # Optional: path to a previous run dir whose spec.md + plan.md the
    # developer has already approved. When set, the Analyst/Architect
    # phases and both gates are skipped; the pipeline resumes at
    # Implementer. See `run()`.
    resume_from: Path | None = None
    # Optional: path to a previous `review.md` whose blocking issues the
    # Implementer should close on this pass. Requires `resume_from`
    # (the spec + plan the review was judging must come along). The
    # blocker summary is extracted from §3 and fed to Implementer
    # attempt 0 only; later QA-retry attempts use the normal path.
    close_blockers: Path | None = None
    # Optional: directory of PNG/JPG wireframes the Analyst reads via
    # vision. Incompatible with `resume_from` (wireframes only affect
    # the Analyst phase, which is skipped on resume).
    wireframes_dir: Path | None = None
    # Optional: path to a delta FR for `--extend-with` mode. Presence
    # switches the run to extension mode: Analyst + Architect re-run
    # with the base spec/plan attached as read-only context, and produce
    # delta-only artifacts with `## Extends` provenance headers. The base
    # run dir comes from `resume_from` (required when this is set).
    # Mutually exclusive with `close_blockers`.
    extend_with: Path | None = None
    # Runtime-only guard against cascading review-driven retries when
    # `FRAMEWORK_ENFORCE_REVIEWER=on`. Flipped true after the first
    # auto-retry; never re-read from disk on resume.
    review_retry_used: bool = False

    @property
    def extension_mode(self) -> bool:
        return self.extend_with is not None

    @property
    def base_run_dir(self) -> Path | None:
        """The base run being extended. Aliases `resume_from` — in
        extension mode the base run carries the spec/plan we extend."""
        if not self.extension_mode:
            return None
        return self.resume_from


# --------------------------------------------------------------------------- #
# Phase: Analyst (fr.md -> spec.md)
# --------------------------------------------------------------------------- #


def phase_analyst(ctx: RunContext, human_delta: str = "") -> Path:
    """Produce `spec.md`. Re-runs apply the human delta from the spec gate.

    If `ctx.wireframes_dir` is set, a list of image paths is passed
    into the prompt; the Analyst reads them via Claude's vision
    capability and folds the UI behaviors back into FRs / ACs /
    §12 Open Questions per its existing rule 2.
    """
    system_prompt = _agent_file("analyst", "system_prompt.md").read_text("utf-8")
    template_path = _agent_file("analyst", "user_prompt_template.md")

    previous_spec_path = ctx.run_dir / "spec.md"
    is_rerun = bool(human_delta) and previous_spec_path.exists()

    # Wireframes routed here only on a fresh run. When the caller
    # combines --wireframes with --resume-from, phase_analyst is not
    # invoked at all; the images are consumed by the Implementer.
    wireframe_paths: list[Path] = []
    if ctx.resume_from is None:
        wireframe_paths = _copied_wireframe_paths(ctx)

    context = {
        "is_rerun": is_rerun,
        "previous_spec_path": str(previous_spec_path) if is_rerun else "",
        "human_delta": human_delta,
        "run_dir": str(ctx.run_dir),
        "fr_content": ctx.fr_path.read_text(encoding="utf-8"),
        "has_wireframes": bool(wireframe_paths),
        "wireframe_list": "\n".join(f"- `{p}`" for p in wireframe_paths),
    }
    context.update(_analyst_extension_context(ctx))
    user_prompt = render_file(template_path, context)

    label = "analyst" + (" (rerun)" if is_rerun else "")
    if wireframe_paths:
        label += f" [+{len(wireframe_paths)} wireframes]"
    _log(f"→ {label} starting")
    t0 = time.monotonic()
    result = run_agent(
        phase="analyst",
        system_prompt=system_prompt,
        user_prompt=user_prompt,
        cwd=ctx.repo_root,
        run_dir=ctx.run_dir,
        timeout_seconds=_wall_clock("analyst"),
    )
    _record_usage(ctx.run_dir, label, result)

    spec_path = ctx.run_dir / "spec.md"
    if not spec_path.exists():
        raise RuntimeError(f"analyst did not write {spec_path}")
    _log(f"✓ {label} done ({time.monotonic() - t0:.1f}s, wrote {spec_path.name})")
    return spec_path


# --------------------------------------------------------------------------- #
# Phase: Architect (spec.md -> plan.md)
# --------------------------------------------------------------------------- #


def phase_architect(
    ctx: RunContext,
    spec_path: Path,
    *,
    human_delta: str = "",
    qa_failure_summary: str = "",
    qa_attempt: int = 0,
) -> Path:
    """Produce `plan.md`. Re-runs from plan-gate delta OR from qa-retry
    escalation (when the Implementer logs a plan flaw)."""
    system_prompt = _agent_file("architect", "system_prompt.md").read_text("utf-8")
    template_path = _agent_file("architect", "user_prompt_template.md")

    previous_plan_path = ctx.run_dir / "plan.md"
    is_plan_edit = bool(human_delta) and previous_plan_path.exists()
    is_qa_retry = bool(qa_failure_summary) and previous_plan_path.exists()
    is_rerun = is_plan_edit or is_qa_retry

    context = {
        "is_rerun": is_rerun,
        "is_plan_edit": is_plan_edit,
        "is_qa_retry": is_qa_retry,
        "previous_plan_path": str(previous_plan_path) if is_rerun else "",
        "human_delta": human_delta,
        "qa_failure_summary": qa_failure_summary,
        "qa_attempt": qa_attempt,
        "run_dir": str(ctx.run_dir),
        "spec_path": str(spec_path),
        "profile": ctx.profile,
    }
    context.update(_architect_extension_context(ctx))
    user_prompt = render_file(template_path, context)

    if is_qa_retry:
        label = f"architect (replan after qa_attempt {qa_attempt})"
    elif is_plan_edit:
        label = "architect (rerun)"
    else:
        label = "architect"
    _log(f"→ {label} starting")
    t0 = time.monotonic()
    result = run_agent(
        phase="architect",
        system_prompt=system_prompt,
        user_prompt=user_prompt,
        cwd=ctx.repo_root,
        run_dir=ctx.run_dir,
        timeout_seconds=_wall_clock("architect"),
    )
    _record_usage(ctx.run_dir, label, result)

    plan_path = ctx.run_dir / "plan.md"
    if not plan_path.exists():
        raise RuntimeError(f"architect did not write {plan_path}")
    _log(f"✓ {label} done ({time.monotonic() - t0:.1f}s, wrote {plan_path.name})")
    return plan_path


# --------------------------------------------------------------------------- #
# Phase: Implementer (spec.md + stripped plan.md -> code)
# --------------------------------------------------------------------------- #


def phase_implementer(
    ctx: RunContext,
    spec_path: Path,
    plan_path: Path,
    *,
    qa_report_path: Path | None = None,
    qa_attempt: int = 0,
    review_path: Path | None = None,
    review_blockers_summary: str = "",
    wireframe_paths: list[Path] | None = None,
) -> None:
    """Produce code in-place. On QA retry, also reads the QA report.
    On review retry (first attempt of a --close-blockers run), reads
    the review path and a blocker summary extracted from §3.
    On UI refresh (wireframes + --resume-from), treats the run as a
    scoped UI pass against an already-green backend."""
    system_prompt = _agent_file("implementer", "system_prompt.md").read_text("utf-8")
    template_path = _agent_file("implementer", "user_prompt_template.md")

    # Strip plan §14 before handing to the implementer.
    stripped_plan_path = _write_downstream_plan(ctx, plan_path)

    qa_failure_summary = ""
    if qa_report_path is not None:
        qa_failure_summary = render_failure_summary(qa_report_path)

    wireframe_paths = wireframe_paths or []

    context = {
        "is_retry": qa_report_path is not None,
        "qa_attempt": qa_attempt,
        "qa_report_path": str(qa_report_path) if qa_report_path else "",
        "qa_failure_summary": qa_failure_summary,
        "is_review_retry": review_path is not None,
        "review_path": str(review_path) if review_path else "",
        "review_blockers_summary": review_blockers_summary,
        "is_ui_refresh": bool(wireframe_paths),
        "wireframe_list": "\n".join(f"- `{p}`" for p in wireframe_paths),
        "repo_root": str(ctx.repo_root),
        "run_dir": str(ctx.run_dir),
        "spec_path": str(spec_path),
        "plan_path": str(stripped_plan_path),
        "profile": ctx.profile,
    }
    context.update(_implementer_extension_context(ctx))
    user_prompt = render_file(template_path, context)

    tags: list[str] = []
    if qa_report_path is not None:
        tags.append("qa-retry")
    if review_path is not None:
        tags.append("review-retry")
    if wireframe_paths:
        tags.append(f"ui-refresh+{len(wireframe_paths)}wf")
    tag_str = f" [{', '.join(tags)}]" if tags else ""
    label = f"implementer attempt_{qa_attempt}{tag_str}"
    _log(f"→ {label} starting")
    t0 = time.monotonic()
    result = run_agent(
        phase=f"implementer_attempt_{qa_attempt}",
        system_prompt=system_prompt,
        user_prompt=user_prompt,
        cwd=ctx.repo_root,
        run_dir=ctx.run_dir,
        timeout_seconds=_wall_clock("implementer"),
    )
    _record_usage(ctx.run_dir, label, result)
    _log(f"✓ {label} done ({time.monotonic() - t0:.1f}s)")


# --------------------------------------------------------------------------- #
# Phase: QA (deterministic)
# --------------------------------------------------------------------------- #


def phase_qa(ctx: RunContext) -> Path:
    """Run commands.json lint/typecheck/test/smoke_ui; write `qa/report.json`.
    No LLM in this phase."""
    _log("→ qa starting")
    t0 = time.monotonic()
    report_path = run_qa(
        run_dir=ctx.run_dir,
        profile_dir=ctx.profile_dir,
        repo_root=ctx.repo_root,
    )
    passed = _qa_passed(report_path)
    icon = "✓" if passed else "✗"
    _log(f"{icon} qa done ({time.monotonic() - t0:.1f}s, passed={passed})")
    return report_path


# --------------------------------------------------------------------------- #
# Phase: Reviewer
# --------------------------------------------------------------------------- #


def phase_reviewer(
    ctx: RunContext, spec_path: Path, plan_path: Path, qa_report_path: Path
) -> Path:
    system_prompt = _agent_file("reviewer", "system_prompt.md").read_text("utf-8")
    template_path = _agent_file("reviewer", "user_prompt_template.md")

    stripped_plan_path = _write_downstream_plan(ctx, plan_path)
    deviations_path = ctx.run_dir / "implementer_deviations.md"

    ui_coverage_flag = os.environ.get("FRAMEWORK_REVIEWER_UI_COVERAGE", "on").lower()
    context = {
        "run_dir": str(ctx.run_dir),
        "repo_root": str(ctx.repo_root),
        "spec_path": str(spec_path),
        "plan_path": str(stripped_plan_path),
        "qa_report_path": str(qa_report_path),
        "profile": ctx.profile,
        "has_deviations": deviations_path.exists(),
        "ui_coverage_disabled": ui_coverage_flag != "on",
    }
    user_prompt = render_file(template_path, context)

    _log("→ reviewer starting")
    t0 = time.monotonic()
    result = run_agent(
        phase="reviewer",
        system_prompt=system_prompt,
        user_prompt=user_prompt,
        cwd=ctx.repo_root,
        run_dir=ctx.run_dir,
        timeout_seconds=_wall_clock("reviewer"),
    )
    _record_usage(ctx.run_dir, "reviewer", result)

    review_path = ctx.run_dir / "review.md"
    if not review_path.exists():
        raise RuntimeError(f"reviewer did not write {review_path}")
    _log(f"✓ reviewer done ({time.monotonic() - t0:.1f}s, wrote {review_path.name})")
    return review_path


# --------------------------------------------------------------------------- #
# Gate (blocks for human input at spec + plan)
# --------------------------------------------------------------------------- #


def gate(ctx: RunContext, artifact: Path, label: str) -> GateOutcome:
    return prompt_gate(artifact, label)


# --------------------------------------------------------------------------- #
# Gate-only section stripping
# --------------------------------------------------------------------------- #

_PLAN_GATE_ONLY_SECTION_RE = re.compile(
    r"^##\s+14[\.\s]",  # "## 14. Open Items..." — major section header
    re.MULTILINE,
)
_NEXT_H2_RE = re.compile(r"^##\s+", re.MULTILINE)
_TRAILING_SEPARATOR_RE = re.compile(r"\n+---\s*\n+\Z", re.MULTILINE)


def _artifact_for_downstream(artifact_md: str, artifact_kind: str) -> str:
    """Strip gate-only sections before passing an artifact to a downstream agent.

    Gate-only sections are authored for the human reviewer at the spec
    or plan gate; agents act on the rest of the document. Stripping
    them removes pure token weight without losing implementation
    context.

    Rules:
      - plan: drop `## 14. Open Items Raised During Planning` through
        the next `## ` H2 header or EOF.
      - spec: currently no-op; the Analyst already compresses resolved
        Q-N entries to one-liners, so §12 is small. Revisit if it grows.
    """
    if artifact_kind == "spec":
        return artifact_md
    if artifact_kind != "plan":
        raise ValueError(f"unknown artifact_kind: {artifact_kind!r}")

    start_match = _PLAN_GATE_ONLY_SECTION_RE.search(artifact_md)
    if not start_match:
        return artifact_md
    start = start_match.start()
    tail = artifact_md[start_match.end():]
    next_match = _NEXT_H2_RE.search(tail)
    if next_match:
        end = start_match.end() + next_match.start()
        stripped = artifact_md[:start] + artifact_md[end:]
    else:
        stripped = artifact_md[:start]
    stripped = _TRAILING_SEPARATOR_RE.sub("\n", stripped)
    return stripped.rstrip() + "\n"


# --------------------------------------------------------------------------- #
# Top-level run loop
# --------------------------------------------------------------------------- #


def run(ctx: RunContext) -> None:
    """Full shepherd-mode run: gates at spec + plan; autonomous through
    Implementer + QA + Reviewer with bounded retries.

    If `ctx.resume_from` is set, the spec and plan are copied from that
    directory and treated as pre-approved; neither phase re-runs and
    neither gate prompts. This is the fast path for iterating on the
    Implementer → QA → Reviewer loop without re-approving earlier work.

    If `ctx.extension_mode` is set (via `--extend-with`), the Analyst
    and Architect re-run with the base spec/plan injected as read-only
    context and produce delta-only artifacts. `spec_resolved.md` and
    `plan_resolved.md` are written after each phase so the human gate
    sees the full picture; downstream phases read the delta files so
    the `## Extends` header drives §13 regression checks.
    """
    if ctx.extension_mode:
        result = _run_extension_phases(ctx)
        if result is None:
            return
        spec_path, plan_path = result
    elif ctx.resume_from is not None:
        spec_path, plan_path = _resume_artifacts(ctx)
    else:
        spec_path = _loop_phase_with_gate(
            ctx=ctx,
            label="spec",
            produce=lambda delta: phase_analyst(ctx, human_delta=delta),
        )
        if spec_path is None:  # abort
            return

        plan_path = _loop_phase_with_gate(
            ctx=ctx,
            label="plan",
            produce=lambda delta: phase_architect(ctx, spec_path, human_delta=delta),
        )
        if plan_path is None:
            return

    # Review-retry context is applied to attempt 0 only; subsequent QA
    # retries fall back to the normal failure-summary path.
    review_path, review_blockers_summary = _review_retry_inputs(ctx)

    # Wireframes on a resumed run ride into the Implementer as a
    # UI-refresh pass. Also attempt-0-only for the same reason.
    ui_refresh_paths: list[Path] = []
    if ctx.resume_from is not None and ctx.wireframes_dir is not None:
        ui_refresh_paths = _copied_wireframe_paths(ctx)

    qa_report_path: Path | None = None
    last_report_for_escalation: Path | None = None
    for attempt in range(MAX_QA_RETRIES + 1):
        phase_implementer(
            ctx,
            spec_path,
            plan_path,
            qa_report_path=qa_report_path,
            qa_attempt=attempt,
            review_path=review_path if attempt == 0 else None,
            review_blockers_summary=review_blockers_summary if attempt == 0 else "",
            wireframe_paths=ui_refresh_paths if attempt == 0 else None,
        )
        qa_report_path = phase_qa(ctx)
        if _qa_passed(qa_report_path):
            break
        last_report_for_escalation = qa_report_path
        # Check for a plan-flaw deviation; if present, re-plan instead of looping.
        if _deviations_say_plan_flaw(ctx):
            qa_failure_summary = render_failure_summary(qa_report_path)
            plan_path = phase_architect(
                ctx,
                spec_path,
                qa_failure_summary=qa_failure_summary,
                qa_attempt=attempt + 1,
            )
            # Re-implement from the freshly re-planned state; keep qa_report_path
            # so the implementer still sees the prior failure.
            (ctx.run_dir / "implementer_deviations.md").unlink(missing_ok=True)
    else:
        _escalate_to_human(ctx, last_report_for_escalation)
        return

    phase_reviewer(ctx, spec_path, plan_path, qa_report_path)

    # Tier 2: verdict-driven retry. Flag-gated OFF by default so
    # `FRAMEWORK_ENFORCE_REVIEWER=off` behaves identically to today
    # (Reviewer is diagnostic-only, its FAIL triggers nothing).
    # Enable only after offline-validating the new Reviewer prompt
    # against known artifacts — see framework/docs/framework-coverage-enforcement.md.
    _maybe_enforce_review_verdict(ctx, spec_path, plan_path)


def _maybe_enforce_review_verdict(
    ctx: RunContext, spec_path: Path, plan_path: Path
) -> None:
    if os.environ.get("FRAMEWORK_ENFORCE_REVIEWER", "off").lower() != "on":
        return
    if ctx.review_retry_used:
        return
    try:
        budget = int(os.environ.get("FRAMEWORK_REVIEWER_RETRY_BUDGET", "1"))
    except ValueError:
        budget = 1
    if budget <= 0:
        return

    review_path = ctx.run_dir / "review.md"
    verdict = parse_verdict(review_path)
    _log(f"  reviewer verdict: {verdict}")
    if verdict != "FAIL":
        return

    blockers = extract_blockers(review_path)
    (ctx.run_dir / "review_retry_reason.md").write_text(
        "Auto-retry triggered by Reviewer FAIL verdict "
        "(FRAMEWORK_ENFORCE_REVIEWER=on).\n\n"
        "## Blockers\n\n" + (blockers or "_(no blockers extracted)_") + "\n",
        encoding="utf-8",
    )
    ctx.review_retry_used = True
    _log("↻ review-driven retry starting (budget=1)")

    phase_implementer(
        ctx,
        spec_path,
        plan_path,
        review_path=review_path,
        review_blockers_summary=blockers,
    )
    qa_report_path = phase_qa(ctx)
    phase_reviewer(ctx, spec_path, plan_path, qa_report_path)
    _mark_review_retry_in_usage(ctx.run_dir)


def _mark_review_retry_in_usage(run_dir: Path) -> None:
    """Patch `usage.json.totals.review_driven_retries` after the retry
    cycle completes. `_record_usage` now preserves non-standard totals
    fields across writes, so ordering is no longer load-bearing — but
    we still write this last to keep the intent obvious.
    """
    usage_path = run_dir / "usage.json"
    if not usage_path.exists():
        return
    try:
        payload = json.loads(usage_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return
    totals = payload.setdefault("totals", {})
    totals["review_driven_retries"] = totals.get("review_driven_retries", 0) + 1
    tmp = usage_path.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
    tmp.replace(usage_path)


def _loop_phase_with_gate(
    *,
    ctx: RunContext,
    label: str,
    produce,  # callable(delta: str) -> Path
    gate_artifact=None,  # callable(artifact: Path) -> Path; defaults to identity
):
    """Run `produce` then gate. `gate_artifact`, if given, maps the
    produced path to the one shown at the gate (used in extension mode
    to show `spec_resolved.md` while the Analyst/Architect actually
    wrote the delta `spec.md` / `plan.md`)."""
    delta = ""
    while True:
        artifact = produce(delta)
        shown = gate_artifact(artifact) if gate_artifact is not None else artifact
        outcome = gate(ctx, shown, label)
        if outcome.verdict == "approve":
            return artifact
        if outcome.verdict == "abort":
            print(f"  {label} gate aborted. Run stopped.")
            return None
        if outcome.verdict == "edit":
            delta = outcome.delta
            continue
        raise AssertionError(f"unexpected gate verdict: {outcome.verdict}")


def _run_extension_phases(ctx: RunContext) -> tuple[Path, Path] | None:
    """Run Analyst + Architect in extension mode. Returns
    (delta_spec_path, delta_plan_path) for the Implementer/QA/Reviewer
    loop, or None on gate abort.

    The base spec/plan are validated up front; `## Extends` headers in
    base artifacts are refused (v1 — no chain extensions). Resolved
    artifacts (`spec_resolved.md`, `plan_resolved.md`) are written
    after each phase for human gate review.
    """
    base_dir = ctx.base_run_dir
    assert base_dir is not None
    base_spec = base_dir / "spec.md"
    base_plan = base_dir / "plan.md"
    for p in (base_spec, base_plan):
        if not p.is_file():
            raise RuntimeError(f"extension mode: base artifact missing: {p}")
    if _has_extends_header(base_spec):
        raise RuntimeError(
            f"extension mode: base spec {base_spec} is itself an extension. "
            "v1 supports single-hop extensions only."
        )

    spec_path = _loop_phase_with_gate(
        ctx=ctx,
        label="spec",
        produce=lambda delta: phase_analyst(ctx, human_delta=delta),
        gate_artifact=lambda p: _write_resolved(ctx, p, "spec"),
    )
    if spec_path is None:
        return None

    resolved_spec_path = ctx.run_dir / "spec_resolved.md"
    plan_path = _loop_phase_with_gate(
        ctx=ctx,
        label="plan",
        produce=lambda delta: phase_architect(
            ctx, resolved_spec_path, human_delta=delta
        ),
        gate_artifact=lambda p: _write_resolved(ctx, p, "plan"),
    )
    if plan_path is None:
        return None

    return spec_path, plan_path


def _write_resolved(ctx: RunContext, artifact_path: Path, kind: str) -> Path:
    """Resolve `artifact_path` (delta with ## Extends header) against its
    base and write `<kind>_resolved.md` into the run dir. Returns the
    resolved path. Used both for gate preview and as `spec_path` for the
    Architect (which needs the full spec to plan against).
    """
    assert kind in ("spec", "plan")
    try:
        resolved_text = resolve(artifact_path)
    except SpecResolutionError as exc:
        raise RuntimeError(
            f"could not resolve {kind} {artifact_path}: {exc}"
        ) from exc
    out = ctx.run_dir / f"{kind}_resolved.md"
    out.write_text(resolved_text, encoding="utf-8")
    return out


def _has_extends_header(path: Path) -> bool:
    try:
        head = path.read_text(encoding="utf-8")[:400]
    except OSError:
        return False
    return bool(re.match(r"\A\s*##\s+Extends\b", head, re.IGNORECASE))


def _analyst_extension_context(ctx: RunContext) -> dict:
    """Extension-mode template vars for the Analyst's user prompt.
    Empty dict in non-extension runs — `{{#if extension_mode}}` blocks
    evaluate false."""
    if not ctx.extension_mode:
        return {"extension_mode": False}
    base_spec = ctx.base_run_dir / "spec.md"  # type: ignore[union-attr]
    ids = base_ids(base_spec)
    return {
        "extension_mode": True,
        "base_run_dir": str(ctx.base_run_dir),
        "base_spec_hash": compute_spec_hash(base_spec),
        "base_spec_content": base_spec.read_text(encoding="utf-8"),
        "base_max_fr": ids["fr"],
        "base_max_ac": ids["ac"],
        "base_max_us": ids["us"],
        "base_max_ep": ids["ep"],
    }


def _architect_extension_context(ctx: RunContext) -> dict:
    if not ctx.extension_mode:
        return {"extension_mode": False}
    base_plan = ctx.base_run_dir / "plan.md"  # type: ignore[union-attr]
    ids = base_plan_ids(base_plan)
    base_spec = ctx.base_run_dir / "spec.md"  # type: ignore[union-attr]
    spec_ids = base_ids(base_spec)
    return {
        "extension_mode": True,
        "base_run_dir": str(ctx.base_run_dir),
        "base_plan_hash": compute_spec_hash(base_plan),
        "base_plan_content": base_plan.read_text(encoding="utf-8"),
        "base_max_task": ids["task"],
        "base_max_mig": ids["mig"],
        "base_max_dep": ids["dep"],
        "base_max_env": ids["env"],
        "base_max_risk": ids["risk"],
        "base_max_ac": spec_ids["ac"],
    }


def _implementer_extension_context(ctx: RunContext) -> dict:
    if not ctx.extension_mode:
        return {"extension_mode": False}
    base_spec = ctx.base_run_dir / "spec.md"  # type: ignore[union-attr]
    ids = base_ids(base_spec)
    return {
        "extension_mode": True,
        "base_run_dir": str(ctx.base_run_dir),
        "base_max_ac": ids["ac"],
    }


def _qa_passed(report_path: Path) -> bool:
    data = json.loads(report_path.read_text(encoding="utf-8"))
    return bool(data.get("passed"))


def _deviations_say_plan_flaw(ctx: RunContext) -> bool:
    """True if the Implementer logged any deviation mentioning a plan flaw."""
    devs = ctx.run_dir / "implementer_deviations.md"
    if not devs.exists():
        return False
    content = devs.read_text(encoding="utf-8").lower()
    # Heuristic: the implementer system prompt instructs the log to use
    # "proposed fix" phrasing; any deviation line implies the Architect
    # should re-plan if the fix requires plan changes. Treat presence as
    # a plan-flaw signal; the Architect decides whether it's real.
    return "proposed fix" in content


def _escalate_to_human(ctx: RunContext, report_path: Path | None) -> None:
    escalation = ctx.run_dir / "escalation.md"
    lines = [
        f"# Escalation — {ctx.run_dir.name}",
        "",
        f"QA failed {MAX_QA_RETRIES + 1} attempts in a row. The pipeline "
        "has stopped. A human must look at the latest failure and decide "
        "whether to edit the spec, edit the plan, or give up.",
        "",
    ]
    if report_path is not None:
        lines.append(f"Latest QA report: `{report_path}`")
        lines.append("")
        lines.append("Failure summary:")
        lines.append("")
        lines.append("```")
        lines.append(render_failure_summary(report_path))
        lines.append("```")
    escalation.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print()
    print(f"  !!! escalated: see {escalation}")


# --------------------------------------------------------------------------- #
# Helpers
# --------------------------------------------------------------------------- #


def _agent_file(phase: str, name: str) -> Path:
    return _framework_root() / "agents" / phase / name


def _framework_root() -> Path:
    return Path(__file__).resolve().parent.parent


_REVIEW_BLOCKING_HEADER_RE = re.compile(
    r"^###\s+Blocking issues\b.*$",
    re.MULTILINE | re.IGNORECASE,
)
_REVIEW_NEXT_HEADER_RE = re.compile(r"^#{2,3}\s+", re.MULTILINE)


def _review_retry_inputs(ctx: RunContext) -> tuple[Path | None, str]:
    """If ctx.close_blockers is set, return (review_path, blockers_section).

    The blockers section is the text from `### Blocking issues …`
    through the next `### ` / `## ` header (or EOF). Missing header
    falls back to a truncated full-review excerpt so the Implementer
    at least gets something actionable.
    """
    if ctx.close_blockers is None:
        return None, ""
    review_text = ctx.close_blockers.read_text(encoding="utf-8")
    start_match = _REVIEW_BLOCKING_HEADER_RE.search(review_text)
    if not start_match:
        excerpt = review_text[:4000]
        return ctx.close_blockers, excerpt
    start = start_match.end()
    tail = review_text[start:]
    next_match = _REVIEW_NEXT_HEADER_RE.search(tail)
    section = tail[: next_match.start()] if next_match else tail
    return ctx.close_blockers, section.strip()


_WIREFRAME_EXTS = {".png", ".jpg", ".jpeg", ".webp"}


def _copied_wireframe_paths(ctx: RunContext) -> list[Path]:
    """Copy wireframe images into run_dir/wireframes/ and return the
    copied paths. Idempotent by byte-equality.

    Returning paths inside the run dir keeps the run self-contained —
    if the original source dir moves or is deleted, the spec is still
    reproducible from the run alone.
    """
    if ctx.wireframes_dir is None:
        return []
    src = ctx.wireframes_dir
    if not src.is_dir():
        raise RuntimeError(f"wireframes_dir is not a directory: {src}")
    dst_root = ctx.run_dir / "wireframes"
    dst_root.mkdir(parents=True, exist_ok=True)
    copied: list[Path] = []
    for item in sorted(src.iterdir()):
        if item.suffix.lower() not in _WIREFRAME_EXTS:
            continue
        dst = dst_root / item.name
        if not dst.exists() or dst.read_bytes() != item.read_bytes():
            shutil.copyfile(item, dst)
        copied.append(dst)
    return copied


def _resume_artifacts(ctx: RunContext) -> tuple[Path, Path]:
    """Copy spec.md + plan.md from `ctx.resume_from` into the run dir.

    Idempotent: the copy is skipped if the destination already has the
    same bytes (lets you re-invoke resume without clobbering a mid-run
    file). Raises `RuntimeError` if the source dir is missing either
    artifact — we'd rather fail fast than start the Implementer against
    a stub.
    """
    src = ctx.resume_from
    assert src is not None
    for name in ("spec.md", "plan.md"):
        if not (src / name).is_file():
            raise RuntimeError(f"--resume-from source missing {name}: {src / name}")
        dst = ctx.run_dir / name
        if not dst.exists() or dst.read_bytes() != (src / name).read_bytes():
            shutil.copyfile(src / name, dst)
    _log(f"resumed spec + plan from {src.name}; skipping Analyst + Architect gates.")
    return ctx.run_dir / "spec.md", ctx.run_dir / "plan.md"


def _write_downstream_plan(ctx: RunContext, plan_path: Path) -> Path:
    """Write the stripped plan to run_dir/plan_for_downstream.md and return
    its path. Safe to call multiple times — it's idempotent."""
    stripped = _artifact_for_downstream(
        plan_path.read_text(encoding="utf-8"), "plan"
    )
    out = ctx.run_dir / "plan_for_downstream.md"
    out.write_text(stripped, encoding="utf-8")
    return out
