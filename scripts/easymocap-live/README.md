# EasyMocap live mit zwei Kameras

Server für die Wahl «Körper: EasyMocap (2 Kameras)» in der Mac-App (Entscheidung 0019). Er passt das
Körpermodell SMPL an die Punkte von MediaPipe aus beiden Kameras an, live mit wenigen Bildern
Verzögerung, auf der CPU des Macs.

```sh
make easymocap-setup   # einmal: EasyMocap (Commit e6006fd) und Umgebung in data/tools/easymocap/
make easymocap         # Server auf ws://127.0.0.1:8766 (die App startet ihn auch selbst)
```

`setup.sh` braucht das SMPL-Modell (neutral) als ZIP in `data/` wie bei Kevins
`setup-easymocap.sh` auf dem Pod (Branch `feat/avaturn-easymocap`), von dem die Einrichtung abgeleitet ist.

| Datei | Inhalt |
|---|---|
| `server.py` | WebSocket-Server, Vertrag `contracts/easymocap-stream.schema.json` |
| `livefit.py` | Triangulieren, Körperform, gleitendes Fenster (`LiveFit.push`) |
| `gauss_newton.py` | Löser mit den Termen und Gewichten von EasyMocaps `optimizePose3D` |
| `synth.py`, `bench.py` | synthetische Szene aus GVHMR-Bewegung mit zwei Kameras, Messung |
| `livefit_mono.py` | Versuch mit **einer Kamera**: SMPL im gleitenden Fenster an die 2D-Punkte von MediaPipe, Terme wie `config/fit/1v1p.yml` (mono-smpl), Startwert SPIN pro Bild. Noch nicht im Server und nicht in der App |
| `mono_sim.py` | `livefit_mono.py` Bild für Bild auf einer Aufnahme (Daten von `scripts/gvhmr-stream/easymocap_mono.py`) |
| `client.py` | Test über den Server (`--example` schreibt das Beispiel des Vertrags) |
| `fixture.py` | Daten für den Swift-Test `EasymocapLiveTests` |

Messen:

```sh
data/tools/easymocap/.venv/bin/python scripts/easymocap-live/bench.py --frames 600 --delay 3
```

Der Server setzt `OPENBLAS_NUM_THREADS=1`; sonst streiten sich OpenBLAS und torch um die Kerne und ein
Bild braucht 250 ms statt 10 ms.

## Versuch mit einer Kamera

```sh
data/tools/easymocap/.venv/bin/python scripts/gvhmr-stream/easymocap_mono.py   # EasyMocap offline, SPIN pro Bild
data/tools/easymocap/.venv/bin/python scripts/easymocap-live/mono_sim.py        # live simuliert
data/tools/easymocap/.venv/bin/python scripts/gvhmr-stream/varianten_video.py   # Video mit allen Varianten
```

Auf der Aufnahme von Beni (975 Bilder): 8 ms Anpassung und 28 ms SPIN pro Bild auf der CPU, 3 Bilder
Verzögerung, zusammen etwa 0,14 s. Im Bild sitzen die Punkte fast wie offline (Median 14 statt 13 px). Relativ
zur Hüfte im Mittel 32 mm neben dem Ergebnis offline. Die Tiefe zittert mit 4,5 mm/Bild² mehr als offline (1,7)
und GVHMR (3,2), aber viel weniger als MediaPipe (13,6).
