#!/usr/bin/env bats
load test_helper
load git_helper
bats_require_minimum_version 1.5.0

setup() {
  setup_env
  export DEFAULTS_CONFIG="$BATS_TEST_TMPDIR/defaults.json"
  cp "$REPO_ROOT/defaults.json" "$DEFAULTS_CONFIG"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/common.sh"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/app.sh"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/owner.sh"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/funding.sh"
  common_setup
  app_env
  fixture api_users_neworg '{"type":"Organization"}'
  fixture "repos_neworg_.github" '{}' 404
}

@test "owner_add: not installed prints the install URL, exits 3, owner is recorded" {
  jwt_fixture orgs/neworg/installation '{"message":"Not Found"}' 404
  run owner_add neworg
  [ "$status" -eq 3 ]
  [[ "$output" == *"https://github.com/apps/repository-defaults-rokde/installations/new"* ]] || false
  [[ "$output" == *"bin/defaults owner add neworg"* ]] || false
  [ "$(jq '.owners | index("neworg") != null' "$DEFAULTS_CONFIG")" = true ]
  no_call 'secret set'
}

@test "owner_add: installed org gets secret and variable, then funding" {
  jwt_fixture orgs/neworg/installation '{"id":99}'
  fixture secret_set_DEFAULTS_APP_PRIVATE_KEY_--org_neworg_--visibility_all '{}'
  fixture variable_set_DEFAULTS_APP_ID_--org_neworg_--visibility_all_--body_4242 '{}'
  fixture api_repos_neworg_.github '{}' 404
  fixture repo_create_neworg_.github_--public_--description_Account_defaults '{}'
  run owner_add neworg
  [ "$status" -eq 0 ]
  gh_calls | grep -q 'secret set DEFAULTS_APP_PRIVATE_KEY --org neworg --visibility all'
  gh_calls | grep -q 'variable set DEFAULTS_APP_ID --org neworg --visibility all --body 4242'
  gh_calls | grep -q 'repos/neworg/.github'
  [[ "$output" == *"bin/defaults check"* ]] || false
  [[ "$output" != *"PRIVATE KEY"* ]]
}

@test "owner_add: twice keeps the owner once" {
  jwt_fixture orgs/neworg/installation '{"message":"Not Found"}' 404
  run owner_add neworg
  run owner_add neworg
  [ "$(jq '[.owners[] | select(. == "neworg")] | length' "$DEFAULTS_CONFIG")" = 1 ]
}

@test "owner_add: without an app refuses" {
  jq '.app.id = null' "$DEFAULTS_CONFIG" >"$DEFAULTS_CONFIG.t" && mv "$DEFAULTS_CONFIG.t" "$DEFAULTS_CONFIG"
  run owner_add neworg
  [ "$status" -eq 1 ]
  [ -z "$(gh_calls)" ]
}

@test "owner_check: missing org secret is one report line" {
  jwt_fixture orgs/neworg/installation '{"id":99}'
  fixture api_orgs_neworg_actions_secrets_DEFAULTS_APP_PRIVATE_KEY '{"message":"Not Found"}' 404
  fixture api_orgs_neworg_actions_variables_DEFAULTS_APP_ID '{"name":"DEFAULTS_APP_ID"}'
  run owner_check neworg
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'neworg\tsecrets\tsecret DEFAULTS_APP_PRIVATE_KEY missing')" ]
}

@test "owner_check: app not installed" {
  jwt_fixture orgs/neworg/installation '{"message":"Not Found"}' 404
  run owner_check neworg
  [ "$output" = "$(printf 'neworg\tapp\tapp not installed')" ]
  no_call 'actions/secrets'
}

@test "repo_secrets_apply: sets missing secret and variable on a user repo" {
  fixture api_repos_me_r_actions_secrets_DEFAULTS_APP_PRIVATE_KEY '{}' 404
  fixture api_repos_me_r_actions_variables_DEFAULTS_APP_ID '{}' 404
  fixture secret_set_DEFAULTS_APP_PRIVATE_KEY_--repo_me_r '{}'
  fixture variable_set_DEFAULTS_APP_ID_--repo_me_r_--body_4242 '{}'
  run repo_secrets_apply me/r
  [ "$status" -eq 0 ]
  gh_calls | grep -q 'secret set DEFAULTS_APP_PRIVATE_KEY --repo me/r'
  # the key travels on stdin, never in argv
  gh_bodies | grep -q 'BEGIN'
  if gh_calls | grep -q 'BEGIN'; then false; fi
  gh_calls | grep -q 'variable set DEFAULTS_APP_ID --repo me/r --body 4242'
}

@test "repo_secrets_apply: present ones are left alone" {
  fixture api_repos_me_r_actions_secrets_DEFAULTS_APP_PRIVATE_KEY '{}'
  fixture api_repos_me_r_actions_variables_DEFAULTS_APP_ID '{}'
  run repo_secrets_apply me/r
  no_call 'secret set'
  no_call 'variable set'
}

@test "repo_secrets_apply: read errors are reported, nothing is set" {
  fixture api_repos_me_r_actions_secrets_DEFAULTS_APP_PRIVATE_KEY '{}' 403
  fixture api_repos_me_r_actions_variables_DEFAULTS_APP_ID '{}' 500
  run repo_secrets_apply me/r
  printf '%s\n' "$output" | grep -q 'cannot read secret DEFAULTS_APP_PRIVATE_KEY: error (HTTP 403)'
  printf '%s\n' "$output" | grep -q 'cannot read variable DEFAULTS_APP_ID: error (HTTP 500)'
  no_call 'secret set'
  no_call 'variable set'
}
