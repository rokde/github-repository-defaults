# GitHub Repository Defaults Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build `bin/defaults check|apply [owner/repo …]`, plus `app create` and `owner add <owner>` for guided App setup and onboarding of new accounts. It reports and fixes deviations from one repository standard across all active repos of rokde and five orgs, and ships the reusable workflows that standard relies on.

**Architecture:**
- Bash entry point that sources one focused library file per area of the standard.
- Each area exposes a `<area>_check <repo>` function, which prints deviations, and a `<area>_apply <repo>` function, which fixes API settings directly or stages file changes.
- Staged file changes for one repo are bundled into a single PR by `lib/pr.sh`.
- Settings that depend on merged files are gated: they are set only once main is compliant.
- Reusable workflows live in this repo's `.github/workflows/`; repos call them through thin caller templates pinned by SHA.

**Tech Stack:**
- Bash 3.2+ (macOS default)
- `gh` ≥ 2.100, `jq` ≥ 1.7, `yq` (mikefarah) ≥ 4
- `bats-core` for tests, with a PATH-shimmed fake `gh`
- `shellcheck`

**Spec:** `docs/superpowers/specs/2026-12-04-github-repository-defaults-design.md`

## Global Constraints

- Owners: `rokde` (user), `donePM`, `clonio-dev`, `php-script`, `notizbereich`, `robert-kummer` (orgs, Free plan).
- Exclusions, touched by nothing (including `check`): `rokde/coffeechain`.
- Settings only, no files: `rokde/beacon-core`, `rokde/beacon-dashboard`, `rokde/beacon-recorder`.
- Repos to skip: archived (check `gh api repos/{r} --jq .archived`, never a list cache), forks, templates, mirrors.
- Free private repos: skip rulesets and secret scanning / push protection. Report `skipped (free)`, never an error.
- Merge settings:
  - `allow_squash_merge=true`, `allow_merge_commit=false`, `allow_rebase_merge=false`
  - `squash_merge_commit_title=PR_TITLE`, `squash_merge_commit_message=PR_BODY`
  - `allow_auto_merge=true`, `delete_branch_on_merge=true`, `allow_update_branch=true`
- Actions: `allowed_actions=all`, `sha_pinning_required=true` (gated, see Task 9).
- Ruleset:
  - name `protected-main`, target `~DEFAULT_BRANCH`, enforcement `active`
  - rules: `deletion`, `non_fast_forward`, `required_linear_history`, `pull_request` (0 approvals), `required_status_checks` with context `tests-passed` (gated, only with `ci.yml`)
  - bypass: RepositoryRole Admin, `always`
- Workflow file names: `ci.yml` (job `tests-passed`), `dependabot-auto-merge.yml`, `changelog.yml`.
- Dependabot:
  - `schedule.interval: weekly`, `labels: [dependencies]`, `cooldown.default-days: 5`
  - group `github-actions` with `patterns: ['*']`
  - npm group `vite`: `vite`, `@vitejs/*`, `laravel-vite-plugin`, `@tailwindcss/vite`, `vitest`
- Keys of an existing `dependabot.yml` entry to preserve per ecosystem: `ignore`, `registries`, `versioning-strategy`, `target-branch`, `allow`.
- Defaults PR: branch `chore/repository-defaults`, title `chore: apply repository defaults`. Update an existing open PR, never open a second one.
- FUNDING:
  - base content `custom: "https://www.paypal.me/rok"` and `buy_me_a_coffee: robertkummer`
  - clonio-dev adds `github: clonio-dev`
- Pin every action by full SHA with a `# vX.Y.Z` comment. Current versions:
  - `actions/create-github-app-token` v3.4.0
  - `dependabot/fetch-metadata` v3.1.0
  - `stefanzweifel/changelog-updater-action` v1.13.3
- `check` output line format: `<owner/repo>\t<area>\t<message>`. Exit code is 1 when any deviation is found, 0 otherwise.
- Never store a private key in the repo. Key file: `$DEFAULTS_APP_KEY_FILE`, default `~/.config/github-repository-defaults/app.pem` (mode 600). App ID and slug live in `defaults.json` under `app` (not secret).
- Secret / variable names in GitHub: secret `DEFAULTS_APP_PRIVATE_KEY`, variable `DEFAULTS_APP_ID`.

## Review Focus

1. **A repo whose default branch is not `main`, or that is empty** (the beacon split repos have no branch):
   - Everything targets the default branch from the API.
   - An empty repo gets its settings and is reported `empty: files skipped`. Its file and ruleset steps never crash. Covered by a test in Task 3 and Task 9.
2. **`apply` run twice:** The second run changes nothing and opens no second PR. Covered by an idempotency test in Task 9.
3. **The API returns 403 or 404 for a single repo** (permissions, Free limits): It is reported for that repo, and the run continues with the next repo. Covered in Task 11.
4. **An existing open defaults PR that Robert edited by hand:** `apply` force-updates the branch only when the PR has no commits by anyone other than the script, and otherwise reports `pr edited, not touched`. Covered in Task 9.
5. **Workflow files with `uses:` refs that are local (`./…`), docker (`docker://…`), or already a SHA:** SHA pinning leaves them untouched. Covered in Task 6.

---

### Task 1: Scaffold, config, test harness

**Files:**
- Create: `bin/defaults`, `lib/common.sh`, `defaults.json`, `tests/test_helper.bash`, `tests/fake-gh/gh`, `tests/common.bats`, `Makefile`, `README.md` (stub)

**Interfaces:**
- Produces:
  - `config <jq-filter>`: prints a value from `defaults.json`
  - `report <repo> <area> <message>`: prints a tab-separated line and sets the global `DEVIATIONS=1`
  - `info <repo> <area> <message>`: same line format, no deviation
  - `api <args…>`: a wrapper around `gh api` that returns the body on stdout and the HTTP status in the global `API_STATUS`, and never exits on 4xx
  - `is_free_private <repo-json>`: true when `.private` is set and the owner is on the Free plan (all owners are)
- Fake gh: `tests/fake-gh/gh`
  - Answers from fixture files under `tests/fixtures/<sanitized-args>.json`, with status taken from `<same>.status` (default 200).
  - Appends every call to `$FAKE_GH_LOG`, so tests can assert on calls that write.

- [ ] **Step 1:** Install the tools with `brew install bats-core yq`. Then run `bats --version && yq --version`. Expected: both print versions.
- [ ] **Step 2: Write the failing test** `tests/common.bats`:
  - `config '.owners | length'` → `6`
  - `config '.exclude[0]'` → `rokde/coffeechain`
  - `report o/r merge "x"` prints `o/r\tmerge\tx` and sets `DEVIATIONS` to `1`
  - `api repos/o/missing`, with a fixture status of 404, sets `API_STATUS=404` and returns 0
- [ ] **Step 3:** Run `bats tests/common.bats`. Expected: FAIL (lib missing).
- [ ] **Step 4: Implement** `lib/common.sh` and `defaults.json`.
  - `defaults.json` keys: `owners`, `exclude`, `settings_only`, `merge`, `actions`, `ruleset`, `dependabot`, `funding`. Values are copied from Global Constraints.
  - `bin/defaults` sources `lib/*.sh` and dispatches `check|apply` (bodies in Task 11). An unknown command prints usage and exits 2.
- [ ] **Step 5:** Run `bats tests/ && shellcheck bin/defaults lib/*.sh`. Expected: PASS, no warnings.
- [ ] **Step 6:** Commit with `chore: scaffold defaults tool and test harness`.

### Task 2: Repos in scope

**Files:**
- Create: `lib/repos.sh`, `tests/repos.bats`, fixtures

**Interfaces:**
- Produces:
  - `repos_in_scope`: prints one `owner/repo` per line
  - `repo_json <repo>`: prints the cached `gh api repos/{r}` JSON
  - `is_settings_only <repo>`: true for the repos on the settings-only list

- [ ] **Step 1: Write the failing tests:**
  - archived repo omitted
  - fork, template and mirror omitted
  - `rokde/coffeechain` omitted
  - private repo included
  - rokde is listed via `/user/repos?affiliation=owner`, orgs via `/orgs/{o}/repos`
  - a repo listed as non-archived but showing `archived: true` in `repos/{r}` is omitted
- [ ] **Step 2:** Run `bats tests/repos.bats`. Expected: FAIL.
- [ ] **Step 3: Implement.** Use `--paginate`. Cache each `repo_json` in `$DEFAULTS_CACHE` (a temp dir per run).
- [ ] **Step 4:** Run `bats tests/`. Expected: PASS.
- [ ] **Step 5:** Commit with `feat: list repositories in scope`.

### Task 3: Repo settings (merge, features, security, actions)

**Files:**
- Create: `lib/settings.sh`, `tests/settings.bats`

**Interfaces:**
- Consumes: `repo_json`, `report`, `info`, `api`, `is_free_private`
- Produces:
  - `settings_check <repo>` / `settings_apply <repo>`
  - `has_wiki_content <repo>`: true if `git ls-remote https://github.com/<repo>.wiki.git` returns a ref
  - `has_projects <repo>`: true if GraphQL `repository.projectsV2.totalCount > 0`

Scope:
- Merge keys from `config .merge`.
- `has_wiki=false` unless `has_wiki_content`, and `has_projects=false` unless `has_projects`. When the feature stays on because of content, report it as `info … "on, has content"`.
- `PUT repos/{r}/vulnerability-alerts` and `PUT repos/{r}/automated-security-fixes`.
- `security_and_analysis` secret scanning and push protection: public repos only. On a free private repo: `info … skipped (free)`.
- `PUT repos/{r}/actions/permissions` with `{enabled:true, allowed_actions:"all"}`. `sha_pinning_required` is **not** set here (Task 9).
- Auto-close issues: check whether `repos/{r}` exposes a field for it. If yes, add it to `config .merge`. If no, add one line to the README and do nothing else.

- [ ] **Step 1: Write the failing tests:**
  - deviating merge flags produce one report line per key
  - compliant repo → no output
  - `settings_apply` sends a single `PATCH repos/{r}` with exactly the differing keys (asserted from `$FAKE_GH_LOG`)
  - wiki with content stays on, with an info line
  - private repo: no `security_and_analysis` in the PATCH
  - empty repo (no default branch): settings still applied
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4:** Run `bats tests/`. Expected: PASS.
- [ ] **Step 5:** Commit with `feat: check and apply repository settings`.

### Task 4: Ruleset `protected-main`

**Files:**
- Create: `lib/ruleset.sh`, `tests/ruleset.bats`

**Interfaces:**
- Produces:
  - `ruleset_check <repo>`
  - `ruleset_apply <repo> [--with-required-check]`
  - `ruleset_desired_json <with_check:0|1>`: prints the ruleset body

Behaviour:
- Free private repo: `info skipped (free)`.
- Missing `protected-main`: create it.
- Differing rules: `PUT` it.
- Other rulesets: report `ruleset <name> exists, delete manually`. Never delete them.
- Classic protection on the default branch: report it. On apply, delete it only **after** `protected-main` exists, and log the removed JSON to stderr.
- Look up the Admin role ID at runtime: Admin is a base role. Verify the actor ID for `RepositoryRole` Admin with one live `gh api` call during implementation, and pin it in `defaults.json`.

- [ ] **Step 1: Write the failing tests:**
  - desired JSON without the check has 4 rules
  - desired JSON with the check contains `{"context":"tests-passed"}`
  - missing ruleset → `POST`
  - differing → `PUT`
  - foreign ruleset → report only
  - classic protection is deleted after the POST (ordering asserted from the log)
  - free private → skipped
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4:** Run the tests. Expected: PASS.
- [ ] **Step 5:** Commit with `feat: manage protected-main ruleset`.

### Task 5: Dependabot generator

**Files:**
- Create: `lib/dependabot.sh`, `tests/dependabot.bats`, `tests/fixtures/dependabot/*`

**Interfaces:**
- Produces: `dependabot_render <repo-tree-file> [existing-dependabot.yml]`
  - Prints the full YAML.
  - The first input is the output of `gh api repos/{r}/git/trees/HEAD?recursive=1 --jq '.tree[].path'`.

Rules:
- `github-actions` always, with `directory: /`.
- One `composer` entry with `directories:` for every dir containing `composer.json`.
- One `npm` entry for every dir containing `package.json`, excluding `vendor/` and `node_modules/`.
- One `docker` entry for every dir containing a `Dockerfile`.
- All entries get the common keys from Global Constraints. npm entries get the `vite` group.
- Preserved keys are copied from the existing entry of the same ecosystem.

- [ ] **Step 1: Write the failing tests** (golden files):
  - beacon-like tree (`/`, `packages/core`, `packages/recorder`, `packages/dashboard` composer + `packages/dashboard` npm) → `tests/fixtures/dependabot/beacon.expected.yml`
  - tree without composer/npm → only github-actions
  - existing file with donepm's `ignore` block → `ignore` preserved verbatim under npm
  - `node_modules/x/package.json` ignored
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3: Implement** with `yq`.
- [ ] **Step 4:** Run the tests. Expected: PASS.
- [ ] **Step 5:** Commit with `feat: render dependabot config`.

### Task 6: SHA pinning of workflow files

**Files:**
- Create: `lib/pinning.sh`, `tests/pinning.bats`

**Interfaces:**
- Produces:
  - `pin_workflow <file>`: rewrites the file in place
  - `unpinned_refs <file>`: prints the refs that are not pinned
  - `resolve_sha <owner/repo> <ref>`: prints a 40-char SHA, peeling annotated tags via `git/ref/tags/{ref}` → `git/tags/{sha}`

Rules:
- `uses: owner/repo[/path]@<tag-or-branch>` → `uses: owner/repo[/path]@<sha> # <tag>`.
- Leave alone: `./…`, `docker://…`, and refs that are already 40-hex.
- Keep indentation and trailing comments.

- [ ] **Step 1: Write the failing tests:**
  - `actions/checkout@v4` → `@<sha> # v4`
  - annotated tag is peeled
  - `./.github/actions/x` unchanged
  - `docker://alpine:3` unchanged
  - an existing SHA unchanged
  - `unpinned_refs` on a fully pinned file prints nothing
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3: Implement.** Use `sed`/`awk` line by line (not `yq`, so comments survive). Cache SHAs per run.
- [ ] **Step 4:** Run the tests. Expected: PASS.
- [ ] **Step 5:** Commit with `feat: pin workflow actions to SHAs`.

### Task 7: `ci.yml` migration

**Files:**
- Create: `lib/ci.sh`, `tests/ci.bats`, fixtures

**Interfaces:**
- Produces: `ci_plan <workflows-dir>`
  - Prints `ok`, `migrate <file>`, or `manual <reason>`.
- Produces: `ci_migrate <workflows-dir> <file>`
  - `git mv` to `ci.yml` if needed.
  - Appends the `tests-passed` job.

Classification:
- `ok`: `ci.yml` exists with a job `tests-passed`.
- `migrate`: exactly one of `tests.yml|test.yml|ci.yml` exists and has no `tests-passed` job.
- `manual`: several test-like files (`tests.yml`, `test.yml`, `ci.yml`, `lint.yml`, `phpstan.yml`, `static-analysis.yml`), or no test workflow at all (reason `no tests`).

The appended job:

```yaml
  tests-passed:
    if: always()
    needs: [<all other job ids>]
    runs-on: ubuntu-latest
    steps:
      - run: '[[ "${{ !contains(needs.*.result, ''failure'') && !contains(needs.*.result, ''cancelled'') && !contains(needs.*.result, ''skipped'') }}" == "true" ]]'
```

- [ ] **Step 1: Write the failing tests:**
  - single `tests.yml` with jobs `pest, pint` → `migrate tests.yml`; after `ci_migrate`, `ci.yml` exists, `tests.yml` is gone, and `yq '.jobs."tests-passed".needs'` is `["pest","pint"]`
  - pergament-like `ci.yml` with `tests-passed` → `ok`
  - `tests.yml` + `phpstan.yml` → `manual several test workflows`
  - none → `manual no tests`
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3: Implement** with `yq`.
- [ ] **Step 4:** Run the tests. Expected: PASS.
- [ ] **Step 5:** Commit with `feat: migrate test workflow to ci.yml`.

### Task 8: Reusable workflows and caller templates

**Files:**
- Create:
  - `.github/workflows/dependabot-auto-merge.yml`
  - `.github/workflows/changelog.yml`
  - `.github/workflows/ci.yml` (this repo's own CI: `bats tests/`, `shellcheck`, job `tests-passed`)
  - `templates/workflows/dependabot-auto-merge.yml`
  - `templates/workflows/changelog.yml`
  - `templates/FUNDING.yml`, `templates/FUNDING.clonio-dev.yml`
  - `tests/templates.bats`

**Interfaces:**
- Produces, reusable `dependabot-auto-merge.yml`:
  - `on: workflow_call`, no inputs
  - Calls `dependabot/fetch-metadata`, then `gh pr merge --auto --squash "$PR_URL"` when `update-type` is `version-update:semver-patch` or `version-update:semver-minor`
  - Permissions: `contents: write`, `pull-requests: write`
- Produces, reusable `changelog.yml`:
  - `on: workflow_call` with input `tag` (string, required) and secret `app-private-key`, plus var `DEFAULTS_APP_ID`
  - Steps:
    1. Create the App token.
    2. Check out the default branch.
    3. Run `stefanzweifel/changelog-updater-action` with `latest-version: ${{ inputs.tag }}` and the release notes from `gh release view <tag> --json body`.
    4. Push branch `changelog/<tag>`.
    5. `gh pr create` with the App token, title `docs: update changelog for <tag>`.
    6. `gh pr merge --auto --squash`. If enabling auto-merge fails because there is no required check, fall back to `gh pr merge --squash`.
- Produces, caller templates:
  - Placeholder `{{DEFAULTS_SHA}}`, replaced by `lib/pr.sh` with the current HEAD SHA of `rokde/github-repository-defaults`.
  - The changelog caller triggers on `release: published` and passes `tag: ${{ github.event.release.tag_name }}`.
  - The auto-merge caller triggers on `pull_request_target` with `if: github.actor == 'dependabot[bot]'`.

- [ ] **Step 1: Write the failing tests** in `tests/templates.bats`:
  - every `uses:` in `.github/workflows/*.yml` and `templates/workflows/*.yml` is pinned (via `unpinned_refs` from Task 6), except the `{{DEFAULTS_SHA}}` placeholder
  - every file parses with `yq`
  - callers reference `rokde/github-repository-defaults/.github/workflows/<same-name>@{{DEFAULTS_SHA}}`
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3: Write the workflows and templates.** Resolve the SHAs of the three actions at the versions in Global Constraints.
- [ ] **Step 4:** Run `bats tests/templates.bats`. Expected: PASS.
- [ ] **Step 5:** Commit with `feat: add reusable workflows and caller templates`.

### Task 9: File PR and gated settings

**Files:**
- Create: `lib/files.sh`, `lib/pr.sh`, `tests/files.bats`, `tests/pr.bats`

**Interfaces:**
- Consumes: `dependabot_render`, `pin_workflow`, `unpinned_refs`, `ci_plan`, `ci_migrate`, templates, `ruleset_apply`
- Produces:
  - `files_stage <repo> <workdir>`: clones the default branch shallowly into `<workdir>`, then:
    - writes `.github/dependabot.yml`
    - pins all workflows
    - runs the ci migration if `migrate`
    - adds the auto-merge caller only if a `ci.yml` with `tests-passed` exists after migration
    - always adds the changelog caller
    - removes `update-changelog.yml` and any repo-own `dependabot-auto-merge.yml` before writing the caller
    - removes a repo `FUNDING.yml` that is byte-identical to the owner template
    - reports `manual` ci cases and the three workflow-release repos (`donePM/donepm`, `donePM/nudged`, `clonio-dev/clonio-cli`)
  - `files_check <repo>`: the same staging in a temp dir, reporting each changed path as a deviation, without pushing
  - `pr_open_or_update <repo> <workdir>`: commits to `chore/repository-defaults` and opens the PR with the fixed title, or force-pushes the existing open PR. Prints the PR number.
  - `gated_check <repo>` / `gated_apply <repo>`:
    - On the default branch, no unpinned refs → set `sha_pinning_required=true`. Otherwise report `waiting for PR #n`.
    - `ci.yml` with `tests-passed` on the default branch → `ruleset_apply --with-required-check`.

Rules:
- Settings-only repos and empty repos skip `files_*` with `info … files skipped`.
- An existing PR that has a commit by an author other than the script's git identity (`defaults-bot`) is not touched: `report … pr edited, not touched`.

- [ ] **Step 1: Write the failing tests:**
  - staging a fixture repo produces exactly the expected changed paths
  - second `apply` on a compliant fixture: no commit, no PR call
  - existing open PR → force-push, no `pr create`
  - PR with a foreign commit → report, no push
  - gated: an unpinned ref on main → no `sha_pinning_required`; all pinned → `PUT actions/permissions` with `sha_pinning_required:true`
  - empty repo → files skipped
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3: Implement.** Use `git -c user.name=defaults-bot -c user.email=defaults-bot@users.noreply.github.com`.
- [ ] **Step 4:** Run `bats tests/`. Expected: PASS.
- [ ] **Step 5:** Commit with `feat: bundle file changes into one PR and gate dependent settings`.

### Task 10: FUNDING in `.github` repos

**Files:**
- Create: `lib/funding.sh`, `tests/funding.bats`

**Interfaces:**
- Produces: `funding_check <owner>` / `funding_apply <owner>`
  - Ensures `<owner>/.github` exists (public; created with `gh repo create <owner>/.github --public`).
  - Ensures that its `.github/FUNDING.yml` equals the owner's template (clonio-dev → `FUNDING.clonio-dev.yml`). Written via the contents API directly on main, since the `.github` repos get the ruleset only after this step.
  - Never touches other files (the profile README in `robert-kummer/.github`).

- [ ] **Step 1: Write the failing tests:**
  - missing repo → create + PUT contents
  - existing identical → nothing
  - differing → PUT with the current blob sha
  - clonio-dev uses its own template
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4:** Run the tests. Expected: PASS.
- [ ] **Step 5:** Commit with `feat: manage FUNDING.yml per owner`.

### Task 11: Orchestration, output, README

**Files:**
- Modify: `bin/defaults`, `README.md`
- Create: `tests/cli.bats`

**Interfaces:**
- Consumes: all `<area>_check` / `<area>_apply` functions above
- `bin/defaults check [repo…]`:
  - Runs `funding_check` per owner when no repos are given.
  - Then, per repo: `settings`, `ruleset`, `files`, `gated`.
  - Prints a summary line `N repos, M deviations, K skipped`.
  - Exits 1 if there are any deviations.
- `bin/defaults apply [repo…]`: the same order with `_apply`. Then it prints the PR URLs.
- A repo argument that is out of scope (excluded, archived) prints `not in scope` and is skipped.
- A failing API call for one repo is reported, and the loop continues.

- [ ] **Step 1: Write the failing tests:**
  - `check` with one deviating fixture repo → exit 1 + summary
  - all compliant → exit 0
  - `check rokde/coffeechain` → `not in scope`, exit 0
  - one repo 403 on everything → reported, next repo still processed
- [ ] **Step 2:** Run the tests. Expected: FAIL.
- [ ] **Step 3: Implement.** Write the README in German:
  - the standard in short form, one section per spec chapter
  - prerequisites (`gh`, `jq`, `yq`, App ID and key env vars)
  - usage
  - Free limits
  - the manual cases (ci `manual`, the three workflow-release repos)
- [ ] **Step 4:** Run `make test` (= `bats tests/ && shellcheck bin/defaults lib/*.sh`). Expected: PASS.
- [ ] **Step 5:** Commit with `feat: add check and apply commands`.

### Task 12: App setup and owner onboarding

The commands that guide Robert through creating the App and through adding another org or user later. They must be repeatable for every new account.

**Files:**
- Create: `lib/app.sh`, `lib/owner.sh`, `templates/app-manifest.json`, `tests/app.bats`, `tests/owner.bats`
- Modify: `bin/defaults` (new subcommands), `lib/funding.sh` (none, consumed only), `README.md`

**Interfaces:**
- Consumes: `config`, `api`, `report`, `info`, `funding_apply`, `repos_in_scope`
- Produces:
  - `app_manifest_json`: prints the manifest from `templates/app-manifest.json`
    - name `repository-defaults-<owner of this repo>`, `url` = this repo's GitHub URL
    - `hook_attributes.active=false`
    - `redirect_url` = this repo's GitHub URL
    - `public=true` (installable on other accounts; not listed in the Marketplace)
    - `default_permissions`: `contents: write`, `pull_requests: write`, `metadata: read`
  - `app_create`:
    1. Refuses if `defaults.json .app.id` is set or the key file exists, unless `--force` is given.
    2. Writes an HTML page with an auto-submitting form (`POST https://github.com/settings/apps/new`, field `manifest`) to a temp file and opens it (`open` on macOS, otherwise prints the path).
    3. Prompts: "Paste the code= value or the whole URL from the address bar".
    4. Extracts the code and calls `POST app-manifests/{code}/conversions`.
    5. Writes `pem` to the key file with mode 600, and `id`, `slug` to `defaults.json .app`.
    6. Prints the install URL `https://github.com/apps/<slug>/installations/new` and the next command `bin/defaults owner add <owner>`.
  - `app_jwt`: prints an RS256 JWT for the App (iat −60 s, exp +9 min), signed with `openssl dgst -sha256 -sign <keyfile>`, base64url without padding
  - `app_installation_id <owner>`: prints the ID, or nothing when the App is not installed. Uses `GET orgs/{o}/installation` or `users/{u}/installation` with the JWT as bearer.
  - `owner_add <owner>`:
    1. Adds the owner to `defaults.json .owners` (idempotent, sorted).
    2. If `app_installation_id` is empty: prints the install URL and "rerun `bin/defaults owner add <owner>` afterwards", and exits 3.
    3. Org: `gh secret set DEFAULTS_APP_PRIVATE_KEY --org <o> --visibility all < keyfile` and `gh variable set DEFAULTS_APP_ID --org <o> --visibility all --body <id>`.
    4. User: prints that secrets are set per repo during `apply`.
    5. Calls `funding_apply <owner>`.
    6. Prints `bin/defaults check` filtered to the owner as the next step.
  - `owner_check <owner>`: reports `app not installed`, `secret DEFAULTS_APP_PRIVATE_KEY missing` and `variable DEFAULTS_APP_ID missing` (orgs only; checked via `GET orgs/{o}/actions/secrets/{name}` and `.../variables/{name}`)
  - `repo_secrets_apply <repo>`: user-owned repos only. Sets the same secret and variable on the repo when they are missing. Called by `apply` in Task 11's order before `files`.
- `bin/defaults` subcommands: `app create [--force]`, `owner add <owner>`. `check` and `apply` call `owner_check` per owner before the repo loop (Task 11 order: owners, funding, repos).

- [ ] **Step 1: Write the failing tests:**
  - `app_manifest_json | jq .default_permissions` equals the three permissions; `.public` is `true`; `.hook_attributes.active` is `false`
  - `app_create` with the code given as full URL `https://github.com/rokde/github-repository-defaults?code=abc123` calls `app-manifests/abc123/conversions`; the key file has mode 600; `defaults.json .app` has `id` and `slug`
  - `app_create` with an existing `.app.id` and no `--force` → exits 1, no API call
  - `app_jwt` with a test key from `tests/fixtures/test-app.pem` (generated with `openssl genrsa 2048`, test-only) produces three dot-separated parts, and the payload's `iss` is the App ID
  - `owner_add neworg` when not installed → prints the install URL, exits 3, `neworg` is in `.owners`
  - `owner_add neworg` when installed → `gh secret set … --org neworg` and `gh variable set … --org neworg` in the log, then funding calls
  - `owner_add neworg` twice → `.owners` contains `neworg` once
  - `owner_check` with a 404 for the secret → one report line
- [ ] **Step 2:** Run `bats tests/app.bats tests/owner.bats`. Expected: FAIL.
- [ ] **Step 3: Implement.** Read the code from stdin, so tests can pipe it. Never echo the key or the JWT.
- [ ] **Step 4:** Add a README section "Neuen Account aufnehmen / App einrichten" in German, short form:
  - First time: `bin/defaults app create`, install via the printed link, `bin/defaults owner add <owner>` per account.
  - New org or user later: create the org (link `https://github.com/account/organizations/new?plan=free`), install the App (link `https://github.com/apps/<slug>/installations/new`), `bin/defaults owner add <owner>`, `bin/defaults apply`.
  - Manual fallback with links: App settings `https://github.com/settings/apps/<slug>`, generate a key there, org secrets `https://github.com/organizations/<o>/settings/secrets/actions`, docs on the manifest flow `https://docs.github.com/en/apps/sharing-github-apps/registering-a-github-app-from-a-manifest`.
  - Where the key lives, and how to rotate it (generate a new key, replace the file, rerun `owner add` per org).
- [ ] **Step 5:** Run `make test`. Expected: PASS.
- [ ] **Step 6:** Commit with `feat: guide app creation and owner onboarding`.

### Task 13: Rollout (with Robert)

Operational, no code. Each outward step needs Robert's go-ahead in chat.

- [ ] **Step 1:** Create the GitHub repo and push: `gh repo create rokde/github-repository-defaults --public --source . --push`. Verify that CI is green.
- [ ] **Step 2:** Robert runs `bin/defaults app create` and installs the App on all six accounts (all repos) via the printed link.
- [ ] **Step 3:** Run `bin/defaults owner add <owner>` for each of the six owners. Verify on one private org repo that the org secret reaches it on Free. If not, extend `repo_secrets_apply` to private org repos and note it in the README.
- [ ] **Step 4:** Run `bin/defaults check > check-2026-12-04.txt` and walk through the result with Robert.
- [ ] **Step 5:** Run `bin/defaults apply rokde/laravel-pergament`. Review the PR, merge it, then run `bin/defaults apply rokde/laravel-pergament` again (gated settings). Run `check` on it. Expected: no deviations.
- [ ] **Step 6:** Run `bin/defaults apply` for the rest. Robert reviews and merges the PRs. Rerun `apply` for gated settings.
- [ ] **Step 7:** Manual follow-ups, one at a time:
  - the ci `manual` repos
  - wire the changelog into the release workflows of donepm, nudged and clonio-cli
  - delete the foreign rulesets that were reported
