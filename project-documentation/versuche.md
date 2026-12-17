# Versuche und verworfene Wege

Was wir ausprobiert haben und was nicht zum gezeigten Stand gehört. Der gezeigte Stand steht im
[`README.md`](../README.md): Avatar auf SMPL-X (LHM++, ExAvatar) oder als Mesh (Avaturn), Tracking in der
Mac-App mit einer Kamera (MediaPipe, dazu GVHMR und WiLoR auf einem GPU-Server), Bühne im Browser.

Jeder Eintrag sagt, was es war, warum es nicht geblieben ist und wo man es noch findet. Die Einzelheiten
und Messungen stehen in den verlinkten Entscheidungen und Notizen.

| Versuch | Teil | Stand | Wo |
|---|---|---|---|
| [Starrer Splat mit Brush am Roboter-Skelett](#starrer-splat-mit-brush-am-roboter-skelett) | Avatar | abgelöst, läuft noch | `python/src/splattwin/pipeline/` |
| [Avatar mit generativer KI verfeinern](#avatar-mit-generativer-ki-verfeinern) | Avatar | nur Recherche | Notiz |
| [Tracking im Browser](#tracking-im-browser) | Tracking | entfernt | Git-Tag `browser-prototyp` |
| [Körper mit Apple Vision](#körper-mit-apple-vision) | Tracking | entfernt | Entscheidung 0013 |
| [Zweite Kamera (Stereo)](#zweite-kamera-stereo) | Tracking | im Code, in der App zugeklappt | `app/Kit/…/Tracking/Core/` |
| [Rektifizierung und dichtes Stereo](#rektifizierung-und-dichtes-stereo) | Tracking | entfernt | Git-Tag `browser-prototyp` |
| [EasyMocap](#easymocap) | Tracking | im Code, in der App zugeklappt | `scripts/easymocap-live/` |
| [Nur das GVHMR-Netz, ohne GPU-Server](#nur-das-gvhmr-netz-ohne-gpu-server) | Tracking | gemessen, verworfen | `scripts/pod-do/gvhmr_lift_sim.py` |

## Avatar

### Starrer Splat mit Brush am Roboter-Skelett

Der erste Weg: Die Person dreht sich einmal vor der Kamera, COLMAP schätzt die Kamerapositionen, Brush
optimiert daraus einen Gaussian Splat. Der Splat ist starr und kennt keinen Körper. Die Bühne hängt ihn
nachträglich an das Skelett des Roboters (`web/src/avatar/splat-avatar.ts`).

**Warum nicht geblieben:** COLMAP und Brush nehmen an, dass die Szene stillsteht. Schwankt die Person
während der Drehung, wird der Splat unscharf. Bei der Aufnahme `kevatar` hat COLMAP Vorder- und Rückseite
verwechselt. Und an gebeugten Gelenken fehlen Kleckse, weil der Arm in der Aufnahme gestreckt war.
Darum der Wechsel auf Avatare, die von Anfang an auf dem Körpermodell SMPL-X sitzen.

**Wo:** Der Weg läuft noch (`uv run splattwin splat`, `rig`, `process`, geführte Aufnahme in der Mac-App).
[Entscheidung 0007](entscheidungen/0007-avatar-weg.md), [Notizen zum SMPL-Avatar](notizen/smpl-avatar.md),
[Drehbuch](../docs/drehbuch-brush.md).

### Avatar mit generativer KI verfeinern

Frage: Kann ein Diffusionsmodell den Avatar von LHM++ schärfer machen (Texturen, Gesicht, Hände)?

**Stand:** nur recherchiert, nicht gebaut. Sinnvoll wäre «offline verfeinern, dann neu einpassen».
[Entscheidung 0009](entscheidungen/0009-genai-verfeinerung.md) (offen),
[Notizen](notizen/genai-verfeinerung.md).

## Tracking

### Tracking im Browser

Der Prototyp: Erkennung mit MediaPipe und Tracking in Chrome (`tracking.html`), Aufnahme mit
`capture.html`.

**Warum nicht geblieben:** Chrome bremst MediaPipe von etwa 30 ms auf 400 bis 900 ms pro Bild, sobald das
Fenster verdeckt ist, und der Code musste doppelt gepflegt werden (Browser und App). Seit den
Entscheidungen [0012](entscheidungen/0012-tracking-in-der-mac-app.md) und
[0016](entscheidungen/0016-ein-weg-statt-zwei.md) laufen Aufnahme und Tracking nur noch in der Mac-App.

**Wo:** Git-Tag `browser-prototyp`. Tracker, Filter und Messung der App sind aus diesem TypeScript portiert
und werden gegen seine eingefrorenen Zahlen getestet.

### Körper mit Apple Vision

Die Körpererkennung von Apple statt MediaPipe.

**Warum nicht geblieben:** nur 19 Punkte ohne Füsse, und die 3D-Punkte brauchen 90 bis 130 ms pro Bild.
MediaPipe als CoreML-Modell auf einem Ausschnitt um die Person liefert 33 Punkte in etwa 7 ms
([Entscheidung 0013](entscheidungen/0013-mediapipe-auf-ausschnitt-in-der-app.md)). Apple Vision sucht die
Person nur noch, wenn sie verloren ist, und erkennt Hände und Gesicht.

### Zweite Kamera (Stereo)

Idee: Mit einer Kamera ist die Tiefe nur geschätzt. Eine zweite Kamera (z. B. das Handy neben der Webcam)
misst sie. Der Tracker kalibriert die beiden Kameras aus den Gelenken der Person (12 s bewegen, ohne
Schachbrett), trianguliert die Punkte, und ein erweiterter Kalman-Filter korrigiert mit jedem Bildpunkt
einzeln.

**Warum nicht im gezeigten Stand:** Das Ziel war, dass es mit einer Webcam oder einem Handy geht, und mit
GVHMR liefert schon eine Kamera ruhige Gelenkwinkel. Am 15.12.2026 haben wir die zweite Kamera darum aus
dem Umfang des Projekts genommen. Wie viel genauer zwei Kameras wirklich sind, haben wir nie an einer
echten Aufnahme gegen eine dritte Kamera gemessen: Der Vergleich war vorbereitet
(`scripts/vergleich-3kam`), die Aufnahme fehlt.

**Wo:** Der Code ist in der App geblieben (`app/Kit/Sources/SplattwinKit/Tracking/Core/Stereo.swift`,
`EKF.swift`, `Tracker.swift`) und getestet. In der Oberfläche steht er unter «Tracking» im zugeklappten
Kasten «Versuche: zweite Kamera, EasyMocap». [Notizen zum Zwei-Kamera-Tracking](notizen/stereo-tracking.md).

### Rektifizierung und dichtes Stereo

Frage aus der Vorlesung: Wird das Zwei-Kamera-Tracking genauer, wenn man die Bilder rektifiziert oder ein
neuronales Stereo-Netz rechnen lässt?

**Ergebnis:** Nein. Rektifizieren dreht die Kameras nur rechnerisch, es kommt keine Information dazu, der
Tiefenfehler bleibt gleich. Dichtes Stereo misst die Oberfläche der Kleider statt der Gelenke und braucht
zeitgleiche Kameras. Die rektifizierte Ansicht war ein Messwerkzeug im Browser-Prototyp und ist mit ihm
entfernt. [Entscheidung 0010](entscheidungen/0010-rektifizierung-als-messwerkzeug.md),
[Notizen](notizen/stereo-tracking.md).

### EasyMocap

[EasyMocap](https://github.com/zju3dv/EasyMocap) passt das Körpermodell SMPL an erkannte Punkte an. Drei
Versuche damit:

1. **Offline mit einer Kamera** (Kevin, Branch `feat/avaturn-easymocap`): auf dem GPU-Pod über das ganze
   Video. Die Tiefe war schlecht (Knie dauernd etwa 30° gebeugt), und es gibt nur SMPL ohne Hände.
2. **Live mit zwei Kameras auf dem Mac**
   ([Entscheidung 0019](entscheidungen/0019-easymocap-live-zwei-kameras.md)): Ein kleiner Server
   trianguliert die Punkte beider Kameras und passt SMPL über ein gleitendes Fenster an, mit einem eigenen
   Gauss-Newton-Verfahren in etwa 10 ms pro Bild, ohne GPU. Mit künstlichen Daten 19 mm Fehler statt 45 mm
   beim blossen Triangulieren. Mit echten Kameras nie gemessen.
3. **Live mit einer Kamera**, nur simuliert, im Vergleich mit MediaPipe und GVHMR auf derselben Aufnahme
   (`scripts/gvhmr-stream/varianten_video.py`). Die Tiefe zittert weniger als bei MediaPipe, aber mehr als
   bei GVHMR, und die Ergebnisse von GVHMR und EasyMocap liegen etwa 10 cm auseinander, ohne dass sich
   mit einer Kamera sagen liesse, welches stimmt.

**Warum nicht im gezeigten Stand:** Seine Stärke hat EasyMocap mit mehreren kalibrierten Kameras, und die
zweite Kamera ist selbst nur ein Versuch (oben). Mit einer Kamera ist GVHMR besser und liefert SMPL-X.

**Wo:** `scripts/easymocap-live/` (Server, Messungen), `scripts/vergleich-3kam/`, in der App
`EasymocapClient.swift` und `app/Mac/EasymocapServer.swift`, Vertrag `contracts/easymocap-stream`. In der
Oberfläche im selben zugeklappten Kasten wie die zweite Kamera.

### Nur das GVHMR-Netz, ohne GPU-Server

Frage: Reicht das kleine zeitliche Netz von GVHMR allein, gefüttert mit den Punkten von MediaPipe, ohne
die grossen Bildmodelle und damit ohne GPU-Server?

**Ergebnis:** Nein. Der Fehler der Knochenrichtung liegt bei 12,2° statt 2,1° mit dem vollen GVHMR
(MediaPipe roh: 18,4°). Die Bildmerkmale von HMR2 tragen die meiste Genauigkeit. Gemessen gegen GVHMR
offline, Einzelheiten im [Verlauf](verlauf.md) unter dem 04.12.2026.

**Wo:** `scripts/pod-do/gvhmr_lift_sim.py`, Aufgabe `gvhmr-lift` in `pod-do.toml`.

## Zwischenschritte, die geblieben sind

Diese Teile stammen aus der Zeit vor GVHMR. Sie laufen weiter, weil die App ohne GPU-Server mit MediaPipe
allein rechnet und weil Hände, Gesicht und Position immer aus der eigenen Erkennung kommen:

- Höhe der Hüfte aus dem Kamerabild, Beine per IK ([0011](entscheidungen/0011-hoehe-der-huefte-aus-dem-bild.md))
- Körperregeln: Sprungsperre, feste Knochenlängen, Gelenkgrenzen ([0014](entscheidungen/0014-koerperregeln-nach-dem-avatar.md))
- Gelernter Posen-Prior aus der CMU-Bewegungsdatenbank ([0015](entscheidungen/0015-gelernter-posen-prior.md))
- Regeln für die Hände, wenn keine Fingerwinkel von WiLoR kommen ([0018](entscheidungen/0018-regeln-fuer-die-haende.md))
