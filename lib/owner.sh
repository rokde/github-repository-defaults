#!/usr/bin/env bash
# Owner onboarding and the App secret/variable per owner or repo. Bash 3.2 compatible.
# Needs lib/common.sh, lib/app.sh, lib/funding.sh.

SECRET_NAME=DEFAULTS_APP_PRIVATE_KEY
VAR_NAME=DEFAULTS_APP_ID

# owner_type <owner>: Organization or User (cached; empty when unreadable).
owner_type() {
  local f="$DEFAULTS_CACHE/owner_type_$1"
  if [ ! -s "$f" ]; then
    api "users/$1" </dev/null | jq -r '.type // empty' >"$f" 2>/dev/null
  fi
  cat "$f"
}

# _scope_has <scope> <secrets|variables> <name>: sets SCOPE_STATE (present|missing|error).
_scope_has() {
  api "$1/actions/$2/$3" </dev/null >/dev/null
  case "$API_STATUS" in
    2??) SCOPE_STATE=present ;;
    404) SCOPE_STATE=missing ;;
    *) SCOPE_STATE="error (HTTP $API_STATUS)" ;;
  esac
}

# _scope_report <label> <scope>: report missing secret and variable of a scope.
_scope_report() {
  local label="$1" scope="$2"
  _scope_has "$scope" secrets "$SECRET_NAME"
  case "$SCOPE_STATE" in
    present) ;;
    missing) report "$label" secrets "secret $SECRET_NAME missing" ;;
    *) report "$label" secrets "cannot read secret $SECRET_NAME: $SCOPE_STATE" ;;
  esac
  _scope_has "$scope" variables "$VAR_NAME"
  case "$SCOPE_STATE" in
    present) ;;
    missing) report "$label" secrets "variable $VAR_NAME missing" ;;
    *) report "$label" secrets "cannot read variable $VAR_NAME: $SCOPE_STATE" ;;
  esac
}

owner_check() {
  local o="$1" type
  type="$(owner_type "$o")"
  if [ -z "$type" ]; then
    report "$o" app "cannot read owner"
    return 0
  fi
  if [ -z "$(app_installation_id "$o")" ]; then
    report "$o" app "app not installed"
    return 0
  fi
  [ "$type" = Organization ] && _scope_report "$o" "orgs/$o"
  return 0
}

# repo_secrets_check <repo>: user-owned repos only (the caller decides).
repo_secrets_check() {
  _scope_report "$1" "repos/$1"
}

# repo_secrets_apply <repo>: set the secret and variable when missing; read errors are reported.
repo_secrets_apply() {
  local repo="$1"
  _scope_has "repos/$repo" secrets "$SECRET_NAME"
  case "$SCOPE_STATE" in
    present) ;;
    missing)
      if gh secret set "$SECRET_NAME" --repo "$repo" <"$(app_key_file)" >/dev/null; then
        info "$repo" secrets "secret $SECRET_NAME set"
      else
        report "$repo" secrets "cannot set secret $SECRET_NAME"
      fi
      ;;
    *) report "$repo" secrets "cannot read secret $SECRET_NAME: $SCOPE_STATE" ;;
  esac
  _scope_has "repos/$repo" variables "$VAR_NAME"
  case "$SCOPE_STATE" in
    present) ;;
    missing)
      if gh variable set "$VAR_NAME" --repo "$repo" --body "$(config '.app.id')" >/dev/null; then
        info "$repo" secrets "variable $VAR_NAME set"
      else
        report "$repo" secrets "cannot set variable $VAR_NAME"
      fi
      ;;
    *) report "$repo" secrets "cannot read variable $VAR_NAME: $SCOPE_STATE" ;;
  esac
  return 0
}

# owner_add <owner>: exit 3 when the App is not installed yet.
owner_add() {
  local o="${1:-}" slug type id
  if [ -z "$o" ]; then
    printf 'usage: defaults owner add <owner>\n' >&2
    return 2
  fi
  if ! app_ready; then
    printf 'App not created yet: run bin/defaults app create first.\n' >&2
    return 1
  fi
  # shellcheck disable=SC2016
  _app_config_write '.owners = ((.owners + [$o]) | unique)' --arg o "$o"
  slug="$(config '.app.slug')"
  id="$(app_installation_id "$o")"
  if [ -z "$id" ]; then
    printf 'App not installed on %s. Install it: https://github.com/apps/%s/installations/new\n' "$o" "$slug"
    # shellcheck disable=SC2016
    printf 'Then rerun `bin/defaults owner add %s`.\n' "$o"
    return 3
  fi
  type="$(owner_type "$o")"
  if [ "$type" = Organization ]; then
    if ! gh secret set "$SECRET_NAME" --org "$o" --visibility all <"$(app_key_file)" >/dev/null; then
      printf 'Cannot set org secret %s on %s.\n' "$SECRET_NAME" "$o" >&2
      return 1
    fi
    if ! gh variable set "$VAR_NAME" --org "$o" --visibility all --body "$(config '.app.id')" >/dev/null; then
      printf 'Cannot set org variable %s on %s.\n' "$VAR_NAME" "$o" >&2
      return 1
    fi
    printf 'Org secret and variable set on %s.\n' "$o"
  else
    # shellcheck disable=SC2016
    printf '%s is a user account: secrets are set per repo during `bin/defaults apply`.\n' "$o"
  fi
  funding_apply "$o"
  printf 'Next: bin/defaults check | grep "^%s/"\n' "$o"
}
