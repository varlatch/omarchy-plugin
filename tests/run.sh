#!/usr/bin/env bash
# Offline tests for the manifest and bin/varlatch-menu. Each test runs in a
# throwaway HOME, with the plugin linked where Omarchy puts it and
# stand-ins for the varlatch CLI (tests/fake-varlatch), curl, notify-send,
# and the omarchy commands. Needs bash, jq, python3, Node.js 22 or newer (the
# CLI up to 0.23 runs on it), and cc (to build tests/fake-native.c, a
# stand-in for the native CLI); with qrencode installed, the QR code is
# checked too. tests/renewal-logic.js runs the QML's remote renewal
# decisions under Node.js.
#
#   tests/run.sh
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
FAKE_CLI="$ROOT/tests/fake-varlatch"
# PATH without any real varlatch CLI, so "missing" means missing.
BASE_PATH=$(printf '%s' "$PATH" | tr ':' '\n' | while read -r dir; do
  [ -n "$dir" ] && [ ! -x "$dir/varlatch" ] && printf '%s:' "$dir"
done)
BASE_PATH=${BASE_PATH%:}
BOOT=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || true)
HOMES=()
passed=0; failed=0

ok() { passed=$((passed + 1)); echo "ok    $1"; }
not_ok() {
  failed=$((failed + 1)); echo "FAIL  $1"
  [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/      /'
  return 0
}
# check <label> <shell condition>
check() { if eval "$2"; then ok "$1"; else not_ok "$1" "${3:-}"; fi; }
section() { echo; echo "== $1"; }

cleanup() { for h in "${HOMES[@]}"; do rm -rf "$h"; done; }
trap cleanup EXIT

new_home() {
  T=$(mktemp -d); HOMES+=("$T")
  export HOME=$T
  mkdir -p "$T/.config/omarchy/plugins" "$T/.config/omarchy/extensions" "$T/stub" \
    "$T/.local/state/varlatch-omarchy"
  ln -s "$ROOT" "$T/.config/omarchy/plugins/varlatch"
  for c in omarchy omarchy-shell xdg-open wl-copy omarchy-launch-floating-terminal-with-presentation; do
    printf '#!/bin/sh\necho "%s $*" >> "$HOME/calls.log"\n' "$c" > "$T/stub/$c"
  done
  # notify-send answers a --wait with $FAKE_CHOICE.
  cat > "$T/stub/notify-send" <<'EOF'
#!/bin/sh
echo "notify-send $*" >> "$HOME/calls.log"
case " $* " in *" --wait "*) [ -n "${FAKE_CHOICE:-}" ] && echo "$FAKE_CHOICE" ;; esac
exit 0
EOF
  # curl serves the release API, a server's /v1/meta, and release assets
  # from $T/releases; every request is recorded in $HOME/curl.log.
  cat > "$T/stub/curl" <<'EOF'
#!/usr/bin/env bash
echo "curl $*" >> "$HOME/curl.log"
out=""; url=""; head=false; write_code=false
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out=$2; shift ;;
    -w) write_code=true; shift ;;
    http*) url=$1 ;;
    --*) ;;
    -*I*) head=true ;;
  esac
  shift
done
[ -n "${FAKE_CURL_FAIL:-}" ] && exit 7
body=""; file=""
case "$url" in
  */releases/latest) body="{\"tag_name\":\"v${FAKE_LATEST:-0.15.1}\"}" ;;
  */v1/meta) [ -n "${FAKE_SERVER_VERSION:-}" ] || exit 22; body="{\"serverVersion\":\"$FAKE_SERVER_VERSION\"}" ;;
  */releases/download/*)
    if [[ "$url" == */SHA256SUMS ]] && [ -n "${FAKE_SUMS_STATUS:-}" ]; then
      $write_code && { printf '%s' "$FAKE_SUMS_STATUS"; exit 0; }
      exit 22
    fi
    file="$HOME/releases/${url#*/releases/download/}"
    if [ ! -f "$file" ]; then
      $write_code && { printf '404'; exit 0; }
      exit 22
    fi ;;
  *) exit 6 ;;
esac
$head && exit 0
if [ -n "$file" ]; then
  if [ -n "$out" ]; then cp "$file" "$out"; else cat "$file"; fi
elif [ -n "$out" ]; then printf '%s' "$body" > "$out"
else printf '%s\n' "$body"
fi
$write_code && printf '200'
exit 0
EOF
  chmod +x "$T"/stub/*
  export PATH="$T/stub:$BASE_PATH"
  H="$T/.config/omarchy/plugins/varlatch/bin/varlatch-menu"
  S="$T/.local/state/varlatch-omarchy"
  L="$S/login.json"; U="$S/update.json"
  MENU="$T/.config/omarchy/extensions/omarchy-menu.jsonc"
  widget '{}'
  unset FAKE_VERSION FAKE_WAIT FAKE_CHOICE FAKE_LOGIN_RC FAKE_LOGIN_SLEEP FAKE_START_FAIL \
    FAKE_OPENED FAKE_SET_FAIL FAKE_LIST_FAIL FAKE_NO_AVATARS FAKE_TAG FAKE_LATEST FAKE_CURL_FAIL FAKE_SUMS_STATUS FAKE_SERVER_VERSION FAKE_STDERR FAKE_STATUS_FAIL FAKE_STATUS_SLEEP VARLATCH_SERVER \
    FAKE_RENEW FAKE_RENEW_SLEEP FAKE_ENABLE FAKE_CONFIRM FAKE_CONFIRM_SLEEP FAKE_CLEANUP_LEFT FAKE_AGENT_RUN FAKE_NO_CANCEL FAKE_CANCEL FAKE_WHOAMI FAKE_WHOAMI_SLEEP FAKE_DISABLE_FAIL
}

# The widget's entry in shell.json: the fake CLI plus the given settings.
widget() {
  jq -n --arg cli "$FAKE_CLI" --argjson w "$1" \
    '{bar: {layout: {right: [({id: "varlatch", varlatchCommand: $cli} + $w)]}}}' \
    > "$T/.config/omarchy/shell.json"
}
# The same without varlatchCommand: `varlatch` from PATH.
widget_default_cli() {
  jq -n --argjson w "$1" '{bar: {layout: {right: [({id: "varlatch"} + $w)]}}}' > "$T/.config/omarchy/shell.json"
}

session() { # <server> <expired true|false>
  jq -n --arg s "$1" --argjson e "$2" '{version: 1, repo: null, servers: [{server: $s, name: null,
    issuedAt: "2026-10-07T06:00:00Z", expiresAt: (if $e then "2026-10-07T07:00:00Z" else "2099-01-01T00:00:00Z" end),
    expired: $e, expiring: false}]}' > "$T/status.json"
}

# The menu file as Omarchy's MenuModel reads it: full-line // comments and
# a comma before a closing brace dropped, then strict JSON.
menu_json() {
  python3 - "$MENU" <<'PY'
import json, re, sys
raw = open(sys.argv[1], encoding="utf-8").read()
raw = re.sub(r"^\s*//[^\n]*(\n|$)", "", raw, flags=re.M)
raw = re.sub(r",(\s*[}\]])", r"\1", raw)
print(json.dumps(json.loads(raw)))
PY
}
menu_has() { menu_json | jq -e "$1" >/dev/null 2>&1; }

wait_for() { # <jq filter on login.json>
  for _ in $(seq 1 50); do jq -e "$1" "$L" >/dev/null 2>&1 && return 0; sleep 0.1; done
  return 1
}

# A release of the TypeScript CLI: a stand-in for its single file, which can
# update itself, and its SHA256SUMS.
make_release() { # <version>
  local d="$T/releases/v$1"
  mkdir -p "$d"
  cat > "$d/varlatch-cli-$1.cjs" <<EOF
#!/usr/bin/env node
/*! Varlatch CLI. Copyright 2026 Robotsson. (test stand-in) */
const [command, version] = process.argv.slice(2);
if (command === "--version") console.log("varlatch $1 (migration 0)");
else if (command === "self-update") require("fs").appendFileSync(process.env.HOME + "/calls.log", "typescript self-update " + version + "\\n");
else console.log("Usage: varlatch <command>\\n  varlatch self-update");
EOF
  (cd "$d" && sha256sum "varlatch-cli-$1.cjs" > SHA256SUMS)
}

# A release with native programs, as from 0.50: no single file, SHA256SUMS
# signed. The stand-in "breaks" where its flags say (tests/fake-native.c).
case "$(uname -m)" in x86_64 | amd64) ARCH=amd64 ;; *) ARCH=arm64 ;; esac
make_native_release() { # <version> [cc flag...]
  local d="$T/releases/v$1" version=$1; shift
  mkdir -p "$d"
  cc -o "$d/varlatch-$version-linux-$ARCH" -DVERSION="\"$version\"" "$@" "$ROOT/tests/fake-native.c" || exit 1
  echo '{}' > "$d/SHA256SUMS.sigstore.json"
  (cd "$d" && sha256sum "varlatch-$version-linux-$ARCH" > SHA256SUMS
    printf '%064d  varlatch-%s-darwin-arm64\n' 0 "$version" >> SHA256SUMS)
}

is_typescript_cli() { head -n 2 "$1" | grep -q 'Varlatch CLI'; }
calls() { cat "$T/calls.log" 2>/dev/null; }

# --------------------------------------------------------------------------
section manifest
check "manifest is valid and complete" "python3 - '$ROOT' <<'PY'
import json, os, re, sys
root = sys.argv[1]
m = json.load(open(os.path.join(root, 'manifest.json'), encoding='utf-8'))
assert m['id'] == 'varlatch'
assert re.fullmatch(r'\d+\.\d+\.\d+', m['version']), m['version']
for path in m['entryPoints'].values():
    assert os.path.isfile(os.path.join(root, path)), path
bw = m['barWidget']
for field in bw['schema']:
    key = field['key']
    assert bw['defaults'].get(key) == field['defaultValue'], key
    if field['type'] == 'enum':
        assert field['defaultValue'] in field['options'], key
    if field['type'] == 'integer':
        assert field['min'] <= field['defaultValue'] <= field['max'], key
assert set(bw['defaults']) == {f['key'] for f in bw['schema']}
PY"
version=$(jq -r .version "$ROOT/manifest.json")
check "CHANGELOG.md has a section for $version" "grep -q '^## $version' '$ROOT/CHANGELOG.md'"

# --------------------------------------------------------------------------
section "menu (sync-menu)"
new_home
"$H" sync-menu
check "no server known: Connect to a server" \
  "menu_has '.[\"varlatch.connect\"].action == \"omarchy-shell varlatch connect\" and (has(\"varlatch.login\") | not)'" "$(cat "$MENU")"
echo '["https://vl.example.com"]' > "$S/servers.json"
"$H" sync-menu
check "remembered server: Log in to it" "menu_has '.[\"varlatch.login\"].action | endswith(\"login https://vl.example.com\")'"
rm "$S/servers.json"
VARLATCH_SERVER=https://env.example.com "$H" sync-menu
check "VARLATCH_SERVER: Log in to it" "menu_has '.[\"varlatch.login\"].action | endswith(\"login https://env.example.com\")'"
widget '{"varlatchCommand": "varlatch-not-installed"}'
"$H" sync-menu
check "missing CLI: Install the CLI, nothing else" \
  "menu_has 'has(\"varlatch.install\") and (has(\"varlatch.status\") | not) and (has(\"varlatch.login\") | not) and .varlatch.description == \"CLI not installed\"'"
widget '{}'
session https://vl.example.com false
"$H" sync-menu
check "live session: session, renew, log out, verify, dashboard" \
  "menu_has 'has(\"varlatch.session0\") and has(\"varlatch.renew0\") and has(\"varlatch.logout\") and has(\"varlatch.verify\") and has(\"varlatch.web\") and (has(\"varlatch.connect\") | not)'"
check "one server: Open dashboard opens it" "menu_has '.[\"varlatch.web\"].action | endswith(\"web https://vl.example.com\")'"
check "every row has a glyph" "menu_has '[to_entries[] | select(.key | startswith(\"varlatch\")) | .value.icon] | all(. != \"\")'"
# shellcheck disable=SC2034 # read by check
before=$(cat "$MENU"); "$H" sync-menu
check "unchanged state leaves the file alone" '[ "$before" = "$(cat "$MENU")" ]'
printf '{\n  "mine": {"label": "x"},\n}\n' > "$MENU"; "$H" sync-menu
check "added after an entry with a trailing comma" "menu_has 'has(\"mine\") and has(\"varlatch.renew0\")'"
printf '{\n  "mine": {"label": "x"}\n}\n' > "$MENU"; "$H" sync-menu
check "added after an entry without a trailing comma" "menu_has 'has(\"mine\") and has(\"varlatch.renew0\")'"
session https://vl.example.com true
"$H" sync-menu
check "managed block rewritten in place, user entries kept" \
  "menu_has 'has(\"mine\") and has(\"varlatch.login\")' && [ \$(grep -c '>>> varlatch plugin' \"\$MENU\") -eq 1 ]"
jq '.servers += [.servers[0] | .server = "https://two.example.com"]' "$T/status.json" > "$T/status2.json"
mv "$T/status2.json" "$T/status.json"; "$H" sync-menu
check "several servers: one dashboard row each" \
  "menu_has '(.[\"varlatch.web0\"].action | endswith(\"web https://vl.example.com\")) and (.[\"varlatch.web1\"].action | endswith(\"web https://two.example.com\")) and (has(\"varlatch.web\") | not)'"
check "several servers: every row has a glyph" "menu_has '[to_entries[] | select(.key | startswith(\"varlatch\")) | .value.icon] | all(. != \"\")'"
: > "$T/calls.log"; "$H" web https://two.example.com; sleep 0.2
check "web opens the given server" "calls | grep -q 'xdg-open https://two.example.com'"
: > "$T/calls.log"; "$H" web; sleep 0.2
check "web with no server opens the first one" "calls | grep -q 'xdg-open https://vl.example.com'"
session https://vl.example.com true
echo '{"current": "0.15.0"}' > "$U"; "$H" sync-menu
check "device sign-in row from CLI 0.14.0" "menu_has '.[\"varlatch.device\"].action | endswith(\"login-device https://vl.example.com\")'"
echo '{"current": "0.13.0"}' > "$U"; "$H" sync-menu
check "no device sign-in row before 0.14.0" "menu_has 'has(\"varlatch.device\") | not'"
echo '{"current": "0.14.0", "latest": "0.15.0", "updateAvailable": true, "install": "release"}' > "$U"; "$H" sync-menu
check "Update CLI row for a release install" "menu_has '.[\"varlatch.update\"].description == \"0.14.0 → 0.15.0\"'"
jq -n --arg e "$(date -u -d '+90 minutes' +%Y-%m-%dT%H:%M:%SZ)" '{version: 1, repo: null, servers: [{server: "https://vl.example.com",
  name: null, issuedAt: "2026-10-07T06:00:00Z", expiresAt: $e, expired: false, expiring: false}]}' > "$T/status.json"
"$H" sync-menu
check "menu counts down in whole hours" "menu_has '.[\"varlatch.session0\"].description == \"Logged in, 1h left\"'" "$(cat "$MENU")"
check "partial logout keeps browser and device login for the missing server" \
  "menu_has '(.[\"varlatch.login\"].action | endswith(\"login https://two.example.com\")) and (.[\"varlatch.device\"].action | endswith(\"login-device https://two.example.com\")) and has(\"varlatch.renew0\") and (has(\"varlatch.logout1\") | not)'"
echo '{"servers":[]}' > "$T/status.json"
"$H" sync-menu
check "full logout keeps both targets without session actions" \
  "menu_has 'has(\"varlatch.login\") and has(\"varlatch.login1\") and (has(\"varlatch.verify\") or has(\"varlatch.web\") or has(\"varlatch.renew0\") | not)'"
"$H" forget https://two.example.com
"$H" sync-menu
check "forget survives the next sync" \
  "jq -e '. == [\"https://vl.example.com\"]' '$S/servers.json' && ! grep -q two.example.com '$MENU'"
"$H" sync-menu --seen '["https://brief.example.com"]' --seen-at "$(date +%s%3N)"
check "a logout between widget and menu reads keeps the observed server" \
  "grep -q brief.example.com '$MENU'"
"$H" forget https://brief.example.com
widget '{"showLocalhost":"on"}'
session http://localhost:8080 false
"$H" sync-menu
widget '{}'
session https://vl.example.com false
"$H" sync-menu
check "login restores the session and hides remembered localhost" \
  "menu_has 'has(\"varlatch.renew0\") and (has(\"varlatch.login\") | not)' && ! grep -q localhost '$MENU'"
widget '{"showLocalhost":"on"}'
"$H" sync-menu
check "showing localhost again restores its login" \
  "menu_has '.[\"varlatch.login\"].action | endswith(\"login http://localhost:8080\")'"
widget '{}'
"$H" sync-menu
touch -d '2000-01-01' "$S/servers.json"; "$H" sync-menu
check "same servers leave servers.json alone" "[ \"\$(stat -c %Y '$S/servers.json')\" = \"\$(date -d 2000-01-01 +%s)\" ]"
printf '{\n  "mine": {"label": "x"},\n}\n' > "$MENU"
for _ in 1 2 3 4 5 6; do "$H" sync-menu & done; wait
check "overlapping runs leave one valid block" \
  "menu_has 'has(\"mine\") and has(\"varlatch.session0\")' && [ \$(grep -c '>>> varlatch plugin' \"\$MENU\") -eq 1 ]" "$(cat "$MENU")"
check "no temporary menu file is left" "[ -z \"\$(find '$T/.config/omarchy/extensions' -name '.omarchy-menu.jsonc.*')\" ]"
mkdir -p "$T/dotfiles"; mv "$MENU" "$T/dotfiles/omarchy-menu.jsonc"; ln -s "$T/dotfiles/omarchy-menu.jsonc" "$MENU"
session https://vl.example.com true; "$H" sync-menu
check "a symlinked menu file stays a symlink" "[ -L '$MENU' ] && menu_has 'has(\"mine\") and has(\"varlatch.login\")'"

# --------------------------------------------------------------------------
section "menu read failures and queued syncs"
new_home
session https://vl.example.com false
"$H" sync-menu
cp "$S/servers.json" "$T/before.json"
for failure in exit empty malformed incomplete timeout; do
  fail="" delay=0
  case "$failure" in
    exit) fail=1 ;;
    empty) : > "$T/status.json" ;;
    malformed) echo '{' > "$T/status.json" ;;
    incomplete) echo '{}' > "$T/status.json" ;;
    timeout) echo '{"servers":[]}' > "$T/status.json"; delay=20 ;;
  esac
  touch -d '2000-01-01' "$S/servers.json"
  FAKE_STATUS_FAIL="$fail" FAKE_STATUS_SLEEP="$delay" "$H" sync-menu --seen '["https://live.example.com"]'
  check "$failure reading status hides login and Forget and leaves memory untouched" \
    "menu_has '.varlatch.description == \"Status unavailable\" and ([keys[] | select(test(\"^varlatch[.](forget|login|device|connect)\"))] | length == 0)' &&
     cmp -s '$T/before.json' '$S/servers.json' && [ \"\$(stat -c %Y '$S/servers.json')\" = \"\$(date -d 2000-01-01 +%s)\" ]"
done
echo '{"servers":[]}' > "$T/status.json"
"$H" forget https://vl.example.com
"$H" sync-menu --seen '["https://vl.example.com"]' --seen-at 1
check "a sync from before Forget cannot restore the address" \
  "jq -e '. == []' '$S/servers.json' && ! grep -q vl.example.com '$MENU'"
session https://vl.example.com false
"$H" sync-menu
: > "$T/calls.log"
"$H" forget https://vl.example.com && rc=0 || rc=$?
check "a stale Forget reports failure and keeps the new session" \
  "[ $rc -ne 0 ] && calls | grep -q 'notify-send .*Could not forget' && menu_has 'has(\"varlatch.session0\")'"
echo '{"servers":[]}' > "$T/status.json"
"$H" sync-menu
check "signing in again restores the forgotten address" \
  "menu_has '.[\"varlatch.forget\"].action | endswith(\"forget https://vl.example.com\")'"
: > "$T/calls.log"
FAKE_STATUS_FAIL=1 "$H" forget https://vl.example.com && rc=0 || rc=$?
check "Forget visibly fails when it cannot read status" \
  "[ $rc -ne 0 ] && calls | grep -q 'notify-send .*Could not forget' && cmp -s '$T/before.json' '$S/servers.json'"
printf '#!/bin/sh\nexit 1\n' > "$T/stub/flock"
chmod +x "$T/stub/flock"
: > "$T/calls.log"
"$H" forget https://vl.example.com && rc=0 || rc=$?
check "Forget visibly fails when it cannot acquire the lock" \
  "[ $rc -ne 0 ] && calls | grep -q 'notify-send .*Could not forget' && cmp -s '$T/before.json' '$S/servers.json'"

# --------------------------------------------------------------------------
section "verify (status --probe)"
new_home
jq -n '{version: 1, repo: null, servers: [{server: "https://vl.example.com", name: null,
  issuedAt: "2026-10-07T06:00:00Z", expiresAt: "2099-01-01T00:00:00Z", expired: false, expiring: false,
  probe: {state: "valid"}}]}' > "$T/status.json"
"$H" verify
check "each server's probe state in the notification" \
  "calls | grep -F 'notify-send -a Varlatch Varlatch https://vl.example.com: valid'" "$(calls)"
NODE_WARNING="varlatch: Node.js 26.12.0 is missing security fixes; update it to 26.12.1 or later. VARLATCH_NODE_CHECK=off hides this warning."
: > "$T/calls.log"; FAKE_STDERR="$NODE_WARNING" "$H" verify
check "a CLI warning on stderr leaves the document readable" \
  "calls | grep -F 'notify-send -a Varlatch Varlatch https://vl.example.com: valid'" "$(calls)"
: > "$T/calls.log"; FAKE_STDERR="$NODE_WARNING" FAKE_STATUS_FAIL=1 "$H" verify && rc=0 || rc=$?
check "a failure notifies what the CLI said on stderr" \
  "[ $rc -eq 1 ] && calls | grep -F 'notify-send -a Varlatch Varlatch verify failed:' && calls | grep -qF 'cannot reach https://vl.example.com'" "$(calls)"
# Its stderr file goes, whether verify succeeds, fails, or is stopped.
mkdir "$T/tmp"
TMPDIR="$T/tmp" "$H" verify
TMPDIR="$T/tmp" FAKE_STATUS_FAIL=1 "$H" verify || true
TMPDIR="$T/tmp" FAKE_STATUS_SLEEP=2 "$H" verify & helper=$!
sleep 0.5; kill -TERM "$helper"; wait "$helper" && rc=0 || rc=$?
check "no temporary file is left, even after SIGTERM" "[ $rc -eq 143 ] && [ -z \"\$(ls -A '$T/tmp')\" ]" "rc=$rc; $(ls -A "$T/tmp")"

# --------------------------------------------------------------------------
section "sign-in state (login, login-check, login-cancel)"
new_home
pending() { # <pid> [boot]
  jq -n --argjson p "$1" --arg b "${2-$BOOT}" \
    '{state: "pending", server: "https://vl.example.com", url: "", pid: $p} + (if $b == "" then {} else {boot: $b} end)' > "$L"
}
sleep 30 & live=$!
pending 999999; "$H" login-check
check "a sign-in whose process is gone is forgotten" "jq -e '.state == \"idle\"' '$L' >/dev/null"
pending "$live" other-boot; "$H" login-check
check "a sign-in from another boot is forgotten" "jq -e '.state == \"idle\"' '$L' >/dev/null"
pending "$live"; "$H" login-check
check "a running sign-in is kept" "jq -e '.state == \"pending\"' '$L' >/dev/null"
pending "$live" ""; "$H" login-check
check "a running sign-in without a boot id is kept" "jq -e '.state == \"pending\"' '$L' >/dev/null"
kill "$live" 2>/dev/null; wait "$live" 2>/dev/null
pending 999999; "$H" login-cancel
check "cancel forgets a sign-in whose process is gone" "jq -e '.state == \"idle\"' '$L' >/dev/null"
: > "$T/calls.log"; "$H" login
check "log in with no server known opens the address form" "calls | grep -q 'omarchy-shell varlatch connect'"

FAKE_LOGIN_SLEEP=1 "$H" login https://vl.example.com & helper=$!
check "the pending record carries the sign-in link and boot id" \
  "wait_for '.state == \"pending\" and (.url | test(\"/enroll\")) and .boot != \"\"'" "$(cat "$L" 2>/dev/null)"
wait "$helper"
check "browser sign-in: notified, then idle" \
  "calls | grep -q 'Logged in to vl.example.com.' && jq -e '.state == \"idle\"' '$L' >/dev/null"
: > "$T/calls.log"
FAKE_LOGIN_SLEEP=30 "$H" login https://vl.example.com & helper=$!
wait_for '.state == "pending" and .url != ""'; "$H" login-cancel; wait "$helper"
check "browser sign-in cancelled" "calls | grep -q 'Sign-in to vl.example.com cancelled.'"

section "session length (sessionHours)"
ttl_of() { # <sessionHours> -> the login command line
  widget "{\"sessionHours\": $1}"; : > "$T/calls.log"; "$H" login https://vl.example.com; calls | grep '^cli login'
}
check "24 hours: --ttl 86400" "ttl_of 24 | grep -q -- '--ttl 86400'"
check "0: the server's default (no --ttl)" "! ttl_of 0 | grep -q -- '--ttl'"
check "out of range: the server's default" "! ttl_of 30 | grep -q -- '--ttl'"
widget '{"sessionHours": 8}'; : > "$T/calls.log"; "$H" login-device https://vl.example.com
check "device sign-in: --start --ttl 28800" "calls | grep -q -- '--start --json --ttl 28800'"

# --------------------------------------------------------------------------
section "device sign-in (login-device)"
new_home
FAKE_WAIT=pending-once "$H" login-device https://vl.example.com & helper=$!
check "pending record: address, code, waiter pid" \
  "wait_for '.mode == \"device\" and .code == \"BCDF-GHJK\" and .url == \"https://vl.example.com/device\" and (.pid | type) == \"number\"'" "$(cat "$L" 2>/dev/null)"
if command -v qrencode >/dev/null 2>&1; then
  # shellcheck disable=SC2034 # read by check
  qr=$(jq -r '.qr' "$L")
  check "QR code of the address, named after the code" '[[ "$qr" == */device-qr-BCDF-GHJK.png ]] && [ -s "$qr" ]'
else
  echo "skip  QR code (qrencode not installed)"
fi
wait "$helper"
check "approved after a pending round" "calls | grep -q 'Logged in to vl.example.com.' && [ \"\$(cat \"\$T/wait-count\")\" -eq 2 ]"
check "idle afterwards, QR code removed" "jq -e '.state == \"idle\"' '$L' >/dev/null && ! ls '$S'/device-qr-* >/dev/null 2>&1"
FAKE_WAIT=deny "$H" login-device https://vl.example.com
check "denied" "calls | grep -q 'Sign-in to vl.example.com was denied.'"
FAKE_WAIT=expire "$H" login-device https://vl.example.com
check "the code expired" "calls | grep -q 'expired before it was approved'"
# Each --wait answer is indented JSON, and a pending code is asked again,
# so the answer is the last of several whole documents.
rm -f "$T/wait-count"; : > "$T/calls.log"
FAKE_WAIT=pending-then-deny "$H" login-device https://vl.example.com
check "denied after a pending answer" "calls | grep -q 'Sign-in to vl.example.com was denied.'"
FAKE_START_FAIL=1 "$H" login-device https://vl.example.com
check "a refused start shows the CLI's reason" "calls | grep -q 'failed: varlatch login: the server refused to start a sign-in'"
: > "$T/calls.log"
FAKE_WAIT=hang "$H" login-device https://vl.example.com & helper=$!
wait_for '.mode == "device"'; waiter=$(jq -r .pid "$L")
"$H" login-cancel; wait "$helper"
check "cancel stops the waiter and everything it started" \
  "calls | grep -q 'cancelled' && jq -e '.state == \"idle\"' '$L' >/dev/null && ! pgrep -g '$waiter' >/dev/null"
: > "$T/calls.log"; rm -f "$T/wait-count"
FAKE_LOGIN_RC=1 FAKE_CHOICE=device "$H" login https://vl.example.com
check "failed browser sign-in: Use another device, then signed in" \
  "calls | grep -q -- '-A device=Use another device --wait' && calls | grep -q -- '--start --json' && calls | grep -q 'Logged in to vl.example.com.'"
: > "$T/calls.log"
FAKE_LOGIN_SLEEP=30 "$H" login https://vl.example.com & browser=$!
wait_for '.state == "pending" and .url != ""'
"$H" login-device https://vl.example.com; wait "$browser"
check "other device takes over a waiting browser sign-in, quietly" \
  "! calls | grep -q cancelled && calls | grep -q 'Logged in to vl.example.com.' && jq -e '.state == \"idle\"' '$L' >/dev/null"
: > "$T/calls.log"
FAKE_VERSION=0.13.0 "$H" login-device https://vl.example.com
check "CLI 0.13.0: refused" "calls | grep -q 'needs Varlatch CLI 0.14.0' && ! calls | grep -q -- '--start'"
: > "$T/calls.log"
FAKE_VERSION=0.13.0 FAKE_LOGIN_RC=1 "$H" login https://vl.example.com
check "CLI 0.13.0: no device button on a failure" "! calls | grep notify-send | grep -q -- '-A device'"
: > "$T/calls.log"; "$H" notify-session https://vl.example.com warning "expires soon"
check "expiry notification: Renew now and Another device" "calls | grep -q -- '-A login=Renew now -A device=Another device --wait'"

# --------------------------------------------------------------------------
section "plugin updates (plugin-info, notify-plugin-update)"
new_home
# A copy of the plugin, so the test can change its files.
COPY="$T/plugin-copy"; mkdir -p "$COPY"
cp -R "$ROOT/bin" "$ROOT/manifest.json" "$COPY/"; cp "$ROOT"/*.qml "$COPY/"
info() { "$COPY/bin/varlatch-menu" plugin-info; }
first=$(info)
check "plugin-info: version and a code fingerprint, loaded = on disk at first" \
  "jq -e --arg v \"\$(jq -r .version '$ROOT/manifest.json')\" '.version == \$v and (.code | test(\"^[0-9a-f]{64}$\")) and .loadedCode == .code' <<<'$first' >/dev/null"
echo "# notes" >> "$COPY/README.md"
check "a change outside the manifest and QML keeps the fingerprint" '[ "$(info)" = "$first" ]'
echo "// changed" >> "$COPY/Panel.qml"
# shellcheck disable=SC2034 # read by check
second=$(info)
check "a QML change: newer code on disk, the same shell still has the old" \
  '[ "$(jq -r .code <<<"$second")" != "$(jq -r .code <<<"$first")" ] && [ "$(jq -r .loadedCode <<<"$second")" = "$(jq -r .code <<<"$first")" ]'
# A new shell process (here: another parent process) loads what is on disk.
# shellcheck disable=SC2034 # read by check
# (A second command keeps bash from exec'ing the helper in its own place.)
third=$(bash -c '"$1/bin/varlatch-menu" plugin-info; true' _ "$COPY")
check "a new shell process records what is on disk now" \
  '[ "$(jq -r .loadedCode <<<"$third")" = "$(jq -r .code <<<"$second")" ]'
info >/dev/null
check "the next call drops records of exited processes" \
  "[ \"\$(jq 'length' '$S/plugin-loaded.json')\" -eq 1 ]" "$(cat "$S/plugin-loaded.json" 2>/dev/null)"
: > "$S/plugin-loaded.json"
# shellcheck disable=SC2034 # read by check
emptied=$(info)
check "an empty record file counts as none: plugin-info answers again" \
  "jq -e '.loadedCode == .code and (.loadedVersion | length > 0)' <<<'$emptied' >/dev/null" "$emptied"
echo 'not json' > "$S/plugin-loaded.json"
# shellcheck disable=SC2034 # read by check
garbled=$(info)
check "a broken record file counts as none" \
  "jq -e '.loadedCode == .code' <<<'$garbled' >/dev/null && jq -e 'type == \"object\"' '$S/plugin-loaded.json' >/dev/null" "$garbled"
: > "$T/calls.log"; FAKE_CHOICE=restart "$H" notify-plugin-update 9.9.9
check "notification offers Restart now and restarts the shell" \
  "calls | grep -q -- '-A restart=Restart now --wait Varlatch Varlatch for Omarchy 9.9.9 is installed' && calls | grep -q '^omarchy restart shell'"
: > "$T/calls.log"; FAKE_CHOICE='' "$H" notify-plugin-update 9.9.9
check "dismissed: no restart" "! calls | grep -q '^omarchy restart shell'"
session https://vl.example.com false
"$H" sync-menu --restart 9.9.9
check "menu: Restart to load the newer copy" \
  "menu_has '.[\"varlatch.restart\"] | (.action == \"omarchy restart shell\") and (.label | endswith(\"9.9.9\")) and .icon != \"\"'"
"$H" sync-menu
check "menu: no restart row without newer code" "menu_has 'has(\"varlatch.restart\") | not'"

# --------------------------------------------------------------------------
section "release check (version-info)"
new_home
widget '{"checkUpdates": "on"}'
now=$(date +%s)
cache() { jq -n --arg l "$1" --argjson c "$2" --argjson a "$3" '{latest: $l, checkedAt: $c, attemptedAt: $a, notified: ""}' > "$U"; }
asks() { : > "$T/curl.log"; "$H" version-info "$@" >/dev/null; [ -s "$T/curl.log" ]; }
cache 0.15.0 $((now - 100)) $((now - 100));       check "fresh cache: no check" "! asks"
cache 0.15.0 $((now - 4000)) $((now - 4000));     check "panel, cache 66m old: checks" "asks --max-age 3600"
cache 0.15.0 $((now - 1000)) $((now - 1000));     check "panel, cache 16m old: no check" "! asks --max-age 3600"
cache 0.15.0 $((now - 4000)) $((now - 4000));     check "background, cache 66m old: no check" "! asks"
cache 0.15.0 $((now - 50000)) $((now - 50000));   check "background, cache 14h old: checks" "asks"
cache 0.15.0 $((now - 50000)) $((now - 100));     check "14h old, but tried 2m ago: no check" "! asks"
cache 0.14.3 $((now - 7200)) $((now - 7200));     check "cache older than the installed CLI: checks" "asks"
cache 0.14.3 $((now - 7200)) $((now - 100));      check "same, but tried 2m ago: no check" "! asks"
cache 0.15.0 $((now - 100)) $((now - 100));       check "--force: checks" "asks --force"
jq -n --argjson c $((now - 50000)) '{latest: "0.15.0", checkedAt: $c, notified: ""}' > "$U"
check "an older cache without attemptedAt" "asks"
cache 0.50.0 $((now - 100)) $((now - 100))
check "a prerelease CLI is offered its release" \
  "FAKE_VERSION=0.50.0-rc.3 \"\$H\" version-info | jq -e '.updateAvailable and .latest == \"0.50.0\"' >/dev/null"
cache 0.23.0 $((now - 100)) $((now - 100))
check "a prerelease CLI newer than the latest release: no update" \
  "FAKE_VERSION=0.50.0-rc.3 \"\$H\" version-info | jq -e '.updateAvailable == false' >/dev/null"
cache 0.15.0 $((now - 50000)) $((now - 50000))
FAKE_CURL_FAIL=1 "$H" version-info >/dev/null
check "a failed check keeps the cache and records the attempt" \
  "jq -e '.checkedAt == $((now - 50000)) and .attemptedAt >= $now and .latest == \"0.15.0\"' '$U' >/dev/null"
check "after a failure, the next check waits an hour" "! asks"
widget '{"checkUpdates": "off"}'; cache 0.15.0 $((now - 50000)) $((now - 50000))
check "checkUpdates off: never" "! asks --force"
widget '{"checkUpdates": "on"}'; cache 0.15.0 $((now - 50000)) $((now - 50000))
check "a newer release is available, and notified once" \
  "FAKE_LATEST=0.16.0 \"\$H\" version-info | jq -e '.updateAvailable and .latest == \"0.16.0\" and .notified == \"0.16.0\"' >/dev/null"

# --------------------------------------------------------------------------
section "install and update the CLI (install-cli, upgrade-cli)"
new_home
widget_default_cli '{}'
make_release 9.9.8; make_release 9.9.9
printf 'vl.example.com/\ny\nn\n' | FAKE_SERVER_VERSION=9.9.8 FAKE_LATEST=9.9.9 "$H" install-cli > "$T/out" 2>&1; rc=$?
check "installs the version the server runs" \
  "[ $rc -eq 0 ] && [ \"\$(\"\$T/.local/bin/varlatch\" --version)\" = 'varlatch 9.9.8 (migration 0)' ]" "$(cat "$T/out")"
check "remembers the server" "jq -e '.[0] == \"https://vl.example.com\"' '$S/servers.json' >/dev/null"
check "the widget finds it, on PATH or through varlatchCommand" \
  "bash -lc 'command -v varlatch' >/dev/null 2>&1 || calls | grep -q 'omarchy bar set varlatch varlatchCommand $T/.local/bin/varlatch'"
new_home; widget_default_cli '{}'; make_release 9.9.9
printf 'vl.example.com\ny\nn\n' | FAKE_SERVER_VERSION=9.9.8 FAKE_LATEST=9.9.9 "$H" install-cli > "$T/out" 2>&1
check "server version without a release CLI: the latest" \
  "grep -q 'has no release CLI' '$T/out' && \"\$T/.local/bin/varlatch\" --version | grep -q 9.9.9" "$(cat "$T/out")"
new_home; widget_default_cli '{}'; make_release 9.9.9
printf '\nn\n' | FAKE_LATEST=9.9.9 "$H" install-cli > "$T/out" 2>&1; rc=$?
check "declined: nothing installed (exit 130)" "[ $rc -eq 130 ] && [ ! -e '$T/.local/bin/varlatch' ]"
echo "0000000000000000000000000000000000000000000000000000000000000000  varlatch-cli-9.9.9.cjs" > "$T/releases/v9.9.9/SHA256SUMS"
printf '\ny\n' | FAKE_LATEST=9.9.9 "$H" install-cli > "$T/out" 2>&1; rc=$?
check "checksum mismatch: nothing installed" \
  "[ $rc -ne 0 ] && grep -q 'does not match SHA256SUMS' '$T/out' && [ ! -e '$T/.local/bin/varlatch' ]"


new_home; make_release 9.9.8; make_release 9.9.9
mkdir -p "$T/bin"; install -m 755 "$T/releases/v9.9.8/varlatch-cli-9.9.8.cjs" "$T/bin/varlatch"
widget "{\"varlatchCommand\": \"$T/bin/varlatch\"}"
FAKE_LATEST=9.9.9 "$H" upgrade-cli > "$T/out" 2>&1
check "to a release with the single file: the CLI updates itself" \
  "calls | grep -qx 'typescript self-update 9.9.9'" "$(cat "$T/out")"
sed -i 's/self-update/nothing/' "$T/bin/varlatch"
printf 'y\n' | FAKE_LATEST=9.9.9 "$H" upgrade-cli > "$T/out" 2>&1
check "a CLI without self-update is replaced here" "\"\$T/bin/varlatch\" --version | grep -q 9.9.9" "$(cat "$T/out")"
FAKE_LATEST=9.9.9 "$H" upgrade-cli > "$T/out" 2>&1
check "already the latest: up to date" "grep -q 'varlatch 9.9.9 is up to date.' '$T/out'"

section "native releases (install-cli, upgrade-cli)"
NATIVE_VERSION='varlatch 10.0.0'
# No node on PATH: a native release needs none.
no_node() {
  mkdir -p "$T/nonode"
  local c
  for c in bash env sh cat chmod cp cut date dirname git grep head id install jq ln ls mkdir mktemp mv \
      python3 readlink rm rmdir sed seq setsid sha256sum sleep sort stat tail tee tr uname wc flock kill basename; do
    ln -sf "$(command -v $c)" "$T/nonode/$c"
  done
  PATH="$T/stub:$T/nonode"
}
typescript_cli() { # <path>: 9.9.8, the TypeScript CLI, with a sign-in
  make_release 9.9.8; mkdir -p "$(dirname "$1")" "$T/.config/varlatch"
  install -m 755 "$T/releases/v9.9.8/varlatch-cli-9.9.8.cjs" "$1"
  echo '{"servers":{}}' > "$T/.config/varlatch/credentials.json"
}
leftovers() { find "$1" -name '.varlatch-*'; }

new_home; widget_default_cli '{}'; make_native_release 10.0.0
printf '\ny\n' | (no_node; FAKE_LATEST=10.0.0 "$H" install-cli) > "$T/out" 2>&1; rc=$?
check "the latest release is native: installed, without Node.js" \
  "[ $rc -eq 0 ] && [ \"\$(\"\$T/.local/bin/varlatch\" --version)\" = '$NATIVE_VERSION' ]" "$(cat "$T/out")"
check "the native program checked the release's signature (bootstrap wording without cosign)" \
  "calls | grep -q 'native verify-release --version 10.0.0 --sums .*/SHA256SUMS --bundle .*/SHA256SUMS.sigstore.json --file .*=varlatch-10.0.0-linux-$ARCH' && grep -q 'checked by the downloaded binary (install cosign for an independent check)' '$T/out'" "$(cat "$T/out")"
new_home; widget_default_cli '{}'; make_release 9.9.8; make_native_release 10.0.0
printf 'vl.example.com\ny\nn\n' | FAKE_SERVER_VERSION=9.9.8 FAKE_LATEST=10.0.0 "$H" install-cli > "$T/out" 2>&1
check "a server of the TypeScript generation: its single file" \
  "\"\$T/.local/bin/varlatch\" --version | grep -q 9.9.8" "$(cat "$T/out")"
new_home; widget_default_cli '{}'; make_release 9.9.8; make_native_release 10.0.0
printf 'vl.example.com\ny\nn\n' | FAKE_SERVER_VERSION=10.0.0 FAKE_LATEST=9.9.8 "$H" install-cli > "$T/out" 2>&1
check "a native server while the latest release is not: its program" \
  "[ \"\$(\"\$T/.local/bin/varlatch\" --version)\" = '$NATIVE_VERSION' ]" "$(cat "$T/out")"
new_home; widget_default_cli '{}'; make_release 9.9.8; make_native_release 10.0.0-rc.1
printf 'vl.example.com\ny\nn\n' | FAKE_SERVER_VERSION=10.0.0-rc.1 FAKE_LATEST=9.9.8 "$H" install-cli > "$T/out" 2>&1
check "a server on a prerelease: that prerelease" \
  "[ \"\$(\"\$T/.local/bin/varlatch\" --version)\" = 'varlatch 10.0.0-rc.1' ]" "$(cat "$T/out")"

refused() { # <label> <message>: an install of 10.0.0 that must not happen
  printf '\ny\n' | FAKE_LATEST=10.0.0 "$H" install-cli > "$T/out" 2>&1; rc=$?
  check "$1" "[ $rc -ne 0 ] && grep -q '$2' '$T/out' && [ ! -e '$T/.local/bin/varlatch' ]" "$(cat "$T/out")"
}
new_home; widget_default_cli '{}'; make_native_release 10.0.0
SUMS="$T/releases/v10.0.0/SHA256SUMS"
sed -i -E "s/^[0-9a-f]{64}(  .*-linux-)/$(printf '%064d' 0)\\1/" "$SUMS"
refused "checksum mismatch: nothing installed" 'does not match SHA256SUMS'
check "a program that does not match is never run" "! calls | grep -q '^native'"
new_home; widget_default_cli '{}'; make_native_release 10.0.0
SUMS="$T/releases/v10.0.0/SHA256SUMS"; sed -i '/-linux-/d' "$SUMS"
refused "not listed in SHA256SUMS: nothing installed" 'has no CLI for this machine'
make_native_release 10.0.0; grep -e -linux- "$SUMS" | tee -a "$SUMS" >/dev/null
refused "listed twice: nothing installed" 'has no CLI for this machine'
rm "$SUMS"
refused "no SHA256SUMS: nothing installed" 'has no SHA256SUMS'
new_home; widget_default_cli '{}'; make_native_release 10.0.0; rm "$T/releases/v10.0.0/SHA256SUMS.sigstore.json"
refused "an unsigned native release: nothing installed" 'carries no signature'
new_home; widget_default_cli '{}'; make_native_release 10.0.0 -DBAD_SIGNATURE
refused "a signature that does not verify: nothing installed" 'does NOT verify'
new_home; widget_default_cli '{}'; make_native_release 10.0.0 -DREPORTS='"9.0.0"'
refused "a program of another version: nothing installed" 'reports version "9.0.0"'
new_home; widget_default_cli '{}'; make_native_release 10.0.0
printf '#!/bin/sh\necho riscv64\n' > "$T/stub/uname"; chmod +x "$T/stub/uname"
refused "a machine without a program: nothing installed" 'no CLI for this machine (riscv64)'
new_home; widget_default_cli '{}'; make_native_release 10.0.0 -DBREAKS_IN_PLACE
refused "a program that does not run in its place is removed again" 'it was removed again'
check "nothing is left behind" "[ -z \"\$(leftovers '$T/.local/bin')\" ]" "$(leftovers "$T/.local/bin")"

new_home; make_native_release 10.0.0; typescript_cli "$T/bin/varlatch"
widget "{\"varlatchCommand\": \"$T/bin/varlatch\"}"
printf 'n\n' | FAKE_LATEST=10.0.0 "$H" upgrade-cli > "$T/out" 2>&1; rc=$?
check "update to a native release, declined: the CLI stays" \
  "[ $rc -eq 130 ] && is_typescript_cli '$T/bin/varlatch'" "$(cat "$T/out")"
printf 'y\n' | FAKE_LATEST=10.0.0 "$H" upgrade-cli > "$T/out" 2>&1; rc=$?
check "update to a native release: replaces the TypeScript CLI" \
  "[ $rc -eq 0 ] && [ \"\$(\"\$T/bin/varlatch\" --version)\" = '$NATIVE_VERSION' ]" "$(cat "$T/out")"
check "its self-update, which would refuse, is not run" "! calls | grep -q 'typescript self-update'"
check "the sign-ins are left alone" "[ \"\$(cat '$T/.config/varlatch/credentials.json')\" = '{\"servers\":{}}' ]"
check "no copy of the old CLI is left" "[ \"\$(ls -A '$T/bin')\" = varlatch ]" "$(ls -A "$T/bin")"
check "a native CLI counts as a release install" "\"\$H\" version-info | jq -e '.install == \"release\" and .current == \"10.0.0\"' >/dev/null"
: > "$T/calls.log"; "$H" upgrade-cli 10.0.1 > "$T/out" 2>&1
check "a native CLI updates itself, not through node" "calls | grep -qx 'native self-update 10.0.1'" "$(calls)"

new_home; make_native_release 10.0.0 -DBREAKS_IN_PLACE; typescript_cli "$T/bin/varlatch"
widget "{\"varlatchCommand\": \"$T/bin/varlatch\"}"
printf 'y\n' | FAKE_LATEST=10.0.0 "$H" upgrade-cli > "$T/out" 2>&1; rc=$?
check "the new one does not run in its place: the TypeScript CLI is back" \
  "[ $rc -ne 0 ] && grep -q 'the one that was there is back' '$T/out' && \"\$T/bin/varlatch\" --version | grep -q 9.9.8 && [ \"\$(ls -A '$T/bin')\" = varlatch ]" "$(cat "$T/out")"
mkdir "$T/opt"; mv "$T/bin/varlatch" "$T/opt/varlatch.cjs"; ln -s ../opt/varlatch.cjs "$T/bin/varlatch"
printf 'y\n' | FAKE_LATEST=10.0.0 "$H" upgrade-cli > "$T/out" 2>&1
check "through a symlink: the link is back" \
  "[ \"\$(readlink '$T/bin/varlatch')\" = ../opt/varlatch.cjs ] && \"\$T/bin/varlatch\" --version | grep -q 9.9.8" "$(cat "$T/out")"
new_home; make_native_release 10.0.0; typescript_cli "$T/bin/varlatch"
widget "{\"varlatchCommand\": \"$T/bin/varlatch\"}"
sed -i -E "s/^[0-9a-f]{64}(  .*-linux-)/$(printf '%064d' 0)\\1/" "$T/releases/v10.0.0/SHA256SUMS"
printf 'y\n' | FAKE_LATEST=10.0.0 "$H" upgrade-cli > "$T/out" 2>&1; rc=$?
check "update, checksum mismatch: the CLI stays" \
  "[ $rc -ne 0 ] && grep -q 'does not match SHA256SUMS' '$T/out' && \"\$T/bin/varlatch\" --version | grep -q 9.9.8"

new_home; make_native_release 10.0.0; typescript_cli "$T/bin/varlatch"
widget "{\"varlatchCommand\": \"$T/bin/varlatch\"}"; mkdir "$T/compose"; touch "$T/compose/docker-compose.yml"
printf 'y\n' | VARLATCH_COMPOSE_DIR="$T/compose" FAKE_LATEST=10.0.0 "$H" upgrade-cli > "$T/out" 2>&1
check "on a Compose host: the TypeScript CLI stays, as varlatch-ts" \
  "[ \"\$(\"\$T/bin/varlatch\" --version)\" = '$NATIVE_VERSION' ] && \"\$T/bin/varlatch-ts\" --version | grep -q 9.9.8" "$(cat "$T/out")"
new_home; make_native_release 10.0.0; typescript_cli "$T/bin/varlatch"; echo mine > "$T/bin/varlatch-ts"
widget "{\"varlatchCommand\": \"$T/bin/varlatch\"}"; mkdir "$T/compose"; touch "$T/compose/varlatch-install.json"
printf 'y\n' | VARLATCH_COMPOSE_DIR="$T/compose" FAKE_LATEST=10.0.0 "$H" upgrade-cli > "$T/out" 2>&1; rc=$?
check "on a Compose host: another varlatch-ts is never replaced" \
  "[ $rc -ne 0 ] && [ \"\$(cat '$T/bin/varlatch-ts')\" = mine ] && \"\$T/bin/varlatch\" --version | grep -q 9.9.8" "$(cat "$T/out")"

new_home; make_native_release 10.0.0
mkdir -p "$T/linuxbrew/Cellar/varlatch/10.0.0/bin" "$T/linuxbrew/bin"
cp "$T/releases/v10.0.0/varlatch-10.0.0-linux-$ARCH" "$T/linuxbrew/Cellar/varlatch/10.0.0/bin/varlatch"
ln -s ../Cellar/varlatch/10.0.0/bin/varlatch "$T/linuxbrew/bin/varlatch"
widget "{\"varlatchCommand\": \"$T/linuxbrew/bin/varlatch\"}"
"$H" upgrade-cli 10.0.1 > "$T/out" 2>&1; rc=$?
check "Homebrew's copy is Homebrew's to update" \
  "[ $rc -ne 0 ] && grep -q 'brew upgrade varlatch' '$T/out' && ! calls | grep -q self-update" "$(cat "$T/out")"
: > "$T/calls.log"; "$H" notify-update 10.0.0 10.0.1 homebrew
check "its notification names brew, without an Update button" \
  "calls | grep -q 'brew upgrade varlatch' && ! calls | grep -q -- '-A update='" "$(calls)"
new_home; make_native_release 10.0.0-dev
mkdir "$T/bin"; cp "$T/releases/v10.0.0-dev/varlatch-10.0.0-dev-linux-$ARCH" "$T/bin/varlatch"
widget "{\"varlatchCommand\": \"$T/bin/varlatch\"}"
check "a native development build is updated by hand" "\"\$H\" version-info | jq -e '.install == \"custom\"' >/dev/null"

widget '{}'
"$H" upgrade-cli > "$T/out" 2>&1
check "a source checkout is updated by hand" "grep -q 'built from a source checkout' '$T/out'" "$(cat "$T/out")"

section "security and hardening (review fixes)"
new_home; widget '{"checkUpdates": "on"}'
now=$(date +%s)
jq -n --argjson c $((now - 50000)) --argjson a $((now - 50000)) '{latest: "0.15.0", checkedAt: $c, attemptedAt: $a, notified: ""}' > "$U"
FAKE_LATEST='0.50.0;touch /tmp/should-not-run' "$H" version-info > "$T/vout" 2>&1
check "hostile GitHub release tag is rejected and never cached" \
  "jq -e '.latest == \"0.15.0\" and .updateAvailable == false' '$T/vout' >/dev/null" "$(cat "$T/vout")"
jq -n --argjson c "$now" --argjson a "$now" '{latest: "0.99.0$(id)", checkedAt: $c, attemptedAt: $a, notified: ""}' > "$U"
"$H" version-info > "$T/vout" 2>&1
check "hostile cached version in update.json is ignored on read" \
  "jq -e '.latest == \"\" and .updateAvailable == false' '$T/vout' >/dev/null" "$(cat "$T/vout")"
"$H" notify-update 0.15.0 '0.50.0;id' release > "$T/out" 2>&1; rc=$?
check "notify-update rejects a hostile version" "[ $rc -ne 0 ]"
: > "$T/calls.log"; FAKE_CHOICE=update "$H" notify-update 0.15.0 0.50.0 release > "$T/out" 2>&1
check "notify-update shell-quotes helper path and version" \
  "calls | grep -Fq \"'$H' upgrade-cli '0.50.0'\"" "$(calls)"
"$H" upgrade-cli '0.50.0;id' > "$T/out" 2>&1; rc=$?
check "upgrade-cli rejects a hostile version argument" "[ $rc -ne 0 ] && grep -q 'invalid version' '$T/out'" "$(cat "$T/out")"

new_home; make_native_release 10.0.0 -DBREAKS_WHEN_STAGED; typescript_cli "$T/bin/varlatch"
widget "{\"varlatchCommand\": \"$T/bin/varlatch\"}"
printf 'y\n' | FAKE_LATEST=10.0.0 "$H" upgrade-cli > "$T/out" 2>&1; rc=$?
check "a binary that fails staged launch-test never touches the CLI" \
  "[ $rc -ne 0 ] && grep -q 'staged CLI does not run' '$T/out' && \"\$T/bin/varlatch\" --version | grep -q 9.9.8 && [ -z \"\$(leftovers '$T/bin')\" ]" "$(cat "$T/out")"

new_home; make_native_release 10.0.0; typescript_cli "$T/bin/varlatch"
widget "{\"varlatchCommand\": \"$T/bin/varlatch\"}"
lock_key=$(printf '%s/varlatch' "$(cd "$T/bin" && pwd -P)" | sha256sum | cut -d' ' -f1)
(
  exec 9>"$S/install-$lock_key.lock"
  flock -x 9
  printf 'y\n' | FAKE_LATEST=10.0.0 "$H" upgrade-cli > "$T/out" 2>&1
  echo $? > "$T/lock.rc"
)
rc=$(cat "$T/lock.rc")
check "a held per-target flock refuses the replacement (and releases automatically)" \
  "[ $rc -ne 0 ] && grep -q 'another install or update is running' '$T/out' && \"\$T/bin/varlatch\" --version | grep -q 9.9.8" "$(cat "$T/out")"
# After lock holder exits, a follow-up update succeeds with no stale lock.
printf 'y\n' | FAKE_LATEST=10.0.0 "$H" upgrade-cli > "$T/out" 2>&1; rc=$?
check "after the lock holder exits, no stale lock blocks the update" \
  "[ $rc -eq 0 ] && [ \"\$(\"\$T/bin/varlatch\" --version)\" = '$NATIVE_VERSION' ]" "$(cat "$T/out")"

new_home; mkdir -p "$T/bin"
printf '#!/bin/sh\n# installed with Homebrew\necho "varlatch 0.23.0"\n' > "$T/bin/varlatch"
chmod +x "$T/bin/varlatch"
widget "{\"varlatchCommand\": \"$T/bin/varlatch\"}"
"$H" upgrade-cli 10.0.0 > "$T/out" 2>&1; rc=$?
check "legacy Homebrew wrapper marker in #! script is recognized as Homebrew" \
  "[ $rc -ne 0 ] && grep -q 'brew upgrade varlatch' '$T/out'" "$(cat "$T/out")"

# Native binary containing the string "installed with Homebrew" is NOT misclassified.
new_home; make_native_release 10.0.0
mkdir -p "$T/bin"; cp "$T/releases/v10.0.0/varlatch-10.0.0-linux-$ARCH" "$T/bin/varlatch"
widget "{\"varlatchCommand\": \"$T/bin/varlatch\"}"
check "native ELF containing Homebrew string is still classified as release" \
  "\"\$H\" version-info | jq -e '.install == \"release\"' >/dev/null"

# P1 sudo: non-root unwritable directory refuses sudo and prints manual command.
new_home; make_native_release 10.0.0
mkdir -p "$T/ro"; cp "$T/releases/v10.0.0/varlatch-10.0.0-linux-$ARCH" "$T/ro/varlatch"
chmod 555 "$T/ro"
widget "{\"varlatchCommand\": \"$T/ro/varlatch\"}"
"$H" upgrade-cli 10.0.1 > "$T/out" 2>&1; rc=$?
chmod 755 "$T/ro"
check "native self-update refuses sudo on non-root unwritable dir and prints manual command" \
  "[ $rc -ne 0 ] && grep -q 'refusing to run sudo' '$T/out' && grep -Fq \"'$T/ro/varlatch' self-update '10.0.1'\" '$T/out'" "$(cat "$T/out")"

# P3 path with spaces: existing literal path is recognized as release, not custom.
new_home; make_native_release 10.0.0
mkdir -p "$T/my tools"; cp "$T/releases/v10.0.0/varlatch-10.0.0-linux-$ARCH" "$T/my tools/varlatch"
widget "{\"varlatchCommand\": \"$T/my tools/varlatch\"}"
check "existing literal CLI path with spaces is recognized as release" \
  "\"\$H\" version-info | jq -e '.install == \"release\" and .current == \"10.0.0\"' >/dev/null"

new_home; widget_default_cli '{}'; make_release 9.9.9
printf 'vl.example.com\ny\nn\n' | FAKE_SERVER_VERSION=9.9.8 FAKE_SUMS_STATUS=500 FAKE_LATEST=9.9.9 "$H" install-cli > "$T/out" 2>&1; rc=$?
check "install-cli treats a failed manifest fetch as a failure, not no release CLI" \
  "[ $rc -ne 0 ] && grep -q 'could not fetch SHA256SUMS' '$T/out' && ! grep -q 'has no release CLI' '$T/out' && [ ! -e '$T/.local/bin/varlatch' ]" "$(cat "$T/out")"
new_home; make_release 9.9.9; typescript_cli "$T/bin/varlatch"
widget "{\"varlatchCommand\": \"$T/bin/varlatch\"}"
FAKE_SUMS_STATUS=500 "$H" upgrade-cli 9.9.9 > "$T/out" 2>&1; rc=$?
check "upgrade-cli treats a failed manifest fetch as a failure" \
  "[ $rc -ne 0 ] && grep -q 'could not fetch SHA256SUMS' '$T/out' && \"\$T/bin/varlatch\" --version | grep -q 9.9.8" "$(cat "$T/out")"

# --------------------------------------------------------------------------
section "varlatchCommand: an argument vector, never shell text"
new_home
session https://vl.example.com false
widget "{\"varlatchCommand\": \"env FAKE_TAG=split $FAKE_CLI\"}"
"$H" verify
check "a string with arguments is split on whitespace" \
  "calls | grep -qx 'tag split' && calls | grep -qx 'cli status --probe --json'" "$(calls)"
"$H" sync-menu
check "the menu reads status through the same command" "menu_has 'has(\"varlatch.session0\")'" "$(cat "$MENU" 2>/dev/null)"
check "a command with arguments is the person's to update" "\"\$H\" version-info | jq -e '.install == \"custom\"' >/dev/null"
: > "$T/calls.log"
jq -n --arg cli "$FAKE_CLI" '{bar: {layout: {right: [{id: "varlatch", varlatchCommand: ["env", "FAKE_TAG=an array", $cli]}]}}}' \
  > "$T/.config/omarchy/shell.json"
"$H" verify
check "a JSON array is the program and its arguments, as they are" "calls | grep -qx 'tag an array'" "$(calls)"
mkdir -p "$T/my tools"; cp "$FAKE_CLI" "$T/my tools/varlatch"
widget "{\"varlatchCommand\": \"$T/my tools/varlatch\"}"
: > "$T/calls.log"; "$H" verify
check "a string naming a program with a space in its path is that program" \
  "calls | grep -qx 'cli status --probe --json'" "$(calls)"
: > "$T/calls.log"; rm -f "$MENU"; "$H" sync-menu
check "so is it in the menu's status read" "menu_has 'has(\"varlatch.session0\")'"
jq -n --arg cli "$T/my tools/varlatch" '{bar: {layout: {right: [{id: "varlatch", varlatchCommand: [$cli]}]}}}' \
  > "$T/.config/omarchy/shell.json"
: > "$T/calls.log"; "$H" verify
check "an array element with a space stays one argument" "calls | grep -qx 'cli status --probe --json'" "$(calls)"
widget "{\"varlatchCommand\": \"$FAKE_CLI;touch $T/pwned \$(touch $T/pwned2)\"}"
: > "$T/calls.log"; "$H" verify >/dev/null 2>&1 || true; "$H" sync-menu
check "shell syntax in the command is plain characters: nothing runs" \
  "[ ! -e '$T/pwned' ] && [ ! -e '$T/pwned2' ] && ! calls | grep -q 'cli status --probe'"
widget '{}'
# shellcheck disable=SC2016 # literal shell syntax, on purpose
odd='https://vl.example.com/?a=$(touch '"$T"'/pwned3)&b=`touch '"$T"'/pwned4`;c'
: > "$T/calls.log"
"$H" logout "$odd"; "$H" login "$odd"; "$H" login-device "$odd"; "$H" web "$odd"; sleep 0.2
check "a server address with shell syntax reaches the CLI as one argument" \
  "calls | grep -qxF 'cli logout --server $odd' && calls | grep -qxF 'cli login --server $odd' \
   && calls | grep -qxF 'cli login --server $odd --start --json' && calls | grep -qxF 'xdg-open $odd'" "$(calls)"
check "and runs nothing" "[ ! -e '$T/pwned3' ] && [ ! -e '$T/pwned4' ]"
jq --arg s "$odd" '.servers[0].server = $s' "$T/status.json" > "$T/s.json"; mv "$T/s.json" "$T/status.json"
widget '{"showLocalhost": "on"}'; rm -f "$MENU"; "$H" sync-menu
# shellcheck disable=SC2034 # read by check
action=$(menu_json | jq -r '.["varlatch.renew0"].action')
check "menu actions quote the address" \
  "python3 -c 'import shlex, sys; assert shlex.split(sys.argv[1])[1:] == [\"login\", sys.argv[2]]' \"\$action\" \"\$odd\"" "$action"

# --------------------------------------------------------------------------
section "browser profiles (ADR-0073)"
new_home
session https://vl.example.com false
B="$S/browser.json"
check "an older CLI: no browser choice" "\"\$H\" version-info | jq -e '.browser == false' >/dev/null"
"$H" sync-menu
check "an older CLI: no Open in rows" "menu_has '[keys[] | select(startswith(\"varlatch.openin\"))] | length == 0'"
: > "$T/calls.log"; "$H" web https://vl.example.com; sleep 0.2
check "an older CLI: links open with xdg-open, as before" \
  "calls | grep -qx 'xdg-open https://vl.example.com' && ! calls | grep -q 'cli browser'" "$(calls)"
: > "$T/calls.log"; "$H" version-info >/dev/null; "$H" web https://vl.example.com
check "the older CLI's answer is asked once" "! calls | grep -q 'cli help browser'" "$(calls)"
export FAKE_VERSION=0.58.0
: > "$T/calls.log"
check "a CLI with browser: detected" "\"\$H\" version-info | jq -e '.browser == true' >/dev/null"
check "its installations, profiles and choices are read" \
  "jq -e '.capable and .version == \"0.58.0\" and (.installations | length == 2) and (.installations[0].profiles[1] | {directory, localName, account} == {directory: \"Profile 1\", localName: \"Jeremy\", account: \"work@example.com\"}) and .servers[\"https://vl.example.com\"].source == \"system\" and .default.source == \"system\"' '$B' >/dev/null" "$(cat "$B")"
"$H" version-info >/dev/null; "$H" version-info >/dev/null
check "asked once per CLI version" "[ \"\$(calls | grep -c 'cli help browser')\" -eq 1 ]" "$(calls)"
: > "$T/calls.log"; "$H" web https://vl.example.com
check "the dashboard opens through browser open --server, the link on stdin" \
  "calls | grep -qx 'cli browser open --server https://vl.example.com --url-stdin --json' && grep -qx 'server https://vl.example.com https://vl.example.com' '$T/opened.log' && ! calls | grep -q xdg-open" "$(calls)"
"$H" open-notes 0.58.1
check "release notes open with --default" \
  "grep -qx 'default  https://github.com/varlatch/varlatch/releases/tag/v0.58.1' '$T/opened.log'" "$(cat "$T/opened.log")"
: > "$T/calls.log"; FAKE_CHOICE=notes "$H" notify-update 0.58.0 0.58.1 release
check "the update notification's Release notes too" "calls | grep -q 'cli browser open --default --url-stdin --json'" "$(calls)"
: > "$T/calls.log"; FAKE_OPENED=fallback "$H" web https://vl.example.com
check "fallback: a short notice with the reason, never the link" \
  "calls | grep notify-send | grep -q 'Opened in the default browser instead: the chosen profile is not there any more' && ! calls | grep notify-send | grep -q 'vl.example.com'" "$(calls)"
: > "$T/calls.log"; FAKE_OPENED=none "$H" web https://vl.example.com || true
check "none: the link could not be opened" \
  "calls | grep -q -- '-u critical Varlatch The link could not be opened' && ! calls | grep -q xdg-open" "$(calls)"
: > "$T/calls.log"; FAKE_OPENED=garbage "$H" web https://vl.example.com; sleep 0.2
check "no answer from the CLI: the opener as before" "calls | grep -qx 'xdg-open https://vl.example.com'" "$(calls)"

: > "$T/calls.log"; "$H" browser-choose --server https://vl.example.com chrome 'Profile 1'
check "choose a profile: browser set --server with its directory" \
  "calls | grep -qx 'cli browser set --server https://vl.example.com chrome --profile Profile 1' && jq -e '.servers[\"https://vl.example.com\"] == {install: \"chrome\", profile: \"Profile 1\"}' '$T/browser-settings.json' >/dev/null" "$(calls)"
check "the cache follows" "jq -e '.servers[\"https://vl.example.com\"] | .source == \"server\" and .profile == \"Profile 1\" and .app == false' '$B' >/dev/null" "$(cat "$B")"
check "menu: Open links in, the choice checked, the account told apart" \
  "menu_has '(.[\"varlatch.openin0\"].description == \"Chrome · Jeremy · work@example.com (Profile 1)\") and (.[\"varlatch.openin0.all.i0p1\"] | .icon == \"\\uf00c\" and .label == \"Chrome · Jeremy · work@example.com (Profile 1)\") and (.[\"varlatch.openin0.all.i0p0\"].label == \"Chrome · Jeremy · me@example.com (Default)\") and (.[\"varlatch.openin0.inherit\"].icon == \"\\uf10c\") and .[\"varlatch.openin0.app\"].label == \"App window: off\"'" "$(menu_json | jq -c 'with_entries(select(.key | startswith("varlatch.openin")))')"
check "menu: every row has a glyph" "menu_has '[to_entries[] | select(.key | startswith(\"varlatch\")) | .value.icon] | all(. != \"\")'"
# shellcheck disable=SC2034 # read by check
action=$(menu_json | jq -r '.["varlatch.openin0.all.i0p1"].action')
check "menu: the profile row's action quotes its directory" \
  "python3 -c 'import shlex, sys; assert shlex.split(sys.argv[1])[1:] == [\"browser-choose\", \"--server\", \"https://vl.example.com\", \"chrome\", \"Profile 1\"]' \"\$action\"" "$action"
"$H" browser-app --server https://vl.example.com on
check "app window on: set again with --app" "jq -e '.servers[\"https://vl.example.com\"].app == true' '$T/browser-settings.json' >/dev/null && menu_has '.[\"varlatch.openin0.app\"].label == \"App window: on\"'"
"$H" browser-choose --server https://vl.example.com chrome Default
check "another profile keeps the app window" \
  "jq -e '.servers[\"https://vl.example.com\"] == {install: \"chrome\", profile: \"Default\", app: true}' '$T/browser-settings.json' >/dev/null" "$(cat "$T/browser-settings.json")"
"$H" browser-choose --server https://vl.example.com system
check "System default: set --server ... system, no app toggle" \
  "jq -e '.servers[\"https://vl.example.com\"] == {install: \"system\"}' '$T/browser-settings.json' >/dev/null && menu_has '(.[\"varlatch.openin0.system\"].icon == \"\\uf00c\") and (has(\"varlatch.openin0.app\") | not)'"
: > "$T/calls.log"; "$H" browser-choose --server https://vl.example.com inherit
check "Inherit default: unset --server" \
  "calls | grep -qx 'cli browser unset --server https://vl.example.com' && jq -e '.servers == {}' '$T/browser-settings.json' >/dev/null && menu_has '.[\"varlatch.openin0.inherit\"].icon == \"\\uf00c\"'"
"$H" browser-choose --default chromium Default
check "the default choice: set --default" \
  "jq -e '.default == {install: \"chromium\", profile: \"Default\"}' '$T/browser-settings.json' >/dev/null && menu_has '(.[\"varlatch.openindefault\"].description | startswith(\"Chromium · Personal (Default)\")) and (.[\"varlatch.openin0\"].description == \"Inherit default: Chromium · Personal (Default)\")'" "$(menu_json | jq -c '.["varlatch.openindefault"], .["varlatch.openin0"]')"
: > "$T/calls.log"; "$H" browser-choose --default system
check "the default back to the system's: unset --default" \
  "calls | grep -qx 'cli browser unset --default' && jq -e 'has(\"default\") | not' '$T/browser-settings.json' >/dev/null"
: > "$T/calls.log"
"$H" browser-choose --server https://vl.example.com chrome '../Default' && rc=0 || rc=$?
"$H" browser-choose --server https://vl.example.com 'chrome --app' && rc2=0 || rc2=$?
check "a directory or browser of another form is refused before the CLI" \
  "[ $rc -eq 64 ] && [ $rc2 -eq 64 ] && ! calls | grep -q 'cli browser set'" "$(calls)"
: > "$T/calls.log"; FAKE_SET_FAIL="chrome has no usable profile by that directory" "$H" browser-choose --server https://vl.example.com chrome 'Profile 9'
check "a refused choice says why" "calls | grep -q 'Could not change the browser: varlatch browser set: chrome has no usable profile'" "$(calls)"
jq -n '{version: 1, installations: [{install: "chrome", profiles: [{directory: "../x", localName: "a"}, {directory: "Profile 2", localName: "<b>b</b>", account: "x@example.com"}]}, {install: "evil;rm", profiles: []}]}' \
  > "$T/browser-list.json"
"$H" browser-info
check "the cache keeps only directories and browsers of the CLI's forms" \
  "jq -e '.installations == [{install: \"chrome\", profiles: [{directory: \"Profile 2\", localName: \"<b>b</b>\", account: \"x@example.com\"}]}]' '$B' >/dev/null" "$(cat "$B")"
rm -f "$T/browser-list.json"; "$H" browser-info
session https://vl.example.com false
jq '.servers += [.servers[0] | .server = "https://two.example.com"]' "$T/status.json" > "$T/s.json"; mv "$T/s.json" "$T/status.json"
"$H" sync-menu
for _ in $(seq 1 50); do jq -e '.servers | has("https://two.example.com")' "$B" >/dev/null 2>&1 && break; sleep 0.1; done
for _ in $(seq 1 50); do menu_has 'has("varlatch.openin1")' && break; sleep 0.1; done
check "a new server's choice is read once, then the menu has it" \
  "jq -e '.servers | has(\"https://two.example.com\")' '$B' >/dev/null && menu_has '(.[\"varlatch.openin1\"].label == \"Open two.example.com in\")'" "$(cat "$B")"
export FAKE_VERSION=0.57.0
"$H" version-info >/dev/null; "$H" sync-menu
check "back to a CLI without browser: the choice hides again" \
  "jq -e '.capable == false' '$B' >/dev/null && menu_has '[keys[] | select(startswith(\"varlatch.openin\"))] | length == 0'"
export FAKE_VERSION=0.58.0
"$H" version-info >/dev/null

section "the sign-in link stays out of files and arguments (ADR-0073 Decision 11)"
REAL_JQ=$(command -v jq)
printf '#!/bin/sh\nprintf "%%s\\n" "jq $*" >> "$HOME/argv.log"\nexec "%s" "$@"\n' "$REAL_JQ" > "$T/stub/jq"; chmod +x "$T/stub/jq"
mkdir -p "$T/tmp"; : > "$T/calls.log"; : > "$T/opened.log"
TMPDIR="$T/tmp" FAKE_LOGIN_SLEEP=2 "$H" login https://vl.example.com & helper=$!
check "the pending record has the link" "wait_for '.url | test(\"callback=\")'" "$(cat "$L" 2>/dev/null)"
check "the pending record is yours only" "[ \"\$(stat -c %a '$L')\" = 600 ]"
check "while it waits, no temporary file holds the link" \
  "[ -z \"\$(grep -rl NONCE4711 '$T/tmp' 2>/dev/null)\" ] && [ -z \"\$(ls -A '$T/tmp')\" ]" "$(ls -A "$T/tmp")"
TMPDIR="$T/tmp" "$H" login-open
TMPDIR="$T/tmp" "$H" login-open --system
check "open link: browser open --server, the link on stdin" \
  "grep -q '^server https://vl.example.com https://vl.example.com/enroll?callback=.*NONCE4711' '$T/opened.log'" "$(cat "$T/opened.log")"
check "open in default browser: browser open --system" \
  "grep -q '^system  https://vl.example.com/enroll?callback=.*NONCE4711' '$T/opened.log'" "$(cat "$T/opened.log")"
TMPDIR="$T/tmp" "$H" login https://vl.example.com
check "a second log in opens the pending link again" "[ \"\$(grep -c NONCE4711 '$T/opened.log')\" -eq 3 ]"
wait "$helper"
TMPDIR="$T/tmp" FAKE_LOGIN_RC=1 FAKE_VERSION=0.58.0 FAKE_CHOICE='' "$H" login https://vl.example.com
check "never in a process argument of the plugin's (the CLI, jq, notify-send)" \
  "grep -q '^jq -Rs' '$T/argv.log' && ! grep -q NONCE4711 '$T/argv.log' && ! grep -q NONCE4711 '$T/calls.log'" "$(grep NONCE4711 "$T/argv.log" "$T/calls.log")"
check "never in a file: no temporary log, nothing left but the private record" \
  "[ -z \"\$(ls -A '$T/tmp')\" ] && [ -z \"\$(grep -rl NONCE4711 '$T' --exclude=opened.log)\" ]" "$(ls -A "$T/tmp"; grep -rl NONCE4711 "$T" --exclude=opened.log)"
check "a failed sign-in's notice leaves the link out" \
  "calls | grep -q 'Sign-in to vl.example.com failed: .*no passkey' && ! calls | grep -q enroll" "$(calls | grep failed)"
rm -f "$T/stub/jq"
unset FAKE_VERSION

# --------------------------------------------------------------------------
section "avatars, the picker's order, hidden profiles (ADR-0073 Amendment 2)"
new_home
session https://vl.example.com false
B="$S/browser.json"; HID="$S/hidden.json"
PIC="$T/.config/google-chrome/Profile 1/Google Profile Picture.png"
mkdir -p "$(dirname "$PIC")"
printf '\x89PNG\r\n\x1a\n' > "$PIC"; head -c 100 /dev/zero >> "$PIC"
export FAKE_VERSION=0.58.0
"$H" version-info >/dev/null
check "the cache keeps a picture's path and the colors, as #rrggbb" \
  "jq -e --arg pic \"\$PIC\" '(.installations[0].profiles[1] | .avatar == \$pic and .color == \"#fbbc04\") and .installations[0].profiles[0].color == \"#1a73e8\" and (.installations[0].profiles[0] | has(\"avatar\") | not) and (.installations[1].profiles[0] | has(\"avatar\") or has(\"color\") | not)' '$B' >/dev/null" "$(cat "$B")"
check "the cache is yours only" "[ \"\$(stat -c %a '$B')\" = 600 ]"
FAKE_NO_AVATARS=1 "$H" browser-info
check "an older CLI without pictures: no avatar or color, letters then" \
  "jq -e '[.installations[].profiles[] | has(\"avatar\") or has(\"color\")] | any | not' '$B' >/dev/null" "$(cat "$B")"
jq -n --arg home "$T" '{version: 1, installations: [{install: "chrome", profiles: [
    {directory: "Default", localName: "a", avatar: "relative/Google Profile Picture.png", color: "red"},
    {directory: "Profile 1", localName: "b", avatar: ($home + "/x/Other.png"), color: "#12345"},
    {directory: "Profile 2", localName: "c", avatar: ($home + "/x\nGoogle Profile Picture.png"), color: 255},
    {directory: "Profile 3", localName: "d", avatar: 7, color: "#ABCDEF"}]}]}' > "$T/browser-list.json"
"$H" browser-info
check "odd pictures and colors are left out" \
  "jq -e '[.installations[0].profiles[] | has(\"avatar\")] == [false, false, false, false] and [.installations[0].profiles[] | .color] == [null, null, null, \"#abcdef\"]' '$B' >/dev/null" "$(cat "$B")"
rm -f "$T/browser-list.json"
EPIC="$T/.config/microsoft-edge/Default/Edge Profile Picture.png"
mkdir -p "$(dirname "$EPIC")"; printf '\x89PNG\r\n\x1a\n' > "$EPIC"
jq -n --arg pic "$EPIC" '{version: 1, installations: [{install: "edge", profiles: [
    {directory: "Default", localName: "e", avatar: $pic}]}]}' > "$T/browser-list.json"
"$H" browser-info
check "Edge's picture name is kept and passes the load check" \
  "jq -e --arg pic \"\$EPIC\" '.installations[0].profiles[0].avatar == \$pic' '$B' >/dev/null && \"\$H\" avatar-check | jq -e --arg pic \"\$EPIC\" '. == {(\$pic): true}' >/dev/null" "$(cat "$B"; "$H" avatar-check)"
rm -f "$T/browser-list.json"
REAL_JQ=$(command -v jq)
printf '#!/bin/sh\nprintf "%%s\\n" "jq $*" >> "$HOME/argv.log"\nexec "%s" "$@"\n' "$REAL_JQ" > "$T/stub/jq"; chmod +x "$T/stub/jq"
jq -n '[{install: "chrome", directory: "Profile 9"}]' > "$HID"
"$H" browser-info; "$H" browser-hide chromium Default; "$H" sync-menu; "$H" avatar-check >/dev/null
check "names, accounts and picture paths never reach a jq argument" \
  "grep -q '^jq ' '$T/argv.log' && ! grep -qE 'me@example|work@example|Jeremy|Personal|google-chrome/Profile' '$T/argv.log'" "$(grep -E 'me@example|work@example|Jeremy|Personal|Picture' "$T/argv.log")"
rm -f "$T/stub/jq" "$HID"; "$H" browser-info

section "the load check before a picture is loaded (avatar-check)"
check "a regular PNG named Google Profile Picture.png passes" \
  "\"\$H\" avatar-check | jq -e --arg pic \"\$PIC\" '. == {(\$pic): true}' >/dev/null" "$("$H" avatar-check)"
mv "$PIC" "$PIC.real"; ln -s "$PIC.real" "$PIC"
check "a symlink does not" "\"\$H\" avatar-check | jq -e '. == {}' >/dev/null" "$("$H" avatar-check)"
rm -f "$PIC"; head -c $((1024 * 1024 + 1)) /dev/zero > "$PIC"
check "over 1 MiB does not" "\"\$H\" avatar-check | jq -e '. == {}' >/dev/null"
rm -f "$PIC"; head -c $((1024 * 1024)) /dev/zero > "$PIC"
check "exactly 1 MiB does" "\"\$H\" avatar-check | jq -e 'length == 1' >/dev/null"
rm -f "$PIC"; mkdir "$PIC"
check "a directory does not" "\"\$H\" avatar-check | jq -e '. == {}' >/dev/null"
rmdir "$PIC"
check "a missing file does not, and nothing is printed elsewhere" \
  "[ \"\$(\"\$H\" avatar-check 2>&1)\" = '{}' ]"
mv "$PIC.real" "$PIC"
: > "$T/calls.log"; "$H" avatar-check >/dev/null
check "the check runs no CLI and passes no path as an argument" "[ ! -s '$T/calls.log' ]" "$(calls)"

section "the picker's order and storing"
"$H" sync-menu
check "menu order: inherit, system, in use, All profiles…, app window last" \
  "menu_json | jq -e '[keys_unsorted[] | select(startswith(\"varlatch.openin0.\")) | select(test(\"^varlatch\\\\.openin0\\\\.[^.]+\$\"))] == [\"varlatch.openin0.inherit\", \"varlatch.openin0.system\", \"varlatch.openin0.all\"]' >/dev/null" \
  "$(menu_json | jq -c '[keys_unsorted[] | select(startswith("varlatch.openin0."))]')"
check "All profiles… lists every profile, then each browser's last used profile" \
  "menu_json | jq -e '[keys_unsorted[] | select(startswith(\"varlatch.openin0.all.\"))] == [\"varlatch.openin0.all.i0p0\", \"varlatch.openin0.all.i0p1\", \"varlatch.openin0.all.i0\", \"varlatch.openin0.all.i1p0\", \"varlatch.openin0.all.i1\"]' >/dev/null && menu_has '.[\"varlatch.openin0.all.i0\"].label == \"Chrome · last used profile\"'"
"$H" browser-choose --default chrome 'Profile 1'
"$H" browser-app --default on
: > "$T/calls.log"; "$H" browser-choose --server https://vl.example.com chrome Default
check "a server's first pick stores no --app, even with the default's set" \
  "calls | grep -qx 'cli browser set --server https://vl.example.com chrome --profile Default'" "$(calls)"
check "in use: the default and the server's choice, then All profiles…, then the app window" \
  "menu_json | jq -e '[keys_unsorted[] | select(test(\"^varlatch\\\\.openin0\\\\.[^.]+\$\"))] == [\"varlatch.openin0.inherit\", \"varlatch.openin0.system\", \"varlatch.openin0.u0\", \"varlatch.openin0.u1\", \"varlatch.openin0.all\", \"varlatch.openin0.app\"]' >/dev/null && menu_has '(.[\"varlatch.openin0.u0\"].label == \"Chrome · Jeremy · work@example.com (Profile 1)\") and (.[\"varlatch.openin0.u1\"] | .label == \"Chrome · Jeremy · me@example.com (Default)\" and .icon == \"\\uf00c\")'" \
  "$(menu_json | jq -c '[keys_unsorted[] | select(startswith("varlatch.openin0."))]')"
"$H" browser-choose --server https://vl.example.com chrome 'Profile 1'
check "in use is deduplicated on installation and directory" \
  "menu_has '(has(\"varlatch.openin0.u0\")) and (has(\"varlatch.openin0.u1\") | not) and .[\"varlatch.openin0.u0\"].icon == \"\\uf00c\"'"
: > "$T/calls.log"; "$H" browser-choose --server https://vl.example.com chrome
check "an installation without a profile: set without --profile" \
  "calls | grep -qx 'cli browser set --server https://vl.example.com chrome' && jq -e '.servers[\"https://vl.example.com\"] == {install: \"chrome\"}' '$T/browser-settings.json' >/dev/null" "$(calls)"
check "it is in use as one row, last used profile, marked" \
  "menu_has '(.[\"varlatch.openin0.u1\"] | .label == \"Chrome · last used profile\" and .icon == \"\\uf00c\") and (.[\"varlatch.openin0.all.i0\"].icon == \"\\uf00c\") and .[\"varlatch.openin0.app\"].label == \"App window: off\"'" \
  "$(menu_json | jq -c 'with_entries(select(.key | startswith("varlatch.openin0.")))')"
: > "$T/calls.log"; "$H" browser-app --server https://vl.example.com on
check "the app window switch on it: set again with --app and no --profile" \
  "calls | grep -qx 'cli browser set --server https://vl.example.com chrome --app'" "$(calls)"
: > "$T/calls.log"; "$H" browser-choose --server https://vl.example.com chromium Default
check "picking another row keeps the edited choice's app flag" \
  "calls | grep -qx 'cli browser set --server https://vl.example.com chromium --profile Default --app'" "$(calls)"
"$H" browser-choose --server https://vl.example.com inherit
"$H" browser-choose --default system

section "hidden profiles"
: > "$T/calls.log"; "$H" browser-hide chrome Default
check "Hide keeps the pair, never a path, in the plugin's private state" \
  "jq -e '. == [{install: \"chrome\", directory: \"Default\"}]' '$HID' >/dev/null && [ \"\$(stat -c %a '$HID')\" = 600 ] && ! calls | grep -q 'cli browser set'" "$(cat "$HID" 2>/dev/null)"
check "the CLI's settings are unchanged" "! grep -q Default '$T/browser-settings.json'" "$(cat "$T/browser-settings.json")"
check "hidden profiles leave the menu's full list" \
  "menu_has '(has(\"varlatch.openin0.all.i0p0\") | not) and has(\"varlatch.openin0.all.i0p1\") and (has(\"varlatch.openindefault.all.i0p0\") | not)'"
"$H" browser-hide chrome Default
check "hiding twice keeps one pair" "jq -e 'length == 1' '$HID' >/dev/null"
"$H" browser-choose --server https://vl.example.com chrome Default
check "a choice in use is never hidden from the in-use part" \
  "menu_has '(.[\"varlatch.openin0.u0\"] | .label == \"Chrome · Jeremy · me@example.com (Default)\" and .icon == \"\\uf00c\") and (has(\"varlatch.openin0.all.i0p0\") | not)'"
"$H" browser-choose --server https://vl.example.com inherit
"$H" browser-hide chrome 'Profile 1'; "$H" browser-unhide chrome 'Profile 1'
check "Unhide brings it back" "jq -e '. == [{install: \"chrome\", directory: \"Default\"}]' '$HID' >/dev/null && menu_has 'has(\"varlatch.openin0.all.i0p1\")'"
"$H" browser-hide chrome '../Default' && rc=0 || rc=$?
"$H" browser-hide 'chrome x' Default && rc2=0 || rc2=$?
check "other forms are refused" "[ $rc -eq 64 ] && [ $rc2 -eq 64 ] && jq -e 'length == 1' '$HID' >/dev/null"
"$H" browser-hide chromium Default
jq -n '[{install: "chrome", directory: "Default"}, {install: "chromium", directory: "Default"}, {install: "edge", directory: "Profile 4"}]' > "$HID"
FAKE_LIST_FAIL="cannot read" "$H" browser-info
check "a failed list drops no hidden pair" "jq -e 'length == 3' '$HID' >/dev/null" "$(cat "$HID")"
printf 'not json\n' > "$T/browser-list.json"; "$H" browser-info
check "nor does a list that is not JSON" "jq -e 'length == 3' '$HID' >/dev/null" "$(cat "$HID")"
jq -n '{version: 1, installations: [{install: "chrome", profiles: [{directory: "Profile 1", localName: "x"}]}, {install: "chromium", profiles: []}]}' > "$T/browser-list.json"
"$H" browser-info
check "a successful list drops only a pair its installation no longer has" \
  "jq -e '. == [{install: \"chromium\", directory: \"Default\"}, {install: \"edge\", directory: \"Profile 4\"}]' '$HID' >/dev/null" "$(cat "$HID")"
rm -f "$T/browser-list.json"; "$H" browser-info
check "a missing installation or an empty profile list changes nothing" "jq -e 'length == 2' '$HID' >/dev/null" "$(cat "$HID")"
: > "$T/calls.log"; FAKE_OPENED=fallback "$H" web https://vl.example.com
check "the fallback notice points at the row's picture" \
  "calls | grep notify-send | grep -q 'Choose again from the server.s picture in the Varlatch panel'" "$(calls)"
unset FAKE_VERSION

# --------------------------------------------------------------------------
section "remote renewal (ADR-0074): capability and older CLIs"
new_home
R="$S/renewal.json"
RR_ON='{"enrolled":true,"pending":null,"lastOutcome":null,"retryAfter":null,"chainEndPending":false}'
PENDING='{"requestedAt":"2099-01-01T00:00:00Z","expiresAt":"2099-01-01T00:10:00Z","url":"https://vl.example.com/me/renewals/rr_1"}'
# status.json with one session: <expired> <expiring> <remoteRenewal or null> [expiresAt]
rr_status() {
  jq -n --argjson e "$1" --argjson g "$2" --argjson rr "$3" --arg x "${4:-}" '{version: 1, repo: null, servers: [{
    server: "https://vl.example.com", name: null, issuedAt: "2026-10-07T06:00:00Z",
    expiresAt: (if $x != "" then $x elif $e then "2026-10-07T07:00:00Z" else "2099-01-01T00:00:00Z" end),
    credentialId: "crd_1", expired: $e, expiring: $g} + (if $rr == null then {} else {remoteRenewal: $rr} end)]}' > "$T/status.json"
}
rr_field() { jq -c ".servers[0].remoteRenewal$1" "$T/status.json"; }
result() { jq -r ".servers[\"https://vl.example.com\"].result$1" "$R" 2>/dev/null; }
renews() { grep -c '^cli session renew --remote --server https://vl.example.com --wait --json$' "$T/calls.log" 2>/dev/null || true; }
wait_run() { # <kind>
  for _ in $(seq 1 50); do
    jq -e --arg k "$1" '.servers["https://vl.example.com"].run.kind == $k' "$R" >/dev/null 2>&1 && return 0; sleep 0.1
  done
  return 1
}
SRV=https://vl.example.com

export FAKE_VERSION=0.58.0
rr_status false true "$RR_ON"
: > "$T/calls.log"
"$H" renew-remote "$SRV" --auto; "$H" renew-remote "$SRV" --resume
check "an older CLI: no automatic run, nothing asked" "! calls | grep -q 'cli session'" "$(calls)"
"$H" renew-remote "$SRV"
check "an older CLI: ask on phone says it needs a newer CLI" "calls | grep -q 'notify-send.*needs a newer Varlatch CLI' && ! calls | grep -q 'cli session renew'" "$(calls)"
check "version-info says no remote renewal" "\"\$H\" version-info | jq -e '.remoteRenewal == false' >/dev/null"
"$H" sync-menu
check "an older CLI: no remote renewal entries in the menu" \
  "! menu_json | jq -e 'keys | any(test(\"^varlatch\\\\.rr\"))' >/dev/null" "$(menu_json | jq -c keys)"
export FAKE_VERSION=0.59.0
: > "$T/calls.log"
check "a CLI with session renew --remote: version-info says so" "\"\$H\" version-info | jq -e '.remoteRenewal == true' >/dev/null"
check "and that it has --cancel" "\"\$H\" version-info | jq -e '.remoteRenewalCancel == true' >/dev/null"
"$H" version-info >/dev/null
check "asked once per CLI version (help session)" "[ \"\$(calls | grep -c '^cli help session')\" = 1 ]" "$(calls)"

section "remote renewal: automatic runs"
rr_status false true null
: > "$T/calls.log"
"$H" renew-remote "$SRV" --auto; "$H" renew-remote "$SRV" --resume
check "no remoteRenewal in status = not enrolled, nothing pending: no run" "! calls | grep -q 'cli session renew'" "$(calls)"
rr_status false false "$RR_ON"
"$H" renew-remote "$SRV" --auto
check "enrolled but not expiring: no run" "! calls | grep -q 'cli session renew'" "$(calls)"
rr_status false true "$RR_ON"
FAKE_RENEW=deny "$H" renew-remote "$SRV" --auto
check "expiring and enrolled, no answer recorded: one run, with --wait --json" "[ \"\$(renews)\" = 1 ]" "$(calls)"
check "the denial is recorded for this credential, in plain words" \
  "[ \"\$(result .text)\" = 'Denied on the other device' ] && [ \"\$(result .code)\" = 77 ] && [ \"\$(result .credentialId)\" = crd_1 ] && [ \"\$(result .run)\" = null ]" "$(cat "$R")"
check "and notified as such" "calls | grep -q 'notify-send -a Varlatch -u critical Varlatch Remote renewal for vl.example.com: Denied on the other device.'" "$(calls)"
check "the CLI's journal holds the outcome (lastOutcome)" "[ \"\$(rr_field .lastOutcome)\" = '\"denied\"' ]"
"$H" renew-remote "$SRV" --auto; "$H" renew-remote "$SRV" --auto
check "after an answer for this credential: never again on its own" "[ \"\$(renews)\" = 1 ]" "$(calls)"
rr_status true false "$RR_ON" "$(date -u -d '-2 hours' +%Y-%m-%dT%H:%M:%S.000Z)"
: > "$T/calls.log"; FAKE_RENEW=approve "$H" renew-remote "$SRV" --auto
check "expired less than 24 hours ago: asks" "[ \"\$(renews)\" = 1 ] && [ \"\$(result .outcome)\" = approved ]" "$(calls)"
check "approved: notified, recorded" "calls | grep -q 'notify-send -a Varlatch Varlatch Renewed your session on vl.example.com from another device.'" "$(calls)"
rr_status true false "$RR_ON" "$(date -u -d '-25 hours' +%Y-%m-%dT%H:%M:%SZ)"
: > "$T/calls.log"; "$H" renew-remote "$SRV" --auto
check "expired over 24 hours ago: does not ask" "[ \"\$(renews)\" = 0 ]" "$(calls)"
rr_status false true "$(jq -c '.chainEndPending = true' <<<"$RR_ON")"
"$H" renew-remote "$SRV" --auto
check "an earlier chain still being ended: does not ask" "[ \"\$(renews)\" = 0 ]" "$(calls)"
rr_status false false "$(jq -c --argjson p "$PENDING" '.pending = $p' <<<"$RR_ON")"
: > "$T/calls.log"; FAKE_RENEW=approve "$H" renew-remote "$SRV" --resume
check "start-up with a waiting request: resumes it (whatever the expiry)" "[ \"\$(renews)\" = 1 ] && [ \"\$(result .outcome)\" = approved ]" "$(calls)"
: > "$T/calls.log"; "$H" renew-remote "$SRV" --resume
check "start-up with nothing waiting: nothing" "[ \"\$(renews)\" = 0 ]" "$(calls)"

section "remote renewal: one run at a time, waiting, cancel"
rr_status false true "$RR_ON"
rm -f "$R"; : > "$T/calls.log"
FAKE_RENEW=hang "$H" renew-remote "$SRV" --auto & bg=$!
wait_run renew
check "the waiting run is recorded with its process, no token" \
  "jq -e '.servers[\"https://vl.example.com\"].run | .kind == \"renew\" and (.pid | type) == \"number\"' '$R' >/dev/null && ! grep -qi token '$R'" "$(cat "$R")"
for _ in $(seq 1 30); do [ "$(rr_field .pending.url)" != null ] && break; sleep 0.1; done
"$H" renew-remote "$SRV" --auto; "$H" renew-remote "$SRV" --resume; "$H" renew-remote "$SRV"
check "no second concurrent run for the server" "[ \"\$(calls | grep -c '^renew-started')\" = 1 ]" "$(calls)"
check "ask on phone while one waits says so" "calls | grep -q 'already under way'" "$(calls)"
: > "$T/opened.log"; "$H" renewal-open "$SRV"
check "clicking the waiting row opens the request page in the server's profile, from stdin" \
  "grep -qx 'server https://vl.example.com https://vl.example.com/me/renewals/rr_1' '$T/opened.log' && calls | grep -qx 'cli browser open --server https://vl.example.com --url-stdin --json'" "$(calls; cat "$T/opened.log")"
: > "$T/calls.log"; "$H" renew-cancel "$SRV"
for _ in $(seq 1 50); do kill -0 "$bg" 2>/dev/null || break; sleep 0.1; done
check "cancel stops the waiting run first" "! kill -0 $bg 2>/dev/null"
check "then runs session renew --remote --cancel" "calls | grep -qx 'cli session renew --remote --cancel --server https://vl.example.com --json'" "$(calls)"
check "and shows the cancelled outcome" "[ \"\$(result .text)\" = 'Request cancelled' ] && [ \"\$(result .code)\" = 81 ] && [ \"\$(result .run)\" = null ] && [ \"\$(rr_field .lastOutcome)\" = '\"cancelled\"' ]" "$(cat "$R")"
check "the stopped run says nothing of its own" "[ \"\$(calls | grep -c 'notify-send')\" = 1 ]" "$(calls)"
wait "$bg" 2>/dev/null
rr_status false true "$RR_ON"
: > "$T/calls.log"; "$H" renew-cancel "$SRV"
check "cancel with nothing waiting (outcome none, exit 0): clears waiting row, never an error" \
  "jq -e '.servers[\"https://vl.example.com\"] | (has(\"run\") | not) and (has(\"result\") | not)' '$R' >/dev/null && ! calls | grep -q 'notify-send'" "$(cat "$R"; calls)"
renewal_dead() { jq --argjson p 999999 '.servers["https://vl.example.com"].run = {kind: "renew", pid: $p, boot: "x"}' "$R" > "$R.new" && mv "$R.new" "$R"; }
renewal_dead; "$H" renewal-check
check "renewal-check forgets a run whose process is gone" "jq -e '.servers[\"https://vl.example.com\"] | has(\"run\") | not' '$R' >/dev/null" "$(cat "$R")"
sleep 30 & other=$!
jq --argjson p "$other" --arg b "$BOOT" '.servers["https://vl.example.com"].run = {kind: "renew", pid: $p, boot: $b}' "$R" > "$R.new" && mv "$R.new" "$R"
"$H" renewal-check
check "a recorded pid now used by another process is not the run" \
  "jq -e '.servers[\"https://vl.example.com\"] | has(\"run\") | not' '$R' >/dev/null" "$(cat "$R")"
jq --argjson p "$other" --arg b "$BOOT" '.servers["https://vl.example.com"].run = {kind: "renew", pid: $p, boot: $b}' "$R" > "$R.new" && mv "$R.new" "$R"
"$H" renew-cancel "$SRV"
check "and cancel never signals it" "kill -0 $other 2>/dev/null"
kill "$other" 2>/dev/null; wait "$other" 2>/dev/null
rr_status false true "$RR_ON"; rm -f "$R"; : > "$T/calls.log"
FAKE_RENEW=hang "$H" renew-remote "$SRV" --auto & bg=$!
wait_run renew
wait_pid=$(jq -r '.servers["https://vl.example.com"].run.pid' "$R")
"$H" renewal-disable "$SRV"; dis_rc=$?
for _ in $(seq 1 20); do kill -0 "$bg" 2>/dev/null || break; sleep 0.1; done
wait_alive=no; kill -0 "$wait_pid" 2>/dev/null && wait_alive=yes
bg_alive=no; kill -0 "$bg" 2>/dev/null && bg_alive=yes
kill -TERM -- "-$wait_pid" "$wait_pid" "$bg" 2>/dev/null || true
wait "$bg" 2>/dev/null || true
exit_line=$(grep -n "^renew-exited $SRV $wait_pid\$" "$T/calls.log" | head -n1 | cut -d: -f1)
dis_line=$(grep -n '^cli session remote-renewal disable ' "$T/calls.log" | head -n1 | cut -d: -f1)
check "Disable stops running --wait child strictly before disable CLI starts" \
  "[ $dis_rc -eq 0 ] && [ '$wait_alive' = no ] && [ '$bg_alive' = no ] && [ -n '$exit_line' ] && [ -n '$dis_line' ] && [ '$exit_line' -lt '$dis_line' ] && jq -e '.servers[\"https://vl.example.com\"] | (has(\"run\") | not) and .result.kind == \"disable\"' '$R' >/dev/null" "rc=$dis_rc wait_pid=$wait_pid wait_alive=$wait_alive bg_alive=$bg_alive exit_line=$exit_line dis_line=$dis_line; $(calls; cat "$R")"

rr_status false true "$RR_ON"; rm -f "$R"; : > "$T/calls.log"
FAKE_RENEW=hang "$H" renew-remote "$SRV" --auto & bg=$!
wait_run renew
wait_pid=$(jq -r '.servers["https://vl.example.com"].run.pid' "$R")
FAKE_ENABLE=confirmed "$H" renewal-enable "$SRV"; en_rc=$?
for _ in $(seq 1 20); do kill -0 "$bg" 2>/dev/null || break; sleep 0.1; done
wait_alive=no; kill -0 "$wait_pid" 2>/dev/null && wait_alive=yes
bg_alive=no; kill -0 "$bg" 2>/dev/null && bg_alive=yes
kill -TERM -- "-$wait_pid" "$wait_pid" "$bg" 2>/dev/null || true
wait "$bg" 2>/dev/null || true
exit_line=$(grep -n "^renew-exited $SRV $wait_pid\$" "$T/calls.log" | head -n1 | cut -d: -f1)
en_line=$(grep -n '^cli session remote-renewal enable ' "$T/calls.log" | head -n1 | cut -d: -f1)
check "Enable stops running --wait child strictly before enable CLI starts" \
  "[ $en_rc -eq 0 ] && [ '$wait_alive' = no ] && [ '$bg_alive' = no ] && [ -n '$exit_line' ] && [ -n '$en_line' ] && [ '$exit_line' -lt '$en_line' ] && jq -e '.servers[\"https://vl.example.com\"] | (has(\"run\") | not) and .result.kind == \"enable\"' '$R' >/dev/null" "rc=$en_rc wait_pid=$wait_pid wait_alive=$wait_alive bg_alive=$bg_alive exit_line=$exit_line en_line=$en_line; $(calls; cat "$R")"

rr_status false true "$RR_ON"; rm -f "$R"; : > "$T/calls.log"
FAKE_RENEW=hang "$H" renew-remote "$SRV" --auto & bg=$!
wait_run renew
wait_pid=$(jq -r '.servers["https://vl.example.com"].run.pid' "$R")
"$H" renewal-cleanup; cl_rc=$?
for _ in $(seq 1 20); do kill -0 "$bg" 2>/dev/null || break; sleep 0.1; done
wait_alive=no; kill -0 "$wait_pid" 2>/dev/null && wait_alive=yes
bg_alive=no; kill -0 "$bg" 2>/dev/null && bg_alive=yes
kill -TERM -- "-$wait_pid" "$wait_pid" "$bg" 2>/dev/null || true
wait "$bg" 2>/dev/null || true
exit_line=$(grep -n "^renew-exited $SRV $wait_pid\$" "$T/calls.log" | head -n1 | cut -d: -f1)
cl_line=$(grep -n '^cli session cleanup ' "$T/calls.log" | head -n1 | cut -d: -f1)
check "Cleanup stops running --wait child strictly before cleanup CLI starts" \
  "[ $cl_rc -eq 0 ] && [ '$wait_alive' = no ] && [ '$bg_alive' = no ] && [ -n '$exit_line' ] && [ -n '$cl_line' ] && [ '$exit_line' -lt '$cl_line' ] && jq -e '.servers[\"https://vl.example.com\"] | has(\"run\") | not' '$R' >/dev/null" "rc=$cl_rc wait_pid=$wait_pid wait_alive=$wait_alive bg_alive=$bg_alive exit_line=$exit_line cl_line=$cl_line; $(calls; cat "$R")"

section "remote renewal: ask on phone and retryAfter"
rr_status false false "$(jq -c '.lastOutcome = "refused" | .retryAfter = "2099-01-01T01:00:00Z"' <<<"$RR_ON")"
: > "$T/calls.log"; "$H" renew-remote "$SRV"
check "before retryAfter: not asked, the time is shown" "[ \"\$(renews)\" = 0 ] && calls | grep -q 'You can ask again for vl.example.com after '" "$(calls)"
"$H" sync-menu
check "the menu's ask on phone shows the time" "menu_has '.[\"varlatch.rrask0\"].description | test(\"after \")'" "$(menu_json | jq -c 'with_entries(select(.key | startswith("varlatch.rr")))')"
for can in true false; do
  rr_status false true "$(jq -c --argjson can "$can" '.canAsk = $can' <<<"$RR_ON")"; "$H" sync-menu
  check "session ended, the server says canAsk $can: in the menu only when it can" "menu_has 'has(\"varlatch.rrask0\") == $can'" "$(menu_json | jq -c 'with_entries(select(.key | startswith("varlatch.rr")))')"
done
rr_status false false "$(jq -c '.lastOutcome = "denied" | .retryAfter = "2020-01-01T00:00:00Z"' <<<"$RR_ON")"
: > "$T/calls.log"; FAKE_RENEW=approve "$H" renew-remote "$SRV"
check "after retryAfter, or after any answer by hand: asks" "[ \"\$(renews)\" = 1 ]" "$(calls)"

section "remote renewal: each outcome in plain words"
outcome_case() { # <FAKE_RENEW> <code> <words>
  rr_status false true "$RR_ON"; rm -f "$R"
  FAKE_RENEW=$1 "$H" renew-remote "$SRV"
  # shellcheck disable=SC2034 # read by check's eval
  WANT=$3
  check "$1: exit $2, \"$3\"" "[ \"\$(result .code)\" = '$2' ] && [ \"\$(result .text)\" = \"\$WANT\" ]" "$(cat "$R")"
}
outcome_case approve 0 "Renewed from another device"
outcome_case deny 77 "Denied on the other device"
outcome_case expire 80 "The request expired before anyone answered"
outcome_case cancelled 81 "Request cancelled"
outcome_case refuse-blocked 79 "Refused: blocked by the server's admin"
outcome_case lapsed 79 "The approved session expired unused; sign in again"
outcome_case chain-ended 79 "Remote renewal ended; sign in again"
outcome_case not-enrolled 79 "Not enrolled for remote renewal"
outcome_case pending 75 "Still waiting for approval; the request stays open"
outcome_case unreachable 69 "Server unreachable; the request is kept"
outcome_case crash 3 "varlatch: the remote renewal journal could not be read (permission denied)"
rr_status false true "$RR_ON"; rm -f "$R"
FAKE_RENEW=refuse-cooldown "$H" renew-remote "$SRV"
check "refused with retryAfter: the rule and the time" \
  "result .text | grep -qE '^Refused: a request was denied in the last hour; ask again after .+' && [ \"\$(rr_field .retryAfter)\" = '\"2099-01-01T01:00:00Z\"' ] && [ \"\$(result .retryAfter)\" = null ]" "$(cat "$R")"
rr_status false true "$RR_ON"; rm -f "$R"
FAKE_AGENT_RUN=1 "$H" renew-remote "$SRV"
check "inside an agent-safe run (exit 78)" "[ \"\$(result .text)\" = 'Not available inside an agent-safe run' ]" "$(cat "$R")"

rr_status false true "$(jq -c --argjson p "$PENDING" '.pending = $p' <<<"$RR_ON")"
rm -f "$S/renewal-cli.json"
FAKE_NO_CANCEL=1 "$H" version-info >"$T/vi.json"; FAKE_NO_CANCEL=1 "$H" sync-menu
: > "$T/calls.log"; FAKE_NO_CANCEL=1 "$H" renew-cancel "$SRV"
check "a CLI whose help has no --cancel: remote renewal, but no cancel" \
  "jq -e '.remoteRenewal == true and .remoteRenewalCancel == false' '$T/vi.json' >/dev/null && menu_has 'has(\"varlatch.rrwait0\") and (has(\"varlatch.rrcancel0\") | not)' && ! calls | grep -q -- '--cancel'" "$(calls)"
rm -f "$S/renewal-cli.json"; "$H" version-info >/dev/null

section "remote renewal: on and off"
rr_status false false null; rm -f "$R"
: > "$T/calls.log"; FAKE_ENABLE=pending FAKE_CONFIRM=confirmed "$H" renewal-enable "$SRV"
check "enable: --no-wait --json for the page, then waits for the confirmation" \
  "calls | grep -qx 'cli session remote-renewal enable --server https://vl.example.com --no-wait --json' && calls | grep -qx 'cli session remote-renewal enable --server https://vl.example.com --json'" "$(calls)"
check "confirmed: on, in plain words" "[ \"\$(result .text)\" = 'Remote renewal is on' ] && [ \"\$(rr_field .enrolled)\" = true ]" "$(cat "$R")"
rr_status false false null; rm -f "$R"
FAKE_ENABLE=pending FAKE_CONFIRM=hang "$H" renewal-enable "$SRV" & bg=$!
wait_run enable
check "while it waits: the page to confirm on, shown like a waiting request" \
  "jq -e '.servers[\"https://vl.example.com\"].run | .kind == \"enable\" and .url == \"https://vl.example.com/me/renewal-enrollments/re_1\"' '$R' >/dev/null" "$(cat "$R")"
: > "$T/opened.log"; "$H" renewal-open "$SRV"
check "and opened in the server's profile" "grep -qx 'server https://vl.example.com https://vl.example.com/me/renewal-enrollments/re_1' '$T/opened.log'" "$(cat "$T/opened.log")"
"$H" renewal-stop "$SRV"
for _ in $(seq 1 50); do kill -0 "$bg" 2>/dev/null || break; sleep 0.1; done
check "stop ends the wait and forgets it" "! kill -0 $bg 2>/dev/null && jq -e '.servers[\"https://vl.example.com\"] | has(\"run\") | not' '$R' >/dev/null" "$(cat "$R")"
wait "$bg" 2>/dev/null
enable_case() { # <FAKE_ENABLE> <words> [env]
  rr_status false false null; rm -f "$R"
  env ${3:-} FAKE_ENABLE=$1 "$H" renewal-enable "$SRV"
  # shellcheck disable=SC2034 # read by check's eval
  WANT=$2
  check "enable refused, $1: \"$2\"" "[ \"\$(result .text)\" = \"\$WANT\" ] && ! calls | grep -q 'enable-waiting'" "$(cat "$R")"
}
: > "$T/calls.log"
enable_case token-entry "Not for a session signed in with a token; sign in at this machine first"
enable_case oidc-entry "Not for an OIDC session; sign in at this machine first"
enable_case no-sign-in-method "No sign-in method recorded for this session; sign in at this machine first"
enable_case blocked "Blocked by the server's admin"
enable_case too-old "The server is too old for remote renewal"
enable_case confirmed "Not available inside an agent-safe run" FAKE_AGENT_RUN=1
rr_status false false "$RR_ON"; rm -f "$R"
FAKE_CONFIRM=expired FAKE_ENABLE=pending "$H" renewal-enable "$SRV"
check "the confirmation expired" "[ \"\$(result .text)\" = 'The confirmation expired; turn it on again' ]" "$(cat "$R")"
: > "$T/calls.log"; "$H" renewal-disable "$SRV"
check "disable runs session remote-renewal disable, sets disabled=true while enrolled stays true" \
  "calls | grep -qx 'cli session remote-renewal disable --server https://vl.example.com' && [ \"\$(rr_field .disabled)\" = true ] && [ \"\$(rr_field .enrolled)\" = true ] && [ \"\$(result .text)\" = 'Remote renewal is off' ]" "$(calls; cat "$T/status.json")"

section "remote renewal: disabled state (varlatch#561)"
RR_OFF='{"enrolled":true,"disabled":true,"pending":null,"lastOutcome":null,"retryAfter":null,"chainEndPending":false}'
rr_status false true "$RR_OFF"; rm -f "$R"; : > "$T/calls.log"
"$H" renew-remote "$SRV" --auto
check "disabled server: never runs automatic renew --remote" "[ \"\$(renews)\" = 0 ]" "$(calls)"
"$H" renew-remote "$SRV"
check "disabled server (no pending): ask on phone does not call CLI and says sign in again" \
  "[ \"\$(renews)\" = 0 ] && calls | grep -q 'Turned off for this session. Sign in again to turn it on.'" "$(calls)"
"$H" sync-menu
check "disabled server in menu: switch shows off with note (action login, not enable) and Ask on phone is hidden" \
  "menu_has '(.[\"varlatch.rrswitch0\"] | .label == \"Remote renewal: off\" and .description == \"Turned off for this session. Sign in again to turn it on.\" and (.action | test(\"login\"))) and (has(\"varlatch.rrask0\") | not)'" \
  "$(menu_json | jq -c 'with_entries(select(.key | startswith("varlatch.rr")))')"
rr_status true false "$RR_OFF"; "$H" sync-menu
check "expired disabled server in menu: keeps disabled off row and sign-in action" \
  "menu_has '(.[\"varlatch.rrswitch0\"] | .label == \"Remote renewal: off\" and .description == \"Turned off for this session. Sign in again to turn it on.\" and (.action | test(\"login\"))) and (has(\"varlatch.rrask0\") | not)'" \
  "$(menu_json | jq -c 'with_entries(select(.key | startswith("varlatch.rr")))')"
rr_status true false "$RR_ON"; "$H" sync-menu
check "expired non-disabled server in menu: no switch row" \
  "menu_has 'has(\"varlatch.rrswitch0\") | not'" \
  "$(menu_json | jq -c 'with_entries(select(.key | startswith("varlatch.rr")))')"
rr_status false true "$(jq -c --argjson p "$PENDING" '.pending = $p' <<<"$RR_OFF")"; "$H" sync-menu
check "disabled server with a waiting request: waiting row and cancel still show, Ask on phone hidden" \
  "menu_has 'has(\"varlatch.rrwait0\") and has(\"varlatch.rrcancel0\") and (has(\"varlatch.rrask0\") | not)'" \
  "$(menu_json | jq -c 'with_entries(select(.key | startswith("varlatch.rr")))')"
: > "$T/calls.log"; "$H" renew-remote "$SRV"
check "disabled server with a waiting request: manual ask on phone refuses without running session renew --remote" \
  "[ \"\$(renews)\" = 0 ] && ! calls | grep -q 'cli session renew' && calls | grep -q 'Turned off for this session. Sign in again to turn it on.'" "$(calls)"
: > "$T/calls.log"; "$H" renew-remote "$SRV" --resume
check "disabled server with a waiting request: --resume never runs session renew --remote" \
  "[ \"\$(renews)\" = 0 ] && ! calls | grep -q 'cli session renew'" "$(calls)"
: > "$T/calls.log"; FAKE_WHOAMI=cancelled-disabled "$H" renewal-poll "$SRV"
check "disabled server start-up settles via whoami --json (never session renew --remote)" \
  "calls | grep -qx 'cli whoami --server https://vl.example.com --json' && ! calls | grep -q 'cli session renew' && [ \"\$(rr_field .pending)\" = null ] && [ \"\$(rr_field .lastOutcome)\" = '\"cancelled\"' ] && calls | grep -q 'Turned off for this session. Sign in again to turn it on.'" "$(calls; cat "$T/status.json")"
rr_status false true "$RR_ON"; rm -f "$R"
FAKE_RENEW=refuse-disabled "$H" renew-remote "$SRV"
check "renew refused with rule disabled: plain disabled wording (not generic Refused)" \
  "[ \"\$(result .code)\" = 79 ] && [ \"\$(result .text)\" = 'Turned off for this session. Sign in again to turn it on.' ]" "$(cat "$R")"
rr_status false false "$RR_OFF"; rm -f "$R"
FAKE_ENABLE=disabled "$H" renewal-enable "$SRV"
check "enable refused with rule disabled: plain disabled wording, tied to credentialId" \
  "[ \"\$(result .code)\" = 79 ] && [ \"\$(result .credentialId)\" = crd_1 ] && [ \"\$(result .text)\" = 'Turned off for this session. Sign in again to turn it on.' ]" "$(cat "$R")"

section "remote renewal: --cancel outcomes (denied 77, expired 80, approved 0, none 0)"
rr_status false true "$(jq -c --argjson p "$PENDING" '.pending = $p' <<<"$RR_ON")"; rm -f "$R"; : > "$T/calls.log"
FAKE_CANCEL=denied "$H" renew-cancel "$SRV"
check "--cancel returning denied (77): handled like a denied run" \
  "[ \"\$(result .code)\" = 77 ] && [ \"\$(result .outcome)\" = denied ] && [ \"\$(result .text)\" = 'Denied on the other device' ] && calls | grep -q -- '-u critical Varlatch Remote renewal for vl.example.com: Denied on the other device.'" "$(cat "$R"; calls)"
rr_status false true "$(jq -c --argjson p "$PENDING" '.pending = $p' <<<"$RR_ON")"; rm -f "$R"; : > "$T/calls.log"
FAKE_CANCEL=expired "$H" renew-cancel "$SRV"
check "--cancel returning expired (80): handled like an expired run" \
  "[ \"\$(result .code)\" = 80 ] && [ \"\$(result .outcome)\" = expired ] && [ \"\$(result .text)\" = 'The request expired before anyone answered' ] && calls | grep -q -- '-u critical Varlatch Remote renewal for vl.example.com: The request expired before anyone answered.'" "$(cat "$R"; calls)"
rr_status false true "$(jq -c --argjson p "$PENDING" '.pending = $p' <<<"$RR_ON")"; rm -f "$R"; : > "$T/calls.log"
FAKE_CANCEL=approved "$H" renew-cancel "$SRV"
check "--cancel returning approved (0): handled like an approved run" \
  "[ \"\$(result .code)\" = 0 ] && [ \"\$(result .outcome)\" = approved ] && calls | grep -q 'Renewed your session on vl.example.com from another device.'" "$(cat "$R"; calls)"

section "remote renewal: S1 bounded whoami resume after 69/75 settles the row"
rr_status false true "$RR_ON"; rm -f "$R"; : > "$T/calls.log"
FAKE_RENEW=unreachable-pending "$H" renew-remote "$SRV"
check "69 with pending kept: records hadPending and finishedAtMs, clears run, menu keeps waiting + cancel" \
  "jq -e '.servers[\"https://vl.example.com\"] | (has(\"run\") | not) and .result.code == 69 and .result.hadPending == true and (.result.finishedAtMs | type) == \"number\"' '$R' >/dev/null && \"\$H\" sync-menu && menu_has 'has(\"varlatch.rrwait0\") and has(\"varlatch.rrcancel0\")'" "$(cat "$R")"
: > "$T/calls.log"; "$H" renew-remote "$SRV" --resume
check "after 69 with pending kept (same req rr_1): --resume does not start another session renew --remote" \
  "[ \"\$(renews)\" = 0 ] && ! calls | grep -q 'cli session renew'" "$(calls)"
# Old waitEnded (req=rr_1) kept, NEW request rr_2 pending on same credential: --resume MUST run for rr_2 and settle rr_2.
PENDING_RR2='{"requestedAt":"2099-01-01T00:05:00Z","expiresAt":"2099-01-01T00:15:00Z","url":"https://vl.example.com/me/renewals/rr_2"}'
rr_status false true "$(jq -c --argjson p "$PENDING_RR2" '.pending = $p' <<<"$RR_ON")"
: > "$T/calls.log"; FAKE_RENEW=approve "$H" renew-remote "$SRV" --resume
check "with waitEnded.req=rr_1 and new rr_2 pending: --resume settles rr_2 (fake keeps seeded request id)" \
  "[ \"\$(renews)\" = 1 ] && [ \"\$(result .outcome)\" = approved ] && calls | grep -qx 'renew-settled https://vl.example.com rr_2 approved' && ! calls | grep -q 'renew-settled https://vl.example.com rr_1' && [ \"\$(rr_field .pending)\" = null ]" "$(calls; cat "$R")"
# Restore pending rr_1 + 69 waitEnded for poll tests below.
rr_status false true "$RR_ON"; rm -f "$R"
FAKE_RENEW=unreachable-pending "$H" renew-remote "$SRV"
: > "$T/calls.log"; FAKE_WHOAMI=pending "$H" renewal-poll "$SRV"
check "renewal-poll while still pending: runs whoami --json (never session renew --remote), records pollStartedAtMs, keeps 69 explanation" \
  "calls | grep -qx 'cli whoami --server https://vl.example.com --json' && ! calls | grep -q 'cli session renew' && jq -e '.servers[\"https://vl.example.com\"] | .result.code == 69 and (.pollStartedAtMs | type) == \"number\" and .pollReq == \"rr_1\" and (has(\"run\") | not)' '$R' >/dev/null" "$(calls; cat "$R")"
# Busy lock: renewal-poll exits without calling whoami and without writing pollStartedAtMs.
jq 'del(.servers["https://vl.example.com"].pollStartedAtMs)' "$R" > "$R.new" && mv "$R.new" "$R"
lock_hash=$(printf '%s' "$SRV" | sha256sum | cut -c1-16)
: > "$T/calls.log"
(
  exec 8>"$S/renewal-$lock_hash.lock"
  flock -x 8
  "$H" renewal-poll "$SRV"
  true
)
check "renewal-poll when per-server lock is busy: does not run whoami and does not write pollStartedAtMs" \
  "! calls | grep -q 'cli whoami' && jq -e '.servers[\"https://vl.example.com\"] | has(\"pollStartedAtMs\") | not' '$R' >/dev/null" "$(calls; cat "$R")"
# Poll crossing the expiry boundary: started BEFORE expiresAt, returns pending AFTER expiresAt.
# Must record START time (< exp_ms), not completion time (> exp_ms).
# Leave >=1s of sub-second headroom before exp_sec so setup + process launch cannot
# cross the boundary before renewal-poll stamps pollStartedAtMs.
exp_sec=$(($(date +%s) + 2))
exp_iso=$(date -u -d "@$exp_sec" +%Y-%m-%dT%H:%M:%SZ)
exp_ms=$((exp_sec * 1000))
rr_status false true "$(jq -c --arg e "$exp_iso" '.pending = {requestedAt: "2026-12-06T00:00:00Z", expiresAt: $e, url: "https://vl.example.com/me/renewals/rr_1"}' <<<"$RR_ON")"
jq 'del(.servers["https://vl.example.com"].pollStartedAtMs)' "$R" > "$R.new" && mv "$R.new" "$R"
FAKE_WHOAMI_SLEEP=3 FAKE_WHOAMI=pending "$H" renewal-poll "$SRV"
now_after_ms=$(($(date +%s) * 1000))
poll_started_val=$(jq -r '.servers["https://vl.example.com"].pollStartedAtMs // 0' "$R")
check "poll crossing expiry boundary stamps START time (< expiresAt), not completion time" \
  "[ '$now_after_ms' -gt '$exp_ms' ] && [ '$poll_started_val' -gt 0 ] && [ '$poll_started_val' -lt '$exp_ms' ]" "started=$poll_started_val exp=$exp_ms after=$now_after_ms"
# Slow 22 s whoami poll: renew-cancel stops it promptly and runs --cancel instead of timing out on the lock.
rr_status false true "$(jq -c --argjson p "$PENDING" '.pending = $p' <<<"$RR_ON")"
: > "$T/calls.log"
FAKE_WHOAMI_SLEEP=22 FAKE_WHOAMI=pending "$H" renewal-poll "$SRV" & slow_poll=$!
wait_run poll
t0=$(date +%s)
"$H" renew-cancel "$SRV"; cancel_rc=$?
t1=$(date +%s)
for _ in $(seq 1 50); do kill -0 "$slow_poll" 2>/dev/null || break; sleep 0.1; done
wait "$slow_poll" 2>/dev/null || true
check "slow 22s whoami poll does not block renew-cancel (stops poll child and runs --cancel promptly)" \
  "[ $cancel_rc -eq 0 ] && [ $((t1 - t0)) -lt 10 ] && ! kill -0 $slow_poll 2>/dev/null && calls | grep -qx 'cli session renew --remote --cancel --server https://vl.example.com --json' && [ \"\$(result .code)\" = 81 ] && [ \"\$(rr_field .pending)\" = null ]" "rc=$cancel_rc elapsed=$((t1 - t0))s; $(calls; cat "$R")"
# Reverse order (ONE CLI CHILD PER SERVER): slow whoami poll running (would approve), then Disable;
# assert the poll child exited strictly BEFORE the disable CLI started and never installed a successor.
rr_status false true "$(jq -c --argjson p "$PENDING" '.pending = $p' <<<"$RR_ON")"
: > "$T/calls.log"
FAKE_WHOAMI_SLEEP=22 FAKE_WHOAMI=approve "$H" renewal-poll "$SRV" & slow_poll=$!
wait_run poll
for _ in $(seq 1 30); do grep -q '^whoami-started ' "$T/calls.log" && break; sleep 0.1; done
t0=$(date +%s)
"$H" renewal-disable "$SRV"; dis_rc=$?
t1=$(date +%s)
for _ in $(seq 1 50); do kill -0 "$slow_poll" 2>/dev/null || break; sleep 0.1; done
wait "$slow_poll" 2>/dev/null || true
exit_line=$(grep -n '^whoami-exited ' "$T/calls.log" | head -n1 | cut -d: -f1)
dis_line=$(grep -n '^cli session remote-renewal disable ' "$T/calls.log" | head -n1 | cut -d: -f1)
check "poll running then Disable: poll exits strictly before disable CLI starts (no successor installed)" \
  "[ $dis_rc -eq 0 ] && [ $((t1 - t0)) -lt 10 ] && ! kill -0 $slow_poll 2>/dev/null && [ -n '$exit_line' ] && [ -n '$dis_line' ] && [ '$exit_line' -lt '$dis_line' ] && [ \"\$(jq -r '.servers[0].credentialId' '$T/status.json')\" = crd_1 ] && [ \"\$(rr_field .disabled)\" = true ]" "rc=$dis_rc elapsed=$((t1 - t0))s exit_line=$exit_line dis_line=$dis_line; $(calls)"
# Slow poll running then manual Ask on phone: poll exits strictly before renew --remote starts.
rr_status false true "$(jq -c --argjson p "$PENDING" '.pending = $p' <<<"$RR_ON")"
: > "$T/calls.log"
FAKE_WHOAMI_SLEEP=22 FAKE_WHOAMI=pending "$H" renewal-poll "$SRV" & slow_poll=$!
wait_run poll
for _ in $(seq 1 30); do grep -q '^whoami-started ' "$T/calls.log" && break; sleep 0.1; done
FAKE_RENEW=approve "$H" renew-remote "$SRV"
for _ in $(seq 1 50); do kill -0 "$slow_poll" 2>/dev/null || break; sleep 0.1; done
wait "$slow_poll" 2>/dev/null || true
exit_line=$(grep -n '^whoami-exited ' "$T/calls.log" | head -n1 | cut -d: -f1)
ask_line=$(grep -n '^cli session renew --remote ' "$T/calls.log" | head -n1 | cut -d: -f1)
check "poll running then Ask on phone: poll exits strictly before renew --remote starts" \
  "! kill -0 $slow_poll 2>/dev/null && [ -n '$exit_line' ] && [ -n '$ask_line' ] && [ '$exit_line' -lt '$ask_line' ]" "exit_line=$exit_line ask_line=$ask_line; $(calls)"
# Restore pending + 69 result to test approve settlement via renewal-poll.
rr_status false true "$RR_ON"; rm -f "$R"
FAKE_RENEW=unreachable-pending "$H" renew-remote "$SRV"
: > "$T/calls.log"; FAKE_WHOAMI=approve "$H" renewal-poll "$SRV"
check "renewal-poll when approved: settles to new credential, prunes 69 explanation, notifies and refreshes" \
  "calls | grep -qx 'cli whoami --server https://vl.example.com --json' && ! calls | grep -q 'cli session renew' && [ \"\$(rr_field .pending)\" = null ] && [ \"\$(jq -r '.servers[0].credentialId' '$T/status.json')\" = crd_2 ] && jq -e '.servers[\"https://vl.example.com\"] | has(\"result\") | not' '$R' >/dev/null && calls | grep -q 'Renewed your session on vl.example.com from another device.' && calls | grep -q 'omarchy-shell varlatch refresh'" "$(calls; cat "$R")"
: > "$T/calls.log"; "$H" renewal-poll "$SRV"
check "renewal-poll with no pending request: does not call whoami" "! calls | grep -q 'cli whoami'" "$(calls)"

rr_status false true "$RR_ON"; rm -f "$R"
FAKE_RENEW=pending "$H" renew-remote "$SRV"
: > "$T/calls.log"; FAKE_WHOAMI=deny "$H" renewal-poll "$SRV"
check "75 then renewal-poll denied: settles row to denied and prunes 75 explanation" \
  "calls | grep -qx 'cli whoami --server https://vl.example.com --json' && [ \"\$(rr_field .pending)\" = null ] && [ \"\$(rr_field .lastOutcome)\" = '\"denied\"' ] && jq -e '.servers[\"https://vl.example.com\"] | has(\"result\") | not' '$R' >/dev/null && calls | grep -q 'Denied on the other device'" "$(calls; cat "$R")"

rr_status false true "$RR_ON"; rm -f "$R"
FAKE_RENEW=pending "$H" renew-remote "$SRV"
: > "$T/calls.log"; FAKE_WHOAMI=expire "$H" renewal-poll "$SRV"
check "75 then renewal-poll expired: settles row to expired and prunes 75 explanation" \
  "calls | grep -qx 'cli whoami --server https://vl.example.com --json' && [ \"\$(rr_field .pending)\" = null ] && [ \"\$(rr_field .lastOutcome)\" = '\"expired\"' ] && jq -e '.servers[\"https://vl.example.com\"] | has(\"result\") | not' '$R' >/dev/null && calls | grep -q 'The request expired before anyone answered'" "$(calls; cat "$R")"

rr_status false true "$(jq -c --argjson p "$PENDING" '.pending = $p' <<<"$RR_OFF")"; rm -f "$R"
: > "$T/calls.log"; FAKE_WHOAMI=cancelled-disabled "$H" renewal-poll "$SRV"
check "disabled server with pending: renewal-poll runs whoami and settles it" \
  "calls | grep -qx 'cli whoami --server https://vl.example.com --json' && [ \"\$(rr_field .pending)\" = null ] && [ \"\$(rr_field .lastOutcome)\" = '\"cancelled\"' ] && calls | grep -q 'Turned off for this session. Sign in again to turn it on.'" "$(calls; cat "$T/status.json")"

section "remote renewal: level-triggered background resume edge cases"
# 1. Stale delayed status read never settles the request; ONLY whoami settles it.
rr_status false true "$RR_ON"; rm -f "$R"
FAKE_RENEW=unreachable-pending "$H" renew-remote "$SRV"
: > "$T/calls.log"
FAKE_STATUS_SLEEP=0.2 "$H" sync-menu
check "offline status read never settles the pending request (waitEnded kept)" \
  "! calls | grep -q 'cli whoami' && [ \"\$(rr_field .pending)\" != null ] && jq -e '.servers[\"https://vl.example.com\"].waitEnded.req == \"rr_1\"' '$R' >/dev/null" "$(calls; cat "$R")"
: > "$T/calls.log"; FAKE_WHOAMI=approve "$H" renewal-poll "$SRV"
check "only whoami settles the request after a stale delayed read" \
  "calls | grep -qx 'cli whoami --server https://vl.example.com --json' && ! calls | grep -q 'cli session renew' && [ \"\$(rr_field .pending)\" = null ] && jq -e '.servers[\"https://vl.example.com\"] | has(\"waitEnded\") | not' '$R' >/dev/null" "$(calls; cat "$R")"

# 2. Cancel returning 69 with the request still pending, then whoami resume settles it.
rr_status false true "$(jq -c --argjson p "$PENDING" '.pending = $p' <<<"$RR_ON")"; rm -f "$R"; : > "$T/calls.log"
FAKE_CANCEL=unreachable-pending "$H" renew-cancel "$SRV"
check "cancel returning 69 with pending kept: records waitEnded and clears busy" \
  "[ \"\$(rr_field .pending)\" != null ] && jq -e '.servers[\"https://vl.example.com\"] | .waitEnded.code == 69 and .waitEnded.req == \"rr_1\" and .waitEnded.url == \"https://vl.example.com/me/renewals/rr_1\" and (has(\"busy\") | not)' '$R' >/dev/null" "$(cat "$R")"
: > "$T/calls.log"; FAKE_WHOAMI=approve "$H" renewal-poll "$SRV"
check "after cancel returned 69: renewal-poll (whoami) settles the request" \
  "calls | grep -qx 'cli whoami --server https://vl.example.com --json' && [ \"\$(rr_field .pending)\" = null ] && jq -e '.servers[\"https://vl.example.com\"] | has(\"waitEnded\") | not' '$R' >/dev/null" "$(calls; cat "$R")"

# 3. Disable failing (69) during a tick: preserves waitEnded, clears busy, then whoami settles it.
rr_status false true "$RR_ON"; rm -f "$R"
FAKE_RENEW=unreachable-pending "$H" renew-remote "$SRV"
: > "$T/calls.log"; FAKE_DISABLE_FAIL=69 "$H" renewal-disable "$SRV"
check "disable failing (69): preserves waitEnded for the pending request and clears busy" \
  "jq -e '.servers[\"https://vl.example.com\"] | .result.kind == \"disable\" and .result.code == 69 and .waitEnded.code == 69 and .waitEnded.req == \"rr_1\" and (has(\"busy\") | not)' '$R' >/dev/null" "$(cat "$R")"
: > "$T/calls.log"; FAKE_WHOAMI=deny "$H" renewal-poll "$SRV"
check "after failed disable: renewal-poll (whoami) still settles the request" \
  "calls | grep -qx 'cli whoami --server https://vl.example.com --json' && [ \"\$(rr_field .pending)\" = null ] && [ \"\$(rr_field .lastOutcome)\" = '\"denied\"' ] && jq -e '.servers[\"https://vl.example.com\"] | has(\"waitEnded\") | not' '$R' >/dev/null" "$(calls; cat "$R")"

# 4. 69 with a null URL preserves remembered link (renewal-open works), then denial recorded elsewhere shows denied.
rr_status false true "$(jq -c --argjson p "$PENDING" '.pending = $p' <<<"$RR_ON")"; rm -f "$R"
FAKE_RENEW=unreachable-null-url "$H" renew-remote "$SRV"
: > "$T/opened.log"; "$H" renewal-open "$SRV"
check "69 with a null URL keeps remembered URL in waitEnded so renewal-open still opens the request page" \
  "[ \"\$(rr_field .pending.url)\" = null ] && jq -e '.servers[\"https://vl.example.com\"].waitEnded.url == \"https://vl.example.com/me/renewals/rr_1\"' '$R' >/dev/null && grep -qx 'server https://vl.example.com https://vl.example.com/me/renewals/rr_1' '$T/opened.log'" "$(cat "$R"; cat "$T/opened.log")"
rr_status false true "$(jq -c '.pending = null | .lastOutcome = "denied"' <<<"$RR_ON")"
"$H" sync-menu
check "after denial recorded elsewhere: waiting row is gone in menu" \
  "menu_has '(has(\"varlatch.rrwait0\") | not) and has(\"varlatch.rrask0\")'" "$(menu_json | jq -c 'with_entries(select(.key | startswith("varlatch.rr")))')"

section "remote renewal: S3 empty or missing outcome in JSON"
rr_status false true "$RR_ON"; rm -f "$R"
FAKE_RENEW=empty-77 "$H" renew-remote "$SRV"
check "empty outcome with exit 77: falls back to exit code wording, never empty" \
  "[ \"\$(result .outcome)\" = denied ] && [ \"\$(result .text)\" = 'Denied on the other device' ]" "$(cat "$R")"
rr_status false true "$RR_ON"; rm -f "$R"
FAKE_RENEW=missing-79 "$H" renew-remote "$SRV"
check "missing outcome with exit 79 and rule: falls back to exit code + rule wording" \
  "[ \"\$(result .outcome)\" = refused ] && [ \"\$(result .text)\" = 'Refused: blocked by the server'\''s admin' ]" "$(cat "$R")"
rr_status false true "$RR_ON"; rm -f "$R"
FAKE_RENEW=empty-unknown "$H" renew-remote "$SRV"
check "empty outcome with unknown exit code: falls back to stderr summary line" \
  "[ \"\$(result .text)\" = 'varlatch: unexpected journal error' ]" "$(cat "$R")"
rr_status false true "$(jq -c --argjson p "$PENDING" '.pending = $p' <<<"$RR_ON")"; rm -f "$R"
FAKE_CANCEL=empty-77 "$H" renew-cancel "$SRV"
check "--cancel with empty outcome and exit 77: falls back to exit code wording" \
  "[ \"\$(result .outcome)\" = denied ] && [ \"\$(result .text)\" = 'Denied on the other device' ]" "$(cat "$R")"
rr_status false false null; rm -f "$R"
FAKE_ENABLE=empty-79 "$H" renewal-enable "$SRV"
check "enable with empty status and exit 79: falls back to exit code wording" \
  "[ \"\$(result .outcome)\" = refused ] && [ \"\$(result .text)\" = 'Refused by the server' ]" "$(cat "$R")"
rr_status false false null; rm -f "$R"
FAKE_ENABLE=missing-3 "$H" renewal-enable "$SRV"
check "enable with missing status and unknown exit: falls back to stderr summary line" \
  "[ \"\$(result .text)\" = 'varlatch: enroll disk error' ]" "$(cat "$R")"

section "remote renewal: chain end pending, clean up now"
rr_status false false "$(jq -c '.enrolled = false | .chainEndPending = true' <<<"$RR_ON")"
"$H" sync-menu
check "the menu offers clean up" "menu_has '.[\"varlatch.rrcleanup0\"].action | endswith(\"renewal-cleanup\")'" "$(menu_json | jq -c 'with_entries(select(.key | startswith("varlatch.rr")))')"
: > "$T/calls.log"; FAKE_CLEANUP_LEFT=1 "$H" renewal-cleanup
check "server unreachable: not finished yet, said plainly" "calls | grep -qx 'cli session cleanup --json' && calls | grep -q 'not finished yet: the server cannot be reached'" "$(calls)"
: > "$T/calls.log"; "$H" renewal-cleanup
check "clean up now: finished" "calls | grep -q 'Earlier sign-outs are finished.' && [ \"\$(rr_field .chainEndPending)\" = false ]" "$(calls)"

section "remote renewal: the menu"
rr_status false true "$(jq -c --argjson p "$PENDING" '.pending = $p' <<<"$RR_ON")"
"$H" sync-menu
check "waiting: the request page and cancel" \
  "menu_has '(.[\"varlatch.rrwait0\"] | .label == \"Waiting for approval on another device\" and (.action | test(\"renewal-open\"))) and (.[\"varlatch.rrcancel0\"].action | test(\"renew-cancel\")) and (has(\"varlatch.rrask0\") | not)'" "$(menu_json | jq -c 'with_entries(select(.key | startswith("varlatch.rr")))')"
rr_status false false "$RR_ON"; "$H" sync-menu
check "enrolled, nothing to ask: only the switch, on" \
  "menu_has '(.[\"varlatch.rrswitch0\"] | .label == \"Remote renewal: on\" and (.action | test(\"renewal-disable\"))) and (has(\"varlatch.rrask0\") | not)'" "$(menu_json | jq -c 'with_entries(select(.key | startswith("varlatch.rr")))')"
rr_status false false null; "$H" sync-menu
check "not enrolled: the switch, off" "menu_has '.[\"varlatch.rrswitch0\"] | .label == \"Remote renewal: off\" and (.action | test(\"renewal-enable\"))'"

section "remote renewal: nothing secret in files or arguments"
mkdir -p "$T/tmp"
rr_status false true "$RR_ON"; rm -f "$R"
TMPDIR="$T/tmp" FAKE_RENEW=deny "$H" renew-remote "$SRV"
TMPDIR="$T/tmp" "$H" renewal-enable "$SRV"
check "no temporary file is left behind" "[ -z \"\$(ls -A '$T/tmp')\" ]" "$(ls -A "$T/tmp")"
check "the state holds no CLI document, only the words" \
  "jq -e '[.. | objects | keys[]] | any(. == \"message\" or . == \"requestId\") | not' '$R' >/dev/null" "$(cat "$R")"
unset FAKE_VERSION

section "remote renewal: the widget's and the panel's decisions (QML, under Node.js)"
while IFS= read -r line; do
  case "$line" in
    "ok    "*) ok "${line#ok    }" ;;
    "FAIL  "*) not_ok "${line#FAIL  }" ;;
    *) not_ok "tests/renewal-logic.js: $line" ;;
  esac
done < <(node "$ROOT/tests/renewal-logic.js" 2>&1)

echo
echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
