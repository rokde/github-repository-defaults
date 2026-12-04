#!/usr/bin/env bats
load test_helper
bats_require_minimum_version 1.5.0

setup() {
  setup_env
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/common.sh"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/repos.sh"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/ruleset.sh"
  common_setup
  fixture api_repos_rokde_a '{"full_name":"rokde/a","private":false,"default_branch":"main"}'
  fixture api_repos_rokde_a_rulesets_includes_parents_false '[]'
  fixture api_repos_rokde_a_branches_main_protection '{"message":"Branch not protected"}' 404
}

# no_call <pattern>: fail when a logged gh call matches. Not a `!` pipeline, which errexit ignores mid-test.
no_call() { [ -z "$(gh_calls | grep -e "$1")" ]; }

# server_ruleset [jq-overrides]: the desired body as GitHub echoes it back, plus server-only fields.
server_ruleset() {
  ruleset_desired_json "${WITH:-0}" \
    | jq -c '. + {id:7, source_type:"Repository", source:"rokde/a", node_id:"X", created_at:"2026-01-01",
        _links:{}, current_user_can_bypass:"always"}
      | .rules |= map(if .type == "required_status_checks"
          then .parameters.required_status_checks |= map(. + {integration_id:15368}) |
               .parameters.do_not_enforce_on_create = false else . end)
      | .rules |= map(if .type == "pull_request"
          then .parameters.allowed_merge_methods = ["squash"] else . end)' \
    | jq -c "${1:-.}"
}

# existing [jq-overrides]: fixtures for an existing protected-main (id 7) that matches.
existing() {
  fixture api_repos_rokde_a_rulesets_includes_parents_false '[{"id":7,"name":"protected-main","target":"branch","enforcement":"active"}]'
  fixture api_repos_rokde_a_rulesets_7 "$(server_ruleset "${1:-.}")"
}

@test "desired json without the check has 4 rules" {
  run ruleset_desired_json 0
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq '.rules | length')" = 4 ]
  [ "$(printf '%s' "$output" | jq -c '[.rules[].type]')" = '["deletion","non_fast_forward","required_linear_history","pull_request"]' ]
  [ "$(printf '%s' "$output" | jq '.rules[3].parameters.required_approving_review_count')" = 0 ]
  [ "$(printf '%s' "$output" | jq -r '.name, .enforcement, .conditions.ref_name.include[0]' | paste -sd' ' -)" = "protected-main active ~DEFAULT_BRANCH" ]
  [ "$(printf '%s' "$output" | jq -c '.bypass_actors')" = '[{"actor_id":5,"actor_type":"RepositoryRole","bypass_mode":"always"}]' ]
}

@test "desired json with the check contains the tests-passed context" {
  run ruleset_desired_json 1
  [ "$(printf '%s' "$output" | jq '.rules | length')" = 5 ]
  [ "$(printf '%s' "$output" | jq -c '.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks')" = '[{"context":"tests-passed"}]' ]
}

@test "missing ruleset: check reports, apply POSTs the desired body" {
  run ruleset_check rokde/a
  [ "$output" = $'rokde/a\truleset\tprotected-main: missing' ]
  [ "$(deviation_count)" = 1 ]
  run ruleset_apply rokde/a
  [ "$status" -eq 0 ]
  gh_calls | grep -q -e '-X POST repos/rokde/a/rulesets --input -'
  [ "$(gh_bodies | sed '/^---$/q' | grep -v '^---$' | jq -cS .)" = "$(ruleset_desired_json 0 | jq -cS .)" ]
}

@test "matching ruleset (server-added fields ignored): no deviation, no write" {
  existing
  run ruleset_check rokde/a
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run ruleset_apply rokde/a
  [ -z "$output" ]
  no_call '-X'
}

@test "differing ruleset: check reports, apply PUTs to its id" {
  existing '.rules |= map(select(.type != "non_fast_forward"))'
  run ruleset_check rokde/a
  [ "$output" = $'rokde/a\truleset\tprotected-main: differs' ]
  run ruleset_apply rokde/a
  gh_calls | grep -q -e '-X PUT repos/rokde/a/rulesets/7 --input -'
  no_call '-X POST'
}

@test "differing enforcement or bypass is detected" {
  existing '.enforcement = "disabled"'
  run ruleset_check rokde/a
  [[ "$output" == *"protected-main: differs"* ]] || false
  existing '.bypass_actors = []'
  run ruleset_check rokde/a
  [[ "$output" == *"protected-main: differs"* ]]
}

@test "with-required-check: missing check differs, present matches" {
  existing
  run ruleset_check rokde/a --with-required-check
  [[ "$output" == *"protected-main: differs"* ]] || false
  WITH=1 existing
  run ruleset_check rokde/a --with-required-check
  [ -z "$output" ]
  run ruleset_apply rokde/a --with-required-check
  no_call '-X'
}

@test "foreign ruleset: reported on check and apply, never deleted" {
  fixture api_repos_rokde_a_rulesets_includes_parents_false '[{"id":9,"name":"Secure main","target":"branch","enforcement":"active"}]'
  run ruleset_check rokde/a
  [[ "$output" == *$'rokde/a\truleset\truleset Secure main exists, delete manually'* ]] || false
  run ruleset_apply rokde/a
  [[ "$output" == *$'rokde/a\truleset\truleset Secure main exists, delete manually'* ]] || false
  no_call 'DELETE'
  gh_calls | grep -q -e '-X POST repos/rokde/a/rulesets'
}

@test "classic protection: reported by check, deleted after the POST on apply" {
  fixture api_repos_rokde_a_branches_main_protection '{"url":"x","required_linear_history":{"enabled":true}}' 200
  run ruleset_check rokde/a
  [[ "$output" == *$'rokde/a\truleset\tclassic branch protection on main'* ]] || false
  : >"$FAKE_GH_LOG"
  run --separate-stderr ruleset_apply rokde/a
  [ "$status" -eq 0 ]
  local post del
  post="$(gh_calls | grep -n -e '-X POST repos/rokde/a/rulesets' | cut -d: -f1)"
  del="$(gh_calls | grep -n -e '-X DELETE repos/rokde/a/branches/main/protection' | cut -d: -f1)"
  [ -n "$post" ] && [ -n "$del" ]
  [ "$post" -lt "$del" ]
  [[ "$stderr" == *required_linear_history* ]]
}

@test "classic protection is kept when the ruleset write failed" {
  fixture api_repos_rokde_a_branches_main_protection '{"url":"x"}' 200
  fixture 'api_-X_POST_repos_rokde_a_rulesets_--input_-' '{"message":"Validation Failed"}' 422
  run ruleset_apply rokde/a
  [ "$status" -eq 0 ]
  [[ "$output" == *$'rokde/a\truleset\tprotected-main: POST failed (HTTP 422)'* ]] || false
  no_call 'DELETE'
}

@test "free private repo: skipped (free), no ruleset calls" {
  fixture api_repos_rokde_a '{"full_name":"rokde/a","private":true,"default_branch":"main"}'
  run ruleset_check rokde/a
  [ "$output" = $'rokde/a\truleset\tskipped (free)' ]
  [ "$(deviation_count)" = 0 ]
  run ruleset_apply rokde/a
  [ "$output" = $'rokde/a\truleset\tskipped (free)' ]
  no_call 'rulesets'
}

@test "empty repo (no default branch): ruleset created, classic lookup skipped" {
  fixture api_repos_rokde_a '{"full_name":"rokde/a","private":false,"default_branch":null}'
  run ruleset_apply rokde/a
  [ "$status" -eq 0 ]
  gh_calls | grep -q -e '-X POST repos/rokde/a/rulesets'
  no_call 'protection'
}

@test "listing failure is reported for the repo" {
  fixture api_repos_rokde_a_rulesets_includes_parents_false '{"message":"Forbidden"}' 403
  run ruleset_check rokde/a
  [ "$output" = $'rokde/a\truleset\tcannot list rulesets (HTTP 403)' ]
  run ruleset_apply rokde/a
  [ "$status" -eq 0 ]
  no_call '-X'
}
