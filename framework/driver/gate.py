"""
Shepherd-mode gate UX.

Blocks after the Analyst and Architect phases and asks the developer
to approve, edit, or abort the produced artifact. A single function,
`prompt_gate`, runs the interaction; the orchestrator calls it between
phases.

Verdicts:
- `approve` — continue to the next phase.
- `edit`    — the developer supplies a multi-line delta; the current
              phase is re-run with the delta as `human_delta` context.
- `abort`   — end the run.

The delta is free-form Markdown. Agents interpret it per their
iteration rules (Analyst: apply to spec; Architect: apply to plan).
"""

from __future__ import annotations

import os
import sys
from dataclasses import dataclass
from pathlib import Path

# Environment-variable overrides for non-interactive runs (CI, tests).
# If set, `prompt_gate` skips stdin and uses the override instead.
#   FRAMEWORK_GATE_VERDICT=approve|edit|abort
#   FRAMEWORK_GATE_DELTA=<path to delta file>   (only read when verdict=edit)
ENV_VERDICT = "FRAMEWORK_GATE_VERDICT"
ENV_DELTA_PATH = "FRAMEWORK_GATE_DELTA"

_VALID_VERDICTS = {"approve", "edit", "abort"}
_EDIT_TERMINATOR = "."


@dataclass
class GateOutcome:
    verdict: str  # one of _VALID_VERDICTS
    delta: str = ""  # non-empty only when verdict == "edit"


def prompt_gate(artifact_path: Path, label: str) -> GateOutcome:
    """Display the artifact path, summarize it, and block for a verdict.

    `label` is a short tag like "spec" or "plan" used in prompts.
    Returns a GateOutcome.
    """
    env_verdict = os.environ.get(ENV_VERDICT, "").strip().lower()
    if env_verdict:
        return _from_env(env_verdict)

    _print_banner(artifact_path, label)

    while True:
        verdict = input(f"{label} verdict? (approve / edit / abort): ").strip().lower()
        if verdict in _VALID_VERDICTS:
            break
        print(f"  unrecognized: {verdict!r}. Choose approve, edit, or abort.")

    if verdict == "edit":
        delta = _read_multiline_delta(label)
        if not delta.strip():
            print("  empty delta — treating as approve.")
            return GateOutcome(verdict="approve")
        return GateOutcome(verdict="edit", delta=delta)
    return GateOutcome(verdict=verdict)


# ---- internals ----


def _print_banner(artifact_path: Path, label: str) -> None:
    size = artifact_path.stat().st_size if artifact_path.exists() else 0
    print()
    print(f"  === {label} gate ===")
    print(f"  artifact: {artifact_path}")
    print(f"  size:     {size} bytes")
    print(f"  review the file above, then pick a verdict below.")
    print(f"  edit mode: type your delta, then a single '.' on its own line to finish.")
    print()


def _read_multiline_delta(label: str) -> str:
    print(
        f"  Enter the {label} delta in Markdown. End with '{_EDIT_TERMINATOR}' on its own line."
    )
    print()
    lines: list[str] = []
    while True:
        try:
            line = input()
        except EOFError:
            break
        if line.strip() == _EDIT_TERMINATOR:
            break
        lines.append(line)
    return "\n".join(lines)


def _from_env(verdict: str) -> GateOutcome:
    if verdict not in _VALID_VERDICTS:
        raise ValueError(
            f"{ENV_VERDICT}={verdict!r}; expected one of {sorted(_VALID_VERDICTS)}"
        )
    if verdict != "edit":
        return GateOutcome(verdict=verdict)
    delta_path = os.environ.get(ENV_DELTA_PATH, "").strip()
    if not delta_path:
        raise ValueError(
            f"{ENV_VERDICT}=edit but {ENV_DELTA_PATH} not set to a delta file path"
        )
    delta = Path(delta_path).read_text(encoding="utf-8")
    return GateOutcome(verdict="edit", delta=delta)
