#!/usr/bin/env bash
# Richtet EasyMocap fuer den Live-Server mit zwei Kameras ein (Entscheidung 0019), auf dem Mac, einmalig.
# Alles landet in data/tools/easymocap/ (nicht im Repo): EasyMocap selbst, eine eigene Python-Umgebung
# (.venv, nicht die von splattwin: EasyMocap braucht numpy < 2 und chumpy) und das Koerpermodell SMPL.
#
# Die Flicken fuer neuere Pakete kommen aus scripts/pod-do/setup-easymocap.sh von Kevin (Branch
# feat/avaturn-easymocap): fester Stand von EasyMocap, alte numpy-Namen, chumpy von GitHub.
#
#   bash scripts/easymocap-live/setup.sh        (oder: make easymocap-setup)
set -euo pipefail

step() { printf '\n==> %s\n' "$*"; }
fail() { printf '\nFEHLER: %s\n' "$*" >&2; exit 1; }

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DIR="$ROOT/data/tools/easymocap"
E="$DIR/EasyMocap"
SMPL_ZIP="$ROOT/data/models/mpi/SMPL_python_v.1.1.0.zip"
# Fester Stand: der Commit, mit dem die Lizenz auf «Project Registration License v1.0» wechselte
COMMIT=e6006fd

command -v uv >/dev/null || fail "uv fehlt (https://docs.astral.sh/uv/)"
[ -f "$SMPL_ZIP" ] || fail "SMPL fehlt: $SMPL_ZIP (von https://smpl.is.tue.mpg.de, siehe data/models/mpi/LIESMICH.md)"
mkdir -p "$DIR"

step "EasyMocap klonen (Stand $COMMIT)"
if [ ! -d "$E/.git" ]; then
  git clone -q https://github.com/zju3dv/EasyMocap "$E"
fi
git -C "$E" fetch -q origin 2>/dev/null || true
git -C "$E" checkout -q -f "$COMMIT"
git -C "$E" log -1 --format='%h %ad %s' --date=short

step "Alte numpy-Namen flicken (np.int, np.float, np.bool gibt es seit numpy 1.24 nicht mehr)"
grep -rlE 'np\.(int|float|bool)\b' --include='*.py' "$E/easymocap" | while read -r f; do
  perl -pi -e 's/\bnp\.(int|float|bool)\b/$1/g' "$f"
done
! grep -rnE 'np\.(int|float|bool)\b' --include='*.py' "$E/easymocap" || fail "noch alte numpy-Namen"

step "Python-Umgebung (3.12, CPU)"
[ -d "$DIR/.venv" ] || uv venv -q --python 3.12 "$DIR/.venv"
PY="$DIR/.venv/bin/python"
uv pip install -q --python "$PY" pip setuptools wheel
uv pip install -q --python "$PY" torch numpy==1.26.4 scipy opencv-python-headless tqdm yacs tabulate termcolor websockets matplotlib
# chumpy braucht es zum Lesen von SMPL (.pkl). Die Fassung auf PyPI laeuft mit neuem Python nicht, die von
# GitHub schon; setup.py importiert pip: ohne Isolation bauen
uv pip install -q --python "$PY" --no-build-isolation "chumpy @ git+https://github.com/mattloper/chumpy"

step "SMPL (neutral) nach EasyMocap/data/smplx/smpl"
mkdir -p "$E/data/smplx/smpl"
unzip -q -o -j "$SMPL_ZIP" 'SMPL_python_v.1.1.0/smpl/models/basicmodel_neutral_lbs_10_207_0_v1.1.0.pkl' -d "$E/data/smplx/smpl"
mv -f "$E/data/smplx/smpl/basicmodel_neutral_lbs_10_207_0_v1.1.0.pkl" "$E/data/smplx/smpl/SMPL_NEUTRAL.pkl"
[ -f "$E/data/smplx/J_regressor_body25.npy" ] || fail "J_regressor_body25.npy fehlt in EasyMocap/data/smplx"

step "Pruefen"
OPENBLAS_NUM_THREADS=1 "$PY" - "$E" "$ROOT/scripts/easymocap-live" <<'EOF'
import sys, time
sys.path.insert(0, sys.argv[2])
import numpy as np
from livefit import LiveFit, Model
t = time.perf_counter()
m = Model(sys.argv[1])
fit = LiveFit(m)
x = np.zeros(75); x[5] = 3
k = m.joints(x, fit.shapes)
print(f"Modell geladen in {time.perf_counter() - t:.1f} s, 25 Punkte, Huefte bei z = {k[8, 2]:.2f} m")
EOF
echo
echo "Fertig. Server starten: make easymocap"
