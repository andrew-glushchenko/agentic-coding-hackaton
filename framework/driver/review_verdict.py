"""Parse the Reviewer's §3 verdict and blockers from a review.md.

Separate module so the orchestrator's verdict enforcement path
(feature-gated by `FRAMEWORK_ENFORCE_REVIEWER`) stays independently
unit-testable.

The parser is intentionally fail-open: any unrecognized shape returns
`"UNKNOWN"`, which the orchestrator treats as "no retry" — preserving
today's diagnostic-only Reviewer behavior when the verdict line drifts
from the schema.
"""

from __future__ import annotations

import re
from pathlib import Path

# Matches lines like:
#   - **Overall:** FAIL
#   - Overall: PASS
#   **Overall:** CONDITIONAL
# Rejects the schema placeholder (`PASS / CONDITIONAL / FAIL`) via the
# negative lookahead for ` /`.
_VERDICT_RE = re.compile(
    r"^\s*[-*]?\s*\*{0,2}Overall[:\*]*\s*(PASS|CONDITIONAL|FAIL)\b(?!\s*/)",
    re.MULTILINE | re.IGNORECASE,
)

# Matches the "Blocking issues" subsection header anywhere in §3.
_BLOCKING_HEADER_RE = re.compile(
    r"^###\s+Blocking issues\b.*$",
    re.MULTILINE | re.IGNORECASE,
)
_NEXT_HEADER_RE = re.compile(r"^#{2,3}\s+", re.MULTILINE)


def parse_verdict(review_path: Path) -> str:
    """Return `PASS`, `CONDITIONAL`, `FAIL`, or `UNKNOWN`.

    Fails open: missing file or no matching verdict line returns
    `UNKNOWN`. Callers MUST treat `UNKNOWN` as "don't retry" to
    preserve today's behavior on schema drift.
    """
    if not review_path.exists():
        return "UNKNOWN"
    try:
        text = review_path.read_text(encoding="utf-8")
    except OSError:
        return "UNKNOWN"
    match = _VERDICT_RE.search(text)
    if not match:
        return "UNKNOWN"
    return match.group(1).upper()


def extract_blockers(review_path: Path, max_chars: int = 4000) -> str:
    """Extract the `### Blocking issues` subsection from review.md.

    If the header is missing, return a truncated head of the file so
    the Implementer at least sees *something* actionable. Mirrors the
    shape of `_review_retry_inputs` in `orchestrator.py` so the same
    Implementer user-prompt path (`review_blockers_summary`) handles
    both `--close-blockers` and verdict-triggered retries.
    """
    try:
        text = review_path.read_text(encoding="utf-8")
    except OSError:
        return ""
    start_match = _BLOCKING_HEADER_RE.search(text)
    if not start_match:
        return text[:max_chars]
    tail = text[start_match.end():]
    next_match = _NEXT_HEADER_RE.search(tail)
    section = tail[: next_match.start()] if next_match else tail
    return section.strip()
