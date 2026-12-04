#!/usr/bin/env bats
load test_helper
bats_require_minimum_version 1.5.0

setup() {
  setup_env
  export DEFAULTS_CONFIG="$BATS_TEST_TMPDIR/defaults.json"
  cp "$REPO_ROOT/defaults.json" "$DEFAULTS_CONFIG"
  export DEFAULTS_APP_KEY_FILE="$BATS_TEST_TMPDIR/keys/app.pem"
  export DEFAULTS_OPEN=true
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/common.sh"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/app.sh"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/owner.sh"
  common_setup
}

b64d() { # base64url decode
  local s="$1" pad
  s="$(printf '%s' "$s" | tr '_-' '/+')"
  case $(( ${#s} % 4 )) in 2) pad="==" ;; 3) pad="=" ;; *) pad="" ;; esac
  printf '%s%s' "$s" "$pad" | openssl base64 -d -A
}

@test "app_manifest_json: permissions, public, hooks off" {
  run app_manifest_json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | jq -c .default_permissions)" = '{"contents":"write","pull_requests":"write","metadata":"read"}' ]
  [ "$(printf '%s' "$output" | jq .public)" = true ]
  [ "$(printf '%s' "$output" | jq .hook_attributes.active)" = false ]
  [[ "$(printf '%s' "$output" | jq -r .name)" == repository-defaults-* ]]
  [[ "$(printf '%s' "$output" | jq -r .url)" == https://github.com/* ]]
}

@test "app_create: code from a full URL converts and stores key (600) and id/slug" {
  pem="$(openssl genrsa 2048 2>/dev/null)"
  fixture api_-X_POST_app-manifests_abc123_conversions \
    "$(jq -nc --arg p "$pem" '{id:4242, slug:"repository-defaults-rokde", pem:$p}')"
  run app_create <<<"https://github.com/rokde/github-repository-defaults?code=abc123"
  [ "$status" -eq 0 ]
  gh_calls | grep -q 'app-manifests/abc123/conversions'
  [ "$(ls -l "$DEFAULTS_APP_KEY_FILE" | cut -c1-10)" = "-rw-------" ]
  grep -q 'BEGIN' "$DEFAULTS_APP_KEY_FILE"
  [ "$(jq -r .app.id "$DEFAULTS_CONFIG")" = 4242 ]
  [ "$(jq -r .app.slug "$DEFAULTS_CONFIG")" = repository-defaults-rokde ]
  [[ "$output" == *"https://github.com/apps/repository-defaults-rokde/installations/new"* ]]
  [[ "$output" == *"bin/defaults owner add"* ]]
  [[ "$output" != *"PRIVATE KEY"* ]]
}

@test "app_create: bare code works too" {
  fixture api_-X_POST_app-manifests_zzz9_conversions '{"id":1,"slug":"s","pem":"PEM"}'
  run app_create <<<"zzz9"
  [ "$status" -eq 0 ]
  gh_calls | grep -q 'app-manifests/zzz9/conversions'
}

@test "app_create: existing app id without --force exits 1, no API call" {
  jq '.app.id = 7' "$DEFAULTS_CONFIG" >"$DEFAULTS_CONFIG.t" && mv "$DEFAULTS_CONFIG.t" "$DEFAULTS_CONFIG"
  run app_create <<<"code=abc"
  [ "$status" -eq 1 ]
  [ -z "$(gh_calls)" ]
}

@test "app_create: existing key file without --force exits 1" {
  mkdir -p "$(dirname "$DEFAULTS_APP_KEY_FILE")"
  : >"$DEFAULTS_APP_KEY_FILE"
  run app_create <<<"code=abc"
  [ "$status" -eq 1 ]
  [ -z "$(gh_calls)" ]
}

@test "app_jwt: three parts, RS256, iss is the app id, iat/exp window" {
  app_env
  run app_jwt
  [ "$status" -eq 0 ]
  IFS=. read -r h p s <<<"$output"
  [ -n "$h" ] && [ -n "$p" ] && [ -n "$s" ]
  [[ "$output" != *"="* ]]
  [ "$(b64d "$h" | jq -r .alg)" = RS256 ]
  [ "$(b64d "$p" | jq -r .iss)" = 4242 ]
  [ "$(b64d "$p" | jq -r .iat)" = 1799999940 ]
  [ "$(b64d "$p" | jq -r .exp)" = 1800000540 ]
}

@test "app_installation_id: org uses the JWT bearer, prints the id" {
  app_env
  fixture api_users_acme '{"type":"Organization"}'
  jwt_fixture orgs/acme/installation '{"id":99}'
  run app_installation_id acme
  [ "$status" -eq 0 ]
  [ "$output" = 99 ]
  [[ "$output" != *eyJ* ]]
}

@test "app_installation_id: not installed prints nothing" {
  app_env
  fixture api_users_acme '{"type":"User"}'
  jwt_fixture users/acme/installation '{"message":"Not Found"}' 404
  run app_installation_id acme
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}
