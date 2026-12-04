# Shared bats setup. Usage in a test file: `load test_helper` then call `setup_env` in setup().
REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"

setup_env() {
  export PATH="$BATS_TEST_DIRNAME/fake-gh:$PATH"
  export FAKE_GH_LOG="$BATS_TEST_TMPDIR/gh.log"
  export FAKE_GH_FIXTURES="$BATS_TEST_TMPDIR/fixtures"
  export DEFAULTS_CACHE="$BATS_TEST_TMPDIR/cache"
  mkdir -p "$FAKE_GH_FIXTURES"
  : >"$FAKE_GH_LOG"
  : >"$FAKE_GH_LOG.stdin"
}

# fixture <name> <json> [status]: create a per-test fixture (name = sanitized args).
fixture() {
  printf '%s\n' "$2" >"$FAKE_GH_FIXTURES/$1.json"
  [ -n "${3:-}" ] && printf '%s\n' "$3" >"$FAKE_GH_FIXTURES/$1.status"
  return 0
}

# gh_calls: print the call log; gh_bodies: print captured stdin bodies.
gh_calls() { cat "$FAKE_GH_LOG"; }
gh_bodies() { cat "$FAKE_GH_LOG.stdin"; }
