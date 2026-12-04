#!/usr/bin/env bash
# Render .github/dependabot.yml from a repo tree. Bash 3.2 compatible; needs jq and yq (mikefarah v4).
# Requires lib/common.sh (config).

# _dependabot_dirs <tree-file> <file-name>: directories holding <file-name>, as "/" or
# "/sub/dir", LC_ALL=C sorted, skipping anything under vendor/ or node_modules/.
_dependabot_dirs() {
  awk -v name="$2" '
    $0 == name { print "/"; next }
    {
      n = length(name) + 1
      if (length($0) > n && substr($0, length($0) - n + 1) == "/" name) {
        d = substr($0, 1, length($0) - n)
        if (("/" d "/") ~ /\/(vendor|node_modules)\//) next
        print "/" d
      }
    }' "$1" | LC_ALL=C sort -u
}

# _dependabot_lines_json: stdin lines to a JSON array of strings.
_dependabot_lines_json() {
  jq -R . | jq -s .
}

# dependabot_render <tree-file> [existing-dependabot.yml]: print the full YAML.
dependabot_render() {
  local tree="$1" existing="${2:-}" work doc composer npm docker
  work="$(mktemp -d "${TMPDIR:-/tmp}/depbot.XXXXXX")"
  composer="$(_dependabot_dirs "$tree" composer.json | _dependabot_lines_json)"
  npm="$(_dependabot_dirs "$tree" package.json | _dependabot_lines_json)"
  docker="$(_dependabot_dirs "$tree" Dockerfile | _dependabot_lines_json)"

  doc="$work/out.yml"
  config '.dependabot' | jq --argjson composer "$composer" --argjson npm "$npm" \
    --argjson docker "$docker" '
    . as $c
    | def common: {schedule: {interval: $c.interval}, labels: $c.labels,
                   cooldown: {"default-days": $c.cooldown_default_days}};
    {version: 2, updates: (
      [{"package-ecosystem": "github-actions", directory: "/"} + common
        + {groups: {"github-actions": $c.groups["github-actions"]}}]
      + (if ($composer | length) > 0
         then [{"package-ecosystem": "composer", directories: $composer} + common] else [] end)
      + [$npm[] | {"package-ecosystem": "npm", directory: .} + common
          + {groups: {vite: $c.groups.vite}}]
      + [$docker[] | {"package-ecosystem": "docker", directory: .} + common]
    )}' | yq -P -o yaml '.' >"$doc"

  if [ -n "$existing" ] && [ -s "$existing" ]; then
    _dependabot_preserve "$doc" "$existing"
  fi
  cat "$doc"
  rm -rf "$work"
}

# _dependabot_preserve <generated> <existing>: copy preserved keys from the matching
# existing entry (same ecosystem and directory, else first of the ecosystem), append
# entries of ecosystems we do not generate, keep top-level registries.
_dependabot_preserve() {
  local doc="$1" existing="$2" n i eco dir key match keys generated
  generated='["github-actions","composer","npm","docker"]'
  keys="$(config '.dependabot.preserve_keys[]')"
  n="$(yq '.updates | length' "$doc")"
  i=0
  while [ "$i" -lt "$n" ]; do
    eco="$(yq ".updates[$i].package-ecosystem" "$doc")"
    # existing entry index: same ecosystem and same directory(ies), else first of the ecosystem
    dir="$(yq ".updates[$i] | (.directory // (.directories | join(\",\")))" "$doc")"
    match="$(yq -o json '.updates // []' "$existing" | jq -r --arg E "$eco" --arg D "$dir" '
        to_entries | map(select(.value["package-ecosystem"] == $E)) as $same
        | ($same | map(select((.value.directory // (.value.directories // [] | join(","))) == $D))
           | first // null) as $exact
        | ($exact // ($same | first // null)) | if . == null then "" else .key end')"
    if [ -n "$match" ]; then
      while IFS= read -r key; do
        [ -n "$key" ] || continue
        if [ "$(yq ".updates[$match] | has(\"$key\")" "$existing")" = true ]; then
          yq -i ".updates[$i].\"$key\" = load(\"$existing\").updates[$match].\"$key\"" "$doc"
        fi
      done <<EOK
$keys
EOK
    fi
    i=$((i + 1))
  done
  # entries of ecosystems we do not generate, verbatim
  n="$(yq ".updates // [] | length" "$existing")"
  i=0
  while [ "$i" -lt "$n" ]; do
    if [ "$(yq ".updates[$i].package-ecosystem as \$e | $generated | contains([\$e])" "$existing")" = false ]; then
      yq -i ".updates += [load(\"$existing\").updates[$i]]" "$doc"
    fi
    i=$((i + 1))
  done
  if [ "$(yq 'has("registries")' "$existing")" = true ]; then
    yq -i ".registries = load(\"$existing\").registries" "$doc"
  fi
}
