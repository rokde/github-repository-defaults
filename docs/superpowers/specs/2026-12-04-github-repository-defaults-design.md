# GitHub Repository Defaults – Design

Stand: 2026-12-04 · Repo: `rokde/github-repository-defaults` (öffentlich)

## Absicht

Robert pflegt rund 25 aktive Repos über sechs GitHub-Accounts. Die Einstellungen sind historisch gewachsen und unterscheiden sich von Repo zu Repo: Merge-Optionen, Branch-Schutz, Dependabot, Workflow-Namen, Changelog, Sponsor-Angaben. Das ist verwirrend. Ziel ist **ein** Standard, der überall gleich gilt, an einer Stelle dokumentiert ist und sich wiederholt prüfen und anwenden lässt.

Erfolg heißt:

- `check` zeigt für jedes Repo, wo es vom Standard abweicht.
- `apply` bringt es auf den Standard.
- Ein neues Repo lässt sich mit einem Aufruf einrichten.

## Ziele

- Ein dokumentierter Standard für alle aktiven, nicht archivierten Repos von **rokde**, **donePM**, **clonio-dev**, **php-script**, **notizbereich** und **robert-kummer**.
- Ein Skript mit den Modi `check` (Abweichungen melden) und `apply` (beheben). Es läuft lokal und wird von Robert gestartet.
- Wiederholbar und idempotent: Ein zweites `apply` ändert nichts mehr.

## Nicht-Ziele

- Kein automatischer, zeitgesteuerter Lauf (Weg 2). Das lässt sich später nachrüsten, das Skript bleibt dasselbe.
- Kein Terraform/OpenTofu.
- Keine Inhalte von Test-Workflows erzeugen. Was ein Repo testet, ist repo-spezifisch.
- Keine Funktionen, die GitHub Free für private Repos nicht bietet. Diese werden übersprungen und nicht als Fehler gemeldet.

## Anti-Ziele (was es zum Fehlschlag machen würde)

- Das Skript überschreibt still Dinge, die ein Repo bewusst anders macht. Dateiänderungen laufen deshalb immer per PR.
- Ein Bot oder Dienst hält Admin-Rechte auf alle Repos.
- Der Schutz von main sperrt Robert selbst aus oder blockiert automatische PRs (Dependabot, Changelog) dauerhaft.

## Geltungsbereich

- **Drin:** alle aktiven, nicht archivierten Repos der sechs Accounts, dazu die `.github`-Repos (siehe Sponsor).
- **Ausnahmen** (komplett unberührt, auch kein `check`): `rokde/coffeechain`. Dort geben Bastian und das Repo den Ablauf vor.
- **Nur Einstellungen, keine Dateien:** die Split-Ziele `rokde/beacon-core`, `rokde/beacon-dashboard` und `rokde/beacon-recorder`. Sie sind leer und werden vom Split-Workflow in beacon überschrieben. *(Meine Entscheidung.)*
- Die Ausnahmeliste und die „nur Einstellungen“-Liste stehen in der Konfigurationsdatei.
- Accounts (geprüft 2026-12-04): rokde ist das Benutzerkonto, mit dem `gh` angemeldet ist. Die fünf anderen sind Organisationen auf dem Free-Plan, und rokde ist dort überall `admin`. Ein einziger `gh`-Login reicht also für alles.
- „Aktiv“ heißt: nicht archiviert. Es gibt keine Schwelle nach Aktivität. Forks, Template- und Mirror-Repos werden übersprungen. Heute gibt es keine davon (geprüft), die Regel gilt für die Zukunft. Stand heute sind es 29 nicht archivierte Repos, 22 öffentliche und 7 private. Davon ist coffeechain ausgenommen, und die 4 neuen `.github`-Repos kommen dazu. *(Meine Entscheidung.)*
- Repos werden über die authentifizierte API gelistet (`gh repo list` bzw. `/orgs/{o}/repos` und `/user/repos`), weil `/users/{o}/repos` keine privaten Repos liefert.

## Gewählter Weg

**Weg 1: Dokument plus lokales Skript.** Abgewogen wurden:

| Weg | Kurz | Warum (nicht) |
|---|---|---|
| **1 – Dokument + `gh`-Skript, lokal (gewählt)** | Konfiguration, Vorlagen und Skript in diesem Repo, `check`/`apply` von Hand | Volle Kontrolle, kein Dienst mit Admin-Rechten, schnell gebaut. Abweichungen fallen erst beim nächsten `check` auf. |
| 2 – wie 1, plus wöchentliche Action | Meldet Abweichungen als Issue | Der Bot bräuchte Admin auf allen Repos aller Accounts. Später nachrüstbar. |
| 3 – Terraform/OpenTofu | Deklarativ mit State | State-Pflege, keine PRs für Dateien, für ~25 Repos zu schwer. |

## Der Standard

### 1. Merge-Einstellungen (alle Repos, auch privat)

- Nur Squash: `allow_squash_merge=true`, `allow_merge_commit=false`, `allow_rebase_merge=false`.
- Squash-Commit: Der Titel ist der PR-Titel (`squash_merge_commit_title=PR_TITLE`), die Nachricht ist der PR-Text (`squash_merge_commit_message=PR_BODY`). *(Nachricht = PR-Text ist meine Entscheidung.)*
- `allow_auto_merge=true`
- `delete_branch_on_merge=true`
- `allow_update_branch=true` *(meine Entscheidung)*
- Auto-Close von Issues über verknüpfte, gemergte PRs: Closing-Keywords wie `Fixes #12` funktionieren standardmäßig. Falls es dafür einen eigenen Repo-Schalter mit API-Feld gibt, steht er auf an. **Der Builder prüft das.** Gibt es kein API-Feld, wird der Punkt dokumentiert und nicht geprüft.

### 2. Features

- Wiki und Projects sind **aus**, außer sie haben Inhalt. Dann bleiben sie an.
  - Wiki hat Inhalt, wenn `<repo>.wiki.git` existiert und Commits hat.
  - Projects hat Inhalt, wenn dem Repo Projekte zugeordnet sind (Projects v2 über GraphQL; klassische Projekte, falls die API sie noch liefert).
  - `check` meldet „an, weil Inhalt“ als Info, nicht als Abweichung.
- Issues bleiben, wie sie sind. Discussions bleiben, wie sie sind.

### 3. Sicherheit

- Dependabot-Alerts und Dependabot-Security-Updates an (alle Repos).
- Secret Scanning und Push Protection an, wo verfügbar: bei öffentlichen Repos ja, bei privaten Repos auf Free nicht, also überspringen. *(Meine Entscheidung, Roberts „noch mehr“.)*
- Actions: `sha_pinning_required=true`, `allowed_actions=all`. Gilt für alle Repos, auch private.

### 4. Schutz von main (Ruleset)

Ein Repo-Ruleset `protected-main`, Ziel ist der Default-Branch.

- `enforcement: active`
- Regeln:
  - `deletion`
  - `non_fast_forward`
  - `required_linear_history`
  - `pull_request` mit 0 nötigen Approvals *(meine Entscheidung: Änderungen auf main nur per PR, aber Robert muss sich nicht selbst freigeben)*
  - `required_status_checks` mit dem Check `tests-passed`, **nur wenn das Repo eine `ci.yml` hat**
- Bypass:
  - Repository-Rolle **Admin**, Modus `always`. Damit kann Robert als Maintainer übersteuern.
  - Die heutige laravel-pergament-Konfiguration nutzt Rolle 2 (Maintain) plus DeployKey. Der Standard nimmt die Admin-Rolle. Ob Maintain zusätzlich nötig ist, entscheidet der Builder anhand der Rollen-IDs. DeployKey-Bypass bleibt nur in Repos, die einen Deploy-Key wirklich nutzen. *(Meine Entscheidung.)*
- Private Repos auf Free: Rulesets nicht verfügbar (403), also überspringen.
- Ein vorhandenes Ruleset mit anderem Namen meldet `check`. `apply` ersetzt es nicht still: Es legt `protected-main` an und meldet das alte Ruleset zum Löschen.
- Klassischer Branch-Schutz (die alte Variante neben Rulesets) ist heute in keinem Repo aktiv (geprüft). Findet `check` künftig einen, meldet es ihn. `apply` entfernt ihn erst, nachdem `protected-main` angelegt ist, und schreibt die entfernten Regeln ins Protokoll. *(Meine Entscheidung. Damit stapeln sich keine zwei Schutzmechanismen, und keiner sperrt Robert aus.)*

### 5. Workflows: Namen und Inhalte

Einheitliche Dateinamen in `.github/workflows/`:

| Datei | Zweck | Herkunft |
|---|---|---|
| `ci.yml` | Tests, Lint. Repo-spezifischer Inhalt. **Muss** einen abschließenden Job `tests-passed` haben, der von allen Test-Jobs abhängt. Er ist der eine Pflicht-Check (so heißt er heute schon in laravel-pergament). | pro Repo, siehe Migration unten |
| `dependabot-auto-merge.yml` | Dependabot-PRs automatisch mergen | dünner Aufrufer eines wiederverwendbaren Workflows aus diesem Repo |
| `changelog.yml` | Changelog bei Release pflegen | dünner Aufrufer eines wiederverwendbaren Workflows aus diesem Repo |

- Andere Workflows (z. B. `split.yml`, `pages.yml`, `deploy.yml`, `claude.yml`, `build-assets.yml`) bleiben. Konvention: kebab-case, Name sagt den Zweck.
- Zu ersetzen: `update-changelog.yml` (bisher direkt auf main, scheitert am Schutz) und repo-eigene `dependabot-auto-merge.yml` (bisher `--merge`, jetzt Squash).
- **Wiederverwendbare Workflows** liegen in diesem Repo unter `.github/workflows/` mit `on: workflow_call`. Die Aufrufer in den Repos binden sie per SHA ein (`uses: rokde/github-repository-defaults/.github/workflows/x.yml@<sha>`). Dependabot hält diese SHAs aktuell. Deshalb muss dieses Repo öffentlich sein.
- Alle Actions sind per voller Commit-SHA gepinnt, mit Versionskommentar (`# v4.2.0`). Das gilt auch für die repo-eigenen Workflows (`split.yml`, `deploy.yml` …). `apply` schreibt dort Tag-Referenzen auf SHAs um, denn die Ersetzung ist mechanisch: Tag über die API zur Commit-SHA auflösen. Das passiert im selben PR. *(Meine Entscheidung.)*

**Migration zu `ci.yml`** *(Meine Entscheidung)*:
- **Einfacher Fall, automatisch:** Das Repo hat genau eine Test-Workflow-Datei (`tests.yml`, `test.yml`, `ci.yml`). `apply` benennt sie in `ci.yml` um und hängt einen Job `tests-passed` an. Dessen `needs:` listet alle Jobs der Datei, und er schlägt fehl, wenn einer davon nicht `success` ist. Zum Bearbeiten wird `yq` gebraucht (siehe Werkzeug).
- **Alle anderen Fälle melden `check` und `apply` nur:** mehrere Test-Dateien, Matrix-Sonderfälle, schon vorhandenes `tests-passed` unter anderem Namen. Diese Repos werden einzeln von Hand migriert. Ohne `ci.yml` bekommt das Repo weder Auto-Merge noch Pflicht-Check.

**Reihenfolge innerhalb von `apply`** *(Meine Entscheidung, damit nichts auf einen Schlag bricht)*:
1. Einstellungen, die nichts brechen können (Merge-Optionen, Features, Sicherheit, Ruleset **ohne** Pflicht-Check), sofort setzen.
2. Den Datei-PR öffnen: Workflows, SHA-Pins, `dependabot.yml`, `ci.yml`-Migration.
3. Einstellungen, die vom PR abhängen, erst setzen, wenn ein späteres `apply` sieht, dass die Dateien auf main stimmen: `sha_pinning_required=true` erst, wenn keine Tag-Referenz mehr übrig ist, und der Pflicht-Check `tests-passed` erst, wenn `ci.yml` mit diesem Job auf main liegt. Bis dahin meldet `check` „wartet auf PR #n“.

### 6. Dependabot-Auto-Merge

- Nur in Repos **mit** `ci.yml` (also mit Tests). Ohne Tests: kein Auto-Merge-Workflow, Dependabot-PRs bleiben offen.
- Auslöser: `pull_request` (nicht `pull_request_target`, das GitHub in öffentlichen Repos seit 2.12.2026 standardmäßig blockiert), nur für PRs von `dependabot[bot]`.
- Mit `dependabot/fetch-metadata` werden semver-patch und semver-minor erkannt und per `gh pr merge --auto --squash` zum Merge vorgemerkt. Major bleibt manuell.
- GitHub mergt erst, wenn `tests-passed` grün ist. Das garantiert das Ruleset.

### 7. Dependabot-Konfiguration

`.github/dependabot.yml` wird pro Repo aus Bausteinen erzeugt:

- Ökosysteme werden erkannt: `github-actions` immer; `composer` für jedes Verzeichnis mit `composer.json`; `npm` für jedes mit `package.json` (ohne `vendor/`, `node_modules/`); weitere (z. B. `docker`) wenn gefunden. Mehrere Verzeichnisse werden über `directories:` zusammengefasst.
- Für alle Einträge gilt:
  - `schedule: weekly`
  - `labels: [dependencies]`
  - `cooldown: default-days: 5` (wie heute in laravel-pergament)
- Gruppen:
  - `github-actions`: alle in einem PR (`patterns: ['*']`)
  - npm, Gruppe `vite`: `vite`, `@vitejs/*`, `laravel-vite-plugin`, `@tailwindcss/vite`, `vitest`. Sie kommen immer zusammen in einem PR, damit die zueinander passenden Versionen gemeinsam aktualisiert werden.
- Eine vorhandene `dependabot.yml` wird ersetzt (per PR, damit der Unterschied sichtbar ist). Repo-spezifische Schlüssel werden pro Ökosystem-Eintrag **übernommen**: `ignore`, `registries`, `versioning-strategy`, `target-branch`, `allow`. Heute betrifft das nur donePM/donepm (`ignore` für pnpm- und @types/node-Majors). *(Meine Entscheidung.)*

### 8. Changelog (Variante C: beim Release)

- `changelog.yml` läuft bei `release: published`.
- Ablauf:
  1. Die Release-Notes kommen oben in die `CHANGELOG.md` (fehlt die Datei, wird sie angelegt).
  2. Das passiert auf einem Branch `changelog/<tag>`.
  3. Der Workflow öffnet einen PR und merkt Auto-Merge (Squash) vor.
- Der PR wird mit dem Token des Bots erstellt (siehe 9), damit `ci.yml` normal läuft und der Pflicht-Check grün werden kann.
- Repos ohne `ci.yml`: Der PR wird direkt gemergt, weil es dort keinen Pflicht-Check gibt.
- Repos ohne Releases: Es passiert nichts.
- **Releases, die ein Workflow anlegt:** Wird ein Release mit `GITHUB_TOKEN` erstellt, feuert `release: published` nicht. Heute betrifft das (geprüft):
  - donePM/donepm (`release.yml`, `gh release create`)
  - donePM/nudged (`release.yml`, GoReleaser)
  - clonio-dev/clonio-cli (`build.yml`, `gh release create`)

  Dort ruft der Release-Workflow den wiederverwendbaren Changelog-Workflow als letzten Job auf (`uses: …/changelog.yml@<sha>` mit dem Tag als Eingabe), statt sich auf das Event zu verlassen. Der wiederverwendbare Workflow unterstützt deshalb beide Auslöser. Diese Anpassung ist repo-spezifisch und wird von Hand gemacht. `check` erkennt die drei Repos und meldet sie. *(Meine Entscheidung.)*

### 9. Bot (GitHub App)

- PRs, die mit dem Standard-`GITHUB_TOKEN` erstellt werden, lösen keine Workflows aus. Pflicht-Checks liefen nie, Auto-Merge hinge. Deshalb gibt es eine eigene **GitHub App** als Bot.
- Rechte, nur das Nötigste:
  - `contents: write`
  - `pull_requests: write`
  - `metadata: read`
  - **kein** Admin
- Die App wird auf allen sechs Accounts installiert, für alle Repos.
- Es wird eine **neue** App angelegt. Die vorhandene `clonio-release` (nur clonio-dev, nur `contents`) bleibt unverändert für den Release-Ablauf von clonio-cli. Dessen Ablauf wird nicht umgebaut. *(Meine Entscheidung.)*
- Workflows holen sich das Token mit `actions/create-github-app-token`. Gebraucht werden App-ID und Private Key:
  - In Orgs liegen sie als Org-Secrets (bzw. Variable für die ID).
  - Bei rokde (Benutzerkonto, keine Account-Secrets) liegen sie als Repo-Secrets. Das Skript setzt sie.
  - Ob Org-Secrets auf Free auch private Repos erreichen, prüft der Builder. Wenn nicht, auch dort Repo-Secrets.
- Das Werkzeug führt durch das Anlegen der App und durch das Aufnehmen eines weiteren Accounts. Das soll sich später für neue Orgs oder User wiederholen lassen (Wunsch von Robert, 2026-12-04):
  - `bin/defaults app create` nutzt den Manifest-Flow von GitHub. Das Skript öffnet eine Seite, auf der die App mit Name, Rechten und ohne Webhook schon vorausgefüllt ist. Robert klickt nur „Create GitHub App“ und fügt den Code aus der Adresszeile ein. Das Skript tauscht den Code gegen App-ID, Slug und Private Key. Die App ist öffentlich installierbar, damit sie auf allen Accounts geht. Sie ist nicht im Marketplace.
  - `bin/defaults owner add <owner>` nimmt einen Account in die Konfiguration auf. Es prüft, ob die App dort installiert ist. Fehlt sie, gibt es den Installationslink aus und beendet sich. Danach setzt es die Secrets, legt FUNDING an und nennt den nächsten Befehl.
  - `check` meldet pro Account, wenn die App oder die Secrets fehlen.
  - Die README enthält eine Kurzanleitung mit Links für beide Wege, auch für den Fall, dass jemand alles von Hand macht.
- Der Private Key liegt außerhalb des Repos in `~/.config/github-repository-defaults/app.pem` mit Rechten 600. `$DEFAULTS_APP_KEY_FILE` kann einen anderen Pfad setzen. App-ID und Slug sind nicht geheim und stehen in `defaults.json`. *(Ablageort ist meine Entscheidung.)*

### 10. Sponsor

- Pro Account gibt es eine `FUNDING.yml` im `.github`-Repo des Accounts. GitHub nutzt sie als Vorgabe für alle Repos ohne eigene Datei.
  - rokde, donePM, php-script, notizbereich, robert-kummer:
    ```yaml
    custom: "https://www.paypal.me/rok"
    buy_me_a_coffee: robertkummer
    ```
  - clonio-dev: zusätzlich `github: clonio-dev` (nur clonio-dev hat ein Sponsors-Profil).
- Neu anzulegen (öffentlich): `rokde/.github`, `donePM/.github`, `php-script/.github`, `notizbereich/.github`. Vorhanden: `clonio-dev/.github`, `robert-kummer/.github`. Das Profil-README in robert-kummer/.github bleibt unberührt.
- Repo-eigene `FUNDING.yml`, die identisch zur Vorgabe sind, werden per PR entfernt: beacon, laravel-pergament, php-script, clonio-cli, clonio-docs. Weicht eine ab, meldet `check` das nur.

### 11. Free-Grenzen bei privaten Repos (werden übersprungen)

- Rulesets bzw. Branch-Schutz
- Secret Scanning und Push Protection

Alles andere gilt auch privat. Das Skript erkennt die Grenze am 403 mit „Upgrade to GitHub Pro“ bzw. an `private=true`, meldet „übersprungen (Free)“ und macht weiter.

## Das Werkzeug

Aufbau des Repos (Vorschlag, Details beim Builder):

```
README.md                       Standard in Kurzform, Bedienung
defaults.json                   Accounts, Ausnahmen, nur-Einstellungen-Repos, Werte
templates/                      dependabot-Bausteine, Aufrufer-Workflows, FUNDING.yml
.github/workflows/              wiederverwendbare Workflows (workflow_call), eigene CI
bin/defaults                    Einstieg: check | apply [owner/repo ...]
docs/superpowers/specs/         dieses Dokument
```

- Sprache: Bash mit `gh`, `jq` und `yq` (mikefarah, für das Bearbeiten vorhandener Workflow- und Dependabot-Dateien). Die Konfiguration ist JSON. *(Meine Entscheidung.)*
- `check`: pro Repo eine Zeile je Abweichung (`owner/repo  bereich  ist → soll`), am Ende eine Zusammenfassung. Exit-Code ≠ 0 bei Abweichungen.
- `apply`:
  - API-Einstellungen direkt setzen.
  - Dateiänderungen pro Repo in **einem** PR bündeln, Branch `chore/repository-defaults`, Titel `chore: apply repository defaults`.
  - Ein bereits offener PR wird aktualisiert, nicht doppelt angelegt.
- Ohne Argumente: alle Repos im Geltungsbereich. Mit Argument: nur diese.
- Archivierte Repos werden immer übersprungen. Geprüft wird über `gh api … .archived`, nicht über `gh repo list` (Cache).
- `apply` auf ein Repo mit fehlender `ci.yml` legt keine an. Das meldet nur `check`.

## Reihenfolge der Einführung (Vorschlag)

1. Dieses Repo anlegen (öffentlich), wiederverwendbare Workflows und Skript bauen.
2. GitHub App anlegen (Robert) und installieren, Secrets setzen.
3. `check` über alles laufen lassen, Ergebnis mit Robert durchgehen.
4. `apply` zuerst auf einem Repo (laravel-pergament, dem heute am weitesten ausgebauten), dann auf den Rest.
5. `.github`-Repos mit `FUNDING.yml` anlegen.

## Dem Builder überlassen

- Genaue API-Endpunkte und Felder, inklusive Prüfung, ob es einen Schalter für das Auto-Close von Issues gibt.
- Rollen-IDs für den Bypass.
- Wie genau „Wiki/Projects haben Inhalt“ ermittelt wird.
- Ob Org-Secrets auf Free private Repos erreichen.
- Struktur von `defaults.json`, Ausgabeformat von `check` im Detail.
- Tests für das Skript (z. B. `bats` mit gemocktem `gh`).
- Welche Changelog-Action im wiederverwendbaren Workflow genutzt wird (heute `stefanzweifel/changelog-updater-action`).
