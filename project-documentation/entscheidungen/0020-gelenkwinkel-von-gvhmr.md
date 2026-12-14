# 0020: Gelenkwinkel von GVHMR direkt auf den Avatar

- **Status:** angenommen (offline geprüft, live mit Kamera und Pod noch nicht)
- **Datum:** 14.12.2026
- **Beteiligt:** Beni, Claude

## Ausgangslage

Mit GVHMR (Entscheidung 0017) schickt der Server pro Bild die SMPL-X-Parameter (`global_orient`,
`body_pose`) und 17 Punkte daraus. Die App hat bisher nur die Punkte genommen, die Bühne hat daraus die
Knochen wieder ausgerichtet (`Retargeter.aim`). Aus Punkten folgt nur die Richtung eines Glieds, nicht die
Drehung um seine Längsachse. Verdrehte Unterarme, Handgelenke, Becken und Füsse gehen dabei verloren.

Mit den Posen von GVHMR offline (`data/gvhmr/beni`, Verzögerung 10, 605 Bilder) wichen die Knochen über die
Punkte so stark von GVHMR ab (Mittel, in Klammern p95):

| Knochen | über Punkte | über Winkel |
|---|---|---|
| Oberarm | 15.8° (31°) | 0.0° |
| Unterarm | 20.5° (56°) | 0.0° |
| Hand ohne Handpunkte | 33° (70°) | 0.0° |
| Becken | 11.2° (26°) | 0.0° |
| Fuss | 19.3° (21°) | 0.0° |

Die Richtung der Glieder stimmt auf beiden Wegen. Über die Winkel ist sie im Mittel unter 1° und höchstens
1.6° von den Punkten entfernt (Körperform von GVHMR gegenüber der Ruhehaltung). Das gilt für das
SMPL-X-Skelett, den LHM-Avatar in A-Pose, den Roboter und einen Avaturn-Avatar.

## Entscheidung

Die App rechnet aus `global_orient` und `body_pose` die Drehung der 22 Gelenke (Becken bis Handgelenke) in
der Welt, in Avatar-Achsen (`SmplxRotations.swift`). Sie schickt die Drehungen im Livebild mit (Feld `rot`,
Flag 32, 176 Bytes). Die Bühne dreht damit Rumpf, Arme, Beine, Füsse und ohne Gesicht den Kopf direkt.
Die Ruhehaltung des Avatars wird an die von SMPL-X angeglichen, erst die Ausrichtung des Körpers, dann je
Glied die kleinste Drehung zwischen beiden Richtungen. So passen auch Avatare in A-Pose und Mixamo-Skelette.

Was bleibt wie bisher:

- Kopf aus dem Gesicht, falls es da ist
- Hände und Finger aus den Handpunkten. Ohne Handpunkte dreht die Hand wie das Handgelenk von SMPL-X.
- Höhe und Füsse am Boden aus den Punkten
- Bewegungsbegrenzer
- Rückfall auf MediaPipe ohne GVHMR (dann gibt es kein `rot`)

## Betrachtete Alternativen

- **Lokale `body_pose` schicken, Vorwärtskinematik im Browser:** gleich viele Bytes, aber die Bühne
  bräuchte die Vorwärtskinematik und die Spiegelung der Achsen ein zweites Mal.
- **Am Pod etwas ändern:** nicht nötig, der Server schickt die Parameter schon (`smplx` in `gvhmr-stream`).
- **Drehungen in der App filtern:** GVHMR ist schon ruhig (Zittern deutlich kleiner als bei MediaPipe), die
  Bühne blendet zwischen Bildern über (`mixQuat`) und begrenzt die Drehgeschwindigkeit.

## Folgen

- Keine zusätzliche Verzögerung. Die Winkel kommen mit derselben Antwort wie die Punkte, die Rechnung
  braucht Mikrosekunden.
- Zum Vergleich auf der Bühne `live.html?winkel=0`: dann wieder über die Punkte.
- Die Körperregeln und der Prior der App wirken nur auf die Punkte, nicht auf die Winkel.
- Für EasyMocap (Entscheidung 0019, Branch `feat/easymocap-stereo-live`) liesse sich derselbe Weg nutzen,
  der Server dort liefert ebenfalls SMPL-Parameter.
- **Offen:** Test mit Kamera, Pod und Bühne. Das Spiegeln (`mirror`) wertet die Bühne weiterhin nicht aus,
  weder für Punkte noch für Winkel.

## Quellen

- `app/Kit/Sources/SplattwinKit/Live/SmplxRotations.swift`, `web/src/avatar/retarget.ts` (`applyRot`)
- Tests: `SmplxRotationsTests.swift` (Abgleich mit scipy auf einem echten Bild), `retarget-rot.test.ts`
- Vergleichsvideo mit `scripts/gvhmr-stream/roboter_video.py`: links über Punkte, rechts über Winkel
