#!/usr/bin/env bash
# GitHub App: manifest flow, key file, JWT. Bash 3.2 compatible.
# Needs lib/common.sh (api, config). Never prints the key or the JWT.

app_key_file() {
  printf '%s\n' "${DEFAULTS_APP_KEY_FILE:-$HOME/.config/github-repository-defaults/app.pem}"
}

# app_ready: true when the App id is set and the key file exists.
app_ready() {
  local id
  id="$(config '.app.id // empty')"
  [ -n "$id" ] && [ -f "$(app_key_file)" ]
}

# _app_repo_url: https URL of this repo's origin, with a built-in fallback.
_app_repo_url() {
  local url
  url="$(git -C "$DEFAULTS_ROOT" remote get-url origin 2>/dev/null)" || url=""
  url="${url%.git}"
  case "$url" in
    git@github.com:*) url="https://github.com/${url#git@github.com:}" ;;
    https://github.com/*) ;;
    *) url="https://github.com/rokde/github-repository-defaults" ;;
  esac
  printf '%s\n' "$url"
}

app_manifest_json() {
  local url owner
  url="$(_app_repo_url)"
  owner="${url#https://github.com/}"
  owner="${owner%%/*}"
  jq --arg n "repository-defaults-$owner" --arg u "$url" \
    '.name = $n | .url = $u | .redirect_url = $u' "$DEFAULTS_ROOT/templates/app-manifest.json"
}

# shellcheck disable=SC2016  # jq filters use $vars
_app_config_write() { # <jq filter> [jq args...]
  local filter="$1" cfg tmp
  shift
  cfg="${DEFAULTS_CONFIG:-$DEFAULTS_ROOT/defaults.json}"
  tmp="$cfg.tmp.$$"
  jq "$@" "$filter" "$cfg" >"$tmp" && mv "$tmp" "$cfg"
}

# _app_open <html-file>: open it, or print the path.
_app_open() {
  local opener="${DEFAULTS_OPEN:-}"
  if [ -z "$opener" ] && command -v open >/dev/null 2>&1; then opener=open; fi
  if [ -n "$opener" ]; then
    "$opener" "$1" >/dev/null 2>&1 || true
  fi
  printf 'Open this page in your browser if it did not open: %s\n' "$1" >&2
}

app_create() {
  local force=0 key html input code resp id slug pem
  [ "${1:-}" = "--force" ] && force=1
  key="$(app_key_file)"
  if [ "$force" = 0 ] && { [ -n "$(config '.app.id // empty')" ] || [ -e "$key" ]; }; then
    printf 'App already set up (id or key file present). Use --force to create a new one.\n' >&2
    return 1
  fi
  html="$(mktemp "${TMPDIR:-/tmp}/defaults-app.XXXXXX")" || return 1
  mv "$html" "$html.html"
  html="$html.html"
  {
    printf '<!doctype html><html><body><form id="f" method="post" action="https://github.com/settings/apps/new">\n'
    printf '<input type="hidden" name="manifest" value="%s">\n' "$(app_manifest_json | jq -c . | jq -Rr @html)"
    printf '<noscript><button type="submit">Create GitHub App</button></noscript></form>\n'
    printf '<script>document.getElementById("f").submit();</script></body></html>\n'
  } >"$html"
  _app_open "$html"
  printf 'Paste the code= value or the whole URL from the address bar: ' >&2
  IFS= read -r input || input=""
  rm -f "$html"
  case "$input" in
    *code=*) code="${input#*code=}" ;;
    *) code="$input" ;;
  esac
  code="${code%%#*}"
  code="${code%%&*}"
  code="$(printf '%s' "$code" | tr -d '[:space:]')"
  case "$code" in
    "")
      printf 'No code given.\n' >&2
      return 1
      ;;
    *[!A-Za-z0-9_-]*)
      printf 'Invalid code: only letters, digits, - and _ are allowed.\n' >&2
      return 1
      ;;
  esac
  # no $(api ...): a subshell would lose API_STATUS
  api -X POST "app-manifests/$code/conversions" </dev/null >"$DEFAULTS_CACHE/app_resp.json"
  resp="$(cat "$DEFAULTS_CACHE/app_resp.json")"
  rm -f "$DEFAULTS_CACHE/app_resp.json"
  case "$API_STATUS" in
    2??) ;;
    *)
      printf 'Manifest conversion failed (HTTP %s).\n' "$API_STATUS" >&2
      return 1
      ;;
  esac
  id="$(printf '%s' "$resp" | jq -r '.id // empty')"
  slug="$(printf '%s' "$resp" | jq -r '.slug // empty')"
  pem="$(printf '%s' "$resp" | jq -r '.pem // empty')"
  if [ -z "$id" ] || [ -z "$slug" ] || [ -z "$pem" ]; then
    printf 'Unexpected response: id, slug or pem missing.\n' >&2
    return 1
  fi
  local keydir tmpkey
  keydir="$(dirname "$key")"
  (umask 077 && mkdir -p "$keydir") && chmod 700 "$keydir" || return 1
  tmpkey="$(umask 077 && mktemp "$keydir/.app.pem.XXXXXX")" || return 1
  if ! printf '%s\n' "$pem" >"$tmpkey" || ! chmod 600 "$tmpkey"; then
    rm -f "$tmpkey"
    return 1
  fi
  # shellcheck disable=SC2016
  if ! _app_config_write '.app = {id: $id, slug: $slug}' --argjson id "$id" --arg slug "$slug"; then
    rm -f "$tmpkey"
    printf 'Cannot write defaults.json; key not stored.\n' >&2
    return 1
  fi
  mv -f "$tmpkey" "$key" || return 1
  printf 'App %s created. Key stored in %s\n' "$slug" "$key"
  printf 'Install it: https://github.com/apps/%s/installations/new\n' "$slug"
  printf 'Next: bin/defaults owner add <owner>\n'
}

_b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }

# app_jwt: RS256 JWT, iat -60 s, exp +9 min. DEFAULTS_NOW overrides the clock (tests).
app_jwt() {
  local id now head payload sig
  id="$(config '.app.id // empty')"
  now="${DEFAULTS_NOW:-$(date +%s)}"
  head="$(printf '%s' '{"alg":"RS256","typ":"JWT"}' | _b64url)"
  payload="$(jq -nc --argjson id "$id" --argjson n "$now" '{iat:($n-60), exp:($n+540), iss:$id}' | tr -d '\n' | _b64url)"
  sig="$(printf '%s' "$head.$payload" | openssl dgst -sha256 -sign "$(app_key_file)" | _b64url)"
  printf '%s.%s.%s\n' "$head" "$payload" "$sig"
}

# app_installation_id <owner>: the installation id, or nothing.
app_installation_id() {
  local o="$1" type base jwt body
  type="$(owner_type "$o")"
  case "$type" in
    Organization) base="orgs/$o" ;;
    "") return 0 ;;
    *) base="users/$o" ;;
  esac
  jwt="$(app_jwt)"
  api "$base/installation" -H "Authorization: Bearer $jwt" </dev/null >"$DEFAULTS_CACHE/app_inst.json"
  body="$(cat "$DEFAULTS_CACHE/app_inst.json")"
  case "$API_STATUS" in
    2??) printf '%s' "$body" | jq -r '.id // empty' ;;
  esac
  return 0
}
