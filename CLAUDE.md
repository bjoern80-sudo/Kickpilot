# Kickpilot (Kickbase-Begleiter für macOS) – Projektnotizen für Claude

Native SwiftUI-App (macOS 13+, Swift Package, keine Fremdabhängigkeiten) für das
Bundesliga-Fantasy-Spiel Kickbase. Die API-Logik stammt aus behretv/kickbase-mcp
(geprüfter Stand: Commit 13832cb).

## Bauen & Starten
- Bauen: `swift build` (schnell, zum Prüfen) bzw. `./build.sh` (Release + Kickpilot.app)
- Starten: `open Kickpilot.app`
- Nach jeder Änderung bauen und Fehler beheben, bevor du fertig meldest.

## Aufbau (Sources/KickbaseMac)
- `KickbaseAPI.swift` – actor, alle HTTP-Aufrufe an https://api.kickbase.com (v4).
  Auth: POST /v4/user/login → `tkn` als Cookie `kkstrauth`.
- `Models.swift` – Player, Manager, League, Offer, … + JSON-Helfer `J`
- `AppState.swift` – @MainActor ObservableObject, lädt Daten, hält Caches
- `*View(s).swift` – SwiftUI-Oberfläche (Sidebar: Team, Markt, Liga, Transfers, Kader-Analyse)
- `TransferModels.swift` – Transfer, ManagerTransferStats, TransferPeriod
- `Keychain.swift` – Passwort im macOS-Schlüsselbund

## API-Eigenheiten (inoffizielle API!)
- Feldnamen sind kryptische Kürzel: `i` id, `n` Name, `fn` Vorname, `tid` Verein,
  `pos` 1 TW/2 ABW/3 MIT/4 ST, `st` Status (0 fit, 1 verletzt, 2 angeschlagen, …),
  `mv` Marktwert, `tfhmvt` 24h-Veränderung, `p` Punkte, `ap` Ø-Punkte, `prc` Preis,
  `exs` Ablauf, `uoid` Verkäufer-User-ID, `iotm` auf Transfermarkt, `b` Budget.
- Marktwertverlauf liefert nur mit Zeitraum 365 Daten: `{dt: Tage seit 1970, mv}`.
  Der Punkt von Tag d enthält schon den Wert des 22-Uhr-Updates am Abend von d (geprüft 29.11.2026 per Kauf +
  Kickbase-Verkauf am selben Tag) → zum Zeitpunkt t gilt vor 22 Uhr der Punkt des Vortags (`mvPointDay`/`mv_point_day`).
  Aufpreis immer gegen den MW zum Kaufzeitpunkt rechnen, nie gegen den heutigen MW.
- Activity-Feed `/v4/leagues/{lid}/activitiesFeed?start=&max=`: `t:15` = Transfer
  (`byr`/`slr`, `trp`), `t:3` = Kickbase listet Spieler, `t:32` = Auto-Verkauf MVP.
- `ofc` in der Marktliste zählt nur die EIGENEN Gebote (Konkurrenz kaufte mehrfach bei ofc 0/1 kurz vor Ablauf).
- Activity-Feed t:15: `data.t` 1 = Kauf (`byr`), 2 = Verkauf (`slr`) – `byr`/`slr` sind
  Anzeigenamen (keine IDs!), `pi` Spieler, `pn` Nachname, `trp` Preis. 100 Einträge ≈ 4 Tage.
- Manager-Transfers: `/v4/leagues/{lid}/managers/{uid}/transfer?start=0` → `it[]` mit
  `dt, pi, pn, tid, trp, tty` (1 Kauf, 2 Verkauf), 25 pro Seite, `start` += 25.
  Grundlage des Transfers-Bereichs (`Transfer.merge` verbindet Kauf+Verkauf zu M2M).
- Fremder Kader `/managers/{uid}/squad`: Spieler-ID `pi`, Name `pn` (statt `i`/`n`),
  `prc` = Kaufpreis, `mvgl` = MW-Gewinn seit Kauf.
  Eigener Kader `/squad` hat KEIN `prc` → Kaufpreis in „Mein Team“ über `/managers/{eigene ID}/squad`.
- Spielerdetails `/v4/leagues/{lid}/players/{pid}`: Nachname `ln` (statt `n`),
  Punkte `tp` (statt `p`), dazu `mv`, `tfhmvt`, `pos`, `st`, `ap`, `oui` (Besitzer).
- Aufstellung: eigener Kader `/squad` hat `lo` (0–10 = Startelf-Platz, fehlt = Bank); Formation = Anzahl je
  Position. `/lineup` liefert dasselbe plus `os` = Kürzel des NÄCHSTEN GEGNERS (nicht des eigenen Vereins!).
- Spielplan: `/v4/competitions/1/matchdays` → `it[]` Spieltage (`day`, `it[]` Spiele mit `mi`, `dt` Anpfiff UTC,
  `t1`/`t2` Vereins-IDs, `t1sy`/`t2sy` Kürzel, `st` 0 offen / 2 beendet). Kickbase sperrt jeden Spieler einzeln
  beim Anpfiff seines Spiels. `/lineup` hat zusätzlich `lst` (1 Spiel offen, 4 vorbei – vermutet), `ph` = letzte
  5 Spieltage (`hp` gespielt, `p` Punkte); `mdst`, `ht` noch unklar.
- Rangliste `/ranking` → `us[]`: `sp` Saisonpunkte, `spl` Platz, `mdp`/`mdpl` Spieltagspunkte/-platz, `tv` Teamwert,
  `lp` = Spieler-IDs der aktuellen Startelf des Managers.
- Marktliste hat KEIN `ap` – Ø-Punkte und `ph` nur über `/players/{id}` (HA cached 6 h). Dort auch `smc` Startelf-Einsätze,
  `ismc` Einsätze, `smdc` Spieltage bisher, `plpt` = "Ligainsider" (Quelle der Kickbase-Prognose); `sl`/`hnl` sind KEINE
  Startelf-Prognose (fast immer true). `/v4/base/predictions/teams/1` → `plpims` war am 29.11.2026 leer. `ph[0]` = aktueller
  Spieltag (geprüft: eigene `mdp` = Summe der `ph[0]` der Startelf).
- Leistungsdaten `/v4/competitions/{cid}/players/{pid}/performance` → `it[]` Saisons (älteste zuerst) → `ph[]` Spiele mit `st`
  5 Startelf / 3 eingewechselt / 4 Bank, `mdst` 2 beendet, `mp` Minuten (laut casudo/Kickbase-Insights, ungeprüft). Mac: Startelf letzte 5 in den Spielerdetails.
- Tabelle: `cp` = Punkte, `cpl` = Platz (Swift nutzte früher fälschlich `cp`).
- Vereinsnamen: `/v4/competitions/1/table` → `it[]` mit `tid`, `tn` (Kurzname, z. B. „M'gladbach“).
  Die Karte ordnet `tn` Kürzel + Vereinsfarben zu (`CLUBS` in `kickpilot-card.js`, keine Logos – Urheberrecht).
- Antwortformate sind nicht offiziell dokumentiert: bei neuen Endpunkten erst eine
  echte Antwort ansehen (z. B. per kleinem Debug-Aufruf oder MCP-Tool), dann parsen.
  Unbekannte Felder tolerant behandeln (Optionals/Defaults), nie crashen.

- Schreibende Endpunkte (aus kickbase-mcp, NICHT selbst getestet): Gebot POST
  `/market/{pid}/offers` `{price}`; Listen POST `/market/` `{pi, prc}`; Sofortverkauf an
  Kickbase POST `/market/{pid}/sell` `{}` (Spieler muss gelistet sein); Annehmen DELETE
  `/market/{pid}/offers/{oid}/accept`. Fremde Gebote sind nicht sichtbar, nur `ofc` (Anzahl).
- Aufstellung setzen (NICHT selbst getestet, laut fundreas/litbase und leon-schaefer/kickflow): POST
  `/v4/leagues/{lid}/lineup` `{type: "4-4-2", players: [11 IDs]}` ersetzt die ganze Startelf (PUT → 405).
  HA sortiert die IDs TW, ABW, MIT, ST (`check_lineup_request` in `lineup.py`, nur HA).
- Eigenes Gebot zurückziehen: DELETE `/market/{pid}/offers/{offerId}`. Kickbase liefert KEINE
  Gebots-ID (Marktliste `ofs` ohne `i`, GET `/market/{pid}` und `/offers` → 405). Die App nutzt
  die eigene User-ID als offerId – vom Nutzer am 26.11.2026 erfolgreich getestet (Gebot verschwand
  danach aus der Marktliste).

## Ligaregeln & Transfer-Automatik (`AutoTransfer.swift`, `AutoTransferView.swift`)
- Max. 18 Spieler im Kader, max. 3 Spieler pro Verein (`AutoRules`).
- Immer mindestens 1 Torhüter, 3 Abwehrspieler und 1 Stürmer im Kader (`AutoRules.minPerPosition`);
  Verkaufsvorschläge dürfen das nie unterschreiten.
- Budget muss jeden Freitag 20:30 Uhr (Europe/Berlin) ≥ 0 sein (vom Nutzer am 27.11.2026 korrigiert).
  Käufe, die danach zustande kommen, zählen schon für die Folgewoche – ab 20:30 darf sofort wieder
  geboten und ins Minus gegangen werden (keine Sperrlücke).
- Kickbase aktualisiert alle Marktwerte täglich um 22:00 Uhr (Europe/Berlin), `AutoRules.marketValueUpdateHour`.
  Vor 22 Uhr gilt der Wert vom Vorabend: Freitags-Verkäufe bringen bis zur Frist immer denselben Erlös,
  Marktwertverläufe/Prüfungen nach 22 Uhr sehen den neuen Wert.
- Alle Gebote zusammen: Budget darf höchstens auf −30 % des Teamwerts fallen (Wert vom
  Nutzer „glaube ich“ – `AutoRules.maxDebtShareOfTeamValue`).
- Automatik = Vorschläge + Sammelbestätigung; nie ohne Bestätigungsdialog ausführen.
- Gebote: Gebot = MW bei Ablauf × (1 + Konkurrenz-Aufpreis + 1 Pp.). Konkurrenz-Aufpreis (`PremiumModel`) =
  80-%-Perzentil (`winProbability`) der Aufpreise ALLER anderen Manager der letzten 21 Tage (< 10 Käufe → alle früheren,
  < 3 → 3 %), Aufpreis gegen den MW zum Kaufzeitpunkt. MW bei Ablauf = MW + Anzahl 22-Uhr-Updates bis Ablauf × Tagestrend
  (`expectedMarketValue`/`expected_market_value`). `ofc` zählt NUR eigene Gebote (geprüft 30.11./01.12.2026) – fremde
  Gebote sind unsichtbar. Backtest: Aufpreis wandert mit (Tag d sieht nur Käufe vor d). (Nutzer, 01.12.2026)
  Nur wenn: fit, stabiler Anstieg (≥ 4 von 5 Tagen gestiegen) ODER Trendumkehr (Boden in den
  letzten 6 Tagen nach ≥ 5 % Rückgang, seitdem ≥ 2 Tage in Folge gestiegen), MW unter dem letzten Hochpunkt (Maximum vor der
  aktuellen Steigphase), erwarteter Verkaufswert nach 3 Tagen (Trend fortgeschrieben, gedeckelt
  am Hochpunkt) − Gebot ≥ max(5 % des Gebots, 100.000 €). Hochpunkt = Maximum der 30 Tage vor der
  aktuellen Steigphase. Heutiger MW wird nur angehängt, wenn er sich geändert hat (Update täglich 22:00). Backtest über 120 Tage in der Ansicht.
  Einzige Budgetgrenze für Kauf- und Verstärkungsvorschläge ist die Minus-Grenze (−30 % Teamwert); einen
  „Gebotsrahmen bis Freitag“ gibt es nicht mehr (vom Nutzer am 30.11.2026 entfernt). Freitags gleicht der Verkaufsvorschlag aus.
  Wertkauf (`value_check`/`ValueBuy`, Nutzer 24.12.2026): wenn die Regel oben nicht greift, aber MW < 2 Mio., fit, letzter
  Update-Schritt ≥ +5 %, MW nach 3 Tagen (letzter Schritt fortgeschrieben) − Gebot ≥ 5 % des Gebots → Vorschlag mit Muster
  „Wertkauf“, Gebot = MW + 10 %; Punkte egal, nicht im Backtest.
  Kaufvorschlag erst am Ablauftag des Angebots (`exs`, gleicher Kalendertag Europe/Berlin) – dann ist
  sicherer, ob der Marktwert wie geschätzt steigt.
- Verkauf an Kickbase bringt immer 100 % des Marktwerts (vom Nutzer bestätigt).
- Freitags-Ausgleich: schwächste Spieler (Ø-Punkte) mit bestem Wertzuwachs zuerst, Top 11 zuletzt.
- „Top 11“/Kern (`coreEleven`/`core_eleven`) = beste Startelf nach Ø-Punkten in einer erlaubten Formation
  (`AutoRules.formations`/`FORMATIONS`: 3-4-3, 3-5-2, 4-2-4, 4-3-3, 4-4-2, 4-5-1, 5-3-2, 5-4-1), nicht die 11 besten ohne Positionen.

## Aufstellungs-Wächter (`LineupCheck.swift`, `lineup.py` – 1:1, Regeln in BEIDEN ändern)
- Nur Hinweise, ändert die Aufstellung nie. Ligaregel (Nutzer, 28.11.2026): Die Aufstellung muss vor dem ERSTEN
  Anpfiff des Spieltags stehen (meist Fr 20:30) und gilt dann für den ganzen Spieltag → danach `locked`.
- Probleme: Startelf < 11, Starter nicht fit (`st` ≠ 0), Verein ohne Spiel am Spieltag. Ersatz = fitter
  Bankspieler gleicher Position mit bestem Ø. Tipp: Bankspieler gleicher Position mit ≥ 20 Ø-Punkten mehr.
- HA: Binärsensor `lineup_problem`, Push einmal je Problem im Vorlauf (Option, Standard 2 h) vor dem ersten
  Anpfiff (nur bei „Automatik aktiv“); Spielplan wird alle 3 h geladen.
  Mac-App: Hinweis in der Team-Ansicht + Badge in der Seitenleiste.

## Verletzungs-Warnung (`InjuryAlert` in `AutoTransfer.swift`, `injury_alerts` in `planner.py` – 1:1)
- Auslöser: eigener Spieler wechselt auf `st` 1 (verletzt). Bekannte Verletzte merkt sich HA im Store
  (`injured`), die Mac-App in UserDefaults (`knownInjured.<liga>`); erster Lauf warnt nicht.
- Verkaufsvorschlag (100 % MW an Kickbase), Hinweis auf das MW-Update um 22:00. Nicht verkaufbar, wenn die
  Mindestbesetzung (`minPerPosition`) unterschritten würde. Verkauf IMMER nur nach Bestätigung (Push-Button
  bzw. Dialog), auch bei Vollautomatik; zählt nicht zum Freitags-Verkaufslimit. Option `injury_warn`.

## Punkteprognose, Verstärkungen, Verkaufssignale (`planner.py` ↔ `AutoTransfer.swift`, 1:1)
- Prognose = (½ `ap` + ½ Ø der gespielten der letzten 4 abgeschlossenen Spieltage) × Einsatzquote (½ gespielt/4 + ½ Startelfquote `smc`/`smdc` aus `/players/{id}`, auch für den
  eigenen Kader, 6 h gecacht; fehlt `smc` → nur gespielt/4) × Gegner
  (Platz 1 −20 % … Platz 18 +20 %) × Heim 1,05 / Auswärts 0,95; angeschlagen ×0,5, sonst nicht fit = 0.
  Keine der letzten 4 Spieltage gespielt → Basis = `ap` (nicht 0), die niedrige Einsatzquote drückt die Prognose.
- Verstärkung: Marktspieler (Ablauf heute, fit) mit Prognose ≥ schwächster Starter gleicher Position + 20 – bei
  unvollständiger Startelf auch für den freien Platz (Position muss in eine Kickbase-Formation passen, Vergleich mit
  dem besten passenden Bankspieler);
  Gebot = `recommended_bid`, gleiche Budget-/Kader-/Vereinsregeln. IMMER mit Bestätigung (Art `verstaerkung`).
- Verkaufssignal (`TrendSale`/`trend_sales`): (1) sofort bei `st` 1 verletzt / 2 angeschlagen, auch Top 11, ohne
  MW-Verlauf; bei Unterschreiten der Mindestbesetzung gelistet, aber `sellable` = false. (2) außerhalb Top 11, MW 2 Tage
  in Folge gefallen, ≥ 3 % unter 14-Tage-Hoch, Mindestbesetzung. Liste zeigt Wert (MW) und Gewinn/Verlust (`mvgl`).
  Push einmal je Spieler + Hochdatum bzw. + Status (Verletzte nicht, wenn `injury_warn` schon pusht), IMMER mit
  Bestätigung (Art `abwaertstrend`), zählt nicht zum Freitagslimit.
- Nur HA, Einzelaktionen (`__init__.py` → `KickbaseAutomation.async_bid/async_withdraw/async_sell/async_set_lineup`):
  `gebot_abgeben`, `gebot_zurueckziehen`, `spieler_verkaufen`, `aufstellung_setzen` für externe Agenten. Gleiche Sicherungen
  wie die Vorschläge (Automatik-Schalter, Trockenlauf, frische Daten, Minus-Grenze, Tageslimit, Liga-/Kaderregeln),
  aber ohne Bestätigungsdialog – der Aufruf selbst ist die Bestätigung. Sensor `rival_squads` = Gegner-Kader.
- Konkurrenz-Budgets (`budgets.py` ↔ `RivalBudgets.swift`, 1:1; Mac: Anker in UserDefaults `budgetAnchor.<liga>`, Karte in der Liga-Ansicht, neu bei jedem Aktualisieren). Anker beim Liga-Reset (Aktion `konkurrenz_budget_anker`, Store
  `kickbase_budgets_<entry>`): Startbudget + Teamwert je Manager beim Reset (gleiches Kapital: Start_i = Start + TW_ich − TW_i, Nutzer-Konto 22.12.2026: 99.123.773 + 876.227 = 100 Mio.; TW = Kader jetzt − Käufe seit Anker + Verkäufe seit Anker) + Punktestand je Manager. Schätzung 4x täglich (`BUDGET_TIMES`):
  Start + Verkäufe − Käufe seit Anker (`/managers/{uid}/transfer`, gesammelt, da nur 25 pro Seite) + Tagesbonus (nach Reset Staffel 10k, 20k … ab Tag 10 100k/Tag, Nutzer 23.12.2026, `daily_bonus_total`/`dailyBonusTotal`)
  (Nutzer, 14.12.2026) + Prämien je Manager (21.12.2026): Spieltagssieg 1 Mio., `mdp` ≥ 500/1.000/1.500/2.000 →
  100k/250k/500k/1 Mio., bester Startelf-Spieler (`ph[0]` der `lp`-IDs) ≥ 200/300/400/500 → 100k–2 Mio., MVP (bester
  Spieler aller Startelfen) 1 Mio., Tormaschine (meiste Tore der Startelf: Saisontore `g` aus `/players/{id}` minus
  Basis ≤ 30 h vor dem ersten Anpfiff, `goal_base` bzw. UserDefaults `budgetGoals.<liga>`) 250k, Transfergewinn
  (Verkauf − letzter eigener Kauf seit Anker) ≥ 3/5/10/25 Mio., Transfer King 50 Transfers/Saison 250k (Zahl beim Anker im
  Anker). Nur höchste Stufe je Erfolg (kickbasekumpel-Livebeweis). Teamwert-/Saisonpunkte-Erfolge einmalig, beim Soft
  Reset behalten → nicht gezählt. Quelle der Beträge: Kickbase-Hilfe, Bronze 500 Pkt. aus kickbasekumpel-Katalog. Spieltags-Snapshot (`MatchdayRecord`, Store `records` bzw. UserDefaults
  `budgetRecords.<liga>`) bei jeder Schätzung, solange der Spieltag beendet und der nächste nicht angepfiffen ist
  (`record_window`). KEIN Punktgeld (1.000 €/Punkt ist falsch, Nutzer 21.12.2026). Eigene `abweichung` = echt − Modell. Soft Reset (Kickbase-Hilfe
  winterreset): Kader + Budget neu, Punkte/Tabelle bleiben, nur der Admin löst aus.
- Erfolgsprämien (`player_bonuses` in `planner.py` ↔ `PlayerBonus`/`Bonuses` in `AutoTransfer.swift`, 1:1; Kickbase-Hilfe
  „Welche Erfolge gibt es“, Nutzer 21.12.2026): Transfergewinn ab 3/5/10/25 Mio. → 250k/500k/1 Mio./2 Mio. (nur eigene Käufe
  laut Transfers, zugeloste Spieler nie), Einzelspieler ≥ 200/300/400/500 Pkt. → 100k/500k/1 Mio./2 Mio. (Ø über die letzten 4
  abgeschlossenen Spieltage aus `ph`). Nur die höchste Stufe zählt. „In Reichweite“ = ≤ 1,5 Mio. bis zur nächsten Stufe.
  HA-Sensor `bonuses` („Prämien in Reichweite“), Karte + Mac-Automatik-Ansicht. Nur Anzeige, ändert keine Vorschläge.
- Nur HA (`insights.py`): Konkurrenz-Radar, Kapitalplan (Zuwachs = Kaderwert-Änderung 14 Tage / 14,
  Winterpause = Lücke > 14 Tage zwischen Spieltagen), Spieltags-Rückblick (beste Startelf aus `ph[0]` über die
  Kickbase-Formationen, einmal je beendetem Spieltag, Store-Key `reviewed_day`).

## Home-Assistant-Integration (`custom_components/kickbase/`)
- Python-Port für Home Assistant, Plan in `docs/home-assistant-plan.md`.
- `planner.py` ist eine 1:1-Übertragung von `AutoTransfer.swift`: Regeländerungen immer in BEIDEN
  Dateien nachziehen.
- Installieren beim Entwickeln: per SSH (`hassio@homeassistant.local`, mit `sudo tar`) nach
  `/config/custom_components/kickbase/` kopieren, dann HA neu starten (Module werden nur beim Start geladen).
- Dashboard-Karte `frontend/kickpilot-card.js` (`type: custom:kickpilot-card`, Vanilla-Web-Component ohne
  Build-Schritt): wird von `async_setup` unter `/kickbase/kickpilot-card.js?v=<hash>` ausgeliefert und per
  `add_extra_js_url` geladen. Findet Entitäten über `hass.entities` (platform `kickbase` + translation_key).
  Design `app`/`ha` kommt aus der Option „Design des Dashboards“ (Attribut `design` am Automatik-Schalter).
  Schreibaktionen in der Karte immer mit eigenem Bestätigungsdialog.
- Logo (Fußball mit Pilotenschwingen): Quelle `branding/generate_logo.py` (SVG), PNGs für HA mit
  `branding/make_brand.sh` nach `custom_components/kickbase/brand/` (icon, logo, dark_logo, je @2x).
- Standard ist halbautomatisch; Vollautomatik nur nach ausdrücklichem Einschalten im Options-Flow
  (mit Pflicht-Häkchen), Trockenlauf standardmäßig an.

## README (GitHub-Beschreibung)
- `README.md` ist die öffentliche Beschreibung auf GitHub, Schwerpunkt Home Assistant, Mac-App nur am Rand.
  Zielgruppe: Kickbase-Spieler mit Home Assistant, Installation über HACS (benutzerdefiniertes Repository).
- Bei jeder Änderung, die Nutzer betrifft (neue/geänderte Funktionen, Einstellungen und Standardwerte,
  Entitäten, Aktionen, Events, Kartenoptionen, Ligaregeln, Gebotslogik, Voraussetzungen), die README im
  selben Commit nachziehen, damit sie mit gepusht wird.

## Regeln
- Schreibende Aufrufe (Gebote, Verkäufe, Aufstellung) sind ECHTE Transaktionen:
  in der UI immer mit Bestätigungsdialog; beim Entwickeln niemals selbst auslösen.
- Netzwerkzugriffe nur auf api.kickbase.com.
- Zugangsdaten nie loggen, nie in Dateien schreiben (nur Schlüsselbund).
- UI-Texte auf Deutsch, Beträge im Format `12.345.678 €`.
