#!/usr/bin/env bash
# The Google sign-in loopback, minus Google: page served only with the right
# state, wrong-state and stray paths refused, a bogus token rejected (the
# launcher re-checks every token with Firebase).
set -euo pipefail
cd "$(dirname "$0")/.."
LOG=$(mktemp)
HAZO_AUTH_NO_BROWSER=1 "${GODOT:-$HOME/apps/GD2.app/Contents/MacOS/Godot}" --headless --path . --script tools/test_auth_page.gd > "$LOG" 2>&1 &
for _ in $(seq 1 50); do grep -q "Auth: http" "$LOG" && break; sleep 0.2; done
URL=$(grep -o "http://localhost[^ ]*" "$LOG")
BASE=${URL%%/?s=*}; STATE=${URL##*s=}
PASS=1
curl -s "$URL" | grep -q "Continue with Google" && echo "page: ok" || { echo "page: FAIL"; PASS=0; }
curl -s -o /dev/null -w "%{http_code}" "$BASE/?s=wrong" | grep -q 404 && echo "wrong state: refused" || { echo "wrong state: FAIL"; PASS=0; }
curl -s -X POST "$BASE/done?s=$STATE" -H 'Content-Type: application/json' \
	-d '{"refreshToken":"bogus","uid":"u","name":"n","email":"e"}' > /dev/null
for _ in $(seq 1 50); do grep -q "Auth failed" "$LOG" && break; sleep 0.2; done
grep -q "Auth failed: Sign-in failed" "$LOG" && echo "bogus token: rejected" || { echo "bogus token: FAIL"; PASS=0; }
kill %1 2>/dev/null || true
[ $PASS = 1 ] && echo PASS || { cat "$LOG"; exit 1; }
