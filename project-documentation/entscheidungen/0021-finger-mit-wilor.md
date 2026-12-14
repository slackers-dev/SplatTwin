# 0021: Finger als MANO-Winkel aus WiLoR

- **Status:** angenommen (live im GVHMR-Server, mit Testvideo über den Pod geprüft, mit Kamera noch nicht)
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

### Glättung und Halten

Auch aus dem Ausschnitt sahen die Finger stellenweise unnatürlich aus. Drei Ursachen:

- **Zittern:** WiLoR schätzt jedes Bild für sich. In ruhigen Phasen wackelten die Glieder im Median um
  1,8° pro Bild, einzelne um über 30°.
- **Lücken:** Ist eine Hand abgewandt oder verdeckt, fehlt sie 20 bis 100 Bilder lang (MediaPipe ist sich
  dort selbst unsicher, der Detektor fand sie auch nicht). Die Bühne sprang dann auf die neutrale Hand oder
  die Handpunkte von MediaPipe und danach zurück.
- **Handgelenk:** Das von WiLoR weicht von dem von GVHMR im Median um 20° bis 25° ab (Streuung, kein fester
  Versatz). Beim Wechsel der Quelle sprang die Hand entsprechend.

Die App filtert die Fingerwinkel jetzt je Hand (`HandRotFilter.swift`): ein One-Euro-Filter für Drehungen
auf jedem Gelenk, lokal gerechnet (Finger gegenüber dem Elternglied, Handgelenk gegenüber dem von GVHMR),
damit die Hand dem Arm ohne Verzögerung folgt. Parameter auf dem Testvideo gewählt: 1,5 Hz und Beta 0,5.
Das Zittern in Ruhe sinkt von 1,8° auf 0,6° pro Bild, die Verzögerung ist höchstens ein Bild, und die Faust
behält 98 % ihres Hubs. In einer Lücke bleiben die Finger in der letzten Haltung, das Handgelenk geht in
0,5 s auf das von GVHMR zurück. Video: `finger-wilor-geglaettet-nah.mp4` (links ohne, rechts mit Filter).

### Live im GVHMR-Server

Die App schneidet bei jedem zweiten Bild beide Hände aus (Box aus den Körperpunkten wie oben, 256 Pixel,
JPEG) und hängt sie an die Anfrage an GVHMR (`contracts/gvhmr-stream`, Feld `hands`). Der Server gibt sie
gleich beim Eintreffen an WiLoR weiter. WiLoR läuft in einem eigenen Prozess (`wilor_worker.py`), weil
seine Pakete nicht zu denen von GVHMR passen, und in halber Genauigkeit. Die Fingerwinkel gehen mit dem
Körper desselben Bildes zurück (Feld `mano`), also mit derselben Verzögerung. Die Umgebung von WiLoR holt
der Server aus ihrem Archiv auf dem Volume, ohne eigenes Einrichten.

Gemessen mit `GvhmrLiveTests` (Testvideo als Kamera, App-Weg bis zu den Livebildern, RTX 4090):

| | ohne Hände | Hände auf jedem Bild (Qualität 0,9) | jedes zweite Bild, Person 0,75, Hände 0,6 |
|---|---|---|---|
| beantwortete Bilder | 97 % | 47 % | 94 % |
| Bild bis Antwort (Median, mit 10 Bildern Verzögerung) | 515 ms | 2,7 s | 530 ms |
| Rechenzeit Server pro Bild (Median) | 15,6 ms | 28,9 ms | 17,9 ms |
| Livebilder mit Fingerwinkeln | – | wenige | 480 von 588 |

Die Grenze war nicht die GPU, sondern der Upload zum Pod (gemessen 0,9 MB/s). Mit Händen auf jedem Bild
kamen gut 70 KB pro Bild zusammen. Jetzt sind es etwa 20 KB für die Person und im Mittel 10 KB für die
Hände. Staut sich der Upload trotzdem (Antworten 0,3 s später als die schnellsten), lässt die App die
Hände weg, bis er frei ist. Zwischen den Händen hält `HandRotFilter` die Finger.

Die Person geht jetzt mit JPEG-Qualität 0,75 statt 0,9. Ob das GVHMR merklich verschlechtert, ist nicht
gemessen. Keine RTX 5090 mehr für GVHMR: torch 2.3 hat für sie keinen Code.

Noch offen für live: Test mit Kamera und Bühne, und ob die halbe Genauigkeit von WiLoR die Finger
sichtbar verändert.

## Quellen

- WiLoR: https://arxiv.org/abs/2409.12259
- `scripts/pod-do/setup-wilor.sh`, `scripts/pod-do/wilor_video.py`, Aufgabe `wilor` in `pod-do.toml`
