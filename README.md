# github-repository-defaults

Ein Bash-CLI, `bin/defaults`, das **einen** Standard für GitHub-Repositories über viele Repos und Accounts hinweg prüft (`check`) oder herstellt (`apply`). Es arbeitet ausschließlich über `gh`. Der ausführliche Entwurf steht in [`docs/superpowers/specs/2026-12-04-github-repository-defaults-design.md`](docs/superpowers/specs/2026-12-04-github-repository-defaults-design.md).

Idempotent: Ein zweites `apply` ändert nichts mehr. Dateiänderungen laufen immer per Pull Request, nie direkt auf main.

## Voraussetzungen

- `gh`, `jq`, `yq` (mikefarah, v4) und `git`.
- Für die Tests zusätzlich `bats` und `shellcheck`.
- Anmeldung bei GitHub: `gh auth login`, danach `gh auth setup-git`. Ein einziger Login mit Admin-Rechten auf allen Accounts reicht.
- App-ID und Slug der GitHub App stehen in `defaults.json` unter `.app` (nicht geheim).
- Der Private Key der App liegt außerhalb des Repos in `~/.config/github-repository-defaults/app.pem` mit Rechten 600. `DEFAULTS_APP_KEY_FILE` setzt einen anderen Pfad.

## Bedienung

```bash
bin/defaults check [owner/repo ...]   # Abweichungen melden
bin/defaults apply [owner/repo ...]   # Abweichungen beheben
```

- Ohne Argumente gelten alle aktiven Repos der Accounts aus `defaults.json`, und die `FUNDING.yml` jedes Accounts wird mitgeprüft. Mit Argumenten laufen nur diese Repos, ohne Sponsor-Prüfung.
- Pro Repo laufen die Bereiche in dieser Reihenfolge: Einstellungen, Dateien, Actions-Pinning, Ruleset.
- Jede Abweichung ist eine Zeile `owner/repo<TAB>bereich<TAB>ist → soll`. Infos (z. B. „übersprungen (Free)“) haben dasselbe Format und zählen nicht als Abweichung.
- Die letzte Zeile ist die Zusammenfassung: `N repos, M deviations, K skipped`.
- Nach `apply` stehen vor der Zusammenfassung die URLs der Defaults-PRs unter `PRs:`.
- Exit-Code 0 ohne Abweichungen, 1 mit Abweichungen, 2 bei falscher Bedienung. Das gilt für `check` und `apply`.
- Ein Repo-Argument außerhalb des Geltungsbereichs (ausgeschlossen, archiviert, Fork, Template, Mirror oder fremder Account) meldet `not in scope` und wird übersprungen.
- Scheitert der Zugriff auf ein Repo (z. B. HTTP 403), wird das gemeldet, und der Lauf geht beim nächsten Repo weiter.
- Tests: `make test`, Lint: `make lint`. Die Tests laufen nur gegen ein gefälschtes `gh` und lokale Git-Repos.

## Geltungsbereich

- Drin: alle aktiven, nicht archivierten Repos von rokde, donePM, clonio-dev, php-script, notizbereich und robert-kummer, dazu die `.github`-Repos. Forks, Templates und Mirrors werden übersprungen.
- Ausnahme, komplett unberührt: `rokde/coffeechain`.
- Nur Einstellungen, keine Dateien: die `.github`-Repos aller Accounts (fest im Code) sowie die Liste `settings_only`, z. B. `rokde/notes`, `rokde/jetbrains-ide-settings`, `donePM/homebrew-tap` (reine Text- bzw. inaktive Repos). Ein Eintrag `<owner>/*` gilt für alle Repos des Accounts, auch künftige (derzeit `robert-kummer/*`). `settings_only`-Repos bekommen nur Settings, Ruleset und Secrets, keine Dateien (kein `dependabot.yml`, keine CI-Migration, keine Caller).
- Beide Listen stehen in `defaults.json`.
- Klonen und Pushen der Repos laufen über SSH (`git@github.com:<owner>/<repo>.git`), nicht über HTTPS; die GitHub-API-Aufrufe laufen weiter über `gh`.

## Der Standard in Kurzform

### 1. Merge-Einstellungen (alle Repos)

- Nur Squash-Merge. Titel ist der PR-Titel, Nachricht ist der PR-Text.
- Auto-Merge an, Branch nach dem Merge löschen, „Update branch“ an.
- **Nicht verwaltet:** GitHubs Einstellung „auto-close issues“. Die API unter `repos/{r}` hat dafür kein Feld, also gibt es nichts zu prüfen oder zu setzen. Closing-Keywords wie `Fixes #12` wirken ohnehin standardmäßig.

### 2. Features

- Wiki und Projects sind aus, außer sie haben Inhalt. Dann bleiben sie an, und `check` meldet das nur als Info.
- Issues und Discussions bleiben, wie sie sind.

### 3. Sicherheit

- Dependabot-Alerts und Security-Updates an.
- Secret Scanning und Push Protection an, bei privaten Repos auf Free übersprungen.
- Actions: `sha_pinning_required=true`, `allowed_actions=all`.

### 4. Schutz von main (Ruleset)

Ruleset `protected-main` auf dem Default-Branch, aktiv:

- Löschen und Force-Push verboten, lineare Historie.
- Änderungen nur per PR, 0 nötige Approvals.
- Pflicht-Check `tests-passed`, nur wenn das Repo eine `ci.yml` mit diesem Job auf main hat.
- Bypass: Repository-Rolle Admin, Modus `always`.
- Ein Ruleset mit anderem Namen wird nur gemeldet. Klassischer Branch-Schutz wird erst entfernt, wenn `protected-main` steht.

### 5. Workflows

- Einheitliche Namen: `ci.yml`, `dependabot-auto-merge.yml`, `changelog.yml`.
- `ci.yml` braucht einen abschließenden Job `tests-passed`, der von allen Test-Jobs abhängt.
- Alle Actions sind per Commit-SHA gepinnt, mit Versionskommentar.
- Migration zu `ci.yml` automatisch nur im einfachen Fall (genau eine Test-Datei). Alles andere melden `check` und `apply` nur. Ein Repo ganz ohne Test-Workflow ergibt die Info „manual: no tests“, keine Abweichung.
- Die Aufrufer von `changelog.yml` und `dependabot-auto-merge.yml` zeigen auf das neueste Release dieses Repos (SHA mit dem Tag als Versionskommentar), nicht auf `main`. Commits auf `main` ändern deshalb keine Aufrufer. Ein neues Release hebt Dependabot in den Repos an; `apply` schreibt dieselbe Version. Ohne Release bricht `apply` die Dateien mit „cannot resolve defaults sha“ ab. Zum Testen lässt sich die Version mit `DEFAULTS_SHA` (und optional `DEFAULTS_TAG`) festlegen.

### 6. Dependabot-Auto-Merge

Nur in Repos mit `ci.yml`. Patch- und Minor-Updates von Dependabot werden zum Auto-Merge (Squash) vorgemerkt, Major bleibt manuell. Gemergt wird erst bei grünem `tests-passed`. Der Aufrufer läuft auf `pull_request`, nicht auf `pull_request_target`: Das blockiert GitHub in öffentlichen Repos standardmäßig.

### 7. Dependabot-Konfiguration

`.github/dependabot.yml` wird aus erkannten Ökosystemen erzeugt: wöchentlich, Label `dependencies`, Cooldown 3 Tage, Gruppen für `github-actions` und `vite`. Repo-spezifische Schlüssel (`ignore`, `registries`, `versioning-strategy`, `target-branch`, `allow`) bleiben erhalten.

### 8. Changelog

`changelog.yml` läuft bei `release: published`, trägt die Release-Notes oben in `CHANGELOG.md` ein und öffnet einen PR mit Auto-Merge.

### 9. Bot (GitHub App)

PRs mit dem Standard-`GITHUB_TOKEN` lösen keine Workflows aus. Deshalb gibt es eine eigene GitHub App mit `contents: write`, `pull_requests: write` und `metadata: read`, ohne Admin.

### 10. Sponsor

Pro Account eine `FUNDING.yml` im `.github`-Repo des Accounts. Identische repo-eigene Dateien werden per PR entfernt, abweichende nur gemeldet.

### 11. Free-Grenzen bei privaten Repos

Rulesets, Secret Scanning und Auto-Merge gibt es auf Free für private Repos nicht. `allow_auto_merge` wird dort nicht geprüft. Das Tool meldet „übersprungen (Free)“ und macht weiter. Alles andere gilt auch für private Repos.

## Reihenfolge in `apply`

1. Einstellungen, die nichts brechen können, sofort.
2. Datei-PR (Workflows, SHA-Pins, `dependabot.yml`, `ci.yml`-Migration) auf dem Branch `chore/repository-defaults`. README-Badges, die auf eine umbenannte Workflow-Datei zeigen, werden im selben PR angepasst.
3. Abhängige Einstellungen erst, wenn ein späteres `apply` die Dateien auf main sieht: `sha_pinning_required` erst ohne Tag-Referenzen, der Pflicht-Check `tests-passed` erst mit passender `ci.yml`. Bis dahin meldet `check` „waiting for PR #n“.

## Manuelle Fälle

- **`ci.yml` manuell:** Mehrere Test-Dateien, Matrix-Sonderfälle oder ein `tests-passed` unter anderem Namen werden nicht automatisch migriert. Diese Repos werden einzeln von Hand umgestellt. Ohne `ci.yml` gibt es weder Auto-Merge noch Pflicht-Check.
- **Releases aus Workflows:** Ein Release, das mit `GITHUB_TOKEN` entsteht, löst `release: published` nicht aus. Bei `donePM/donepm`, `donePM/nudged` und `clonio-dev/clonio-cli` muss der Release-Workflow den wiederverwendbaren Changelog-Workflow deshalb als letzten Job selbst aufrufen. Das ist repo-spezifisch und wird von Hand gemacht.

## Neue Organisation oder neuen User aufnehmen

**Erstmalig (App einrichten):**

1. `bin/defaults app create`: öffnet die Manifest-Seite, danach `code=` oder die ganze URL aus der Adresszeile einfügen. Das legt die App an, speichert den Key und trägt `app.id`/`app.slug` in `defaults.json` ein.
2. App über den ausgegebenen Link installieren: `https://github.com/apps/<slug>/installations/new`.
3. Pro Account `bin/defaults owner add <owner>`.

**Später ein neuer Account:**

1. Organisation anlegen (falls nötig): <https://github.com/account/organizations/new?plan=free>
2. App installieren: `https://github.com/apps/<slug>/installations/new`
3. `bin/defaults owner add <owner>` (nimmt den Owner auf, setzt Secret und Variable der Org, wendet FUNDING an; ohne Installation Abbruch mit Exit 3 und erneuter Aufruf danach)
4. `bin/defaults apply`

Bei User-Accounts gibt es keine Org-Secrets: `apply` setzt `DEFAULTS_APP_PRIVATE_KEY` und `DEFAULTS_APP_ID` pro Repo.

**Manueller Fallback:**

- App-Einstellungen: `https://github.com/settings/apps/<slug>` (dort einen Key generieren)
- Org-Secrets: `https://github.com/organizations/<o>/settings/secrets/actions`
- Doku zum Manifest-Flow: <https://docs.github.com/en/apps/sharing-github-apps/registering-a-github-app-from-a-manifest>

**Key:** liegt in `~/.config/github-repository-defaults/app.pem` (Rechte 600, oder `DEFAULTS_APP_KEY_FILE`). Rotation: in den App-Einstellungen einen neuen Key generieren, die Datei ersetzen und `bin/defaults owner add <owner>` pro Org erneut ausführen; User-Repos bekommen das neue Secret nicht automatisch, weil `apply` vorhandene Secrets nicht überschreibt (Secret vorher löschen).
