#!/usr/bin/env bash
# Richtet GVHMR einmalig ein. Laeuft AUF DEM POD, gestartet von poddo (siehe pod-do.toml).
# Installiert nach $POD_DO_ENV, poddo sichert den Ordner danach als Archiv auf dem Global Volume.
#
# Versionen wie in docs/INSTALL.md von GVHMR: Python 3.10, torch 2.3.0, CUDA 12.1. Ohne DPVO (die Kamera
# steht bei uns fest). Die Koerpermodelle (SMPL, SMPL-X) kommen NICHT in die Umgebung, sie gehen bei jedem
# Lauf mit hoch (gvhmr_modelle.sh).
#
# NOCH NICHT GETESTET auf einem echten Pod (Stand 04.12.2026).
set -euo pipefail

step() { printf '\n==> %s\n' "$*"; }
fail() { printf '\nFEHLER: %s\n' "$*" >&2; exit 1; }

step "GPU pruefen"
nvidia-smi --query-gpu=name,memory.total --format=csv,noheader || fail "keine GPU (nvidia-smi)"

step "GVHMR klonen"
git clone --depth 1 https://github.com/zju3dv/GVHMR "$POD_DO_ENV/GVHMR"
cd "$POD_DO_ENV/GVHMR"
git log -1 --format='Stand GVHMR: %h %cs'

step "Python 3.10 Umgebung"
uv venv --python 3.10 .venv
# shellcheck disable=SC1091
source .venv/bin/activate
PIP=(uv pip install)

step "Abhaengigkeiten aus requirements.txt"
# chumpy und cython_bbox importieren beim Bauen pip, numpy und Cython: vorher installieren, ohne Isolation
"${PIP[@]}" pip setuptools wheel cython "numpy==1.23.5"
"${PIP[@]}" --no-build-isolation chumpy cython_bbox
# --index-strategy: torch==2.3.0+cu121 kommt vom PyTorch-Index, der Rest von PyPI
"${PIP[@]}" --index-strategy unsafe-best-match -r requirements.txt
"${PIP[@]}" -e .
"${PIP[@]}" gdown huggingface_hub

step "Pakete pruefen"
python - <<'EOF'
import torch
print("torch", torch.__version__, "CUDA", torch.version.cuda, "GPU verfuegbar:", torch.cuda.is_available())
assert torch.cuda.is_available(), "torch sieht keine GPU"
import pytorch3d, smplx, ultralytics, timm  # noqa: F401
import hmr4d  # noqa: F401
print("Pakete OK")
EOF

step "Checkpoints (GVHMR, HMR2, ViTPose, YOLO)"
C=inputs/checkpoints
mkdir -p "$C" outputs
need=("gvhmr/gvhmr_siga24_release.ckpt" "hmr2/epoch=10-step=25000.ckpt" "vitpose/vitpose-h-multi-coco.pth")
missing() { for f in "${need[@]}"; do [ -s "$C/$f" ] || return 0; done; return 1; }
# 1. Google-Drive-Ordner aus INSTALL.md
gdown --folder "https://drive.google.com/drive/folders/1eebJ13FUEXrKBawHpJroW0sNSxLjh9xD" -O "$C" --remaining-ok \
  || echo "WARNUNG: Google Drive hat nicht alles geliefert"
# gdown legt je nach Version einen Unterordner mit dem Namen des Drive-Ordners an
for sub in "$C"/*/; do
  for f in "${need[@]}" yolo/yolov8x.pt; do
    if [ -s "$sub$f" ] && [ ! -s "$C/$f" ]; then mkdir -p "$C/$(dirname "$f")"; mv "$sub$f" "$C/$f"; fi
  done
done
# 2. Ausweichen auf eine Kopie bei Hugging Face (camenduru/GVHMR), falls Drive drosselt
if missing; then
  echo "Drive unvollstaendig, versuche Hugging Face"
  python - <<'EOF'
from huggingface_hub import hf_hub_download
for f in ["gvhmr/gvhmr_siga24_release.ckpt", "hmr2/epoch=10-step=25000.ckpt",
          "vitpose/vitpose-h-multi-coco.pth", "yolo/yolov8x.pt"]:
    try:
        hf_hub_download("camenduru/GVHMR", f, local_dir="inputs/checkpoints")
        print("geladen:", f)
    except Exception as e:  # noqa: BLE001
        print("nicht geladen:", f, e)
EOF
fi
missing && fail "Checkpoints fehlen: $(for f in "${need[@]}"; do [ -s "$C/$f" ] || printf '%s ' "$f"; done)"
# YOLO laedt ultralytics notfalls selbst (yolov8x.pt aus den GitHub-Releases)
if [ ! -s "$C/yolo/yolov8x.pt" ]; then
  mkdir -p "$C/yolo" && (cd "$C/yolo" && python -c "from ultralytics import YOLO; YOLO('yolov8x.pt')")
fi
ls -lh "$C"/*/
echo "GVHMR eingerichtet"
