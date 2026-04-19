#!/usr/bin/env bash
# Profile-owned `test` wrapper.
#
# `swift test` exercises the app against a real Postgres (CORRECT-2,
# conventions.md §Testing). The QA driver invokes commands directly via
# subprocess (no shell, no setup hook), so this wrapper is the only place
# the test database can be brought up before the suite runs.
#
# Contract:
# - Brings up the `db` compose service (idempotent; no-op if already healthy).
# - Runs `swift test` and propagates its exit code.
# - Does NOT tear the DB down — keeps the container available for local
#   developer re-runs and avoids racing with smoke_ui's own state reset.
#
# Mirrors iter-2's profile patch to `smoke_ui/run.sh` (which adds redis
# only when declared); both are pragmatic profile-level adjustments to
# unblock QA without touching the QA driver itself.
set -euo pipefail

PROFILE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$PROFILE_DIR/../../.." && pwd)"

echo "[test] ensure db is up"
( cd "$REPO_ROOT" && docker compose up -d --wait db )

echo "[test] swift test"
cd "$REPO_ROOT"
exec swift test
