#!/usr/bin/env bash
# FUNDING.yml per owner, kept in <owner>/.github. Bash 3.2 compatible.
# Needs lib/common.sh (api, report, info). Only .github/FUNDING.yml is ever read or written.

_funding_template() {
  if [ -f "$DEFAULTS_ROOT/templates/FUNDING.$1.yml" ]; then
    printf '%s\n' "$DEFAULTS_ROOT/templates/FUNDING.$1.yml"
  else
    printf '%s\n' "$DEFAULTS_ROOT/templates/FUNDING.yml"
  fi
}

# _funding_inspect <owner>: sets FUNDING_STATE (norepo|error|nofile|differs|ok), FUNDING_SHA, FUNDING_HTTP.
_funding_inspect() {
  local o="$1" tpl body want have
  FUNDING_SHA=""
  api "repos/$o/.github" </dev/null >/dev/null
  FUNDING_HTTP="$API_STATUS"
  case "$FUNDING_HTTP" in
    404) FUNDING_STATE=norepo; return 0 ;;
    2??) ;;
    *) FUNDING_STATE=error; return 0 ;;
  esac
  # no $(api ...): a subshell would lose API_STATUS
  api "repos/$o/.github/contents/.github/FUNDING.yml" </dev/null >"$DEFAULTS_CACHE/funding_file.json"
  body="$(cat "$DEFAULTS_CACHE/funding_file.json")"
  case "$API_STATUS" in
    404) FUNDING_STATE=nofile; return 0 ;;
    2??) ;;
    *) FUNDING_STATE=error; FUNDING_HTTP="$API_STATUS"; return 0 ;;
  esac
  tpl="$(_funding_template "$o")"
  want="$(base64 <"$tpl" | tr -d '\n')"
  have="$(printf '%s' "$body" | jq -r '.content // "" | gsub("\n";"")')"
  FUNDING_SHA="$(printf '%s' "$body" | jq -r '.sha // empty')"
  if [ "$have" = "$want" ]; then FUNDING_STATE=ok; else FUNDING_STATE=differs; fi
}

funding_check() {
  local o="$1"
  _funding_inspect "$o"
  case "$FUNDING_STATE" in
    norepo) report "$o" funding ".github repo missing" ;;
    error) report "$o" funding "cannot read $o/.github (HTTP $FUNDING_HTTP)" ;;
    nofile) report "$o" funding ".github/FUNDING.yml missing" ;;
    differs) report "$o" funding ".github/FUNDING.yml differs" ;;
  esac
  return 0
}

funding_apply() {
  local o="$1" tpl b64 payload
  _funding_inspect "$o"
  case "$FUNDING_STATE" in
    ok) return 0 ;;
    error)
      report "$o" funding "cannot read $o/.github (HTTP $FUNDING_HTTP)"
      return 0
      ;;
    norepo)
      if ! gh repo create "$o/.github" --public --description "Account defaults" >/dev/null; then
        report "$o" funding "cannot create $o/.github"
        return 0
      fi
      FUNDING_SHA=""
      ;;
  esac
  tpl="$(_funding_template "$o")"
  b64="$(base64 <"$tpl" | tr -d '\n')"
  payload="$(jq -nc --arg c "$b64" --arg s "$FUNDING_SHA" \
    '{message:"chore: apply funding defaults", content:$c} + (if $s != "" then {sha:$s} else {} end)')"
  # here-string, not a pipe: a pipeline subshell would lose API_STATUS
  api -X PUT "repos/$o/.github/contents/.github/FUNDING.yml" --input - <<<"$payload" >/dev/null
  case "$API_STATUS" in
    2??) info "$o" funding "FUNDING.yml written" ;;
    *) report "$o" funding "cannot write $o/.github/FUNDING.yml (HTTP $API_STATUS)" ;;
  esac
  return 0
}
