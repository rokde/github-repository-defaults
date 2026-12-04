#!/usr/bin/env bash
# Ruleset `protected-main`. Bash 3.2 compatible.
# Needs lib/common.sh and lib/repos.sh.

# ruleset_desired_json <with_check:0|1>: the ruleset body to send. With 1 it adds the
# required_status_checks rule. bypass_actors[].actor_id is pinned in defaults.json
# (.ruleset.bypass.actor_id): 5 = RepositoryRole Admin.
ruleset_desired_json() {
  jq -nc --argjson cfg "$(config .ruleset)" --argjson check "${1:-0}" '
    {name: $cfg.name,
     target: "branch",
     enforcement: $cfg.enforcement,
     conditions: {ref_name: {include: [$cfg.target], exclude: []}},
     bypass_actors: [{actor_id: $cfg.bypass.actor_id, actor_type: $cfg.bypass.actor_type,
                      bypass_mode: $cfg.bypass.bypass_mode}],
     rules: ([{type: "deletion"}, {type: "non_fast_forward"}, {type: "required_linear_history"},
              {type: "pull_request",
               parameters: {required_approving_review_count: $cfg.required_approvals,
                            dismiss_stale_reviews_on_push: false,
                            require_code_owner_review: false,
                            require_last_push_approval: false,
                            required_review_thread_resolution: false}}]
             + (if $check == 1 then
                  [{type: "required_status_checks",
                    parameters: {strict_required_status_checks_policy: false,
                                 required_status_checks: [{context: $cfg.required_status_check_context}]}}]
                else [] end))}'
}

# Normalises a ruleset (desired or as the server returns it) to the fields we manage,
# so server-added fields (id, node_id, integration_id, allowed_merge_methods, ...) are ignored.
_RULESET_NORM='{
  target, enforcement,
  include: ((.conditions.ref_name.include // []) | sort),
  exclude: ((.conditions.ref_name.exclude // []) | sort),
  bypass: ([(.bypass_actors // [])[] | {actor_id, actor_type, bypass_mode}] | sort_by(.actor_type, .actor_id)),
  rules: ([(.rules // [])[] | {type} + (
      if .type == "pull_request" then
        {parameters: {required_approving_review_count: (.parameters.required_approving_review_count // 0),
                      dismiss_stale_reviews_on_push: (.parameters.dismiss_stale_reviews_on_push // false),
                      require_code_owner_review: (.parameters.require_code_owner_review // false),
                      require_last_push_approval: (.parameters.require_last_push_approval // false),
                      required_review_thread_resolution: (.parameters.required_review_thread_resolution // false)}}
      elif .type == "required_status_checks" then
        {parameters: {strict: (.parameters.strict_required_status_checks_policy // false),
                      contexts: ([(.parameters.required_status_checks // [])[].context] | sort)}}
      else {} end)] | sort_by(.type))
}'

# _ruleset_same <desired-json> <actual-json>: true when they match after normalising.
_ruleset_same() {
  local a b
  a="$(printf '%s' "$1" | jq -cS "$_RULESET_NORM")" || return 1
  b="$(printf '%s' "$2" | jq -cS "$_RULESET_NORM")" || return 1
  [ -n "$a" ] && [ "$a" = "$b" ]
}

# _ruleset_with_check <args...>: echoes 1 when --with-required-check is among them.
_ruleset_with_check() {
  local a
  for a in "$@"; do
    [ "$a" = --with-required-check ] && { echo 1; return 0; }
  done
  echo 0
}

# _ruleset_state <repo> <with_check>: shared by check and apply. Sets, for the caller:
#   RS_ID (id of protected-main or empty), RS_SAME (1 when it matches), RS_FOREIGN (names,
#   newline separated). Returns 1 (after reporting) when rulesets cannot be listed.
_ruleset_state() {
  local repo="$1" list detail name
  RS_ID=""; RS_SAME=0; RS_FOREIGN=""
  name="$(config .ruleset.name)"
  api "repos/$repo/rulesets?includes_parents=false" </dev/null >"$DEFAULTS_CACHE/rulesets.json"
  list="$(cat "$DEFAULTS_CACHE/rulesets.json")"
  if [ "$API_STATUS" != 200 ] || ! printf '%s' "$list" | jq -e 'type == "array"' >/dev/null 2>&1; then
    report "$repo" ruleset "cannot list rulesets (HTTP $API_STATUS)"
    return 1
  fi
  RS_ID="$(printf '%s' "$list" | jq -r --arg n "$name" '[.[] | select(.name == $n) | .id][0] // empty')"
  RS_FOREIGN="$(printf '%s' "$list" | jq -r --arg n "$name" '.[] | select(.name != $n) | .name')"
  if [ -n "$RS_ID" ]; then
    api "repos/$repo/rulesets/$RS_ID" </dev/null >"$DEFAULTS_CACHE/ruleset_detail.json"
    detail="$(cat "$DEFAULTS_CACHE/ruleset_detail.json")"
    if [ "$API_STATUS" = 200 ] && _ruleset_same "$(ruleset_desired_json "$2")" "$detail"; then
      RS_SAME=1
    fi
  fi
  return 0
}

# _ruleset_report_foreign: report every ruleset in RS_FOREIGN (never deleted by us).
_ruleset_report_foreign() {
  local n
  while IFS= read -r n; do
    [ -n "$n" ] && report "$1" ruleset "ruleset $n exists, delete manually"
  done <<<"$RS_FOREIGN"
  return 0
}

# _ruleset_classic <repo> <repo-json>: echoes the classic protection JSON of the default
# branch, or nothing (none, or an empty repo without a default branch).
_ruleset_classic() {
  local branch
  branch="$(printf '%s' "$2" | jq -r '.default_branch // empty')"
  [ -n "$branch" ] || return 0
  # no $(api ...): a subshell would lose API_STATUS
  api "repos/$1/branches/$branch/protection" </dev/null >"$DEFAULTS_CACHE/classic.json"
  [ "$API_STATUS" = 200 ] && cat "$DEFAULTS_CACHE/classic.json"
  return 0
}

ruleset_check() {
  local repo="$1" json with
  shift
  with="$(_ruleset_with_check "$@")"
  json="$(repo_json "$repo")"
  [ -n "$json" ] || { report "$repo" ruleset "cannot read repository"; return 0; }
  if is_free_private "$json"; then
    info "$repo" ruleset "skipped (free)"
    return 0
  fi
  _ruleset_state "$repo" "$with" || return 0
  if [ -z "$RS_ID" ]; then
    report "$repo" ruleset "$(config .ruleset.name): missing"
  elif [ "$RS_SAME" != 1 ]; then
    report "$repo" ruleset "$(config .ruleset.name): differs"
  fi
  _ruleset_report_foreign "$repo"
  if [ -n "$(_ruleset_classic "$repo" "$json")" ]; then
    report "$repo" ruleset "classic branch protection on $(printf '%s' "$json" | jq -r .default_branch), replaced by the ruleset on apply"
  fi
  return 0
}

ruleset_apply() {
  local repo="$1" json with body ok=0 classic branch
  shift
  with="$(_ruleset_with_check "$@")"
  json="$(repo_json "$repo")"
  [ -n "$json" ] || { report "$repo" ruleset "cannot read repository"; return 0; }
  if is_free_private "$json"; then
    info "$repo" ruleset "skipped (free)"
    return 0
  fi
  _ruleset_state "$repo" "$with" || return 0
  body="$(ruleset_desired_json "$with")"
  if [ -z "$RS_ID" ]; then
    api -X POST "repos/$repo/rulesets" --input - <<<"$body" >/dev/null
    case "$API_STATUS" in
      2??) ok=1 ;;
      *) report "$repo" ruleset "$(config .ruleset.name): POST failed (HTTP $API_STATUS)" ;;
    esac
  elif [ "$RS_SAME" != 1 ]; then
    api -X PUT "repos/$repo/rulesets/$RS_ID" --input - <<<"$body" >/dev/null
    case "$API_STATUS" in
      2??) ok=1 ;;
      *) report "$repo" ruleset "$(config .ruleset.name): PUT failed (HTTP $API_STATUS)" ;;
    esac
  else
    ok=1
  fi
  _ruleset_report_foreign "$repo"

  # Classic protection goes only once protected-main exists (created, updated or already fine).
  [ "$ok" = 1 ] || return 0
  classic="$(_ruleset_classic "$repo" "$json")"
  [ -n "$classic" ] || return 0
  branch="$(printf '%s' "$json" | jq -r .default_branch)"
  api -X DELETE "repos/$repo/branches/$branch/protection" </dev/null >/dev/null
  case "$API_STATUS" in
    2??) printf 'removed classic branch protection of %s on %s: %s\n' "$repo" "$branch" "$classic" >&2 ;;
    *) report "$repo" ruleset "removing classic branch protection failed (HTTP $API_STATUS)" ;;
  esac
  return 0
}
