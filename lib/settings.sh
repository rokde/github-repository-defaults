#!/usr/bin/env bash
# Repo settings: merge flags, features, security, actions. Bash 3.2 compatible.
# Needs lib/common.sh and lib/repos.sh.

# shellcheck disable=SC2016  # GraphQL variables, not shell
_HAS_PROJECTS_QUERY='query($owner:String!,$name:String!){repository(owner:$owner,name:$name){projectsV2{totalCount}}}'

# shellcheck disable=SC2016  # GraphQL variables, not shell
_SPONSORSHIPS_QUERY='query($owner:String!,$name:String!){repository(owner:$owner,name:$name){id hasSponsorshipsEnabled}}'
# shellcheck disable=SC2016
_SPONSORSHIPS_MUTATION='mutation($id:ID!){updateRepository(input:{repositoryId:$id,hasSponsorshipsEnabled:true}){repository{hasSponsorshipsEnabled}}}'

# sponsorships_state <owner/repo>: echoes "on <id>", "off <id>" or "unknown". The REST
# repo JSON has no such field, so it goes through graphql. Stubbed in tests.
sponsorships_state() {
  local f="$DEFAULTS_CACHE/sponsorships.json"
  api graphql -f "query=$_SPONSORSHIPS_QUERY" -f "owner=${1%%/*}" -f "name=${1#*/}" </dev/null >"$f"
  if [ "${API_STATUS:-}" != 200 ]; then echo unknown; return 0; fi
  jq -r '.data.repository // empty | "\(if .hasSponsorshipsEnabled == true then "on" else "off" end) \(.id)"' "$f" 2>/dev/null |
    grep . || echo unknown
}

# sponsorships_enable <repo-node-id>: turns the Sponsor button on. Stubbed in tests.
sponsorships_enable() {
  local f="$DEFAULTS_CACHE/sponsorships_set.json"
  api graphql -f "query=$_SPONSORSHIPS_MUTATION" -f "id=$1" </dev/null >"$f"
  [ "${API_STATUS:-}" = 200 ] &&
    jq -e '.data.updateRepository.repository.hasSponsorshipsEnabled == true' "$f" >/dev/null 2>&1
}

# has_wiki_content <owner/repo>: true when the wiki git repo has a ref. Stubbed in tests.
has_wiki_content() {
  local out
  out="$(git_noninteractive; git ls-remote "$(git_url "$1.wiki")" 2>/dev/null)" || return 1
  [ -n "$out" ]
}

# has_projects <owner/repo>: true when projectsV2.totalCount > 0. A failed lookup
# counts as true, so a feature is never switched off on a guess. Stubbed in tests.
has_projects() {
  local f="$DEFAULTS_CACHE/projects.json"
  api graphql -f "query=$_HAS_PROJECTS_QUERY" -f "owner=${1%%/*}" -f "name=${1#*/}" </dev/null >"$f"
  [ "${API_STATUS:-}" = 200 ] || return 0
  jq -e '(.data.repository.projectsV2.totalCount // 1) > 0' "$f" >/dev/null
}

# _settings_diff <repo-json> <wiki:0|1> <projects:0|1>: JSON {top:[{key,have,want}],
# sa:[{key,have,want}]} with only the keys that differ. wiki/projects 1 = has content,
# so the feature is left alone. sa is empty and allow_auto_merge is not compared for
# private repos (not available on free).
_settings_diff() {
  local private=false
  is_free_private "$1" && private=true
  jq -c --argjson merge "$(config .merge)" --argjson wiki "$2" --argjson proj "$3" \
    --argjson private "$private" '
    . as $r
    | (($merge | if $private then del(.allow_auto_merge) else . end)
       + (if $wiki == 1 then {} else {has_wiki: false} end)
       + (if $proj == 1 then {} else {has_projects: false} end)) as $want
    | {top: [$want | to_entries[] | select($r[.key] != .value)
             | {key, have: $r[.key], want: .value}],
       sa: (if $private then [] else
              [{secret_scanning: "enabled", secret_scanning_push_protection: "enabled"}
               | to_entries[]
               | {key, have: ($r.security_and_analysis[.key].status // "disabled"), want: .value}
               | select(.have != .want)]
            end)}' <<<"$1"
}

# _settings_features <repo> <repo-json>: echoes "<wiki> <projects>" (1 = keep, has content).
_settings_features() {
  local w=0 p=0 json="$2"
  if printf '%s' "$json" | jq -e '.has_wiki == true' >/dev/null && has_wiki_content "$1"; then w=1; fi
  if printf '%s' "$json" | jq -e '.has_projects == true' >/dev/null && has_projects "$1"; then p=1; fi
  printf '%s %s' "$w" "$p"
}

# _settings_alerts <repo>: echoes "on" or "off" (vulnerability alerts).
_settings_alerts() {
  api "repos/$1/vulnerability-alerts" </dev/null >/dev/null
  [ "$API_STATUS" = 204 ] && echo on || echo off
}

# _settings_fixes <repo>: echoes "on" or "off" (automated security fixes).
_settings_fixes() {
  api "repos/$1/automated-security-fixes" </dev/null | jq -r 'if .enabled == true then "on" else "off" end' 2>/dev/null || echo off
}

# _settings_actions <repo>: echoes "<enabled> <allowed_actions>".
_settings_actions() {
  api "repos/$1/actions/permissions" </dev/null | jq -r '"\(.enabled) \(.allowed_actions)"' 2>/dev/null || echo "null null"
}

# _settings_sponsorships <repo> <repo-json> <check|apply>: Sponsor button (shows the
# FUNDING.yml links, also the inherited ones of the owner's .github repo). Public repos only.
_settings_sponsorships() {
  local st
  printf '%s' "$2" | jq -e '.private == false' >/dev/null 2>&1 || return 0
  st="$(sponsorships_state "$1")"
  case "$st" in
    on\ *) ;;
    off\ *)
      if [ "$3" = check ]; then
        report "$1" settings "sponsorships: off (want on)"
      elif ! sponsorships_enable "${st#off }"; then
        report "$1" settings "sponsorships: update failed"
      fi
      ;;
    *) report "$1" settings "sponsorships: cannot read" ;;
  esac
}

settings_check() {
  local repo="$1" json features w p diff
  json="$(repo_json "$repo")"
  [ -n "$json" ] || { report "$repo" settings "cannot read repository"; return 0; }
  features="$(_settings_features "$repo" "$json")"
  w="${features% *}"; p="${features#* }"
  diff="$(_settings_diff "$json" "$w" "$p")"

  printf '%s' "$diff" | jq -r '.top[], .sa[] | "\(.key)\t\(.have)\t\(.want)"' | while IFS=$'\t' read -r key have want; do
    report "$repo" settings "$key: $have (want $want)"
  done
  [ "$w" = 1 ] && info "$repo" settings "has_wiki: on, has content"
  [ "$p" = 1 ] && info "$repo" settings "has_projects: on, has content"
  if is_free_private "$json"; then
    info "$repo" settings "secret scanning: skipped (free)"
  fi

  [ "$(_settings_alerts "$repo")" = on ] || report "$repo" settings "vulnerability-alerts: off (want on)"
  [ "$(_settings_fixes "$repo")" = on ] || report "$repo" settings "automated-security-fixes: off (want on)"
  local act en allowed
  act="$(_settings_actions "$repo")"; en="${act% *}"; allowed="${act#* }"
  [ "$en" = true ] || report "$repo" settings "actions enabled: $en (want true)"
  [ "$allowed" = "$(config .actions.allowed_actions)" ] \
    || report "$repo" settings "actions allowed_actions: $allowed (want $(config .actions.allowed_actions))"
  _settings_sponsorships "$repo" "$json" check
  return 0
}

# _settings_put <repo> <label> <path> [json]: PUT, report a non-2xx status and go on.
_settings_put() {
  if [ -n "${4:-}" ]; then
    api -X PUT "$3" --input - <<<"$4" >/dev/null
  else
    api -X PUT "$3" </dev/null >/dev/null
  fi
  case "$API_STATUS" in
    2??) ;;
    *) report "$1" settings "$2 failed (HTTP $API_STATUS)" ;;
  esac
}

settings_apply() {
  local repo="$1" json features w p diff patch
  json="$(repo_json "$repo")"
  [ -n "$json" ] || { report "$repo" settings "cannot read repository"; return 0; }
  features="$(_settings_features "$repo" "$json")"
  w="${features% *}"; p="${features#* }"
  diff="$(_settings_diff "$json" "$w" "$p")"

  patch="$(printf '%s' "$diff" | jq -c '
    ([.top[] | {(.key): .want}] | add // {})
    + (if (.sa | length) > 0 then {security_and_analysis: ([.sa[] | {(.key): {status: .want}}] | add)} else {} end)')"
  if [ "$patch" != '{}' ]; then
    api -X PATCH "repos/$repo" --input - <<<"$patch" >/dev/null
    case "$API_STATUS" in
      2??) rm -f "$DEFAULTS_CACHE/repo_${repo//\//__}.json" ;;
      *) report "$repo" settings "PATCH failed (HTTP $API_STATUS)" ;;
    esac
  fi

  [ "$(_settings_alerts "$repo")" = on ] || _settings_put "$repo" vulnerability-alerts "repos/$repo/vulnerability-alerts"
  [ "$(_settings_fixes "$repo")" = on ] || _settings_put "$repo" automated-security-fixes "repos/$repo/automated-security-fixes"
  local act want
  act="$(_settings_actions "$repo")"
  want="true $(config .actions.allowed_actions)"
  [ "$act" = "$want" ] || _settings_put "$repo" actions/permissions "repos/$repo/actions/permissions" \
    "$(jq -nc --arg a "$(config .actions.allowed_actions)" '{enabled: true, allowed_actions: $a}')"
  _settings_sponsorships "$repo" "$json" apply
  return 0
}
