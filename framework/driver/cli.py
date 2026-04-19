"""
CLI entry point for the agentic pipeline.

Usage:
    python3 framework/driver/cli.py run <fr_path> --profile <name> [--run-name <name>]

Resolves paths, creates `framework/runs/<run_name>/`, copies the FR into
it as `fr.md`, builds a RunContext, and calls `orchestrator.run(ctx)`.

Exit codes:
    0 — Reviewer produced review.md (pipeline completed).
    1 — bad arguments, missing inputs, or gate abort / QA escalation.

The CLI is intentionally small; the real work lives in `orchestrator.py`.
"""

from __future__ import annotations

import argparse
import shutil
import sys
from datetime import datetime
from pathlib import Path

# Make sibling modules importable when invoked as `python3 .../cli.py`
sys.path.insert(0, str(Path(__file__).resolve().parent))

from orchestrator import RunContext, run  # noqa: E402


def main(argv: list[str] | None = None) -> int:
    parser = _build_parser()
    args = parser.parse_args(argv)

    if args.command == "run":
        return _cmd_run(args)
    parser.print_help()
    return 1


# ---- commands ----


def _cmd_run(args: argparse.Namespace) -> int:
    # Positional fr_path is required unless --extend-with is given, in
    # which case --extend-with itself carries the delta FR and the
    # positional may be omitted (we'll substitute it below).
    if args.fr_path is None and not args.extend_with:
        print(
            "error: FR path is required (or pass --extend-with <delta-fr.md>)",
            file=sys.stderr,
        )
        return 1
    fr_source = args.fr_path or args.extend_with
    fr_path = Path(fr_source).resolve()
    if not fr_path.is_file():
        print(f"error: FR not found: {fr_path}", file=sys.stderr)
        return 1

    framework_root = Path(__file__).resolve().parent.parent
    repo_root = framework_root.parent

    profile_dir = framework_root / "profiles" / args.profile
    if not profile_dir.is_dir():
        print(f"error: profile not found: {profile_dir}", file=sys.stderr)
        return 1

    resume_from: Path | None = None
    if args.resume_from:
        resume_from = Path(args.resume_from).resolve()
        if not resume_from.is_dir():
            print(f"error: --resume-from not a directory: {resume_from}", file=sys.stderr)
            return 1
        for needed in ("spec.md", "plan.md"):
            if not (resume_from / needed).is_file():
                print(f"error: --resume-from missing {needed}: {resume_from / needed}", file=sys.stderr)
                return 1

    wireframes_dir: Path | None = None
    if args.wireframes:
        wireframes_dir = Path(args.wireframes).resolve()
        if not wireframes_dir.is_dir():
            print(f"error: --wireframes not a directory: {wireframes_dir}", file=sys.stderr)
            return 1
        # Note: --wireframes + --resume-from is a valid "UI refresh" mode;
        # the orchestrator routes the images to the Implementer instead
        # of the Analyst in that case.

    close_blockers: Path | None = None
    if args.close_blockers:
        close_blockers = Path(args.close_blockers).resolve()
        if not close_blockers.is_file():
            print(f"error: --close-blockers not a file: {close_blockers}", file=sys.stderr)
            return 1
        if resume_from is None:
            # Default to the review's own run dir — the spec + plan the
            # review judged necessarily live next to it.
            resume_from = close_blockers.parent
            for needed in ("spec.md", "plan.md"):
                if not (resume_from / needed).is_file():
                    print(
                        f"error: --close-blockers requires --resume-from; "
                        f"tried defaulting to {resume_from} but {needed} is missing",
                        file=sys.stderr,
                    )
                    return 1

    extend_with: Path | None = None
    if args.extend_with:
        if close_blockers is not None:
            print(
                "error: --extend-with and --close-blockers are mutually exclusive",
                file=sys.stderr,
            )
            return 1
        if resume_from is None:
            print(
                "error: --extend-with requires --resume-from <base-run-dir>",
                file=sys.stderr,
            )
            return 1
        extend_with = Path(args.extend_with).resolve()
        if not extend_with.is_file():
            print(f"error: --extend-with not a file: {extend_with}", file=sys.stderr)
            return 1

    run_name = args.run_name or _default_run_name(fr_path)
    run_dir = framework_root / "runs" / run_name
    run_dir.mkdir(parents=True, exist_ok=True)

    # Copy FR into the run dir so the run is self-contained and reproducible.
    run_fr = run_dir / "fr.md"
    if not run_fr.exists() or run_fr.read_bytes() != fr_path.read_bytes():
        shutil.copyfile(fr_path, run_fr)

    ctx = RunContext(
        run_dir=run_dir,
        profile_dir=profile_dir,
        fr_path=run_fr,
        repo_root=repo_root,
        profile=args.profile,
        resume_from=resume_from,
        close_blockers=close_blockers,
        wireframes_dir=wireframes_dir,
        extend_with=extend_with,
    )

    print(f"  run:     {run_name}")
    print(f"  run_dir: {run_dir}")
    print(f"  profile: {args.profile}")
    print(f"  fr:      {fr_path}")
    if resume_from:
        print(f"  resume:  {resume_from}")
    if close_blockers:
        print(f"  close:   {close_blockers}")
    if wireframes_dir:
        print(f"  wframes: {wireframes_dir}")
    if extend_with:
        print(f"  extend:  {extend_with}")
    print()

    try:
        run(ctx)
    except KeyboardInterrupt:
        print("\n  interrupted.", file=sys.stderr)
        return 1
    except RuntimeError as exc:
        print(f"\n  pipeline error: {exc}", file=sys.stderr)
        return 1

    review = run_dir / "review.md"
    escalation = run_dir / "escalation.md"
    if escalation.exists():
        print(f"\n  escalated: {escalation}")
        return 1
    if not review.exists():
        # Gate abort or unfinished run — no review, no escalation.
        print("\n  run ended without a review (aborted at a gate).")
        return 1
    print(f"\n  done:    {review}")
    return 0


# ---- helpers ----


def _default_run_name(fr_path: Path) -> str:
    slug = fr_path.stem.replace("_", "-")
    stamp = datetime.utcnow().strftime("%Y%m%d-%H%M%S")
    return f"{stamp}-{slug}"


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="framework",
        description="Drive a functional requirement through the agentic pipeline.",
    )
    sub = parser.add_subparsers(dest="command")

    run_p = sub.add_parser("run", help="Run the full pipeline on an FR")
    run_p.add_argument(
        "fr_path",
        nargs="?",
        help=(
            "Path to the functional requirement (Markdown). Required "
            "unless --extend-with is given (in which case --extend-with "
            "is the FR)."
        ),
    )
    run_p.add_argument(
        "--profile",
        required=True,
        help="Stack profile name (e.g. 'vapor'). Must exist under framework/profiles/.",
    )
    run_p.add_argument(
        "--run-name",
        help="Override the auto-generated run directory name.",
    )
    run_p.add_argument(
        "--resume-from",
        help=(
            "Path to a previous run dir whose spec.md and plan.md are "
            "already approved. Skips Analyst + Architect and both gates; "
            "starts at Implementer."
        ),
    )
    run_p.add_argument(
        "--close-blockers",
        help=(
            "Path to a previous review.md whose blocking issues should "
            "be closed on this run. Feeds the §3 blocker list to the "
            "Implementer's first attempt. Defaults --resume-from to the "
            "review's own run dir if not explicitly set."
        ),
    )
    run_p.add_argument(
        "--wireframes",
        help=(
            "Directory of PNG/JPG wireframes. On a fresh run, the "
            "Analyst folds UI behaviors into FRs/ACs. On --resume-from, "
            "the Implementer treats it as a UI-refresh pass against "
            "the already-green backend."
        ),
    )
    run_p.add_argument(
        "--extend-with",
        help=(
            "Path to a delta FR (Markdown) that adds new capability on "
            "top of an already-green base run. Requires --resume-from "
            "<base-run-dir>. Analyst + Architect re-run in extension "
            "mode and produce delta-only artifacts with `## Extends` "
            "provenance. Mutually exclusive with --close-blockers."
        ),
    )
    return parser


if __name__ == "__main__":
    sys.exit(main())
