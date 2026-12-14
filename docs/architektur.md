# Architektur

## Datenfluss

```
            ┌──────────────── Aufnahme ────────────────┐
            │ app/ (Mac-App steuert, iPhone als Kamera)  │
            └──────────────────────┬───────────────────┘
                     data/captures/<name>.json + Videos      (contracts/capture)
                                   ▼
            ┌──────────────── Rekonstruktion ───────────┐
            │ python: splattwin process                  │
            │ frames → masks → COLMAP → Brush → align → rig │
            └──────────────────────┬───────────────────┘
               data/runs/<lauf>/splat.ply, splat.json, rig.json   (contracts/run-*)
                                   ▼
            ┌──────────────── Live-Tracking ────────────┐
            │ Mac-App (app/Kit)                          │
            │ Kamera → MediaPipe → Messung → Filter      │
            │   → Körperregeln, Posen-Prior              │
            └──────────────────────┬───────────────────┘
              WebSocket /ws/send (binär, live/protocol.ts; contracts/live-frame, stage-meta)
                                   ▼
            ┌──────────────── Bühne ─────────────────────┐
            │ server/stage.py: letzter Stand je Platz A/B, Folien  │
            └──────────────────────┬───────────────────┘
                     WebSocket /ws/stage (+ contracts/stage-slides)
                                   ▼
        web: live.html (Bühne für alle)   control.html (Regie: Folien)
        Punkte (mit GVHMR auch Gelenkwinkel) → Skelett → Splat (avatar/)
```

Die Naht zwischen Rekonstruktion und Avatar ist der Lauf-Ordner, die Naht zwischen Tracking und Bühne das
Livebild (`contracts/live-frame`). Alle drei Teile lassen sich getrennt entwickeln und testen: die
Pipeline mit vorhandenen Aufnahmen, das Tracking mit einem Video als Kamera, die Bühne mit einem
vorhandenen Lauf.

Aufnahme und Tracking gab es bis Entscheidung 0016 auch im Browser (`capture.html`, `tracking.html`).
Dieser Prototyp ist entfernt; der letzte Stand liegt im Git-Tag `browser-prototyp`.

## Prozesse und Ports

| Was | Wo | Port |
|---|---|---|
| Server (`uv run splattwin serve`, FastAPI mit uvicorn) | liefert `web/dist` und `data/runs`, API | 8931 |
| Vite (`npm run dev` in `web/`) | nur beim Entwickeln, leitet `/api` und `/runs` an 8931 weiter | 5173 |
| iPhone-App | Verbindung zur Mac-App (Bonjour `_splattwin._tcp`, per Kabel 48931 und 48930) | dynamisch |

Die Mac-App startet den Server bei Bedarf selbst (`app/Mac/LocalServer.swift`) und beendet ihn mit sich.

### API des Servers

Interaktive Doku im Browser: `http://127.0.0.1:8931/api/docs` (nur auf diesem Rechner).

| Methode, Pfad | Zweck | Vertrag |
|---|---|---|
| `GET /runs/<lauf>/…` | Dateien eines Laufs | `run-splat`, `run-rig` |
| `POST /api/chessboard?cam=A&reset=1` | ein Bild des Schachbretts | |
| `POST /api/calibrate?cam=A` | Kameradaten aus den gesammelten Bildern | `intrinsics` |
| `WS /ws/send?slot=A` | Tracking der Mac-App: Bilder binär, Name und Lauf als Text | `live-frame` (binär), `stage-meta` |
| `WS /ws/stage` | Bühne und Regie: Folien, Plätze, Bilder mit Platz-Byte | `stage-slides`, `stage-meta`, `live-frame` |
| `POST /api/slides?name=…` | Folien als PDF hochladen | `stage-slides` |
| `POST /api/slide` | `{page}` umschalten oder `{pages}` melden | `stage-slides` |
| `GET /stage/slides.pdf?v=<doc>` | das PDF | |
| `POST /api/skin?run=…`, `GET /runs/<lauf>/skin.bin` | vorgerechneter Splat (`avatar/skin-cache.ts`) | |
| `POST /api/login`, `POST /api/logout` | Presenter-Login (nur über `present.<Adresse>`) | |
| `GET /api/info` | Adressen im WLAN, Anzahl Zuschauer, eigener Platz | |

Wer was darf, steht in `server/access.py`, durchgesetzt von `Guard` in `server/app.py` (für HTTP und
WebSockets): dieser Rechner alles; Presenter nach dem Login über eine Adresse, die mit `present.` beginnt,
ebenfalls, aber sie senden immer auf ihrem eigenen Platz (die Mac-App meldet sich dafür selbst an,
`LiveSender`); alle anderen nur, was
`REMOTE_ALLOWED` erlaubt (Bühne, ihre Dateien, fertige Läufe, Folien-PDF), nur lesend. Ein Tunnel kommt
zwar auch von 127.0.0.1, zählt aber wegen seiner Weiterleitungs-Header und des fremden Hostnamens nicht als
dieser Rechner. Fehler kommen immer als `{"error": "…"}` zurück, so wie die Seiten sie anzeigen.

Caching (`cache_control` in `app.py`): Vite-Dateien unter `/assets/` (mit Hash im Namen) ein Jahr, Modelle
und das Folien-PDF einer Fassung (`?v=`) einen Tag, Seiten und Läufe mit Nachfrage (304), API und
WebSockets nie. Hinter Cloudflare kommen die grossen Dateien so aus dem Cache statt von diesem Rechner.

Die Bühne (`server/stage.py`) läuft mit `asyncio`: Pro Kanal (Platz A, B, Plätze, Folien) zählt nur der
neueste Stand, ein langsamer Zuschauer bekommt nur weniger Bilder statt einer wachsenden Verzögerung. Der
Server liest die Bilder nicht, er prüft nur ihre Länge (`frame_ok`). Folien und Plätze liegen in
`data/stage/` und überleben einen Neustart, damit die Bühne die Splats schon beim Öffnen laden kann. Beim
Beenden schliesst der Server zuerst alle Zuschauer-Streams, damit uvicorn ohne Abbruch herunterfährt.
OpenCV-Arbeit (Kalibrierung) läuft in einem Thread-Pool, damit der Live-Teil nicht stockt.

## Web (`web/src`)

Der Browser erkennt und trackt nichts: Er empfängt die Punkte und baut daraus den Avatar.

| Ordner | Aufgabe | Darf benutzen |
|---|---|---|
| `core/` | ohne DOM und Bibliotheken: Überblendung von Live-Bildern, Kopfdrehung mischen, Indizes der Körperpunkte | nur `contracts` |
| `contracts/` | aus `contracts/*.schema.json` erzeugte Typen | – |
| `avatar/` | three.js: Roboter, Retargeting, Splat-Skinning (Roboter-Skelett mit `skin.bin`, oder SMPL-X bei Avataren von LHM++ und ExAvatar), Mesh-Avatar (`avatar.glb`), Raum der Bühne, Presenter | `core`, `contracts`, `live` (Typen) |
| `live/` | Binärformat der Live-Bilder, Empfang über WebSockets, `/api/info` | `core`, `contracts` |
| `slides/` | Folien-PDF laden und Seiten zeichnen (pdf.js) | – |
| `ui/` | kleine Helfer für die Seiten (DOM) | – |
| `pages/` | eine `main.ts` pro Seite (`live`, `control`, `viewer`, `login`): verdrahtet Bedienelemente und Module | alles |

Die Regeln setzt ESLint durch (`no-restricted-imports` in `web/eslint.config.js`). `core` hat zusätzlich
ein eigenes TypeScript-Projekt ohne DOM: ein Zugriff auf `window` oder ein Videoelement scheitert dort
schon beim Kompilieren. Punkte kommen als `Vec3` (Arrays) aus dem Livebild und werden mit
`avatar/points.ts` zu three.js-Vektoren.

`live/protocol.ts` ist die Referenz für das Binärformat; `LiveProtocol.swift` in der App erzeugt Byte für
Byte dasselbe (Golden-Fixture `app/Kit/Tests/fixtures-gen/live-frames.json`).

**Splat-Avatar.** `avatar/splat-avatar.ts` hängt einen Splat an das getrackte Skelett. Hat der Lauf eine
`smplx.json` (Avatar von LHM++ oder ExAvatar), übernimmt `avatar/smplx-avatar.ts`: Es baut das
SMPL-X-Skelett mit den Namen des Mixamo-Skeletts und verformt jeden Klecks mit den mitgelieferten Gewichten
(`smplx_skin.bin`). Das Skelett hängt als Mitläufer am Retargeter des Roboters (`Retargeter.followers`)
und bekommt dieselben Punkte; die Bühne ruft weiter nur den Roboter auf. Ohne `smplx.json` gilt der alte
Weg: Kleckse auf die Glieder des Roboters legen und dessen Gewichte übernehmen. Diese Zuordnung rechnet
die Bühne einmal und speichert sie als `skin.bin` (`/api/skin`), wenn sie beim Server-Rechner oder einem
eingeloggten Presenter offen ist. Welcher der beiden Wege bleibt, ist offen (Entscheidung 0007).

**Mesh-Avatar.** Hat der Lauf ein `avatar.glb` (Netz mit Skelett wie bei Mixamo, z. B. von Avaturn),
zeigt `avatar/mesh-avatar.ts` dieses Netz statt Splat und Roboter. Sein Skelett hängt wie das von SMPL-X
als Mitläufer am Retargeter des Roboters; Ruhehaltung (T oder A) und Proportionen dürfen beliebig sein.
Die Knochen am Ende der Finger, die Avaturn weglässt, werden ergänzt. Hat das Netz den Blendshape
`jawOpen` (ARKit), öffnet `face.jaw` damit den Mund. Den Lauf legt `splattwin avatar <datei.glb> <lauf>`
an, samt `rig.json` aus dem Skelett für die Körperregeln der Mac-App. Der Viewer zeigt das Netz in seiner
Ruhehaltung.

**Höhe.** Das Livebild trägt die Höhe der Hüfte relativ zum Stehen (`height`, gemessen in der App,
Entscheidung 0011). `Retargeter.apply(P, hands, { height })` stellt die Figur auf diese Höhe und knickt die
Beine mit Zwei-Knochen-IK, damit die Füsse auf dem Boden bleiben. Ohne Höhe gilt: tiefster Fuss auf dem
Boden.

**Überblendung.** Die Bühne spielt die Bilder mit kurzer Verzögerung im Takt des Senders ab und blendet
zwischen ihnen (`core/blend.ts`), damit die Bewegung auch bei 10 bis 30 Bildern pro Sekunde flüssig ist.

**Arme auf der Bühne.** Fehlt ein Ellbogen oder Handgelenk, hängt der Arm entspannt statt in der
Ruhehaltung des Modells (T-Pose), ein auftauchendes Gelenk blendet in etwa 0,25 s weich ein
(`Retargeter.aimArms`). Die Hand dreht sich höchstens 50° gegenüber dem Unterarm.

## Mac-App (`app/`)

`app/Kit` ist ein Swift-Paket für beide Apps (Verbindung, Kameras, Erkennung, Tracking, Ablauf der
Aufnahme), `app/Mac` die Oberfläche der Mac-App, `app/iOS` die Kamera-App. Aufbau, Bedienung und
Verbindung zum iPhone stehen in [`../app/README.md`](../app/README.md).

Die Erkennung ist für Aufnahme und Tracking dieselbe: ein `CameraPoseDetector` pro Kamera liefert
`PoseFrame` (33 Körperpunkte im Bild und in der Welt, Hände, Kopf).

- **Aufnahme:** `PoseObservation(frame:)` macht daraus, was der geführte Ablauf braucht (Person da, gut im
  Bild, Blickrichtung), `FlowEngine` führt durch die Phasen und zählt die Drehung. `app/Mac/CapturePose.swift`
  hängt die Erkennung an die Kameras, solange die Seite «Aufnahme» offen ist oder eine Aufnahme läuft.
- **Tracking** (Entscheidung 0012), pro Bild von Kamera A:

```
CameraSource (Mac-Kamera 4:3, iPhone 0,5×)  →  JPEG mit Aufnahmezeit
  → CameraPoseDetector         Körper: MediaPipe heavy (CoreML) auf einem Ausschnitt um die Person,
                               geglättet wie MediaPipe; Vision nur zum Wiederfinden, für Hände und Gesicht
  → LiveTracker.stepA
      MeasurementGate          Sprungsperre, vertauschte Arme/Beine (eine Kamera)
      Kalman bzw. EKF, One-Euro, PoseHold (verlorene Gelenke einfrieren)
      applyPrior               gelernter Posen-Prior (CMU): unsichere und unpassende Glieder ergänzen
      constrainBody            Knochenlängen (vom Avatar, rig.json) und Gelenkwinkel
      limitBody                Hände nicht in Rumpf und Kopf, Knie nicht durchgestreckt
  → LiveFrameBuilder → LiveSender (/ws/send, bei einem Server auf einem anderen Rechner mit Presenter-Login)
```

Mit zwei Kameras kalibriert der Tracker sie aus den Gelenken der Person (12 s bewegen) und trianguliert;
der EKF korrigiert mit jedem Bildpunkt einzeln. Die Kameras dürfen beliebig zueinander stehen.

| Datei | Inhalt | Entscheidung |
|---|---|---|
| `Detection/MediaPipeLandmarker.swift` | Ausschnitt, CoreML-Modell, Rückrechnung, Glättung | 0013 |
| `Detection/CameraPoseDetector.swift` | Erkennung pro Kamera: Körper mit MediaPipe, Hände und Gesicht mit Vision | 0012, 0013, 0016 |
| `Detection/CaptureObservation.swift` | Beobachtung für die geführte Aufnahme | 0016 |
| `Tracking/Body/BodyConstraints.swift` | Sprungsperre, Seiten, Knochenlängen, Gelenkwinkel, Kopf | 0014 |
| `Tracking/Body/PosePrior.swift`, `Resources/pose-prior.json` | Posen-Prior | 0015 |
| `Tracking/Tracker.swift` | Ablauf pro Bild | 0012 |
| `Tracking/Core/` | Kalman, EKF, Stereo-Kalibrierung, Messung, One-Euro | 0012 |
| `Live/LiveSender.swift` | WebSocket zum Server, Presenter-Login | 0016 |

Das MediaPipe-Modell liegt nicht im Repo (`data/models/PoseLandmarksHeavy.mlpackage`, erzeugen mit
`scripts/mediapipe-coreml`) und ist Pflicht. Der Prior liegt im Repo, neu trainieren mit
`scripts/pose-prior`. `LiveTracker.bodyRules = false` schaltet Körperregeln und Prior ab, nur für die
Tests gegen die eingefrorenen Zahlen des Browser-Prototyps (`app/Kit/Tests/fixtures-gen/README.md`). Die
Hüfthöhe geht nur mit gemessener Hüfte an die Bühne.

Tracker, Filter und Messung sind aus dem TypeScript des Prototyps portiert; Kommentare wie «Port von
ekf.ts» verweisen auf den Git-Tag `browser-prototyp`.

## Python (`python/src/splattwin`)

| Paket | Aufgabe |
|---|---|
| `io/` | COLMAP-Modelle und PLY-Dateien lesen und schreiben, GLB lesen (Skelett, Netze, Blendshapes), Livebild im Binärformat schreiben (`live_frame`, wie `web/src/live/protocol.ts`) |
| `geometry/` | Triangulation aus vielen Sehstrahlen, Umeyama, Quaternionen |
| `vision/` | MediaPipe-Körperpunkte (in 3D trianguliert), Freistellen mit rembg und Hintergrundbild |
| `pipeline/` | ein Modul pro Schritt: `frames`, `dataset`, `sfm`, `train`, `align`, `rig`, `merge_head`; `splat` und `process` setzen sie zusammen. `mesh_avatar` legt ein GLB als Lauf ab |
| `server/` | `calibration`, `stage` (Bühne), `access` (Login, wer darf was), `network`, `app` (FastAPI) |
| `mocap/` | Bewegung aus einer Datei abspielen (Versuch): `easymocap` rechnet das Ergebnis von EasyMocap in `track.json` um (`contracts/track-smplx`), `track` liest und schreibt die Datei und rechnet aus den SMPL-Parametern die Gelenke, `play` macht daraus Livebilder und schickt sie an `/ws/send` |
| `contracts.py` | Prüfung gegen `contracts/` |
| `paths.py` | Orte im Projektordner (`data/`, Tools) |
| `cli.py` | `splattwin serve \| process \| splat \| merge-head \| rig \| avatar \| track \| play` |

Abhängigkeiten nur in eine Richtung: `pipeline`, `server` und `mocap` benutzen `io`, `geometry` und
`vision`, nie umgekehrt. Die Schritte der Pipeline importieren sich nicht gegenseitig. `process` startet jeden Schritt
als eigenen Prozess (`python -m splattwin …`), damit ein fehlgeschlagener Kopf-Scan die Aufnahme nicht
abbricht und der Speicher freigegeben wird.

Die Ausgabe der Pipeline liest die Mac-App mit (`QualityReport` in
`app/Kit/Sources/SplattwinKit/CaptureStore.swift`): Zeilen wie `Registriert: X von Y Frames` nur
zusammen mit der App ändern.

## Tests

| Teil | Wie | Befehl |
|---|---|---|
| `web/src/core`, `web/src/live`, `web/src/avatar` | Binärformat, Überblendung, Retargeting, SMPL-X-Skelett und Mesh-Avatar | `npm test` |
| `python` | Geometrie, Ausrichtung, GLB und Mesh-Avatar, Schachbrett mit bekannter Brennweite, Server, Bühne (Login, Tunnel, WebSockets), Verträge, Livebild im Binärformat gegen die Testdaten des Swift-Ports, Abspieler (SMPL-Gelenke, Umrechnung von EasyMocap, `track.json` nach Vertrag, Senden an die Bühne) | `uv run pytest python` |
| `contracts` | jedes Beispiel passt zu seinem Schema, in Web und Python | beide oben |
| `app/Kit` | Verbindung, Uhren, Ablauf, Metadatei; Stereo-Kalibrierung, EKF und Tracker mit synthetischen Daten und gegen eingefrorene Zahlen des Browser-Prototyps; Erkennung, gezählte Drehung, Körperregeln und Prior auf Testvideos und mit absichtlich kaputten Posen | `make swift-test` |

Die Tests mit Videos brauchen das Modell und die Testaufnahmen (nicht im Repo) und werden sonst
übersprungen. Die Seiten und die Oberfläche der App haben keine automatischen Tests; die App lässt sich
ohne Kamera mit einem Video durchspielen (`--video <datei> --auto --stumm`, siehe `app/README.md`).
