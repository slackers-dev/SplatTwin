# Architektur

## Datenfluss

```
            ┌──────────────── Avatar ────────────────────┐
            │ GPU-Pod (scripts/pod-do): LHM++ aus Fotos,  │
            │ ExAvatar aus einem Video → Splat auf SMPL-X │
            │ oder Avaturn: avatar.glb                    │
            │ erster Weg, lokal: Aufnahme in der Mac-App  │
            │ → splattwin process (COLMAP, Brush, rig)    │
            └──────────────────────┬───────────────────┘
               data/runs/<lauf>/splat.ply, splat.json, smplx.json oder rig.json   (contracts/run-*)
                                   ▼
            ┌──────────────── Live-Tracking ────────────┐
            │ Mac-App (app/Kit)                          │
            │ Kamera → MediaPipe → Messung → Filter      │
            │   → Körperregeln, Posen-Prior              │
            │ dazu vom GPU-Pod: Körper von GVHMR,        │
            │   Finger von WiLoR (contracts/gvhmr-stream)│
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

Die Naht zwischen Avatar und Bühne ist der Lauf-Ordner, die Naht zwischen Tracking und Bühne das
Livebild (`contracts/live-frame`). Alle drei Teile lassen sich getrennt entwickeln und testen: der Avatar
mit vorhandenen Fotos oder Aufnahmen, das Tracking mit einem Video als Kamera, die Bühne mit einem
vorhandenen Lauf.

Was nicht zum gezeigten Stand gehört (zweite Kamera, EasyMocap), steht in
[`../project-documentation/versuche.md`](../project-documentation/versuche.md) und ist hier als Versuch
markiert.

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
| `core/` | ohne DOM und Bibliotheken: Überblendung von Live-Bildern, Standort ruhig halten, Füsse festhalten, Kopfdrehung mischen, Indizes der Körperpunkte | nur `contracts` |
| `contracts/` | aus `contracts/*.schema.json` erzeugte Typen | – |
| `avatar/` | three.js: Roboter, Retargeting, Splat-Skinning (Roboter-Skelett mit `skin.bin`, oder SMPL-X bei Avataren von LHM++ und ExAvatar), Raum der Bühne, Presenter | `core`, `contracts`, `live` (Typen) |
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

**Höhe.** Das Livebild trägt die Höhe der Hüfte relativ zum Stehen (`height`, gemessen in der App,
Entscheidung 0011). `Retargeter.apply(P, hands, { height })` stellt die Figur auf diese Höhe und knickt die
Beine mit Zwei-Knochen-IK, damit die Füsse auf dem Boden bleiben. Ohne Höhe gilt: tiefster Fuss auf dem
Boden.

**Überblendung.** Die Bühne spielt die Bilder mit kurzer Verzögerung im Takt des Senders ab und blendet
zwischen ihnen (`core/blend.ts`), damit die Bewegung auch bei 10 bis 30 Bildern pro Sekunde flüssig ist.

**Standort.** Die Position am Boden (`pos`) kommt aus einer Kamera und schwankt in der Tiefe um 10 bis
20 cm von Bild zu Bild. Der Presenter bleibt darum stehen, solange die geglättete Position in einer Zone um
seinen Standort bleibt (seitlich 12 cm, in der Tiefe 30 cm), und geht erst bei einem echten Schritt weich
hinterher (`core/root-hold.ts`, Zeitkonstanten in Sekunden). Zum Vergleich `live.html?ruhig=0`.

**Füsse.** Die Hüfte steht am Standort, die Beine zeigen dorthin, wohin die Kamera sie misst. Diese Richtung
rauscht, und Gewicht verlagern oder Bücken bewegt die Beine unter der Hüfte, ohne Halt rutschten die Füsse
darum hin und her. Ein aufgesetzter Fuss bleibt jetzt stehen, wo er aufgesetzt hat, das Bein knickt per IK
dorthin (`core/foot-plant.ts`, im Retargeter in `standAt`). Erst wenn die Messung 25 cm weg ist, sich der
Fuss hebt oder das Bein nicht mehr hinreicht, macht er einen schnellen Schritt. Nach dem Bewegungsbegrenzer
wird das Bein nochmals zum Fuss gebeugt, sonst zöge ein springendes Knie den Fuss kurz mit. Der Presenter
setzt dafür den Standort vor dem Retargeting. Zum Vergleich `live.html?fuesse=0`.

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
- **Tracking** (Entscheidung 0012), pro Bild der Kamera:

```
CameraSource (Mac-Kamera 4:3, iPhone 0,5×)  →  JPEG mit Aufnahmezeit
  → CameraPoseDetector         Körper: MediaPipe heavy (CoreML) auf einem Ausschnitt um die Person,
                               geglättet wie MediaPipe; Vision nur zum Wiederfinden, für Hände und Gesicht
  → LiveTracker.stepA
      MeasurementGate          Sprungsperre, vertauschte Arme/Beine
      Kalman bzw. EKF, One-Euro, PoseHold (verlorene Gelenke einfrieren)
      applyPrior               gelernter Posen-Prior (CMU): unsichere und unpassende Glieder ergänzen
      constrainBody            Knochenlängen (vom Avatar, rig.json) und Gelenkwinkel
      limitBody                Hände nicht in Rumpf und Kopf, Knie nicht durchgestreckt
  → LiveFrameBuilder → LiveSender (/ws/send, bei einem Server auf einem anderen Rechner mit Presenter-Login)
```

**Körper vom Server.** Den Körper kann statt MediaPipe GVHMR auf dem Pod liefern (`BodySource`,
`LiveTrackingSession.setBodySource`, Entscheidung 0017, `GvhmrClient`). Das Bild wartet dann auf den
Körper, Hände, Gesicht und Position bleiben aus der eigenen Erkennung. Mit dem Körper kommen die
Gelenkwinkel von SMPL-X (0020) und die Fingerwinkel von WiLoR (0021) und gehen im Livebild mit (`rot`,
`handRot`). Nach 1 s ohne Antwort rechnet die App wieder mit MediaPipe.

**Versuche im Code.** Mit einer zweiten Kamera kalibriert der Tracker beide aus den Gelenken der Person
(12 s bewegen) und trianguliert; der EKF korrigiert mit jedem Bildpunkt einzeln (`Tracking/Core/Stereo.swift`,
`EKF.swift`). Darauf baut EasyMocap auf dem Mac auf (0019, `EasymocapClient`, `scripts/easymocap-live`): Es
passt SMPL an die Punkte beider Kameras an und liefert den Körper wie GVHMR. Beides steht in der App im
zugeklappten Kasten «Versuche».

| Datei | Inhalt | Entscheidung |
|---|---|---|
| `Detection/MediaPipeLandmarker.swift` | Ausschnitt, CoreML-Modell, Rückrechnung, Glättung | 0013 |
| `Detection/CameraPoseDetector.swift` | Erkennung pro Kamera: Körper mit MediaPipe, Hände und Gesicht mit Vision | 0012, 0013, 0016 |
| `Detection/CaptureObservation.swift` | Beobachtung für die geführte Aufnahme | 0016 |
| `Tracking/Body/BodyConstraints.swift` | Sprungsperre, Seiten, Knochenlängen, Gelenkwinkel, Kopf | 0014 |
| `Tracking/Body/PosePrior.swift`, `Resources/pose-prior.json` | Posen-Prior | 0015 |
| `Tracking/Tracker.swift` | Ablauf pro Bild | 0012 |
| `Tracking/Core/` | Kalman, One-Euro, Messung; für die zweite Kamera EKF und Stereo-Kalibrierung | 0012 |
| `Live/LiveSender.swift` | WebSocket zum Server, Presenter-Login | 0016 |
| `Live/RemoteBody.swift`, `Live/GvhmrClient.swift` | Körper, Gelenk- und Fingerwinkel vom GVHMR-Server | 0017, 0020, 0021 |
| `Live/SmplxRotations.swift`, `Live/ManoRotations.swift`, `Live/HandRotFilter.swift` | Winkel von SMPL-X und MANO für das Livebild | 0020, 0021 |
| `Live/EasymocapClient.swift` | Versuch: Körper von EasyMocap aus zwei Kameras | 0019 |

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
| `io/` | COLMAP-Modelle und PLY-Dateien lesen und schreiben |
| `geometry/` | Triangulation aus vielen Sehstrahlen, Umeyama, Quaternionen |
| `vision/` | MediaPipe-Körperpunkte (in 3D trianguliert), Freistellen mit rembg und Hintergrundbild |
| `pipeline/` | ein Modul pro Schritt: `frames`, `dataset`, `sfm`, `train`, `align`, `rig`, `merge_head`; `splat` und `process` setzen sie zusammen |
| `server/` | `calibration`, `stage` (Bühne), `access` (Login, wer darf was), `network`, `app` (FastAPI) |
| `contracts.py` | Prüfung gegen `contracts/` |
| `paths.py` | Orte im Projektordner (`data/`, Tools) |
| `cli.py` | `splattwin serve \| process \| splat \| merge-head \| rig` |

Abhängigkeiten nur in eine Richtung: `pipeline` und `server` benutzen `io`, `geometry` und `vision`, nie
umgekehrt. Die Schritte der Pipeline importieren sich nicht gegenseitig. `process` startet jeden Schritt
als eigenen Prozess (`python -m splattwin …`), damit ein fehlgeschlagener Kopf-Scan die Aufnahme nicht
abbricht und der Speicher freigegeben wird.

Die Ausgabe der Pipeline liest die Mac-App mit (`QualityReport` in
`app/Kit/Sources/SplattwinKit/CaptureStore.swift`): Zeilen wie `Registriert: X von Y Frames` nur
zusammen mit der App ändern.

## Tests

| Teil | Wie | Befehl |
|---|---|---|
| `web/src/core`, `web/src/live`, `web/src/avatar` | Binärformat, Überblendung, Retargeting und SMPL-X-Skelett | `npm test` |
| `python` | Geometrie, Ausrichtung, Schachbrett mit bekannter Brennweite, Server, Bühne (Login, Tunnel, WebSockets), Verträge | `uv run pytest python` |
| `contracts` | jedes Beispiel passt zu seinem Schema, in Web und Python | beide oben |
| `app/Kit` | Verbindung, Uhren, Ablauf, Metadatei; Stereo-Kalibrierung, EKF und Tracker mit synthetischen Daten und gegen eingefrorene Zahlen des Browser-Prototyps; Erkennung, gezählte Drehung, Körperregeln und Prior auf Testvideos und mit absichtlich kaputten Posen | `make swift-test` |

Die Tests mit Videos brauchen das Modell und die Testaufnahmen (nicht im Repo) und werden sonst
übersprungen. Die Seiten und die Oberfläche der App haben keine automatischen Tests; die App lässt sich
ohne Kamera mit einem Video durchspielen (`--video <datei> --auto --stumm`, siehe `app/README.md`).
