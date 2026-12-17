# 0019: Körper live mit EasyMocap aus zwei Kameras, auf dem Mac

- **Status:** Versuch, mit echten Kameras nie gemessen. Am 17.12.2026 mit der zweiten Kamera aus dem Code
  entfernt (siehe [`../versuche.md`](../versuche.md#easymocap)). Die genannten Dateien liegen im Git-Tag
  `versuche-stereo-easymocap`.
- **Datum:** 04.12.2026
- **Beteiligt:** Beni, Claude; Grundlage von Kevin (Branch `feat/avaturn-easymocap`)

## Ausgangslage

Für den Körper im Live-Tracking gibt es zwei Wege: MediaPipe in der Mac-App (Entscheidungen 0012 bis 0015)
und GVHMR auf dem Pod (0017). Beide schätzen die Tiefe aus einem Bild. Mit zwei Kameras trianguliert der
Tracker zwar, filtert die Punkte aber nur und kennt kein Körpermodell.

Kevin hat [EasyMocap](https://github.com/zju3dv/EasyMocap) offline auf dem Pod ausprobiert, mit einer
Kamera. Dort war die Tiefe schlecht (Knie dauernd gebeugt), und es gab nur SMPL ohne Hände. Stark ist
EasyMocap mit mehreren kalibrierten Kameras: Die Punkte sind dann echt in 3D, und das Körpermodell SMPL
wird an sie angepasst. Offline optimiert EasyMocap über das ganze Video mit LBFGS.

## Entscheidung

Eine dritte Wahl «Körper: EasyMocap (2 Kameras)» in der Mac-App. Ein kleiner Server auf **demselben Mac**
(`scripts/easymocap-live/server.py`, Port 8766, Vertrag `easymocap-stream`) bekommt pro Bild von Kamera A
die 33 Punkte von MediaPipe beider Kameras (normiert, entzerrt) und die Stereo-Pose. Er trianguliert wie
EasyMocap (`simple_recon_person`), schätzt die Körperform einmal (`optimizeShape`) und passt SMPL über ein
**gleitendes Fenster von 10 Bildern** an, mit denselben Termen und Gewichten wie `optimizePose3D`
(3D-Punkte, Glättung, Posen-Regularisierung). Er antwortet mit **3 Bildern (100 ms) Verzögerung**, mit den
17 Punkten wie GVHMR und den SMPL-Parametern.

Statt LBFGS löst ein eigenes Gauss-Newton-Verfahren (Jacobi-Matrix mit finiten Differenzen in einem
Aufruf des Körpermodells, Start beim letzten Ergebnis): etwa 10 ms pro Bild auf der CPU. Kein Pod und
keine GPU nötig.

Die App sammelt die letzten zwei Bilder von B und rechnet sie linear auf die Aufnahmezeit von A um.
Danach geht alles wie bei GVHMR: Das Bild von A wartet auf den Körper und wird mit Händen und Gesicht von
MediaPipe zusammengesetzt. Nach 1 s ohne Antwort übernimmt wieder MediaPipe. Ohne Stereo-Kalibrierung
oder ohne Bilder von B rechnet die App wie mit MediaPipe.

```
Kamera A ─→ MediaPipe ─┐
Kamera B ─→ MediaPipe ─┴→ LiveTrackingSession (B auf Zeit von A) ─→ WebSocket 127.0.0.1:8766
                                                                        │
       Server: triangulieren → SMPL-Form (einmal) → Fenster 10 Bilder, Gauss-Newton → Bild t−3
                                                                        │
             ← 17 Punkte + SMPL ─────────────────────────────────────────┘
       → mit Händen und Gesicht zusammensetzen → Tracker → Bühne (wie heute)
```

## Messung (synthetisch)

Es gibt keine Stereo-Aufnahme. Gemessen wurde mit der Bewegung aus GVHMR offline (`data/gvhmr/beni`,
1815 Bilder), zwei virtuellen Kameras (60° auseinander, 3 m), 5 px Rauschen, 2 % Ausreisser
(`scripts/easymocap-live/bench.py`):

| | Fehler Mittel (p95) | Zittern (mm/Bild²) | ms pro Bild |
|---|---|---|---|
| nur triangulieren | 45 mm (108) | 117 | – |
| Fenster, Verzögerung 0 | 28 mm | 43 | 10 |
| Fenster, Verzögerung 3 | 19 mm (40) | 7 | 10 |
| EasyMocap LBFGS (3 Schritte) | 25 mm | – | 91 |

Bei 10 px Rauschen sind es 27 mm, bei Kameras 30° auseinander 25 mm, bei 10 % Ausreissern 31 mm. Über
den ganzen Weg der App (Swift-Test `EasymocapLiveTests`, Server über WebSocket) kamen 297 von 300 Posen
zurück. Die Punkte vom Server liegen projiziert im Median 0,7 % der Bildhöhe neben den Bildpunkten von A.

## Betrachtete Alternativen

- **EasyMocap mit einer Kamera live:** Die Tiefe war schon offline schlecht, es gibt keine Hände, und
  GVHMR ist dafür besser.
- **EasyMocap so wie es ist (LBFGS):** etwa 9-mal langsamer und ungenauer bei gleicher Zeit.
- **Auf dem Pod rechnen:** nicht nötig, weil es auf der CPU des Macs reicht, und der Weg über das Netz
  käme dazu.
- **SMPL-X statt SMPL:** EasyMocap kann es, aber MediaPipe liefert keine Hand- und Gesichtspunkte in der
  Qualität, die es braucht. Hände und Gesicht kommen weiterhin von MediaPipe.

## Folgen

- Drei Wege für den Körper: MediaPipe (eine oder zwei Kameras, sofort), GVHMR (eine Kamera, Pod, etwa
  330 ms später) und EasyMocap (zwei Kameras, Mac, etwa 100 ms später).
- Einrichten: `make easymocap-setup` (EasyMocap, eigene Python-Umgebung in `data/tools/easymocap/`, SMPL
  neutral aus `data/`). Die App startet den Server selbst, wenn das Feld «Server» leer ist.
- Offen: Test mit zwei echten Kameras. Die Stereo-Kalibrierung aus den Gelenken bestimmt die Grösse nur
  ungefähr, die SMPL-Form passt sich daran an. Die Zeiten von A und B müssen auf etwa 50 ms stimmen.
- Die Ausgabe enthält die SMPL-Parameter, sie liessen sich als `track-smplx` (Kevins Vertrag) speichern.

## Quellen

- EasyMocap, Commit `e6006fd`: `easymocap/pipeline/basic.py` (`smpl_from_keypoints3d`), Gewichte aus
  `load_weight_pose('smpl')`
- Kevins Branch `feat/avaturn-easymocap` (Einrichtung auf dem Pod, `track-smplx`)
- `scripts/easymocap-live/README.md`
