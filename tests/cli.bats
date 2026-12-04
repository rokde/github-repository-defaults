#!/usr/bin/env bats
load test_helper
load git_helper
bats_require_minimum_version 1.5.0

setup() {
  setup_env
  git_setup
  export DEFAULTS_CONFIG="$BATS_TEST_TMPDIR/defaults.json"
  jq '.owners = ["o"] | .exclude = ["o/ex"] | .settings_only = ["o/ok", "o/bad"] | .workflow_release = []' \
    "$REPO_ROOT/defaults.json" >"$DEFAULTS_CONFIG"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/common.sh"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/ruleset.sh"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/app.sh"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/settings.sh"
  CLI="$REPO_ROOT/bin/defaults"
  unset DEFAULTS_CACHE
  # a created and installed App (generated test key), org secret and variable present
  app_env
  fixture api_users_o '{"type":"Organization"}'
  jwt_fixture orgs/o/installation '{"id":9}'
  fixture api_orgs_o_actions_secrets_DEFAULTS_APP_PRIVATE_KEY '{}'
  fixture api_orgs_o_actions_variables_DEFAULTS_APP_ID '{}'
  fixture api_user '{"login":"me"}'
  fixture api_repos_o_.github '{"name":".github"}'
  fixture api_repos_o_.github_contents_.github_FUNDING.yml \
    "{\"sha\":\"s\",\"content\":\"$(base64 <"$REPO_ROOT/templates/FUNDING.yml" | tr -d '\n')\"}"
}

repo_body() { # <full> [jq-overrides]
  jq -nc --arg f "$1" '{full_name:$f, owner:{login:"o"}, private:false, archived:false, fork:false,
    is_template:false, mirror_url:null, default_branch:"main",
    allow_squash_merge:true, allow_merge_commit:false, allow_rebase_merge:false,
    squash_merge_commit_title:"PR_TITLE", squash_merge_commit_message:"PR_BODY",
    allow_auto_merge:true, delete_branch_on_merge:true, allow_update_branch:true,
    has_wiki:false, has_projects:false,
    security_and_analysis:{secret_scanning:{status:"enabled"}, secret_scanning_push_protection:{status:"enabled"}}}' \
    | jq -c "${2:-.}"
}

# api_fx <name> <repo-body-overrides>: settings, actions and ruleset fixtures of a compliant repo.
api_fx() {
  local r="o/$1" p="api_repos_o_$1"
  fixture "$p" "$(repo_body "$r" "${2:-.}")"
  fixture "${p}_vulnerability-alerts" '' 204
  fixture "${p}_automated-security-fixes" '{"enabled":true}'
  fixture "${p}_actions_permissions" '{"enabled":true,"allowed_actions":"all","sha_pinning_required":true}'
  fixture "${p}_rulesets_includes_parents_false" '[{"id":7,"name":"protected-main"}]'
  fixture "${p}_rulesets_7" "$(ruleset_desired_json 0)"
  fixture "${p}_branches_main_protection" '{"message":"Branch not protected"}' 404
  fixture "$(gql_name api graphql -f "query=$_SPONSORSHIPS_QUERY" -f owner=o -f "name=$1")" \
    '{"data":{"repository":{"id":"R_1","hasSponsorshipsEnabled":true}}}'
}

# bare_plain <name>: an empty-workflow bare repo o/<name>.
bare_plain() {
  local src="$BATS_TEST_TMPDIR/src_$1"
  mkdir -p "$src"
  printf 'x\n' >"$src/README.md"
  mkbare "o/$1" "$src"
}

listing() { # <names...>
  local json="[" sep="" n
  for n in "$@"; do
    json="$json$sep{\"full_name\":\"o/$n\",\"owner\":{\"login\":\"o\"}}"
    sep=","
  done
  fixture 'api_--paginate_orgs_o_repos_per_page_100_type_all' "$json]"
}

@test "check: one deviating repo exits 1 with the summary" {
  bare_plain ok; bare_plain bad
  api_fx ok; api_fx bad '.allow_merge_commit=true'
  listing ok bad
  run "$CLI" check
  [ "$status" -eq 1 ]
  [[ "$output" == *$'o/bad\tsettings\tallow_merge_commit: true (want false)'* ]] || false
  [ "${lines[${#lines[@]}-1]}" = "2 repos, 1 deviations, 0 skipped" ]
}

@test "check: all compliant exits 0" {
  bare_plain ok
  api_fx ok
  listing ok
  run "$CLI" check
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'o/ok\tfiles\tfiles skipped (settings only)\n1 repos, 0 deviations, 0 skipped')" ]
}

@test "check: excluded repo argument is not in scope, no funding, exit 0" {
  run "$CLI" check o/ex
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'o/ex\tscope\tnot in scope\n0 repos, 0 deviations, 1 skipped')" ]
  no_call '\.github'
  no_call 'repos/o/ex'
}

@test "check: archived and foreign-owner arguments are not in scope" {
  api_fx old '.archived=true'
  run "$CLI" check o/old x/other
  [ "$status" -eq 0 ]
  [[ "$output" == *$'o/old\tscope\tnot in scope'* ]] || false
  [[ "$output" == *$'x/other\tscope\tnot in scope'* ]] || false
  [ "${lines[${#lines[@]}-1]}" = "0 repos, 0 deviations, 2 skipped" ]
}

@test "check: a 403 repo is reported and the next repo is still processed" {
  bare_plain ok; bare_plain bad
  api_fx ok
  fixture api_repos_o_forbidden '{"message":"Forbidden"}' 403
  run "$CLI" check o/forbidden o/ok
  [ "$status" -eq 1 ]
  [[ "$output" == *$'o/forbidden\trepo\tcannot read repository (HTTP 403)'* ]] || false
  [[ "$output" == *$'o/ok\tfiles\tfiles skipped (settings only)'* ]] || false
  [ "${lines[${#lines[@]}-1]}" = "2 repos, 1 deviations, 0 skipped" ]
}

@test "usage error exits 2" {
  run "$CLI" bogus
  [ "$status" -eq 2 ]
}

# apply on a repo with a migrated ci.yml: opens the defaults PR and the ruleset gets the check.
pr_repo() {
  local src="$BATS_TEST_TMPDIR/src_pr"
  mkdir -p "$src/.github/workflows"
  cp "$REPO_ROOT/tests/fixtures/ci/ci-migrated.yml" "$src/.github/workflows/ci.yml"
  printf '{}\n' >"$src/composer.json"
  mkbare o/pr "$src"
  api_fx pr
  fixture api_repos_o_pr_rulesets_includes_parents_false '[]'
  fixture api_repos_o_pr_pulls_head_o_chore_repository-defaults_state_open '[]'
  fixture api_-X_POST_repos_o_pr_pulls_--input_- '{"number":7}'
}

@test "apply: prints the PR URL before the summary" {
  pr_repo
  run "$CLI" apply o/pr
  [[ "$output" == *$'PRs:\nhttps://github.com/o/pr/pull/7\n1 repos,'* ]] || false
  [ "${lines[${#lines[@]}-1]}" = "1 repos, 0 deviations, 0 skipped" ]
  [ "$status" -eq 0 ]
}

@test "apply: ci ready means the ruleset is created with the required check" {
  pr_repo
  run "$CLI" apply o/pr
  gh_calls | grep -q 'POST repos/o/pr/rulesets --input -'
  gh_bodies | grep -q required_status_checks
}

@test "apply: without ci the ruleset has no required check" {
  bare_plain ok
  api_fx ok
  fixture api_repos_o_ok_rulesets_includes_parents_false '[]'
  run "$CLI" apply o/ok
  [ "$status" -eq 0 ]
  gh_calls | grep -q 'POST repos/o/ok/rulesets --input -'
  no_call pulls
  if gh_bodies | grep -q required_status_checks; then false; fi
}

@test "check: unreadable repo in the owner listing is reported, next repo still processed" {
  bare_plain ok
  api_fx ok
  fixture api_repos_o_locked '{"message":"Forbidden"}' 403
  listing locked ok
  run "$CLI" check
  [ "$status" -eq 1 ]
  [[ "$output" == *$'o/locked\trepo\tcannot read repository (HTTP 403)'* ]] || false
  [[ "$output" == *$'o/ok\tfiles\tfiles skipped (settings only)'* ]] || false
  [ "${lines[${#lines[@]}-1]}" = "2 repos, 1 deviations, 0 skipped" ]
}

# compliant_ci_repo: o/pr with a migrated ci.yml, all standard files already on main, and a
# ruleset that already contains the required check.
compliant_ci_repo() {
  pr_repo
  run bash -c '
    set -e
    for f in common repos dependabot pinning ci badges ruleset files pr; do . "$1/lib/$f.sh"; done
    DEFAULTS_CACHE="$2/c0"; common_setup
    files_stage o/pr "$2/w0"
    git -C "$2/w0" add -A
    git -C "$2/w0" -c user.name=t -c user.email=t@example.com commit -q -m std
    git -C "$2/w0" push -q origin HEAD:main
  ' _ "$REPO_ROOT" "$BATS_TEST_TMPDIR"
  [ "$status" -eq 0 ]
  fixture api_repos_o_pr_rulesets_includes_parents_false '[{"id":7,"name":"protected-main"}]'
  fixture api_repos_o_pr_rulesets_7 "$(ruleset_desired_json 1)"
  : >"$FAKE_GH_LOG"
}

@test "check: ready ci and a ruleset with the required check is fully compliant" {
  compliant_ci_repo
  run "$CLI" check o/pr
  [ "$status" -eq 0 ]
  [ "$output" = "1 repos, 0 deviations, 0 skipped" ]
}

@test "check: ready ci and a ruleset without the required check reports a ruleset deviation" {
  compliant_ci_repo
  fixture api_repos_o_pr_rulesets_7 "$(ruleset_desired_json 0)"
  run "$CLI" check o/pr
  [ "$status" -eq 1 ]
  [[ "$output" == *$'o/pr\truleset\tprotected-main: differs'* ]]
}

@test "check: no app yet reports one line and makes no JWT or owner calls" {
  bare_plain ok
  api_fx ok
  listing ok
  jq '.app.id = null' "$DEFAULTS_CONFIG" >"$DEFAULTS_CONFIG.t" && mv "$DEFAULTS_CONFIG.t" "$DEFAULTS_CONFIG"
  run "$CLI" check
  [ "$status" -eq 1 ]
  [ "$(printf '%s\n' "$output" | grep -c "app: not created\|	app	")" -eq 1 ]
  [[ "$output" == *$'-\tapp\tnot created (run bin/defaults app create)'* ]] || false
  [ "${lines[${#lines[@]}-1]}" = "1 repos, 1 deviations, 0 skipped" ]
  no_call 'installation'
  no_call 'actions/secrets'
}

@test "check: missing org secret is reported before the repos" {
  bare_plain ok
  api_fx ok
  listing ok
  fixture api_orgs_o_actions_secrets_DEFAULTS_APP_PRIVATE_KEY '{}' 404
  run "$CLI" check
  [ "$status" -eq 1 ]
  [[ "$output" == "o"$'\tsecrets\tsecret DEFAULTS_APP_PRIVATE_KEY missing'* ]]
}

@test "check: user-owned repo missing secret and variable are reported" {
  bare_plain ok
  api_fx ok '.owner.type="User"'
  jq '.settings_only = []' "$DEFAULTS_CONFIG" >"$DEFAULTS_CONFIG.t" && mv "$DEFAULTS_CONFIG.t" "$DEFAULTS_CONFIG"
  fixture api_repos_o_ok_pulls_head_o_chore_repository-defaults_state_open '[]'
  fixture api_repos_o_ok_actions_secrets_DEFAULTS_APP_PRIVATE_KEY '{}' 404
  fixture api_repos_o_ok_actions_variables_DEFAULTS_APP_ID '{}' 404
  run "$CLI" check o/ok
  [ "$status" -eq 1 ]
  [[ "$output" == *$'o/ok\tsecrets\tsecret DEFAULTS_APP_PRIVATE_KEY missing'* ]] || false
  [[ "$output" == *$'o/ok\tsecrets\tvariable DEFAULTS_APP_ID missing'* ]]
}

@test "apply: user-owned repo gets the secret and variable set" {
  bare_plain ok
  api_fx ok '.owner.type="User"'
  jq '.settings_only = []' "$DEFAULTS_CONFIG" >"$DEFAULTS_CONFIG.t" && mv "$DEFAULTS_CONFIG.t" "$DEFAULTS_CONFIG"
  fixture api_repos_o_ok_pulls_head_o_chore_repository-defaults_state_open '[]'
  fixture api_repos_o_ok_actions_secrets_DEFAULTS_APP_PRIVATE_KEY '{}' 404
  fixture api_repos_o_ok_actions_variables_DEFAULTS_APP_ID '{}' 404
  fixture secret_set_DEFAULTS_APP_PRIVATE_KEY_--repo_o_ok '{}'
  fixture variable_set_DEFAULTS_APP_ID_--repo_o_ok_--body_4242 '{}'
  fixture api_repos_o_ok_rulesets_includes_parents_false '[]'
  run "$CLI" apply o/ok
  # exit status also carries unrelated files/ci deviations of this fixture repo
  [ "$status" -eq 1 ]
  printf '%s\n' "$output" | grep -q $'o/ok\tsecrets\tsecret DEFAULTS_APP_PRIVATE_KEY set'
  printf '%s\n' "$output" | grep -q $'o/ok\tsecrets\tvariable DEFAULTS_APP_ID set'
  if printf '%s\n' "$output" | grep -q 'cannot'; then false; fi
  gh_calls | grep -q 'secret set DEFAULTS_APP_PRIVATE_KEY --repo o/ok'
  gh_calls | grep -q 'variable set DEFAULTS_APP_ID --repo o/ok --body 4242'
}

@test "settings-only user repo gets no secret calls" {
  bare_plain ok
  api_fx ok '.owner.type="User"'
  run "$CLI" check o/ok
  no_call 'repos/o/ok/actions/secrets'
}

@test "organization repos get no per-repo secret calls" {
  bare_plain ok
  api_fx ok
  run "$CLI" check o/ok
  no_call 'repos/o/ok/actions/secrets'
}

@test "app and owner subcommands: usage errors exit 2" {
  run "$CLI" app
  [ "$status" -eq 2 ]
  run "$CLI" owner
  [ "$status" -eq 2 ]
}

@test "check: repo arg and no app reports the app line and exits 1" {
  bare_plain ok
  api_fx ok
  jq '.app.id = null' "$DEFAULTS_CONFIG" >"$DEFAULTS_CONFIG.t" && mv "$DEFAULTS_CONFIG.t" "$DEFAULTS_CONFIG"
  run "$CLI" check o/ok
  [ "$status" -eq 1 ]
  [ "$(printf '%s\n' "$output" | grep -c $'\tapp\t')" -eq 1 ]
  [[ "$output" == *$'-\tapp\tnot created (run bin/defaults app create)'* ]] || false
  no_call 'installation'
}
