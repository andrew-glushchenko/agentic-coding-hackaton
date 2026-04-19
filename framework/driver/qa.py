"""
QA runner for the agentic pipeline.

Deterministic: no LLM in this phase. Reads the active profile's
`commands.json`, runs each of `typecheck`, `lint`, `test` in the
repo root, and writes a structured `report.json` to the run
directory's `qa/` subdirectory.

The Implementer agent consumes `qa/report.json` on retry; the
Reviewer agent cites it as the authoritative test-result source.
"""

from __future__ import annotations

import json
import os
import re
import shlex
import subprocess
import sys
import time
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

# Commands QA runs, in order. "lint" is soft (warn-only; see _command_is_failure).
# "smoke_ui" is blocking but optional — profiles without it (`commands.json`
# missing the key) simply skip the step.
_COMMANDS = ["typecheck", "lint", "test", "smoke_ui"]

# Synthetic step name. Not in commands.json — the driver generates it from
# `run_dir/plan_for_downstream.md` and the working tree. Runs before the
# profile commands so a layout drift surfaces before we spend minutes on a
# Docker smoke that was going to fail anyway.
_PLAN_COMPLIANCE_STEP = "plan_compliance"


def _log(msg: str) -> None:
    """Timestamped, flushed progress line on stderr. Mirrors orchestrator._log
    so the two logging streams interleave coherently in the user's terminal."""
    ts = datetime.now().strftime("%H:%M:%S")
    print(f"[{ts}] {msg}", file=sys.stderr, flush=True)

# How much stdout/stderr we keep per command. Keeps report.json bounded.
_TAIL_BYTES = 8 * 1024


@dataclass
class CommandResult:
    name: str
    command: str
    exit_code: int
    duration_seconds: float
    stdout_tail: str
    stderr_tail: str

    def as_dict(self) -> dict[str, Any]:
        return {
            "command": self.command,
            "exit_code": self.exit_code,
            "duration_seconds": round(self.duration_seconds, 2),
            "stdout_tail": self.stdout_tail,
            "stderr_tail": self.stderr_tail,
        }


@dataclass
class QaReport:
    run_id: str
    started_at: str
    finished_at: str
    passed: bool
    commands: dict[str, CommandResult] = field(default_factory=dict)
    failing_commands: list[str] = field(default_factory=list)
    failing_tests: list[str] = field(default_factory=list)
    failure_excerpt: str = ""

    def as_dict(self) -> dict[str, Any]:
        return {
            "run_id": self.run_id,
            "started_at": self.started_at,
            "finished_at": self.finished_at,
            "passed": self.passed,
            "commands": {
                name: result.as_dict() for name, result in self.commands.items()
            },
            "summary": {
                "failing_commands": self.failing_commands,
                "failing_tests": self.failing_tests,
                "failure_excerpt": self.failure_excerpt,
            },
        }


def run_qa(run_dir: Path, profile_dir: Path, repo_root: Path) -> Path:
    """Run the profile's QA commands and write `report.json`.

    Returns the path to the written report. The report is rewritten
    incrementally after every command so a long-running step (e.g.
    smoke_ui building a Docker image) doesn't leave the caller blind —
    `cat qa/report.json` during the run shows partial progress.
    """
    commands = _load_commands(profile_dir)
    qa_dir = run_dir / "qa"
    qa_dir.mkdir(parents=True, exist_ok=True)
    report_path = qa_dir / "report.json"

    started_at = _utc_now_iso()
    t0 = time.monotonic()

    results: dict[str, CommandResult] = {}

    # Synthetic pre-check: validate that the Implementer's working tree
    # conforms to plan §3 File Tree. The LLM sometimes silently drops a
    # `+`-listed file (see run 007, where TASK-10 notes.spec.ts was
    # skipped without a logged deviation). Catching that here gives the
    # Reviewer a deterministic failing command to cite, instead of
    # relying on the model to notice the absence.
    plan_result = _run_plan_compliance_check(run_dir, repo_root)
    if plan_result is not None:
        results[_PLAN_COMPLIANCE_STEP] = plan_result
        icon = _result_icon(_PLAN_COMPLIANCE_STEP, plan_result)
        _log(
            f"  {icon} {_PLAN_COMPLIANCE_STEP} "
            f"({plan_result.duration_seconds:.1f}s, exit={plan_result.exit_code})"
        )
        _write_report(
            report_path=report_path,
            run_id=run_dir.name,
            started_at=started_at,
            finished_at=None,
            results=results,
        )

    for name in _COMMANDS:
        command = commands.get(name)
        if not command:
            _log(f"  · {name} skipped (not defined in commands.json)")
            continue
        _log(f"  → {name} running: {command}")
        result = _run_one(name, command, repo_root)
        results[name] = result
        icon = _result_icon(name, result)
        _log(
            f"  {icon} {name} ({result.duration_seconds:.1f}s, exit={result.exit_code})"
        )
        _write_report(
            report_path=report_path,
            run_id=run_dir.name,
            started_at=started_at,
            finished_at=None,
            results=results,
        )

    _write_report(
        report_path=report_path,
        run_id=run_dir.name,
        started_at=started_at,
        finished_at=_utc_now_iso(),
        results=results,
    )
    return report_path


def _write_report(
    *,
    report_path: Path,
    run_id: str,
    started_at: str,
    finished_at: str | None,
    results: dict[str, CommandResult],
) -> None:
    """Atomically (re)write `qa/report.json` from the current partial
    results. `finished_at=None` means the run is still in progress; we
    record the current time so the file is still self-describing.
    """
    failing = [
        name for name, r in results.items() if _command_is_failure(name, r)
    ]
    failing_tests = _extract_failing_tests(results.get("test"))
    failing_tests += _extract_failing_playwright(results.get("smoke_ui"))
    failure_excerpt = _build_failure_excerpt(results, failing)
    in_progress = finished_at is None

    report = QaReport(
        run_id=run_id,
        started_at=started_at,
        finished_at=finished_at or _utc_now_iso(),
        passed=(not failing) and not in_progress,
        commands=results,
        failing_commands=failing,
        failing_tests=failing_tests,
        failure_excerpt=failure_excerpt,
    )
    payload = report.as_dict()
    if in_progress:
        payload["in_progress"] = True
    tmp = report_path.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
    tmp.replace(report_path)


def _result_icon(name: str, result: CommandResult) -> str:
    if _command_is_failure(name, result):
        return "✗"
    # Lint passes with warnings in stderr; flag that state distinctly.
    if name == "lint" and (result.stderr_tail or "").strip():
        return "⚠"
    return "✓"


def render_failure_summary(report_path: Path, max_chars: int = 4000) -> str:
    """Read `report.json` and format a compact summary suitable for the
    Implementer retry prompt. Keeps the context window lean while still
    pointing at the failures."""
    data = json.loads(report_path.read_text(encoding="utf-8"))
    lines: list[str] = []
    lines.append(f"run_id: {data['run_id']}")
    lines.append(f"passed: {data['passed']}")
    summary = data.get("summary", {})
    failing_cmds = summary.get("failing_commands", [])
    failing_tests = summary.get("failing_tests", [])
    lines.append(f"failing_commands: {failing_cmds or 'none'}")
    if failing_tests:
        lines.append(f"failing_tests ({len(failing_tests)}):")
        for t in failing_tests[:50]:
            lines.append(f"  - {t}")
        if len(failing_tests) > 50:
            lines.append(f"  ... and {len(failing_tests) - 50} more")
    excerpt = summary.get("failure_excerpt", "")
    if excerpt:
        lines.append("failure_excerpt:")
        lines.append(excerpt)
    out = "\n".join(lines)
    if len(out) > max_chars:
        out = out[: max_chars - 16] + "\n... (truncated)"
    return out


# ---- internals ----


def _load_commands(profile_dir: Path) -> dict[str, str]:
    commands_path = profile_dir / "commands.json"
    return json.loads(commands_path.read_text(encoding="utf-8"))


def _utc_now_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _run_one(name: str, command: str, cwd: Path) -> CommandResult:
    """Run a single command, capture bounded stdout+stderr, return result.

    `smoke_ui` can take minutes (Docker build, browser install, Playwright
    traces). Everything else is expected to be fast; if a profile's smoke
    command hangs, that's a failure the Implementer needs to see — we don't
    impose a wall-clock timeout here.
    """
    t0 = time.monotonic()
    try:
        proc = subprocess.run(
            _split(command),
            cwd=str(cwd),
            capture_output=True,
            text=True,
            env=os.environ.copy(),
            check=False,
        )
        stdout = proc.stdout or ""
        stderr = proc.stderr or ""
        exit_code = proc.returncode
    except FileNotFoundError as e:
        stdout = ""
        stderr = f"command not found: {e}"
        exit_code = 127
    duration = time.monotonic() - t0
    return CommandResult(
        name=name,
        command=command,
        exit_code=exit_code,
        duration_seconds=duration,
        stdout_tail=_tail(stdout),
        stderr_tail=_tail(stderr),
    )


def _split(command: str) -> list[str]:
    return shlex.split(command)


def _tail(text: str) -> str:
    if len(text) <= _TAIL_BYTES:
        return text
    return "... (truncated) ...\n" + text[-_TAIL_BYTES:]


def _command_is_failure(name: str, result: CommandResult) -> bool:
    # Lint is non-blocking in v1: warn but don't fail the run. The
    # Acceptance Contract CORRECT-3 requires zero warnings; the Reviewer
    # will escalate lint findings. Keeping lint soft here lets the
    # Implementer loop focus on correctness/compile/test failures first.
    if name == "lint":
        return False
    return result.exit_code != 0


def _extract_failing_tests(test_result: CommandResult | None) -> list[str]:
    """Best-effort parse of XCTest failure lines from test stdout/stderr.

    Pattern: `Test Case '-[AppTests.AuthTests testSignInRejectsBadPassword]' failed`
    We normalize to `AuthTests.SignInRejectsBadPassword`.
    """
    if test_result is None or test_result.exit_code == 0:
        return []
    blob = test_result.stdout_tail + "\n" + test_result.stderr_tail
    # Match XCTest-style failures.
    xctest_re = re.compile(
        r"Test Case '-\[(?:\w+\.)?(\w+) test(\w+)\]' failed"
    )
    seen: list[str] = []
    for suite, name in xctest_re.findall(blob):
        tag = f"{suite}.{name}"
        if tag not in seen:
            seen.append(tag)
    return seen


def _extract_failing_playwright(smoke_result: CommandResult | None) -> list[str]:
    """Parse failing spec titles from Playwright's `list` reporter output.

    The list reporter marks failed tests with `✘` or the ascii fallback `×`,
    followed by spec path and title. Example:
        ✘  1 auth.spec.ts:30:3 › sign-in with wrong password (1.2s)
    We normalize to `auth.spec.ts:sign-in with wrong password`.
    """
    if smoke_result is None or smoke_result.exit_code == 0:
        return []
    blob = smoke_result.stdout_tail + "\n" + smoke_result.stderr_tail
    pw_re = re.compile(
        r"(?:✘|×)\s+\d*\s*([\w./-]+\.spec\.[tj]s):\d+:\d+\s+›\s+(.+?)(?:\s+\(\d[\d.]*\w+\))?$",
        re.MULTILINE,
    )
    seen: list[str] = []
    for spec, title in pw_re.findall(blob):
        tag = f"{spec}:{title.strip()}"
        if tag not in seen:
            seen.append(tag)
    return seen


# Matches a "## 3. File Tree" heading followed by a fenced code block.
# Captures the block body (between the fences).
_FILE_TREE_RE = re.compile(
    r"^##\s+3\.\s+File Tree\s*$\n+```[^\n]*\n(.*?)^```\s*$",
    re.MULTILINE | re.DOTALL,
)

# Matches one entry within the File Tree block:
#   + path/to/file  → reason text
# Prefix is one of +/~/-; path is the first whitespace-delimited token; the
# rest (after → or ->) is the rationale and is not needed here.
_FILE_TREE_ENTRY_RE = re.compile(
    r"^\s*([+~\-])\s+(\S+)\s*(?:→|->)\s*",
    re.MULTILINE,
)


def _run_plan_compliance_check(
    run_dir: Path, repo_root: Path
) -> CommandResult | None:
    """Validate that the Implementer's working tree matches plan §3 File Tree.

    Returns None if there's nothing to check (no plan_for_downstream.md, or
    no parseable File Tree block). Otherwise returns a CommandResult with
    exit_code=0 (compliant) or 1 (one or more deviations).

    The check is strictly structural — does each `+`/`~`-listed path exist,
    and is each `-`-listed path absent? It does not inspect file contents;
    the profile's typecheck/test commands cover that.
    """
    plan_path = run_dir / "plan_for_downstream.md"
    if not plan_path.is_file():
        return None

    t0 = time.monotonic()
    try:
        plan_md = plan_path.read_text(encoding="utf-8")
    except OSError as e:
        return CommandResult(
            name=_PLAN_COMPLIANCE_STEP,
            command="plan_compliance (internal)",
            exit_code=1,
            duration_seconds=time.monotonic() - t0,
            stdout_tail="",
            stderr_tail=f"could not read {plan_path}: {e}",
        )

    tree_match = _FILE_TREE_RE.search(plan_md)
    if tree_match is None:
        return None

    entries = _FILE_TREE_ENTRY_RE.findall(tree_match.group(1))
    if not entries:
        return None

    violations: list[str] = []
    seen_paths: set[str] = set()
    for prefix, raw_path in entries:
        # Normalize: strip trailing punctuation an LLM might add (e.g. commas).
        path = raw_path.rstrip(",.;:")
        if path in seen_paths:
            # Deduplicate — a path listed twice in the block is unusual but
            # not a violation on its own.
            continue
        seen_paths.add(path)
        fs_path = repo_root / path
        if prefix in ("+", "~"):
            if not fs_path.exists():
                kind = "new" if prefix == "+" else "modified"
                violations.append(f"{prefix} {path} ({kind}): MISSING from working tree")
        elif prefix == "-":
            if fs_path.exists():
                violations.append(f"- {path} (deleted): STILL PRESENT in working tree")

    duration = time.monotonic() - t0
    checked_count = len(seen_paths)
    if violations:
        body = (
            f"plan §3 File Tree: {len(violations)} violation(s) "
            f"across {checked_count} entries\n\n"
            + "\n".join(f"  {v}" for v in violations)
            + "\n\nThe Implementer must produce every `+` and `~` entry "
            "and remove every `-` entry exactly as listed in the plan. "
            "Any deviation requires a logged entry in "
            "`{run_dir}/implementer_deviations.md`."
        )
        return CommandResult(
            name=_PLAN_COMPLIANCE_STEP,
            command="plan_compliance (internal)",
            exit_code=1,
            duration_seconds=duration,
            stdout_tail=body,
            stderr_tail="",
        )

    return CommandResult(
        name=_PLAN_COMPLIANCE_STEP,
        command="plan_compliance (internal)",
        exit_code=0,
        duration_seconds=duration,
        stdout_tail=f"plan §3 File Tree: {checked_count} entries, all satisfied",
        stderr_tail="",
    )


def _build_failure_excerpt(
    results: dict[str, CommandResult], failing: list[str]
) -> str:
    if not failing:
        return ""
    parts: list[str] = []
    for name in failing:
        r = results[name]
        parts.append(f"# {name} (exit {r.exit_code})")
        # Prefer stderr for compilers; stdout for test runners.
        blob = (r.stderr_tail or "").strip() or (r.stdout_tail or "").strip()
        parts.append(blob[-4000:] if len(blob) > 4000 else blob)
    return "\n\n".join(parts)
