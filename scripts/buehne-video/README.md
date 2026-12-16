# Bühnenvideo aus einem Handyvideo

Für die Präsentation ohne Live-Verbindung: Ein Handyvideo einer Person läuft wie eine Kamera durch die
App-Logik, die Livebilder gehen unverändert auf die echte Bühne, und das Ganze wird als Video gespeichert.
Gerechnet wird genau wie live, nur die Kamera ist ein Video und die Bühne wird Bild für Bild gefilmt.

```
Handyvideo ─► video.mp4 (aufrecht, SDR, 30 fps)
           ─► app/Kit Test BuehneAufnahme: CameraPoseDetector ─► LiveTrackingSession (─► GvhmrClient ─► Pod)
              ─► Livebilder wie an /ws/send (LiveProtocol, base64, mit Sendezeit) ─► aufnahme-<quelle>.json
           ─► web/buehne-video.html: Raum, Presenter, Leinwand wie live.html, Takt von aussen ─► MP4
```

## Wie live

- **Kamerabild:** längere Seite 960 px, JPEG-Qualität 0.6, 30 Bilder pro Sekunde, wie das Livebild einer
  Kamera im Tracking (`AppModel+Cameras`). Die Erkennung läuft im Takt der Kamera; ist sie langsamer, rückt
  die Aufnahmezeit nach (`frame_times`).
- **Einstellungen:** die gespeicherten der Mac-App auf diesem Rechner (Regler, Finger, Gesicht, Spiegeln,
  Posen-Prior), dazu die Knochenlängen aus `rig.json` des Laufs wie in der App. Ohne Mac-App: Standard mit
  Fingern.
- **Bühne:** dieselben Module wie `live.html` (`avatar/room`, `avatar/presenter`, `slides`), dieselbe
  Überblendung und Verzögerung. Jedes Livebild kommt zu seiner Sendezeit an, dann rechnet die Bühne wie in
  ihrer Bildschleife. Jedes Videobild zeigt die Bühne zur Aufnahmezeit des Kamerabilds daneben, die
  Verzögerung von live bleibt also drin.
- **GVHMR:** mit `--gvhmr` zusätzlich über den Pod (Körperwinkel `rot`, Fingerwinkel von WiLoR `handRot`),
  im selben Durchgang wie MediaPipe.

## Ablauf

Einmal pro Person (Video und Avatar-Lauf in `data/runs/<lauf>/`):

```sh
uv run python scripts/buehne-video/buehne_video.py vorbereiten kevin ~/Downloads/kevin.mp4 --name Kevin --lauf kevin-avaturn
uv run python scripts/buehne-video/buehne_video.py aufnehmen kevin          # nur MediaPipe, ohne Pod
```

Rendern (braucht Google Chrome; startet einen eigenen Server auf 8941 und Vite auf 5198, die Bühne auf
8931 bleibt unberührt):

```sh
uv run --with playwright python scripts/buehne-video/buehne_video.py rendern --a beni              # nur Platz A
uv run --with playwright python scripts/buehne-video/buehne_video.py rendern --b kevin             # nur Platz B
uv run --with playwright python scripts/buehne-video/buehne_video.py rendern --a beni --b kevin    # beide
```

Verzögerung Kamera bis Bühne einmal pro Person und Quelle messen (Armbewegung im Handyvideo gegen die des
Avatars, bester Versatz; braucht die Bildpunkte des Handyvideos, rechnet sie beim ersten Mal):

```sh
uv run --with playwright python scripts/buehne-video/buehne_video.py messen kevin --ab 6.5 --bis 36.5 --quelle gvhmr
```

Ergebnis in `data/buehne-video/`: `buehne-<personen>-<quelle>.mp4` (Bühne, 1920×1080) und
`…-mit-kamera.mp4` (Handyvideo von A links, von B rechts der Bühne).

Mit GVHMR und Fingern von WiLoR: Server und Tunnel starten wie in
[`scripts/pod-do/README.md`](../pod-do/README.md#gvhmr-live-streaming-server), dann

```sh
uv run python scripts/buehne-video/buehne_video.py aufnehmen beni --gvhmr
uv run python scripts/buehne-video/buehne_video.py aufnehmen kevin --gvhmr
poddo down gvhmr                                   # der Pod wird danach nicht mehr gebraucht
uv run --with playwright python scripts/buehne-video/buehne_video.py rendern --a beni --b kevin --quelle gvhmr
```

**Höhe:** Die App misst die Höhe der Hüfte relativ zum ersten ruhigen Stehen und hebt den Bezug nur an,
nie ab. Beginnt das Video mit dem Weg zur Kamera, kann der Bezug zu hoch landen, dann steht der Avatar die
ganze Zeit in den Knien. Live drückt man dafür aufrecht stehend «Position zurücksetzen»; hier dasselbe mit
`aufnehmen <person> --zuruecksetzen 15` (Sekunde im Video, mehrere möglich).

Die Hauptversion für die Präsentation (Kevin auf A, Beni auf B, Gehen zur Kamera und weg weggeschnitten):

```sh
uv run --with playwright python scripts/buehne-video/buehne_video.py messen kevin --ab 6.5 --bis 36.5
uv run --with playwright python scripts/buehne-video/buehne_video.py messen beni --ab 4 --bis 37.5
uv run --with playwright python scripts/buehne-video/buehne_video.py rendern --quelle gvhmr \
    --a kevin --ab-a 6.5 --bis-a 36.5 --b beni --ab-b 4 --bis-b 37.5 --kuerzer schneiden \
    --out data/buehne-video/buehne-kevin-beni-gvhmr-nah.mp4
```

Benis Aufnahme mit GVHMR stammt von vor `--zuruecksetzen` (Hüfte das ganze Video 14 cm zu tief, Knie
gebeugt). Ohne Pod lässt sich das beim Rendern nachholen, z. B. mit Benis Avatar von Avaturn oder LHM++:

```sh
uv run --with playwright python scripts/buehne-video/buehne_video.py rendern --quelle gvhmr \
    --a kevin --ab-a 6.5 --bis-a 36.5 --b beni --ab-b 4 --bis-b 37.5 --kuerzer schneiden \
    --lauf-b avaturn-1 --zuruecksetzen-b 16 --out data/buehne-video/buehne-kevin-beni-avaturn-gvhmr-nah.mp4
```

Vergleich der Finger für die Präsentation, je einmal mit und ohne MANO, nebeneinander gesetzt in
`data/buehne-video/haende-vergleich-beni.mp4`:

```sh
for f in punkte mano; do uv run --with playwright python scripts/buehne-video/buehne_video.py rendern \
    --quelle gvhmr --a beni --ab-a 17 --bis-a 32 --lauf-a "" --zuruecksetzen-a 16 --finger-a $f \
    --ansicht haende --breite 960 --out data/buehne-video/haende-beni-$f.mp4; done
```

Mit der Ansicht `nah` und zwei Plätzen ist die Bühne 2560×1080 breit: Die Plätze stehen 7 m auseinander,
in 16:9 wären die Avatare klein.

`aufnehmen --gvhmr` schreibt `aufnahme-gvhmr.json` und `aufnahme-mediapipe.json` aus derselben Erkennung.

## Optionen beim Rendern

| Option | Wirkung |
|---|---|
| `--lauf-a`, `--lauf-b` | anderer Avatar-Lauf als in `person.json`, ohne neue Aufnahme (`""` = Roboter) |
| `--name-a`, `--name-b` | anderer Name auf der Bühne |
| `--ab-a`, `--ab-b` | Video der Person erst ab dieser Sekunde (z. B. Gehen zur Kamera wegschneiden) |
| `--bis-a`, `--bis-b` | Video der Person nur bis zu dieser Sekunde (z. B. bevor sie aus dem Bild geht), danach gilt `--kuerzer` |
| `--kuerzer halten` | Standard: Das Video dauert so lang wie die längere Aufnahme, die kürzere bleibt am Ende in ihrer letzten Haltung stehen (die Zeit ihres Platzes steht still, darum wird der Presenter nicht «wartet») |
| `--kuerzer schneiden` | Video endet mit der kürzeren Aufnahme |
| `--folien x.pdf`, `--folie 3` | Folien auf der Leinwand, sonst der Platzhalter der Bühne («Gleich geht es los») |
| `--ansicht` | `nah` (Standard): feste Kamera eng um die Presenter, ganzer Körper mit etwas Rand, die Leinwand angeschnitten. `haende`: ganz nah an die Hände von Platz A, folgt ihnen weich. Sonst `publikum`, `buehne`, `folie`, `A`, `B` wie die Tasten 1 bis 5 der Bühne |
| `--versatz auto` | Standard: Handyvideo um die gemessene Verzögerung der Bühne später (aus `messen`), damit Kamera und Avatar gleichzeitig dasselbe tun. `--versatz 0` zeigt beide wie live, Zahl = Sekunden von Hand |
| `--ohne-ruhig` | Standort ohne Ruhighalten (`core/root-hold.ts`), zum Vergleich |
| `--finger-a`, `--finger-b` | `mano` (Standard): Fingerwinkel von WiLoR wie aufgenommen, `punkte`: ohne sie, Handpunkte von Apple Vision wie live ohne Server |
| `--ohne-fuesse` | Füsse nicht festhalten (`core/foot-plant.ts`), zum Vergleich |
| `--zuruecksetzen-a`, `--zuruecksetzen-b` | Hüfthöhe wie «Position zurücksetzen» zu dieser Sekunde (aufrecht stehen), für die ganze Aufnahme, ohne neu aufzunehmen |
| `--sekunden` | nur so viele Sekunden, zum Ausprobieren |

Eine Schleife der kürzeren Aufnahme gibt es nicht: Beim Sprung zurück liefe die Zeit im Livebild rückwärts,
das bringt die Überblendung der Bühne durcheinander.

## Dateien

| Datei | Inhalt |
|---|---|
| `data/buehne-video/<person>/video.mp4`, `person.json` | Video und Name, Lauf |
| `data/buehne-video/<person>/aufnahme-<quelle>.json` | Livebilder (`frames`: `time`, `b64`), `frame_times`, Einstellungen, Kennzahlen (`stats`) |
| `data/buehne-video/_server/` | Datenordner des eigenen Servers: `runs` verlinkt, eigene Folien |
| `app/Kit/Tests/SplattwinKitTests/BuehneAufnahme.swift` | Aufnahme, Umgebungsvariablen im Kopf der Datei |
| `web/buehne-video.html`, `web/src/pages/buehne-video/main.ts` | Bühne mit Takt von aussen, nur im Vite-Dev-Server |
