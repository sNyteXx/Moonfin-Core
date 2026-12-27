# Moonfin-Fork: Anleitung für Agenten

Eigene Version von [Moonfin](https://github.com/Moonfin-Client/Moonfin-Core), einem
Flutter-Client für Jellyfin, Emby, Plex und Silo. Hauptziel ist die Nvidia Shield
(Android TV), dazu Handy und Tablet.

## Oberste Regel: eigene Features haben Vorrang

Upstream wird übernommen, aber nie auf Kosten eigener Funktionen. Kollidiert ein
Upstream-Update mit einer Funktion aus der Tabelle unten, bleibt unser Verhalten
erhalten, und die Upstream-Änderung wird darum herum eingebaut. Geht beides nicht
zusammen: anhalten und nachfragen, nichts stillschweigend streichen.

| Eigenes Feature | Wo | Details |
|---|---|---|
| Hidden Content Vault (versteckte Inhalte per Tag, PIN, Biometrie, Sync) | `lib/custom/hidden_vault/`, `packages/vault_biometrics/`, Hooks `// hidden-vault:` | [docs/custom/hidden-content-vault.md](docs/custom/hidden-content-vault.md) |
| „Ähnlich“ ohne gesehene Filme und Serien | `lib/custom/similar/`, `_loadSimilar` in `item_detail_view_model.dart` | Upstream zeigt Gesehenes dort an |
| „Zur Serie“ direkt neben Abspielen und oben im Kontextmenü | `detail_buttons.dart` (Position im Enum), `context_action.dart` | Eigene Anordnung in den Einstellungen geht vor |
| TV-Box entlasten: Kartenvorschau erst nach 2,5 s, Lauftext ruht nach zwei Durchläufen, Sendetermin-Karte höchstens 4 s | `lib/custom/tv/tv_tuning.dart`, Hooks `// fork` in `home_screen.dart`, `marquee_text.dart`, `video_player_screen.dart` | Vorschau und Lauftext nur auf TV, die Karte überall |
| Fortschritt von Serien und Staffeln in Lila statt in der Akzentfarbe | `lib/custom/series_progress/`, Hooks `progressColorFor` in `media_card.dart`, `detail_poster_metadata.dart` und den Nouveau-Karten | Der Balken zählt dort gesehene Folgen, Filme und einzelne Folgen behalten die Akzentfarbe |
| Bildschirmschoner zeigt nie Vault-Inhalte | `lib/ui/screensaver/`, `lib/custom/hidden_vault/data/screensaver_scope.dart` | Doku §5.1 |
| Wiedergabe nach Shield-Standby an gleicher Folge und Stelle | `lib/playback/playback_lifecycle_handler.dart`, `packages/playback_core/lib/src/playback_manager.dart`, `video_player_screen.dart` | Auf TV ist allein der Lifecycle-Handler zuständig |
| Keine Volluntertitel bei deutschem Ton (Build-Flag) | `playback_manager.dart`, `lib/util/subtitle_track_logic.dart`, `media3_player_backend.dart` | Doku §9 |
| Weiterschauen lädt auch bei großen Katalogen zuverlässig | `home_view_model.dart`, `row_data_source.dart`, `jellyfin_items_api.dart` | Eine Anfrage mit 1 Minute Timeout, kein Abbruch mit Fallback |
| Silo: Sitzung und Einstellungen je Profil getrennt | `silo_token_storage.dart`, `plugin_sync_service.dart`, `moonbase_endpoint.dart`, `silo_session.dart` | |
| Nur ein sichtbarer Fokus bei Maus und D-Pad, Backspace im TV-Textfeld | `media_card.dart`, `grid_button_card.dart`, `packages/custom_tv_text_field_fork/` | |
| Fork-Releases | `.github/workflows/fork-android-release.yml`, `.github/fork-release` | Doku §9 |

Kommt ein Feature dazu oder fällt eins weg, diese Tabelle mitpflegen.

## Git

| Remote | Zweck |
|---|---|
| `origin` | `sNyteXx/Moonfin-Core`, unser Fork, **öffentlich** |
| `upstream` | `Moonfin-Client/Moonfin-Core`, nur lesen, Push ist gesperrt |

- Vor der Arbeit `git fetch --all` und `git branch -vv`: Der neueste eigene Stand kann
  auf einem lokalen, noch nicht gepushten Branch liegen statt auf `main`.
- Änderungen auf einem eigenen Branch, nicht direkt auf `main`.
- Commit, Push, Tag und PR nur auf ausdrücklichen Wunsch. PRs gehen an den Fork, nie an
  Upstream (`gh` immer mit `-R sNyteXx/Moonfin-Core`).
- Ein Push, der `.github/fork-release` ändert, oder ein Tag `fork-v*` veröffentlicht
  sofort ein Release.
- Keine Tokens, Zugangsdaten, echten Tags oder Bibliotheksnamen committen.

## Upstream-Update übernehmen

1. Lage ansehen, ohne etwas zu ändern:
   ```bash
   git fetch upstream --tags
   git rev-list --left-right --count HEAD...<Release-Tag>
   git merge-tree --write-tree --name-only --messages HEAD <Release-Tag> | grep ^CONFLICT
   ```
2. Ziel ist ein Release-Tag (z. B. `3.2.0`), nicht das laufende `upstream/main`, außer es
   wird anders gewünscht.
3. Eigener Branch `upgrade/moonfin-<version>`, dann `git merge <Release-Tag>`. Merge statt
   Rebase. Kein pauschales `-X ours` oder `-X theirs`: `ours` verwirft Upstream-Fixes,
   `theirs` unsere Features.
4. Konflikte einzeln lösen. Hook-Tabelle: Doku §11.
5. Auch konfliktfreie Dateien prüfen. Viele eigene Änderungen tragen **keine**
   `hidden-vault:`-Markierung. Alle von uns geänderten Upstream-Dateien:
   ```bash
   git diff --name-only --diff-filter=M "$(git merge-base HEAD upstream/main)" HEAD
   ```
6. Vault-Lecks suchen. Der Schutz hängt am gewrappten Client. Im Upstream-Diff achten auf:
   - neue Methoden in `ItemsApi`, `UserLibraryApi` oder `MediaServerClient`: im Decorator
     filtern, nicht nur durchreichen;
   - neue Zusatz-Interfaces und Typprüfungen (`api is …Api`, `client is …Client`): Der
     Decorator erfüllt sie nicht von selbst, die Funktion fällt dann still weg. Im Decorator
     gefiltert anbieten, Vorbild ist `getItemCollections` in `VisibilityItemsApi`;
     `onlineClientOf` nur für Zugriffe ohne Item-Listen;
   - Abfragen am Client vorbei: eigenes `Dio`, nativer Code, Widgets, Benachrichtigungen.
     Treffer aus `PluginSyncService` immer durch `HiddenVault.visiblePluginItems` schicken.
7. Tests wie unten, dann auf der Shield prüfen: Vault öffnen und sperren, Suche und Home
   ohne versteckte Inhalte, Standby während der Wiedergabe, deutscher Ton ohne
   Volluntertitel.

## Bauen und Testen

Auf diesem Rechner ist weder Flutter noch `clang` im PATH und als System-Java ist 21
aktiv. Das Projekt braucht Java 17, für Tests außerdem `clang` (kommt aus dem NDK). Die
Flutter-Version muss zu `FLUTTER_VERSION` in `.github/workflows/build.yml` passen:

```bash
export PATH="$HOME/tools/flutter-3.47.9/bin:$PATH:$HOME/Android/Sdk/ndk/28.2.13676358/toolchains/llvm/prebuilt/linux-x86_64/bin"
export JAVA_HOME="$HOME/.gradle/jdks/eclipse_adoptium-17-amd64-linux.2"
flutter pub get --enforce-lockfile
for p in custom_tv_text_field_fork design rar_fork server_core server_emby server_jellyfin server_plex playback_plex server_silo playback_silo; do (cd packages/$p && flutter pub get); done
```

Die Schleife ist nötig, sonst meldet der Analyzer tausende Scheinfehler in
`packages/*/test`. `pub get` schreibt außerdem `lib/l10n/app_localizations_*.dart` und
`packages/rar_fork/analysis_options.yaml` um. Diese Änderungen nicht mitcommitten.

```bash
# Analyzer: 0 "error" ist Pflicht, alte infos und warnings sind bekannt
for d in lib test packages; do dart analyze --no-fatal-warnings $d | grep ' error - ' & done; wait

scripts/ci/bundle_tests.py test/custom/hidden_vault/*_test.dart   # Vault, bei jeder Änderung
scripts/ci/bundle_tests.py                                        # ganze App-Suite, ca. 6 min
flutter test --dart-define=MOONFIN_GERMAN_AUDIO_SMART_SUBS=true test/playback test/util/playback_track_selection_test.dart
(cd packages/server_jellyfin && flutter test)                     # geändertes Paket
```

Meldet `bundle_tests.py` Fehler im Sammellauf, zählt der anschließende Einzellauf (Exit 0 =
bestanden). `flutter_tester` stürzt unter Last gelegentlich mit Segfault ab, danach kann der
Lauf ohne Ausgabe hängen: abbrechen und die betroffene Datei einzeln starten.

APK für die Shield: Befehl und Flags in Doku §9. Die installierte Variante heißt
`org.moonfin.androidtv.vault` und ist mit `~/.android/debug.keystore` signiert. Diesen
Keystore nie löschen oder neu erzeugen. Vor `adb install -r` Paketname, Versionscode und
Zertifikat vergleichen. **Nie deinstallieren**, das löscht lokale Einstellungen und PIN.

## Code

- Eigenes möglichst unter `lib/custom/` halten, Upstream-Dateien nur mit kleinen Hooks
  anfassen und diese markieren (`// hidden-vault:`). Das hält Merges klein.
- Vorhandenem Stil der Datei folgen, nicht projektweit formatieren.
- Übersetzungen in `lib/l10n/` nicht von Hand ändern (Weblate). Vault-Texte (EN/DE) stehen
  in `lib/custom/hidden_vault/ui/vault_strings.dart`.
- `lib/` läuft auf allen Geräten: D-Pad, Touch und Maus mitdenken.
- Tests nur mit erfundenen Daten. `tool/hidden_vault_smoke.dart` darf den echten Server
  lesen, nie schreiben.
- Lizenz ist GPL-3.0, Upstream-Hinweise bleiben erhalten.
