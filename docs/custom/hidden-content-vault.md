# Hidden Content Vault (Custom-Erweiterung dieses Forks)

> Fork-spezifische Erweiterung, bewusst so geschnitten, dass sie sich bei
> Upstream-Merges über wenige, markierte Hook-Zeilen pflegen lässt
> (`git grep "hidden-vault:"`).

## 1. Ziel

Beliebige Jellyfin-Serien/-Filme anhand **frei konfigurierbarer Jellyfin-Tags**
vollständig aus der normalen Moonfin-Oberfläche entfernen und nur in einem
PIN-geschützten, unsichtbar erreichbaren *Vault* zeigen.

* Tags sind **nicht** hart verdrahtet (`ecchi`, `private`, … sind nur Beispiele;
  ohne Konfiguration ist das Feature inaktiv und jeder Call geht unverändert
  durch).
* Matching ist **exakt und case-insensitive**: `Ecchi == ecchi`, aber
  `adult != adult animation`, `hidden != hidden gem`, `ecchi != super-ecchi`.
  Normalisierung nur für Vergleiche (trim, Whitespace-Läufe → ein Leerzeichen,
  lowercase); Anzeige behält die Server-Schreibweise.
* Mehrere Tags pro Library: **Hide if ANY tag matches**.
* Tags werden **pro Library** eines Vaults gespeichert, Identität ist die
  **Library-ID** (Umbenennen ändert nichts). Eine Library gehört zu höchstens
  einem Vault.
* Beliebig viele Vault-Gruppen über *eine* Implementierung, z. B.
  „Anime“ = Anime + Filme (Anime), „Serien/Filme“ = Serien + Filme.
* Zwei Visibility-Kontexte: **NORMAL** (Hidden immer raus) und **VAULT**
  (gezielt die Hidden-Inhalte eines Vaults). **Unlock schaltet nichts global
  frei.**

## 2. Einrichtung (Bedienung)

1. Einstellungen → *Über* → **auf „Version“ tippen**. Der Eintrag sieht aus
   wie immer (kein Pfeil, kein Hinweis auf ein Untermenü). Beim ersten Mal
   wird eine eigene 4-stellige PIN gesetzt (nicht Login-/Kids-Mode-PIN),
   danach wird sie (oder Fingerabdruck/Gesicht, §6.1) jedes Mal abgefragt.
2. Der private Bereich öffnet sich mit seinen Bereichen ganz oben: ein Tipp
   auf z. B. *Anime* führt direkt in dessen eigenes Home.
3. Darunter die Einrichtung: *Bereich hinzufügen* → Name, Bibliotheken (z. B.
   Anime + Filme (Anime)), pro Bibliothek *Versteckte Tags* (Mehrfachauswahl
   aus den tatsächlich vorhandenen Tags der Library, Filterfeld, plus *Tag
   manuell hinzufügen*). Die Tag-Liste baut nur die sichtbaren Zeilen, auch
   bei Hunderten Tags; der Filter greift, sobald das Tippen kurz pausiert,
   und ein angehakter Tag bleibt an seinem Platz (der Fokus springt nicht).
4. *Speichern* – der Hidden-Index wird gebaut (1 Request je Library), alle
   normalen Screens laden gefiltert neu.

Im Startbildschirm gibt es keinen Einstieg und keine Geste; alle Kacheln
verhalten sich wie im Original.

Im **Vault-Home** steht als erste Reihe eine eigene, mit der Fernbedienung
bedienbare **Bibliotheksnavigation**. Jede konfigurierte Bibliothek mit
Versteck-Regeln hat eine Kachel, die direkt ihr vollständiges, seitenweise
geladenes Vault-Raster öffnet – unabhängig davon, ob ihre Vorschau-Reihe
Treffer liefert. Das gilt auch, wenn *Gesehene ausblenden* alle Treffer
entfernt. Ein leeres Raster erklärt den Filterzustand; schlagen Abfragen
fehl, erscheint im Vault-Home eine Warnung mit **Erneut versuchen** statt
eines stillen Verschwindens der betreffenden Reihe. Einzelne fehlgeschlagene
Raster-Folgeseiten sind ebenfalls wiederholbar.

Abschnitt *Anzeige* (wird mit der Config synchronisiert):

* **Gesehene ausblenden** (Default aus): Raster, Bibliotheks-Reihen,
  *Zuletzt hinzugefügt* und die Suche im privaten Bereich fragen den Server
  mit `Filters=IsUnplayed` ab. Paging bleibt exakt, es werden weniger Daten
  übertragen. *Weiterschauen* und *Als Nächstes* sind ohnehin ungesehen.

Abschnitt *Dieses Gerät* (gilt nur für das aktuelle Gerät):

* **Mit anderen Geräten synchronisieren** (Default an, §6.2)
* **Fingerabdruck/Gesicht statt PIN** (Default aus; nur auf Handy/Tablet mit
  eingerichteter Biometrie sichtbar, Einschalten verlangt eine erfolgreiche
  biometrische Bestätigung)

## 3. Architektur

Alles Custom liegt unter `lib/custom/hidden_vault/`, Tests unter
`test/custom/hidden_vault/`, das Smoke-Tool unter `tool/`.

```
lib/custom/hidden_vault/
  hidden_vault.dart                 Fassade: alle Hooks für Upstream-Code
  model/
    tag_match.dart                  normalizeTag(), extractTags() (Tags / Emby TagItems)
    vault_config.dart               VaultConfig / VaultDefinition / VaultLibrary / VaultSettings
    hidden_tag_policy.dart          Library-ID -> (Vault, Tag-Set); exaktes Matching
  data/
    vault_store.dart                VaultScope (Server+User), Storage-Keys
    hidden_content_index.dart       Hidden-Index + Builder + kompakter Codec
    item_tag_resolver.dart          gebündelte Tag-Lookups (Coalescing, In-Flight-Dedupe)
    hidden_content_service.dart     pro Server+User: Config, Policy, Index, Verdicts
    hidden_content_registry.dart    Scope -> Service (auch im Background-Isolate)
    visibility_items_api.dart       ItemsApi-Decorator = zentraler Leak-Schutz
    visibility_media_server_client.dart  Client-Wrapper (Items/UserLibrary/InstantMix)
    virtual_pager.dart              virtuelles Paging + begrenztes Nachladen
    vault_repository.dart           VAULT-Kontext-Queries
    vault_config_sync.dart          Config-Sync über Jellyfin-DisplayPreferences
  session/vault_session.dart        In-Memory-Unlock, Timeout, Lock-on-leave, Auto-Lock
  gate/hidden_content_gate.dart     Playback-Gate (+ Detail via Refusal)
  ui/                               Vault-Home/-Grid/-Suche, Settings, Zugriff, Strings
  ui/widgets/vault_card_metrics.dart  Kartenmaße wie im Home (Postergröße, Skalierung, Fokus)
  ui/widgets/vault_item_card.dart   MediaCard + Kontextmenü, Raster für Bibliothek/Suche

packages/vault_biometrics/          lokales Plugin: BiometricPrompt (Android) / LAContext (iOS)
```

### 3.1 Warum ein `ItemsApi`-Decorator

Die Analyse ergab: der vorhandene Blocked-Ratings-Filter (`withoutBlockedItems`)
wird an rund einem Dutzend Stellen umgangen (Screensaver, Shuffle,
Genre-Artwork, Android Auto/CarPlay, Detail-Next-Up, Buch-Serien, Downloads,
Server-Remote-Play …). Für „kein Leak“ reicht Filtern an Einzelstellen nicht.

Moonfin hat die passende Naht bereits: `MediaServerClient` ist ein Interface
und `ConnectivityAwareMediaServerClient` wickelt den echten Client schon ein.
Der Vault fügt eine Schicht hinzu:

```
VisibilityMediaServerClient              NEU: filtert Item-Listen (NORMAL-Kontext)
  └─ ConnectivityAwareMediaServerClient  Upstream: online/offline Routing
       └─ Jellyfin/Emby-Client           Upstream
```

Gewrappt wird in `MediaServerClientFactory._createClient` und
`setActiveServerClient`, also für **jeden** Client: aktiver Client,
Multi-Server, Playback-Resolver und die Background-Engines (Watch Next,
Launcher-Channels, Auto-Download). Damit laufen alle ~100 Item-Abfragen
(Home, Continue Watching, Next Up, Latest, Recently Released, Empfehlungen,
Moonfin Recommends, Media Bar, Suche, Library-Grids, Genres, Studios,
Favoriten, Collections, Similar, Filmografie, Screensaver, Android-TV-Channels
und Watch Next, Top Shelf, Shuffle, Android Auto, Playback-Queues,
Server-Remote-Play) durch dieselbe Prüfung – auch künftige Upstream-Features.
Offline-Listen aus dem Download-Katalog werden ebenso gefiltert.

`withoutBlockedItems` / `BlockedContentGate` bleiben unverändert; an den Gates
werden beide Regeln kombiniert. Ein großer „ContentVisibilityPolicy“-Umbau
wurde bewusst vermieden (Merge-Freundlichkeit).

## 4. Datenfluss

### 4.1 Hidden-Index

Jellyfin-DTOs enthalten **keine** Library-ID. Ein reiner Tag-Vergleich könnte
die Scope-Regel („Anime-Tags betreffen die Serien-Library nicht“) daher nicht
einhalten. Der Service baut stattdessen pro konfigurierter Library **eine**
serverseitige Query:

```
GET /Users/{u}/Items?ParentId=<libraryId>&Recursive=true&Tags=<t1>|<t2>
    &Fields=Tags&SortBy=SortName&ImageTypeLimit=0&EnableTotalRecordCount=true&Limit=1000
```

Verifiziert im Jellyfin-Quellcode (master, Commit `305a964`, 2026-10-01;
`BaseItemRepository.TranslateQuery.cs`, `ItemsController.cs`,
`StringExtensions.GetCleanValue`):

* `Tags` ist pipe-getrennt und hat **OR-Semantik**
  (`ItemValues.Any(CleanValue ∈ tags)`) → eine Query je Library genügt.
* Der Server vergleicht `GetCleanValue` (Diakritika weg, lowercase,
  Satzzeichen → Leerzeichen). Das ist lockerer als exakt (z. B. `Ecchi!`
  matcht `ecchi`) → der Client **validiert jedes Ergebnis exakt** über das
  `Tags`-Feld und verwirft Abweichungen.
* `Ids` + `ParentId` + `Recursive` werden über TopParentIds geschnitten (AND).
  Wird nicht benötigt, nur dokumentiert.

Direkt gegen Tower konnte aus der Cloud-Umgebung nicht getestet werden →
`tool/hidden_vault_smoke.dart` (§9) prüft genau diese Punkte read-only am
echten Server.

Ergebnis: `Map<ItemId, (vaultId, libraryId, type)>` (bei ~150 Ecchi-Serien
wenige KB), persistiert pro Server+User mit Config-Fingerprint. App-Start:
persistierter Index sofort nutzbar, Hintergrund-Refresh wenn älter als
10 min. Nur wenn gar kein Index existiert, wird einmalig auf den Build
gewartet (schlägt er fehl: tag-basierter Fallback, der eher zu viel als zu
wenig versteckt).

### 4.2 Normal-Filter (synchron, O(1) pro Item)

```
hidden(item) =
     item.Id / SeriesId / SeasonId / AlbumId ∈ Index    (Episoden erben von der Serie)
  ∨  BoxSet/Playlist mit eigenem passendem Tag            (keiner Library zugeordnet)
  ∨  Verdacht, solange unbestätigt (4.3)
```

### 4.3 Aktualität ohne N+1

* **Eigene Tags** kommen im normalen Request mit: der Decorator hängt `Tags`
  an vorhandene `Fields` (bzw. an die Detail-Felder bei `getItem`) – nur wenn
  ein Vault aktiv ist. Kein separater Request.
* Matcht ein Tag, das Item ist aber nicht im Index → **Verdacht**: bleibt
  versteckt, ein Index-Rebuild (Single-Flight) entscheidet exakt. Liegt es
  außerhalb jeder Vault-Library, wird es als `outOfScope` gemerkt und
  persistiert – kostet also einmal.
* **Episoden/Staffeln**, deren Serie weder im Index noch im Prüf-Cache ist,
  werden pro Response **gesammelt** und mit **einem** Batch
  `getItems(ids: [...], fields: Tags)` aufgelöst (Chunk 100, Coalescing im
  selben Event-Loop-Tick, In-Flight-Dedupe, Cache 12 h, persistiert).
  20 Episoden aus 3 Serien → **1** Request (Test).
* `SeriesId`-Lookups pro Episode gibt es nicht (`getItem` wird nie pro Episode
  gerufen; Test zählt 0).

### 4.4 Paging / dünne Rows

Der Decorator arbeitet mit **virtuellen Offsets**: Aufrufer sehen eine Liste,
in der Hidden-Items nie existierten. Pro Query-Signatur werden Checkpoints
`sichtbarer Offset → Server-Offset` gemerkt, sodass bestehende Paging-Logik
(Library-Grid, Favoriten, Home-`loadMore`, Collections) **ohne Änderung**
korrekt weiterpaged – ohne Duplikate oder Lücken (Test über 60 Items mit
jedem dritten versteckt).

Begrenztes adaptives Nachladen: fehlen nach dem Filtern Items, liest der
Decorator weiter, bis die Page voll ist bzw. eine „volle Row“
(min(Limit, 24)) erreicht ist, der Server nichts mehr liefert oder das Budget
(max. 3 Zusatz-Requests, wachsende Page-Größe, Cap 200) erschöpft ist.
`TotalRecordCount` wird um bereits gesehene Hidden-Items reduziert.
Ohne Hidden-Treffer: **0** Zusatz-Requests.

## 5. Visibility-Kontexte

| Kontext | Wer | Ergebnis |
|---|---|---|
| NORMAL | jede Item-Liste über die App-Clients | Hidden immer entfernt – auch bei entsperrtem/geöffnetem Vault |
| VAULT (explizit) | `VaultRepository` (nur Vault-Screens) | ausschließlich Hidden-Inhalte des Vaults; Library-Listen serverseitig `ParentId=<lib>&Tags=…` + exakte Validierung; Resume/Next Up/Episodensuche über den Index |
| VAULT (item-spezifisch) | `getItem(id)`, `getSeasons(S)`, `getEpisodes(S)`, NextUp(`seriesId`), `getItems(ids)`, Similar, Extras, InstantMix | Inhalte eines Vaults nur, wenn genau dieser Vault **entsperrt UND betreten** ist |

### 5.1 Vault-Home

Aufgebaut wie der Startbildschirm, aus dessen öffentlichen Bausteinen:

* Vollbild-Backdrop des fokussierten Titels (`FullscreenBackdropSwitcher`)
  mit derselben Abdunklung. Der Backdrop gehört dem Vault-Screen selbst,
  nicht dem globalen `BackgroundService`, und verschwindet mit ihm.
* `InfoArea` oben: Titel/Logo, Metadaten, Bewertungen, Beschreibung des
  fokussierten Titels (kurz entprellt, damit schnelles Scrollen nicht
  flackert).
* Reihen als `LockedFocusRow` mit `MediaCard`: dieselbe Fokus-Führung,
  Fokus-Vergrößerung und Größe wie im Home (`VaultCardMetrics`: Postergröße,
  UI-Skalierung, TV-Faktor 0,8). Über den Karten bleibt Platz für die
  Vergrößerung; vorher wurden fokussierte Karten oben abgeschnitten.
* Bei vorhandenen Postern startet der Fokus auf der Vault-Media-Bar.
  Links/Rechts wechselt den Titel, OK öffnet die Details. Hoch führt zur
  Suche, Runter zu den Reihen bzw. zur Wiederholung nach einem Ladefehler.
  Ohne passende Titel bleiben Bibliothekszugänge und Suche erreichbar.
* Lang drücken / Menütaste: das Kontextmenü des Home (als gesehen markieren,
  aus *Weiterschauen* ausblenden, …). Danach werden die Reihen neu gelesen,
  ohne dass die alten vorher verschwinden.
* Bibliotheks-Raster und Suche nutzen dieselben Karten und Maße.

Die Media Bar nutzt nur die bereits geladenen Vault-Reihen und die
Anzeige-Widgets von Home, nicht dessen Datenquelle oder Trailer-Player.
Der automatische Wechsel folgt dem eingestellten Intervall und pausiert,
wenn die Leiste den Fokus verliert oder die Route nicht mehr aktiv ist.
Banner und Karten verwenden nur eigene Bilder des jeweiligen Titels. Ein
Verweis auf eine Serie oder einen übergeordneten Titel reicht nicht aus:
Das Bild könnte aus einem anderen, gesperrten Vault stammen. Bei einem
Titel ohne Bild und beim Sperren verschwindet der bisherige Hintergrund.

Der **Moonfin-Bildschirmschoner** bleibt auch im geöffneten Vault öffentlich.
`ScreensaverScope` bindet eine Diashow an den gefilterten Client, das Konto,
das Profil und den Stand der Regeln und des Index. Bei aktiven Regeln sind
nur eigene Bilder sichtbarer Titel erlaubt: `ParentBackdropItemId` kann auf
ein anderes, ungeprüftes Medium zeigen. Nach einer Änderung verwirft die
Ansicht auch vorgeladene und gerade überblendende Bilder. Der separate
Android-Systembildschirmschoner wird nicht verändert.

Globale Listen erhalten **nie** eine Ausnahme. Der Vault-Kontext ist reiner
In-Memory-Session-State; Routen (`/vault/<id>`) sind über den Router-Redirect
an diesen State gebunden. Ein Deep Link / eine Push-Route auf `/vault/...`
landet im gesperrten Zustand auf Home; Kids Mode sperrt den Vault komplett.

## 6. Unlock-Flow & Session

1. Einstellungen → Über → Tipp auf *Version* (`VaultSettingsEntry.open`).
   Der Eintrag hatte upstream schon `trailing: SizedBox.shrink()` und ein
   leeres `onTap`; nur das `onTap` ist ersetzt.
2. `VaultAccess.verify`: ist auf diesem Gerät Biometrie eingeschaltet und
   verfügbar, zuerst der System-Dialog (§6.1); Abbrechen oder Fehlschlag
   führt zur PIN. Sonst direkt `PinEntryDialog` mit
   `PinCodeUtil.vault(store, scope)`: eigener Namespace, pro Server+User,
   SHA-256 mit Scope-Salt, Lockout wie Kids Mode (5 freie Versuche, dann
   30 s steigend bis 15 min).
3. Erfolg → privater Bereich mit den Bereichen oben. Tipp auf einen Bereich
   → `VaultSessionController.unlock()` (nur Speicher) → `/vault/<id>`. Die
   PIN gilt für diesen einen Bereich; die anderen bleiben gesperrt.

Die frühere 5-s-Halte-Geste auf Startbildschirm-Kacheln ist entfernt: sie
war auf echten Geräten nicht verlässlich, und ohne sie bleiben
`home_screen.dart`, `LockedFocusRow` und `key_event_utils.dart` unverändert.

Auto-Lock: App-Neustart/Kill (nichts persistiert), Logout, User-/Serverwechsel
(`UserRepository.currentUserStream`), `AppLifecycleState.detached`,
Hintergrund länger als der Timeout, Inaktivität (5/15/30/60 min, Default 15;
laufende Vault-Wiedergabe zählt als Aktivität), *Beim Verlassen sperren*
(Default an). Beim Lock: alle Vault-Routen und darüberliegende Detail/Player-
Seiten werden per `go(home)` verlassen, das Vault-Repository verworfen, der
globale Backdrop geleert.

### 6.1 Biometrie (Handy/Tablet)

* Eigenes lokales Plugin `packages/vault_biometrics` statt `local_auth`:
  `MainActivity` erbt von `AudioServiceActivity`, `local_auth` verlangt eine
  `FragmentActivity`. Das Plugin nutzt das Framework-`BiometricPrompt`
  (Android 10+/API 29, `BIOMETRIC_STRONG` ab API 30) bzw. `LAContext`
  (iOS, `NSFaceIDUsageDescription` in `Info.plist`). Keine Änderung an
  `MainActivity`.
* **TV nie**: `UI_MODE_TYPE_TELEVISION` meldet „nicht verfügbar“, die
  Einstellung wird dort gar nicht angezeigt.
* Opt-in **pro Gerät** (`VaultDeviceSettings`, nie synchronisiert). Die PIN
  bleibt immer gültig und ist Pflicht-Fallback; ohne PIN keine Biometrie.
* Biometrie ersetzt nur die PIN-Eingabe. Unlock-Zustand, Timeout und
  Auto-Lock sind identisch.
* Fehlt das Plugin (Desktop, Tests): `MissingPluginException` → „nicht
  verfügbar“ → PIN.

### 6.2 Sync zwischen Geräten

Das Moonbase-Plugin wurde geprüft (read-only): `MoonfinSettingsProfile` ist
ein fest typisiertes Schema ohne `JsonExtensionData`, unbekannte Felder werden
beim Speichern verworfen. Ohne Änderung am Plugin kann es die Vault-Config
nicht tragen.

Stattdessen: Jellyfins eigene **DisplayPreferences pro User**
(`id=moonfin-hidden-vault`, `client=moonfin`, CustomPref `config`), dasselbe
Muster, das Moonfin bereits für Library-Bildtypen nutzt. Kein Plugin nötig,
erreicht jedes Gerät mit demselben Jellyfin-User; Library-IDs sind
serverweit gleich.

* **Synchronisiert:** Vaults, Libraries (IDs), Tags,
  Session-Einstellungen (Timeout, Beim Verlassen sperren).
* **Nie synchronisiert:** PIN (pro Gerät), Hidden-Index, Prüf-Cache,
  Unlock-Zustand, Geräte-Einstellungen (Sync an/aus, Biometrie).
* **Last-Writer-Wins** über `updatedAt` (beim Speichern gesetzt). Pull einmal
  pro App-Sitzung in `ensureSynced()`; die ersten Listen warten darauf
  höchstens `syncWait` = 2 s, danach wird mit der lokalen Config gefiltert
  und eine später eintreffende neuere Config sofort angewendet. Push nach
  jedem Speichern; scheitert er (offline), wird beim nächsten Sync
  nachgeschoben, wenn die lokale Kopie neuer ist.
* Sync aus: kein Request an die DisplayPreferences. Wieder einschalten
  synchronisiert sofort.
* Ein neues Gerät übernimmt damit die Regeln, der Bereich bleibt aber
  zu, bis auf diesem Gerät eine PIN gesetzt wurde (Einstellungen → Über →
  *Version*).
* Schreibt nur in die DisplayPreferences des angemeldeten Users (dieselbe
  API, die jeder Client für Ansichtseinstellungen nutzt); keine Metadaten,
  keine Libraries, keine Server-Konfiguration.

## 7. Gates

* **Detail:** `getItem` eines Hidden-Items außerhalb des geöffneten Vaults
  liefert eine neutrale 404-artige `HiddenContentRefusal`; das Detail-
  ViewModel zeigt den bestehenden neutralen Blocked-Zustand („This isn't
  available“) – Moonfin rendert vor dem Load nur ein Skeleton, d. h. weder
  Titel noch Artwork erscheinen. Gilt für Deep Links (`moonfin://item`,
  `moonfin://play`), Watch Next, Top Shelf, Push-Routen, Remote-Control.
* **Playback:** `PlaybackManager.setContentRefusal` kombiniert Hidden-Gate und
  Blocked-Ratings-Gate (Queue-Filter synchron, Play-Refusal autoritativ).
  Mischqueues werden gefiltert; im betretenen Vault ist dessen Inhalt erlaubt,
  der andere Vault bleibt zu.

## 8. Cache-Strategie

* Home-Row-Cache-Key enthält `hv:<Config-Fingerprint>`; hydrierte Rows werden
  zusätzlich gegen den aktuellen Index gefiltert (Index kann gewachsen sein).
* Bei Regeländerung / wachsendem Hidden-Set genau **ein** Neuladen der
  normalen Screens: Recommendation-Caches leeren, Media Bar `force`, Home über
  `homeRefreshBus` – keine globale Cache-Löschung.
* Der Fingerprint hängt nur an Vault-IDs, Library-IDs und normalisierten Tags;
  Namen und Session-Einstellungen invalidieren nichts.
* Vault-Daten nur im `VaultRepository` der aktuellen Vault-Sitzung
  (In-Memory, pro Visit); kein Disk-Cache für Vault-Inhalte.
* Persistiert pro Server+User: Config, Index, Prüf-Cache (`outOfScope`,
  Tag-Checks). Nie ein Unlock-Zustand (Test prüft die Keys).
* Downloads-Listen filtern Hidden-Inhalte (Dateien bleiben auf dem Gerät).

## 9. Tests & Messungen

```
flutter test test/custom/hidden_vault/     # 131 Tests (Moonfin 3.1.0)
flutter test                               # gesamte Suite
```

Abgedeckt u. a.: exaktes Matching (`ecchi` vs `Ecchi`/`ECCHI`, nicht
`ecchi comedy`/`super-ecchi`; `adult` vs `adult animation`; `hidden` vs
`hidden gem`), Multi-Tag (ANY), Library-Scope, Episode-Vererbung,
Batch-Resolution, Home (Latest/Resume/Next Up/Recommendations/Similar), Suche
normal vs. Vault, Detail-Gate, Playback-Gate inkl. Mischqueue, Vault zeigt nur
eigenen Scope, Unlock lässt Normal-Home gefiltert, Cache nach
Config-Änderung, virtuelles Paging, Read-Ahead-Budget, Einstieg über
*Version* (PIN → Bereichsliste → Vault-Home, falsche PIN, Deep Link ohne
PIN), Session
(Timeout, Lock on leave, Kontowechsel, Lifecycle), PIN-Namespace, Biometrie
(Default aus, Erfolg ohne PIN, Abbruch/nicht verfügbar → PIN), Sync
(TV → Handy, nur Regeln im Payload, LWW in beide Richtungen, Offline-Speichern,
Sync aus, langsamer Server ≤ 2 s).

Request-Zählung mit Bestand in echter Größe (Anime 793 Serien / 23.548
Episoden, Filme (Anime) 417, Serien 795 / 18.998, Filme 2.843; ~150 Serien
„Ecchi“), Home über die echte `RowDataSource`
(`test/custom/hidden_vault/performance_test.dart`):

| Szenario | Requests | davon Tag-Lookups |
|---|---|---|
| Home, Vault aus | 8 | 0 |
| Index-Build (Speichern / erster Start) | 2 (1 je Library) | 0 |
| Home, Vault an, erster Start | 13 | 2 |
| Home, Vault an, warm | 11 | 0 |
| Home, Vault an, nächster App-Start | 11 | 0 |
| Anime öffnen (3 Pages à 48) | 3 | 0 |
| Serien öffnen (3 Pages à 48) | 3 | 0 |
| Next Up | 2 | 0 |
| Suche | 1 | 0 |

Die +3 im warmen Home sind das gewünschte begrenzte Auffüllen von Rows, die
durch das Filtern Items verloren haben (Resume, Next Up, Anime-Filme-Latest).
Kein vollständiges Vorladen von Libraries/Episoden, keine Requests pro
Episode. Filterkosten: Hash-Lookups pro Item; die Rows rendern sofort aus
dem persistierten Index.

Vault-Kontext, gleicher Katalog, Vault „Anime“ (Anime + Filme (Anime)):

| Szenario | Requests | Items übertragen | Items angezeigt |
|---|---|---|---|
| Vault-Home, alle Rows | 7 | 131 | 85 |
| Vault-Home erneut (gleicher Besuch) | 0 | 0 | 85 |
| Anime-Raster, 3 Pages à 48 | 3 | 144 | 144 |
| Vault-Suche | 3 | 62 | 32 |

Das Raster und die Titelsuche filtern serverseitig über `Tags`, es werden
also nur versteckte Titel übertragen. Weiterschauen, Als Nächstes und die
Episodensuche kennen keinen Tag-Filter für Episoden (die Tags hängen an der
Serie). Sie holen deshalb pro Library ein begrenztes Fenster und behalten
nur, was der Index diesem Vault zuordnet. Das ist ein Request pro Library,
ohne Lookups pro Item.

Smoke-Test gegen den echten Server (nur GET, ändert nichts):

```
dart run tool/hidden_vault_smoke.dart --server http://tower:8096 \
  --token <Access-Token> --user <User-ID> \
  --rule 0c419071-40d8-02bb-5843-0fed7e2cd79e=ecchi \
  --rule b72a4b60-0ac4-8fda-a566-40e70b65fd05=ecchi
```

Gibt pro Library aus: Treffer je Tag, OR-Semantik-Check bei mehreren Tags,
Kosten des Index-Builds, durch exaktes Matching verworfene Server-Treffer,
gleiche Tags außerhalb der Library (bleiben sichtbar) und wie viele Next-Up-
Episoden über ihre Serie gefiltert würden. Die IDs oben sind nur die
Entwicklungsreferenz und stehen nirgends im Code.

Android: Für Moonfin 3.2.0 wird lokal Flutter 3.47.9 verwendet, wie in der CI. Der Android-Build
läuft auf UbuntuDev mit **Java 17** wie im GitHub-Release-Workflow. Java 21
verursacht mit `file_picker` einen JVM-Target-Konflikt (Java 17 vs. Kotlin 21).
`./build-android.sh` baut eine gemeinsame APK für TV, Handy und Tablet.

Für ein **In-Place-Update der bereits installierten Shield-Testvariante**
`org.moonfin.androidtv.vault` muss zusätzlich die bisherige Paketkennung
beibehalten werden:

```bash
MOONFIN_TEST_ID_SUFFIX=.vault flutter build apk --release \
  --flavor mobile --target-platform android-arm64 \
  --dart-define=MOONFIN_FORCE_TV=true \
  --dart-define=MOONFIN_GERMAN_AUDIO_SMART_SUBS=true \
  --dart-define=DISTRIBUTION_CHANNEL=apk
```

Ergebnis: `build/app/outputs/flutter-apk/app-mobile-release.apk`. Nach Tests
den Release-Build mit Pub ausführen, damit Flutter die Plugin-Registrierung
für den Release neu erzeugt. Die Testversion erzwingt die TV-Oberfläche.
`MOONFIN_GERMAN_AUDIO_SMART_SUBS` ist standardmäßig aus. In diesem Build
unterdrückt es bei ausgewähltem deutschem Ton automatische Volluntertitel.
Deutsche Forced-Spuren und manuelle Entscheidungen (auch „Aus“) bleiben
möglich. Eine lediglich verfügbare deutsche Tonspur genügt nicht. Das Flag
ändert keine Kontoeinstellungen auf dem Server.

Unbedingt vor `adb install -r` die `applicationId`, den Versionscode und das
Signierzertifikat der APK mit dem vorhandenen Paket vergleichen. Derselbe
Debug-Keystore (oder ein dauerhaft hinterlegter Release-Keystore) ist nötig;
**nicht deinstallieren**, denn das würde die lokalen Einstellungen und
gegebenenfalls Spielstände löschen. Die normale Moonfin-App
`org.moonfin.androidtv` bleibt von diesem Testvarianten-Update unberührt.

iOS: nach dem Pull `pod install` (neues lokales Plugin); der Swift-Teil ist
hier nicht kompiliert.

Fork-Releases: `.github/workflows/fork-android-release.yml` veröffentlicht
die gemeinsame APK **ohne** `.vault` als Pre-Release. Auslöser ist ein Push,
der `.github/fork-release` ändert (eine Zeile mit dem Tag, z. B.
`fork-v3.1.0-vault.1`), ein gepushter Tag `fork-v*` oder ein manueller Lauf.
Das Upstream-Tag-Muster (`1.2.3`) startet dabei nicht den Build aller
Plattformen. Auf einem Fork müssen die Actions einmal im Tab *Actions*
aktiviert werden. Ohne die
Secrets `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_TYPE`,
`ANDROID_STORE_PASSWORD`, `ANDROID_KEY_ALIAS` und `ANDROID_KEY_PASSWORD` ist
die APK debug-signiert, mit wechselndem Schlüssel pro Build.

## 10. Bekannte Grenzen

* Schlägt ein zusätzlicher Tag-Lookup fehl, läuft er in ein Timeout oder
  fehlen die angefragten Tag-Daten, bleiben nur die betroffenen ungeklärten
  Items vorläufig verborgen. Bekannte sichtbare Inhalte bleiben sichtbar.
  Der nächste Aufruf versucht die Prüfung erneut; ein Fehler wird nie als
  „keine passenden Tags“ gespeichert und erlaubt auch keinen Detail- oder
  Playback-Zugriff. Cache-, Download- und Queue-Filter halten auch noch
  ungeklärte Prüfungen zurück, einschließlich nach einem Neustart. Ein
  erfolgreiches Ergebnis hebt diese vorläufige Sperre auf. Alte Tag-Prüfcaches
  werden einmalig verworfen, weil frühere Versionen fehlende Metadaten als
  leere Tags speichern konnten.
  Bei Downloads bleiben bekannte sichere Film-Tags und gültige Serienprüfungen
  nutzbar; ungeklärte oder abgelaufene Serienprüfungen brauchen eine erneute
  Online-Prüfung. Ein erneuter Play-Aufruf prüft den ausgewählten Eintrag,
  bevor Queue oder Wiedergabe freigegeben werden.
* Ein nach dem letzten Index-Refresh neu getaggtes Item wird über eigene Tags
  bzw. den Serien-Batch sofort erkannt; Endpunkte ohne `Fields` (z. B.
  Similar) verlassen sich bis zum nächsten Refresh (≤ 10 min, plus
  App-Start) auf den Index. Playlist-Items unterstützen seit 3.1 `Fields`
  und werden mit angeforderten `Tags` geprüft. Die Sammlungen eines Titels
  (`getItemCollections`, ab Jellyfin 12) kommen seit 3.2 in einer Abfrage und
  laufen durch denselben Filter. Bei mehrteiligen Filmen prüft
  der Decorator zusätzlich den Elternfilm, bevor er `AdditionalParts` lädt.
* Collections (BoxSets) sitzen in keiner Library: sie verschwinden nur mit
  eigenem konfiguriertem Tag; ihr Inhalt wird immer gefiltert.
* Seerr/TMDB/IMDb-Rows zeigen externe Katalogdaten (keine lokalen Items) und
  werden nicht gefiltert; im Vault gibt es sie nicht. Ausnahme sind Seerrs
  *Ähnlich* und *Empfehlungen* auf Detailseiten sowie *Weil du gesehen hast*
  mit Online-Quelle: Nennt Seerr dort das Bibliotheks-Item eines Titels, wird
  es geprüft (`visibleSeerrTitles`). Kennt Seerr die Verknüpfung nicht, bleibt
  der Titel als externer Vorschlag stehen.
* Das Moonfin-Server-Plugin wird mit eigenem `Dio` gefragt, also am
  gefilterten Client vorbei, und kennt den Vault nicht. *Ähnlich*, *Weil du
  gesehen hast*, Smart Search und die Saison-Row laufen deshalb durch
  `HiddenVault.visiblePluginItems`. Die Karten tragen keine Tags, das kostet
  pro neuem Schwung einen Tag-Lookup. Episodenkarten ohne `SeriesId` werden
  dafür nachgeschlagen; was sich nicht zuordnen lässt, bleibt verborgen.
* Downloads: Hidden-Inhalte verschwinden aus den Listen, Dateien bleiben. Ein
  im Vault eingerichteter Auto-Download zeigt seine Download-Benachrichtigung.
* Jellyfin selbst (Dashboard „Now playing“, andere Clients) ist außerhalb des
  Scopes.
* Biometrie gibt es erst ab Android 10; ältere Handys nutzen die PIN.
* Vault-*Weiterschauen* und *Als Nächstes* lesen pro Library die 60
  jüngsten Einträge, die Episodensuche 40 Treffer. Wer in derselben Library
  sehr viele normale Titel angefangen hat, sieht ältere Vault-Einträge dort
  erst wieder, wenn sie neuer sind als diese.
* Sync ist Last-Writer-Wins auf die ganze Config: wer auf zwei Geräten
  gleichzeitig offline ändert, behält die zuletzt gespeicherte Fassung.
* Admin-Metadaten-Editor öffnet Hidden-Items nur aus dem Vault heraus.
* Sind zusätzliche Bewertungen (MDBList) eingeschaltet, fragt der
  Info-Bereich sie wie im Home auch für fokussierte Vault-Titel ab.

## 11. Upstream-Merge-Hinweise

Alle Upstream-Berührungen sind mit `// hidden-vault:` markiert. Bei Konflikten
diese Zeilen wieder einsetzen:

| Datei | Hook |
|---|---|
| `lib/data/services/media_server_client_factory.dart` | Client wrappen / unwrappen |
| `lib/auth/services/silo_token_storage.dart`, `lib/data/services/download_service.dart` | Serverfunktionen über `onlineClientOf` auflösen, Listen weiterhin über den gefilterten Client laden |
| `lib/di/modules/server_module.dart` | aktiven Client wrappen |
| `lib/di/modules/playback_module.dart` | Content-Refusal kombinieren |
| `lib/di/modules/app_module.dart` | `HiddenVault.initForeground()` |
| `lib/ui/navigation/app_router.dart` | Vault-Routen + Redirect |
| `lib/data/viewmodels/item_detail_view_model.dart` | Refusal → blocked; Plugin-Treffer in *Ähnlich* filtern; `relatedFilter` für Seerr setzen |
| `lib/data/viewmodels/seerr_media_detail_view_model.dart` | `relatedFilter` auf *Ähnlich*/*Empfehlungen* anwenden |
| `lib/data/services/row_data_source.dart` | *Weil du gesehen hast*: Plugin- und Seerr-Treffer filtern |
| `lib/data/viewmodels/search_view_model.dart` | Smart-Search-Treffer filtern |
| `lib/ui/screens/home/home_view_model.dart` | Cache-Key-Token + Hydrate-Filter; Saison-Row filtern |
| `lib/ui/screensaver/screensaver_content_service.dart`, `screensaver_view.dart` | Öffentliche Bilder prüfen und veraltete Diashow verwerfen |
| `lib/util/pin_code_util.dart` | `PinCodeUtil.vault` |
| `lib/data/providers/offline_providers.dart` | Downloads-Listen filtern |
| `lib/ui/screens/settings/settings_side_panel.dart` + `panel/about_category_screen.dart` | Einstieg über *Version* |
| `pubspec.yaml` | lokales Plugin `vault_biometrics` |
| `ios/Runner/Info.plist` | `NSFaceIDUsageDescription` |

Strings liegen in `lib/custom/hidden_vault/ui/vault_strings.dart` (EN/DE)
statt in den ARB-Dateien, damit Weblate-Commits nie mit dem Fork kollidieren.
