#!/usr/bin/env bats
load test_helper

setup() {
  setup_env
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/badges.sh"
  D="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$D/.github"
}

@test "shields.io badge and actions link are rewritten" {
  cat >"$D/README.md" <<'MD'
[![GitHub Tests Action Status](https://img.shields.io/github/actions/workflow/status/rokde/laravel-pergament/tests.yml?branch=main&label=tests&style=flat-square)](https://github.com/rokde/laravel-pergament/actions/workflows/tests.yml?query=branch%3Amain)
MD
  readme_rename_workflow "$D" tests.yml ci.yml
  grep -q 'laravel-pergament/ci.yml?branch=main&label=tests' "$D/README.md"
  grep -q 'actions/workflows/ci.yml?query=branch%3Amain' "$D/README.md"
  if grep -q 'tests.yml' "$D/README.md"; then false; fi
}

@test "native badge.svg and relative links are rewritten" {
  cat >"$D/README.md" <<'MD'
![x](https://github.com/o/r/actions/workflows/tests.yml/badge.svg)
[run](https://github.com/o/r/actions/workflows/tests.yml)
[rel](.github/workflows/tests.yml) and [rel2](./.github/workflows/tests.yml#L3)
<img src=".github/workflows/tests.yml">
see tests.yml in text
MD
  readme_rename_workflow "$D" tests.yml ci.yml
  grep -q 'workflows/ci.yml/badge.svg' "$D/README.md"
  grep -q 'workflows/ci.yml)$' "$D/README.md"
  grep -q '(.github/workflows/ci.yml)' "$D/README.md"
  grep -q '(./.github/workflows/ci.yml#L3)' "$D/README.md"
  grep -q 'src=".github/workflows/ci.yml"' "$D/README.md"
  grep -q 'see tests.yml in text' "$D/README.md"
}

@test "no false match on mytests.yml, tests.yml.bak or tests-yml" {
  cat >"$D/README.md" <<'MD'
[a](https://github.com/o/r/actions/workflows/mytests.yml)
[b](https://github.com/o/r/actions/workflows/tests.yml.bak)
[c](https://github.com/o/r/actions/workflows/testsXyml)
[d](.github/workflows/mytests.yml)
[e](https://img.shields.io/github/actions/workflow/status/o/r/mytests.yml?branch=main)
MD
  cp "$D/README.md" "$BATS_TEST_TMPDIR/before"
  readme_rename_workflow "$D" tests.yml ci.yml
  cmp "$D/README.md" "$BATS_TEST_TMPDIR/before"
}

@test "file without a README is a no-op" {
  printf 'x\n' >"$D/NOTES.md"
  run readme_rename_workflow "$D" tests.yml ci.yml
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(cat "$D/NOTES.md")" = x ]
  [ ! -e "$D/README.md" ]
}

@test ".github/README.md and lowercase readme.md are handled" {
  printf '[a](.github/workflows/tests.yml)\n' >"$D/.github/README.md"
  printf '[a](.github/workflows/tests.yml)\n' >"$D/readme.md"
  printf '[a](.github/workflows/tests.yml)\n' >"$D/OTHER.md"
  readme_rename_workflow "$D" tests.yml ci.yml
  grep -q 'workflows/ci.yml' "$D/.github/README.md"
  grep -q 'workflows/ci.yml' "$D/readme.md"
  grep -q 'workflows/tests.yml' "$D/OTHER.md"
}

@test "readme_references_workflow detects the workflow-path forms only" {
  printf '[a](https://github.com/o/r/actions/workflows/update-changelog.yml)\n' >"$D/README.md"
  readme_references_workflow "$D" update-changelog.yml
  printf 'update-changelog.yml mentioned in text\n' >"$D/README.md"
  run readme_references_workflow "$D" update-changelog.yml
  [ "$status" -ne 0 ]
}
