#!/usr/bin/env bash
# Repo discovery. Bash 3.2 compatible. Needs lib/common.sh.

# auth_login: login of the authenticated gh user (cached per run).
auth_login() {
  local f="$DEFAULTS_CACHE/auth_login"
  if [ ! -s "$f" ]; then
    api user | jq -r '.login // empty' >"$f"
  fi
  cat "$f"
}

# repo_json <owner/repo>: cached `gh api repos/<r>` body (empty output on error).
repo_json() {
  local f="$DEFAULTS_CACHE/repo_${1//\//__}.json"
  if [ ! -s "$f" ]; then
    api "repos/$1" >"$f.tmp"
    if [ "${API_STATUS:-}" = 200 ]; then
      mv "$f.tmp" "$f"
    else
      rm -f "$f.tmp"
      return 0
    fi
  fi
  cat "$f"
}

# is_settings_only <owner/repo>: true for every <owner>/.github repo and the settings-only list;
# an "<owner>/*" entry covers every repo of that owner.
is_settings_only() {
  [ "${1#*/}" = .github ] || _in_config_list settings_only "$1" || _in_config_list settings_only "${1%%/*}/*"
}

# _in_config_list <key> <value>: true when defaults.json .<key> contains value.
_in_config_list() {
  jq -e --arg r "$2" ".$1 | index(\$r) != null" "${DEFAULTS_CONFIG:-$DEFAULTS_ROOT/defaults.json}" >/dev/null 2>&1
}

# repos_in_scope: sorted owner/repo lines, skipping excluded, archived, forks,
# templates and mirrors. Archived is re-checked on repos/<r> (never trust the list).
repos_in_scope() {
  local owner me path repo json listing
  me="$(auth_login)"
  config '.owners[]' | while IFS= read -r owner; do
    if [ "$owner" = "$me" ]; then
      path="user/repos?affiliation=owner&per_page=100"
    else
      path="orgs/$owner/repos?per_page=100&type=all"
    fi
    listing="$DEFAULTS_CACHE/list_${owner}.json"
    if ! gh api --paginate "$path" >"$listing" 2>"$listing.err"; then
      # stdout carries the repo list, so the deviation line goes to stderr
      report "$owner" repos "listing failed: $(tr '\n' ' ' <"$listing.err")" >&2
      continue
    fi
    jq -r --arg o "$owner" '
      .[] | select((.fork | not) and (.is_template | not) and (.archived | not)
                   and (.mirror_url == null)) | select((.owner.login | ascii_downcase) == ($o | ascii_downcase)) | .full_name' "$listing"
  done | sort -u | while IFS= read -r repo; do
    _in_config_list exclude "$repo" && continue
    json="$(repo_json "$repo")"
    # unreadable: still emitted, so the caller reports it
    if [ -n "$json" ]; then
      printf '%s' "$json" | jq -e '.archived == true' >/dev/null && continue
    fi
    printf '%s\n' "$repo"
  done
}
