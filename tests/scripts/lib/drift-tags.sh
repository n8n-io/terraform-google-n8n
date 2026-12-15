#!/usr/bin/env bash
# Shared tag-selection and lookup helpers for
# tests/scripts/check-version-drift.sh, split out so
# tests/scripts/test-version-drift-tags.sh can exercise them offline (the
# lookups against a stub curl), with no network call and no inline python
# embedded in a curl pipeline.

# latest_release_tag
# Reads a GHCR tag-list response (the `{"name": ..., "tags": [...]}` JSON
# `GET /v2/<repo>/tags/list` returns) on stdin and prints the highest plain
# X.Y.Z release tag to stdout. The registry also lists prereleases (e.g.
# '1.11.0-preview.workerpools.1') and non-version tags such as
# 'artifacthub.io' and 'sha256-...' (artifact metadata); none of them is a
# "latest numbered release", and a non-numeric tag would raise in key() and
# turn into a bogus "lookup failed" if not filtered out first.
# Exits nonzero with nothing printed on invalid JSON or when no tag matches
# the X.Y.Z shape.
latest_release_tag() {
  python3 -c "
import json, re, sys
try:
    tags = json.load(sys.stdin)['tags']
except (json.JSONDecodeError, KeyError, TypeError):
    sys.exit(1)
numbered = [t for t in tags if re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+', t)]
if not numbered:
    sys.exit(1)
def key(v):
    return tuple(int(x) for x in v.split('.'))
print(sorted(numbered, key=key)[-1])
"
}

# latest_v_tag
# Reads one tag name per line on stdin (e.g. `git ls-remote --tags --refs`
# output with the `<sha>\trefs/tags/` prefix stripped) and prints the
# highest plain [v]X.Y.Z tag, as written. Prereleases, moving major tags
# such as 'v12', and anything else not of that shape are ignored. Exits
# nonzero with nothing printed when no tag matches.
latest_v_tag() {
  python3 -c "
import re, sys
numbered = [t for t in sys.stdin.read().split() if re.fullmatch(r'v?[0-9]+\.[0-9]+\.[0-9]+', t)]
if not numbered:
    sys.exit(1)
def key(v):
    return tuple(int(x) for x in v.lstrip('v').split('.'))
print(sorted(numbered, key=key)[-1])
"
}

# workflow_env_pins <workflow-file> <NAME>
# Prints every distinct value of a `NAME: value` line in a GitHub Actions
# workflow, one per line, with surrounding single or double quotes and a
# trailing `# comment` removed, so `'v1'`, `"v1"` and `v1` count as one
# value. Commented-out lines and references such as `${{ env.NAME }}` (which
# do not start with `NAME:`) are ignored. Prints nothing when NAME is unset.
workflow_env_pins() {
  sed -nE "s/^[[:space:]]*$2:[[:space:]]*[\"']?([^\"'[:space:]#]+)[\"']?.*/\1/p" "$1" | sort -u
}

# workflow_action_refs <workflow-file> <owner/repo>
# Prints every distinct ref of a `uses: <owner/repo>@<ref>` step in a GitHub
# Actions workflow, one per line, quotes stripped. A line counts only when it
# starts with a `uses:` key (with or without a leading `- `), so a comment
# that quotes the action is ignored. It is a line matcher, not a YAML parser:
# a `uses:` line inside a `run: |` block would also count.
workflow_action_refs() {
  sed -nE "s|^[[:space:]]*(-[[:space:]]+)?uses:[[:space:]]*[\"']?$2@([^\"'[:space:]#]+).*|\2|p" "$1" | sort -u
}

# git_latest_v_tag <repo-url>
# Prints the highest plain [v]X.Y.Z tag of a git repository, via
# `git ls-remote --tags --refs`, with no API call and no token. Exits 2 when
# ls-remote fails, even if it printed some tags first (a partial list could
# miss the newest tag and read as OK), and 1 when no tag has that shape.
# GIT_TERMINAL_PROMPT=0 stops a local run from waiting on a credential
# prompt. http.lowSpeedLimit/lowSpeedTime abort a transfer that stalls (less
# than 1 byte/s for 30 s), so a hung connection fails instead of blocking
# the report; a connection that never opens is bounded by the OS connect
# timeout.
git_latest_v_tag() {
  local tags
  tags="$(GIT_TERMINAL_PROMPT=0 git -c http.lowSpeedLimit=1 -c http.lowSpeedTime=30 \
    ls-remote --tags --refs "$1" 2>/dev/null)" || return 2
  printf '%s\n' "$tags" | sed 's#.*refs/tags/##' | latest_v_tag 2>/dev/null || return 1
}

# api_get <url> [curl args...]
# Optional stdin: a curl config (e.g. an Authorization header), read via
# -K - so a token never appears in argv. -q comes first so curl skips
# ~/.curlrc, which could otherwise turn on redirect following or tracing. No
# -L: a redirect is a failure, so a token is never forwarded to another host.
# Prints the body on HTTP 200. Otherwise prints nothing on stdout (the
# report) and a note with the status on stderr; a failed transfer prints
# HTTP none, so a rate limit can be told from a network error. The body goes
# to a temp file (-o), not stdout: curl truncates an output file before each
# --retry, but cannot rewind stdout, so a 5xx then 200 would otherwise come
# back as two JSON documents concatenated.
api_get() {
  local url="$1" body status
  shift
  body="$(mktemp)" || return 0
  status="$(curl -q -s --max-time 30 --retry 2 "$@" -o "$body" -w '%{http_code}' "$url")" || status=""
  if [ "$status" != "200" ]; then
    [ "$status" = "000" ] && status=""
    echo "note: lookup of ${url} returned HTTP ${status:-none}" >&2
  else
    cat "$body"
  fi
  rm -f "$body"
}

# github_latest_release <owner/repo>
# Prints the latest release's tag_name as published (e.g. v1.17.3), or
# nothing on failure. GH_TOKEN, else GITHUB_TOKEN, is sent as a curl config
# on stdin, to api.github.com only; with neither set the call is anonymous.
github_latest_release() {
  local token="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
  local url="https://api.github.com/repos/$1/releases/latest"
  if [ -n "$token" ]; then
    printf 'header = "Authorization: Bearer %s"\n' "$token" | api_get "$url" -K -
  else
    api_get "$url"
  fi | python3 -c "
import json, sys
try:
    print(json.load(sys.stdin).get('tag_name') or '')
except (ValueError, AttributeError):
    pass
" 2>/dev/null
}

# npm_latest_version <package>
# Prints the npm registry's `latest` dist-tag version, or nothing on failure.
# CI installs markdownlint-cli2 with npm, and the project publishes no GitHub
# Releases, so the registry is the source of truth for its pin. No token.
npm_latest_version() {
  api_get "https://registry.npmjs.org/$1/latest" | python3 -c "
import json, sys
try:
    print(json.load(sys.stdin).get('version') or '')
except (ValueError, AttributeError):
    pass
" 2>/dev/null
}
