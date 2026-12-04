#!/usr/bin/env bash
# shellcheck disable=SC2034  # DEVIATIONS and API_STATUS are read by callers
# Shared helpers, sourced by bin/defaults and the tests. Bash 3.2 compatible.

DEFAULTS_ROOT="${DEFAULTS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
DEVIATIONS=0
API_STATUS=""

# Per-run scratch dir. Deviations are appended to $DEFAULTS_CACHE/deviations so
# counts survive subshells (ruling R1). bin/defaults removes it on exit when we made it.
common_setup() {
  if [ -z "${DEFAULTS_CACHE:-}" ]; then
    DEFAULTS_CACHE="$(mktemp -d "${TMPDIR:-/tmp}/defaults.XXXXXX")"
    DEFAULTS_CACHE_OWNED=1
  fi
  export DEFAULTS_CACHE
  mkdir -p "$DEFAULTS_CACHE"
  : >>"$DEFAULTS_CACHE/deviations"
}

common_cleanup() {
  if [ "${DEFAULTS_CACHE_OWNED:-0}" = 1 ] && [ -n "${DEFAULTS_CACHE:-}" ]; then
    rm -rf "$DEFAULTS_CACHE"
  fi
}

# config <jq-filter>: print a value from defaults.json (override: DEFAULTS_CONFIG).
config() {
  jq -r "$1" "${DEFAULTS_CONFIG:-$DEFAULTS_ROOT/defaults.json}"
}

# report <repo> <area> <message>: a deviation.
report() {
  printf '%s\t%s\t%s\n' "$1" "$2" "$3"
  DEVIATIONS=1
  printf '%s\t%s\t%s\n' "$1" "$2" "$3" >>"$DEFAULTS_CACHE/deviations"
}

# info <repo> <area> <message>: same line format, not a deviation.
info() {
  printf '%s\t%s\t%s\n' "$1" "$2" "$3"
}

# deviation_count: number of deviations reported, subshells included.
deviation_count() {
  wc -l <"$DEFAULTS_CACHE/deviations" | tr -d ' '
}

# api <gh api args...>: body on stdout, HTTP status in API_STATUS. $(api ...) runs in a
# subshell and loses the global, so the status is also written to
# $DEFAULTS_CACHE/last_status and gh's stderr to $DEFAULTS_CACHE/last_stderr (both
# skipped when DEFAULTS_CACHE is unset). Never fails on 4xx/5xx; a transport error
# (no output) gives status 000.
# Do NOT pass --paginate, --include or --jq to api: it adds --include itself. For lists
# call `gh api --paginate` directly; pipe bodies to jq.
api() {
  local out status errfile=/dev/null
  [ -n "${DEFAULTS_CACHE:-}" ] && errfile="$DEFAULTS_CACHE/last_stderr"
  out="$(gh api --include "$@" 2>"$errfile")" || true
  status="$(printf '%s\n' "$out" | head -n 1 | tr -d '\r' | awk '{print $2}')"
  case "$status" in
    [0-9][0-9][0-9]) ;;
    *) status=000 ;;
  esac
  API_STATUS="$status"
  [ -n "${DEFAULTS_CACHE:-}" ] && printf '%s\n' "$status" >"$DEFAULTS_CACHE/last_status"
  # body = everything after the first blank line (CRLF tolerated)
  printf '%s\n' "$out" | awk 'body { print } /^\r?$/ && !body { body = 1 }'
  return 0
}

# is_free_private <repo-json>: true when the repo is private. All owners are on
# the Free plan, so private implies no rulesets / secret scanning.
is_free_private() {
  printf '%s' "$1" | jq -e '.private == true' >/dev/null 2>&1
}

# git_url <owner/name[.wiki]>: remote URL for clone/fetch/push. SSH by default;
# DEFAULTS_GIT_BASE (tests) points at local remotes instead.
git_url() {
  if [ -n "${DEFAULTS_GIT_BASE:-}" ]; then
    printf '%s/%s.git\n' "$DEFAULTS_GIT_BASE" "$1"
  else
    printf 'git@github.com:%s.git\n' "$1"
  fi
}

# git_noninteractive: make git and ssh fail instead of prompting (exports; keeps a preset ssh command).
git_noninteractive() {
  export GIT_TERMINAL_PROMPT=0
  export GIT_SSH_COMMAND="${GIT_SSH_COMMAND:-ssh -o BatchMode=yes}"
}
