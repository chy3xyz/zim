#!/usr/bin/env bash
# Security scan for zim: secrets, dependency CVEs, IaC/misconfig, SAST.
#
#   scripts/security-scan.sh
#   SECURITY_REPORT_DIR=./security-reports scripts/security-scan.sh
#   SECURITY_USE_DOCKER=0 scripts/security-scan.sh   # only local binaries
#
# Exit code:
#   0  no high/critical finding in any scanner that ran
#   1  at least one high/critical finding (or a scanner reported a finding)
#   2  a scanner was requested but its execution failed (setup error)
#
# Scanners are optional: install what you have, the script skips the rest and
# prints the exact command to run. Docker fallbacks are used when the binary is
# missing (set SECURITY_USE_DOCKER=0 to disable; first run pulls images).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
REPORT_DIR="${SECURITY_REPORT_DIR:-/tmp/zim-security-reports}"
TS="$(date -u +%Y%m%dT%H%M%SZ)"
REPORT_DIR="$REPORT_DIR/$TS"
mkdir -p "$REPORT_DIR"
USE_DOCKER="${SECURITY_USE_DOCKER:-auto}"
FAIL=0
SETUP_ERROR=0

log() { echo "[security] $*"; }
fail() { echo "[security] FAIL: $*" >&2; FAIL=1; }

have() { command -v "$1" > /dev/null 2>&1; }
run_bounded() {
  local secs="$1"
  shift
  if have timeout; then
    timeout "$secs" "$@"
  else
    perl -e 'alarm shift; exec @ARGV' "$secs" "$@"
  fi
}
docker_ok() {
  [ "$USE_DOCKER" = "0" ] && return 1
  have docker && docker info > /dev/null 2>&1
}
is_timeout() { [ "$1" = "124" ] || [ "$1" = "142" ]; }

# ── 1. Secrets: gitleaks ─────────────────────────────────────────────────
if have gitleaks; then
  log "gitleaks (local)"
  run_bounded 300 gitleaks detect --source "$ROOT" --no-git --redact --exit-code 1 \
      --config "$ROOT/.gitleaks.toml" --max-target-megabytes 2 \
      --report-format json --report-path "$REPORT_DIR/gitleaks.json" \
      > "$REPORT_DIR/gitleaks.log" 2>&1
  rc=$?
  if [ "$rc" -eq 0 ]; then
    log "gitleaks: clean"
  elif is_timeout "$rc"; then
    log "WARN gitleaks timed out (see $REPORT_DIR/gitleaks.log)"; SETUP_ERROR=1
  else
    fail "gitleaks found secrets — see $REPORT_DIR/gitleaks.json"
  fi
elif docker_ok; then
  log "gitleaks (docker)"
  run_bounded 300 docker run --rm -v "$ROOT:/repo" zricethezav/gitleaks:latest \
      detect --source=/repo --no-git --redact --exit-code 1 \
      --config=/repo/.gitleaks.toml --max-target-megabytes 2 \
      --report-format json --report-path=/repo/.gitleaks-report.json \
      > "$REPORT_DIR/gitleaks.log" 2>&1
  rc=$?
  if [ "$rc" -eq 0 ]; then
    log "gitleaks: clean"
  elif is_timeout "$rc"; then
    log "WARN gitleaks timed out (see $REPORT_DIR/gitleaks.log)"; SETUP_ERROR=1
  else
    fail "gitleaks found secrets — see $REPORT_DIR/gitleaks.log"
  fi
  rm -f "$ROOT/.gitleaks-report.json"
else
  log "SKIP gitleaks (not installed; docker unavailable)"
  log "  install: brew install gitleaks  |  https://github.com/gitleaks/gitleaks"
fi

# High-confidence fallback when gitleaks is absent.
if ! have gitleaks; then
  log "built-in secret patterns (fallback)"
  if grep -RInE \
      --exclude-dir=.git --exclude-dir=.zig-cache --exclude-dir=node_modules \
      --exclude-dir=zig-out --exclude-dir=.zmodu-build --exclude-dir=build \
      --exclude='*.lock' --exclude='pnpm-lock.yaml' --exclude='*.dill' \
      --exclude='main.dart.js' \
      '-----BEGIN (RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----|AKIA[0-9A-Z]{16}|ghp_[A-Za-z0-9]{36}|xox[baprs]-[A-Za-z0-9-]{10,}' \
      . > "$REPORT_DIR/builtin-secrets.log" 2>&1; then
    fail "built-in secret patterns matched — see $REPORT_DIR/builtin-secrets.log"
  else
    log "built-in secret patterns: clean"
  fi
fi

# ── 2. Dependencies: pnpm/npm audit ──────────────────────────────────────
AUDIT_JSON="$REPORT_DIR/frontend-audit.json"
if [ -f ui/admin/pnpm-lock.yaml ] && have pnpm; then
  log "pnpm audit (ui/admin)"
  run_bounded 180 bash -c "cd '$ROOT/ui/admin' && pnpm audit --prod --json --registry '${NPM_AUDIT_REGISTRY:-https://registry.npmjs.org}'" \
    > "$AUDIT_JSON" 2> "$REPORT_DIR/frontend-audit.err"
  rc=$?
  if [ "$rc" -eq 0 ]; then
    log "pnpm audit: clean"
  else
    python3 - "$AUDIT_JSON" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    sys.exit(2)  # unparseable = setup/network problem
if d.get("error"):
    print("audit endpoint error: " + str(d["error"].get("code", "")))
    sys.exit(2)
v = d.get("metadata", {}).get("vulnerabilities", {})
print(json.dumps(v))
sys.exit(1 if (v.get("high", 0) + v.get("critical", 0)) else 0)
PY
    rc=$?
    case "$rc" in
      0) log "pnpm audit: no high/critical" ;;
      1) fail "pnpm audit found high/critical vulnerabilities — see $AUDIT_JSON" ;;
      *) log "WARN pnpm audit could not run (registry/network) — see $REPORT_DIR/frontend-audit.err"; SETUP_ERROR=1 ;;
    esac
  fi
elif [ -f ui/admin/package-lock.json ] && have npm; then
  log "npm audit (ui/admin)"
  run_bounded 180 bash -c "cd '$ROOT/ui/admin' && npm audit --omit=dev --json" \
    > "$AUDIT_JSON" 2> "$REPORT_DIR/frontend-audit.err"
  rc=$?
  if [ "$rc" -eq 0 ]; then
    log "npm audit: clean"
  else
    fail "npm audit reported findings — see $AUDIT_JSON"
  fi
else
  log "SKIP frontend dependency audit (no supported lockfile/tool)"
fi

# ── 3. Filesystem CVEs + secrets + misconfig: trivy ─────────────────────
TRIVY_ARGS=(fs --scanners vuln,secret,misconfig --severity HIGH,CRITICAL --exit-code 1
  --skip-dirs .git --skip-dirs src/.zig-cache --skip-dirs src/zig-out
  --skip-dirs ui/admin/node_modules --skip-dirs ui/zimapp/build
  --skip-dirs ui/zimapp/.dart_tool --skip-dirs ui/zimapp/ios/Pods
  --skip-dirs .zmodu-build)
if have trivy; then
  log "trivy (local)"
  run_bounded 600 trivy "${TRIVY_ARGS[@]}" "$ROOT" > "$REPORT_DIR/trivy.log" 2>&1
  rc=$?
  if [ "$rc" -eq 0 ]; then
    log "trivy: clean"
  elif is_timeout "$rc"; then
    log "WARN trivy timed out (see $REPORT_DIR/trivy.log)"; SETUP_ERROR=1
  else
    fail "trivy found high/critical issues — see $REPORT_DIR/trivy.log"
  fi
elif docker_ok; then
  log "trivy (docker)"
  run_bounded 600 docker run --rm -v "$ROOT:/repo" aquasec/trivy:latest \
      "${TRIVY_ARGS[@]}" /repo > "$REPORT_DIR/trivy.log" 2>&1
  rc=$?
  if [ "$rc" -eq 0 ]; then
    log "trivy: clean"
  elif is_timeout "$rc"; then
    log "WARN trivy timed out (see $REPORT_DIR/trivy.log)"; SETUP_ERROR=1
  else
    fail "trivy found high/critical issues — see $REPORT_DIR/trivy.log"
  fi
else
  log "SKIP trivy (not installed; docker unavailable)"
  log "  install: brew install trivy  |  https://trivy.dev"
fi

# ── 4. SAST: semgrep ────────────────────────────────────────────────────
SEMGREP_ARGS=(scan --config auto --error --exclude node_modules --exclude .zig-cache
  --exclude zig-out --exclude .git --exclude .zmodu-build --exclude build --json)
if have semgrep; then
  log "semgrep (local)"
  run_bounded 600 semgrep "${SEMGREP_ARGS[@]}" "$ROOT" > "$REPORT_DIR/semgrep.json" 2> "$REPORT_DIR/semgrep.log"
  rc=$?
  if [ "$rc" -eq 0 ]; then
    log "semgrep: clean"
  elif is_timeout "$rc"; then
    log "WARN semgrep timed out; see $REPORT_DIR/semgrep.log"; SETUP_ERROR=1
  else
    fail "semgrep reported findings — see $REPORT_DIR/semgrep.json"
  fi
elif docker_ok; then
  log "semgrep (docker)"
  run_bounded 600 docker run --rm -v "$ROOT:/src" semgrep/semgrep:latest \
      semgrep scan --config auto --error --exclude node_modules --exclude .zig-cache \
      --exclude zig-out --exclude .git --exclude .zmodu-build --exclude build --json /src \
      > "$REPORT_DIR/semgrep.json" 2> "$REPORT_DIR/semgrep.log"
  rc=$?
  if [ "$rc" -eq 0 ]; then
    log "semgrep: clean"
  elif is_timeout "$rc"; then
    log "WARN semgrep timed out (registry/network); see $REPORT_DIR/semgrep.log"; SETUP_ERROR=1
  elif grep -qiE 'failed to download|network|config.*not found|invalid config|unable to find image|pull access' "$REPORT_DIR/semgrep.log" 2>/dev/null; then
    log "WARN semgrep could not run (registry/network); see $REPORT_DIR/semgrep.log"; SETUP_ERROR=1
  else
    fail "semgrep reported findings — see $REPORT_DIR/semgrep.log"
  fi
else
  log "SKIP semgrep (not installed; docker unavailable)"
  log "  install: pipx install semgrep  |  https://semgrep.dev"
fi

# ── 5. Review checklist reminders ───────────────────────────────────────
log "manual review items (not scanner-detectable):"
log "  - docs/security-audit.md: RTC body-identity trust, admin operator spoofing,"
log "    catch{} silent errors, curl argv tokens, registration rate limits"
log "  - rotate config/config.yaml default JWT/ObjectStorage secrets in production"
log "  - verify TLS/HSTS at the edge with: testssl.sh https://chat.example.com"

echo
if [ "$FAIL" -ne 0 ]; then
  echo "[security] RESULT: FAIL — reports in $REPORT_DIR" >&2
  exit 1
fi
if [ "$SETUP_ERROR" -ne 0 ]; then
  echo "[security] RESULT: scanner setup error — reports in $REPORT_DIR" >&2
  exit 2
fi
echo "[security] RESULT: PASS (no high/critical finding in scanners that ran)"
echo "[security] reports: $REPORT_DIR"
