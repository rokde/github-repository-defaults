#!/usr/bin/env bats
load test_helper
bats_require_minimum_version 1.5.0

setup() {
  setup_env
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/common.sh"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/funding.sh"
  common_setup
}

# no_call <pattern>: fail when a logged gh call matches. Not a `!` pipeline, which errexit ignores mid-test.
no_call() { [ -z "$(gh_calls | grep -e "$1")" ]; }

b64() { base64 <"$1" | tr -d '\n'; }

# gh_repo <owner> [status]: the .github repo read fixture
gh_repo() { fixture "api_repos_$1_.github" '{"name":".github"}' "${2:-}"; }
# gh_file <owner> <content-b64> [status]: the FUNDING.yml contents fixture (with GitHub's 60-col newlines)
gh_file() {
  local wrapped
  wrapped="$(printf '%s' "$2" | fold -w 60 | paste -sd '\n' -)"
  fixture "api_repos_$1_.github_contents_.github_FUNDING.yml" \
    "$(jq -nc --arg c "$wrapped" '{sha:"blobsha1",content:$c}')" "${3:-}"
}
gh_file_missing() { fixture "api_repos_$1_.github_contents_.github_FUNDING.yml" '{"message":"Not Found"}' 404; }

@test "missing repo: check reports it, writes nothing" {
  gh_repo rokde 404
  run funding_check rokde
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'rokde\tfunding\t.github repo missing')" ]
  no_call 'repo create'
  no_call 'PUT'
}

@test "missing repo: apply creates it public, then PUTs without a sha" {
  gh_repo rokde 404
  fixture "repo_create_rokde_.github_--public_--description_Account_defaults" '{}'
  run funding_apply rokde
  [ "$status" -eq 0 ]
  gh_calls | grep -q 'repo create rokde/.github --public --description Account defaults'
  gh_calls | grep -q 'api.*-X PUT repos/rokde/.github/contents/.github/FUNDING.yml --input -'
  body="$(gh_bodies | sed '/^---$/d')"
  [ "$(printf '%s' "$body" | jq -r '.message')" = "chore: apply funding defaults" ]
  [ "$(printf '%s' "$body" | jq -r '.content')" = "$(b64 "$REPO_ROOT/templates/FUNDING.yml")" ]
  [ "$(printf '%s' "$body" | jq 'has("sha")')" = false ]
  [ "$(printf '%s' "$body" | jq 'has("branch")')" = false ]
  [[ "$output" == *"FUNDING.yml written"* ]]
}

@test "existing and identical: no output, no writes" {
  gh_repo rokde
  gh_file rokde "$(b64 "$REPO_ROOT/templates/FUNDING.yml")"
  run funding_apply rokde
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  no_call 'PUT'
  no_call 'repo create'
}

@test "differing: apply PUTs with the current blob sha and template content" {
  gh_repo rokde
  gh_file rokde "$(printf 'github: someone-else\n' | base64 | tr -d '\n')"
  run funding_apply rokde
  [ "$status" -eq 0 ]
  body="$(gh_bodies | sed '/^---$/d')"
  [ "$(printf '%s' "$body" | jq -r '.sha')" = blobsha1 ]
  [ "$(printf '%s' "$body" | jq -r '.content')" = "$(b64 "$REPO_ROOT/templates/FUNDING.yml")" ]
  no_call 'repo create'
}

@test "differing: check reports differs and writes nothing" {
  gh_repo rokde
  gh_file rokde "$(printf 'x\n' | base64 | tr -d '\n')"
  run funding_check rokde
  [ "$output" = "$(printf 'rokde\tfunding\t.github/FUNDING.yml differs')" ]
  no_call 'PUT'
}

@test "file missing: check reports it; apply PUTs without sha" {
  gh_repo rokde
  gh_file_missing rokde
  run funding_check rokde
  [ "$output" = "$(printf 'rokde\tfunding\t.github/FUNDING.yml missing')" ]
  no_call 'PUT'
  run funding_apply rokde
  body="$(gh_bodies | sed '/^---$/d')"
  [ "$(printf '%s' "$body" | jq 'has("sha")')" = false ]
}

@test "clonio-dev uses its own template" {
  gh_repo clonio-dev
  gh_file_missing clonio-dev
  run funding_apply clonio-dev
  body="$(gh_bodies | sed '/^---$/d')"
  [ "$(printf '%s' "$body" | jq -r '.content')" = "$(b64 "$REPO_ROOT/templates/FUNDING.clonio-dev.yml")" ]
  [ "$(b64 "$REPO_ROOT/templates/FUNDING.clonio-dev.yml")" != "$(b64 "$REPO_ROOT/templates/FUNDING.yml")" ]
}

@test "clonio-dev identical to its own template is compliant" {
  gh_repo clonio-dev
  gh_file clonio-dev "$(b64 "$REPO_ROOT/templates/FUNDING.clonio-dev.yml")"
  run funding_check clonio-dev
  [ -z "$output" ]
}

@test "non-404 error on the repo: reported, nothing written" {
  gh_repo rokde 403
  run funding_apply rokde
  [ "$output" = "$(printf 'rokde\tfunding\tcannot read rokde/.github (HTTP 403)')" ]
  no_call 'PUT'
  no_call 'repo create'
}

@test "only the FUNDING.yml path is touched" {
  gh_repo rokde
  gh_file_missing rokde
  run funding_apply rokde
  [ -z "$(gh_calls | grep -v -e 'repos/rokde/.github$' -e 'contents/.github/FUNDING.yml')" ]
}
