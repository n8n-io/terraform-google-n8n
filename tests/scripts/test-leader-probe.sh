#!/usr/bin/env bash
# Offline, deterministic regression test for the Redis leader probe
# (LEADER_PROBE_JS in tests/scripts/smoke-test.sh), the inline Node script
# check_leader_key runs inside a main pod via
# `kubectl exec ... node -e "$LEADER_PROBE_JS"` to read n8n's
# "<prefix>:main_instance_leader" key straight from Redis instead of
# scanning main-pod logs (ports terraform-aws-n8n#221).
#
# No kubectl, no real Redis, no network beyond 127.0.0.1: a tiny fake RESP2
# server stands in for Redis, and the probe's exact source is extracted
# from smoke-test.sh's heredoc below, so this test exercises the real code
# and cannot silently drift from it. Covers every classification the probe
# can return: the present/empty/unsafe-value key replies (including a
# custom N8N_REDIS_KEY_PREFIX reaching the GET key: the fake server
# rejects a GET for any other key), AUTH and SELECT (both accepted and
# rejected), a malformed reply, a TLS handshake against a plaintext
# listener, a refused connection, and the two config short-circuits (a
# *_FILE setting, cluster mode) that skip the network entirely. Each case
# runs the probe in a clean environment, so an ambient
# QUEUE_BULL_REDIS_*/N8N_REDIS_KEY_PREFIX variable in the calling shell
# can't change its outcome.
#
# Requires: node (present on GitHub-hosted ubuntu runners by default).

set -uo pipefail

cd "$(dirname "$0")/../.."

if ! command -v node &>/dev/null; then
  echo "SKIP: node not found on PATH, cannot run the leader-probe regression test" >&2
  exit 0
fi

FAILURES=0
WORKDIR="$(mktemp -d)"
SERVER_PIDS=()

cleanup() {
  local pid
  for pid in "${SERVER_PIDS[@]:-}"; do
    kill "$pid" 2>/dev/null || true
  done
  rm -rf "$WORKDIR"
}
trap cleanup EXIT

fail() {
  echo "FAIL: $1"
  FAILURES=$((FAILURES + 1))
}

pass() {
  echo "PASS: $1"
}

# Extract the exact JS the probe runs from its heredoc body in
# smoke-test.sh. If the heredoc markers ever move, this comes up empty and
# the test fails loudly instead of silently testing a stale copy.
PROBE_JS="$WORKDIR/leader-probe.js"
sed -n '/LEADER_PROBE_JS <<.JS./,/^JS$/p' tests/scripts/smoke-test.sh | sed '1d;$d' >"$PROBE_JS"
if [ ! -s "$PROBE_JS" ]; then
  fail "could not extract LEADER_PROBE_JS from tests/scripts/smoke-test.sh (heredoc markers moved?)"
  echo ""
  echo "test-leader-probe.sh: aborting, no probe code to test"
  exit 1
fi

# fake-redis.js <scenario> <expected-key>: a minimal RESP2 server on an
# ephemeral 127.0.0.1 port (printed as "LISTENING <port>") that answers
# AUTH/SELECT/GET the way one scenario needs. GET replies with
# "-ERR unexpected key" unless the requested key matches <expected-key>,
# so a probe that constructs the wrong "<prefix>:main_instance_leader" key
# fails the test instead of silently getting a scenario's canned reply. On
# the first byte of a connection not being a RESP array ('*'), it assumes
# a TLS ClientHello hit a plaintext listener and writes back non-TLS bytes
# so the TLS handshake fails fast instead of hanging on the probe's own
# timeout. Not a real Redis.
FAKE_REDIS="$WORKDIR/fake-redis.js"
cat >"$FAKE_REDIS" <<'EOF'
const net = require("net");
const scenario = process.argv[2];
const expectedKey = process.argv[3];
function parseCommand(buf) {
  if (buf[0] !== 0x2a) return null;
  const eol = buf.indexOf("\r\n");
  if (eol < 0) return null;
  const count = Number(buf.subarray(1, eol).toString());
  let pos = eol + 2;
  const args = [];
  for (let i = 0; i < count; i++) {
    if (buf[pos] !== 0x24) return null;
    const eol2 = buf.indexOf("\r\n", pos);
    if (eol2 < 0) return null;
    const len = Number(buf.subarray(pos + 1, eol2).toString());
    const start = eol2 + 2;
    const end = start + len;
    if (buf.length < end + 2) return null;
    args.push(buf.subarray(start, end).toString());
    pos = end + 2;
  }
  return { args, size: pos };
}
const server = net.createServer((sock) => {
  let buf = Buffer.alloc(0);
  sock.on("data", (chunk) => {
    buf = Buffer.concat([buf, chunk]);
    if (buf.length && buf[0] !== 0x2a) {
      sock.write("+not-a-tls-server\r\n");
      sock.end();
      return;
    }
    for (;;) {
      const cmd = parseCommand(buf);
      if (!cmd) break;
      buf = buf.subarray(cmd.size);
      const name = cmd.args[0].toUpperCase();
      if (name === "AUTH") {
        sock.write(scenario === "auth-denied" ? "-WRONGPASS invalid username-password pair\r\n" : "+OK\r\n");
      } else if (name === "SELECT") {
        sock.write(scenario === "select-failed" ? "-ERR DB index is out of range\r\n" : "+OK\r\n");
      } else if (name === "GET") {
        if (cmd.args[1] !== expectedKey) sock.write("-ERR unexpected key\r\n");
        else if (scenario === "ok") sock.write("$11\r\nmain-abc123\r\n");
        else if (scenario === "unsafe") sock.write("$9\r\nbad value\r\n");
        else if (scenario === "malformed") sock.write("#bad\r\n");
        else sock.write("$-1\r\n");
      }
    }
  });
});
server.listen(0, "127.0.0.1", () => console.log("LISTENING " + server.address().port));
EOF

# start_fake_redis <scenario> [expected-key]: starts the server above in
# the background, tracks its PID for cleanup, and sets FAKE_REDIS_PORT to
# the port it bound to. expected-key defaults to the probe's default-
# prefix key, "n8n:main_instance_leader". A plain function call, not a
# $(...) command substitution: that would run the SERVER_PIDS+=() append
# in a subshell, losing it once the substitution's subshell exits.
start_fake_redis() {
  local scenario="$1" expected_key="${2:-n8n:main_instance_leader}" outfile tries=0 line
  outfile="$(mktemp "$WORKDIR/XXXXXX")"
  node "$FAKE_REDIS" "$scenario" "$expected_key" >"$outfile" 2>&1 &
  SERVER_PIDS+=("$!")
  while [ ! -s "$outfile" ] && [ "$tries" -lt 50 ]; do
    sleep 0.1
    tries=$((tries + 1))
  done
  line="$(cat "$outfile")"
  FAKE_REDIS_PORT="${line#LISTENING }"
}

# stop_last_server: kills the most recently started fake server and waits
# for it to exit, so its port is reliably closed (used for the
# connect-failed case below).
stop_last_server() {
  local last=$((${#SERVER_PIDS[@]} - 1))
  kill "${SERVER_PIDS[$last]}" 2>/dev/null || true
  wait "${SERVER_PIDS[$last]}" 2>/dev/null || true
}

# run_probe <VAR=value>...: runs the extracted probe in a clean
# environment (only PATH, so node resolves, plus the given VAR=value
# pairs), so an ambient QUEUE_BULL_REDIS_*/N8N_REDIS_KEY_PREFIX variable
# in the calling shell can't change an unrelated case's outcome.
run_probe() {
  env -i PATH="$PATH" "$@" node "$PROBE_JS"
}

# assert_probe <case-name> <expected-output> <VAR=value>...
assert_probe() {
  local name="$1" expected="$2" actual
  shift 2
  actual="$(run_probe "$@")"
  if [ "$actual" = "$expected" ]; then
    pass "$name"
  else
    fail "$name: expected '$expected', got '$actual'"
  fi
}

# ── Present key: plain, and with AUTH + SELECT also exercised ──────────────
start_fake_redis ok; port="$FAKE_REDIS_PORT"
assert_probe "present key -> 'ok <host id>'" "ok main-abc123" \
  QUEUE_BULL_REDIS_HOST=127.0.0.1 QUEUE_BULL_REDIS_PORT="$port"
assert_probe "present key with AUTH accepted and SELECT accepted -> 'ok <host id>'" "ok main-abc123" \
  QUEUE_BULL_REDIS_HOST=127.0.0.1 QUEUE_BULL_REDIS_PORT="$port" \
  QUEUE_BULL_REDIS_PASSWORD=s3cret QUEUE_BULL_REDIS_DB=2
assert_probe "TLS requested against a plaintext listener -> 'unverified tls-failed'" "unverified tls-failed" \
  QUEUE_BULL_REDIS_HOST=127.0.0.1 QUEUE_BULL_REDIS_PORT="$port" QUEUE_BULL_REDIS_TLS=true
stop_last_server
assert_probe "connection refused -> 'unverified connect-failed'" "unverified connect-failed" \
  QUEUE_BULL_REDIS_HOST=127.0.0.1 QUEUE_BULL_REDIS_PORT="$port"

start_fake_redis ok "custom-prefix:main_instance_leader"; port="$FAKE_REDIS_PORT"
assert_probe "N8N_REDIS_KEY_PREFIX reaches the GET key" "ok main-abc123" \
  QUEUE_BULL_REDIS_HOST=127.0.0.1 QUEUE_BULL_REDIS_PORT="$port" N8N_REDIS_KEY_PREFIX=custom-prefix
stop_last_server

# ── Key value shapes ─────────────────────────────────────────────────────
start_fake_redis empty; port="$FAKE_REDIS_PORT"
assert_probe "missing key -> 'empty'" "empty" \
  QUEUE_BULL_REDIS_HOST=127.0.0.1 QUEUE_BULL_REDIS_PORT="$port"
stop_last_server

start_fake_redis unsafe; port="$FAKE_REDIS_PORT"
assert_probe "key value with unsafe characters -> 'ok-hidden'" "ok-hidden" \
  QUEUE_BULL_REDIS_HOST=127.0.0.1 QUEUE_BULL_REDIS_PORT="$port"
stop_last_server

# ── AUTH / SELECT rejected ──────────────────────────────────────────────
start_fake_redis auth-denied; port="$FAKE_REDIS_PORT"
assert_probe "AUTH rejected -> 'unverified auth-denied'" "unverified auth-denied" \
  QUEUE_BULL_REDIS_HOST=127.0.0.1 QUEUE_BULL_REDIS_PORT="$port" QUEUE_BULL_REDIS_PASSWORD=wrong
stop_last_server

start_fake_redis select-failed; port="$FAKE_REDIS_PORT"
assert_probe "SELECT rejected -> 'unverified select-failed'" "unverified select-failed" \
  QUEUE_BULL_REDIS_HOST=127.0.0.1 QUEUE_BULL_REDIS_PORT="$port" QUEUE_BULL_REDIS_DB=5
stop_last_server

# ── Malformed reply ──────────────────────────────────────────────────────
start_fake_redis malformed; port="$FAKE_REDIS_PORT"
assert_probe "malformed GET reply -> 'unverified unexpected-reply'" "unverified unexpected-reply" \
  QUEUE_BULL_REDIS_HOST=127.0.0.1 QUEUE_BULL_REDIS_PORT="$port"
stop_last_server

# ── Config short-circuits: no network at all ────────────────────────────
assert_probe "out-of-range port -> 'unverified config-invalid'" "unverified config-invalid" \
  QUEUE_BULL_REDIS_HOST=127.0.0.1 QUEUE_BULL_REDIS_PORT=99999
assert_probe "a *_FILE setting short-circuits -> 'unverified file-config'" "unverified file-config" \
  QUEUE_BULL_REDIS_HOST=127.0.0.1 QUEUE_BULL_REDIS_PASSWORD_FILE=/run/secrets/redis-pass
assert_probe "cluster nodes set -> 'unverified cluster-mode'" "unverified cluster-mode" \
  QUEUE_BULL_REDIS_CLUSTER_NODES="10.0.0.1:6379,10.0.0.2:6379"

# ── Self-check: prove assert_probe actually catches a wrong expectation ───
# Only fail() is redefined, to print to stdout in a subshell so its
# FAILURES increment does not pollute the real run; bash resolves it at
# call time, so the assert_probe under test is the same one every case
# above uses. Same pattern as tests/scripts/test-version-drift-tags.sh's
# self-check.
SELFTEST_OUTPUT="$(
  FAILURES=0
  fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }
  assert_probe "self-check: intentionally wrong expected value" "empty" \
    QUEUE_BULL_REDIS_HOST=127.0.0.1 QUEUE_BULL_REDIS_PASSWORD_FILE=/x
  echo "FAILURES=$FAILURES"
)"
if echo "$SELFTEST_OUTPUT" | grep -q "^FAILURES=1$"; then
  pass "self-check: assert_probe catches a wrong expected value"
else
  fail "self-check: assert_probe did not report the deliberately wrong case as a failure"
fi

echo ""
if [ "$FAILURES" -gt 0 ]; then
  echo "test-leader-probe.sh: $FAILURES case(s) failed"
  exit 1
fi

echo "test-leader-probe.sh: all cases passed"
