#!/usr/bin/env bash
# Profile-owned UI smoke harness. Runs Playwright against a freshly-built
# Dockerized app to verify end-to-end UI flow ACs.
#
# Contract:
# - Resets Docker state (down -v) so DB schema drift cannot mask bugs.
# - Rebuilds and starts the full compose stack.
# - Waits for http://localhost:8080 to answer 200.
# - Installs Playwright (first run pulls ~120MB of browser bundles; cached after).
# - Runs the spec files under this directory's tests/.
# - Tears down on exit.
#
# Exit code propagates from Playwright: 0 iff every spec passes.

set -euo pipefail

PROFILE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$PROFILE_DIR/../../../.." && pwd)"
BASE_URL="${SMOKE_UI_BASE_URL:-http://127.0.0.1:8080}"
READINESS_TIMEOUT="${SMOKE_UI_READINESS_TIMEOUT:-90}"

cleanup() {
  # TASK-21 Step 1: preserve diagnostic artifacts BEFORE the `down -v`
  # tears state down, so the next QA iteration has ground truth when
  # smoke_ui fails silently (container exited mid-run, port gone, etc.).
  (
    cd "$REPO_ROOT" \
      && docker compose logs --no-color app > "$PROFILE_DIR/.smoke_ui_app.log" 2>&1 \
      || true
    cd "$REPO_ROOT" \
      && docker compose ps -a --format json > "$PROFILE_DIR/.smoke_ui_ps.json" 2>/dev/null \
      || true
  )
  ( cd "$REPO_ROOT" && docker compose down -v --remove-orphans ) >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "[smoke_ui] reset state"
( cd "$REPO_ROOT" && docker compose down -v --remove-orphans ) >/dev/null 2>&1 || true

# Wipe any prior-run specs sitting at the tests/ root. Contract:
# tests/_stack/ holds profile-shipped stack specs (auth.spec.ts, etc.);
# tests/app/ holds per-FR specs authored by the Implementer for the
# current run. Both subtrees are preserved. Anything else at tests/ root
# is a stray artifact from a prior run layout and is removed so old
# notes.spec.ts (etc.) at the root cannot execute under a new FR.
find "$PROFILE_DIR/tests" -mindepth 1 -maxdepth 1 \
  -not -name _stack -not -name app -exec rm -rf {} +
mkdir -p "$PROFILE_DIR/tests/app"

# Stage 1: build images + bring up backing services. We deliberately do NOT
# `up --wait` the whole compose graph, because the scaffold's `migrate`
# service is a one-shot (deploy.replicas: 0 / exit-0 command) and `--wait`
# treats a clean exit as a dependency failure.
echo "[smoke_ui] build images"
( cd "$REPO_ROOT" && docker compose build )

services_to_start=("db")
if ( cd "$REPO_ROOT" && docker compose config --services 2>/dev/null ) | grep -qx redis; then
  services_to_start+=("redis")
fi
echo "[smoke_ui] start ${services_to_start[*]}"
( cd "$REPO_ROOT" && docker compose up -d --wait "${services_to_start[@]}" )

echo "[smoke_ui] run migrate (one-shot)"
( cd "$REPO_ROOT" && docker compose run --rm migrate )

echo "[smoke_ui] start app"
( cd "$REPO_ROOT" && docker compose up -d --wait app )

echo "[smoke_ui] wait for $BASE_URL (timeout ${READINESS_TIMEOUT}s)"
ready=0
for i in $(seq 1 "$READINESS_TIMEOUT"); do
  # -4 forces IPv4 so the readiness probe doesn't race an IPv6 resolution
  # that Rancher Desktop's port forwarder doesn't always satisfy.
  if curl -4 -fsS -o /dev/null --max-time 2 "$BASE_URL/"; then
    ready=1
    break
  fi
  # Every 10s, print a tick so QA's captured tail shows the loop is alive
  # and pinpoints when readiness crossed over (or didn't).
  if [ $((i % 10)) -eq 0 ]; then
    echo "[smoke_ui]   ...still waiting (${i}/${READINESS_TIMEOUT}s)"
  fi
  sleep 1
done
if [ "$ready" -ne 1 ]; then
  echo "[smoke_ui] FAIL: app did not respond on $BASE_URL within ${READINESS_TIMEOUT}s"
  echo "[smoke_ui] --- docker compose ps ---"
  ( cd "$REPO_ROOT" && docker compose ps -a ) || true
  # Small tail so the verdict survives QA's 8KB stdout capture.
  echo "[smoke_ui] --- docker compose logs app (last 30) ---"
  ( cd "$REPO_ROOT" && docker compose logs --tail=30 app ) || true
  echo "[smoke_ui] FAIL: readiness timeout"
  exit 1
fi

echo "[smoke_ui] install playwright"
cd "$PROFILE_DIR"
if [ ! -d node_modules ]; then
  npm install --silent --no-audit --no-fund
fi
if [ ! -d "$HOME/Library/Caches/ms-playwright" ] && [ ! -d "$HOME/.cache/ms-playwright" ]; then
  npx --yes playwright install chromium
fi

echo "[smoke_ui] run playwright"
pw_exit=0
pw_log="$(mktemp -t smoke_ui_pw.XXXXXX)"
# tee so we both stream to the QA capture AND have a clean file to grep for
# the false-green guard below. PIPESTATUS[0] preserves playwright's exit.
SMOKE_UI_BASE_URL="$BASE_URL" npx --yes playwright test --reporter=list 2>&1 \
  | tee "$pw_log"
pw_exit=${PIPESTATUS[0]}

# False-green guard: Playwright self-skips stack specs when the FR doesn't
# expose their surface (e.g. auth specs skip on auth-less FRs). That's
# intended — but if EVERY spec self-skipped, we learned nothing and must
# not let the run claim success. The Implementer's app-specific specs in
# tests/app/ should always produce at least one ✓ or ✘. A run with zero
# passes AND zero failures AND one-or-more skips is a false green.
#
# Markers in the list reporter:
#   ✓ / ✔  — passed
#   ✘ / ×  — failed
#   -       — skipped
# grep -c never errors on zero matches (|| true), so set -e stays happy.
if [ "$pw_exit" -eq 0 ]; then
  passed_count=$(grep -cE '^\s*(✓|✔)\s' "$pw_log" || true)
  failed_count=$(grep -cE '^\s*(✘|×)\s' "$pw_log" || true)
  skipped_count=$(grep -cE '^\s*-\s+[0-9]' "$pw_log" || true)
  if [ "$passed_count" -eq 0 ] && [ "$failed_count" -eq 0 ] && [ "$skipped_count" -gt 0 ]; then
    echo "[smoke_ui] === FAIL: false-green (${skipped_count} skipped, 0 passed, 0 failed) ==="
    echo "[smoke_ui] every spec self-skipped. An FR must ship at least one"
    echo "[smoke_ui] non-skipping app spec under tests/app/ — see profile conventions.md."
    pw_exit=1
  fi
fi
rm -f "$pw_log"

if [ "$pw_exit" -ne 0 ]; then
  # Write full app logs to a file so detail is available, but print only
  # a short tail to stdout. QA captures only the last 8KB of stdout; a
  # 200-line log dump here would push Playwright's ✘/✓ verdicts out of
  # the capture window, starving the Implementer of signal on retry.
  fail_log="/tmp/smoke_ui_app_$(date +%s).log"
  ( cd "$REPO_ROOT" && docker compose logs --tail=200 app ) > "$fail_log" 2>&1 || true
  echo "[smoke_ui] playwright failed (exit ${pw_exit})"
  echo "[smoke_ui] full app logs: $fail_log"
  echo "[smoke_ui] --- docker compose ps ---"
  ( cd "$REPO_ROOT" && docker compose ps -a ) || true
  echo "[smoke_ui] --- docker compose logs app (last 15) ---"
  ( cd "$REPO_ROOT" && docker compose logs --tail=15 app ) || true
  # Explicit terminal marker — guaranteed to survive QA's 8KB tail capture
  # so the Implementer can confirm the failure mode from report.json alone.
  echo "[smoke_ui] === FAIL: playwright exit=${pw_exit} ==="
fi

exit "$pw_exit"
