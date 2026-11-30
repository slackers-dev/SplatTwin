# 0015: Gelernter Posen-Prior aus der CMU-Bewegungsdatenbank

- **Status:** angenommen
- **Datum:** 30.11.2026
- **Beteiligt:** Beni, Claude

## Ausgangslage

Trotz der Körperregeln (Entscheidung 0014) nahm das Skelett zum Teil unmenschliche Haltungen ein. Feste
Grenzen pro Gelenk sehen nicht, ob die Glieder zusammen eine menschliche Haltung ergeben. Verdeckte
Glieder bekommen sonst nur eingefroren oder geraten.

## Entscheidung

Ein Gauss-Mischmodell (32 Komponenten, volle Kovarianzen) über die Richtungen von Hals, Oberarmen,
Unterarmen, Oberschenkeln und Unterschenkeln im Rumpfsystem (27 Werte). Gelernt aus der CMU Motion
Capture Database: 2514 Aufnahmen, 1.04 Millionen Posen inklusive Spiegelung. Training und Test haben
dieselbe Log-Likelihood (18.9 und 18.8), das Modell hat also nicht auswendig gelernt. Die Datei
`pose-prior.json` (204 KB) liegt in der App.

Pro Bild, nach der Glättung und vor den Knochenlängen (`applyPrior`):

1. Die wahrscheinlichste Komponente wird nur aus den sicher gesehenen Gliedern gewählt (visibility ≥ 0.5).
2. Jedes sichere Glied wird geprüft, ob es zum Rest passt. Das Mass ist der bedingte Mahalanobis-Abstand,
   direkt aus der Präzisionsmatrix. Dazu kommt für grobe Fehler derselbe Abstand zu der Komponente, die
   ohne dieses Glied gewählt wurde. Passt ein Glied nicht, gilt es als unsicher.
3. MAP-Schätzung zu dieser Komponente: Sichere, passende Glieder bleiben praktisch, wie sie gemessen
   wurden. Unsichere, verdeckte und unpassende Glieder werden aus dem Rest ergänzt, das ist der
   «Leitfaden».

Der Regler «Menschliche Posen (Prior)» (Standard 50 %) verschiebt die Schwellen.

## Messungen

- **Unterschied zwischen MediaPipe und CMU:** MediaPipe setzt Schultern und Hüfte an der Oberfläche, CMU
  in die Gelenkmitte. Der Hals zeigt bei MediaPipe im Mittel etwa 45° nach vorne. Ein erster Entwurf, der
  jede Pose sanft zum Prior zog, drehte echte Knochen im Median um 15°. Darum greift der Prior jetzt nur
  bei unpassenden oder unsicheren Gliedern ein.
- **Schwellen**, bestimmt mit MediaPipe auf zwei Testvideos und absichtlich kaputten Gliedern
  (überstreckter Ellbogen, Unterschenkel nach vorne oben, Oberschenkel nach hinten oben): bedingter
  Abstand 25 und grobe Fehler 1000. Damit greift der Prior bei 7 % der natürlichen Posen ein und findet
  73 % der kaputten Glieder.
- **Auf dem Testvideo:** Drehung echter Knochen im Median 0°, höchstens 0,2°. Ein unmöglicher Unterarm
  (134° gegen den Oberarm) wird auf 11° zurückgeholt, sicher gesehen wie unsicher.
- **Rechenzeit:** 0,1 ms pro Bild in der Release-Version, etwa 20 ms in Debug. Die App darum als Release
  bauen (`xcodebuild -configuration Release`).

## Betrachtete Alternativen

- **VPoser (AMASS, SMPL-X):** genauer, braucht aber den MPI-Login und pro Bild eine Anpassung des
  SMPL-X-Körpers an die Punkte. Bleibt der nächste Schritt, falls der GMM nicht genügt.
- **Prior auf MediaPipe-Ausgaben trainieren:** würde den Unterschied der Gelenkdefinitionen beheben,
  braucht aber viele eigene Aufnahmen.
- **Leave-one-out allein:** Bei echten MediaPipe-Posen streut es zu stark (77 % Eingriffe bei
  natürlichen Posen), darum nur für grobe Fehler.

## Folgen

- In der App zählt «Körperregeln › Prior», wie viele Knochen der Prior pro Sekunde um mehr als 10° dreht.
- Neu trainieren nur bei geänderten Merkmalen, siehe `scripts/pose-prior/README.md`.
- Die CMU-Daten (1,08 GB) liegen in `data/mocap/cmu`, nicht im Repo.

## Quellen

- CMU Graphics Lab Motion Capture Database, <https://mocap.cs.cmu.edu>
- Code: `app/Kit/Sources/SplattwinKit/Tracking/Body/PosePrior.swift`, `scripts/pose-prior/train.py`
- Tests: `app/Kit/Tests/SplattwinKitTests/PosePriorTests.swift`
