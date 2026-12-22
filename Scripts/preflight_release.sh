#!/bin/zsh
set -euo pipefail

# Read-only release preflight. This script never signs, notarizes, deploys or
# updates the public feed. Missing optional release credentials are reported
# as SKIPPED rather than silently treated as success.
ROOT="${0:A:h:h}"
cd "$ROOT"
FAILURES=0

fail() { print -u2 "FAIL: $1"; FAILURES=$((FAILURES + 1)); }
ok() { print "PASS: $1"; }
skip() { print "SKIP: $1"; }

print "== Public configuration =="
if git grep -I -n -E '42591a38bc9f4b7fa2cfa769dfed9ea1|-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----|ghp_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,}|sk-[A-Za-z0-9_-]{32,}' -- ':!Tests/**' ':!Scripts/preflight_release.sh' >/tmp/aetheris-preflight-secrets.txt 2>&1; then
  fail "possible secret or real resource identifier in tracked files; inspect /tmp/aetheris-preflight-secrets.txt"
else
  ok "no high-confidence private key/token pattern or previous KV ID outside tests"
fi

for file in Cloudflare/.dev.vars Cloudflare/wrangler.jsonc; do
  [[ -f "$file" ]] || continue
  if [[ "$file" == "Cloudflare/.dev.vars" ]] && git ls-files --error-unmatch "$file" >/dev/null 2>&1; then
    fail "$file is tracked by Git"
  fi
done
ok "local .dev.vars tracking check complete"

print "== Bundle resources =="
[[ -f Resources/AppIcon.icns ]] && ok "AppIcon.icns exists" || fail "missing Resources/AppIcon.icns"
[[ -f Resources/Info.plist ]] && ok "Info.plist exists" || fail "missing Resources/Info.plist"
[[ -f ExecutionScripts/analyze_dataset.py ]] && ok "analysis script exists" || fail "missing analysis script"
[[ -f ExecutionScripts/molecular_descriptors.py ]] && ok "descriptor script exists" || fail "missing descriptor script"

print "== Codex sidecar (optional until integration lands) =="
if [[ -d Resources/CodexRuntime ]]; then
  [[ -f Resources/CodexRuntime/LICENSE ]] && ok "Codex LICENSE present" || fail "CodexRuntime missing LICENSE"
  [[ -f Resources/CodexRuntime/NOTICE ]] && ok "Codex NOTICE present" || fail "CodexRuntime missing NOTICE"
  found_binary=0
  while IFS= read -r -d '' binary; do
    found_binary=1
    archs="$(lipo -archs "$binary" 2>/dev/null || print unknown)"
    codesign -dv --verbose=2 "$binary" >/tmp/aetheris-codex-codesign.txt 2>&1 \
      && ok "signed $binary ($archs)" \
      || fail "unsigned or unreadable $binary ($archs)"
  done < <(find Resources/CodexRuntime -type f -perm -111 -print0)
  (( found_binary )) || fail "CodexRuntime exists but has no executable"
else
  skip "no Resources/CodexRuntime; third-party license/architecture checks not applicable"
fi

print "== Signing and notarization =="
if security find-identity -v -p codesigning 2>/dev/null | grep -q 'Developer ID Application'; then
  ok "Developer ID Application identity available (not used by preflight)"
else
  skip "Developer ID Application identity unavailable; formal signing not executed"
fi
if [[ -n "${APPLE_ID:-}" && -n "${APPLE_TEAM_ID:-}" && -n "${APPLE_APP_PASSWORD:-}" ]]; then
  ok "notarization environment variables present (credentials not printed; not executed)"
else
  skip "notarization credentials absent; notarytool/stapler not executed"
fi

print "== Update configuration =="
if [[ -f Scripts/sign_release.swift ]]; then
  ok "release manifest signing source exists"
else
  fail "missing Scripts/sign_release.swift"
fi
if [[ -f "$HOME/Library/Application Support/LabCrew/signing/release-private-key.bin" ]]; then
  skip "release private key exists but is never read or printed by preflight"
else
  skip "release private key not present on this machine"
fi

if (( FAILURES > 0 )); then
  print -u2 "PREFLIGHT_FAILED=$FAILURES"
  exit 1
fi
print "PREFLIGHT_OK (skipped items were not executed)"
