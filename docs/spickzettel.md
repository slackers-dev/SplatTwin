# Spickzettel

Alle Befehle im Projektordner. `<name>` ist der Name der Aufnahme, z. B. `kevatar`.

## Ansehen

```sh
make serve        # Seiten bauen, Server auf http://127.0.0.1:8931
```

| Seite | Adresse |
|---|---|
| Avatar ansehen | http://127.0.0.1:8931/viewer.html?run=exavatar-kevatar |
| LHM-Avatar | `?run=lhm-kevatar` |
| Bühne | http://127.0.0.1:8931/live.html |
| Regie (Folien) | http://127.0.0.1:8931/control.html |

Alle Läufe liegen in `data/runs/` (`ls data/runs`). Den Avatar mit der Kamera bewegen: in der Mac-App,
nächster Abschnitt. Die Mac-App startet den Server bei Bedarf selbst.

## Live-Tracking in der Mac-App

Einmalig das Modell der Körpererkennung nach `data/models/PoseLandmarksHeavy.mlpackage` legen (erzeugen
mit [`../scripts/mediapipe-coreml`](../scripts/mediapipe-coreml/README.md) oder von einem anderen Mac
kopieren), dann bauen (Details in [`../app/README.md`](../app/README.md)):

```sh
cd app
open Splattwin.xcodeproj
```

- In `app/Local.xcconfig` das eigene Entwicklerteam und einen eigenen Präfix eintragen.
- **Mac:** Schema «Splattwin», ▶.
- **iPhone (jedes Handy):** per Kabel anschliessen, Entwicklermodus einschalten (Einstellungen ›
  Datenschutz & Sicherheit), Schema «SplattwinKamera» und das Handy als Ziel wählen, ▶. Am Handy Kamera
  und lokales Netz erlauben.
- Für flüssiges Tracking als Release bauen, im Debug-Build ist der Posen-Prior zu langsam:
  ```sh
  xcodebuild -project Splattwin.xcodeproj -scheme Splattwin -configuration Release -derivedDataPath build build
  open build/Build/Products/Release/Splattwin.app
  ```

Koppeln (einmal pro Handy): Am iPhone «Splattwin Kamera» öffnen, oben rechts steht ein Code. Am Mac unter
**Kameras** das Handy wählen, Code eintragen, «Koppeln». Mit Kabel geht es auch, die Kachel zeigt dann
«· Kabel».

Tracking, unter **Tracking**:

1. Kamera wählen (Webcam des Macs oder ein gekoppeltes Handy).
2. «Tracking starten».
3. «Bühne öffnen» (öffnet `live.html`), unter «Bühne» Platz und bei **Lauf** z. B. `exavatar-kevatar`
   wählen (leer = Roboter), «An die Bühne senden» einschalten.
4. «Position zurücksetzen» (aufrecht stehen): die aktuelle Stelle wird die Mitte der Bühne, die Hüfthöhe
   das Stehen.

**Körper mit GVHMR, Finger mit WiLoR** (natürlichere Bewegung, braucht den GPU-Pod):

```sh
poddo run --detach gvhmr-server                                        # Server starten, läuft weiter
poddo logs -f                                                          # warten auf «bereit nach … s»
~/.local/share/uv/tools/poddo/bin/python scripts/pod-do/gvhmr_tunnel.py   # Tunnel, offen lassen
```

Dann in der App unter «Einstellungen» «Körper: GVHMR (Pod)». Danach `poddo down gvhmr`, sonst kostet der
Pod weiter. Einzelheiten: [`../scripts/pod-do/README.md`](../scripts/pod-do/README.md#gvhmr-live-streaming-server).

Zweite Kamera und EasyMocap sind Versuche und stehen in der App im zugeklappten Kasten «Versuche»
([`../app/README.md`](../app/README.md#versuche-zweite-kamera-und-easymocap)).

**Zweiter Presenter** (eigener Mac, der Server läuft beim ersten): unter «Bühne» bei «Server» die
Presenter-Adresse eintragen (`present.splattwin.<domain>`, im selben WLAN `http://present.<adresse>:8931`),
das Passwort seines Platzes und den Namen des Laufs. Der Lauf muss auf dem Rechner des Servers liegen.

**Ohne Kamera testen:** unter «Kameras» › «Hinzufügen» › «Videodatei als Kamera».

### Nur im Browser (entfernt)

Die Tracking-Seite `tracking.html` gibt es seit Entscheidung 0016 nicht mehr: Sie war der Prototyp, hatte
weder Körperregeln noch Posen-Prior und war langsamer als die App. Zum Nachschlagen:
`git checkout browser-prototyp`, dann `make serve`.

## Video vorbereiten (iPhone)

iPhone-Videos sind HDR. Die Pipeline wandelt sie nicht um, also vorher nach SDR:

```sh
avconvert --source data/videos/<video>.MOV --preset Preset3840x2160 --output data/videos/<video>_sdr.mov
```

Standbild an Sekunde 7.0:

```sh
ffmpeg -ss 7.0 -i data/videos/<video>_sdr.mov -frames:v 1 -q:v 2 bild.jpg
```

## Weg 1: LHM++ (Fotos → Avatar, RunPod, etwa 10 min)

1. 4 bis 16 Standbilder rundherum (vorne, Seiten, hinten, schräg), ganze Person im Bild.
2. **Auf die Person zuschneiden und verkleinern**, sonst reicht der GPU-Speicher nicht (4K-Bilder →
   Abbruch). Beispiel für 4K hochkant, Person in der Mitte:
   ```sh
   mkdir -p data/fotos/<name>-crop
   for f in data/fotos/<name>/*.jpg; do
     ffmpeg -v error -y -i "$f" -vf "crop=1500:2500:700:1080,scale=750:1250" -q:v 2 "data/fotos/<name>-crop/$(basename "$f")"
   done
   ```
   Den Ausschnitt (`crop=Breite:Höhe:x:y`) an die Aufnahme anpassen.
3. Starten:
   ```sh
   poddo run lhm data/fotos/<name>-crop <name>
   ```

Ergebnis: `data/lhm/<name>/avatar.ply`, für den Viewer in `data/runs/lhm-<name>/`.

## Weg 2: ExAvatar (Video → Avatar mit Händen und Mimik, RunPod, etwa 8 h)

Aufnahme nach [`drehbuch-exavatar.md`](drehbuch-exavatar.md), Kamera fest.

1. Video in Full HD und SDR:
   ```sh
   mkdir -p data/exavatar/<name>
   avconvert --source data/videos/<video>.MOV --preset Preset1920x1080 --output /tmp/v.mov
   ffmpeg -i /tmp/v.mov -c copy -an data/exavatar/<name>/video.mp4
   ```
2. Bildlisten: nur Bilder, auf denen die ganze Person zu sehen ist (Bildnummern ab 0, bei 30 fps
   ist Bild 120 = Sekunde 4). Das Fitting löscht alle Bilder, die nicht in `frame_list_all.txt` stehen.
   ```sh
   cd data/exavatar/<name>
   seq 120 3 1452 > frame_list_all.txt     # 10 Bilder pro Sekunde
   seq 120 6 1452 > frame_list_train.txt   # 5 Bilder pro Sekunde
   seq 123 60 1452 > frame_list_test.txt   # Auswahl aus all
   cd -
   ```
3. Körpermodelle: Die ZIPs von SMPL-X, FLAME und SMPL liegen in `data/models/mpi/` (einmalig, schon
   erledigt).
4. Starten (Terminal und Laptop dürfen danach zu):
   ```sh
   poddo run exavatar <name> --gpu "NVIDIA L4" --gpu "NVIDIA RTX A5000"
   ```
5. Am nächsten Tag abholen:
   ```sh
   poddo jobs        # Stand aller Jobs
   poddo attach      # Ergebnis vom Volume nach data/exavatar/<name>/avatar/ holen
   uv run python scripts/pod-do/lhm_zum_viewer.py <name> exavatar   # nach data/runs/exavatar-<name>/
   ```
   Der letzte Schritt läuft nach `attach` nicht von selbst.

Ergebnis: `data/runs/exavatar-<name>/splat.ply`. Die Bilder in Ruhehaltung (`0.png`, `12.png`, `25.png`,
`37.png`) liegen in `data/exavatar/<name>/avatar/`. Im Viewer steht der Avatar mit gespreizten Beinen,
deshalb zeigt `splat.json` eine zu kleine Grösse. Die echte Grösse steckt im SMPL-X-Körper.

## Weg 3: Avaturn (Selfie → Mesh)

Auf [avaturn.me](https://avaturn.me) aus einem Selfie einen Avatar erstellen, **mit Outfit** als GLB
exportieren (ohne Outfit fehlt der Körper unter den Kleidern) und als `data/runs/<name>/avatar.glb` ablegen.
Der Ordner erscheint in der App unter «Lauf».

## Erster Weg: Brush (Drehung → Splat, lokal)

Nur für nahe, starre Drehungen (Drehstuhl, Person füllt 70 bis 80 % der Bildhöhe). Bei kevatar
gescheitert, siehe [`notizen/smpl-avatar.md`](../project-documentation/notizen/smpl-avatar.md) Abschnitt 5.

```sh
uv run splattwin splat <video> --bg-start 0 --bg-seconds 4 --start 8 --end 26 --height 1.77
uv run splattwin rig <name>
```

## RunPod (poddo)

```sh
poddo jobs              # Jobs und Fortschritt
poddo logs -n 200       # letzte Zeilen des Logs (-f: weiter mitlesen)
poddo attach            # wieder an den Job hängen oder Ergebnis holen
poddo status            # Guthaben, laufende Pods
poddo down              # Pod sofort löschen
poddo check             # Konfiguration und freie GPUs
```

Ein Pod löscht sich selbst nach 20 min Leerlauf (60 min, solange Ergebnisse nicht abgeholt sind),
spätestens nach `max_hours` aus `pod-do.toml`. Ergebnisse bleiben 30 Tage auf dem Volume.

## Entwickeln

```sh
make setup        # einmalig: Python, npm, Seiten bauen
make dev          # Server und Vite mit Neuladen
make check        # vor jedem Commit
```
