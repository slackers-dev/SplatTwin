# 0012: Live-Tracking in der Mac-App, Chrome nur noch für die Bühne

- **Status:** angenommen; in zwei Punkten ersetzt: Den Körper erkennt seit
  [0013](0013-mediapipe-auf-ausschnitt-in-der-app.md) MediaPipe statt Apple Vision, und `tracking.html`
  bleibt nicht als Prototyp, sondern ist mit [0016](0016-ein-weg-statt-zwei.md) entfernt (doppelter Code,
  der auseinanderlief).
- **Datum:** 28.11.2026
- **Beteiligt:** Beni, Claude

## Ausgangslage

Das Live-Tracking lief in Chrome (`tracking.html`): Die Mac-App schickte JPEGs beider Kameras über die
Brücke, Chrome erkannte Körper, Hände und Gesicht mit MediaPipe, führte die Kameras zusammen und schickte
die Punkte an die Bühne. Mit Gesichtserkennung und Bühnenansicht wurde der Hauptstrang von Chrome zum
Engpass: Die Bilder des iPhones kamen am Mac nach 50 ms an, wirkten im Tracking aber wieder deutlich
verspätet. Dazu rechnete die Mac-App für die geführte Aufnahme selbst MediaPipe in einer Webansicht mit
und nahm Chrome die Grafikkarte weg.

## Entscheidung

Das ganze Live-Tracking zieht in die Mac-App:

- **Erkennung nativ mit Apple Vision** (Körper 2D und 3D, Hände, Gesicht), eine Warteschlange pro
  Kamera, parallel, auf dem Neural Engine. Ausgabe im Format von MediaPipe (33 Körperpunkte, 21 pro Hand),
  damit die bestehende Logik unverändert passt. Fehlende Punkte (Ferse, Zehe) bleiben leer.
- **Logik aus `web/src/core` nach Swift portiert** (EKF, Stereo-Kalibrierung aus Gelenken, Messung,
  Glättung, Einfrieren, Körpergrenzen, Höhe, Hände, Gesicht), geprüft gegen Werte, die der TypeScript-Code
  aus denselben Eingaben rechnet.
- **Die App sendet das Livebild Version 2** (`contracts/live-frame.schema.json`) direkt an den Server
  (`/ws/send`). Bühne, Regie und der Avatar in Chrome bleiben unverändert.
- Schachbrett-Kalibrierung weiterhin über den Server (OpenCV, `/api/chessboard`, `/api/calibrate`).
- `tracking.html` bleibt als Prototyp und Vergleich bestehen.

## Betrachtete Alternativen

- **Nur Entlasten in Chrome** (Gesicht seltener, eigene Erkennung der App pausieren): schnell, aber der
  Hauptstrang bleibt der Engpass, und GPU-Kontexte mehrerer Worker streiten sich (gemessen, siehe
  `project-documentation/notizen/stereo-tracking.md`).
- **Nur die Erkennung in die App, Rest in Chrome:** bringt den grössten Teil der Leistung, aber zwei
  Orte für das Tracking und weiter Bilder über die Brücke.
- **MediaPipe-Modelle nach CoreML übersetzen:** gleiche Punkte wie heute, aber keine offizielle macOS-
  Unterstützung, Vor- und Nachverarbeitung müssten nachgebaut werden. Bleibt möglich, falls Apple Vision
  nicht genau genug ist (`PoseDetector` ist austauschbar).

## Folgen

- Weniger Punkte als MediaPipe heavy (keine Füsse, Hände ohne echte 3D-Punkte aus einer Kamera).
- Die Bühne bekommt Punkte direkt von der App; Chrome rendert nur noch.
