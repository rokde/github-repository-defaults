#!/usr/bin/env bats
load test_helper
load git_helper
bats_require_minimum_version 1.5.0

setup() {
  setup_env
  export DEFAULTS_CONFIG="$BATS_TEST_TMPDIR/defaults.json"
  jq '.settings_only = ["rokde/beacon-core"]' "$REPO_ROOT/defaults.json" >"$DEFAULTS_CONFIG"
  for f in common repos dependabot pinning ci badges ruleset files pr; do
    # shellcheck source=/dev/null
    . "$REPO_ROOT/lib/$f.sh"
  done
  common_setup
  git_setup
  W="$BATS_TEST_TMPDIR/work"
}

changed() { git -C "$W" status --porcelain --no-renames -uall | cut -c4- | sort; }

@test "files_stage on a plain repo changes exactly the expected paths" {
  plain_repo o/plain
  run files_stage o/plain "$W"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  run changed
  expected=".github/dependabot.yml
.github/workflows/changelog.yml
.github/workflows/ci.yml
.github/workflows/dependabot-auto-merge.yml
.github/workflows/tests.yml
.github/workflows/update-changelog.yml"
  [ "$output" = "$expected" ]
  # pinned
  grep -q "actions/checkout@$SHA_CO # v4" "$W/.github/workflows/ci.yml"
  yq '.jobs | has("tests-passed")' "$W/.github/workflows/ci.yml" | grep -q true
}

@test "{{DEFAULTS_SHA}} is replaced in the written callers" {
  plain_repo o/plain
  stage o/plain "$W"
  grep -q "changelog.yml@$SHA_DEF" "$W/.github/workflows/changelog.yml"
  grep -q "dependabot-auto-merge.yml@$SHA_DEF" "$W/.github/workflows/dependabot-auto-merge.yml"
  if grep -rq '{{DEFAULTS_SHA}}' "$W/.github"; then false; fi
}

@test "without DEFAULTS_SHA the latest release is pinned, its tag as version comment" {
  plain_repo o/plain
  unset DEFAULTS_SHA
  fixture api_repos_rokde_github-repository-defaults_releases_latest '{"tag_name":"v1.2.0"}'
  printf '%s\n' "$SHA_DEF" >"$DEFAULTS_CACHE/sha_rokde_github-repository-defaults_v1.2.0"
  stage o/plain "$W"
  grep -qx "    uses: rokde/github-repository-defaults/.github/workflows/changelog.yml@$SHA_DEF # v1.2.0" "$W/.github/workflows/changelog.yml"
  grep -qx "    uses: rokde/github-repository-defaults/.github/workflows/dependabot-auto-merge.yml@$SHA_DEF # v1.2.0" "$W/.github/workflows/dependabot-auto-merge.yml"
}

@test "without DEFAULTS_SHA and without a release: reported, nothing staged" {
  plain_repo o/plain
  unset DEFAULTS_SHA
  run files_stage o/plain "$W"
  [[ "$output" == *$'o/plain\tfiles\tcannot resolve defaults sha'* ]] || false
  [ ! -e "$W/.github/workflows/changelog.yml" ]
}

@test "DEFAULTS_SHA alone: no version comment and no placeholder left" {
  plain_repo o/plain
  stage o/plain "$W"
  grep -qx "    uses: rokde/github-repository-defaults/.github/workflows/changelog.yml@$SHA_DEF" "$W/.github/workflows/changelog.yml"
  if grep -rq '{{DEFAULTS_' "$W/.github"; then false; fi
}

@test "DEFAULTS_SHA with DEFAULTS_TAG: tag as version comment" {
  plain_repo o/plain
  DEFAULTS_TAG=v9.9.9 stage o/plain "$W"
  grep -q "changelog.yml@$SHA_DEF # v9.9.9\$" "$W/.github/workflows/changelog.yml"
}

@test "auto-merge caller only when ci.yml with tests-passed exists after migration" {
  src="$BATS_TEST_TMPDIR/src_noci"
  mkdir -p "$src/.github/workflows"
  cp "$REPO_ROOT/tests/fixtures/ci/phpstan.yml" "$src/.github/workflows/phpstan.yml"
  cp "$REPO_ROOT/tests/fixtures/ci/tests.yml" "$src/.github/workflows/tests.yml"
  mkbare o/noci "$src"; repo_fx o/noci
  run files_stage o/noci "$W"
  [[ "$output" == *$'o/noci\tci\tmanual: several test workflows'* ]] || false
  [ -f "$W/.github/workflows/changelog.yml" ]
  [ ! -e "$W/.github/workflows/dependabot-auto-merge.yml" ]
}

@test "repo-own dependabot-auto-merge.yml is replaced by the caller" {
  src="$BATS_TEST_TMPDIR/src_own"
  mkdir -p "$src/.github/workflows"
  cp "$REPO_ROOT/tests/fixtures/ci/ci-migrated.yml" "$src/.github/workflows/ci.yml"
  printf 'name: own\n' >"$src/.github/workflows/dependabot-auto-merge.yml"
  mkbare o/own "$src"; repo_fx o/own
  stage o/own "$W"
  grep -q "rokde/github-repository-defaults" "$W/.github/workflows/dependabot-auto-merge.yml"
}

@test "identical FUNDING.yml removed, differing one kept" {
  src="$BATS_TEST_TMPDIR/src_f1"
  mkdir -p "$src/.github"
  cp "$REPO_ROOT/templates/FUNDING.yml" "$src/.github/FUNDING.yml"
  mkbare o/f1 "$src"; repo_fx o/f1
  stage o/f1 "$W"
  [ ! -e "$W/.github/FUNDING.yml" ]
  run changed
  [[ "$output" == *".github/FUNDING.yml"* ]] || false

  src="$BATS_TEST_TMPDIR/src_f2"
  mkdir -p "$src/.github"
  printf 'github: someone\n' >"$src/.github/FUNDING.yml"
  mkbare o/f2 "$src"; repo_fx o/f2
  stage o/f2 "$BATS_TEST_TMPDIR/work2"
  [ -f "$BATS_TEST_TMPDIR/work2/.github/FUNDING.yml" ]
  [[ "$output" == *$'o/f2\tfunding\tFUNDING.yml differs from owner template, not removed'* ]]
}

@test "dependabot-auto-merge.yml without ci.yml tests-passed is removed and reported" {
  src="$BATS_TEST_TMPDIR/src_noci2"
  mkdir -p "$src/.github/workflows"
  cp "$REPO_ROOT/tests/fixtures/ci/phpstan.yml" "$src/.github/workflows/phpstan.yml"
  cp "$REPO_ROOT/tests/fixtures/ci/tests.yml" "$src/.github/workflows/tests.yml"
  printf 'name: own\n' >"$src/.github/workflows/dependabot-auto-merge.yml"
  mkbare o/noci2 "$src"; repo_fx o/noci2
  stage o/noci2 "$W"
  [ ! -e "$W/.github/workflows/dependabot-auto-merge.yml" ]
  [[ "$output" == *$'o/noci2\tfiles\tdependabot-auto-merge.yml removed: no ci.yml with tests-passed'* ]]
}

@test "an unresolvable action ref is reported, not hidden" {
  src="$BATS_TEST_TMPDIR/src_pin"
  mkdir -p "$src/.github/workflows"
  printf 'jobs:\n  a:\n    steps:\n      - uses: zzz/unknown@v9\n' >"$src/.github/workflows/x.yml"
  mkbare o/pin "$src"; repo_fx o/pin
  stage o/pin "$W"
  [[ "$output" == *$'o/pin\tactions\tcannot pin x.yml'* ]]
}

@test "owner FUNDING template wins over the default" {
  src="$BATS_TEST_TMPDIR/src_f3"
  mkdir -p "$src"
  cp "$REPO_ROOT/templates/FUNDING.clonio-dev.yml" "$src/FUNDING.yml"
  mkbare clonio-dev/x "$src"; repo_fx clonio-dev/x
  stage clonio-dev/x "$W"
  [ ! -e "$W/FUNDING.yml" ]
}

@test "workflow-release repos get the changelog report" {
  plain_repo donePM/nudged
  run files_stage donePM/nudged "$W"
  [[ "$output" == *$'donePM/nudged\tchangelog\trelease created by a workflow: call changelog.yml from the release workflow by hand'* ]] || false
  plain_repo o/plain
  run files_stage o/plain "$BATS_TEST_TMPDIR/w2"
  [[ "$output" != *changelog* ]]
}

@test "empty repo: files skipped, no further file calls" {
  fixture api_repos_o_empty '{"private":false}'
  run files_stage o/empty "$W"
  [ "$status" -eq 0 ]
  [ "$output" = $'o/empty\tfiles\tempty: files skipped' ]
  [ ! -e "$W/.git" ]
  run files_check o/empty
  [ "$output" = $'o/empty\tfiles\tempty: files skipped' ]
}

@test "settings-only repo: files skipped" {
  plain_repo rokde/beacon-core
  run files_stage rokde/beacon-core "$W"
  [ "$output" = $'rokde/beacon-core\tfiles\tfiles skipped (settings only)' ]
  [ ! -e "$W/.git" ]
}

@test "files_check reports each changed path, never pushes" {
  plain_repo o/plain
  before="$(git -C "$DEFAULTS_GIT_BASE/o/plain.git" rev-parse --all)"
  run files_check o/plain
  [ "$status" -eq 0 ]
  [[ "$output" == *$'o/plain\tfiles\t.github/dependabot.yml: would change'* ]] || false
  [[ "$output" == *$'o/plain\tfiles\t.github/workflows/tests.yml: would change'* ]] || false
  [ "$(git -C "$DEFAULTS_GIT_BASE/o/plain.git" rev-parse --all)" = "$before" ]
  [ "$(deviation_count)" -ge 5 ]
}

@test "files_check: no tests is an info line, not a deviation" {
  src="$BATS_TEST_TMPDIR/src_m"
  mkdir -p "$src"
  printf 'x\n' >"$src/README.md"
  mkbare o/m "$src"; repo_fx o/m
  run files_check o/m
  [[ "$output" == *$'o/m\tci\tmanual: no tests'* ]] || false
  ! grep -q $'\tci\t' "$DEFAULTS_CACHE/deviations"
}

@test "clone failure is reported as a deviation" {
  repo_fx o/gone
  run files_stage o/gone "$W"
  [ "$output" = $'o/gone\tfiles\tclone failed: files skipped' ]
  [ "$(deviation_count)" -eq 1 ]
  [ ! -e "$W/.git" ]
}

@test "default_branch set but remote has no commits: empty, info, no deviation" {
  mkdir -p "$DEFAULTS_GIT_BASE/o"
  git init -q --bare "$DEFAULTS_GIT_BASE/o/hollow.git"
  repo_fx o/hollow
  run files_stage o/hollow "$W"
  [ "$output" = $'o/hollow\tfiles\tempty: files skipped' ]
  [ "$(deviation_count)" -eq 0 ]
  [ "$(gh_calls | wc -l | tr -d ' ')" -eq 1 ]
  [ ! -e "$W/.git" ]
}

@test "tests.yml that already has tests-passed: renamed to ci.yml, auto-merge caller written" {
  src="$BATS_TEST_TMPDIR/src_tp"
  mkdir -p "$src/.github/workflows"
  cp "$REPO_ROOT/tests/fixtures/ci/ci-migrated.yml" "$src/.github/workflows/tests.yml"
  mkbare o/tp "$src"; repo_fx o/tp
  run files_stage o/tp "$W"
  [ "$status" -eq 0 ]
  [[ "$output" != *manual* ]] || false
  [ -f "$W/.github/workflows/ci.yml" ]
  [ ! -e "$W/.github/workflows/tests.yml" ]
  [ -f "$W/.github/workflows/dependabot-auto-merge.yml" ]
}

@test "README badges follow the tests.yml -> ci.yml rename in the staged tree" {
  src="$BATS_TEST_TMPDIR/src_badge"
  mkdir -p "$src/.github/workflows"
  cp "$REPO_ROOT/tests/fixtures/ci/tests.yml" "$src/.github/workflows/tests.yml"
  cat >"$src/README.md" <<'MD'
[![Tests](https://img.shields.io/github/actions/workflow/status/o/badge/tests.yml?branch=main)](https://github.com/o/badge/actions/workflows/tests.yml?query=branch%3Amain)
MD
  mkbare o/badge "$src"; repo_fx o/badge
  stage o/badge "$W"
  grep -q 'o/badge/ci.yml?branch=main' "$W/README.md"
  grep -q 'actions/workflows/ci.yml?query' "$W/README.md"
  if grep -q 'tests.yml' "$W/README.md"; then false; fi
  run changed
  [[ "$output" == *README.md* ]]
}

@test "README untouched when ci migration is not possible" {
  src="$BATS_TEST_TMPDIR/src_badge2"
  mkdir -p "$src/.github/workflows"
  cp "$REPO_ROOT/tests/fixtures/ci/phpstan.yml" "$src/.github/workflows/phpstan.yml"
  cp "$REPO_ROOT/tests/fixtures/ci/tests.yml" "$src/.github/workflows/tests.yml"
  printf '[t](.github/workflows/tests.yml)\n' >"$src/README.md"
  mkbare o/badge2 "$src"; repo_fx o/badge2
  run files_stage o/badge2 "$W"
  grep -q '(.github/workflows/tests.yml)' "$W/README.md"
}

@test "README referencing removed update-changelog.yml is reported, not rewritten" {
  src="$BATS_TEST_TMPDIR/src_badge3"
  mkdir -p "$src/.github/workflows"
  cp "$REPO_ROOT/tests/fixtures/ci/tests.yml" "$src/.github/workflows/tests.yml"
  printf 'x\n' >"$src/.github/workflows/update-changelog.yml"
  printf '[c](https://github.com/o/badge3/actions/workflows/update-changelog.yml/badge.svg)\n' >"$src/README.md"
  mkbare o/badge3 "$src"; repo_fx o/badge3
  run files_stage o/badge3 "$W"
  [ "$status" -eq 0 ]
  [[ "$output" == *$'o/badge3\tfiles\tREADME references removed workflow update-changelog.yml: fix by hand'* ]]
  grep -q 'update-changelog.yml/badge.svg' "$W/README.md"
}

@test "README without reference to update-changelog.yml is not reported" {
  plain_repo o/quiet
  run files_stage o/quiet "$W"
  [[ "$output" != *"update-changelog"* ]]
}

@test "the defaults repo itself keeps its reusable workflows: no callers written" {
  src="$BATS_TEST_TMPDIR/src_self"
  mkdir -p "$src/.github/workflows"
  cp "$REPO_ROOT/tests/fixtures/ci/ci-migrated.yml" "$src/.github/workflows/ci.yml"
  printf 'name: reusable changelog\non: workflow_call\n' >"$src/.github/workflows/changelog.yml"
  printf 'name: reusable auto-merge\non: workflow_call\n' >"$src/.github/workflows/dependabot-auto-merge.yml"
  mkbare rokde/github-repository-defaults "$src"; repo_fx rokde/github-repository-defaults
  run files_stage rokde/github-repository-defaults "$W"
  [ "$status" -eq 0 ]
  grep -q 'reusable changelog' "$W/.github/workflows/changelog.yml"
  grep -q 'reusable auto-merge' "$W/.github/workflows/dependabot-auto-merge.yml"
  [ -f "$W/.github/dependabot.yml" ]
}
