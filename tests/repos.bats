#!/usr/bin/env bats
load test_helper
bats_require_minimum_version 1.5.0

setup() {
  setup_env
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/common.sh"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/repos.sh"
  common_setup
  export DEFAULTS_CONFIG="$BATS_TEST_TMPDIR/defaults.json"
  jq '.owners = ["rokde","acme"] | .exclude = ["rokde/coffeechain"]' "$REPO_ROOT/defaults.json" >"$DEFAULTS_CONFIG"
  fixture api_user '{"login":"rokde"}'
  fixture 'api_--paginate_user_repos_affiliation_owner_per_page_100' '[]'
  fixture 'api_--paginate_orgs_acme_repos_per_page_100_type_all' '[]'
}

# entry <full_name> [jq-overrides]: list entry; also creates repos/<r> fixture.
entry() {
  local full="$1" extra="${2:-}"
  jq -nc --arg f "$full" '{full_name:$f, owner:{login:($f|split("/")[0])}, fork:false, is_template:false, mirror_url:null, archived:false, private:false}' \
    | jq -c "${extra:-.}"
}

set_repos() { # <path-fixture> <entries...>
  local name="$1"; shift
  fixture "$name" "$(printf '%s\n' "$@" | jq -sc .)"
}

mkrepo() { # <full> [archived]
  fixture "api_repos_${1//\//_}" "$(jq -nc --arg f "$1" --argjson a "${2:-false}" '{full_name:$f, archived:$a, private:false}')"
}

U='api_--paginate_user_repos_affiliation_owner_per_page_100'
O='api_--paginate_orgs_acme_repos_per_page_100_type_all'

@test "archived repo is omitted" {
  set_repos "$U" "$(entry rokde/a)" "$(entry rokde/old '.archived=true')"
  mkrepo rokde/a; mkrepo rokde/old true
  run repos_in_scope
  [ "$output" = "rokde/a" ]
}

@test "fork, template and mirror are omitted" {
  set_repos "$U" "$(entry rokde/a)" "$(entry rokde/f '.fork=true')" \
    "$(entry rokde/t '.is_template=true')" "$(entry rokde/m '.mirror_url="https://x/y.git"')"
  mkrepo rokde/a
  run repos_in_scope
  [ "$output" = "rokde/a" ]
}

@test "rokde/coffeechain is omitted and never fetched" {
  set_repos "$U" "$(entry rokde/a)" "$(entry rokde/coffeechain)"
  mkrepo rokde/a
  run repos_in_scope
  [ "$output" = "rokde/a" ]
  ! gh_calls | grep -q coffeechain/
}

@test "private repo is included" {
  set_repos "$U" "$(entry rokde/p '.private=true')"
  mkrepo rokde/p
  run repos_in_scope
  [ "$output" = "rokde/p" ]
}

@test "user is listed via user/repos, orgs via orgs/<o>/repos; output sorted" {
  set_repos "$U" "$(entry rokde/z)"
  set_repos "$O" "$(entry acme/b)" "$(entry acme/.github)"
  mkrepo rokde/z; mkrepo acme/b; mkrepo acme/.github
  run repos_in_scope
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'acme/.github\nacme/b\nrokde/z')" ]
  gh_calls | grep -q 'user/repos?affiliation=owner'
  gh_calls | grep -q 'orgs/acme/repos?per_page=100&type=all'
  gh_calls | grep -q -- '--paginate'
}

@test "listed non-archived but repos/<r> archived:true is omitted" {
  set_repos "$U" "$(entry rokde/a)" "$(entry rokde/stale)"
  mkrepo rokde/a; mkrepo rokde/stale true
  run repos_in_scope
  [ "$output" = "rokde/a" ]
}

@test "repo_json caches the response" {
  mkrepo rokde/a
  run repo_json rokde/a
  [ "$(echo "$output" | jq -r .full_name)" = "rokde/a" ]
  repo_json rokde/a >/dev/null
  repo_json rokde/a >/dev/null
  [ "$(gh_calls | grep -c 'repos/rokde/a')" -eq 1 ]
}

@test "is_settings_only knows the beacon repos" {
  jq '.settings_only = ["rokde/beacon-core"]' "$DEFAULTS_CONFIG" >"$DEFAULTS_CONFIG.n" && mv "$DEFAULTS_CONFIG.n" "$DEFAULTS_CONFIG"
  is_settings_only rokde/beacon-core
  ! is_settings_only rokde/other
}

@test "is_settings_only: every <owner>/.github repo, whatever the list says" {
  jq '.settings_only = []' "$DEFAULTS_CONFIG" >"$DEFAULTS_CONFIG.n" && mv "$DEFAULTS_CONFIG.n" "$DEFAULTS_CONFIG"
  is_settings_only rokde/.github
  is_settings_only notizbereich/.github
  ! is_settings_only rokde/.github-tools
  ! is_settings_only rokde/github
}

@test "failed owner listing is reported as deviation and other owners continue" {
  fixture "$O" '{"message":"Forbidden"}' 403
  set_repos "$U" "$(entry rokde/a)"
  mkrepo rokde/a
  run --separate-stderr repos_in_scope
  [ "$status" -eq 0 ]
  [ "$output" = "rokde/a" ]
  echo "$stderr" | grep -q $'^acme\trepos\tlisting failed'
  [ "$(deviation_count)" -eq 1 ]
}

@test "a repo whose repos/<r> cannot be read is still emitted" {
  set_repos "$U" "$(entry rokde/a)" "$(entry rokde/b)"
  mkrepo rokde/a
  fixture api_repos_rokde_b '{"message":"Forbidden"}' 403
  run repos_in_scope
  [ "$status" -eq 0 ]
  [ "$output" = $'rokde/a\nrokde/b' ]
}

@test "is_settings_only: <owner>/* in the list covers every repo of that owner" {
  jq '.settings_only = ["robert-kummer/*"]' "$DEFAULTS_CONFIG" >"$DEFAULTS_CONFIG.n" && mv "$DEFAULTS_CONFIG.n" "$DEFAULTS_CONFIG"
  is_settings_only robert-kummer/website
  is_settings_only robert-kummer/new-repo
  ! is_settings_only rokde/website
  ! is_settings_only robert-kummerx/website
}
