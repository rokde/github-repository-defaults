#!/usr/bin/env bash
# Pin GitHub Actions `uses:` refs in workflow files to commit SHAs. Bash 3.2 compatible.
# Needs lib/common.sh (api) and $DEFAULTS_CACHE.

# resolve_sha <owner/repo> <ref>: print the 40-char commit SHA, peeling annotated tags.
# Tries tags first, then branches. One cache file per key (subshell-safe).
resolve_sha() {
  local repo="$1" ref="$2" key body type sha kind
  key="$DEFAULTS_CACHE/sha_$(printf '%s@%s' "$repo" "$ref" | LC_ALL=C sed 's/[^A-Za-z0-9._-]/_/g')"
  if [ -s "$key" ]; then cat "$key"; return 0; fi
  for kind in tags heads; do
    body="$(api "repos/$repo/git/ref/$kind/$ref")"
    type="$(printf '%s' "$body" | jq -r '.object.type // empty' 2>/dev/null)"
    sha="$(printf '%s' "$body" | jq -r '.object.sha // empty' 2>/dev/null)"
    [ -n "$sha" ] || continue
    if [ "$type" = tag ]; then
      body="$(api "repos/$repo/git/tags/$sha")"
      sha="$(printf '%s' "$body" | jq -r '.object.sha // empty' 2>/dev/null)"
    fi
    if printf '%s' "$sha" | grep -Eq '^[0-9a-f]{40}$'; then
      printf '%s\n' "$sha" >"$key"
      printf '%s\n' "$sha"
      return 0
    fi
  done
  return 1
}

# _pin_parse <line>: sets P_PREFIX P_QUOTE P_SPEC P_REST when the line is a remote
# `uses:` with an @ref that is not a docker/local ref. Returns 1 otherwise.
_pin_parse() {
  local re='^([[:space:]]*(-[[:space:]]+)?uses:[[:space:]]*)(["'"'"']?)([^"'"'"'[:space:]#]+)(["'"'"']?)(.*)$'
  [[ "$1" =~ $re ]] || return 1
  P_PREFIX="${BASH_REMATCH[1]}"
  P_QUOTE="${BASH_REMATCH[3]}"
  P_SPEC="${BASH_REMATCH[4]}"
  P_REST="${BASH_REMATCH[6]}"
  case "$P_SPEC" in ./* | ../* | docker://*) return 1 ;; esac
  case "$P_SPEC" in *@*) ;; *) return 1 ;; esac
  P_REF="${P_SPEC##*@}"
  P_ACTION="${P_SPEC%@*}"
  printf '%s' "$P_REF" | grep -Eq '^[0-9a-f]{40}$' && return 1
  return 0
}

# unpinned_refs <file>: owner/repo[/path]@ref per line, for refs not pinned to a SHA.
unpinned_refs() {
  local line
  while IFS= read -r line || [ -n "$line" ]; do
    _pin_parse "$line" && printf '%s\n' "$P_SPEC"
  done <"$1"
  return 0
}

# pin_workflow <file>: rewrite in place. Unresolvable refs stay as they are (message on
# stderr, return 1 at the end); the file is only replaced once fully processed.
pin_workflow() {
  local file="$1" tmp line sha comment rc=0
  tmp="$(mktemp "${TMPDIR:-/tmp}/pin.XXXXXX")" || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    if _pin_parse "$line"; then
      if sha="$(resolve_sha "$(printf '%s' "$P_ACTION" | cut -d/ -f1-2)" "$P_REF")"; then
        comment="${P_REST#"${P_REST%%[![:space:]]*}"}"
        if [ "${comment#\#}" != "$comment" ]; then
          comment="${comment#\#}"; comment="${comment#"${comment%%[![:space:]]*}"}"
          comment=" # $P_REF${comment:+ $comment}"
        else
          comment=" # $P_REF"
        fi
        line="$P_PREFIX$P_QUOTE$P_ACTION@$sha$P_QUOTE$comment"
      else
        printf 'cannot resolve %s in %s\n' "$P_SPEC" "$file" >&2
        rc=1
      fi
    fi
    printf '%s\n' "$line" >>"$tmp"
  done <"$file"
  cat "$tmp" >"$file" && rm -f "$tmp"
  return "$rc"
}
