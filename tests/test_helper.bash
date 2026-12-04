# Shared bats setup. Usage in a test file: `load test_helper` then call `setup_env` in setup().
REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"

setup_env() {
  export PATH="$BATS_TEST_DIRNAME/fake-gh:$PATH"
  export FAKE_GH_LOG="$BATS_TEST_TMPDIR/gh.log"
  export FAKE_GH_FIXTURES="$BATS_TEST_TMPDIR/fixtures"
  export DEFAULTS_CACHE="$BATS_TEST_TMPDIR/cache"
  # never touch the real App key
  export DEFAULTS_APP_KEY_FILE="${DEFAULTS_APP_KEY_FILE:-$BATS_TEST_TMPDIR/app.pem}"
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

# gql_name <args...>: fixture name of a call with these args (e.g. api graphql -f ...).
gql_name() {
  local name
  name="$(printf '%s' "$*" | LC_ALL=C sed 's/[^A-Za-z0-9._-]/_/g; s/__*/_/g')"
  [ "${#name}" -gt 150 ] && name="${name:0:100}-$(printf '%s' "$name" | cksum | cut -d' ' -f1)"
  printf '%s' "$name"
}

# gh_calls: print the call log; gh_bodies: print captured stdin bodies.
gh_calls() { cat "$FAKE_GH_LOG"; }
gh_bodies() { cat "$FAKE_GH_LOG.stdin"; }

# app_env: a configured App with a generated (never committed) test key and a fixed clock.
# Needs lib/common.sh and lib/app.sh sourced, and DEFAULTS_CONFIG pointing at a writable copy.
app_env() {
  export DEFAULTS_APP_KEY_FILE="$BATS_TEST_TMPDIR/app.pem"
  export DEFAULTS_NOW=1800000000
  export DEFAULTS_OPEN=true
  openssl genrsa -out "$DEFAULTS_APP_KEY_FILE" 2048 2>/dev/null
  chmod 600 "$DEFAULTS_APP_KEY_FILE"
  local tmp="$DEFAULTS_CONFIG.tmp"
  jq '.app = {id: 4242, slug: "repository-defaults-rokde"}' "$DEFAULTS_CONFIG" >"$tmp" && mv "$tmp" "$DEFAULTS_CONFIG"
}

# jwt_fixture <path> <json> [status]: fixture for an App-authenticated GET (the JWT is in argv).
jwt_fixture() {
  local jwt name
  jwt="$(app_jwt)"
  name="$(printf '%s' "api $1 -H Authorization: Bearer $jwt" | LC_ALL=C sed 's/[^A-Za-z0-9._-]/_/g; s/__*/_/g')"
  if [ "${#name}" -gt 150 ]; then
    name="${name:0:100}-$(printf '%s' "$name" | cksum | cut -d' ' -f1)"
  fi
  fixture "$name" "$2" "${3:-}"
}
