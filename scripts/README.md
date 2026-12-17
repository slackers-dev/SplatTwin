# Skripte

Was nicht zum Paket `splattwin` gehört: Rechnen auf dem GPU-Pod, einmalige Vorbereitungen, Messungen und
Videos für die Präsentation. Jeder Ordner hat ein eigenes README oder eine Anleitung im Kopf der Datei.

## Teil des gezeigten Wegs

| Ordner | Wozu |
|---|---|
| [`pod-do/`](pod-do/README.md) | Alles, was auf dem GPU-Pod bei RunPod läuft: Avatar mit LHM++ (`setup-lhm.sh`, `lhm_export.py`) und ExAvatar (`setup-exavatar.sh`, `exavatar_export.py`), `lhm_zum_viewer.py` legt daraus den Lauf-Ordner an. Live-Server für den Körper mit GVHMR (`gvhmr_server.py`, `gvhmr_tunnel.py`) und die Finger mit WiLoR (`wilor_worker.py`). Die Aufgaben stehen in [`pod-do.toml`](../pod-do.toml). |
| [`mediapipe-coreml/`](mediapipe-coreml/README.md) | Wandelt das Landmarkenmodell von MediaPipe einmal in ein CoreML-Modell für die Mac-App um. |
| [`pose-prior/`](pose-prior/README.md) | Trainiert den Posen-Prior der Mac-App aus der CMU-Bewegungsdatenbank (Ergebnis liegt im Repo). |
| [`buehne-video/`](buehne-video/README.md) | Macht aus einem Handyvideo ein Video der Bühne, gerechnet wie live. Daraus stammen die Videos der Präsentation. |

## Messungen und Vergleiche

Skripte, mit denen wir Entscheidungen geprüft oder Vergleichsvideos erzeugt haben. Für den Betrieb braucht
es sie nicht.

| Datei | Frage | Ergebnis in |
|---|---|---|
| `pod-do/gvhmr_stream_sim.py` | Wie gut ist GVHMR live mit kurzer Verzögerung statt offline? | Entscheidung 0017 |
| `pod-do/gvhmr_tempo.py` | Wo geht die Rechenzeit von GVHMR hin? | Verlauf, 04.12.2026 |
| `pod-do/wilor_video.py` | Finger eines Videos mit WiLoR, offline | Entscheidung 0021 |
| `gvhmr-stream/client.py` | Test-Client für den GVHMR-Server: Video wie eine Kamera abspielen | Entscheidung 0017 |
| `gvhmr-stream/vergleich_video.py`, `roboter_video.py` | Vergleichsvideos MediaPipe gegen GVHMR, im Kamerabild und mit Robotern | `data/gvhmr/vergleich/` |

## Versuche

Nicht Teil des gezeigten Stands, siehe [`project-documentation/versuche.md`](../project-documentation/versuche.md).

| Ordner oder Datei | Versuch |
|---|---|
| [`easymocap-live/`](easymocap-live/README.md) | EasyMocap live: Server für zwei Kameras auf dem Mac, dazu ein Versuch mit einer Kamera |
| [`vergleich-3kam/`](vergleich-3kam/README.md) | Vergleich von MediaPipe, EasyMocap und GVHMR an einer Aufnahme mit drei Kameras (vorbereitet, Aufnahme fehlt) |
| `gvhmr-stream/easymocap_mono.py`, `varianten_video.py` | EasyMocap mit einer Kamera und das Vergleichsvideo aller Varianten |
| `gvhmr-stream/mediapipe_punkte.py`, `pod-do/gvhmr_lift_sim.py` | Nur das GVHMR-Netz mit den Punkten von MediaPipe, ohne GPU-Server |
