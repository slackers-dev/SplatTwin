#!/usr/bin/env bash
# Richtet EasyMocap (Bewegung aus Video, offline) einmalig ein. Laeuft AUF DEM POD, gestartet von pod-do.
# Installiert nach $POD_DO_ENV, pod-do sichert den Ordner danach als Archiv auf dem Global Volume.
#
# Die Anleitung von EasyMocap ist von 2021 (torch 1.4, mediapipe 0.10.0). Hier torch 2.3 mit CUDA 12.1
# wie bei LHM++, damit dieselben Karten gehen. Was dafuer geflickt werden muss, steht bei den Schritten.
#
# Das Koerpermodell SMPL ist lizenziert und kommt NICHT in die Umgebung. Die Aufgabe laedt das ZIP bei
# jedem Lauf hoch (scripts/pod-do/easymocap_lauf.sh).
set -euo pipefail

step() { printf '\n==> %s\n' "$*"; }
fail() { printf '\nFEHLER: %s\n' "$*" >&2; exit 1; }

# Fester Stand: der Commit, mit dem die Lizenz auf «Project Registration License v1.0» wechselte
COMMIT=e6006fd

# Downloads ausserhalb der Umgebung zwischenspeichern: scheitert setup, geht der naechste Versuch auf
# demselben Pod schneller (pod-do loescht die Umgebung vor jedem setup).
DL=/opt/pod-do/cache/dl
mkdir -p "$DL"
# Der Server von SPIN (visiondata.cis.upenn.edu) schickt sein Zwischenzertifikat nicht mit: curl auf
# Linux lehnt die Verbindung ab (Fehler 60), macOS holt das Zertifikat selbst nach. Darum ohne
# Zertifikatspruefung laden und dafuer die SHA-256-Summe pruefen (am 04.12.2026 auf dem Mac ueber eine
# gepruefte Verbindung gebildet).
fetch() { # fetch <url> <ziel> <sha256>
  local name; name=$(basename "$2")
  if [ ! -s "$DL/$name" ]; then
    curl -fsSL -k --retry 3 -o "$DL/$name.part" "$1" || fail "Download $1"
    echo "$3  $DL/$name.part" | sha256sum -c --quiet - || fail "Pruefsumme von $1 stimmt nicht"
    mv "$DL/$name.part" "$DL/$name"
  fi
  mkdir -p "$(dirname "$2")"
  cp "$DL/$name" "$2"
  [ -s "$2" ] || fail "$2 fehlt"
}

step "GPU pruefen"
nvidia-smi --query-gpu=name,memory.total --format=csv,noheader || fail "keine GPU (nvidia-smi)"

step "EasyMocap klonen (Stand $COMMIT)"
E="$POD_DO_ENV/EasyMocap"
git clone https://github.com/zju3dv/EasyMocap "$E"
cd "$E"
git checkout -q "$COMMIT"
git log -1 --format='%h %ad %s' --date=short

step "Alte numpy-Namen flicken (np.int, np.float, np.bool gibt es seit numpy 1.24 nicht mehr)"
grep -rlE 'np\.(int|float|bool)\b' --include='*.py' easymocap apps \
  | xargs -r sed -i -E 's/\bnp\.(int|float|bool)\b/\1/g'
! grep -rnE 'np\.(int|float|bool)\b' --include='*.py' easymocap apps || fail "noch alte numpy-Namen"

step "Renderer flicken (ein Renderer fuer alle Kontrollbilder)"
# plot_meshes legt fuer jedes Bild einen neuen pyrender-Renderer an und gibt ihn nie frei: Mit EGL
# stuerzt Python nach fuenf Bildern ab (Segmentation fault, Code 139), und mocap.py merkt es nicht.
V=easymocap/visualize/pyrender_wrapper.py
sed -i "s/^    renderer = Renderer()$/    renderer = getattr(plot_meshes, 'renderer', None) or Renderer(); plot_meshes.renderer = renderer/" "$V"
grep -q "plot_meshes.renderer = renderer" "$V" || fail "Renderer nicht geflickt"

step "Python 3.10 Umgebung"
uv venv --python 3.10 "$POD_DO_ENV/.venv"
# shellcheck disable=SC1091
source "$POD_DO_ENV/.venv/bin/activate"
PIP=(uv pip install)
"${PIP[@]}" pip setuptools wheel

step "torch 2.3.0 (CUDA 12.1)"
"${PIP[@]}" torch==2.3.0 torchvision==0.18.0 --index-url https://download.pytorch.org/whl/cu121

step "Uebrige Pakete"
# chumpy braucht es zum Lesen von SMPL (.pkl). 0.71 nur auf GitHub (laeuft mit numpy 1.24+), setup.py
# importiert pip: ohne Isolation bauen
"${PIP[@]}" --no-build-isolation "chumpy @ git+https://github.com/mattloper/chumpy"
# mediapipe 0.10.21: die letzte 0.10.x mit Paket fuer Python 3.10 und noch mit der alten API
# mp.solutions, die easymocap/estimator/mediapipe_wrapper.py nimmt. Die 0.10.0 aus der Anleitung und
# alles bis 0.10.14 gibt es auf PyPI nicht mehr. Bringt opencv-contrib-python mit, darum kein
# opencv-python daneben.
# Nicht aus requirements.txt: ultralytics, pytorch-lightning, tensorboard (nur fuer andere Wege),
# setuptools==59.5.0 (zu alt fuer torch 2.3).
"${PIP[@]}" numpy==1.26.4 mediapipe==0.10.21 opencv-contrib-python==4.10.0.84 \
  ipdb joblib tqdm yacs tabulate termcolor func_timeout scipy trimesh PyOpenGL==3.1.5
# pyrender verlangt PyOpenGL 3.1.0, fuer EGL ohne Bildschirm braucht es 3.1.5: ohne Abhaengigkeiten
"${PIP[@]}" --no-deps pyrender==0.1.45
"${PIP[@]}" freetype-py imageio networkx "pyglet<2" six
"${PIP[@]}" numpy==1.26.4
"${PIP[@]}" --no-deps -e "$E"

step "SPIN-Modell (Startwert fuer die Anpassung mit einer Kamera)"
fetch https://visiondata.cis.upenn.edu/spin/model_checkpoint.pt "$E/data/models/spin_checkpoint.pt" \
  28555702f657e6825d15dc8e19c1f706d437f40b20412f625fa49f930f5b114d
fetch https://visiondata.cis.upenn.edu/spin/data.tar.gz "$E/data/models/spin_data.tar.gz" \
  d6dae44df9e139b3fb9fa3393b77bf05d83d7547d75d9ac9b0791ec75a76fa50
# heisst .tar.gz, ist aber ein Archiv ohne gzip: tar ohne -z erkennt beides
tar -xf "$E/data/models/spin_data.tar.gz" -C "$E/data/models" --strip-components=1 data/smpl_mean_params.npz
rm "$E/data/models/spin_data.tar.gz"
ls -lh "$E/data/models"

step "Pakete pruefen"
python - <<'EOF'
import numpy, torch, cv2, mediapipe, chumpy, trimesh, pyrender  # noqa: F401
print("torch", torch.__version__, "CUDA", torch.version.cuda, "GPU:", torch.cuda.is_available())
assert torch.cuda.is_available(), "torch sieht keine GPU"
print("numpy", numpy.__version__, "mediapipe", mediapipe.__version__, "cv2", cv2.__version__)
import easymocap.multistage.base, easymocap.multistage.init_cnn, easymocap.multistage.lossbase  # noqa
import easymocap.datasets.base, easymocap.bodymodel.smpl, easymocap.estimator.mediapipe_wrapper  # noqa
print("EasyMocap-Module OK")
EOF

step "Probelauf: MediaPipe Holistic (laedt das schwere Modell ins Paket, also ins Archiv) und SPIN"
python - <<'EOF'
import cv2, numpy as np, torch, mediapipe as mp
img = np.full((512, 384, 3), 128, np.uint8)
with mp.solutions.holistic.Holistic(model_complexity=2) as h:
    r = h.process(cv2.cvtColor(img, cv2.COLOR_BGR2RGB))
print("Holistic laeuft, Person gefunden:", r.pose_landmarks is not None)
from easymocap.estimator.SPIN.spin_api import SPIN
spin = SPIN("data/models/smpl_mean_params.npz", "data/models/spin_checkpoint.pt", torch.device("cuda"))
out = spin.forward(img, [0, 0, 384, 512, 1.0])
print("SPIN laeuft, poses", out["poses"].shape, "shapes", out["shapes"].shape)
assert out["poses"].shape == (1, 69)
EOF
echo "EasyMocap eingerichtet"
