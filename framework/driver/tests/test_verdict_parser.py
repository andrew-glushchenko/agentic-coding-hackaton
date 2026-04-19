"""Fixture-driven tests for the review.md verdict parser.

Stdlib-only to match `framework/requirements.txt` (zero runtime deps).
Run with: `python3 -m unittest framework.driver.tests.test_verdict_parser`
or directly: `python3 framework/driver/tests/test_verdict_parser.py`.

The parser must fail open (return UNKNOWN) on any shape it doesn't
recognize. These tests lock down the recognized shapes and the
critical rejection cases — notably the schema-placeholder "PASS /
CONDITIONAL / FAIL" line, which MUST NOT match PASS.
"""

from __future__ import annotations

import sys
import tempfile
import unittest
from pathlib import Path

# Make sibling modules importable without installing the package.
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from review_verdict import extract_blockers, parse_verdict  # noqa: E402


class VerdictParserTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp_path = Path(self._tmp.name)

    def tearDown(self):
        self._tmp.cleanup()

    def _write(self, body: str) -> Path:
        p = self.tmp_path / "review.md"
        p.write_text(body, encoding="utf-8")
        return p

    def test_parse_pass(self):
        p = self._write("## 3. Verdict\n\n- **Overall:** PASS\n- Rationale: ok\n")
        self.assertEqual(parse_verdict(p), "PASS")

    def test_parse_conditional(self):
        p = self._write("## 3. Verdict\n\n- **Overall:** CONDITIONAL\n")
        self.assertEqual(parse_verdict(p), "CONDITIONAL")

    def test_parse_fail(self):
        p = self._write("## 3. Verdict\n\n- **Overall:** FAIL\n")
        self.assertEqual(parse_verdict(p), "FAIL")

    def test_parse_fail_without_bullet(self):
        """Appendix A shows `Overall: CONDITIONAL` without bold/bullet.
        Accept that shape too."""
        p = self._write("**§3 Verdict**\n- Overall: FAIL\n")
        self.assertEqual(parse_verdict(p), "FAIL")

    def test_parse_case_insensitive(self):
        p = self._write("- **Overall:** fail\n")
        self.assertEqual(parse_verdict(p), "FAIL")

    def test_rejects_placeholder(self):
        """The schema template literally contains
        `- **Overall:** PASS / CONDITIONAL / FAIL` as fill-me text.
        A Reviewer that leaves this as-is must NOT parse as PASS.
        Fail open to UNKNOWN instead."""
        p = self._write("- **Overall:** PASS / CONDITIONAL / FAIL\n")
        self.assertEqual(parse_verdict(p), "UNKNOWN")

    def test_missing_file(self):
        self.assertEqual(
            parse_verdict(self.tmp_path / "does-not-exist.md"), "UNKNOWN"
        )

    def test_empty_file(self):
        p = self._write("")
        self.assertEqual(parse_verdict(p), "UNKNOWN")

    def test_no_verdict_line(self):
        p = self._write("# Some review\n\nBody without verdict.\n")
        self.assertEqual(parse_verdict(p), "UNKNOWN")

    def test_parse_picks_first_verdict(self):
        """If the file has multiple `Overall:` lines (Appendix A worked
        example), the first one (from §3) wins."""
        body = (
            "## 3. Verdict\n- **Overall:** FAIL\n"
            "## Appendix A\n- Overall: CONDITIONAL\n"
        )
        p = self._write(body)
        self.assertEqual(parse_verdict(p), "FAIL")


class ExtractBlockersTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp_path = Path(self._tmp.name)

    def tearDown(self):
        self._tmp.cleanup()

    def _write(self, body: str) -> Path:
        p = self.tmp_path / "review.md"
        p.write_text(body, encoding="utf-8")
        return p

    def test_with_header(self):
        body = (
            "## 3. Verdict\n"
            "- **Overall:** FAIL\n\n"
            "### Blocking issues (must fix before ship)\n"
            "- US-12: no file-upload affordance (see §12)\n"
            "- US-18: no invitation list UI (see §12)\n\n"
            "### Non-blocking issues\n"
            "- nit: spacing in header\n"
        )
        p = self._write(body)
        got = extract_blockers(p)
        self.assertIn("US-12", got)
        self.assertIn("US-18", got)
        # Must stop at the next ### header.
        self.assertNotIn("nit: spacing", got)

    def test_missing_header_falls_back(self):
        """If blockers subsection is missing, return a head of the file
        so the Implementer at least sees something actionable."""
        body = (
            "## 3. Verdict\n- **Overall:** FAIL\n"
            "- Rationale: everything broken\n"
        )
        p = self._write(body)
        got = extract_blockers(p, max_chars=200)
        self.assertIn("Rationale", got)
        self.assertLessEqual(len(got), 200)

    def test_missing_file(self):
        self.assertEqual(extract_blockers(self.tmp_path / "nope.md"), "")


if __name__ == "__main__":
    unittest.main()
