#!/usr/bin/env bats
load test_helper
bats_require_minimum_version 1.5.0

FX="$BATS_TEST_DIRNAME/fixtures/dependabot"

setup() {
  setup_env
  # goldens are written for a 5 day cooldown, whatever the real default is
  export DEFAULTS_CONFIG="$BATS_TEST_TMPDIR/defaults.json"
  jq '.dependabot.cooldown_default_days = 5' "$REPO_ROOT/defaults.json" >"$DEFAULTS_CONFIG"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/common.sh"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/dependabot.sh"
}

# golden <tree> <expected> [existing]: rendered output equals the hand-written golden file.
golden() {
  run dependabot_render "$FX/$1.tree" ${3:+"$FX/$3"}
  [ "$status" -eq 0 ]
  [ "$output" = "$(cat "$FX/$2")" ]
}

@test "beacon-like tree: github-actions, composer dirs, npm per dir, docker" {
  golden beacon beacon.expected.yml
}

@test "docker entries: one per Dockerfile directory" {
  golden docker docker.expected.yml
}

@test "invalid existing YAML: non-zero, nothing on stdout" {
  printf 'updates: [unclosed\n  - x: : :\n' >"$BATS_TEST_TMPDIR/bad.yml"
  run --separate-stderr dependabot_render "$FX/plain.tree" "$BATS_TEST_TMPDIR/bad.yml"
  [ "$status" -ne 0 ]
  [ -z "$output" ]
  [[ "$stderr" == *"not valid YAML"* ]]
}

@test "missing tree file: non-zero, nothing on stdout" {
  run --separate-stderr dependabot_render "$BATS_TEST_TMPDIR/nope.tree"
  [ "$status" -ne 0 ]
  [ -z "$output" ]
  [[ "$stderr" == *"cannot read tree file"* ]]
}

@test "unreadable config: non-zero, nothing on stdout" {
  DEFAULTS_CONFIG="$BATS_TEST_TMPDIR/nope.json" run --separate-stderr dependabot_render "$FX/plain.tree"
  [ "$status" -ne 0 ]
  [ -z "$output" ]
}

@test "empty existing file is treated as absent" {
  : >"$BATS_TEST_TMPDIR/empty.yml"
  golden plain plain.expected.yml
  run dependabot_render "$FX/plain.tree" "$BATS_TEST_TMPDIR/empty.yml"
  [ "$output" = "$(cat "$FX/plain.expected.yml")" ]
}

@test "no temp files are left behind" {
  export TMPDIR="$BATS_TEST_TMPDIR/tmp"; mkdir -p "$TMPDIR"
  dependabot_render "$FX/beacon.tree" >/dev/null
  printf 'x: [\n' >"$BATS_TEST_TMPDIR/bad.yml"
  dependabot_render "$FX/beacon.tree" "$BATS_TEST_TMPDIR/bad.yml" 2>/dev/null || true
  [ -z "$(ls -A "$TMPDIR")" ]
}

@test "tree without composer or npm yields only github-actions" {
  golden plain plain.expected.yml
}

@test "vendor/ and node_modules/ at any depth are ignored" {
  golden nm nm.expected.yml
}

@test "preserved keys are copied verbatim from the entry with the same directory, with fallback" {
  golden ignore ignore.expected.yml existing-ignore.yml
}

@test "ignore block keeps its comment" {
  run dependabot_render "$FX/ignore.tree" "$FX/existing-ignore.yml"
  [[ "$output" == *"# keep tailwind on v3"* ]]
}

@test "unknown ecosystems and top-level registries are kept verbatim" {
  golden unk unknown.expected.yml existing-unknown.yml
}

@test "output is byte-identical when re-rendered from its own output" {
  dependabot_render "$FX/beacon.tree" >"$BATS_TEST_TMPDIR/a.yml"
  dependabot_render "$FX/beacon.tree" "$BATS_TEST_TMPDIR/a.yml" >"$BATS_TEST_TMPDIR/b.yml"
  cmp "$BATS_TEST_TMPDIR/a.yml" "$BATS_TEST_TMPDIR/b.yml"
  dependabot_render "$FX/unk.tree" "$FX/existing-unknown.yml" >"$BATS_TEST_TMPDIR/c.yml"
  dependabot_render "$FX/unk.tree" "$BATS_TEST_TMPDIR/c.yml" >"$BATS_TEST_TMPDIR/d.yml"
  cmp "$BATS_TEST_TMPDIR/c.yml" "$BATS_TEST_TMPDIR/d.yml"
}

@test "values come from defaults.json, not hardcoded" {
  jq '.dependabot.interval="daily" | .dependabot.cooldown_default_days=9' "$REPO_ROOT/defaults.json" >"$BATS_TEST_TMPDIR/c.json"
  DEFAULTS_CONFIG="$BATS_TEST_TMPDIR/c.json" run dependabot_render "$FX/plain.tree"
  [[ "$output" == *"interval: daily"* && "$output" == *"default-days: 9"* ]]
}

@test "bun lockfile: bun instead of npm for that directory, existing bun entry not duplicated" {
  golden bun bun.expected.yml existing-bun.yml
}

@test "workspace members without their own lockfile are covered by the root entry" {
  golden workspace workspace.expected.yml
}
