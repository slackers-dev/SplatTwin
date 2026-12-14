# 0021: Finger als MANO-Winkel aus WiLoR

- **Status:** offen (offline gerechnet und verglichen, live noch nicht eingebaut)
- **Datum:** 14.12.2026
- **Beteiligt:** Beni, Claude

## Ausgangslage

Die Finger kommen aus den 21 Handpunkten von MediaPipe. Die Bühne richtet jedes Fingerglied einzeln auf
diese Punkte aus. Die Tiefe der Finger ist nur geschätzt, verdeckte Finger werden geraten, und es gibt kein
Handmodell, das unmögliche Haltungen ausschliesst. Auf dem Testvideo sahen die Finger schlecht aus.

Für den Körper nimmt die Bühne seit Entscheidung 0020 die Gelenkwinkel von SMPL-X aus GVHMR.

## Entscheidung

Die Finger nehmen denselben Weg wie die Körperwinkel. [WiLoR](https://github.com/rolpotamias/WiLoR) schätzt
pro Hand die Winkel im Handmodell MANO, und die Hände von SMPL-X sind MANO. Die App rechnet daraus die
Drehung von Handgelenk und 15 Fingergliedern in Avatar-Achsen (`ManoRotations.swift`). Sie schickt sie im
Livebild mit (Feld `handRot`, Flags 64 und 128, je Hand 128 Bytes). Die Bühne dreht Hand und Finger damit
direkt, mit Vorrang vor den Handpunkten. Die Ruhehaltung wird wie beim Körper je Glied angeglichen.

Zuerst offline: WiLoR über das Testvideo (`poddo run wilor`), dann ein Vergleichsvideo mit Fingern aus
MediaPipe gegen Finger aus WiLoR. Erst danach der Einbau in den Live-Server auf dem Pod.

## Betrachtete Alternativen

- **HaMeR:** ähnlicher Ansatz, laut Messungen anderer etwas ungenauer und langsamer als WiLoR.
- **MANO-Prior auf dem Mac:** passt MANO mit wenigen Hauptkomponenten an die Punkte von MediaPipe an. Er
  braucht keinen Pod, ist aber nur so gut wie die Punkte von MediaPipe. Bleibt als Rückfall ohne Pod.
- **Nur Krümmung pro Finger:** einfach und ruhig, aber ohne feine Gesten.

## Folgen

- MANO (`mano_v1_2.zip` von mano.is.tue.mpg.de) muss in `data/models/mpi/` liegen.
- Die Lizenz von WiLoR ist CC BY-NC-ND (nicht kommerziell). Für das Studium in Ordnung.
- Live braucht WiLoR GPU-Zeit neben GVHMR auf dem Pod.
- Die Ruhehand von MANO liegt gegenüber der rechten Hand von SMPL-X um 3,6° gedreht (Kabsch über die
  16 Gelenke, Rest 1,6 cm). Das steht in `ManoRotations.restRight`.
- Die MANO-Datei enthält chumpy-Objekte, und chumpy läuft nicht mit dem numpy von WiLoR. Der Lauf wandelt
  sie deshalb auf dem Pod in reine numpy-Arrays um (`scripts/pod-do/mano_ohne_chumpy.py`).

## Messung (Testvideo `beni`, 900 Bilder, RTX 4090)

| Grösse | Wert |
|---|---|
| Bilder mit Hand | 820 von 900 |
| Zeit pro Bild (Detektor und WiLoR, Median) | 62 ms |
| Abweichung der eigenen Vorwärtskinematik von MANO | unter 0,001 mm |

Im Vergleichsvideo (`data/gvhmr/vergleich/finger-wilor-nah.mp4`) sind die Hände mit WiLoR offen und locker,
mit den Punkten von MediaPipe dagegen oft verkrampft. 62 ms pro Bild reichen für etwa 16 Bilder pro
Sekunde. Live heisst das: WiLoR nur auf die Hand-Ausschnitte rechnen, die GVHMR schon kennt, und nicht
jedes Bild. Der Detektor fällt dann weg. Das ist noch nicht gemessen.

## Quellen

- WiLoR: https://arxiv.org/abs/2409.12259
- `scripts/pod-do/setup-wilor.sh`, `scripts/pod-do/wilor_video.py`, Aufgabe `wilor` in `pod-do.toml`
