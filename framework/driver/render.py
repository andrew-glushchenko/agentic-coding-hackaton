"""
Zero-dependency template renderer for agent user prompts.

Supports a deliberately small Mustache-ish subset:

- `{{var_name}}` — substitute with `str(context[var_name])`; missing
  keys render as empty string.
- `{{#if cond}}...{{/if}}` — include the body only if
  `bool(context[cond])` is True. Surrounding newlines around the tags
  are collapsed so the output doesn't grow blank lines.

Nesting is NOT supported. Every template in `framework/agents/*` is
flat by design; if nesting ever becomes necessary, upgrade the parser
rather than inventing a workaround in the templates.

The renderer tolerates missing keys (they render as `""`) and missing
conditions (they render as `False`). Callers supply whatever context
they have; the prompt shapes itself.
"""

from __future__ import annotations

import re
from pathlib import Path
from typing import Any, Mapping

_IF_BLOCK_RE = re.compile(
    r"\{\{#if\s+(?P<cond>\w+)\s*\}\}\n?(?P<body>.*?)\n?\{\{/if\}\}\n?",
    flags=re.DOTALL,
)
_VAR_RE = re.compile(r"\{\{\s*(\w+)\s*\}\}")


def render(template: str, context: Mapping[str, Any]) -> str:
    """Render `template` against `context`. See module docstring."""
    result = _expand_ifs(template, context)
    result = _substitute_vars(result, context)
    return result


def render_file(path: Path, context: Mapping[str, Any]) -> str:
    return render(path.read_text(encoding="utf-8"), context)


# ---- internals ----


def _expand_ifs(text: str, context: Mapping[str, Any]) -> str:
    # Repeatedly replace the first (leftmost) if-block until none remain.
    # Non-greedy body match, so nested ifs are NOT supported — the inner
    # `{{/if}}` would close the outer block.
    while True:
        m = _IF_BLOCK_RE.search(text)
        if not m:
            return text
        cond = m.group("cond")
        body = m.group("body")
        truthy = bool(context.get(cond))
        replacement = (body + "\n") if truthy and body else ""
        text = text[: m.start()] + replacement + text[m.end() :]


def _substitute_vars(text: str, context: Mapping[str, Any]) -> str:
    def sub(match: re.Match[str]) -> str:
        key = match.group(1)
        value = context.get(key, "")
        return "" if value is None else str(value)

    return _VAR_RE.sub(sub, text)
