#!/usr/bin/env bash
# Offline, deterministic regression test for tests/scripts/lib/drift-tags.sh:
# latest_release_tag, the GHCR tag filter check-version-drift.sh's
# check_n8n_chart pipes live registry output through, plus the workflow pin
# parsers and the lookup helpers. No network, no credentials: cases feed
# fixed fixtures, a stub curl, or real curl against a loopback server.
#
# Guards against a tag-parsing regression (picking a non-release tag, or
# sorting lexically instead of numerically) going unnoticed because the
# weekly/manual version-drift workflow that would otherwise catch it does
# not run on PRs (see .github/workflows/version-drift.yml).

set -uo pipefail

cd "$(dirname "$0")/../.."

# shellcheck source=lib/drift-tags.sh
source tests/scripts/lib/drift-tags.sh

FAILURES=0

fail() {
  echo "FAIL: $1" >&2
  FAILURES=$((FAILURES + 1))
}

pass() {
  echo "PASS: $1"
}

# assert_latest <case-name> <input-json> <expected-output-or-empty-for-failure>
assert_latest() {
  local name="$1" input="$2" expected="$3" actual rc
  actual="$(printf '%s' "$input" | latest_release_tag 2>/dev/null)"
  rc=$?
  if [ -n "$expected" ]; then
    if [ "$rc" -eq 0 ] && [ "$actual" = "$expected" ]; then
      pass "$name: latest_release_tag -> $actual"
    else
      fail "$name: expected '$expected', got rc=$rc output='$actual'"
    fi
  else
    if [ "$rc" -ne 0 ] && [ -z "$actual" ]; then
      pass "$name: latest_release_tag correctly failed with no output"
    else
      fail "$name: expected failure with no output, got rc=$rc output='$actual'"
    fi
  fi
}

# ── Case 1: real GHCR tag-list shape, mixing non-version tags ──────────────
# The exact shape https://ghcr.io/v2/n8n-io/n8n-helm-chart/n8n/tags/list
# returns: a 'name' field, release tags, 'artifacthub.io' metadata, a
# 'sha256-...' digest tag, and a prerelease tag.
REAL_SHAPE_FIXTURE='{"name":"n8n-io/n8n-helm-chart/n8n","tags":["1.0.0","1.1.0","1.2.0","1.3.0","1.4.0","1.5.0","1.6.0","1.7.0","1.8.0","1.9.0","1.10.0","1.11.0","1.12.0","1.13.0","1.14.0","artifacthub.io","1.15.0","sha256-768f9142e4f718894eb0c9fb8996a265d9f3c723309f25f0d99985fce5f2f3a8","1.11.0-preview.workerpools.1"]}'
assert_latest "real GHCR shape picks the highest release, ignoring non-version tags" \
  "$REAL_SHAPE_FIXTURE" "1.15.0"

# ── Case 2: numeric, not lexical, ordering ─────────────────────────────────
# Lexical string sort would put "1.9.0" after "1.10.0" (since '9' > '1'
# character-wise), making 1.9.0 look "latest". key() must sort on the
# integer tuple, not the raw string. The highest release comes first, so an
# implementation that skips sorting and takes the last match also fails.
assert_latest "numeric ordering: 1.10.0 beats 1.9.0 despite lexical order" \
  '{"tags":["1.10.0","1.9.0","1.2.0"]}' "1.10.0"

# ── Case 3: prerelease-only tag list -> failure ─────────────────────────────
# No plain X.Y.Z tag exists; must fail with no output rather than pick the
# prerelease or raise an uncaught exception.
assert_latest "prerelease-only list fails cleanly" \
  '{"tags":["1.11.0-preview.workerpools.1","artifacthub.io"]}' ""

# ── Case 4: invalid JSON -> failure ────────────────────────────────────────
assert_latest "invalid JSON fails cleanly" \
  'not json at all' ""

# ── Case 5: missing "tags" key -> failure ──────────────────────────────────
assert_latest "JSON with no tags key fails cleanly" \
  '{"name":"n8n-io/n8n-helm-chart/n8n"}' ""

# ── latest_v_tag: git ls-remote tag names, one per line ────────────────────
# assert_latest_v <case-name> <input-lines> <expected-output-or-empty>
assert_latest_v() {
  local actual rc=0
  actual="$(printf '%s\n' "$2" | latest_v_tag 2>/dev/null)" || rc=$?
  if [ -z "$3" ]; then
    if [ "$rc" -ne 0 ] && [ -z "$actual" ]; then pass "$1"; else fail "$1: expected failure, got rc=${rc} '${actual}'"; fi
  elif [ "$rc" -eq 0 ] && [ "$actual" = "$3" ]; then
    pass "$1"
  else
    fail "$1: expected '$3', got '${actual}'"
  fi
}

# Real checkov-action shape: moving major tags ('v12') next to vX.Y.Z tags,
# with the highest release listed first so lexical or last-match picks fail.
assert_latest_v "checkov-action tags: numeric max, moving 'v12' ignored" \
  $'v12\nv12.3150.0\nv12.1347.0\nv12.999.0\nv9' "v12.3150.0"
assert_latest_v "unprefixed tags are accepted and printed as written" \
  $'1.9.0\n1.10.0' "1.10.0"
assert_latest_v "major-only tags fail cleanly" $'v12\nv10' ""

# check <case-name> <condition>: evals the condition, passes when it is true.
check() { if eval "$2"; then pass "$1"; else fail "$1"; fi; }

# ── workflow_env_pins / workflow_action_refs: workflow fixture ─────────────
# One fixture with every shape the real terraform-tests.yml uses, plus the
# ones a future edit could introduce: a quoted top-level pin, unquoted and
# single-quoted job-level pins with the same value, a trailing comment, a
# commented-out pin, an `${{ env.X }}` reference, and a comment quoting the
# checkov action at an older ref.
WF_DIR="$(mktemp -d)"
cat >"$WF_DIR/wf.yml" <<'EOF'
env:
  TF_VERSION: "1.16.6"
  # TF_VERSION: "1.15.0"
jobs:
  a:
    env:
      HELM_VERSION: v4.3.0
    steps:
      - uses: hashicorp/setup-terraform@v3
        with:
          terraform_version: ${{ env.TF_VERSION }}
  b:
    env:
      HELM_VERSION: 'v4.3.0' # same pin as job a
      TFLINT_VERSION: "v0.64.0"
    steps:
      # Same pin as uses: bridgecrewio/checkov-action@v12.1.0 used to be
      - name: scan
        uses: bridgecrewio/checkov-action@v12.3126.0
  c:
    env:
      TFLINT_VERSION: "v0.65.0"
EOF
check "env pin: quoted top-level value, commented line and env reference ignored" \
  '[ "$(workflow_env_pins "$WF_DIR/wf.yml" TF_VERSION)" = "1.16.6" ]'
check "env pin: unquoted, single-quoted and commented values are one pin" \
  '[ "$(workflow_env_pins "$WF_DIR/wf.yml" HELM_VERSION)" = "v4.3.0" ]'
check "env pin: differing job values are both reported" \
  '[ "$(workflow_env_pins "$WF_DIR/wf.yml" TFLINT_VERSION)" = $'"'"'v0.64.0\nv0.65.0'"'"' ]'
check "env pin: an unset name prints nothing" \
  '[ -z "$(workflow_env_pins "$WF_DIR/wf.yml" MARKDOWNLINT_VERSION)" ]'
check "action ref: the active uses: step only, not a comment quoting it" \
  '[ "$(workflow_action_refs "$WF_DIR/wf.yml" bridgecrewio/checkov-action)" = "v12.3126.0" ]'
cat >"$WF_DIR/two-refs.yml" <<'EOF'
jobs:
  a:
    steps:
      - uses: bridgecrewio/checkov-action@v12.3126.0
  b:
    steps:
      - uses: "bridgecrewio/checkov-action@v12.3150.0"
EOF
check "action ref: a quoted ref counts, so two differing refs are both reported" \
  '[ "$(workflow_action_refs "$WF_DIR/two-refs.yml" bridgecrewio/checkov-action)" = $'"'"'v12.3126.0\nv12.3150.0'"'"' ]'
check "action ref: the real terraform-tests.yml has exactly one checkov-action ref" \
  '[ "$(workflow_action_refs .github/workflows/terraform-tests.yml bridgecrewio/checkov-action | wc -l | tr -d " ")" = 1 ]'
rm -rf "$WF_DIR"

# ── git_latest_v_tag, against a stub git ────────────────────────────────────
# The stub records its arguments, prints STUB_REFS as `git ls-remote --tags
# --refs` does and exits STUB_GIT_RC. A failed ls-remote must exit 2 even
# when it printed a plausible tag first, because a partial list could miss
# the newest tag.
GIT_ARGV="$(mktemp)"
git() { printf '%s\n' "$@" >"$GIT_ARGV"; printf '%s' "${STUB_REFS:-}"; return "${STUB_GIT_RC:-0}"; }
# assert_git_tag <case-name> <expected-rc> <expected-output>
assert_git_tag() {
  local actual rc=0
  actual="$(git_latest_v_tag https://example.invalid/repo.git)" || rc=$?
  if [ "$rc" -eq "$2" ] && [ "$actual" = "$3" ]; then pass "$1"; else fail "$1: expected rc=$2 '$3', got rc=${rc} '${actual}'"; fi
}
REFS=$'aaa\trefs/tags/v12\nbbb\trefs/tags/v12.3150.0\nccc\trefs/tags/v12.3126.0\n'
STUB_REFS="$REFS" assert_git_tag "git_latest_v_tag: highest vX.Y.Z tag" 0 "v12.3150.0"
check "git_latest_v_tag: a stalled transfer is aborted (low-speed limit set)" \
  'grep -qx "http.lowSpeedLimit=1" "$GIT_ARGV" && grep -qx "http.lowSpeedTime=30" "$GIT_ARGV"'
STUB_REFS="$REFS" STUB_GIT_RC=128 assert_git_tag "git_latest_v_tag: failed ls-remote exits 2 despite partial output" 2 ""
STUB_REFS=$'aaa\trefs/tags/v12\n' assert_git_tag "git_latest_v_tag: no vX.Y.Z tag exits 1" 1 ""
unset -f git
rm -f "$GIT_ARGV"

# ── api_get / github_latest_release, against a stub curl ───────────────────
# The stub records its arguments (one per line) and stdin, writes STUB_BODY
# to the -o file, prints STUB_CODE for -w '%{http_code}' (as real curl
# does), and exits STUB_RC. A shell function shadows the real curl for every
# call below, including inside $(...). lookup() runs a helper in a subshell
# with GH_TOKEN/GITHUB_TOKEN set only from TEST_GH_TOKEN/TEST_GITHUB_TOKEN,
# so a token in the caller's environment cannot leak in.
STUB_DIR="$(mktemp -d)"
curl() {
  local prev="" a want_code=0 out=""
  printf '%s\n' "$@" >"$STUB_DIR/argv"
  cat >"$STUB_DIR/stdin"
  for a in "$@"; do
    if [ "$prev" = "-w" ] && [ "$a" = '%{http_code}' ]; then want_code=1; fi
    if [ "$prev" = "-o" ]; then out="$a"; fi
    prev="$a"
  done
  [ -n "$out" ] && printf '%s' "${STUB_BODY:-}" >"$out"
  [ "$want_code" -eq 1 ] && printf '%s' "${STUB_CODE:-200}"
  return "${STUB_RC:-0}"
}
lookup() {
  (
    unset GH_TOKEN GITHUB_TOKEN
    [ -z "${TEST_GH_TOKEN:-}" ] || export GH_TOKEN="$TEST_GH_TOKEN"
    [ -z "${TEST_GITHUB_TOKEN:-}" ] || export GITHUB_TOKEN="$TEST_GITHUB_TOKEN"
    "$@"
  ) >"$STUB_DIR/out" 2>"$STUB_DIR/err" </dev/null
}
argv_safe() {
  [ "$(head -1 "$STUB_DIR/argv")" = "-q" ] \
    && ! grep -qE -- '^(-[A-Za-z]*L[A-Za-z]*|--location.*)$' "$STUB_DIR/argv"
}

TOKEN_MARKER="tok-$$-marker"
STUB_BODY='{"tag_name":"v1.17.3"}' TEST_GH_TOKEN="$TOKEN_MARKER" lookup github_latest_release hashicorp/terraform
check "github_latest_release prints tag_name" '[ "$(cat "$STUB_DIR/out")" = "v1.17.3" ]'
check "authenticated call: -q first (no ~/.curlrc), no redirect following" 'argv_safe'
check "GH_TOKEN is not in curl argv" '! grep -qF "$TOKEN_MARKER" "$STUB_DIR/argv"'
check "GH_TOKEN reaches curl on stdin via -K -" \
  'grep -qx -- "-K" "$STUB_DIR/argv" && [ "$(cat "$STUB_DIR/stdin")" = "header = \"Authorization: Bearer $TOKEN_MARKER\"" ]'
check "the token goes to api.github.com" \
  '[ "$(tail -1 "$STUB_DIR/argv")" = "https://api.github.com/repos/hashicorp/terraform/releases/latest" ]'
check "the token is not printed" '! grep -qF "$TOKEN_MARKER" "$STUB_DIR/out" "$STUB_DIR/err"'

STUB_BODY='{"tag_name":"v0.66.0"}' TEST_GITHUB_TOKEN="$TOKEN_MARKER-gh" lookup github_latest_release terraform-linters/tflint
check "GITHUB_TOKEN is the fallback, on stdin only" \
  'grep -qF "Bearer $TOKEN_MARKER-gh" "$STUB_DIR/stdin" && ! grep -qF "$TOKEN_MARKER" "$STUB_DIR/argv"'

STUB_BODY='{"tag_name":"v1.17.3"}' lookup github_latest_release hashicorp/terraform
check "no token: no -K, empty stdin, still resolves" \
  '! grep -qx -- "-K" "$STUB_DIR/argv" && [ ! -s "$STUB_DIR/stdin" ] && [ "$(cat "$STUB_DIR/out")" = "v1.17.3" ] && argv_safe'

STUB_BODY='{"message":"Bad credentials"}' STUB_CODE=401 lookup github_latest_release hashicorp/terraform
check "HTTP 401: nothing on stdout, status on stderr" \
  '[ ! -s "$STUB_DIR/out" ] && grep -qF "returned HTTP 401" "$STUB_DIR/err"'

STUB_BODY='' STUB_CODE=000 STUB_RC=7 lookup github_latest_release hashicorp/terraform
check "failed transfer: nothing on stdout, HTTP none on stderr" \
  '[ ! -s "$STUB_DIR/out" ] && grep -qF "returned HTTP none" "$STUB_DIR/err"'

# The weekly workflow sets GH_TOKEN for every lookup, so npm must not get it.
STUB_BODY='{"version":"0.23.2"}' TEST_GH_TOKEN="$TOKEN_MARKER" lookup npm_latest_version markdownlint-cli2
check "npm_latest_version reads version" '[ "$(cat "$STUB_DIR/out")" = "0.23.2" ] && argv_safe'
check "GH_TOKEN never reaches npm" \
  '! grep -qF "$TOKEN_MARKER" "$STUB_DIR/argv" "$STUB_DIR/stdin" && [ "$(tail -1 "$STUB_DIR/argv")" = "https://registry.npmjs.org/markdownlint-cli2/latest" ]'
unset -f curl
rm -rf "$STUB_DIR"

# ── api_get against real curl and a loopback server ────────────────────────
# The stub above cannot model --retry. A local server answers 503 to the
# first request and 200 to the next: api_get must print only the final body
# (a retry once concatenated both bodies into invalid JSON). It also checks
# a 401 reaches stderr with its status. Loopback only, no network.
LOOP_DIR="$(mktemp -d)"
python3 - "$LOOP_DIR/port" <<'EOF' &
import http.server, sys
seen = {"retry": 0}
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/401":
            code, body = 401, b'{"message":"Bad credentials"}'
        else:
            seen["retry"] += 1
            code, body = (503, b'{"message":"busy"}') if seen["retry"] == 1 else (200, b'{"tag_name":"v9.9.9"}')
        self.send_response(code)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Retry-After", "1")
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *args):
        pass
srv = http.server.HTTPServer(("127.0.0.1", 0), H)
with open(sys.argv[1] + ".tmp", "w") as f:
    f.write(str(srv.server_address[1]))
import os; os.rename(sys.argv[1] + ".tmp", sys.argv[1])
srv.serve_forever()
EOF
LOOP_PID=$!
# Stop the server even if the run is interrupted; reset after cleanup below.
trap 'kill "$LOOP_PID" 2>/dev/null; rm -rf "$LOOP_DIR"' EXIT
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$LOOP_DIR/port" ] && break; sleep 0.5; done
if [ -s "$LOOP_DIR/port" ]; then
  LOOP_URL="http://127.0.0.1:$(cat "$LOOP_DIR/port")"
  # --noproxy: a proxy in the environment must not route loopback requests.
  api_get "$LOOP_URL/retry" --noproxy '*' >"$LOOP_DIR/out" 2>"$LOOP_DIR/err"
  check "real curl: 503 then 200 prints only the final body" \
    '[ "$(cat "$LOOP_DIR/out")" = "{\"tag_name\":\"v9.9.9\"}" ] && [ ! -s "$LOOP_DIR/err" ]'
  api_get "$LOOP_URL/401" --noproxy '*' >"$LOOP_DIR/out" 2>"$LOOP_DIR/err"
  check "real curl: HTTP 401 prints nothing, status on stderr" \
    '[ ! -s "$LOOP_DIR/out" ] && grep -qF "returned HTTP 401" "$LOOP_DIR/err"'
else
  fail "real curl: the loopback server did not start"
fi
kill "$LOOP_PID" 2>/dev/null
wait "$LOOP_PID" 2>/dev/null
rm -rf "$LOOP_DIR"
trap - EXIT

# ── Self-check: prove the harness can actually fail ─────────────────────────
# Runs the real assert_latest with a deliberately wrong expected value in a
# subshell (so its FAILURES increment does not pollute the real run) and
# confirms it reports a failure, not a false pass. Only fail() is redefined,
# to print to stdout; bash resolves it at call time, so the assert_latest
# under test is the same one every case above uses. Follows the same
# pattern as tests/scripts/check-n8n-chart.sh's self-check.
SELFTEST_OUTPUT="$(
  FAILURES=0
  fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }
  assert_latest "self-check: intentionally wrong expected value" '{"tags":["1.15.0"]}' "9.9.9"
  echo "FAILURES=$FAILURES"
)"

if echo "$SELFTEST_OUTPUT" | grep -q "^FAILURES=1$"; then
  pass "self-check: an intentionally wrong expected value is correctly caught"
else
  fail "self-check: an intentionally wrong expected value was NOT caught; the assertion helper cannot be trusted. Output: ${SELFTEST_OUTPUT}"
fi

# ── Regression proof: the OLD inline filter would have failed case 1 ───────
# tests/scripts/check-version-drift.sh used to filter with
# `numbered = [t for t in tags if '-' not in t]` inline in the curl pipeline
# before this change moved the logic into latest_release_tag. That old
# filter keeps 'artifacthub.io' (no '-') and 'sha256-...' (has a '-', so it
# IS excluded by luck) but still lets 'artifacthub.io' through, then
# key() raises ValueError on it when split on '.' and int()-converted,
# turning the whole lookup into a silent "lookup failed" instead of
# resolving 1.15.0. This proves the new regression test actually has teeth
# against that old logic, not just against a hypothetical.
OLD_FILTER_WORKDIR="$(mktemp -d)"
trap 'rm -rf "$OLD_FILTER_WORKDIR"' EXIT
cat >"$OLD_FILTER_WORKDIR/old-latest-release-tag.sh" <<'EOF'
#!/usr/bin/env bash
latest_release_tag() {
  python3 -c "
import json, sys
try:
    tags = json.load(sys.stdin)['tags']
except (json.JSONDecodeError, KeyError, TypeError):
    sys.exit(1)
numbered = [t for t in tags if '-' not in t]
if not numbered:
    sys.exit(1)
def key(v):
    return tuple(int(x) for x in v.split('.'))
print(sorted(numbered, key=key)[-1])
"
}
EOF
# shellcheck source=/dev/null
source "$OLD_FILTER_WORKDIR/old-latest-release-tag.sh"
OLD_FILTER_OUTPUT="$(printf '%s' "$REAL_SHAPE_FIXTURE" | latest_release_tag 2>/dev/null)"
OLD_FILTER_RC=$?
if [ "$OLD_FILTER_RC" -ne 0 ] && [ -z "$OLD_FILTER_OUTPUT" ]; then
  pass "regression proof: the old '-' not in t filter fails on the real GHCR fixture (rc=$OLD_FILTER_RC), confirming this test would have caught the regression"
else
  fail "regression proof: the old filter unexpectedly succeeded with output='$OLD_FILTER_OUTPUT'; this test would NOT have caught the regression"
fi
# Restore the real latest_release_tag for anything running after this point.
# shellcheck source=lib/drift-tags.sh
source tests/scripts/lib/drift-tags.sh

echo ""
if [ "$FAILURES" -gt 0 ]; then
  echo "test-version-drift-tags.sh: ${FAILURES} check(s) failed" >&2
  exit 1
fi

echo "test-version-drift-tags.sh: all checks passed"
