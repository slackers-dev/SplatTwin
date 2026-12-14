#!/usr/bin/env bash
# Richtet WiLoR einmalig ein (Haende als MANO-Winkel, Entscheidung 0021). Laeuft AUF DEM POD, gestartet von
# poddo (siehe pod-do.toml). Installiert nach $POD_DO_ENV. MANO (lizenziert) kommt NICHT in die Umgebung,
# es geht bei jedem Lauf mit hoch (data/models/mpi/mano_v1_2.zip).
#
# Versionen wie im README von WiLoR: Python 3.10, torch 2.x mit CUDA.
set -euo pipefail

step() { printf '\n==> %s\n' "$*"; }
fail() { printf '\nFEHLER: %s\n' "$*" >&2; exit 1; }

step "GPU pruefen"
nvidia-smi --query-gpu=name,memory.total --format=csv,noheader || fail "keine GPU (nvidia-smi)"

step "WiLoR klonen"
git clone --recursive --depth 1 https://github.com/rolpotamias/WiLoR "$POD_DO_ENV/WiLoR"
cd "$POD_DO_ENV/WiLoR"
git log -1 --format='Stand WiLoR: %h %cs'

step "Python 3.10 Umgebung"
uv venv --python 3.10 .venv
# shellcheck disable=SC1091
source .venv/bin/activate
PIP=(uv pip install)
"${PIP[@]}" pip setuptools wheel cython "numpy<2"
"${PIP[@]}" --index-url https://download.pytorch.org/whl/cu121 "torch==2.3.0" "torchvision==0.18.0"
# chumpy (fuer MANO-pkl) importiert beim Bauen pip und numpy: ohne Isolation
"${PIP[@]}" --no-build-isolation chumpy
# chumpy steht dort als Git-Abhaengigkeit, die ohne pip nicht baut: schon oben installiert, hier weglassen
grep -v -i chumpy requirements.txt > /tmp/wilor-requirements.txt
cat /tmp/wilor-requirements.txt
"${PIP[@]}" -r /tmp/wilor-requirements.txt
"${PIP[@]}" huggingface_hub

step "Pakete pruefen"
python - <<'PY'
import torch
print("torch", torch.__version__, "CUDA", torch.version.cuda, "GPU verfuegbar:", torch.cuda.is_available())
assert torch.cuda.is_available(), "torch sieht keine GPU"
import smplx, ultralytics  # noqa: F401
from wilor.models import load_wilor  # noqa: F401
print("Pakete OK")
PY

step "Gewichte (Detektor, WiLoR, Konfiguration)"
mkdir -p pretrained_models
python - <<'PY'
from huggingface_hub import hf_hub_download
for f in ["detector.pt", "wilor_final.ckpt", "model_config.yaml"]:
    hf_hub_download("rolpotamias/WiLoR", f"pretrained_models/{f}", repo_type="space", local_dir=".")
    print("geladen:", f)
PY
ls -lh pretrained_models
echo "WiLoR eingerichtet"
