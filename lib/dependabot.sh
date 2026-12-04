#!/usr/bin/env bash
# Render .github/dependabot.yml from a repo tree. Bash 3.2 compatible; needs jq and yq (mikefarah v4).
# Requires lib/common.sh (config).

# _dependabot_dirs <tree-file> <name-regex> [exclude-regex]: directories holding a file whose
# name matches the ERE (and not the exclude ERE), as "/" or "/sub/dir", LC_ALL=C sorted,
# skipping anything under vendor/ or node_modules/.
_dependabot_dirs() {
  # regexes go through ENVIRON: -v would process backslash escapes (gawk warns on "\.")
  DD_RE="$2" DD_EX="${3:-}" awk '
    BEGIN { re = ENVIRON["DD_RE"]; ex = ENVIRON["DD_EX"] }
    {
      n = split($0, p, "/")
      base = p[n]
      if (base !~ re || (ex != "" && base ~ ex)) next
      if (n == 1) { print "/"; next }
      d = substr($0, 1, length($0) - length(base) - 1)
      if (("/" d "/") ~ /\/(vendor|node_modules)\//) next
      print "/" d
    }' "$1" | LC_ALL=C sort -u
}

# _dependabot_lines_json: stdin lines to a JSON array of strings.
_dependabot_lines_json() {
  jq -R . | jq -s .
}

# _dependabot_err <message>: error line on stderr.
_dependabot_err() {
  printf 'dependabot_render: %s\n' "$1" >&2
}

# dependabot_render <tree-file> [existing-dependabot.yml]: print the full YAML.
# On any failure: nothing on stdout, a message on stderr, return 1.
dependabot_render() {
  local tree="$1" existing="${2:-}" tmp rc
  if [ ! -r "$tree" ]; then
    _dependabot_err "cannot read tree file: $tree"
    return 1
  fi
  # an empty existing file counts as absent
  if [ -n "$existing" ] && [ ! -s "$existing" ]; then
    existing=""
  fi
  tmp="$(mktemp "${TMPDIR:-/tmp}/depbot.XXXXXX")" || {
    _dependabot_err "cannot create temp file"
    return 1
  }
  _dependabot_build "$tree" "$existing" "$tmp"
  rc=$?
  if [ "$rc" -eq 0 ]; then
    cat "$tmp"
    rc=$?
  fi
  rm -f "$tmp"
  return "$rc"
}

# _dependabot_build <tree> <existing-or-empty> <out-file>
_dependabot_build() {
  local tree="$1" existing="$2" doc="$3" cfg composer npm bun locks docker ps
  if [ -n "$existing" ] && ! yq '.' "$existing" >/dev/null 2>&1; then
    _dependabot_err "existing file is not valid YAML: $existing"
    return 1
  fi
  cfg="$(config '.dependabot')" && [ -n "$cfg" ] && [ "$cfg" != null ] || {
    _dependabot_err "cannot read .dependabot from defaults.json"
    return 1
  }
  if ! composer="$(_dependabot_dirs "$tree" '^composer\.json$' | _dependabot_lines_json)" ||
    ! npm="$(_dependabot_dirs "$tree" '^package\.json$' | _dependabot_lines_json)" ||
    ! bun="$(_dependabot_dirs "$tree" '^bun\.lockb?$' | _dependabot_lines_json)" ||
    ! locks="$(_dependabot_dirs "$tree" '^(package-lock\.json|npm-shrinkwrap\.json|yarn\.lock|pnpm-lock\.yaml|bun\.lockb?)$' |
      _dependabot_lines_json)" ||
    ! docker="$(_dependabot_dirs "$tree" '^(Dockerfile|.+\.[Dd]ockerfile|Dockerfile\..+)$' '\.(dockerignore|md|txt)$' |
      _dependabot_lines_json)"; then
    _dependabot_err "cannot read tree: $tree"
    return 1
  fi

  printf '%s' "$cfg" | jq --argjson composer "$composer" --argjson npm "$npm" \
    --argjson bun "$bun" --argjson docker "$docker" --argjson locks "$locks" '
    . as $c
    # a package.json without its own lockfile below a directory with package.json and a
    # lockfile is a workspace member: the root entry covers it
    | def under($d): $d != "/" and any($npm[] | select(. as $r | $locks | index($r));
          . == "/" or ($d | startswith(. + "/")));
      def managed: [$npm[] | select(. as $d | ($locks | index($d)) or (under($d) | not))];
      def common: {schedule: {interval: $c.interval}, labels: $c.labels,
                   cooldown: {"default-days": $c.cooldown_default_days}};
    {version: 2, updates: (
      [{"package-ecosystem": "github-actions", directory: "/"} + common
        + {groups: {"github-actions": $c.groups["github-actions"]}}]
      + (if ($composer | length) > 0
         then [{"package-ecosystem": "composer", directories: $composer} + common] else [] end)
      # package.json dirs with a bun lockfile are managed by the bun ecosystem
      + [managed[] | select(. as $d | $bun | index($d) | not)
          | {"package-ecosystem": "npm", directory: .} + common + {groups: {vite: $c.groups.vite}}]
      + [managed[] | select(. as $d | $bun | index($d))
          | {"package-ecosystem": "bun", directory: .} + common + {groups: {vite: $c.groups.vite}}]
      + [$docker[] | {"package-ecosystem": "docker", directory: .} + common]
    )}' | yq -P -o yaml '.' >"$doc" 2>/dev/null
  ps=("${PIPESTATUS[@]}")
  if [ "${ps[1]}" -ne 0 ] || [ "${ps[2]}" -ne 0 ] || [ ! -s "$doc" ]; then
    _dependabot_err "cannot generate config"
    return 1
  fi

  if [ -n "$existing" ]; then
    _dependabot_preserve "$doc" "$existing" "$cfg" || {
      _dependabot_err "cannot merge existing config: $existing"
      return 1
    }
  fi
}

# _dependabot_preserve <generated> <existing> <cfg-json>: copy preserved keys from the
# matching existing entry (same ecosystem and directory(ies), else first of the ecosystem),
# append entries of ecosystems we do not generate, keep top-level registries.
_dependabot_preserve() {
  local doc="$1" existing="$2" cfg="$3" n i eco key match keys dir
  keys="$(printf '%s' "$cfg" | jq -r '.preserve_keys[]')" || return 1
  n="$(yq '.updates | length' "$doc")" || return 1
  i=0
  while [ "$i" -lt "$n" ]; do
    eco="$(yq ".updates[$i].package-ecosystem" "$doc")" || return 1
    dir="$(yq ".updates[$i] | (.directory // (.directories | join(\",\")))" "$doc")" || return 1
    match="$(yq -o json '.updates // []' "$existing" | jq -r --arg E "$eco" --arg D "$dir" '
        to_entries | map(select(.value["package-ecosystem"] == $E)) as $same
        | ($same | map(select((.value.directory // (.value.directories // [] | join(","))) == $D))
           | first // null) as $exact
        | ($exact // ($same | first // null)) | if . == null then "" else .key end')" || return 1
    if [ -n "$match" ]; then
      while IFS= read -r key; do
        [ -n "$key" ] || continue
        if [ "$(K="$key" yq ".updates[$match] | has(strenv(K))" "$existing")" = true ]; then
          K="$key" F="$existing" yq -i \
            ".updates[$i][strenv(K)] = load(strenv(F)).updates[$match][strenv(K)]" "$doc" || return 1
        fi
      done <<EOK
$keys
EOK
    fi
    i=$((i + 1))
  done
  # entries of ecosystems we do not generate, verbatim
  n="$(yq '.updates // [] | length' "$existing")" || return 1
  i=0
  while [ "$i" -lt "$n" ]; do
    if [ "$(yq ".updates[$i].package-ecosystem | test(\"^(github-actions|composer|npm|bun|docker)\$\")" "$existing")" = false ]; then
      F="$existing" yq -i ".updates += [load(strenv(F)).updates[$i]]" "$doc" || return 1
    fi
    i=$((i + 1))
  done
  if [ "$(yq 'has("registries")' "$existing")" = true ]; then
    F="$existing" yq -i '.registries = load(strenv(F)).registries' "$doc" || return 1
  fi
}
