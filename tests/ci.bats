#!/usr/bin/env bats
load test_helper
bats_require_minimum_version 1.5.0

FX="$BATS_TEST_DIRNAME/fixtures/ci"

setup() {
  setup_env
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/ci.sh"
  WF="$BATS_TEST_TMPDIR/wf"
  mkdir -p "$WF"
  git -C "$WF" init -q
  git -C "$WF" config user.email t@example.com
  git -C "$WF" config user.name t
}

# stage <fixture> <name>...: copy fixture to name and commit.
stage() {
  cp "$FX/$1" "$WF/$2"
  git -C "$WF" add -A
  git -C "$WF" commit -q -m fixture
}

@test "single tests.yml: plan migrate, migrate renames and adds tests-passed" {
  stage tests.yml tests.yml
  run ci_plan "$WF"
  [ "$status" -eq 0 ]
  [ "$output" = "migrate tests.yml" ]
  run ci_migrate "$WF" tests.yml
  [ "$status" -eq 0 ]
  [ -f "$WF/ci.yml" ]
  [ ! -e "$WF/tests.yml" ]
  [ "$(yq -o=json -I=0 '.jobs."tests-passed".needs' "$WF/ci.yml")" = '["pest","pint"]' ]
  [ "$(yq '.jobs."tests-passed".if' "$WF/ci.yml")" = "always()" ]
  [ "$(yq '.jobs."tests-passed"."runs-on"' "$WF/ci.yml")" = "ubuntu-latest" ]
  yq '.jobs."tests-passed".steps[0].run' "$WF/ci.yml" | grep -q "contains(needs.\*.result, 'failure')"
  grep -q '# code style' "$WF/ci.yml"
  [ "$(ci_plan "$WF")" = "ok" ]
}

@test "ci.yml with tests-passed: ok" {
  stage ci-migrated.yml ci.yml
  run ci_plan "$WF"
  [ "$output" = "ok" ]
}

@test "ok wins even when other test workflows exist" {
  stage ci-migrated.yml ci.yml
  cp "$FX/phpstan.yml" "$WF/phpstan.yml"
  run ci_plan "$WF"
  [ "$output" = "ok" ]
}

@test "tests.yml + phpstan.yml: manual several test workflows" {
  stage tests.yml tests.yml
  cp "$FX/phpstan.yml" "$WF/phpstan.yml"
  run ci_plan "$WF"
  [ "$output" = "manual several test workflows" ]
}

@test "no workflows: manual no tests" {
  run ci_plan "$WF"
  [ "$output" = "manual no tests" ]
}

@test "only phpstan.yml: manual no tests" {
  stage phpstan.yml phpstan.yml
  run ci_plan "$WF"
  [ "$output" = "manual no tests" ]
}

@test "single ci.yml without tests-passed migrates in place" {
  stage ci-plain.yml ci.yml
  run ci_plan "$WF"
  [ "$output" = "migrate ci.yml" ]
  run ci_migrate "$WF" ci.yml
  [ "$status" -eq 0 ]
  [ "$(yq -o=json -I=0 '.jobs."tests-passed".needs' "$WF/ci.yml")" = '["test"]' ]
  [ "$(ls "$WF" | grep -c yml)" -eq 1 ]
}

@test "migrating twice does not add a second job and leaves the file intact" {
  stage ci-plain.yml ci.yml
  ci_migrate "$WF" ci.yml
  before="$(cat "$WF/ci.yml")"
  run ci_migrate "$WF" ci.yml
  [ "$status" -eq 0 ]
  [ "$(cat "$WF/ci.yml")" = "$before" ]
  [ "$(yq '[.jobs | keys | .[] | select(. == "tests-passed")] | length' "$WF/ci.yml")" = "1" ]
}

@test "invalid YAML: non-zero, no rename, file untouched" {
  printf 'jobs: [unclosed\n' >"$WF/tests.yml"
  git -C "$WF" add -A; git -C "$WF" commit -q -m bad
  run ! ci_migrate "$WF" tests.yml
  [ -f "$WF/tests.yml" ]
  [ ! -e "$WF/ci.yml" ]
}

@test "missing file: non-zero" {
  run ! ci_migrate "$WF" tests.yml
  [ ! -e "$WF/ci.yml" ]
}

@test "tests.yml that already has tests-passed is only renamed to ci.yml" {
  stage ci-migrated.yml tests.yml
  before="$(cat "$WF/tests.yml")"
  run ci_plan "$WF"
  [ "$output" = "migrate tests.yml" ]
  run ci_migrate "$WF" tests.yml
  [ "$status" -eq 0 ]
  [ ! -e "$WF/tests.yml" ]
  [ "$(cat "$WF/ci.yml")" = "$before" ]
  git -C "$WF" status --porcelain | grep -q '^R'
}

@test "migration keeps the original text and appends the job as a block" {
  stage ci-formatted.yml ci.yml
  run ci_migrate "$WF" ci.yml
  [ "$status" -eq 0 ]
  # the original file is an unchanged prefix (blank lines, flow maps, comments)
  [ "$(head -n "$(wc -l <"$FX/ci-formatted.yml")" "$WF/ci.yml")" = "$(cat "$FX/ci-formatted.yml")" ]
  [ "$(yq -o=json -I=0 '.jobs."tests-passed".needs' "$WF/ci.yml")" = '["node","php"]' ]
  [ "$(yq '.jobs."tests-passed".if' "$WF/ci.yml")" = "always()" ]
  yq '.jobs."tests-passed".steps[0].run' "$WF/ci.yml" | grep -q "contains(needs.\*.result, 'skipped')"
  # appended block: blank line, then the job at the indent of the other jobs
  tail -n +"$(($(wc -l <"$FX/ci-formatted.yml") + 1))" "$WF/ci.yml" | head -n 2 | {
    read -r l1 || true; IFS= read -r l2
    [ -z "$l1" ] && [ "$l2" = "  tests-passed:" ]
  }
}

@test "migration keeps four-space job indentation" {
  printf 'name: CI\non: push\njobs:\n    test:\n        runs-on: ubuntu-latest\n        steps:\n            - run: make\n' >"$WF/ci.yml"
  git -C "$WF" add -A && git -C "$WF" commit -q -m four
  run ci_migrate "$WF" ci.yml
  [ "$status" -eq 0 ]
  grep -q '^    tests-passed:$' "$WF/ci.yml"
  grep -q '^        needs:$' "$WF/ci.yml"
  [ "$(yq -o=json -I=0 '.jobs."tests-passed".needs' "$WF/ci.yml")" = '["test"]' ]
}

@test "jobs not the last top-level key: falls back to a yq rewrite" {
  stage ci-jobs-not-last.yml ci.yml
  run ci_migrate "$WF" ci.yml
  [ "$status" -eq 0 ]
  [ "$(yq -o=json -I=0 '.jobs."tests-passed".needs' "$WF/ci.yml")" = '["test"]' ]
  [ "$(yq '.env.FOO' "$WF/ci.yml")" = bar ]
}
