# Vergleich mit drei Kameras: MediaPipe, EasyMocap, GVHMR

Misst Qualität und Tempo der Wege für den Körper im Live-Tracking an einer echten Aufnahme. A und B speisen
die Verfahren (EasyMocap braucht beide, MediaPipe mit einer Kamera und GVHMR nur A), **Kamera C rechnet nie
mit** und dient als Prüfstein: Wer die Tiefe aus A falsch schätzt, liegt in C seitlich daneben.

```sh
make vergleich-vorbereiten NAME=<name> FELD=<m>     # Ton, Brett, MediaPipe -> punkte.npz
poddo run --down gvhmr data/vergleich/<name>/a.mp4 vergleich-<name>   # optional, GVHMR auf dem Pod
make vergleich NAME=<name> [GVHMR=data/gvhmr/vergleich-<name>/posen_d10.npz]   # -> bericht.md, vergleich.mp4
```

## Aufnahme (etwa 3 Minuten)

Drei Geräte, zum Beispiel zwei iPhones und der Mac, fest auf Stativen oder abgestützt.

1. **Aufstellen:** alle drei vor der Person in einem Bogen, etwa 3 m entfernt, ganzer Körper im Bild.
   **A in der Mitte**, B etwa 45° links davon, C etwa 45° rechts davon. A und B wie beim Live-Tracking.
2. **Einstellen:** iPhone 1×, nicht 0,5× (weniger Verzerrung), 1080p, 30 fps, Einstellungen → Kamera →
   Video aufnehmen: **HDR-Video aus** (GVHMR braucht SDR). Mac: QuickTime → Neue Videoaufnahme. Nach dem
   Start nichts mehr verstellen und nicht zoomen.
3. **Alle drei starten**, dann einmal **laut klatschen** (damit gleicht das Skript die Zeiten ab).
4. **Brett (etwa 40 s):** `uv run python scripts/vergleich-3kam/vorbereiten.py --brett-bild brett.png`, im
   Vollbild auf einem Laptop oder grossen Bildschirm zeigen (oder auf A3 drucken). **Ein Feld nachmessen**
   (in Metern, das wird `FELD`). Das Brett etwa 1,5 bis 2 m vor den Kameras langsam bewegen, kippen und
   drehen, in alle Ecken der Bilder. Es muss oft gleichzeitig in A und B und gleichzeitig in A und C ganz
   oder teilweise zu sehen sein.
5. **Bewegen (60 bis 90 s), Brett weglegen:** stehen, Arme heben und seitlich ausstrecken, in die Knie
   gehen, gehen, sich zur Seite und schräg drehen, Bein heben, ein Arm vor dem Körper. Seitliche
   Drehungen sind wichtig: Dort schätzt eine Kamera die Tiefe am schlechtesten.
6. Stoppen und die Videos als `a.mov`, `b.mov`, `c.mov` (oder `.mp4`) nach `data/vergleich/<name>/`
   kopieren (AirDrop).

Für GVHMR muss A als MP4 mit 30 fps vorliegen:
`ffmpeg -i a.mov -r 30 -c:v libx264 -crf 18 -an a.mp4` im Ordner. Die Bilder von GVHMR zählen dann ab dem
Anfang von A, wie in `punkte.npz`.

## Was herauskommt

`bericht.md` mit einer Zeile pro Verfahren:

| Kennzahl | Bedeutung |
|---|---|
| Sicht C | Punkte an die Hüfte aus drei Kameras gesetzt, in C projiziert, Abstand zu MediaPipe in C (mm in der Ebene der Person). Die ehrlichste Zahl, weil C bei keinem Verfahren mitrechnet. |
| 3D | gegen die Triangulation aus A, B und C, relativ zur Hüfte. A und B stecken darin. |
| Knie, Ellbogen | Fehler der Beugewinkel; «Knie mehr gebeugt» zeigt, ob ein Verfahren die Knie dauernd zu stark beugt |
| Rumpf | Fehler der Drehung des Rumpfs (Schultern, Hüften) |
| Zittern | mittlere Beschleunigung der Punkte (mm/Bild²) |
| Rechenzeit, Verzögerung | MediaPipe in Python auf dem Mac, EasyMocap auf der CPU, GVHMR aus dem Pod-Bericht |

Dazu `fehler.png` (Fehler über die Zeit) und mit `--video` `vergleich.mp4`: das Bild von C mit MediaPipe in
C (weiss) und allen Verfahren in Farbe.

Grenzen: MediaPipe läuft hier in Python ohne den Filter der App. Die Punkte von SMPL (EasyMocap, GVHMR)
liegen etwas anders als die von MediaPipe; darum zählen nur Schultern, Ellbogen, Handgelenke, Knie und
Knöchel. GVHMR wird mit SMPL statt SMPL-X ausgewertet (Körper gleich, Form nur ungefähr).

## Dateien

| Datei | Umgebung | Inhalt |
|---|---|---|
| `vorbereiten.py` | uv (MediaPipe) | Klatscher im Ton, ChArUco-Brett: Linsen, Lage von B und C zu A (Punktwolke aus A, Linse und Lage gemeinsam), MediaPipe, B und C auf die Zeiten von A, Feinabgleich über die Epipolargeometrie |
| `auswerten.py` | EasyMocap (`make easymocap-setup`) | Verfahren rechnen, Kennzahlen, Bericht, Video |
| `testdaten.py` | EasyMocap | künstliche Aufnahme mit drei Kameras, um `auswerten.py` zu prüfen |

Geprüft mit künstlichen Daten: Der Klatscher wird auf 1 ms gefunden. Linse und Lage liegen bei gerenderten
Brettern auf etwa 1 % und 7 mm, der Feinabgleich auf etwa 12 ms. Mit echter Aufnahme noch nicht gelaufen.
