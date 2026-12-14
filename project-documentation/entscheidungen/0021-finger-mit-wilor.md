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
Sekunde.

### Ohne Detektor: Ausschnitte aus den Körperpunkten

Live kennt der Mac die Körperpunkte von MediaPipe schon. Daraus kommt die Hand-Box: Mitte zwischen
Zeigefinger und kleinem Finger, Seite im Mittel aus 0,8 × Unterarm und 2,5 × Handlänge (an den Boxen des
Detektors abgeglichen). Jede Hand wird mit doppelter Box auf 256 Pixel ausgeschnitten und als JPEG
(Qualität 85) geschickt. Aufgabe `wilor-punkte`, gleiches Video:

| Grösse | ganzes Bild mit Detektor | Ausschnitt aus Körperpunkten |
|---|---|---|
| Bilder mit Hand | 820 von 900 | 787 von 900 |
| Zeit pro Bild auf dem Pod (Median) | 62 ms | 31 ms (Netz allein 27 ms) |
| Grösse pro Hand | ganzes Bild | 10 KB |
| Fingerwechsel von Bild zu Bild (Median) | 2,8° | 2,9° |

Wo beide eine Hand haben, weichen die Fingerglieder im Median um 6° voneinander ab (p90 15°). Bei rund
10 % der Hände zeigt das Handgelenk in eine ganz andere Richtung. Dort verwechselt der Detektor links und
rechts, vor allem von hinten (Bilder 249 bis 340), die Körperpunkte haben die Seite richtig. Der Weg über
die Körperpunkte ist also schneller und zuverlässiger. Video: `finger-wilor-ausschnitt-nah.mp4`.

Noch offen für live: WiLoR in halber Genauigkeit (fp16) oder mit `torch.compile`, damit es neben GVHMR auf
derselben GPU Platz hat. Und der Versand der Ausschnitte von der App.

## Quellen

- WiLoR: https://arxiv.org/abs/2409.12259
- `scripts/pod-do/setup-wilor.sh`, `scripts/pod-do/wilor_video.py`, Aufgabe `wilor` in `pod-do.toml`
