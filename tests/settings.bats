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
  . "$REPO_ROOT/lib/settings.sh"
  common_setup
  has_wiki_content() { return 1; }
  has_projects() { return 1; }
  sponsorships_state() { echo "on R_1"; }
  sponsorships_enable() { echo "enable $1" >>"$BATS_TEST_TMPDIR/sponsor.log"; }
  compliant rokde/a
}


# repo_body <full> [jq-overrides]: a fully compliant public repo body, then modified.
repo_body() {
  jq -nc --arg f "$1" '{full_name:$f, private:false, archived:false, default_branch:"main",
    allow_squash_merge:true, allow_merge_commit:false, allow_rebase_merge:false,
    squash_merge_commit_title:"PR_TITLE", squash_merge_commit_message:"PR_BODY",
    allow_auto_merge:true, delete_branch_on_merge:true, allow_update_branch:true,
    has_wiki:false, has_projects:false,
    security_and_analysis:{secret_scanning:{status:"enabled"}, secret_scanning_push_protection:{status:"enabled"}}}' \
    | jq -c "${2:-.}"
}

# compliant <full> [jq-overrides]: fixtures for a compliant repo.
compliant() {
  local r="$1" p="api_repos_${1//\//_}"
  fixture "$p" "$(repo_body "$r" "${2:-.}")"
  fixture "${p}_vulnerability-alerts" '' 204
  fixture "${p}_automated-security-fixes" '{"enabled":true,"paused":false}'
  fixture "${p}_actions_permissions" '{"enabled":true,"allowed_actions":"all"}'
}

patch_body() { gh_bodies | sed '/^---$/q' | grep -v '^---$' | jq -cS .; }

@test "compliant repo: check prints nothing, no deviation" {
  run settings_check rokde/a
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(deviation_count)" = 0 ]
}

@test "deviating merge flags produce one report line per key" {
  compliant rokde/a '.allow_merge_commit=true | .allow_rebase_merge=true | .squash_merge_commit_title="COMMIT_OR_PR_TITLE"'
  run settings_check rokde/a
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | wc -l | tr -d ' ')" = 3 ]
  [[ "$output" == *$'rokde/a\tsettings\tallow_merge_commit: true (want false)'* ]] || false
  [[ "$output" == *$'rokde/a\tsettings\tallow_rebase_merge: true (want false)'* ]] || false
  [[ "$output" == *$'rokde/a\tsettings\tsquash_merge_commit_title: COMMIT_OR_PR_TITLE (want PR_TITLE)'* ]]
}

@test "settings_apply sends one PATCH with exactly the differing keys" {
  compliant rokde/a '.allow_merge_commit=true | .delete_branch_on_merge=false'
  run settings_apply rokde/a
  [ "$status" -eq 0 ]
  [ "$(gh_calls | grep -c 'PATCH repos/rokde/a')" = 1 ]
  [ "$(patch_body)" = '{"allow_merge_commit":false,"delete_branch_on_merge":true}' ]
}

@test "settings_apply on a compliant repo sends no PATCH and no PUT" {
  run settings_apply rokde/a
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  ! gh_calls | grep -q -e 'PATCH' -e 'PUT'
}

@test "wiki with content stays on, with an info line" {
  compliant rokde/a '.has_wiki=true'
  has_wiki_content() { return 0; }
  run settings_check rokde/a
  [ "$status" -eq 0 ]
  [ "$output" = $'rokde/a\tsettings\thas_wiki: on, has content' ]
  [ "$(deviation_count)" = 0 ]
  run settings_apply rokde/a
  ! gh_calls | grep -q PATCH
}

@test "empty wiki gets turned off" {
  compliant rokde/a '.has_wiki=true | .has_projects=true'
  run settings_apply rokde/a
  [ "$(patch_body)" = '{"has_projects":false,"has_wiki":false}' ]
}

@test "projects with content stay on, with an info line" {
  compliant rokde/a '.has_projects=true'
  has_projects() { return 0; }
  run settings_check rokde/a
  [ "$output" = $'rokde/a\tsettings\thas_projects: on, has content' ]
}

@test "has_projects reads projectsV2.totalCount through graphql" {
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/settings.sh"
  local args name
  args="api graphql -f query=$_HAS_PROJECTS_QUERY -f owner=rokde -f name=a"
  name="$(printf '%s' "$args" | LC_ALL=C sed 's/[^A-Za-z0-9._-]/_/g; s/__*/_/g')"
  [ "${#name}" -gt 150 ] && name="${name:0:100}-$(printf '%s' "$name" | cksum | cut -d' ' -f1)"
  fixture "$name" '{"data":{"repository":{"projectsV2":{"totalCount":2}}}}'
  run has_projects rokde/a
  [ "$status" -eq 0 ]
  fixture "$name" '{"data":{"repository":{"projectsV2":{"totalCount":0}}}}'
  run has_projects rokde/a
  [ "$status" -eq 1 ]
}

@test "private repo: no security_and_analysis in the PATCH, info skipped (free)" {
  compliant rokde/a '.private=true | .allow_merge_commit=true | del(.security_and_analysis)'
  run settings_check rokde/a
  [[ "$output" == *$'rokde/a\tsettings\tsecret scanning: skipped (free)'* ]] || false
  [[ "$output" != *secret_scanning:* ]] || false
  run settings_apply rokde/a
  [ "$(patch_body)" = '{"allow_merge_commit":false}' ]
  ! gh_bodies | grep -q security_and_analysis
}

@test "private repo: allow_auto_merge is not checked or patched (not available on free)" {
  compliant rokde/a '.private=true | .allow_auto_merge=false | del(.security_and_analysis)'
  run settings_check rokde/a
  [[ "$output" != *allow_auto_merge* ]] || false
  run settings_apply rokde/a
  ! gh_calls | grep -q PATCH
}

@test "public repo with secret scanning off: reported and patched" {
  compliant rokde/a '.security_and_analysis.secret_scanning.status="disabled"'
  run settings_check rokde/a
  [ "$output" = $'rokde/a\tsettings\tsecret_scanning: disabled (want enabled)' ]
  run settings_apply rokde/a
  [ "$(patch_body)" = '{"security_and_analysis":{"secret_scanning":{"status":"enabled"}}}' ]
}

@test "vulnerability alerts and automated security fixes: reported, PUT when off" {
  compliant rokde/a
  fixture api_repos_rokde_a_vulnerability-alerts '' 404
  fixture api_repos_rokde_a_automated-security-fixes '{"enabled":false,"paused":false}'
  run settings_check rokde/a
  [[ "$output" == *$'rokde/a\tsettings\tvulnerability-alerts: off (want on)'* ]] || false
  [[ "$output" == *$'rokde/a\tsettings\tautomated-security-fixes: off (want on)'* ]] || false
  run settings_apply rokde/a
  gh_calls | grep -q -e '-X PUT repos/rokde/a/vulnerability-alerts'
  gh_calls | grep -q -e '-X PUT repos/rokde/a/automated-security-fixes'
}

@test "actions permissions: PUT enabled/all without sha_pinning_required" {
  compliant rokde/a
  fixture api_repos_rokde_a_actions_permissions '{"enabled":true,"allowed_actions":"selected"}'
  run settings_check rokde/a
  [ "$output" = $'rokde/a\tsettings\tactions allowed_actions: selected (want all)' ]
  run settings_apply rokde/a
  gh_calls | grep -q -e '-X PUT repos/rokde/a/actions/permissions'
  [ "$(gh_bodies | jq -cS .)" = '{"allowed_actions":"all","enabled":true}' ]
}

@test "write failure is reported and does not abort" {
  compliant rokde/a '.allow_merge_commit=true'
  fixture api_repos_rokde_a_actions_permissions '{"enabled":false,"allowed_actions":"all"}'
  fixture 'api_-X_PUT_repos_rokde_a_actions_permissions_--input_-' '{"message":"blocked by org policy"}' 403
  fixture 'api_-X_PATCH_repos_rokde_a_--input_-' '{"message":"nope"}' 422
  run settings_apply rokde/a
  [ "$status" -eq 0 ]
  [[ "$output" == *$'rokde/a\tsettings\tPATCH failed (HTTP 422)'* ]] || false
  [[ "$output" == *$'rokde/a\tsettings\tactions/permissions failed (HTTP 403)'* ]]
}

@test "empty repo (no default branch): settings still applied" {
  compliant rokde/a '.default_branch=null | .allow_merge_commit=true'
  run settings_apply rokde/a
  [ "$status" -eq 0 ]
  [ "$(patch_body)" = '{"allow_merge_commit":false}' ]
}

@test "sponsorships off on a public repo: reported, enabled on apply" {
  sponsorships_state() { echo "off R_1"; }
  run settings_check rokde/a
  [ "$output" = $'rokde/a\tsettings\tsponsorships: off (want on)' ]
  run settings_apply rokde/a
  [ -z "$output" ]
  [ "$(cat "$BATS_TEST_TMPDIR/sponsor.log")" = "enable R_1" ]
}

@test "sponsorships: private repo is left alone, failures are reported" {
  sponsorships_state() { echo "off R_1"; }
  compliant rokde/a '.private=true'
  run settings_check rokde/a
  [[ "$output" != *sponsorships* ]] || false
  compliant rokde/a; rm -f "$DEFAULTS_CACHE"/repo_*.json
  sponsorships_enable() { return 1; }
  run settings_apply rokde/a
  [ "$output" = $'rokde/a\tsettings\tsponsorships: update failed' ]
  sponsorships_state() { echo unknown; }
  run settings_check rokde/a
  [ "$output" = $'rokde/a\tsettings\tsponsorships: cannot read' ]
}

@test "sponsorships_state and sponsorships_enable go through graphql" {
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/settings.sh"
  local q
  q="$(gql_name api graphql -f "query=$_SPONSORSHIPS_QUERY" -f owner=rokde -f name=a)"
  fixture "$q" '{"data":{"repository":{"id":"R_9","hasSponsorshipsEnabled":false}}}'
  [ "$(sponsorships_state rokde/a)" = "off R_9" ]
  fixture "$q" '{"data":{"repository":{"id":"R_9","hasSponsorshipsEnabled":true}}}'
  [ "$(sponsorships_state rokde/a)" = "on R_9" ]
  fixture "$q" '{"data":{"repository":null},"errors":[{"message":"x"}]}'
  [ "$(sponsorships_state rokde/a)" = unknown ]
  q="$(gql_name api graphql -f "query=$_SPONSORSHIPS_MUTATION" -f id=R_9)"
  fixture "$q" '{"data":{"updateRepository":{"repository":{"hasSponsorshipsEnabled":true}}}}'
  sponsorships_enable R_9
  fixture "$q" '{"errors":[{"message":"forbidden"}]}'
  ! sponsorships_enable R_9
}
