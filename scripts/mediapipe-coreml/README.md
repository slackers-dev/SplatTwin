# MediaPipe-Modell für die Mac-App

Die Mac-App erkennt den Körper mit dem Landmarkenmodell von MediaPipe (BlazePose heavy) auf einem
Ausschnitt um die Person (Entscheidung 0013). Das Modell liegt nicht im Repo, sondern in
`data/models/PoseLandmarksHeavy.mlpackage`. Ohne das Modell gibt es keine Körpererkennung: Tracking und
Aufnahme starten nicht und nennen den Grund (Entscheidung 0016). Wer das Modell schon hat, kann den Ordner
`PoseLandmarksHeavy.mlpackage` auch einfach auf einen anderen Mac kopieren.

## Erzeugen

Die Umwandlung braucht TensorFlow, PyTorch und coremltools in passenden Versionen. Darum eine eigene
Umgebung, nicht das Projekt-venv:

```sh
uv venv -p 3.11 /tmp/mp-coreml
VIRTUAL_ENV=/tmp/mp-coreml uv pip install tensorflow==2.15.1 tf2onnx onnx==1.16.2 onnx2torch \
    torch==2.7.0 torchvision==0.22.0 coremltools numpy==1.26.4 pillow
/tmp/mp-coreml/bin/python scripts/mediapipe-coreml/convert.py \
    data/tools/pose_landmarker_heavy.task data/models/PoseLandmarksHeavy.mlpackage [bild.jpg]
```

`pose_landmarker_heavy.task` lädt die Pipeline beim ersten Gebrauch selbst, oder von
<https://storage.googleapis.com/mediapipe-models/pose_landmarker/pose_landmarker_heavy/float16/latest/pose_landmarker_heavy.task>.

Am Schluss vergleicht das Skript CoreML mit dem TFLite-Original. Mit einem Bild einer Person
(ganz sichtbar, in der Mitte) sollte die Abweichung bei 1 bis 2 px und unter 1 cm liegen. Ohne Bild
prüft es nur auf Rauschen, dort ist die Abweichung bedeutungslos.

## Was das Modell liefert

- Eingabe `image`: 256 × 256 RGB, der Ausschnitt um die Person
- `landmarks`: 39 Punkte × (x, y, z in Pixeln des Ausschnitts, visibility- und presence-Logit).
  0 bis 32 wie MediaPipe Pose, 33 und 34 bestimmen den Ausschnitt für das nächste Bild
- `score`: Person im Ausschnitt (0 bis 1, unter 0.5 gilt sie als verloren)
- `world`: 39 Punkte in Metern, Ursprung Mitte der Hüfte
