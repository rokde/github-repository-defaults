#!/usr/bin/env bash
# Keep README badges and links in step with renamed workflow files. Bash 3.2 compatible;
# POSIX sed -E only (same on BSD and GNU).

# _badges_readmes <workdir>: print README* files at the repo root and in .github.
_badges_readmes() {
  local f base
  for f in "$1"/* "$1"/.github/*; do
    [ -f "$f" ] || continue
    base="${f##*/}"
    case "$base" in
      [Rr][Ee][Aa][Dd][Mm][Ee]*) printf '%s\n' "$f" ;;
    esac
  done
}

# _badges_re <file>: ERE with \1 = workflow-path prefix, \2 = the char after the name.
_badges_re() {
  local name
  name="$(printf '%s' "$1" | sed 's/[][\.*^$+?(){}|/]/\\&/g')"
  printf '(/actions/workflows/|/actions/workflow/status/[^/]+/[^/]+/|\\.github/workflows/)%s([]/?#)" [:space:]]|$)' "$name"
}

# readme_rename_workflow <workdir> <old-file> <new-file>: rewrite workflow-path references
# of <old-file> in the README files. Nothing else is touched.
readme_rename_workflow() {
  local dir="$1" new="$3" re tmp f
  re="$(_badges_re "$2")"
  new="$(printf '%s' "$new" | sed 's/[\&~]/\\&/g')"
  _badges_readmes "$dir" | while IFS= read -r f; do
    tmp="$(mktemp "${TMPDIR:-/tmp}/badges.XXXXXX")" || continue
    if sed -E "s~$re~\\1$new\\2~g" "$f" >"$tmp" && ! cmp -s "$f" "$tmp"; then
      cat "$tmp" >"$f"
    fi
    rm -f "$tmp"
  done
  return 0
}

# readme_references_workflow <workdir> <file>: succeeds when a README references <file>
# by a workflow path.
readme_references_workflow() {
  local re f
  re="$(_badges_re "$2")"
  while IFS= read -r f; do
    [ -n "$f" ] && grep -Eq -- "$re" "$f" && return 0
  done <<EOF2
$(_badges_readmes "$1")
EOF2
  return 1
}
