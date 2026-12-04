# Rechnen auf RunPod mit pod-do

Was eine Nvidia-GPU braucht (LHM++, ExAvatar, EasyMocap), rechnet ein gemieteter Pod bei
[RunPod](https://www.runpod.io). Bedient wird er vom Mac aus mit
[pod-do](https://github.com/slackers-dev/pod-do). Ein Befehl startet den Pod, lädt die Eingaben hoch,
rechnet und holt das Ergebnis. Die Aufgaben stehen in [`pod-do.toml`](../../pod-do.toml).
Hintergrund in [Entscheidung 0008](../../project-documentation/entscheidungen/0008-gpu-runner-pod-do.md).

> **Getestet am 26.11.2026** auf einer L4 mit den Beispielbildern von LHM++: Ergebnis-PLY mit 160 000
> Gaussians. Von null (neuer Pod) bis zum Ergebnis gut 5 Minuten, davon etwa 1 Minute rechnen, rund 6 Rappen.

## Einmal einrichten

```sh
uv tool install git+https://github.com/slackers-dev/pod-do
pod-do login            # API-Schlüssel aus RunPod → Settings → API Keys, landet im Schlüsselbund
pod-do volume --create  # Global Volume, die ersten 100 GB sind gratis
pod-do check            # Konfiguration lesen, freie GPUs zeigen
```

## Avatar aus Fotos (LHM++)

```sh
make lhm FOTOS=~/Desktop/fotos-beniam            # Name = Ordnername
make lhm FOTOS=~/Desktop/fotos-beniam NAME=beniam
pod-do down                                      # Pod gleich weg, sonst nach 20 min Leerlauf
```

Ergebnis: `data/lhm/<name>/avatar.ply` (T-Pose, SMPL-X). Die aufbereiteten Fotos liegen daneben in
`data/lhm/<name>/fotos/`. Fotos als JPG, PNG oder HEIC, höchstens 16. Danach kopiert
`lhm_zum_viewer.py` den Avatar nach `data/runs/lhm-<name>/`, stellt ihn auf den Boden und schreibt das
SMPL-X-Skelett mit den Gewichten von LHM++ (`smplx.json`, `smplx_skin.bin`; auf dem Pod mitgeschrieben von
`lhm_export.py`). Ansehen mit `viewer.html?run=lhm-<name>`, bewegen in der Mac-App unter «Tracking» (Lauf `lhm-<name>` wählen).
Für den alten Weg über das Roboter-Skelett entsteht zusätzlich `rig.json` (Gelenke aus einem Render von
vorne mit MediaPipe, Kontrolle in `rig_render.jpg`).

**SMPL-X-Lizenz:** Gewichte und Gelenke stammen aus dem SMPL-X-Modell (nur Forschung und Studium). Sie
liegen nur unter `data/`, nie im Repo.

Fotos aus einem Video: Standbilder einer langsamen Drehung in A-Haltung, z. B. 13 Stück für
`data/beispiel-fotos/beni-video` (`ffmpeg -ss <sekunde> -i video.mp4 -frames:v 1 -q:v 2 bild.jpg`).

Fotos aus einer Drehaufnahme: etwa jedes 15. Bild aus `data/runs/<lauf>/frames/` nehmen, 8 Stück reichen.

**Das Einrichten** (LHM++ installieren, CUDA-Erweiterungen bauen, 13 GB Modelle laden, Probelauf) dauert
etwa 25 Minuten und läuft nur einmal, oder wenn sich `setup-lhm.sh` oder `image` ändert. Danach liegt die
Umgebung als Archiv (14 GB) auf dem Volume, und ein neuer Pod holt sie in etwa 2 Minuten.

**API-Schlüssel:** pod-do liest ihn auch aus `POD_API_KEY` in der `.env` im Projekt (steht in `.gitignore`).

**Gute Fotos** (laut LHM++): 4 bis 8 Stück rundherum (vorne, Seiten, hinten, schräg), hoch aufgelöst,
gleiches Licht, ganze Person im Bild, Hände gut sichtbar, mindestens eines mit ausgebreiteten Armen
(A-Pose wie in [`docs/drehbuch-brush.md`](../../docs/drehbuch-brush.md)).

## Avatar aus einem Video (ExAvatar)

ExAvatar trainiert aus einem Video einen Avatar mit Körper, Händen und Mimik auf SMPL-X. Aufnahme nach
[`docs/drehbuch-exavatar.md`](../../docs/drehbuch-exavatar.md), Kamera fest.

```sh
pod-do run exavatar beni     # Daten aus data/exavatar/beni/, Ergebnis in data/exavatar/beni/avatar/
```

Vorbereiten (einmal pro Video):

1. Video als SDR-MP4 nach `data/exavatar/<name>/video.mp4`. iPhone-Videos sind HDR (Dolby Vision) und
   liegen gedreht im Container: `avconvert --source IMG.MOV --preset Preset1920x1080 --output v.mov`,
   dann `ffmpeg -i v.mov -c copy -an video.mp4`.
2. `frame_list_all.txt`, `frame_list_train.txt`, `frame_list_test.txt` daneben, eine Bildnummer pro
   Zeile (ab 0). Nur Bilder, auf denen die ganze Person zu sehen ist. Bewährt: alle mit 10 Bildern pro
   Sekunde (`seq 120 3 1680`), Training mit 5 (`seq 120 6 1680`), Test eine Auswahl daraus.
   **Achtung:** Das Fitting löscht alle Bilder, die nicht in `frame_list_all.txt` stehen.
3. Die Körpermodelle (SMPL-X, FLAME, SMPL) brauchen eigene Konten bei den MPI-Seiten. Die ZIPs
   unverändert nach `data/models/mpi/` (Liste in `data/models/mpi/LIESMICH.md`). Sie gehen bei jedem Lauf
   mit hoch und kommen nie in die Umgebung oder ins Repo; `exavatar_modelle.sh` legt sie auf dem Pod ab.

Ablauf auf dem Pod: Bilder aus dem Video, SMPL-X anpassen (DECA, Hand4Whole, DWPose, Fit), Masken (SAM),
Hintergrund (Depth-Anything), Training (5 Epochen), Ansichten in Ruhehaltung. `exavatar_export.py` wertet
die Netze von ExAvatar einmal in der Ruhehaltung aus und schreibt `avatar.ply` und `skin.npz` im selben
Format wie LHM++. `lhm_zum_viewer.py <name> exavatar` legt daraus `data/runs/exavatar-<name>/` an.

Die Umgebung (torch 2.1.2, mmcv 2.1, pytorch3d 0.7.5, 7.6 GB Archiv) ist eingerichtet. Gemessen mit
kevatar (445 Bilder) auf einer L4: Fitting etwa 1.5 h, mit dem Training zusammen deutlich länger als die
2 bis 3 Stunden aus den Issues, darum `max_hours = 12`. Läuft über Nacht; danach `pod-do attach` und
`uv run python scripts/pod-do/lhm_zum_viewer.py <name> exavatar` (nach `attach` läuft dieser Schritt
nicht von selbst).

## Bewegung aus einem Video (EasyMocap, Versuch)

[EasyMocap](https://github.com/zju3dv/EasyMocap) passt das Körpermodell SMPL an ein Video an und liefert
die Parameter pro Bild. Es rechnet nur offline, eine Live-Variante gibt es nicht.

```sh
pod-do run easymocap data/videos/aufnahme.mp4            # Name = Dateiname ohne Endung
pod-do run easymocap data/videos/aufnahme.mp4 tanz smpl-rotate
```

> **Getestet am 04.12.2026** auf einer RTX 2000 Ada ($0.24/h) mit einem Video von 20 s (601 Bilder,
> 720 × 1280): 2D-Punkte 50 s, Anpassung samt Kontrollvideo 3.5 min, zusammen 4.5 min und rund 2 Rappen.
> Einrichten von null etwa 4 Minuten, die Umgebung ist als Archiv 3 GB gross.

Ergebnis in `data/mocap/easymocap/<name>/`:

| Datei | Inhalt |
|---|---|
| `video.mp4` | das aufbereitete Video (SDR, 30 Bilder pro Sekunde, lange Seite höchstens 1280) |
| `smpl/000000.json` … | pro Bild `poses` (69 Werte, ohne Drehung der Wurzel), `shapes`, `Rh`, `Th` |
| `smplfull/` | dasselbe mit 72 Werten in `poses`, die ersten 3 sind 0 |
| `joints3d.json` | die 24 Gelenke von SMPL pro Bild in Kamerakoordinaten (Meter) |
| `keypoints2d/` | die 2D-Punkte von MediaPipe im Format von OpenPose (25 Punkte) |
| `intri.yml`, `extri.yml` | die angenommene Kamera |
| `smplmesh.mp4` | Kontrolle: das Modell über dem Video |
| `meta.json` | Bildrate, Zahl der Bilder, Rechenzeiten |
| `track.json` | die Bewegung im gemeinsamen Format (`contracts/track-smplx`): `global_orient`, `body_pose`, `transl` pro Bild und die Gelenke der Ruhehaltung. Schreibt `splattwin track <name>` nach dem Herunterladen, liest `splattwin play <name>` |

Ablauf auf dem Pod (`easymocap_lauf.sh`): Bilder aus dem Video, 2D-Punkte mit MediaPipe Holistic,
Startwert pro Bild mit SPIN, dann die Anpassung über alle Bilder gemeinsam (`apps/demo/mocap.py --mono`).
Das dritte Argument wählt den Weg von EasyMocap ohne «mono-»: `smpl` (Vorgabe), `smpl-rotate` für
Drehungen, `smpl-fast` für schnelle Bewegung, `smpl-robust` bei unsicheren 2D-Punkten.

**Grenzen:** Mit einer Kamera kann EasyMocap nur SMPL (Körper ohne Finger und Gesicht), nicht SMPL-X.
`Rh` ist nicht `global_orient`: EasyMocap dreht um den Ursprung, SMPL um das Becken
(`python/src/splattwin/mocap/easymocap.py` rechnet für `track.json` um). Die Kamera ist nicht kalibriert, EasyMocap nimmt
eine Brennweite von 1.2 × der kurzen Bildseite an. Im Testvideo lag das Modell im Bild gut auf der
Person (Abstand zu den 2D-Punkten im Mittel 9 Pixel), in der Tiefe aber nicht: Die Knie waren dauernd
rund 30° gebeugt, obwohl die Person gerade stand, und die ersten 25 Bilder begannen in der Hocke. Eine
andere Brennweite (1000 statt 864 Pixel) änderte daran nichts.

**SMPL-Lizenz:** Das Modell (`SMPL_python_v.1.1.0.zip`, nur Forschung und Studium) liegt in
`data/models/mpi/`, geht bei jedem Lauf mit hoch und wird danach auf dem Pod wieder gelöscht. Es kommt
nie in die Umgebung oder ins Repo. EasyMocap selbst steht unter der «Project Registration License v1.0»:
für Studium und Forschung frei, Projekte von Firmen und Organisationen müssen sich vorher registrieren.

## Als Docker-Image (optional)

`pod-do.toml` nennt für LHM++ ein privates Image `ghcr.io/slackers-dev/splattwin-lhm:<setup-hash>`. Ist der
Zugang eingerichtet, baut pod-do es einmal auf dem Pod und startet danach jeden Pod direkt daraus. Ohne
Zugang läuft alles wie bisher über das Archiv auf dem Volume. Einrichten (einmal pro Rechner, Details im
README von pod-do):

```sh
pod-do registry login ghcr.io --user <github-name>   # Token mit write:packages und read:packages
pod-do registry runpod                               # dieselben Zugangsdaten bei RunPod (oder in der Konsole)
pod-do image lhm                                     # bauen und hochladen, etwa 10 bis 15 Minuten
```

Das Image enthält Modelle mit Forschungslizenz (SMPL-X): **privat lassen**.

## Nützlich

```sh
pod-do status     # Guthaben, laufende Pods
pod-do ssh        # Shell auf dem Pod, z. B. bei Fehlern: cat /opt/pod-do/jobs/_bootstrap/log
pod-do attach     # nach Ctrl-C oder Verbindungsabbruch wieder an den Job hängen
pod-do gpus --min-vram 8
```

## Wenn etwas schiefgeht

- **EasyMocap bricht ohne Meldung ab, es fehlen Bilder in `smpl/`:** `mocap.py` startet seine Schritte
  mit `os.system` und meldet deren Fehler nicht. `easymocap_lauf.sh` zählt darum die Ergebnisse nach. Was
  beim Einrichten nötig war (alte numpy-Namen, mediapipe 0.10.21, Zertifikat des SPIN-Servers, Absturz
  des Renderers nach fünf Bildern), steht als Kommentar in `setup-easymocap.sh`.

- **`nvcc fehlt` oder Fehler beim Bauen von `pointops`, `diff-gaussian-rasterization`:** Image ohne
  CUDA-devel oder mit anderer CUDA-Version. `image` in `pod-do.toml` prüfen.
- **Neu einrichten:** Jede Änderung an `setup-lhm.sh` oder `image` richtet beim nächsten Lauf neu ein.
- **`CUDA out of memory` schon bei wenigen Fotos:** flash-attn fehlt. Ohne braucht der Sonata-Encoder mehr
  als 24 GB statt etwa 8 GB.
- **Modell-Download scheitert (401 bei Hugging Face, 403 bei ModelScope):** Das Modell liegt nur auf ModelScope,
  das bei vielen Anfragen drosselt. Später nochmals versuchen.
- **Keine GPU frei:** `pod-do gpus` zeigt, was es gibt, `make lhm ... ` mit
  `pod-do run lhm <fotos> --gpu "NVIDIA A40"` ersetzen.

## Lizenz

LHM++ steht unter Apache-2.0. Die mitgeladenen SMPL-X-Modelldateien sind nur für Forschung und Studium
freigegeben, dafür braucht es ein eigenes Konto auf https://smpl-x.is.tue.mpg.de.
