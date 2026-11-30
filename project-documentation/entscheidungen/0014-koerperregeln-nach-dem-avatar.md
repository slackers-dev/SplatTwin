# 0014: Körperregeln mit Knochenlängen vom Avatar

- **Status:** angenommen
- **Datum:** 30.11.2026
- **Beteiligt:** Beni, Claude

## Ausgangslage

Der Tracker kannte schon Körpergrenzen (Hände nicht in Rumpf und Kopf, Knie nicht durchgestreckt), das
Einfrieren verlorener Gelenke und eine Prüfung auf vertauschte Schultern. Trotzdem sprangen Gliedmassen
umher, und unnatürliche Haltungen waren möglich:

- Mit einer Kamera gab es keine Sperre gegen Ausreisser. Eine Hand, die in einem Bild 40 cm springt, kam
  durch. Nur der EKF bei zwei Kameras verwirft unpassende Messungen.
- Knochen wurden von Bild zu Bild länger und kürzer. Auf dem Testvideo wichen pro Bild im Schnitt etwa
  3 von 9 Knochen um mehr als 10 % von ihrer typischen Länge ab, vor allem durch die unsichere Tiefe.
- Ausser dem Knie waren keine Gelenkwinkel begrenzt.
- MediaPipe vertauscht in der Seitenansicht manchmal linkes und rechtes Bein.

## Entscheidung

Neue Regeln in `Tracking/Body/BodyConstraints.swift`, in zwei Stufen:

- **Auf der Messung, vor dem Filter (nur mit einer Kamera):** vertauschte Arme oder Beine zurücktauschen
  (die gekreuzte Zuordnung passt deutlich besser zum letzten Bild). Dazu eine Sprungsperre: höchste
  Geschwindigkeit je Gelenk (Hände 8 m/s, Füsse 6, Ellbogen 5, Knie 4, Rumpf und Kopf 3) plus 8 cm.
  Eine verworfene Messung sagt der Filter voraus. Die Sperre wächst mit der Zeit, nach 0.4 s rastet sie neu ein.
- **Auf dem Skelett, nach der Glättung:** Knochenlängen (Hals, Ober- und Unterarm, Ober- und
  Unterschenkel) fest, nur die Richtung kommt aus der Messung. Gelenkwinkel begrenzt: Ellbogen beugt
  höchstens 150°, Knie 155°, Oberschenkel höchstens 35° nach hinten und 35° quer über die Mitte, Oberarm
  höchstens 60° nach hinten, Hals kippt höchstens 50°, Kopf dreht höchstens 80°, nickt 55° und neigt 45°.

**Die Knochenlängen kommen vom verwendeten Avatar:** aus der `rig.json` des Laufs, der unter Tracking ›
Bühne › «Lauf» gewählt ist. Genommen werden die Längen als Anteil der Rumpfhöhe des Avatars, mal die
gemessene Rumpfhöhe der Person. So passen die Glieder zum Avatar und der Massstab zur Messung. Ohne
Avatar (Roboter) lernt der Tracker die Längen an der Person: Median der letzten 150 Bilder, links und
rechts gemeinsam.

## Betrachtete Alternativen

- **Längen fest in Metern vom Avatar:** Die Weltpunkte von MediaPipe sind nur ungefähr metrisch. Feste
  Meter würden Glieder gegenüber dem gemessenen Rumpf verzerren.
- **Nur gelernte Längen:** Das geht auch, aber die Proportionen des Avatars, der auf der Bühne steht, sind
  genauer und vom ersten Bild an da (nach 15 Bildern für den Massstab).
- **Volle Gelenkgrenzen mit Drehungen wie bei SMPL-X:** genauer, aber ohne Drehung der Glieder (nur
  Punkte) nicht messbar. Die Kegel- und Ebenen-Grenzen genügen gegen grobe Fehler.

## Folgen

- In der App zeigt Tracking › Status › «Körperregeln», wie oft jede Regel pro Sekunde eingreift und woher
  die Knochenlängen kommen. Greift eine Regel dauernd ein, ist sie zu streng: Werte in `JointRange`,
  `HeadRange` und `MeasurementGate` anpassen.
- Der Vergleich mit dem Browser-Prototyp (TrackerTests.testGoldenSequence) läuft ohne die Regeln
  (`LiveTracker.bodyRules = false`), weil der Prototyp sie nicht kennt. Die Regeln haben eigene Tests in
  `BodyConstraintsTests.swift`.
- Auf dem Testvideo (90 Bilder, MediaPipe) greifen Sprungsperre, Seitentausch und Winkel nie ein. Nur die
  Längen werden korrigiert.
- Der Browser-Prototyp bekommt die Regeln nicht.

## Quellen

- Code: `app/Kit/Sources/SplattwinKit/Tracking/Body/BodyConstraints.swift`, `Tracker.swift` (stepA)
- Tests: `app/Kit/Tests/SplattwinKitTests/BodyConstraintsTests.swift`
