# 0018: Regeln für die Hände wie für den Körper

- **Status:** angenommen
- **Datum:** 04.12.2026
- **Beteiligt:** Beni, Claude

## Ausgangslage

Die Hände kommen von Apple Vision und sind nur 2D: Alle 21 Punkte liegen in einer Ebene parallel zum Bild
(`VisionMapping.hand`). Beugt sich ein Finger zur Kamera hin oder von ihr weg, wird er im Avatar nur
kürzer oder knickt seitlich ab, statt sich zu krümmen. Für die Finger gab es keine Grenzen. Aus Rumpf
und Kopf wurde nur das Handgelenk geschoben (`BodyLimits`), Handfläche und Finger steckten weiter im
Bauch, und die beiden Hände konnten ineinander stecken.

## Entscheidung

Neue Regeln in `HandRules` (App, nach `limitBody`, nur mit Körperregeln):

1. **Tiefe aus der Länge:** Jedes Fingerglied hat eine gelernte Länge (90. Perzentil der letzten 120
   Bilder). Was ihm im Bild fehlt, zeigt aus der Bildebene heraus, und zwar zur Handfläche hin. Die
   Seite der Handfläche folgt aus dem Drehsinn von Handgelenk, Zeigefinger und kleinem Finger und aus der
   Körperseite. Steht die Handfläche fast seitlich zur Kamera, gibt es keine Tiefe.
2. **Gelenkgrenzen:**
   - Grundgelenk −15 bis 90°, seitlich ±20°
   - Mittelgelenk −5 bis 110°, seitlich ±8°
   - Endgelenk −5 bis 80°, seitlich ±8°
   - Daumen: Grund- und Endgelenk höchstens 80°

   Ein Knick darüber hinaus (zur Seite oder nach hinten) wird nicht weggeschnitten. Er wird mit gleichem
   Gesamtwinkel zur Handfläche hin umgelegt, denn in 2D ist er meist eine schräg gesehene Beugung.
3. **Neutrale Hand als Grundhaltung:**
   - Ohne Fingermessung folgt die Hand auf der Bühne dem Unterarm, und die Finger sind locker gekrümmt
     (`retarget.ts`): Grundgelenk 20°, Mittelgelenk 30°, Endgelenk 15°, der Daumen weniger.
   - Das ist der Standard: In der App ist «Finger tracken» aus.
   - Mit «Finger tracken» kommen die Finger nur, wenn die Seite der Handfläche sicher ist. Gegen Flackern
     gibt es eine Hysterese: Die Finger kommen nach 3 sicheren Bildern und gehen nach 5 unsicheren.
4. **Kein Durchdringen:**
   - Die ganze Hand wird, am Handgelenk angesetzt, aus Rumpf und Kopf geschoben.
   - Die beiden Hände halten 1,5 cm Abstand.

Prüfstand: `HandRulesPruefstand` schickt die Aufnahme aus `GvhmrVergleichAufnahme` durch die Regeln und
schreibt `data/gvhmr/vergleich/haende.json` für das Vergleichsvideo (`roboter_video.py --nah`).

## Messungen

Aufnahme vom 04.12.2026, 1350 Bilder, 2521 Hände:

| | vorher | nachher |
|---|---|---|
| Fingergelenke ausserhalb der Grenzen | 16 888 | 0 |
| Hand in Rumpf oder Kopf | 37 | 2 |
| Hände ineinander | 1 | 0 |

66 der 2521 Hände (2,6 %) standen fast seitlich zur Kamera, und die Seite der Handfläche war unsicher:
Dort zeigt die Bühne die neutrale Hand.

## Betrachtete Alternativen

- **Seitliche Knicke abschneiden:** Gekrümmte Finger würden gerade, weil ihre Beugung im Bild oft
  seitlich erscheint (Median 16° am Mittelgelenk).
- **3D-Handmodell (MediaPipe Hands, WiLoR):** Echte Tiefe, aber ein weiteres Modell in der App oder auf
  dem Pod. Die Regeln gelten auch für 3D-Hände.

## Folgen

- Rumpf und Kopf sind vereinfacht (Zylinder, Kugel). Leichtes Clipping am Mesh bleibt möglich.
- Die Ausrichtung der Hand gegenüber dem Unterarm begrenzt weiterhin das Retargeting der Bühne.
- Die Drehung des Unterarms um seine eigene Achse (Handfläche nach oben oder unten) sieht man an Ellbogen
  und Handgelenk nicht. Die neutrale Hand nimmt dafür die Ruhedrehung des Modells.

## Quellen

- `app/Kit/Sources/SplattwinKit/Tracking/Body/HandRules.swift`
- `app/Kit/Tests/SplattwinKitTests/HandRulesTests.swift`
- `app/Kit/Tests/SplattwinKitTests/HandRulesPruefstand.swift`
