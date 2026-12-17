# SplatTwin

Projekt im Modul CVAI: eine Person als 3D-Avatar aufnehmen und live per Kamera bewegen, auf einer Bühne
im Browser, die alle Zuschauer sehen.

## Was wir gebaut haben

Die Aufgabe hat drei Teile. Bei jedem haben wir unterwegs den Weg gewechselt:

| Teil | Am Schluss | Der Weg dorthin |
|---|---|---|
| **1 Avatar der Person** | Gaussian Splat auf dem Körpermodell SMPL-X: mit **LHM++** aus etwa 10 Fotos (5 min) oder mit **ExAvatar** aus einem Video (eine Nacht auf der GPU). Dazu **Avaturn** als Mesh aus einem Selfie. | Zuerst ein starrer Splat mit COLMAP und Brush, nachträglich an ein Roboter-Skelett gehängt: unscharf, sobald sich die Person bewegt, und Lücken an den Gelenken. |
| **2 Tracking** | Mac-App mit Webcam oder Handy. **MediaPipe** findet 33 Körperpunkte, Kalman- und One-Euro-Filter beruhigen sie. Für natürliche Bewegung rechnet **GVHMR** die Gelenkwinkel des Körpers und **WiLoR** die der Finger (MANO), beide auf einem GPU-Server. | Nur mit MediaPipe zittern die Glieder und ändern ihre Länge, weil die Tiefe aus einem Bild geraten ist. GVHMR schaut über ein Zeitfenster und liefert Winkel statt Punkte. |
| **3 Bühne** | `live.html` im Browser (three.js, Splat-Renderer Spark): zwei Presenter als Splat, Mesh oder Roboter, dahinter die Folien. Übertragen werden nur Gelenkdaten, etwa 110 bis 360 Bytes pro Bild, kein Video. | Von Anfang an so geplant, zuerst mit dem Roboter. |

```
Avatar (einmal pro Person)
  Fotos oder Video ─► LHM++ / ExAvatar auf einem GPU-Pod ─► data/runs/<lauf>/ (Splat, SMPL-X-Skelett)

Live
  Kamera ─► Mac-App: MediaPipe ─► Filter ─────────────────┐
              └─► GPU-Pod: GVHMR (Körper), WiLoR (Finger) ─┤  Punkte und Gelenkwinkel
                                                           ▼
                                   Server ─► live.html: Bühne für alle, control.html: Regie
```

Stand am 17.12.2026: Alle drei Teile laufen. Offen ist, welcher Avatar-Weg bleibt, dass das Tracking mit
GVHMR einen GPU-Server braucht und etwa eine halbe Sekunde verzögert, und ein Test mit allem zusammen live.

**Was wir sonst ausprobiert haben** (zweite Kamera, EasyMocap, Tracking im Browser und andere), steht mit
Begründung in [`project-documentation/versuche.md`](project-documentation/versuche.md). Der Code zur
zweiten Kamera und zu EasyMocap ist nicht mehr im Repo (Git-Tag `versuche-stereo-easymocap`).

## Aufbau des Repos

| Ordner | Inhalt |
|---|---|
| [`app/`](app/) | Mac- und iPhone-App: Kameras, Live-Tracking, geführte Aufnahme, siehe [`app/README.md`](app/README.md) |
| [`web/`](web/) | Seiten in TypeScript (Vite): Bühne, Regie, Viewer |
| [`python/`](python/) | Paket `splattwin`: lokaler Server und die Pipeline des ersten Wegs (Video → Brush-Splat) |
| [`scripts/`](scripts/) | Was auf dem GPU-Pod läuft (LHM++, ExAvatar, GVHMR, WiLoR) und Werkzeuge für Messungen und Videos, siehe [`scripts/README.md`](scripts/README.md) |
| [`contracts/`](contracts/) | Datenformate zwischen den Teilen als JSON-Schema |
| [`docs/`](docs/) | Wie es funktioniert: [Architektur](docs/architektur.md), [Konventionen](docs/konventionen.md), [Spickzettel](docs/spickzettel.md) mit allen Befehlen |
| [`project-documentation/`](project-documentation/) | Was wir gemacht haben und warum: [Verlauf](project-documentation/verlauf.md), [Entscheidungen](project-documentation/README.md), [Versuche](project-documentation/versuche.md), Notizen |
| `data/` | Aufnahmen, Läufe, Modelle und Tools, **nicht im Repo** |

## Einrichten nach dem Klonen

Voraussetzungen (Homebrew): `uv`, `node` (ab 22), `ffmpeg`. Für die Apps zusätzlich Xcode 26.

```sh
brew install uv node ffmpeg
make setup        # Python-Umgebung (uv sync), npm-Pakete, Seiten bauen
```

`make` allein zeigt alle Ziele.

**Python:** Alles Python-seitige teilt eine Umgebung (`.venv` im Projektordner). Die genauen Versionen
stehen in `uv.lock`; Python 3.12 ist über `.python-version` festgelegt, weil es mediapipe nur bis 3.12 gibt.
Neue Pakete mit `uv add --package splattwin <paket>`, nicht mit `pip`.

**Web:** `web/` ist ein npm-Projekt. Neue Pakete mit `npm install <paket>` in `web/`.

**Mac-App:** braucht das Landmarkenmodell von MediaPipe als CoreML-Modell in
`data/models/PoseLandmarksHeavy.mlpackage`. Einmal erzeugen, siehe
[`scripts/mediapipe-coreml/README.md`](scripts/mediapipe-coreml/README.md). Ohne das Modell starten weder
Aufnahme noch Tracking, und die App sagt, was fehlt.

**GPU-Pod:** LHM++, ExAvatar, GVHMR und WiLoR rechnen auf einer gemieteten GPU bei RunPod, bedient mit
[pod-do](https://github.com/slackers-dev/pod-do). Einrichten: [`scripts/pod-do/README.md`](scripts/pod-do/README.md).

## Starten

```sh
make serve        # Seiten bauen, Server starten: http://127.0.0.1:8931
make dev          # zum Entwickeln: Server und Vite mit Neuladen (Adresse zeigt Vite)
```

Die Startseite verlinkt alle Seiten. Das Live-Tracking läuft in der Mac-App
([`app/README.md`](app/README.md)); sie startet den Server bei Bedarf selbst.

### Live-Präsentation (Bühne)

```sh
SPLATTWIN_PW_A=… SPLATTWIN_PW_B=… uv run splattwin serve --lan   # ohne Passwörter: zufällig, im Terminal
```

| Seite | Wer | Wozu |
|---|---|---|
| `live.html` | alle | Bühne: Platz A (links, mint) und B (rechts, blau), Leinwand, Ansichten, «Folie gross» fürs Handy |
| `login.html` | Presenter | Login für Platz A oder B, nur über eine Adresse, die mit `present.` beginnt; danach die Regie |
| `control.html` | Presenter | Regie: PDF hochladen, Folien umschalten (Pfeiltasten, Klicker), Bildrate pro Presenter |
| Mac-App, «Tracking» | Presenter | Kamera starten, Platz, Name und Lauf wählen, «An die Bühne senden» |

- **Am eigenen Rechner:** direkt über `127.0.0.1` darf man alles und wählt den Platz selbst. Den Login
  testen mit `http://present.localhost:8931/` (Chrome und Safari leiten `*.localhost` auf den eigenen Rechner).
- **Im Internet:** zwei Hostnamen auf denselben Server, z. B. mit einem Cloudflare-Tunnel:
  `splattwin.<domain>` für Zuschauer, `present.splattwin.<domain>` für Presenter, Server mit `--public`.
- **Zweiter Presenter am eigenen Mac:** in der Mac-App unter «Tracking» › «Bühne» bei «Server» die
  Presenter-Adresse eintragen (`present.splattwin.<domain>`, im selben WLAN `http://present.<adresse>:8931`)
  und das Passwort des Platzes. Die App meldet sich an und sendet auf diesem Platz. Der Lauf muss auf dem
  Rechner des Servers in `data/runs/` liegen; sein Name wird von Hand eingetragen.
- **Folien:** PowerPoint › Datei › Exportieren › PDF (Animationen gehen verloren). Liegt in `data/stage/`.
- **Körper mit GVHMR, Finger mit WiLoR:** Server auf dem Pod und Tunnel starten
  ([`scripts/pod-do/README.md`](scripts/pod-do/README.md#gvhmr-live-streaming-server)), dann in der Mac-App
  unter «Tracking» › «Einstellungen» «Körper: GVHMR (Pod)» wählen. Ohne Pod rechnet die App mit MediaPipe.
- **Ruckeln:** Bühne und Regie zeigen pro Presenter «B/s». Unter etwa 20: in der Mac-App unter «Tracking» ›
  «Status» Bildrate und Rechenzeit prüfen, die App als Release bauen.
- **Ohne Live-Verbindung vorführen:** [`scripts/buehne-video`](scripts/buehne-video/README.md) macht aus
  einem Handyvideo ein Video der Bühne, gerechnet wie live (Erkennung und Tracking der App, dieselbe Bühne).

### Avatar erstellen

Jeder Weg legt einen Ordner `data/runs/<lauf>/` an. Ansehen mit `viewer.html?run=<lauf>`, auf die Bühne
stellen in der Mac-App unter «Tracking» › «Bühne» › «Lauf». Schritt für Schritt im
[Spickzettel](docs/spickzettel.md).

| Weg | Eingabe | Befehl | Dauer |
|---|---|---|---|
| **LHM++** | 4 bis 16 Fotos rundherum | `make lhm FOTOS=<ordner>` | etwa 5 min, 6 Rappen |
| **ExAvatar** | Video nach [Drehbuch](docs/drehbuch-exavatar.md) | `poddo run exavatar <name>` | etwa 9 h |
| **Avaturn** | Selfie auf [avaturn.me](https://avaturn.me) | Export als `data/runs/<name>/avatar.glb` | Minuten |
| **Brush** (erster Weg) | Drehung vor der Kamera nach [Drehbuch](docs/drehbuch-brush.md) | `uv run splattwin splat <video> …`, dann `uv run splattwin rig <name>` | lokal auf dem Mac |

LHM++ und ExAvatar liefern einen Splat mit SMPL-X-Skelett und Gewichten pro Gaussian (`smplx.json`,
`smplx_skin.bin`), den der Browser selbst verformt (`web/src/avatar/smplx-avatar.ts`). Der Brush-Splat ist
starr und wird nachträglich an das Roboter-Skelett gehängt. Dieser Weg braucht zusätzlich `colmap`
(`brew install colmap`, getestet mit 4.2) und Brush unter
`data/tools/brush/brush-app-aarch64-apple-darwin/brush_app` (getestet mit Version 0.3.0):

```sh
mkdir -p data/tools/brush && cd data/tools/brush
curl -LO https://github.com/ArthurBrussee/brush/releases/download/v0.3.0/brush-app-aarch64-apple-darwin.tar.xz
tar -xf brush-app-aarch64-apple-darwin.tar.xz
xattr -dr com.apple.quarantine brush-app-aarch64-apple-darwin   # sonst blockiert macOS das Programm
```

Eine Aufnahme aus der Mac-App («Aufnahme») rechnet `uv run splattwin process <name>` in einem Schritt
(Splat, Kopf, Gelenke). Das MediaPipe-Modell der Pipeline (`data/tools/pose_landmarker_heavy.task`) lädt
sie beim ersten Gebrauch selbst. Die Zuordnung der Kleckse zum Roboter-Skelett rechnet die Bühne einmal
und speichert sie als `data/runs/<lauf>/skin.bin`, wenn sie auf dem Rechner des Servers oder bei einem
eingeloggten Presenter offen ist; vor einer Vorführung mit einem Brush-Splat also die Bühne einmal selbst
öffnen. Mit `SPLATTWIN_DATA=<ordner>` liegt `data/` woanders.

## Entwickeln

```sh
make check        # Lint, Typen, Tests (dasselbe wie die CI)
make swift-test   # Tests der App
```

Commits nach [Conventional Commits](https://www.conventionalcommits.org) mit Bereich in Klammern, wo es
hilft (`feat(web): …`, `fix(python): …`). Regeln für Beiträge: [`docs/konventionen.md`](docs/konventionen.md).

## Was nicht ins Repo kommt

Siehe `.gitignore`: `data/` (Aufnahmen, Läufe, Tools, Modelle), Bilder und Videos, `web/dist`, `node_modules`,
`.venv` und Caches. Die Körpermodelle SMPL-X und MANO sind nur für Forschung und Studium freigegeben und
liegen deshalb nur unter `data/`.
