#!/usr/bin/env bats
load test_helper

setup() {
  setup_env
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/common.sh"
  common_setup
}

@test "config reads owners length" {
  run config '.owners | length'
  [ "$status" -eq 0 ]
  [ "$output" = "6" ]
}

@test "config reads first exclude" {
  run config '.exclude[0]'
  [ "$output" = "rokde/coffeechain" ]
}

@test "config honours DEFAULTS_CONFIG override" {
  echo '{"owners":["x"]}' >"$BATS_TEST_TMPDIR/c.json"
  DEFAULTS_CONFIG="$BATS_TEST_TMPDIR/c.json" run config '.owners[0]'
  [ "$output" = "x" ]
}

@test "report prints tab line and sets DEVIATIONS" {
  out="$(report o/r merge "x")"
  [ "$out" = "$(printf 'o/r\tmerge\tx')" ]
  report o/r merge "x" >/dev/null
  [ "$DEVIATIONS" = "1" ]
}

@test "report counts survive subshells" {
  (report o/r merge a >/dev/null)
  (report o/r merge b >/dev/null)
  [ "$(deviation_count)" = "2" ]
}

@test "info prints line and is no deviation" {
  out="$(info o/r merge "fine")"
  [ "$out" = "$(printf 'o/r\tmerge\tfine')" ]
  [ "$DEVIATIONS" = "0" ]
  [ "$(deviation_count)" = "0" ]
}

@test "api sets API_STATUS 404 and returns 0" {
  fixture api_repos_o_missing '{"message":"Not Found"}' 404
  api repos/o/missing >"$BATS_TEST_TMPDIR/body"
  [ "$?" -eq 0 ]
  [ "$API_STATUS" = "404" ]
  grep -q 'Not Found' "$BATS_TEST_TMPDIR/body"
}

@test "api returns body and 200" {
  fixture api_repos_o_r '{"private":false}'
  run api repos/o/r
  [ "$output" = '{"private":false}' ]
}

@test "api writes status to last_status file" {
  fixture api_repos_o_missing '{}' 403
  api repos/o/missing >/dev/null
  [ "$(cat "$DEFAULTS_CACHE/last_status")" = "403" ]
}

@test "fake gh logs calls and captures stdin bodies" {
  echo '{"a":1}' | gh api -X PATCH repos/o/r --input - >/dev/null
  grep -q 'api -X PATCH repos/o/r --input -' "$FAKE_GH_LOG"
  grep -q '{"a":1}' "$FAKE_GH_LOG.stdin"
}

@test "is_free_private" {
  is_free_private '{"private":true}'
  ! is_free_private '{"private":false}'
}

@test "bin/defaults unknown command exits 2 with usage" {
  run "$REPO_ROOT/bin/defaults" bogus
  [ "$status" -eq 2 ]
  [[ "$output" == *usage* ]]
}

@test "api 204 with empty body gives status 204 and empty output" {
  fixture api_-X_DELETE_repos_o_r_thing '' 204
  run api -X DELETE repos/o/r/thing
  [ "$output" = "" ]
  api -X DELETE repos/o/r/thing >/dev/null
  [ "$API_STATUS" = "204" ]
}

@test "api transport error (no output, exit 1) gives status 000" {
  fixture api_repos_o_down '' 000
  api repos/o/down >"$BATS_TEST_TMPDIR/body"
  [ "$API_STATUS" = "000" ]
  [ ! -s "$BATS_TEST_TMPDIR/body" ]
}

@test "fake gh treats -f fields and attached -XPATCH as writes" {
  run gh api repos/o/r -f name=x --include
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'HTTP/2.0 200 OK\r\nContent-Type: application/json; charset=utf-8\r\nX-Github-Request-Id: FAKE:0000\r\n\r\n{}')" ]
  run gh api -XPATCH repos/o/r
  [ "$status" -eq 0 ]
  [ "$output" = "{}" ]
}

@test "fake gh copies --input file content" {
  echo '{"b":2}' >"$BATS_TEST_TMPDIR/body.json"
  gh api -X PUT repos/o/r --input "$BATS_TEST_TMPDIR/body.json" >/dev/null
  grep -q '{"b":2}' "$FAKE_GH_LOG.stdin"
}

@test "api stashes stderr and skips files without DEFAULTS_CACHE" {
  fixture api_repos_o_missing '{}' 404
  api repos/o/missing >/dev/null
  [ -f "$DEFAULTS_CACHE/last_stderr" ]
  unset DEFAULTS_CACHE
  api repos/o/missing >/dev/null
  [ "$API_STATUS" = "404" ]
}

@test "git_url: ssh by default, DEFAULTS_GIT_BASE overrides" {
  unset DEFAULTS_GIT_BASE
  [ "$(git_url rokde/foo)" = "git@github.com:rokde/foo.git" ]
  [ "$(git_url rokde/foo.wiki)" = "git@github.com:rokde/foo.wiki.git" ]
  DEFAULTS_GIT_BASE=/tmp/base
  [ "$(git_url rokde/foo)" = "/tmp/base/rokde/foo.git" ]
}

@test "git_noninteractive: non-interactive git and ssh unless already set" {
  unset GIT_SSH_COMMAND
  git_noninteractive
  [ "$GIT_TERMINAL_PROMPT" = 0 ]
  [ "$GIT_SSH_COMMAND" = "ssh -o BatchMode=yes" ]
  GIT_SSH_COMMAND="ssh -i k"
  git_noninteractive
  [ "$GIT_SSH_COMMAND" = "ssh -i k" ]
}
