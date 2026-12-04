# 0013: Körper in der Mac-App mit MediaPipe auf einem Ausschnitt

- **Status:** angenommen; der Umschalter auf Apple Vision und der Rückfall auf Vision ohne Modell sind
  mit [0016](0016-ein-weg-statt-zwei.md) entfernt (ein stiller Rückfall auf das schlechtere Tracking ist
  schlimmer als ein klarer Fehler). `VisionPoseDetector` heisst jetzt `CameraPoseDetector`.
- **Datum:** 30.11.2026
- **Beteiligt:** Beni, Claude

## Ausgangslage

Seit Entscheidung 0012 erkennt die Mac-App den Körper mit Apple Vision. Im Live-Test hatte die Erkennung
Mühe mit den Körperteilen. Gründe:

- Vision rechnet auf das ganze Livebild (Standard 640 px auf der längeren Seite). Steht die Person 2 bis
  3 m weg, besteht ein Arm aus wenigen Pixeln.
- Vision kennt 19 Punkte, keine Füsse, und verheddert sich bei Seitenansicht mit den Armen vor dem Körper.
- Weltpunkte gibt es nur aus der 3D-Erkennung von Vision, die 90 bis 130 ms pro Bild braucht und darum
  nur etwa 8 bis 10 Mal pro Sekunde läuft.

## Entscheidung

Den Körper rechnet das Landmarkenmodell von MediaPipe (BlazePose heavy, dasselbe wie früher im Browser),
umgewandelt nach CoreML, auf einem Ausschnitt um die Person, wie die Pose-Pipeline von MediaPipe selbst:
Der Ausschnitt folgt der Person von Bild zu Bild über die Hilfspunkte 33 und 34 des Modells. Nur wenn sie
verloren ist, sucht Apple Vision sie im ganzen Bild und liefert den neuen Ausschnitt (statt des
Personendetektors von MediaPipe). Hände und Gesicht bleiben bei Vision. In der App lässt sich unter
Tracking › Einstellungen › «Körpererkennung» zwischen MediaPipe und Apple Vision umschalten.

## Betrachtete Alternativen

- **Nur die Auflösung erhöhen (1280 px):** einfach, aber Vision bleibt bei 19 Punkten und Seitenansicht
  ungenau, und übers WLAN steigt die Verzögerung.
- **Vision auf einem Ausschnitt:** hilft auf Distanz, behebt aber weder fehlende Füsse noch die langsamen
  Weltpunkte.
- **MediaPipe Tasks als Bibliothek:** gibt es für iOS, nicht offiziell für macOS.
- **ONNX Runtime in der App:** zusätzliche Abhängigkeit; CoreML läuft ohne auf dem Neural Engine.
- **Auch den Personendetektor von MediaPipe übernehmen:** Anker und Nachbearbeitung müssten nachgebaut
  werden; Vision findet die Person schon zuverlässig.

## Folgen

- 33 Punkte mit Füssen, Weltpunkte in jedem Bild (keine 3D-Erkennung von Vision mehr nötig).
- Gemessen auf dem Testvideo (60 Bilder): Person in 60 von 60, alle aufrecht, Weltpunkte plausibel, etwa
  7 ms pro Bild für den Körper. Das CoreML-Modell weicht vom TFLite-Original um höchstens 1,6 px
  (im 256er-Ausschnitt) und 0,4 cm (Welt) ab.
- Das Modell liegt nicht im Repo, sondern in `data/models/PoseLandmarksHeavy.mlpackage` und wird mit
  `scripts/mediapipe-coreml/convert.py` erzeugt. Fehlt es, rechnet die App mit Vision und sagt es.
- Die App übersetzt das Modell beim ersten Bild (einige Sekunden).

## Quellen

- Code: `app/Kit/Sources/SplattwinKit/Detection/MediaPipeLandmarker.swift`,
  `VisionPoseDetector.swift` (Abschnitt «Koerper mit MediaPipe»), Tests in `MediaPipeTests.swift`
- MediaPipe Pose: `pose_landmarks_to_roi`, `AlignmentPointsRectsCalculator`, `RectTransformationCalculator`
