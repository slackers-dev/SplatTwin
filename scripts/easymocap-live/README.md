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
| `client.py` | Test über den Server (`--example` schreibt das Beispiel des Vertrags) |
| `fixture.py` | Daten für den Swift-Test `EasymocapLiveTests` |

Messen:

```sh
data/tools/easymocap/.venv/bin/python scripts/easymocap-live/bench.py --frames 600 --delay 3
```

Der Server setzt `OPENBLAS_NUM_THREADS=1`; sonst streiten sich OpenBLAS und torch um die Kerne und ein
Bild braucht 250 ms statt 10 ms.
