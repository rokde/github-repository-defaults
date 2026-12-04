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
