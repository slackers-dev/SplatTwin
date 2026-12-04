# 0016: Ein Weg statt zwei, Aufnahme und Tracking nur noch in der Mac-App

- **Status:** angenommen
- **Datum:** 03.12.2026
- **Beteiligt:** Beni, Claude

## Ausgangslage

Für Aufnahme und Live-Tracking gab es zwei Wege nebeneinander: den Browser-Prototyp (`capture.html`,
`tracking.html`) und die Mac-App. Seit den Entscheidungen 0012 bis 0015 ist die App der bessere Weg,
der Prototyp blieb «als Vergleich» stehen. Das kostete:

- Die ganze Tracking-Mathematik lag doppelt im Repo (TypeScript in `web/src/core` und `web/src/tracking`,
  Swift in `app/Kit`). Körperregeln und Posen-Prior gab es nur in Swift, die beiden Wege liefen auseinander.
- Die Mac-App rechnete die Körpererkennung der geführten Aufnahme in einer unsichtbaren Webansicht
  (`pose.html`, MediaPipe im Browser) und reichte die Livebilder über eine WebSocket-Brücke (Port 8932)
  dorthin. Fürs Tracking rechnete dieselbe App nativ. Zwei Erkennungen, zwei Zeitachsen, Internet beim Start.
- In der App liess sich die Körpererkennung zwischen MediaPipe und Apple Vision umschalten, obwohl Vision
  seit 0013 nur noch der Notbehelf ohne Modell war (19 Punkte, keine Füsse, Weltpunkte 8 bis 10 Mal pro
  Sekunde).
- README, Architektur und Hinweise beschrieben beide Wege, neue Leute wussten nicht, welcher gilt.

## Entscheidung

Es gibt nur noch einen Weg: **Aufnahme und Live-Tracking laufen in der Mac-App, der Browser zeigt Bühne,
Regie und Viewer.**

1. **Körpererkennung der Aufnahme nativ.** Dieselbe Erkennung wie im Tracking (`CameraPoseDetector`,
   MediaPipe heavy als CoreML-Modell) liefert die Beobachtungen für den geführten Ablauf
   (`PoseObservation(frame:)`). Webansicht, `pose.html` und die Brücke (`WebBridge`) sind entfernt.
2. **Browser-Prototyp entfernt:** `tracking.html`, `capture.html`, `web/src/tracking`, `web/src/capture`,
   die Mathematik dazu in `web/src/core`, das npm-Paket `@mediapipe/tasks-vision`, die Route `/api/capture`
   und `server/captures.py`. Damit entfällt auch die rektifizierte Ansicht aus Entscheidung 0010.
3. **Zweiter Presenter mit der Mac-App.** Im Tracking lässt sich die Adresse des Servers eintragen. Läuft
   der Server auf einem anderen Rechner, meldet sich die App mit dem Passwort des Platzes an
   (`POST /api/login` über die Presenter-Adresse, wie `login.html`) und sendet mit dem Cookie der Sitzung.
   Presenter landen im Browser nach dem Login in der Regie statt auf der Tracking-Seite.
4. **Apple Vision ist nicht mehr als Körpererkennung wählbar.** Den Körper rechnet nur das Landmarkenmodell
   (0013). Vision bleibt für das Wiederfinden der Person, Hände und Gesicht. Das Modell in
   `data/models/PoseLandmarksHeavy.mlpackage` ist damit Pflicht: Fehlt es, starten weder Tracking noch
   Aufnahme, und die App nennt den Grund.

Nicht angefasst: der Avatar-Weg über das Roboter-Skelett (`skin.bin`, `/api/skin`) bleibt, bis
Entscheidung 0007 abgeschlossen ist, ebenso die Brush-Pipeline in Python.

## Betrachtete Alternativen

- **Prototyp behalten, aber als «veraltet» kennzeichnen:** kein Aufwand, aber der doppelte Code bleibt,
  die Tests im Web prüfen Code, den niemand mehr benutzt, und jede Änderung am Format müsste weiter an
  zwei Stellen passieren.
- **Prototyp in einen Ordner `legacy/` verschieben:** schon in 0006 verworfen. Der Stand liegt im
  Git-Tag `browser-prototyp`, das genügt zum Nachschlagen und für Screenshots.
- **Zweiten Presenter weiter im Browser tracken lassen:** wäre der einzige Grund gewesen, `tracking.html`
  zu behalten. Beide Presenter haben Mac und iPhone, und im Browser fehlen Körperregeln und Prior.
- **Apple Vision als Rückfall behalten, wenn das Modell fehlt:** ein Rückfall, der still ein deutlich
  schlechteres Tracking liefert, ist schlimmer als ein klarer Fehler. Das Modell erzeugt man einmal.
- **Mathematik im Web behalten für eine spätere Vorschau im Browser:** kein konkreter Bedarf; die Bühne
  bekommt fertige Punkte.

## Folgen

- Rund 5400 Zeilen weniger im Web, 1000 bei `pose.html` und den Generatoren der Fixtures, in Swift netto
  400. `web/src/core` enthält nur noch, was die Bühne braucht (Überblendung, Kopf, Indizes).
- **Geprüft:** Die native Erkennung zählt auf alten Aufnahmen dieselbe Drehung wie damals der Browser:
  `scan-1232` 355° (damals 355°), `scan-1222` −356° (damals −356°), `aufnahme_a` 351° am Ende des Videos
  (damals 355°). Tests in `CaptureObservationTests.swift`. Ein ganzer Durchlauf der
  App mit einem Video als Kamera endet mit derselben Zahl.
- **Grenze:** Die Erkennung braucht die Person im Livebild etwa 300 Pixel hoch. Das Livebild der Aufnahme
  bleibt bei 640 Pixeln (Tracking 960); steht die Person sehr weit weg, näher kommen oder unter
  «Kameras» beim Livebild die längere Seite grösser stellen.
- **Golden-Fixtures eingefroren:** Die Swift-Tests vergleichen weiter mit Zahlen des TypeScript-Codes
  (`app/Kit/Tests/SplattwinKitTests/Fixtures/`). Neu erzeugen lassen sie sich nicht mehr, siehe
  `app/Kit/Tests/fixtures-gen/README.md`.
- **Beide Presenter brauchen** den Projektordner mit `data/models/PoseLandmarksHeavy.mlpackage`
  (`scripts/mediapipe-coreml`) und die App als Release-Build.
- **`skin.bin`** (Roboter-Weg) rechnete und speicherte bisher die Tracking-Seite. Jetzt tut das die Bühne,
  wenn sie auf dem Rechner des Servers oder bei einem eingeloggten Presenter offen ist.
- **Nicht am echten Gerät geprüft:** die Aufnahme mit dem iPhone als Kamera nach dem Umbau und der Login
  von einem zweiten Mac über das Netz (geprüft nur über `present.localhost` am selben Rechner).
- Das Livebild trägt weiter eine Zeit `t` in Millisekunden; im Vertrag steht jetzt «fortlaufende Uhr des
  Senders» statt `performance.now`.
- Alte Aufnahmen aus dem Browser (`data/captures/*.json` ohne Teil `app`) rechnet `splattwin process`
  weiterhin; das Feld `mime` bleibt dafür im Vertrag.

## Quellen

- Git-Tag `browser-prototyp`: letzter Stand mit `tracking.html` und `capture.html`
  (`git checkout browser-prototyp`, dann `make serve`).
- Ersetzt in Teilen: [0010](0010-rektifizierung-als-messwerkzeug.md) (Werkzeug entfernt),
  [0012](0012-tracking-in-der-mac-app.md) («`tracking.html` bleibt als Prototyp»),
  [0013](0013-mediapipe-auf-ausschnitt-in-der-app.md) (Umschalter auf Apple Vision).
- Code: `app/Kit/Sources/SplattwinKit/Detection/CaptureObservation.swift`, `CameraPoseDetector.swift`,
  `Live/LiveSender.swift` (Login), `app/Mac/CapturePose.swift`.
