# SplatTwin

Projekt im Modul CVAI: eine Person als Gaussian Splat aufnehmen und live per Kamera-Tracking bewegen.

```
Aufnahme            Rekonstruktion                       Live-Avatar
Mac-App        ──►  splattwin process                ──►  Mac-App: Kamera → Pose → Filter → Punkte
und iPhone          Video → Masken → COLMAP → Brush       live.html: Bühne mit zwei Presentern und Folien
                    → splat.ply, splat.json, rig.json     (Skelett → Splat im Browser)
```

| Ordner | Inhalt |
|---|---|
| [`web/`](web/) | Seiten in TypeScript (Vite): Bühne, Regie, Viewer |
| [`python/`](python/) | Paket `splattwin`: Pipeline (Video → Splat) und lokaler Server |
| [`contracts/`](contracts/) | Datenformate zwischen den Teilen als JSON-Schema |
| [`app/`](app/) | Mac- und iPhone-App: Kameras, geführte Aufnahme und Live-Tracking, siehe [`app/README.md`](app/README.md) |
| [`docs/`](docs/) | [Spickzettel](docs/spickzettel.md), [Architektur](docs/architektur.md), [Konventionen](docs/konventionen.md), [Anforderungen an die App](docs/app-anforderungen.md), [Notizen zum SMPL-Avatar](docs/notizen-smpl-avatar.md), [Notizen zum Zwei-Kamera-Tracking](docs/notizen-stereo-tracking.md) |
| [`project-documentation/`](project-documentation/) | Verlauf und Entscheidungen des Projekts |
| `data/` | Aufnahmen, Läufe und Tools, **nicht im Repo** |

## Einrichten nach dem Klonen

Voraussetzungen (Homebrew): `uv`, `node` (ab 22), `ffmpeg`, `colmap` (getestet mit COLMAP 4.2). Für die Apps
zusätzlich Xcode 26.

```sh
brew install uv node ffmpeg colmap
make setup        # Python-Umgebung (uv sync), npm-Pakete, Seiten bauen
```

`make` allein zeigt alle Ziele.

**Python:** Alles Python-seitige teilt eine Umgebung (`.venv` im Projektordner). Die genauen Versionen
stehen in `uv.lock`; Python 3.12 ist über `.python-version` festgelegt, weil es mediapipe nur bis 3.12 gibt.
Neue Pakete mit `uv add --package splattwin <paket>`, nicht mit `pip`.

**Web:** `web/` ist ein npm-Projekt. Neue Pakete mit `npm install <paket>` in `web/`.

### Tools in data/tools/

Grosse Dateien sind nicht im Repo. Die Pipeline erwartet Brush unter
`data/tools/brush/brush-app-aarch64-apple-darwin/brush_app` (getestet mit Version 0.3.0):

```sh
mkdir -p data/tools/brush && cd data/tools/brush
curl -LO https://github.com/ArthurBrussee/brush/releases/download/v0.3.0/brush-app-aarch64-apple-darwin.tar.xz
tar -xf brush-app-aarch64-apple-darwin.tar.xz
xattr -dr com.apple.quarantine brush-app-aarch64-apple-darwin   # sonst blockiert macOS das Programm
```

Das MediaPipe-Modell der Pipeline (`data/tools/pose_landmarker_heavy.task`) lädt sie beim ersten Gebrauch
selbst. Mit `SPLATTWIN_DATA=<ordner>` liegt `data/` woanders.

Die Mac-App braucht für Aufnahme und Tracking das Landmarkenmodell als CoreML-Modell in
`data/models/PoseLandmarksHeavy.mlpackage`. Einmal erzeugen, siehe
[`scripts/mediapipe-coreml/README.md`](scripts/mediapipe-coreml/README.md). Ohne das Modell startet beides
nicht, und die App sagt, was fehlt.

## Starten

```sh
make serve        # Seiten bauen, Server starten: http://127.0.0.1:8931
make dev          # zum Entwickeln: Server und Vite mit Neuladen (Adresse zeigt Vite)
```

Die Startseite verlinkt alle Seiten. Aufnahme und Live-Tracking laufen in der Mac-App
([`app/README.md`](app/README.md)); sie startet den Server bei Bedarf selbst. Den früheren Weg im Browser
(`tracking.html`, `capture.html`) gibt es seit [Entscheidung 0016](project-documentation/entscheidungen/0016-ein-weg-statt-zwei.md)
nicht mehr, der letzte Stand liegt im Git-Tag `browser-prototyp`.

### Splat aus einem Video

```sh
uv run splattwin splat video.mov --bg-start 1 --bg-seconds 4 --start 8 --end 26 --height 1.80
uv run splattwin rig video
```

Ergebnis in `data/runs/video/`, ansehen mit `viewer.html?run=video`, als Avatar in der Mac-App unter
«Tracking» den Lauf `video` wählen. Eine Aufnahme der App rechnet `uv run splattwin process <name>` in einem Schritt
(Splat, Kopf, Gelenke). Hinweise für gute Aufnahmen: [`docs/notizen-smpl-avatar.md`](docs/notizen-smpl-avatar.md).

### Avatar aus Fotos mit LHM++ (Versuch, RunPod)

```sh
make lhm FOTOS=<ordner mit fotos>
```

Rechnet auf einem gemieteten GPU-Pod einen Avatar auf SMPL-X, Ergebnis in `data/lhm/<name>/avatar.ply`.
Den Pod bedient [pod-do](https://github.com/slackers-dev/pod-do), die Aufgaben stehen in `pod-do.toml`.
Auf RunPod getestet, etwa 5 Minuten und 6 Rappen pro Avatar. Einrichten und Hinweise: [`scripts/pod-do/README.md`](scripts/pod-do/README.md).

### Mesh-Avatar von Avaturn (Versuch)

```sh
uv run splattwin avatar <datei.glb> <lauf>
```

Legt ein GLB von [Avaturn](https://avaturn.me) (Netz mit Skelett wie bei Mixamo) als Lauf ab:
`data/runs/<lauf>/avatar.glb` und `rig.json` aus dem Skelett. Ansehen mit `viewer.html?run=<lauf>`, als
Avatar in der Mac-App unter «Tracking» den Lauf wählen. Die Bühne zeigt dann das Netz statt eines Splats.
Der Mund öffnet sich nur, wenn das GLB den Blendshape `jawOpen` hat (der Befehl zeigt es an).

### Bewegung aus einem Video mit EasyMocap (Versuch, RunPod)

```sh
pod-do run easymocap <video> [name]                      # rechnet auf dem Pod, Ergebnis in data/mocap/easymocap/<name>/
uv run splattwin play <name> --slot A --run <lauf>       # spielt track.json auf der Bühne ab (Server muss laufen)
```

[EasyMocap](https://github.com/zju3dv/EasyMocap) passt das Körpermodell SMPL an ein Video mit einer Kamera
an, nur offline. Die Bewegung liegt danach als `track.json` im gemeinsamen Format für Bewegung aus einem
Video ([`contracts/track-smplx`](contracts/track-smplx.schema.json)), das auch andere Verfahren wie GVHMR
schreiben können. `splattwin play` rechnet daraus die Gelenke und schickt sie als Livebilder an die Bühne,
als kämen sie aus der Mac-App. So lässt sich dieselbe Bewegung neben dem Live-Tracking auf dem zweiten
Platz ansehen. `--loop` wiederholt, `--still` hält die Figur an ihrem Platz. Einrichten und Grenzen:
[`scripts/pod-do/README.md`](scripts/pod-do/README.md).

### Live-Präsentation (Bühne)

Zwei Presenter als Splat (oder Roboter) und die Folien in einem 3D-Raum, live für alle Zuschauer im
Browser. Übertragen werden nur Gelenkpunkte, etwa 110 bis 360 Bytes pro Bild, kein Video.

```sh
SPLATTWIN_PW_A=… SPLATTWIN_PW_B=… uv run splattwin serve --lan   # ohne Passwörter: zufällig, im Terminal
```

| Seite | Wer | Wozu |
|---|---|---|
| `live.html` | alle | Bühne: Platz A (links, mint) und B (rechts, blau), Leinwand, Ansichten, «Folie gross» fürs Handy |
| `login.html` | Presenter | Login für Platz A oder B, nur über eine Adresse, die mit `present.` beginnt; danach die Regie |
| `control.html` | Presenter | Regie: PDF hochladen, Folien umschalten (Pfeiltasten, Klicker), Bildrate pro Presenter |
| Mac-App, «Tracking» | Presenter | Kameras starten, Platz, Name und Lauf wählen, «An die Bühne senden» |

- **Am eigenen Rechner:** direkt über `127.0.0.1` darf man alles und wählt den Platz selbst. Den Login
  testen mit `http://present.localhost:8931/` (Chrome und Safari leiten `*.localhost` auf den eigenen Rechner).
- **Im Internet:** zwei Hostnamen auf denselben Server, z. B. mit einem Cloudflare-Tunnel:
  `splattwin.<domain>` für Zuschauer, `present.splattwin.<domain>` für Presenter, Server mit `--public`.
- **Zweiter Presenter am eigenen Mac:** in der Mac-App unter «Tracking» › «Bühne» bei «Server» die
  Presenter-Adresse eintragen (`present.splattwin.<domain>`, im selben WLAN `http://present.<adresse>:8931`)
  und das Passwort des Platzes. Die App meldet sich an und sendet auf diesem Platz. Der Lauf muss auf dem
  Rechner des Servers in `data/runs/` liegen; sein Name wird von Hand eingetragen.
- **Folien:** PowerPoint › Datei › Exportieren › PDF (Animationen gehen verloren). Liegt in `data/stage/`.
- **Splat vorgerechnet** (nur beim Weg über das Roboter-Skelett): Die Bühne rechnet die Zuordnung der
  Kleckse zum Skelett einmal und speichert sie als `data/runs/<lauf>/skin.bin`, wenn sie auf dem Rechner
  des Servers oder bei einem eingeloggten Presenter offen ist. Danach laden alle nur diese Datei (460 KB
  statt 2,7 MB PLY, kein Rechnen auf dem Handy). Vor einer Vorführung also die Bühne einmal selbst öffnen.
- **Ruckeln:** Bühne und Regie zeigen pro Presenter «B/s». Unter etwa 20: in der Mac-App unter «Tracking» ›
  «Status» Bildrate und Rechenzeit der Kameras prüfen, die App als Release bauen.

## Entwickeln

```sh
make check        # Lint, Typen, Tests (dasselbe wie die CI)
make swift-test   # Tests der App
```

Commits nach [Conventional Commits](https://www.conventionalcommits.org): `feat:`, `fix:`, `refactor:`,
`test:`, `docs:`, `build:`, `ci:`, `chore:`, mit Bereich in Klammern, wo es hilft (`feat(web): …`,
`fix(python): …`).

## Was nicht ins Repo kommt

Siehe `.gitignore`: `data/` (Aufnahmen, Läufe, Tools, Modelle), Bilder und Videos, `web/dist`, `node_modules`,
`.venv` und Caches.
