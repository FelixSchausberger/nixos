#!/usr/bin/env bash
# The TUI a seat starts: default opencode, JJSEAT_OPENCODE over OPENCODE_BIN.
set -euo pipefail

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}

jjseat="${JJSEAT_TEST_BIN:?JJSEAT_TEST_BIN is required}"

export HOME="$TMPDIR/home"
export XDG_STATE_HOME="$TMPDIR/state"
export XDG_DATA_HOME="$TMPDIR/data"
export XDG_CACHE_HOME="$TMPDIR/cache"
export JJSEAT_BASE="$TMPDIR/seats"
export OPENCODE_DB="$TMPDIR/opencode.db"
export OPENCODE_API_LOG="$TMPDIR/opencode.log"
export OPENCODE_CLIENT_LOG="$TMPDIR/client.log"
export JJ_USER="Test"
export JJ_EMAIL="test@example.com"
mkdir -p "$HOME" "$XDG_STATE_HOME" "$XDG_DATA_HOME" "$XDG_CACHE_HOME" "$TMPDIR/bin"
: >"$OPENCODE_API_LOG"
: >"$OPENCODE_CLIENT_LOG"

bash_bin="$(command -v bash)"

# The default client is `opencode`: one stub serves both the shared-server API
# the seat commands call and a default TUI start, distinguished by the `api`
# subcommand. Session creation answers with an id.
{
	printf '#!%s\n' "$bash_bin"
	cat <<'STUB'
set -euo pipefail
if [ "${1-}" = api ]; then
	printf '%s\n' "$*" >>"$OPENCODE_API_LOG"
	case "$*" in
	"api get /api/info") printf '{}\n' ;;
	"api post /api/session -d "*) printf '{"data":{"id":"ses_select"}}\n' ;;
	*) printf '{}\n' ;;
	esac
	exit 0
fi
client="$(basename "$0")"
{
	printf '%s' "$client"
	for arg in "$@"; do printf ' %s' "$arg"; done
	printf '\n'
} >>"$OPENCODE_CLIENT_LOG"
STUB
} >"$TMPDIR/bin/opencode"
chmod +x "$TMPDIR/bin/opencode"

# Candidate TUIs. One stub under the selector names records the invoked name
# and arguments; it is reached through PATH, so the caller directory does not
# matter and the log path is absolute.
{
	printf '#!%s\n' "$bash_bin"
	cat <<'STUB'
set -euo pipefail
client="$(basename "$0")"
{
	printf '%s' "$client"
	for arg in "$@"; do printf ' %s' "$arg"; done
	printf '\n'
} >>"$OPENCODE_CLIENT_LOG"
STUB
} >"$TMPDIR/bin/opencode-client-stub"
chmod +x "$TMPDIR/bin/opencode-client-stub"
for client in opencode2 opencode-fixture opencode-other; do
	ln -s opencode-client-stub "$TMPDIR/bin/$client"
done
export PATH="$TMPDIR/bin:$PATH"

last_client() { tail -n 1 "$OPENCODE_CLIENT_LOG" | cut -d' ' -f1; }
clear_clients() { : >"$OPENCODE_CLIENT_LOG"; }

git init --bare "$TMPDIR/remote.git" >/dev/null
mkdir -p "$TMPDIR/repo"
cd "$TMPDIR/repo"
jj git init >/dev/null
printf 'one\n' >file
jj describe -m "initial" >/dev/null
jj bookmark create main >/dev/null
jj git remote add origin "$TMPDIR/remote.git"
jj git push --bookmark main >/dev/null
jj git fetch >/dev/null

"$jjseat" new --no-exec select-a >/dev/null || fail "new --no-exec failed"

clear_clients
"$jjseat" open --force select-a >/dev/null || fail "open with the default client failed"
[ "$(last_client)" = "opencode" ] || fail "the default client is not opencode: $(last_client)"
grep -qx 'opencode' "$OPENCODE_CLIENT_LOG" || fail "open did not start opencode without arguments"

clear_clients
JJSEAT_OPENCODE=opencode-fixture "$jjseat" open --force select-a >/dev/null ||
	fail "open with JJSEAT_OPENCODE failed"
[ "$(last_client)" = "opencode-fixture" ] || fail "JJSEAT_OPENCODE did not select the client: $(last_client)"

clear_clients
OPENCODE_BIN=opencode-other "$jjseat" open --force select-a >/dev/null ||
	fail "open with OPENCODE_BIN failed"
[ "$(last_client)" = "opencode-other" ] || fail "OPENCODE_BIN did not select the client: $(last_client)"

clear_clients
JJSEAT_OPENCODE=opencode-fixture OPENCODE_BIN=opencode-other "$jjseat" open --force select-a >/dev/null ||
	fail "open with both selectors failed"
[ "$(last_client)" = "opencode-fixture" ] || fail "JJSEAT_OPENCODE did not win over OPENCODE_BIN: $(last_client)"

clear_clients
JJSEAT_OPENCODE=opencode-fixture "$jjseat" new select-b >/dev/null || fail "new with JJSEAT_OPENCODE failed"
[ "$(last_client)" = "opencode-fixture" ] || fail "new did not use JJSEAT_OPENCODE: $(last_client)"
grep -q '^opencode-fixture --session ses_select$' "$OPENCODE_CLIENT_LOG" ||
	fail "new did not hand the created session to the selected client"

# Session creation stays on the shared server: only `opencode api` creates.
grep -q '^api post /api/session -d ' "$OPENCODE_API_LOG" || fail "session creation did not go through opencode api"

printf 'jjseat client selection test passed\n'
