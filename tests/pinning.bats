#!/usr/bin/env bats
load test_helper
bats_require_minimum_version 1.5.0

SHA1=1111111111111111111111111111111111111111
SHA2=2222222222222222222222222222222222222222
SHA3=3333333333333333333333333333333333333333

setup() {
  setup_env
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/common.sh"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/pinning.sh"
  common_setup
  WF="$BATS_TEST_TMPDIR/ci.yml"
}

lightweight() { fixture "api_repos_$1_git_ref_tags_$2" "{\"object\":{\"type\":\"commit\",\"sha\":\"$3\"}}"; }

@test "resolve_sha: lightweight tag gives the commit sha" {
  lightweight actions_checkout v4 $SHA1
  run resolve_sha actions/checkout v4
  [ "$status" -eq 0 ]
  [ "$output" = $SHA1 ]
}

@test "resolve_sha: annotated tag is peeled via git/tags" {
  fixture api_repos_o_r_git_ref_tags_v1 "{\"object\":{\"type\":\"tag\",\"sha\":\"$SHA2\"}}"
  fixture api_repos_o_r_git_tags_$SHA2 "{\"object\":{\"type\":\"commit\",\"sha\":\"$SHA3\"}}"
  run resolve_sha o/r v1
  [ "$output" = $SHA3 ]
}

@test "resolve_sha: falls back to a branch" {
  fixture api_repos_o_r_git_ref_tags_main '{"message":"Not Found"}' 404
  fixture api_repos_o_r_git_ref_heads_main "{\"object\":{\"type\":\"commit\",\"sha\":\"$SHA1\"}}"
  run resolve_sha o/r main
  [ "$output" = $SHA1 ]
}

@test "resolve_sha: unknown ref fails" {
  fixture api_repos_o_r_git_ref_tags_nope '{"message":"Not Found"}' 404
  fixture api_repos_o_r_git_ref_heads_nope '{"message":"Not Found"}' 404
  run resolve_sha o/r nope
  [ "$status" -ne 0 ]
  [ -z "$output" ]
}

@test "resolve_sha: second resolve makes no API call" {
  lightweight actions_checkout v4 $SHA1
  resolve_sha actions/checkout v4 >/dev/null
  : >"$FAKE_GH_LOG"
  run resolve_sha actions/checkout v4
  [ "$output" = $SHA1 ]
  [ -z "$(gh_calls)" ]
}

@test "pin_workflow: tag becomes sha with tag comment, indentation and list dash kept" {
  lightweight actions_checkout v4 $SHA1
  printf 'jobs:\n  b:\n    steps:\n      - uses: actions/checkout@v4\n      - name: x\n        uses: actions/checkout@v4\n' >"$WF"
  run pin_workflow "$WF"
  [ "$status" -eq 0 ]
  [ "$(sed -n 4p "$WF")" = "      - uses: actions/checkout@$SHA1 # v4" ]
  [ "$(sed -n 6p "$WF")" = "        uses: actions/checkout@$SHA1 # v4" ]
  [ "$(sed -n 5p "$WF")" = "      - name: x" ]
}

@test "pin_workflow: annotated tag is peeled" {
  fixture api_repos_o_r_git_ref_tags_v1 "{\"object\":{\"type\":\"tag\",\"sha\":\"$SHA2\"}}"
  fixture api_repos_o_r_git_tags_$SHA2 "{\"object\":{\"type\":\"commit\",\"sha\":\"$SHA3\"}}"
  printf '      - uses: o/r@v1\n' >"$WF"
  pin_workflow "$WF"
  [ "$(cat "$WF")" = "      - uses: o/r@$SHA3 # v1" ]
}

@test "pin_workflow: owner/repo/path resolves against owner/repo" {
  lightweight github_codeql-action v3 $SHA1
  printf '      - uses: github/codeql-action/analyze@v3\n' >"$WF"
  pin_workflow "$WF"
  [ "$(cat "$WF")" = "      - uses: github/codeql-action/analyze@$SHA1 # v3" ]
}

@test "pin_workflow: quoted values keep their quotes" {
  lightweight actions_checkout v4 $SHA1
  printf "      - uses: 'actions/checkout@v4'\n      - uses: \"actions/checkout@v4\"\n" >"$WF"
  pin_workflow "$WF"
  [ "$(sed -n 1p "$WF")" = "      - uses: 'actions/checkout@$SHA1' # v4" ]
  [ "$(sed -n 2p "$WF")" = "      - uses: \"actions/checkout@$SHA1\" # v4" ]
}

@test "pin_workflow: existing trailing comment is kept after the tag" {
  lightweight actions_checkout v4 $SHA1
  printf '      - uses: actions/checkout@v4  # fetch code\n' >"$WF"
  pin_workflow "$WF"
  [ "$(cat "$WF")" = "      - uses: actions/checkout@$SHA1 # v4 fetch code" ]
}

@test "pin_workflow: local, docker and already pinned refs are unchanged" {
  printf '      - uses: ./.github/actions/x\n      - uses: docker://alpine:3\n      - uses: actions/checkout@%s # v4\n' $SHA1 >"$WF"
  cp "$WF" "$WF.orig"
  run pin_workflow "$WF"
  [ "$status" -eq 0 ]
  cmp "$WF" "$WF.orig"
  [ -z "$(gh_calls)" ]
}

@test "pin_workflow: unresolvable ref stays, others are pinned, returns 1" {
  lightweight actions_checkout v4 $SHA1
  fixture api_repos_o_bad_git_ref_tags_v9 '{"message":"Not Found"}' 404
  fixture api_repos_o_bad_git_ref_heads_v9 '{"message":"Not Found"}' 404
  printf '      - uses: o/bad@v9\n      - uses: actions/checkout@v4\n' >"$WF"
  run --separate-stderr pin_workflow "$WF"
  [ "$status" -eq 1 ]
  [[ "$stderr" == *"o/bad@v9"* ]] || false
  [ "$(sed -n 1p "$WF")" = "      - uses: o/bad@v9" ]
  [ "$(sed -n 2p "$WF")" = "      - uses: actions/checkout@$SHA1 # v4" ]
}

@test "pin_workflow: leaves no temp files behind" {
  export TMPDIR="$BATS_TEST_TMPDIR/tmp"; mkdir -p "$TMPDIR"
  lightweight actions_checkout v4 $SHA1
  printf '      - uses: actions/checkout@v4\n' >"$WF"
  pin_workflow "$WF"
  [ -z "$(ls "$TMPDIR")" ]
}

@test "unpinned_refs: lists only unpinned remote refs" {
  printf '      - uses: actions/checkout@v4\n      - uses: ./x\n      - uses: docker://a:1\n      - uses: o/r/p@main\n      - uses: a/b@%s\n' $SHA1 >"$WF"
  run unpinned_refs "$WF"
  [ "$output" = "$(printf 'actions/checkout@v4\no/r/p@main')" ]
}

@test "unpinned_refs: fully pinned file prints nothing" {
  printf '      - uses: a/b@%s # v1\n' $SHA1 >"$WF"
  run unpinned_refs "$WF"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}
