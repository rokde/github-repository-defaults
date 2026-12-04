#!/usr/bin/env bats
load test_helper

setup() {
  setup_env
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/common.sh"
  # shellcheck source=/dev/null
  . "$REPO_ROOT/lib/pinning.sh"
  cd "$REPO_ROOT"
  FILES="$(ls .github/workflows/*.yml templates/workflows/*.yml)"
}

@test "every uses: is pinned to a SHA (except the DEFAULTS_SHA placeholder)" {
  local f bad=""
  for f in $FILES; do
    bad="$bad$(unpinned_refs "$f" | grep -v '@{{DEFAULTS_SHA}}$' || true)"
  done
  [ -z "$bad" ] || { echo "unpinned: $bad"; false; }
}

@test "pinned uses: carry a version comment" {
  local f bad=""
  for f in $FILES; do
    bad="$bad$(grep -E 'uses: [^ ]+@[0-9a-f]{40}$' "$f" || true)"
  done
  [ -z "$bad" ] || { echo "no version comment: $bad"; false; }
}

@test "all workflow files and FUNDING files parse with yq" {
  local f
  for f in $FILES templates/FUNDING.yml templates/FUNDING.clonio-dev.yml; do
    yq '.' "$f" >/dev/null
  done
}

@test "callers reference the reusable workflow of the same name at the placeholder" {
  local n
  for n in dependabot-auto-merge changelog; do
    [ -f ".github/workflows/$n.yml" ]
    run yq '.jobs[].uses' "templates/workflows/$n.yml"
    [ "$output" = "rokde/github-repository-defaults/.github/workflows/$n.yml@{{DEFAULTS_SHA}}" ]
  done
}

@test "auto-merge caller: pull_request_target, dependabot only, write permissions" {
  local f=templates/workflows/dependabot-auto-merge.yml
  [ "$(yq '.on | keys | .[]' $f)" = pull_request_target ]
  [ "$(yq '.jobs[].if' $f)" = "github.actor == 'dependabot[bot]'" ]
  [ "$(yq '.jobs[].permissions.contents' $f)" = write ]
  [ "$(yq '.jobs[].permissions."pull-requests"' $f)" = write ]
}

@test "changelog caller: release published, tag, contents read, app key secret" {
  local f=templates/workflows/changelog.yml
  [ "$(yq '.on.release.types[]' $f)" = published ]
  [ "$(yq '.jobs[].with.tag' $f)" = '${{ github.event.release.tag_name }}' ]
  [ "$(yq '.jobs[].permissions.contents' $f)" = read ]
  [ "$(yq '.jobs[].secrets."app-private-key"' $f)" = '${{ secrets.DEFAULTS_APP_PRIVATE_KEY }}' ]
}

@test "reusable workflows are workflow_call with minimal permissions" {
  [ "$(yq '.on.workflow_call.inputs.tag.required' .github/workflows/changelog.yml)" = true ]
  [ "$(yq '.on.workflow_call.secrets."app-private-key".required' .github/workflows/changelog.yml)" = true ]
  [ "$(yq '.permissions.contents' .github/workflows/changelog.yml)" = read ]
  [ "$(yq '.permissions.contents' .github/workflows/dependabot-auto-merge.yml)" = write ]
  [ "$(yq '.permissions."pull-requests"' .github/workflows/dependabot-auto-merge.yml)" = write ]
}

@test "changelog workflow: creates a missing file, sees untracked, is re-run safe" {
  local run
  run="$(yq '.. | select(has("run")) | .run' .github/workflows/changelog.yml)"
  yq '.jobs.changelog.steps[] | select(.uses != null) | .uses' .github/workflows/changelog.yml | grep -q 'changelog-updater-action'
  # file is created before the updater step runs
  [ "$(yq '.jobs.changelog.steps | to_entries | .[] | select(.value.run != null and (.value.run | contains("Changelog"))) | .key' .github/workflows/changelog.yml)" -lt \
    "$(yq '.jobs.changelog.steps | to_entries | .[] | select(.value.uses != null and (.value.uses | contains("changelog-updater"))) | .key' .github/workflows/changelog.yml)" ]
  printf '%s' "$run" | grep -q "\[ -f CHANGELOG.md \] || printf '# Changelog"
  printf '%s' "$run" | grep -q 'git status --porcelain CHANGELOG.md'
  if printf '%s' "$run" | grep -q 'git diff --quiet'; then false; fi
  printf '%s' "$run" | grep -q 'git switch -C'
  printf '%s' "$run" | grep -q 'force-with-lease'
  printf '%s' "$run" | grep -q 'gh pr list --head'
}

@test "no run: block interpolates inputs or event data" {
  local f bad=""
  for f in $FILES; do
    bad="$bad$(yq '.. | select(has("run")) | .run' "$f" | grep -E '\$\{\{ *(inputs\.|github\.event\.|steps\.[^}]*outputs)' || true)"
  done
  [ -z "$bad" ] || { echo "injection risk: $bad"; false; }
}

@test "ci.yml has bats, shellcheck and the tests-passed job" {
  local f=.github/workflows/ci.yml
  [ "$(yq '.jobs."tests-passed".if' $f)" = 'always()' ]
  [ "$(yq '.jobs."tests-passed".needs | sort | join(",")' $f)" = "bats,shellcheck" ]
  grep -q 'bats tests/' $f
  grep -q 'shellcheck' $f
  # shellcheck disable=SC2016
  run yq '.jobs."tests-passed".steps[0].run' $f
  [ "$output" = '[[ "${{ !contains(needs.*.result, '"'failure'"') && !contains(needs.*.result, '"'cancelled'"') && !contains(needs.*.result, '"'skipped'"') }}" == "true" ]]' ]
}

@test "FUNDING files have exactly the global content" {
  [ "$(cat templates/FUNDING.yml)" = 'custom: "https://www.paypal.me/rok"
buy_me_a_coffee: robertkummer' ]
  [ "$(cat templates/FUNDING.clonio-dev.yml)" = 'github: clonio-dev
custom: "https://www.paypal.me/rok"
buy_me_a_coffee: robertkummer' ]
}
