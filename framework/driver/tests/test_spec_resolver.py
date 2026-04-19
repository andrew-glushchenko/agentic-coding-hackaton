"""Fixture-driven tests for the extension-mode spec resolver.

Stdlib-only to match `framework/requirements.txt`. Run with:
  python3 framework/driver/tests/test_spec_resolver.py
or:
  python3 -m unittest framework.driver.tests.test_spec_resolver

These tests lock down the structural invariants of `spec_resolver.py`:
- A plain spec (no `## Extends:`) round-trips verbatim.
- An extension concatenates base + delta in base-first order.
- Any hash / missing-file / malformed / chain condition raises.
- `base_ids` tolerates empty / missing input and extracts maxes including
  cross-references (safer to skip an ID than collide).
"""

from __future__ import annotations

import hashlib
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from spec_resolver import (  # noqa: E402
    SpecResolutionError,
    base_ids,
    compute_spec_hash,
    resolve,
)


def _sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _make_header(base_run: str, base_hash: str) -> str:
    return (
        "## Extends\n\n"
        f"- Base run: `{base_run}`\n"
        f"- Base spec hash: sha256:{base_hash}\n"
        "- Mode: additive-only\n\n"
        "---\n\n"
    )


class ResolveTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        self.runs = self.root / "runs"
        (self.runs / "base").mkdir(parents=True)
        (self.runs / "ext").mkdir(parents=True)

    def tearDown(self):
        self._tmp.cleanup()

    def _write_base(self, body: str) -> Path:
        p = self.runs / "base" / "spec.md"
        p.write_text(body, encoding="utf-8")
        return p

    def _write_ext(self, body: str) -> Path:
        p = self.runs / "ext" / "spec.md"
        p.write_text(body, encoding="utf-8")
        return p

    def test_resolve_plain_spec_returns_verbatim(self):
        body = "## 1. Context\n\n- FR-1: register an account.\n"
        p = self._write_base(body)
        self.assertEqual(resolve(p), body)

    def test_resolve_concatenates_base_then_delta(self):
        base_body = "## FRs\n\n- FR-1: register.\n- FR-2: sign in.\n"
        base_p = self._write_base(base_body)
        delta_body = "## New FRs\n\n- FR-3: paid rooms.\n"
        ext_p = self._write_ext(
            _make_header("base", _sha256(base_body.encode())) + delta_body
        )
        resolved = resolve(ext_p)
        self.assertIn("FR-1: register", resolved)
        self.assertIn("FR-2: sign in", resolved)
        self.assertIn("FR-3: paid rooms", resolved)
        # Base MUST come before delta.
        self.assertLess(resolved.index("FR-1"), resolved.index("FR-3"))
        # The `## Extends` header itself MUST NOT leak into the resolved
        # output — agents should see a clean merged spec.
        self.assertNotIn("## Extends", resolved)
        # Use base_p to silence the unused-var linter; resolution is
        # path-driven not object-driven.
        self.assertTrue(base_p.exists())

    def test_resolve_hash_mismatch_raises(self):
        self._write_base("## Original\n\n- FR-1: foo.\n")
        wrong_hash = "0" * 64
        ext_p = self._write_ext(
            _make_header("base", wrong_hash) + "- FR-2: new.\n"
        )
        with self.assertRaises(SpecResolutionError) as cm:
            resolve(ext_p)
        self.assertIn("hash mismatch", str(cm.exception))

    def test_resolve_missing_base_raises(self):
        ext_p = self._write_ext(
            _make_header("does-not-exist", "0" * 64) + "- FR-2.\n"
        )
        with self.assertRaises(SpecResolutionError) as cm:
            resolve(ext_p)
        self.assertIn("base spec not found", str(cm.exception))

    def test_resolve_chain_extension_raises(self):
        """v1 (§11 D3): a base that is itself an extension must raise."""
        # Layer 1: plain base.
        (self.runs / "layer1").mkdir()
        layer1_body = "- FR-1: original\n"
        (self.runs / "layer1" / "spec.md").write_text(
            layer1_body, encoding="utf-8"
        )
        layer1_hash = _sha256(layer1_body.encode())
        # Layer 2: an extension of layer 1 — has `## Extends:`.
        layer2_body = _make_header("layer1", layer1_hash) + "- FR-2: layer2\n"
        self._write_base(layer2_body)  # at runs/base/spec.md
        layer2_hash = _sha256(layer2_body.encode())
        # Layer 3: tries to extend layer 2. Must raise.
        layer3_p = self._write_ext(
            _make_header("base", layer2_hash) + "- FR-3: layer3\n"
        )
        with self.assertRaises(SpecResolutionError) as cm:
            resolve(layer3_p)
        self.assertIn("itself an extension", str(cm.exception))

    def test_resolve_malformed_header_missing_hash(self):
        ext_p = self._write_ext(
            "## Extends\n\n- Base run: `base`\n\n---\n\n- FR-2: new.\n"
        )
        with self.assertRaises(SpecResolutionError) as cm:
            resolve(ext_p)
        self.assertIn("Base spec hash", str(cm.exception))

    def test_resolve_malformed_header_missing_base_run(self):
        ext_p = self._write_ext(
            "## Extends\n\n- Base spec hash: sha256:" + ("a" * 64)
            + "\n\n---\n\n- FR-2: new.\n"
        )
        with self.assertRaises(SpecResolutionError) as cm:
            resolve(ext_p)
        self.assertIn("Base run", str(cm.exception))

    def test_resolve_missing_file_raises(self):
        with self.assertRaises(SpecResolutionError) as cm:
            resolve(self.runs / "ext" / "does-not-exist.md")
        self.assertIn("spec not found", str(cm.exception))

    def test_resolve_accepts_absolute_base_run_path(self):
        base_body = "- FR-1.\n"
        base_p = self._write_base(base_body)
        ext_p = self._write_ext(
            _make_header(str(base_p), _sha256(base_body.encode()))
            + "- FR-2.\n"
        )
        resolved = resolve(ext_p)
        self.assertIn("FR-1", resolved)
        self.assertIn("FR-2", resolved)


class BaseIdsTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)

    def tearDown(self):
        self._tmp.cleanup()

    def _write(self, body: str) -> Path:
        p = self.root / "spec.md"
        p.write_text(body, encoding="utf-8")
        return p

    def test_extracts_maxes(self):
        body = (
            "## FRs\n- FR-1: foo\n- FR-5: bar\n- FR-2: baz\n"
            "## ACs\n- AC-1\n- AC-75\n- AC-12\n"
            "## USs\n- US-29 last\n"
            "## EPs\n- EP-42 something\n"
        )
        p = self._write(body)
        self.assertEqual(base_ids(p), {"fr": 5, "ac": 75, "us": 29, "ep": 42})

    def test_cross_references_still_count(self):
        """Cross-refs like `see FR-99` bump the max even if not defined.
        Safer to skip an ID than collide."""
        body = "- FR-1: the only defined one. (see FR-99 for context)\n"
        p = self._write(body)
        self.assertEqual(base_ids(p)["fr"], 99)

    def test_empty_spec_returns_zeros(self):
        p = self._write("# Empty\n")
        self.assertEqual(base_ids(p), {"fr": 0, "ac": 0, "us": 0, "ep": 0})

    def test_missing_file_returns_zeros(self):
        self.assertEqual(
            base_ids(self.root / "does-not-exist.md"),
            {"fr": 0, "ac": 0, "us": 0, "ep": 0},
        )


class ComputeHashTests(unittest.TestCase):
    def test_hash_matches_stdlib_sha256(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / "spec.md"
            p.write_text("hello\n", encoding="utf-8")
            self.assertEqual(
                compute_spec_hash(p),
                hashlib.sha256(b"hello\n").hexdigest(),
            )


if __name__ == "__main__":
    unittest.main()
