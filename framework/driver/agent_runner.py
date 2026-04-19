"""
Agent runner — thin adapter around the Claude CLI.

Every agent phase (analyst, architect, implementer, reviewer) is a call
to `claude -p <user_prompt> --append-system-prompt <system_prompt>` in
the repo root, with the phase-appropriate tool allowlist. The agent
reads the inputs specified in its prompt, writes the output artifact to
the path specified in its prompt, and exits.

Why the CLI and not the Python SDK directly:

- It's stable, installable, and already in every Claude Code user's path.
- Tools (Read, Write, Edit, Glob, Grep, Bash) are identical to the
  first-party environment the prompts were written against.
- Swapping to the SDK later only touches this module; the orchestrator
  and prompts are untouched.

Session transcripts are written to `<run_dir>/<phase>_session.txt` so
the driver (and the Reviewer) can cite what happened if needed.

The CLI is invoked with `--output-format stream-json
--include-partial-messages --verbose` so events arrive line-by-line as
the model produces them. We stream each event to the transcript file
immediately, so an operator can `tail -f <phase>_session.txt` to watch
a long phase in real time instead of waiting for `subprocess.run` to
buffer everything until exit.

Two timeouts guard the call:

- Wall-clock (`timeout_seconds`): hard ceiling on total phase duration.
- Activity (`activity_timeout_seconds`, default 300s): kill if no output
  lands on stdout for this long. Catches genuine stalls (LLM hung, tool
  loop, network stall) that the wall-clock ceiling would only surface
  10-30 minutes late.

On timeout, we kill the entire process group (`start_new_session=True`
+ `os.killpg`), not just the direct child — the Claude CLI spawns tool
subprocesses and grandchildren would otherwise leak.
"""

from __future__ import annotations

import json
import os
import shlex
import signal
import subprocess
import threading
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Sequence

# Default model for agent phases. Override with FRAMEWORK_AGENT_MODEL.
DEFAULT_MODEL = "claude-opus-4-7"

# Default activity timeout in seconds. Override with
# FRAMEWORK_ACTIVITY_TIMEOUT_SECONDS. 300s (5 min) is generous enough
# for a slow LLM turn but tight enough to catch real stalls — an
# Implementer phase that stops emitting events for 5 minutes is stuck,
# not working.
_DEFAULT_ACTIVITY_TIMEOUT = 300

# Per-phase tool allowlists. Kept broad because Claude Code prompts were
# written assuming these tools exist; narrowing would force prompts to
# be rewritten. The Reviewer doesn't need write tools but we leave them
# since it still writes review.md.
_DEFAULT_TOOLS = [
    "Read",
    "Write",
    "Edit",
    "Glob",
    "Grep",
    "Bash",
]


@dataclass
class AgentResult:
    phase: str
    exit_code: int
    duration_seconds: float
    transcript_path: Path
    stdout_tail: str
    # Usage stats pulled from the CLI's final `result` stream event. All
    # zero when the event is absent (older CLI, timeout-killed phase, etc.)
    # so callers can sum unconditionally without None-guards.
    cost_usd: float = 0.0
    input_tokens: int = 0
    output_tokens: int = 0
    cache_read_tokens: int = 0
    cache_creation_tokens: int = 0
    num_turns: int = 0
    model_usage: dict[str, dict[str, float | int]] = field(default_factory=dict)


def run_agent(
    *,
    phase: str,
    system_prompt: str,
    user_prompt: str,
    cwd: Path,
    run_dir: Path,
    allowed_tools: Sequence[str] = tuple(_DEFAULT_TOOLS),
    model: str | None = None,
    max_turns: int = 200,
    timeout_seconds: int | None = None,
    activity_timeout_seconds: int | None = None,
) -> AgentResult:
    """Invoke `claude -p` with the given prompts. Blocking.

    Raises `RuntimeError` if the CLI exits non-zero, or if the phase
    exceeds `timeout_seconds` (wall-clock) or stalls for
    `activity_timeout_seconds` without emitting any output. The
    orchestrator translates that into a phase-level failure. Either
    timeout kills the full process group so tool subprocesses can't
    keep spinning after we've stopped waiting.
    """
    run_dir.mkdir(parents=True, exist_ok=True)
    transcript_path = run_dir / f"{phase}_session.txt"

    # Write prompts to temp files so argv doesn't balloon.
    system_path = run_dir / f"{phase}_system_prompt.md"
    user_path = run_dir / f"{phase}_user_prompt.md"
    system_path.write_text(system_prompt, encoding="utf-8")
    user_path.write_text(user_prompt, encoding="utf-8")

    model = model or os.environ.get("FRAMEWORK_AGENT_MODEL", DEFAULT_MODEL)

    if activity_timeout_seconds is None:
        activity_timeout_seconds = int(
            os.environ.get("FRAMEWORK_ACTIVITY_TIMEOUT_SECONDS", _DEFAULT_ACTIVITY_TIMEOUT)
        )

    argv = [
        _claude_bin(),
        "-p",
        user_prompt,
        "--append-system-prompt",
        system_prompt,
        "--model",
        model,
        "--allowedTools",
        ",".join(allowed_tools),
        # Stream events as they're produced so we can tail the transcript
        # in real time and detect stalls with an activity timeout.
        "--output-format",
        "stream-json",
        "--include-partial-messages",
        "--verbose",
    ]

    t0 = time.monotonic()
    transcript = transcript_path.open("w", encoding="utf-8")
    try:
        transcript.write(f"# phase: {phase}\n")
        transcript.write(f"# model: {model}\n")
        transcript.write(f"# cwd: {cwd}\n")
        transcript.write(
            f"# command: {' '.join(shlex.quote(a) for a in argv[:2])} <user_prompt> ...\n"
        )
        transcript.write(f"# allowed_tools: {','.join(allowed_tools)}\n")
        transcript.write(
            f"# started_at: {time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())}\n"
        )
        transcript.write(f"# wall_clock_timeout: {timeout_seconds}\n")
        transcript.write(f"# activity_timeout: {activity_timeout_seconds}\n")
        transcript.write("# --- events (stream-json, one per line) ---\n")
        transcript.flush()

        # start_new_session=True puts claude in its own process group so we
        # can killpg the whole tree (claude + any tool children it spawns)
        # on timeout. Without this, proc.kill() only reaps the direct
        # child and grandchildren leak.
        proc = subprocess.Popen(
            argv,
            cwd=str(cwd),
            env=os.environ.copy(),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            bufsize=1,
            start_new_session=True,
        )

        # Shared state between reader thread and watchdog. Python's GIL
        # makes single-slot list reads/writes safe without a lock for
        # this access pattern.
        last_activity = [time.monotonic()]
        reassembled_parts: list[str] = []
        # Last parsed `result` event (usage/cost summary). Stored as a
        # single-slot list so the reader thread can mutate it without
        # a lock — the watchdog and post-exit path only read after join.
        result_event: list[dict | None] = [None]
        reader_error: list[BaseException | None] = [None]

        def reader() -> None:
            try:
                assert proc.stdout is not None
                for line in proc.stdout:
                    last_activity[0] = time.monotonic()
                    transcript.write(line)
                    transcript.flush()
                    _extract_assistant_text(line, reassembled_parts)
                    _capture_result_event(line, result_event)
            except BaseException as exc:  # pragma: no cover — defensive
                reader_error[0] = exc

        t_reader = threading.Thread(target=reader, daemon=True)
        t_reader.start()

        kill_reason: tuple[str, float] | None = None
        while True:
            rc = proc.poll()
            if rc is not None:
                break
            now = time.monotonic()
            if timeout_seconds is not None and now - t0 > timeout_seconds:
                kill_reason = ("wall-clock", now - t0)
                break
            if now - last_activity[0] > activity_timeout_seconds:
                kill_reason = ("activity", now - last_activity[0])
                break
            time.sleep(0.5)

        if kill_reason is not None:
            reason, elapsed = kill_reason
            _kill_process_group(proc)
            # Give the reader a brief window to flush its remaining line.
            t_reader.join(timeout=2)
            duration = time.monotonic() - t0
            transcript.write(
                f"\n# TIMEOUT ({reason}) after {elapsed:.1f}s "
                f"(total elapsed {duration:.1f}s)\n"
            )
            if reason == "wall-clock":
                raise RuntimeError(
                    f"{phase} phase timed out after {timeout_seconds}s "
                    f"(elapsed {duration:.1f}s). See {transcript_path}."
                )
            raise RuntimeError(
                f"{phase} phase stalled — no output for {activity_timeout_seconds}s "
                f"(total elapsed {duration:.1f}s). See {transcript_path}."
            )

        # Process exited on its own. Wait for the reader to drain the pipe.
        t_reader.join(timeout=5)
        exit_code = proc.returncode
        duration = time.monotonic() - t0

        reassembled_text = "".join(reassembled_parts)
        transcript.write("\n# --- reassembled assistant text ---\n")
        transcript.write(reassembled_text)
        transcript.write(f"\n# exit_code: {exit_code}\n")
        transcript.write(f"# duration: {duration:.1f}s\n")
    finally:
        transcript.close()

    if exit_code != 0:
        raise RuntimeError(
            f"{phase} phase failed: claude exit {exit_code}. "
            f"See {transcript_path} for details."
        )

    usage = _summarize_usage(result_event[0])
    return AgentResult(
        phase=phase,
        exit_code=exit_code,
        duration_seconds=duration,
        transcript_path=transcript_path,
        stdout_tail=reassembled_text[-4000:],
        cost_usd=usage["cost_usd"],
        input_tokens=usage["input_tokens"],
        output_tokens=usage["output_tokens"],
        cache_read_tokens=usage["cache_read_tokens"],
        cache_creation_tokens=usage["cache_creation_tokens"],
        num_turns=usage["num_turns"],
        model_usage=usage["model_usage"],
    )


def _extract_assistant_text(line: str, out: list[str]) -> None:
    """Pull assistant text out of a stream-json `content_block_delta`.

    The stream-json format wraps each token chunk in
    `{"type":"stream_event","event":{"type":"content_block_delta",
    "delta":{"type":"text_delta","text":"..."}}}`. We stash each chunk
    so the transcript can show the reassembled prose after the event
    log — handy for the Reviewer / post-mortem without forcing a reader
    to parse JSON by hand.

    Silently ignores non-JSON lines (the CLI occasionally prints
    stdin-warning banners) and events we don't care about.
    """
    try:
        event = json.loads(line)
    except (json.JSONDecodeError, ValueError):
        return
    if event.get("type") != "stream_event":
        return
    inner = event.get("event") or {}
    if inner.get("type") != "content_block_delta":
        return
    delta = inner.get("delta") or {}
    if delta.get("type") != "text_delta":
        return
    text = delta.get("text")
    if isinstance(text, str) and text:
        out.append(text)


def _capture_result_event(line: str, slot: list[dict | None]) -> None:
    """If `line` is the stream-json `result` event, parse and stash it.

    The CLI emits exactly one `result` event per invocation, immediately
    before exit. It contains `total_cost_usd`, `num_turns`, `duration_ms`,
    `usage` (aggregate token counters), and `modelUsage` (per-model
    breakdown with costUSD). We pick it out by prefix match to avoid
    json-parsing every line of the stream.
    """
    if not line.startswith('{"type":"result"'):
        return
    try:
        event = json.loads(line)
    except (json.JSONDecodeError, ValueError):
        return
    if event.get("type") == "result":
        slot[0] = event


def _summarize_usage(event: dict | None) -> dict:
    """Flatten the CLI's `result` event into the fields `AgentResult` carries.

    Missing event (timeout, killed phase, older CLI) ⇒ all zeros so
    aggregation code can sum unconditionally.
    """
    blank = {
        "cost_usd": 0.0,
        "input_tokens": 0,
        "output_tokens": 0,
        "cache_read_tokens": 0,
        "cache_creation_tokens": 0,
        "num_turns": 0,
        "model_usage": {},
    }
    if not event:
        return blank
    usage = event.get("usage") or {}
    model_usage_raw = event.get("modelUsage") or {}
    model_usage: dict[str, dict[str, float | int]] = {}
    for model, stats in model_usage_raw.items():
        if not isinstance(stats, dict):
            continue
        model_usage[model] = {
            "cost_usd": float(stats.get("costUSD", 0) or 0),
            "input_tokens": int(stats.get("inputTokens", 0) or 0),
            "output_tokens": int(stats.get("outputTokens", 0) or 0),
            "cache_read_tokens": int(stats.get("cacheReadInputTokens", 0) or 0),
            "cache_creation_tokens": int(
                stats.get("cacheCreationInputTokens", 0) or 0
            ),
        }
    return {
        "cost_usd": float(event.get("total_cost_usd", 0) or 0),
        "input_tokens": int(usage.get("input_tokens", 0) or 0),
        "output_tokens": int(usage.get("output_tokens", 0) or 0),
        "cache_read_tokens": int(usage.get("cache_read_input_tokens", 0) or 0),
        "cache_creation_tokens": int(
            usage.get("cache_creation_input_tokens", 0) or 0
        ),
        "num_turns": int(event.get("num_turns", 0) or 0),
        "model_usage": model_usage,
    }


def _kill_process_group(proc: subprocess.Popen) -> None:
    """SIGTERM the whole session group, then SIGKILL if it doesn't exit."""
    try:
        pgid = os.getpgid(proc.pid)
    except ProcessLookupError:
        return
    try:
        os.killpg(pgid, signal.SIGTERM)
    except (ProcessLookupError, PermissionError):
        return
    # Short grace period for a clean shutdown before we escalate.
    for _ in range(10):
        if proc.poll() is not None:
            return
        time.sleep(0.2)
    try:
        os.killpg(pgid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass


def _claude_bin() -> str:
    """Resolve the claude CLI path. Override with FRAMEWORK_CLAUDE_BIN."""
    return os.environ.get("FRAMEWORK_CLAUDE_BIN", "claude")
