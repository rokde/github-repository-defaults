#!/usr/bin/env bash
# Classify and migrate test workflows to ci.yml with a tests-passed job. Bash 3.2 compatible;
# needs yq (mikefarah v4), jq and git.

# _ci_err <message>: error line on stderr.
_ci_err() {
  printf 'ci: %s\n' "$1" >&2
}

# _ci_has_job <file> <job>: succeeds when .jobs has that key.
_ci_has_job() {
  [ "$(JOB="$2" yq '.jobs | has(strenv(JOB))' "$1" 2>/dev/null)" = "true" ]
}

# ci_plan <workflows-dir>: print "ok", "migrate <file>" or "manual <reason>".
ci_plan() {
  local dir="$1" f count=0 found=""
  if [ -f "$dir/ci.yml" ] && _ci_has_job "$dir/ci.yml" tests-passed; then
    echo ok
    return 0
  fi
  for f in tests.yml test.yml ci.yml lint.yml phpstan.yml static-analysis.yml; do
    if [ -f "$dir/$f" ]; then
      count=$((count + 1))
      found="$f"
    fi
  done
  if [ "$count" -gt 1 ]; then
    echo "manual several test workflows"
  elif [ "$count" -eq 1 ] && { [ "$found" = tests.yml ] || [ "$found" = test.yml ] || [ "$found" = ci.yml ]; }; then
    echo "migrate $found"
  else
    echo "manual no tests"
  fi
}

# _ci_append_job <file> <needs-json> <run>: print <file> unchanged plus a blank line and the
# tests-passed job, indented like the existing jobs. Fails when jobs is not the last
# top-level key or the job indentation cannot be found.
_ci_append_job() {
  local src="$1" needs="$2" run="$3" ind
  [ "$(yq 'keys | .[-1] == "jobs"' "$src" 2>/dev/null)" = true ] || return 1
  ind="$(awk '
    /^jobs:[ \t]*(#.*)?$/ { j = 1; next }
    j && /^[ \t]*(#.*)?$/ { next }
    j { match($0, /^ */); print substr($0, 1, RLENGTH); exit }' "$src")"
  [ -n "$ind" ] || return 1
  cat "$src"
  [ -z "$(tail -c 1 "$src")" ] || echo
  # job ids are [A-Za-z0-9_-]: safe as plain scalars; run is single quoted
  printf '%s' "$needs" | jq -r --arg i "$ind" --arg run "$run" --arg q "'" '
    "",
    "\($i)tests-passed:",
    "\($i)\($i)if: always()",
    "\($i)\($i)needs:",
    (.[] | "\($i)\($i)\($i)- \(.)"),
    "\($i)\($i)runs-on: ubuntu-latest",
    "\($i)\($i)steps:",
    "\($i)\($i)\($i)- run: \($q)\($run | gsub($q; $q + $q))\($q)"'
}

# ci_migrate <workflows-dir> <file>: rename <file> to ci.yml (git mv) and append the
# tests-passed job. When <file> already has a tests-passed job it is only renamed (content
# unchanged; nothing to do for ci.yml). Fails without touching anything when the YAML is
# unusable.
ci_migrate() {
  local dir="$1" file="$2" src tmp needs run
  src="$dir/$file"
  if [ ! -f "$src" ]; then
    _ci_err "no such workflow: $src"
    return 1
  fi
  if ! yq '.' "$src" >/dev/null 2>&1; then
    _ci_err "not valid YAML: $src"
    return 1
  fi
  if _ci_has_job "$src" tests-passed; then
    [ "$file" = ci.yml ] && return 0
    if ! git -C "$dir" mv "$file" ci.yml >/dev/null 2>&1; then
      _ci_err "git mv $file ci.yml failed"
      return 1
    fi
    return 0
  fi
  needs="$(yq -o=json '.jobs | keys' "$src" 2>/dev/null | jq -c 'map(select(. != "tests-passed"))')" || needs=""
  if [ -z "$needs" ] || [ "$needs" = "[]" ]; then
    _ci_err "no jobs found in $file"
    return 1
  fi
  # shellcheck disable=SC2016  # the ${{ }} expression is literal workflow text
  run='[[ "${{ !contains(needs.*.result, '"'failure'"') && !contains(needs.*.result, '"'cancelled'"') && !contains(needs.*.result, '"'skipped'"') }}" == "true" ]]'
  tmp="$(mktemp "${TMPDIR:-/tmp}/ci.XXXXXX")" || {
    _ci_err "cannot create temp file"
    return 1
  }
  # keep the file's own formatting: append the job as text when jobs is the last top-level
  # key, and use a yq rewrite only when that fails
  if _ci_append_job "$src" "$needs" "$run" >"$tmp" 2>/dev/null &&
    [ "$(yq -o=json -I=0 '.jobs."tests-passed".needs' "$tmp" 2>/dev/null)" = "$needs" ] &&
    [ "$(RUN="$run" yq '.jobs."tests-passed".steps[0].run == strenv(RUN)' "$tmp" 2>/dev/null)" = true ]; then
    :
  elif ! NEEDS="$needs" RUN="$run" yq '
      .jobs."tests-passed" = {"if": "always()", "needs": env(NEEDS), "runs-on": "ubuntu-latest", "steps": [{"run": strenv(RUN)}]}
    ' "$src" >"$tmp" 2>/dev/null || [ ! -s "$tmp" ]; then
    _ci_err "cannot add tests-passed job to $file"
    rm -f "$tmp"
    return 1
  fi
  if [ "$file" != ci.yml ]; then
    if ! git -C "$dir" mv "$file" ci.yml >/dev/null 2>&1; then
      _ci_err "git mv $file ci.yml failed"
      rm -f "$tmp"
      return 1
    fi
  fi
  if ! cat "$tmp" >"$dir/ci.yml"; then
    _ci_err "cannot write $dir/ci.yml"
    [ "$file" != ci.yml ] && git -C "$dir" mv ci.yml "$file" >/dev/null 2>&1
    rm -f "$tmp"
    return 1
  fi
  rm -f "$tmp"
}
