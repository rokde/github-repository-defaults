# Helpers for tests that need local bare repos (DEFAULTS_GIT_BASE). Needs test_helper loaded.
SHA_CO=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
SHA_DEF=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb

git_setup() {
  export DEFAULTS_GIT_BASE="$BATS_TEST_TMPDIR/gitbase"
  export DEFAULTS_SHA=$SHA_DEF
  mkdir -p "$DEFAULTS_GIT_BASE" "$DEFAULTS_CACHE"
  # resolve_sha pre-seeded: no network
  printf '%s\n' "$SHA_CO" >"$DEFAULTS_CACHE/sha_actions_checkout_v4"
}

# mkbare <owner/repo> <srcdir>: commit srcdir into a bare repo on main.
mkbare() {
  git -C "$2" init -q -b main
  git -C "$2" add -A
  git -C "$2" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
  mkdir -p "$DEFAULTS_GIT_BASE/$(dirname "$1")"
  git clone -q --bare "$2" "$DEFAULTS_GIT_BASE/$1.git"
}

# plain_repo <owner/repo>: a Laravel-ish repo with tests.yml; registers the repo json.
plain_repo() {
  local src="$BATS_TEST_TMPDIR/src_${1//\//_}"
  mkdir -p "$src/.github/workflows"
  cp "$REPO_ROOT/tests/fixtures/ci/tests.yml" "$src/.github/workflows/tests.yml"
  printf '{}\n' >"$src/composer.json"
  printf 'x\n' >"$src/.github/workflows/update-changelog.yml"
  mkbare "$1" "$src"
  repo_fx "$1"
}

repo_fx() {
  fixture "api_repos_${1//\//_}" '{"default_branch":"main","private":false}'
}

# bare_files <owner/repo> [ref]: file list of a branch of the bare repo.
bare_files() {
  git -C "$DEFAULTS_GIT_BASE/$1.git" ls-tree -r --name-only "${2:-main}"
}

# stage <repo> <dir>: files_stage under `run` (bats' DEBUG trap clobbers PIPESTATUS in
# lib/dependabot.sh otherwise) and assert it printed nothing alarming.
stage() {
  run files_stage "$1" "$2"
  [ "$status" -eq 0 ]
  [[ "$output" != *"integer expression"* ]]
}

# no_call <pattern>: fail when a logged gh call matches (safe mid-test, unlike `! cmd`).
no_call() {
  if gh_calls | grep -q -- "$1"; then
    echo "unexpected gh call matching: $1" >&2
    return 1
  fi
}
