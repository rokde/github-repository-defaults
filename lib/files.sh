#!/usr/bin/env bash
# Stage the standard file changes of one repo in a clone. Bash 3.2 compatible.
# Needs lib/common.sh, repos.sh, dependabot.sh, pinning.sh, ci.sh, badges.sh.

# _files_skip <repo>: when files are not managed for this repo, print the info line and
# succeed (so callers stop). Empty repos have no default_branch in repo_json.
_files_skip() {
  local json
  if is_settings_only "$1"; then
    info "$1" files "files skipped (settings only)"
    return 0
  fi
  json="$(repo_json "$1")"
  if [ -z "$(printf '%s' "$json" | jq -r '.default_branch // empty' 2>/dev/null)" ]; then
    info "$1" files "empty: files skipped"
    return 0
  fi
  return 1
}

# _files_clone <repo> <dir>: shallow clone of the default branch. Returns 1 when the repo
# is empty (no default branch, no heads on the remote, or the clone has no HEAD) and 2 when git clone failed;
# nothing is left in dir in both cases.
_files_clone() {
  local repo="$1" dir="$2" branch url heads
  branch="$(repo_json "$repo" | jq -r '.default_branch // empty')"
  [ -n "$branch" ] || return 1
  url="$(git_url "$repo")"
  git_noninteractive
  # a repo without commits still reports a default_branch: ask the remote first
  heads="$(git ls-remote --heads "$url" 2>/dev/null)" || return 2
  [ -n "$heads" ] || return 1
  rm -rf "$dir"
  if ! git clone -q --depth 1 --branch "$branch" "$url" "$dir" >/dev/null 2>&1; then
    rm -rf "$dir"
    return 2
  fi
  if ! git -C "$dir" rev-parse -q --verify HEAD >/dev/null 2>&1; then
    rm -rf "$dir"
    return 1
  fi
}

# _files_tmp: a fresh temp dir path under $DEFAULTS_CACHE (not created).
_files_tmp() {
  local base
  base="$(mktemp -d "$DEFAULTS_CACHE/tmp.XXXXXX")" || return 1
  printf '%s/w\n' "$base"
}

# _files_defaults_pin: prints "<sha> <tag>" for the callers. $DEFAULTS_SHA (with the
# optional $DEFAULTS_TAG), else the latest release of the defaults repo. Pinning a release
# instead of main keeps commits on main from changing every caller; Dependabot bumps the
# pin when a new release is published (the tag is the version comment it reads).
_files_defaults_pin() {
  local tag sha
  if [ -n "${DEFAULTS_SHA:-}" ]; then
    printf '%s %s\n' "$DEFAULTS_SHA" "${DEFAULTS_TAG:-}"
    return 0
  fi
  tag="$(api repos/rokde/github-repository-defaults/releases/latest </dev/null | jq -r '.tag_name // empty' 2>/dev/null)"
  [ -n "$tag" ] || return 1
  sha="$(resolve_sha rokde/github-repository-defaults "$tag")" || return 1
  printf '%s %s\n' "$sha" "$tag"
}

# _files_caller <template> <dest> <sha> [tag]: copy a caller workflow, filling the sha and
# the tag as version comment (no comment without a tag).
_files_caller() {
  mkdir -p "$(dirname "$2")"
  if [ -n "${4:-}" ]; then
    sed -e "s/{{DEFAULTS_SHA}}/$3/g" -e "s/{{DEFAULTS_TAG}}/$4/g" "$1" >"$2"
  else
    sed -e "s/{{DEFAULTS_SHA}}/$3/g" -e "s/ # {{DEFAULTS_TAG}}//g" "$1" >"$2"
  fi
}

# files_stage <repo> <workdir>: clone and rewrite the standard files (no commit).
# Skipped repos leave workdir without a .git.
files_stage() {
  local repo="$1" dir="$2" wf plan pin sha tag owner tpl f tree rc
  if _files_skip "$repo"; then return 0; fi
  _files_clone "$repo" "$dir"
  rc=$?
  if [ "$rc" = 2 ]; then
    report "$repo" files "clone failed: files skipped"
    return 0
  elif [ "$rc" != 0 ]; then
    info "$repo" files "empty: files skipped"
    return 0
  fi
  if ! pin="$(_files_defaults_pin)" || [ -z "${pin%% *}" ]; then
    report "$repo" files "cannot resolve defaults sha"
    rm -rf "$dir"
    return 1
  fi
  sha="${pin%% *}"
  tag="${pin#* }"
  wf="$dir/.github/workflows"

  # dependabot.yml
  tree="$(mktemp "$DEFAULTS_CACHE/tree.XXXXXX")"
  git -C "$dir" ls-files >"$tree"
  mkdir -p "$dir/.github"
  if dependabot_render "$tree" "$dir/.github/dependabot.yml" >"$tree.out"; then
    cat "$tree.out" >"$dir/.github/dependabot.yml"
  else
    report "$repo" files "cannot render dependabot.yml"
  fi
  rm -f "$tree" "$tree.out"

  # pin every workflow
  for f in "$wf"/*.yml "$wf"/*.yaml; do
    [ -f "$f" ] && { pin_workflow "$f" || report "$repo" actions "cannot pin ${f##*/}"; }
  done

  # ci migration
  plan="$(ci_plan "$wf")"
  case "$plan" in
    "migrate "*)
      if ci_migrate "$wf" "${plan#migrate }"; then
        [ "${plan#migrate }" = ci.yml ] || readme_rename_workflow "$dir" "${plan#migrate }" ci.yml
      else
        report "$repo" ci "manual: migration failed"
      fi
      ;;
    "manual no tests") info "$repo" ci "manual: no tests" ;;
    manual*) report "$repo" ci "manual: ${plan#manual }" ;;
  esac

  # callers (not in the defaults repo itself: there these names are the reusable workflows)
  if [ "$repo" != rokde/github-repository-defaults ]; then
    if [ -f "$wf/update-changelog.yml" ] && readme_references_workflow "$dir" update-changelog.yml; then
      report "$repo" files "README references removed workflow update-changelog.yml: fix by hand"
    fi
    rm -f "$wf/update-changelog.yml"
    if [ "$(ci_plan "$wf")" = ok ]; then
      rm -f "$wf/dependabot-auto-merge.yml"
      _files_caller "$DEFAULTS_ROOT/templates/workflows/dependabot-auto-merge.yml" "$wf/dependabot-auto-merge.yml" "$sha" "$tag"
    elif [ -f "$wf/dependabot-auto-merge.yml" ]; then
      rm -f "$wf/dependabot-auto-merge.yml"
      report "$repo" files "dependabot-auto-merge.yml removed: no ci.yml with tests-passed"
    fi
    _files_caller "$DEFAULTS_ROOT/templates/workflows/changelog.yml" "$wf/changelog.yml" "$sha" "$tag"
    if _in_config_list workflow_release "$repo"; then
      report "$repo" changelog "release created by a workflow: call changelog.yml from the release workflow by hand"
    fi
  fi

  # FUNDING.yml: remove only when identical to the owner template
  owner="${repo%%/*}"
  tpl="$DEFAULTS_ROOT/templates/FUNDING.$owner.yml"
  [ -f "$tpl" ] || tpl="$DEFAULTS_ROOT/templates/FUNDING.yml"
  for f in "$dir/.github/FUNDING.yml" "$dir/FUNDING.yml"; do
    [ -f "$f" ] || continue
    if cmp -s "$f" "$tpl"; then
      rm -f "$f"
    else
      report "$repo" funding "FUNDING.yml differs from owner template, not removed"
    fi
  done
  return 0
}

# files_check <repo>: stage in a temp dir and report each changed path; never pushes.
files_check() {
  local repo="$1" dir line
  dir="$(_files_tmp)" || return 0
  files_stage "$repo" "$dir" || true
  if [ -d "$dir/.git" ]; then
    git -C "$dir" status --porcelain --no-renames -uall | while IFS= read -r line; do
      report "$repo" files "${line:3}: would change"
    done
  fi
  rm -rf "$(dirname "$dir")"
  return 0
}
