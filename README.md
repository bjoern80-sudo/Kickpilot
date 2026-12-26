<p align="center">
  <img src="branding/icon.svg" alt="Kickpilot-Logo" width="140">
</p>

<h1 align="center">Kickpilot</h1>

<p align="center">
  <b>Dein Kickbase-Copilot für Home Assistant.</b><br>
  Budget, Kader und Transfermarkt im Blick, Kauf- und Verkaufsvorschläge per Push-Nachricht,
  Bestätigung mit einem Tipp.
</p>

<p align="center">
  <a href="https://my.home-assistant.io/redirect/hacs_repository/?owner=bjoern80-sudo&repository=Kickpilot&category=integration">
    <img src="https://my.home-assistant.io/badges/hacs_repository.svg" alt="In HACS öffnen">
  </a>
</p>

---

Kickpilot verbindet dein [Kickbase](https://www.kickbase.com)-Konto mit Home Assistant. Die Integration
lädt regelmäßig Budget, Kader, Transfermarkt und Ligatabelle. Daraus berechnet sie, welche Spieler sich
gerade zum Kaufen lohnen und wen du vor der Freitagsfrist verkaufen solltest. Die Vorschläge kommen als
Nachricht aufs Handy. Ausgeführt wird erst, wenn du auf **Bestätigen** tippst. Vor jedem Anpfiff warnt
Kickpilot außerdem, wenn in deiner Startelf ein verletzter oder gesperrter Spieler steht.

Dazu gibt es die **Kickpilot-Karte** fürs Dashboard: Kennzahlen, Vorschläge, offene Gebote, deine
Startelf auf dem Spielfeld und die Ersatzbank.

> [!WARNING]
> **Inoffizielles Projekt.** Kickpilot gehört nicht zu Kickbase und nutzt die nicht dokumentierte
> Kickbase-API. Ändert Kickbase etwas, kann die Integration ausfallen.
> Gebote und Verkäufe sind **echte Transaktionen** in deiner Liga. Die Nutzung erfolgt auf eigenes Risiko.

## Inhalt

- [Funktionen](#funktionen)
- [So entscheidet Kickpilot](#so-entscheidet-kickpilot)
- [Installation in Home Assistant](#installation-in-home-assistant)
- [Einrichtung](#einrichtung)
- [Einstellungen](#einstellungen)
- [Dashboard-Karte](#dashboard-karte)
- [Entitäten, Aktionen und Events](#entitäten-aktionen-und-events)
- [Empfohlener Start](#empfohlener-start)
- [Mac-App](#mac-app)
- [Sicherheit und Datenschutz](#sicherheit-und-datenschutz)
- [Entwicklung](#entwicklung)

## Funktionen

| Bereich | Was Kickpilot macht |
|---|---|
| **Überblick** | Sensoren für Budget, Teamwert, Budget nach offenen Geboten, Minus-Grenze, Spielraum bis zur Minus-Grenze, Platz in der Liga und Kadergröße. HA speichert den Verlauf, damit siehst du Budget und Teamwert über Wochen. |
| **Kaufvorschläge** | Zu festen Prüfzeiten sucht Kickpilot Spieler auf dem Transfermarkt, deren Marktwert voraussichtlich steigt, und schlägt ein passendes Gebot vor. |
| **Aufstellungs-Wächter** | Die Aufstellung muss vor dem ersten Anpfiff des Spieltags stehen (meist Freitag 20:30 Uhr) und gilt dann für den ganzen Spieltag. Vorher prüft Kickpilot deine Startelf: alle 11 Plätze besetzt, alle fit, Verein spielt an diesem Spieltag. Bei einem Problem kommt eine Push-Nachricht mit dem besten fitten Ersatz von der Bank (Standard: 2 Stunden vorher). Tipps zeigen Bankspieler, die im Schnitt deutlich mehr Punkte holen. Die Aufstellung änderst du selbst in der Kickbase-App. |
| **Punkteprognose** | Erwartete Punkte jedes Spielers am nächsten Spieltag: halb Saison-Ø, halb Ø der letzten 4 Spieltage, mal Einsatzquote (halb Einsätze der letzten 4 Spieltage, halb Startelfquote der Saison laut Kickbase), angepasst an den Tabellenplatz des Gegners (±20 %) und Heim/Auswärts (±5 %). Steht in der Karte bei Startelf und Bank. |
| **Verstärkungen** | Zu den Prüfzeiten schlägt Kickpilot Gebote auf Marktspieler vor, die laut Prognose mindestens 20 Punkte mehr bringen als dein schwächster Starter derselben Position. Ist deine Startelf unvollständig, schlägt Kickpilot auch Spieler für den freien Platz vor (verglichen mit deinem besten Bankspieler, der passen würde). Es gelten dieselben Budgetregeln wie bei den Kaufvorschlägen. Immer mit Bestätigung, auch in der Vollautomatik. |
| **Verkaufssignale** | Verletzte und angeschlagene Spieler sofort – auch aus deiner Top 11 –, außerdem Spieler außerhalb deiner Top 11, deren Marktwert seit 2 Tagen fällt und mindestens 3 % unter dem 14-Tage-Hoch liegt. Die Liste zeigt den aktuellen Wert und deinen Gewinn bzw. Verlust seit dem Kauf; die Mindestbesetzung bleibt erhalten. Verkauf immer mit Bestätigung. |
| **Konkurrenz-Radar** | Alle Manager mit Punkten, Abstand zum Ersten, Spieltagspunkten, Teamwert und verletzten oder gesperrten Spielern in ihrer Startelf. |
| **Kapitalplan** | Budget + Teamwert, Zuwachs pro Tag (Ø 14 Tage) und Hochrechnung zur Winterpause und zum Saisonende, dazu die Kaufkraft. |
| **Spieltags-Rückblick** | Nach dem letzten Spiel eines Spieltags: deine Punkte und Plätze, Abstand zum Ersten, die beste mögliche Startelf aus deinem Kader und die Marktwert-Bilanz deiner Käufe der letzten 7 Tage. |
| **Verletzungs-Warnung** | Wird einer deiner Spieler als verletzt gemeldet, kommt sofort eine Push-Nachricht mit Verkaufsvorschlag. Verletzte Spieler verlieren meist an Wert, und Kickbase aktualisiert die Marktwerte erst um 22:00 Uhr: Bis dahin bringt der Verkauf noch den heutigen Marktwert. Verkauft wird nur nach deinem Tipp auf **Verkaufen bestätigen**, auch in der Vollautomatik. Die Mindestbesetzung (1 Torhüter, 3 Abwehrspieler, 1 Stürmer) bleibt immer erhalten. |
| **Freitags-Ausgleich** | Ist dein Budget vor Freitag 20:30 Uhr im Minus, schlägt Kickpilot Verkäufe vor. Schwache Spieler mit gutem Wertzuwachs gehen zuerst, deine Top 11 zuletzt. „Top 11“ heißt überall: die beste Startelf nach Ø-Punkten in einer erlaubten Formation (Positionen zählen). |
| **Push-Nachrichten** | Vorschläge, Warnungen und Ergebnisse gehen an die Benachrichtigungsziele, die du auswählst, z. B. die Companion-App auf dem iPhone. Bestätigen und Ablehnen geht direkt aus der Nachricht. |
| **Halb- oder vollautomatisch** | Standard ist halbautomatisch: nichts passiert ohne deine Bestätigung. Die Vollautomatik musst du ausdrücklich einschalten, und sie hat Grenzen pro Prüfung und Tag. |
| **Trockenlauf** | Zum Ausprobieren: Kickpilot schreibt nur ins Logbuch, was es tun würde, und führt nichts aus. |
| **Kickpilot-Karte** | Eigene Dashboard-Karte, ohne zusätzliche Installation. Wahlweise im dunklen Kickpilot-Design oder im Look deines HA-Themes. |

## So entscheidet Kickpilot

### Gebote

Ein Spieler kommt nur dann als Kaufvorschlag in Frage, wenn alles davon zutrifft:

- Er ist fit.
- Sein Marktwert steigt stabil (an mindestens 4 der letzten 5 Tage), **oder** es gibt eine Trendumkehr:
  nach mindestens 5 % Rückgang ein Boden in den letzten 6 Tagen, seitdem mindestens 2 Tage in Folge gestiegen.
- Der Marktwert liegt noch unter seinem letzten Hochpunkt.
- Der erwartete Verkaufswert nach 3 Tagen liegt mindestens 5 % (mindestens 100.000 €) über dem Gebot.
- Das Angebot läuft **heute** ab. Erst dann ist sicher genug, ob der Marktwert wie geschätzt steigt.

Die Gebotshöhe richtet sich nach dem Verhalten deiner Mitspieler: Kickpilot schaut, wie viel Aufpreis alle anderen
Manager deiner Liga in den letzten 21 Tagen über dem Marktwert gezahlt haben, und nimmt den Wert, mit dem du 80 %
dieser Käufe geschlagen hättest, plus 1 Prozentpunkt. Gerechnet wird gegen den Marktwert bei Ablauf: Endet ein
Angebot nach dem Marktwert-Update um 22 Uhr, schätzt Kickpilot den neuen Wert aus dem Trend.
Fremde Gebote sind bei Kickbase nicht sichtbar – die angezeigte Gebotsanzahl zählt nur deine eigenen.

**Wertkauf:** Zusätzlich schlägt Kickpilot günstige Steiger nur zum späteren Verkauf mit Gewinn vor, Punkte spielen
keine Rolle: Marktwert unter 2 Mio. €, fit, seit dem letzten Update um mindestens 5 % gestiegen, und der Marktwert nach
3 Tagen (letzter Anstieg fortgeschrieben) liegt mindestens 5 % über dem Gebot. Kein Mindestverlauf, kein Hochpunkt, keine
100.000-€-Untergrenze. Gebot = Marktwert + 10 %. Auch hier gilt: Angebot läuft heute ab. Im Backtest ist der Wertkauf
noch nicht enthalten.

Der Backtest nutzt für jeden Tag nur den Aufpreis, der an diesem Tag schon bekannt war.

### Ligaregeln

Diese Regeln prüft Kickpilot vor jedem Vorschlag und vor jeder Ausführung:

| Regel | Wert |
|---|---|
| Spieler im Kader | höchstens 18 |
| Spieler pro Verein | höchstens 3 |
| Mindestbesetzung | 1 Torhüter, 3 Abwehrspieler, 1 Stürmer |
| Budget am Freitag 20:30 Uhr | mindestens 0 € (Käufe danach zählen für die Folgewoche) |
| Alle Gebote zusammen | Budget höchstens bis −30 % des Teamwerts |

> [!NOTE]
> Die Regeln stammen aus der Liga des Entwicklers und sind derzeit fest eingebaut. Spielt deine Liga mit
> anderen Regeln, passen die Vorschläge eventuell nicht. Ein [Issue](https://github.com/bjoern80-sudo/Kickpilot/issues)
> hilft, sie einstellbar zu machen.

## Installation in Home Assistant

**Voraussetzungen**

- Home Assistant 2025.1 oder neuer
- [HACS](https://hacs.xyz) (in neueren HA-Versionen auch „Marketplace“ genannt)
- Ein Kickbase-Konto mit E-Mail und Passwort
- Für Push-Nachrichten: die [Companion-App](https://companion.home-assistant.io) oder ein anderer `notify`-Dienst

### Über HACS (empfohlen)

1. Klicke auf den Knopf **„In HACS öffnen“** oben. Oder manuell: HACS → Menü ⋮ → **Benutzerdefinierte
   Repositories** → `https://github.com/bjoern80-sudo/Kickpilot` eintragen, Typ **Integration**.
2. **Kickbase** suchen und **Herunterladen** wählen.
3. Home Assistant neu starten.

Updates kommen danach wie bei jeder anderen HACS-Integration.

### Manuell

1. Den Ordner `custom_components/kickbase/` aus diesem Repository nach `/config/custom_components/kickbase/`
   auf deinem Home Assistant kopieren.
2. Home Assistant neu starten.

## Einrichtung

<a href="https://my.home-assistant.io/redirect/config_flow_start/?domain=kickbase">
  <img src="https://my.home-assistant.io/badges/config_flow_start.svg" alt="Integration hinzufügen">
</a>

1. **Einstellungen → Geräte & Dienste → Integration hinzufügen → Kickbase**
2. Mit E-Mail und Passwort deines Kickbase-Kontos anmelden.
3. Liga auswählen. Spielst du in mehreren Ligen, richtest du die Integration einfach mehrmals ein.
4. Unter **Konfigurieren** mindestens ein **Benachrichtigungsziel** auswählen, z. B.
   `notify.mobile_app_dein_iphone`.

## Einstellungen

Alles lässt sich später unter **Einstellungen → Geräte & Dienste → Kickbase → Konfigurieren** ändern.
Änderungen gelten sofort, ohne Neustart.

| Einstellung | Standard | Bedeutung |
|---|---|---|
| Aktualisierungsintervall | 15 min | Budget, Kader, Markt und Tabelle neu laden (5–120 min) |
| Tägliche Prüfzeiten | 00:05, 08:00, 22:45 | Kaufvorschläge berechnen und melden |
| Prüfzeiten Freitags-Ausgleich | 13:00, 17:00 | Prüfen, ob bis Freitag 20:30 Uhr verkauft werden muss |
| Vorwarnzeit vor der Frist | 6 h | Ab dann warnt Kickpilot bei negativem Budget |
| Zeitpunkt Marktwert-Abruf | 22:30 | Transfers und Marktwertverläufe laden (Kickbase aktualisiert die Marktwerte täglich um 22:00 Uhr) |
| Benachrichtigungsziele | – | `notify`-Dienste für Vorschläge, Warnungen und Ergebnisse |
| Betriebsart Gebote / Verkäufe | Halbautomatisch | Vollautomatisch nur mit Pflicht-Häkchen |
| Höchstens Gebote pro Prüfung | 3 | Nur Vollautomatik, weitere Vorschläge kommen zum Bestätigen |
| Höchste Gebotssumme pro Tag | 20.000.000 € | Nur Vollautomatik |
| Höchstens Verkäufe pro Freitag | 3 | Nur Vollautomatik |
| Gültigkeit einer Bestätigung | 2 h | Ältere Bestätigungen werden abgelehnt |
| Trockenlauf | an | Nur protokollieren, nichts ausführen |
| Warnung vor dem Anpfiff | an | Push-Nachricht, wenn die Startelf ein Problem hat |
| Vorlauf der Aufstellungs-Warnung | 2 h | So lange vor dem ersten Anpfiff des Spieltags wird gewarnt |
| Warnung bei Verletzung | an | Push-Nachricht mit Verkaufsvorschlag, wenn ein eigener Spieler verletzt gemeldet wird |
| Verstärkungs-Käufe vorschlagen | an | Gebote nach Punkteprognose, immer mit Bestätigung |
| Verkaufssignale (Verletzung, fallender Marktwert) | an | Verkaufsvorschlag für verletzte/angeschlagene Spieler und für Spieler außerhalb der Top 11 mit fallendem Marktwert, immer mit Bestätigung |
| Rückblick nach jedem Spieltag | an | Push-Nachricht nach dem letzten Spiel |
| Design des Dashboards | App-Design | Aussehen der Kickpilot-Karte |

**Notbremse:** Der Schalter **Automatik aktiv** stoppt alle geplanten Prüfungen und Nachrichten.
Nach zwei Fehlern in Folge schaltet sich die Vollautomatik selbst auf halbautomatisch zurück und meldet das.

## Dashboard-Karte

Die Karte wird von der Integration mitgeliefert. Du musst keine Ressource anlegen.
Dashboard bearbeiten → **Karte hinzufügen** → **Kickpilot**, oder per YAML:

```yaml
type: custom:kickpilot-card
```

| Option | Bedeutung |
|---|---|
| `title` | Eigene Überschrift (Standard: „Kickpilot“) |
| `design` | `app` (dunkles Kickpilot-Design) oder `ha` (folgt deinem Theme). Ohne Angabe gilt die Einstellung der Integration. |
| `device_id` | Nur nötig, wenn du mehrere Ligen eingerichtet hast |

Die Karte zeigt Kennzahlen, Kauf- und Verkaufsvorschläge, offene Gebote, den Stand der Automatik, deine
Verstärkungen, Verkaufssignale, Konkurrenz-Radar, Kapitalplan, deine Startelf auf dem Spielfeld mit dem
Ergebnis des Aufstellungs-Wächters und die Ersatzbank, jeweils mit Punkteprognose. Die ⓘ-Zeichen erklären die einzelnen Werte.
Gebote und Verkäufe aus der Karte heraus fragen immer erst nach.

## Entitäten, Aktionen und Events

**Sensoren:** Budget · Teamwert · Budget nach Geboten · Offene Gebote · Minus-Grenze · Spielraum bis
Minus-Grenze · Nächste Frist · Platz · Kader · Kaufvorschläge · Verkaufsvorschläge · Verstärkungen · Verkaufssignale ·
Abstand zum Ersten (mit Radar als Attribut) · Gegner-Kader (Kader, Kaufpreise und Startelf aller anderen Manager als
Attribut, stündlich) · Konkurrenz-Budgets (geschätzt, siehe unten) · Prämien in Reichweite (siehe unten) · Kapital · Datenstand Transfers und Marktwerte

**Weitere:** Binärsensoren *Ausgleich nötig* und *Aufstellung prüfen* (Probleme, Tipps und nächster Anpfiff als Attribute) · Schalter *Automatik aktiv* · Auswahl *Betriebsart Gebote* und
*Betriebsart Verkäufe*

Die Vorschlags-Sensoren enthalten die Details (Spieler, Gebot, erwarteter Gewinn, Ablauf) als Attribute.

**Aktionen**

| Aktion | Wirkung |
|---|---|
| `kickbase.plan_aktualisieren` | Daten laden und Vorschläge neu berechnen. Führt nichts aus. |
| `kickbase.vorschlaege_senden` | Aktuelle Vorschläge (`art: kaeufe` oder `verkaeufe`) mit Bestätigen-Knopf verschicken |
| `kickbase.vorschlaege_ausfuehren` | **Echte Transaktionen**, außer der Trockenlauf ist an. Optional `auftrag` (Kennung aus der Nachricht) und `art`. |
| `kickbase.gebot_abgeben` | **Echt**, außer Trockenlauf. Bietet `betrag` auf `spieler_id` vom Markt (oder erhöht das eigene Gebot). Prüft Preis, Minus-Grenze, Tageslimit für Gebote, Kadergröße und max. 3 Spieler pro Verein. |
| `kickbase.gebot_zurueckziehen` | **Echt**, außer Trockenlauf. Zieht das eigene Gebot auf `spieler_id` zurück. |
| `kickbase.spieler_verkaufen` | **Echt**, außer Trockenlauf. Verkauft `spieler_id` sofort an Kickbase (100 % Marktwert), nie unter die Mindestbesetzung. |
| `kickbase.aufstellung_setzen` | **Echt**, außer Trockenlauf. `formation` (z. B. `4-4-2`) und genau 11 `spieler_ids` aus dem Kader, passend zur Formation. Nach dem ersten Anpfiff gesperrt. |

Die vier Einzelaktionen sind für eigene Skripte oder einen KI-Assistenten gedacht. Sie laufen nur bei *Automatik aktiv*,
laden vorher frische Daten, lehnen regelwidrige Aufträge mit einer Fehlermeldung ab und melden jede Ausführung
wie die Vorschläge (Nachricht, Logbuch, Event `kickbase_ausgefuehrt`). Alle geben das `protokoll` zurück.

| `kickbase.konkurrenz_budget_anker` | Nur lesend. Beim Liga-Reset aufrufen: speichert Zeitpunkt und gemeinsames Startbudget (Standard: dein Budget jetzt; mit `zeitpunkt` in der Vergangenheit ist `startbudget` Pflicht). |
| `kickbase.konkurrenz_budgets_aktualisieren` | Nur lesend. Schätzt die Konkurrenz-Budgets sofort neu und gibt sie zurück. |

**Konkurrenz-Budgets:** Kickbase zeigt fremde Kontostände nicht an. Nach einem Reset haben aber alle dasselbe
Kapital: Kickbase füllt jedes neue Team mit Budget auf denselben Gesamtwert auf (z. B. 99,1 Mio. € Teamwert +
0,9 Mio. € = 100 Mio. €, dazu 50 Mio. €). Der Anker merkt sich deshalb den Teamwert jedes Managers direkt nach dem Reset
(Startbudget = dein Startbudget + dein Teamwert − sein Teamwert). Ab diesem Anker schätzt die Integration täglich um 06:00, 12:00, 18:00 und 22:30 Uhr für jeden
Manager: Startbudget + Verkäufe − Käufe seit dem Reset + Tagesbonus (nach dem Reset 10.000 € am 1. Tag, je Tag 10.000 € mehr, ab Tag 10 100.000 € täglich; Annahme: jeder öffnet die App
täglich) + Prämien, für jeden aus seinen eigenen Daten: Spieltagssieg (1 Mio. €), Spieltagspunkte ab 500 / 1.000 / 1.500 /
2.000 (100.000 / 250.000 / 500.000 € / 1 Mio. €), bester Spieler seiner Startelf ab 200 / 300 / 400 / 500 Punkten (100.000 /
500.000 € / 1 Mio. / 2 Mio. €), MVP (bester Spieler aller Startelfen der Liga, 1 Mio. €), Tormaschine (meiste Tore der
Startelf, 250.000 €), Transfergewinne ab 3 / 5 / 10 / 25 Mio. € (250.000 / 500.000 € / 1 Mio. / 2 Mio. €) und 50 Transfers
in der Saison (250.000 €). Gezählt wird je Erfolg die höchste Stufe. Dafür merkt sich die Integration nach jedem Spieltag
die Spieltagspunkte und die Startelf aller Manager und kurz vor jedem Spieltag die Saisontore aller Kaderspieler (für die
Tormaschine). Teamwert- und Saisonpunkte-Erfolge zahlt Kickbase nur einmal, sie bleiben beim Soft Reset erhalten und
werden deshalb nicht gezählt. Der Sensor zeigt das höchste Budget eines
Konkurrenten (die Kickpilot-Karte zeigt sie im Abschnitt *Konkurrenz-Budgets*), als Attribut je Manager Budget, Änderung seit gestern, maximales Gebot (Budget + 30 % Teamwert),
Käufe, Verkäufe, Prämien mit Aufteilung (`tagesbonus`, `spieltagspraemien`, `transferpraemien`) und bei dir die
`abweichung` (echtes Konto minus Schätzung). Es bleibt eine Schätzung: Admin-Boni, verpasste Tagesboni und
Profil-Erfolge sind für andere nicht sichtbar.

**Prämien in Reichweite:** Kickbase zahlt Erfolgsprämien, unter anderem für Transfergewinne (Kauf und Verkauf über
den Transfermarkt, Gewinn ab 3 / 5 / 10 / 25 Mio. € bringt 250.000 / 500.000 € / 1 Mio. / 2 Mio. €) und für einzelne
Spieler mit 200 / 300 / 400 / 500 Punkten an einem Spieltag (100.000 / 500.000 € / 1 Mio. / 2 Mio. €). Der Sensor listet
deine Spieler, die beim Verkauf jetzt eine Prämie bringen oder höchstens 1,5 Mio. € unter der nächsten Gewinnstufe
liegen (Gewinn = Marktwert − dein Kaufpreis, zugeloste Spieler zählen nicht), dazu Kader- und Marktspieler mit
Punkte-Prämien in den letzten 4 Spieltagen (Ø je Spieltag). Gezählt wird nur die höchste Stufe. Die Kickpilot-Karte
zeigt die Liste im Abschnitt *Prämien in Reichweite*.

**Events** für eigene Automationen:

- `kickbase_vorschlaege`: neue Vorschläge (`art`, `plan_id`, `anzahl`, `spieler`, …)
- `kickbase_ausgefuehrt`: Ergebnis einer Ausführung (`art`, `quelle`, `trockenlauf`, `protokoll`)

Eigene Automationen brauchst du nicht. Nachrichten und Bestätigungen erledigt die Integration selbst.

## Empfohlener Start

1. Integration einrichten. Der **Trockenlauf ist an**, es passiert also nichts Echtes.
2. Eine Woche lang die Nachrichten und das Logbuch beobachten: Passen die Vorschläge zu deiner Einschätzung?
3. Erst dann den Trockenlauf ausschalten und halbautomatisch weiterspielen.
4. Vollautomatik nur, wenn du den Vorschlägen wirklich vertraust, und mit niedrigen Grenzen.

## Mac-App

Kickpilot gibt es auch als native macOS-App. Sie eignet sich für die ausführliche Analyse am Schreibtisch:

- **Mein Team:** Budget, Teamwert, 24-h-Marktwertänderung, sortierbare Kadertabelle, Spieler per Rechtsklick (oder in den Details) direkt an Kickbase verkaufen – immer mit Bestätigung, nie unter die Mindestbesetzung
- **Transfermarkt:** Filter, Suche, Punkte pro Mio. €, Ablaufzeiten, Gebote abgeben und zurückziehen
- **Liga und Kader-Analyse:** alle Kader im Vergleich, Details pro Manager mit Kaufpreis und Gewinn seit Kauf je Spieler, geschätzte Konkurrenz-Budgets seit dem letzten Reset
- **Transfers:** Käufe, Verkäufe und Gewinne aller Manager, Aufpreis gegenüber dem Marktwert am Kauftag
- **Automatik:** dieselben Vorschläge wie in Home Assistant (auch *Prämien in Reichweite*), mit Backtest über 120 Tage
- **Spielerdetails:** Marktwertverlauf der letzten 12 Monate, Startelf-Einsätze in den letzten 5 Spielen

**Voraussetzungen:** macOS 13 (Ventura) oder neuer, Swift 5.9 oder neuer
(`xcode-select --install` installiert die Command Line Tools).

```bash
git clone https://github.com/bjoern80-sudo/Kickpilot.git
cd Kickpilot
./build.sh
open Kickpilot.app
```

Die Versionsnummer (1.x, unter „Über Kickpilot“) zählt mit jedem Commit hoch; dafür braucht
`build.sh` die volle Git-Historie (nicht mit `--depth` klonen).

Danach kannst du `Kickpilot.app` in den Ordner „Programme“ ziehen. Das Passwort liegt im
macOS-Schlüsselbund, wenn du „merken“ aktivierst.

## Sicherheit und Datenschutz

- Kickpilot verbindet sich nur mit `api.kickbase.com`. Es gibt keinen eigenen Server, kein Tracking.
- **Home Assistant:** Die Zugangsdaten liegen in der HA-Konfiguration auf deinem Gerät und sind damit
  auch in deinen HA-Backups enthalten.
- **Mac-App:** Das Passwort liegt im macOS-Schlüsselbund.
- Schreibende Aktionen (Gebote, Verkäufe) gibt es nur mit Bestätigung oder über einen ausdrücklichen
  Aktionsaufruf, im Trockenlauf gar nicht.
  Die Vollautomatik ist standardmäßig aus.
- Einige schreibende API-Aufrufe sind aus [kickbase-mcp](https://github.com/behretv/kickbase-mcp)
  übernommen und noch nicht in jeder Situation getestet. Deshalb ist der Trockenlauf am Anfang an.

## Entwicklung

```
custom_components/kickbase/   Home-Assistant-Integration (Python)
  planner.py                  Regeln und Vorschläge – 1:1 aus AutoTransfer.swift übertragen
  frontend/kickpilot-card.js  Dashboard-Karte (Web Component, ohne Build-Schritt)
  brand/                      Logos für HA
Sources/KickbaseMac/          macOS-App (SwiftUI, keine Fremdabhängigkeiten)
branding/                     Logo-Quelle (generate_logo.py) und PNG-Erzeugung
docs/                         Planung der HA-Integration
```

Regeländerungen müssen immer in `planner.py` **und** `AutoTransfer.swift` nachgezogen werden.
Fehler und Ideen gerne als [Issue](https://github.com/bjoern80-sudo/Kickpilot/issues).

## Lizenz

[MIT](LICENSE). Du darfst den Code frei verwenden, ändern und weitergeben. Es gibt keine Gewährleistung.

## Danke

Die Kenntnisse über die Kickbase-API stammen aus [behretv/kickbase-mcp](https://github.com/behretv/kickbase-mcp).

„Kickbase“ ist eine Marke ihres Inhabers. Dieses Projekt steht in keiner Verbindung zu Kickbase und
wird von Kickbase weder unterstützt noch geprüft.
