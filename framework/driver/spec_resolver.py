"""Concatenate an extension-mode delta spec with its base spec.

An extension-mode spec (written by the Analyst when `--extend-with` is
used) is a short file whose first section is an `## Extends` header
pointing at a base run + sha256 hash, followed by `---` and the new
FRs/ACs/USs/EPs only.

Resolution produces the full text by reading the base spec referenced
in the header, verifying its hash matches, refusing to chain (v1 — see
`docs/framework-extend-mode.md` §11 D3), and returning
`<base_text>\n\n---\n\n<delta_body>`.

The resolver is intentionally strict: hash mismatch, missing base,
malformed header, or a chain all raise `SpecResolutionError`. Callers
decide whether to catch or let the pipeline fail loudly. Stdlib-only to
match `framework/requirements.txt`.
"""

from __future__ import annotations

import hashlib
import re
from dataclasses import dataclass
from pathlib import Path


class SpecResolutionError(RuntimeError):
    """Raised when a spec.md with `## Extends:` cannot be resolved."""


# Matches the first section starting with `## Extends` and captures the
# body up to the first `---` separator. The `\A` anchor requires it to
# be the very start of the file (after optional leading whitespace).
_EXTENDS_HEADER_RE = re.compile(
    r"\A\s*##\s+Extends\s*\n(?P<block>.*?)\n---\s*\n",
    re.DOTALL | re.IGNORECASE,
)

_BASE_RUN_RE = re.compile(
    r"^-\s*Base run:\s*[`\"']?(?P<val>.+?)[`\"']?\s*$",
    re.MULTILINE | re.IGNORECASE,
)

_BASE_HASH_RE = re.compile(
    r"^-\s*Base spec hash:\s*sha256:(?P<val>[0-9a-f]{64})\s*$",
    re.MULTILINE | re.IGNORECASE,
)

# ID extractors for `base_ids`. Cross-references bump the max too —
# safer to skip an ID than collide (see test_cross_references_still_count).
_ID_PATTERNS = {
    "fr": re.compile(r"\bFR-(\d+)\b"),
    "ac": re.compile(r"\bAC-(\d+)\b"),
    "us": re.compile(r"\bUS-(\d+)\b"),
    "ep": re.compile(r"\bEP-(\d+)\b"),
}

# ID extractors for `base_plan_ids` — disjoint set from spec IDs.
_PLAN_ID_PATTERNS = {
    "task": re.compile(r"\bTASK-(\d+)\b"),
    "mig": re.compile(r"\bMIG-(\d+)\b"),
    "dep": re.compile(r"\bDEP-(\d+)\b"),
    "env": re.compile(r"\bENV-(\d+)\b"),
    "risk": re.compile(r"\bRISK-(\d+)\b"),
}


@dataclass(frozen=True)
class ExtendsHeader:
    base_run: str
    base_hash: str
    body_start_offset: int


def _sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _parse_header(text: str) -> ExtendsHeader | None:
    """Return ExtendsHeader if text starts with `## Extends` ... `---`,
    else None for a plain (non-extension) spec."""
    match = _EXTENDS_HEADER_RE.match(text)
    if not match:
        return None
    block = match.group("block")
    run_m = _BASE_RUN_RE.search(block)
    hash_m = _BASE_HASH_RE.search(block)
    if run_m is None:
        raise SpecResolutionError(
            "`## Extends:` header present but missing `Base run:` line"
        )
    if hash_m is None:
        raise SpecResolutionError(
            "`## Extends:` header present but missing "
            "`Base spec hash: sha256:...` line"
        )
    return ExtendsHeader(
        base_run=run_m.group("val").strip(),
        base_hash=hash_m.group("val").lower(),
        body_start_offset=match.end(),
    )


def _resolve_base_path(spec_path: Path, base_run: str) -> Path:
    """Resolve the `Base run:` value into a concrete spec.md Path.

    Accepts:
    - absolute path to a spec.md or run dir
    - relative path — resolved against the extension's sibling
      directory (`<spec_path>.parent.parent`), which is the `runs/`
      directory that holds both the extension run and its base run.
    """
    candidate = Path(base_run).expanduser()
    if not candidate.is_absolute():
        candidate = (spec_path.parent.parent / base_run).resolve()
    if candidate.is_dir():
        candidate = candidate / "spec.md"
    return candidate


def resolve(spec_path: Path) -> str:
    """Return the fully resolved spec text.

    - If `spec_path` has no `## Extends:` header, returns its content verbatim.
    - Otherwise reads the referenced base spec, verifies its sha256
      matches the header's hash, refuses chain extensions (base must
      not itself be an extension), and returns base + `\n\n---\n\n` + delta.

    Raises `SpecResolutionError` on any inconsistency.
    """
    if not spec_path.exists():
        raise SpecResolutionError(f"spec not found: {spec_path}")
    text = spec_path.read_text(encoding="utf-8")
    header = _parse_header(text)
    if header is None:
        return text
    base_path = _resolve_base_path(spec_path, header.base_run)
    if not base_path.exists():
        raise SpecResolutionError(
            f"base spec not found: {base_path} "
            f"(referenced by {spec_path} via Base run: {header.base_run})"
        )
    base_bytes = base_path.read_bytes()
    actual_hash = _sha256_bytes(base_bytes)
    if actual_hash != header.base_hash:
        raise SpecResolutionError(
            f"base spec hash mismatch for {base_path}: header expected "
            f"sha256:{header.base_hash}, actual sha256:{actual_hash}. "
            "The base spec has been modified since the extension was "
            "scoped. Revert the base edit or rerun from a fresh base."
        )
    base_text = base_bytes.decode("utf-8")
    if _parse_header(base_text) is not None:
        raise SpecResolutionError(
            f"base spec {base_path} is itself an extension (`## Extends:` "
            "header present). v1 supports only single-hop extensions. "
            "Flatten the chain by copying the resolved spec into a fresh FR."
        )
    delta_body = text[header.body_start_offset:].lstrip("\n")
    return f"{base_text.rstrip()}\n\n---\n\n{delta_body}"


def base_ids(spec_path: Path) -> dict[str, int]:
    """Return the highest FR / AC / US / EP IDs found in the spec text.

    Missing file, unreadable file, or zero matches returns 0 for each
    category. Does NOT resolve `## Extends:` — the caller decides
    whether to pass a raw or resolved spec.
    """
    zeros = {"fr": 0, "ac": 0, "us": 0, "ep": 0}
    if not spec_path.exists():
        return zeros
    try:
        text = spec_path.read_text(encoding="utf-8")
    except OSError:
        return zeros
    result: dict[str, int] = {}
    for kind, pattern in _ID_PATTERNS.items():
        hits = pattern.findall(text)
        result[kind] = max((int(n) for n in hits), default=0)
    return result


def base_plan_ids(plan_path: Path) -> dict[str, int]:
    """Return the highest TASK / MIG / DEP / ENV / RISK IDs in the plan text.

    Same contract as `base_ids` but for plan-specific ID families.
    Missing/unreadable file returns zeros for every category.
    """
    zeros = {k: 0 for k in _PLAN_ID_PATTERNS}
    if not plan_path.exists():
        return zeros
    try:
        text = plan_path.read_text(encoding="utf-8")
    except OSError:
        return zeros
    result: dict[str, int] = {}
    for kind, pattern in _PLAN_ID_PATTERNS.items():
        hits = pattern.findall(text)
        result[kind] = max((int(n) for n in hits), default=0)
    return result


def compute_spec_hash(spec_path: Path) -> str:
    """sha256 hex of the file's bytes. Orchestrator uses this when
    writing an extension's `## Extends:` header."""
    return _sha256_bytes(spec_path.read_bytes())
