#!/usr/bin/env bats
load test_helper
load git_helper
bats_require_minimum_version 1.5.0

setup() {
  setup_env
  export DEFAULTS_CONFIG="$BATS_TEST_TMPDIR/defaults.json"
  jq '.settings_only = ["rokde/beacon-core"]' "$REPO_ROOT/defaults.json" >"$DEFAULTS_CONFIG"
  for f in common repos dependabot pinning ci badges ruleset files pr; do
    # shellcheck source=/dev/null
    . "$REPO_ROOT/lib/$f.sh"
  done
  common_setup
  git_setup
  W="$BATS_TEST_TMPDIR/work"
  PULLS=api_repos_o_plain_pulls_head_o_chore_repository-defaults_state_open
}

# compliant: apply the standard to the bare repo once, so staging finds nothing to do.
make_compliant() {
  plain_repo o/plain
  stage o/plain "$BATS_TEST_TMPDIR/w0"
  git -C "$BATS_TEST_TMPDIR/w0" add -A
  git -C "$BATS_TEST_TMPDIR/w0" -c user.name=t -c user.email=t@example.com commit -q -m std
  git -C "$BATS_TEST_TMPDIR/w0" push -q origin HEAD:main
}

@test "new PR: commit, push branch, POST pulls, print number" {
  plain_repo o/plain
  fixture "$PULLS" '[]'
  fixture api_-X_POST_repos_o_plain_pulls_--input_- '{"number":7}'
  stage o/plain "$W"
  run pr_open_or_update o/plain "$W"
  [ "$status" -eq 0 ]
  [ "$output" = 7 ]
  bare_files o/plain chore/repository-defaults | grep -q '^.github/dependabot.yml$'
  [ "$(git -C "$DEFAULTS_GIT_BASE/o/plain.git" log -1 --format=%an chore/repository-defaults)" = defaults-bot ]
  [ "$(git -C "$DEFAULTS_GIT_BASE/o/plain.git" log -1 --format=%s chore/repository-defaults)" = "chore: apply repository defaults" ]
  gh_bodies | grep -v "^---$" | jq -e -s '.[0] | .title == "chore: apply repository defaults" and .head == "chore/repository-defaults" and .base == "main" and (.body | length > 0)' >/dev/null
}

@test "second apply on a compliant repo: no commit, no push, no PR call" {
  make_compliant
  : >"$FAKE_GH_LOG"
  before="$(git -C "$DEFAULTS_GIT_BASE/o/plain.git" rev-parse --all)"
  stage o/plain "$W"
  [ -z "$(git -C "$W" status --porcelain -uall)" ]
  run pr_open_or_update o/plain "$W"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(git -C "$DEFAULTS_GIT_BASE/o/plain.git" rev-parse --all)" = "$before" ]
  no_call pulls
}

@test "existing open PR by us: force-push, no create" {
  plain_repo o/plain
  fixture "$PULLS" '[{"number":4}]'
  fixture api_repos_o_plain_pulls_4_commits '[{"commit":{"author":{"name":"defaults-bot"}}}]'
  # stale branch with unrelated history: force is needed
  git -C "$BATS_TEST_TMPDIR/src_o_plain" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m stale
  git -C "$BATS_TEST_TMPDIR/src_o_plain" push -q "$DEFAULTS_GIT_BASE/o/plain.git" HEAD:refs/heads/chore/repository-defaults
  stage o/plain "$W"
  run pr_open_or_update o/plain "$W"
  [ "$status" -eq 0 ]
  [ "$output" = 4 ]
  no_call POST
  bare_files o/plain chore/repository-defaults | grep -q '^.github/dependabot.yml$'
}

@test "second apply with an open identical bot PR: no push, no POST, number printed" {
  plain_repo o/plain
  fixture "$PULLS" '[]'
  fixture api_-X_POST_repos_o_plain_pulls_--input_- '{"number":7}'
  stage o/plain "$W"
  run pr_open_or_update o/plain "$W"
  [ "$output" = 7 ]
  fixture "$PULLS" '[{"number":7}]'
  fixture api_repos_o_plain_pulls_7_commits '[{"commit":{"author":{"name":"defaults-bot"}}}]'
  : >"$FAKE_GH_LOG"
  before="$(git -C "$DEFAULTS_GIT_BASE/o/plain.git" rev-parse --all)"
  sleep 1 # a re-commit would get a new timestamp, hence a new sha
  stage o/plain "$BATS_TEST_TMPDIR/w2"
  run pr_open_or_update o/plain "$BATS_TEST_TMPDIR/w2"
  [ "$status" -eq 0 ]
  [ "$output" = 7 ]
  [ "$(git -C "$DEFAULTS_GIT_BASE/o/plain.git" rev-parse --all)" = "$before" ]
  no_call POST
}

@test "PR with a foreign commit: reported, not pushed" {
  plain_repo o/plain
  fixture "$PULLS" '[{"number":4}]'
  fixture api_repos_o_plain_pulls_4_commits '[{"commit":{"author":{"name":"defaults-bot"}}},{"commit":{"author":{"name":"Rok"}}}]'
  stage o/plain "$W"
  run pr_open_or_update o/plain "$W"
  [ "$status" -eq 0 ]
  [ "$output" = $'o/plain\tpr\tpr edited, not touched' ]
  if git -C "$DEFAULTS_GIT_BASE/o/plain.git" rev-parse -q --verify refs/heads/chore/repository-defaults; then false; fi
}

@test "empty and settings-only repos: pr_open_or_update does nothing" {
  fixture api_repos_o_empty '{"private":false}'
  run pr_open_or_update o/empty "$W"
  [ "$output" = $'o/empty\tfiles\tempty: files skipped' ]
  run pr_open_or_update rokde/beacon-core "$W"
  [ "$output" = $'rokde/beacon-core\tfiles\tfiles skipped (settings only)' ]
  no_call pulls
}

# --- gated ---

gated_repo() { # <workflow-content-file>
  local src="$BATS_TEST_TMPDIR/src_g"
  mkdir -p "$src/.github/workflows"
  [ -n "${1:-}" ] && cp "$1" "$src/.github/workflows/ci.yml"
  mkbare o/plain "$src"
  repo_fx o/plain
  fixture api_repos_o_plain_actions_permissions '{"enabled":true,"allowed_actions":"all","sha_pinning_required":false}'
}

@test "gated: unpinned ref on main waits for the PR number" {
  gated_repo "$REPO_ROOT/tests/fixtures/ci/ci-unpinned.yml"
  fixture "$PULLS" '[{"number":9}]'
  run gated_check o/plain
  [ "$output" = $'o/plain\tactions\tsha_pinning_required: waiting for PR #9' ]
  run gated_apply o/plain
  [ "$output" = $'o/plain\tactions\tsha_pinning_required: waiting for PR #9' ]
  no_call PUT
}

@test "gated: unpinned and no PR says waiting for defaults PR" {
  gated_repo "$REPO_ROOT/tests/fixtures/ci/ci-unpinned.yml"
  fixture "$PULLS" '[]'
  run gated_check o/plain
  [ "$output" = $'o/plain\tactions\tsha_pinning_required: waiting for defaults PR' ]
}

@test "gated: all pinned reports off, apply PUTs sha_pinning_required true" {
  gated_repo
  mkdir -p "$BATS_TEST_TMPDIR/p"
  src="$BATS_TEST_TMPDIR/src_g"
  printf 'jobs:\n  a:\n    steps:\n      - uses: actions/checkout@%s # v4\n' "$SHA_CO" >"$src/.github/workflows/x.yml"
  git -C "$src" add -A; git -C "$src" -c user.name=t -c user.email=t@example.com commit -q -m p
  git -C "$src" push -q "$DEFAULTS_GIT_BASE/o/plain.git" HEAD:main
  run gated_check o/plain
  [[ "$output" == *$'o/plain\tactions\tsha_pinning_required: off (want on)'* ]] || false
  no_call PUT
  run gated_apply o/plain
  [ -z "$output" ]
  gh_calls | grep -q 'PUT repos/o/plain/actions/permissions --input -'
  gh_bodies | grep -v "^---$" | jq -e -s 'any(.[]; . == {"enabled":true,"allowed_actions":"all","sha_pinning_required":true})' >/dev/null
}

@test "gated: already on is silent" {
  gated_repo
  fixture api_repos_o_plain_actions_permissions '{"enabled":true,"sha_pinning_required":true}'
  run gated_check o/plain
  [ -z "$output" ]
  run gated_apply o/plain
  no_call PUT
}

@test "gated: ci.yml with tests-passed sets GATED_CI_READY, no ruleset call" {
  gated_repo "$REPO_ROOT/tests/fixtures/ci/ci-migrated.yml"
  fixture "$PULLS" '[]'
  GATED_CI_READY=0
  gated_check o/plain
  [ "$GATED_CI_READY" = 1 ]
  GATED_CI_READY=0
  gated_apply o/plain
  [ "$GATED_CI_READY" = 1 ]
  no_call rulesets
}

@test "gated: no tests-passed leaves GATED_CI_READY 0 and makes no ruleset call" {
  gated_repo "$REPO_ROOT/tests/fixtures/ci/ci-unpinned.yml"
  fixture "$PULLS" '[]'
  GATED_CI_READY=1
  gated_apply o/plain
  [ "$GATED_CI_READY" = 0 ]
  no_call rulesets
}

@test "gated: empty repo skipped, settings-only repo still gated" {
  fixture api_repos_o_empty '{"private":false}'
  run gated_check o/empty
  [ "$output" = $'o/empty\tactions\tempty: skipped' ]
  gated_repo
  fixture api_repos_rokde_beacon-core '{"default_branch":"main","private":false}'
  mkdir -p "$DEFAULTS_GIT_BASE/rokde"
  git clone -q --bare "$BATS_TEST_TMPDIR/src_g" "$DEFAULTS_GIT_BASE/rokde/beacon-core.git"
  fixture api_repos_rokde_beacon-core_actions_permissions '{"sha_pinning_required":false}'
  run gated_check rokde/beacon-core
  [[ "$output" == *"sha_pinning_required: off (want on)"* ]]
}

@test "gated: clone failure is a deviation, not an info skip" {
  repo_fx o/gone
  fixture api_repos_o_gone_actions_permissions '{"sha_pinning_required":false}'
  run gated_check o/gone
  [ "$output" = $'o/gone\tactions\tclone failed: skipped' ]
  [ "$(deviation_count)" -eq 1 ]
}

@test "gated: default_branch set but remote has no commits: empty, info, no deviation" {
  mkdir -p "$DEFAULTS_GIT_BASE/o"
  git init -q --bare "$DEFAULTS_GIT_BASE/o/hollow.git"
  repo_fx o/hollow
  run gated_apply o/hollow
  [ "$output" = $'o/hollow\tactions\tempty: skipped' ]
  [ "$(deviation_count)" -eq 0 ]
  [ "$(gh_calls | wc -l | tr -d ' ')" -eq 1 ]
}
