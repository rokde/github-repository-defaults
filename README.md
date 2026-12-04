# github-repository-defaults

Bash CLI `bin/defaults` that checks (`check`) or applies (`apply`) one GitHub repository standard across many repos via `gh`.

Work in progress. Run the tests with `make test` (needs `bats-core`, `jq`, `yq`, `shellcheck`).

Not managed: GitHub's "auto-close issues" setting. `repos/{r}` exposes no field for it, so there is nothing to check or apply.
