#!/usr/bin/env bash
# Bewegung aus einem Video mit einer Kamera: Bilder, 2D-Punkte (MediaPipe Holistic), SMPL anpassen.
# Laeuft AUF DEM POD als Aufgabe easymocap (siehe pod-do.toml), im Job-Ordner mit video.mp4 und dem
# SMPL-ZIP. Arg 1: Name der Aufnahme, Arg 2: Weg von EasyMocap ohne «mono-» (smpl, smpl-rotate,
# smpl-fast, smpl-robust, siehe config/mocap_index.yml).
# Ergebnis in out/: smpl/<bild>.json (poses, shapes, Rh, Th), smplfull/, keypoints2d/, Kamera,
# joints3d.json (24 SMPL-Gelenke pro Bild), smplmesh.mp4 (Kontrolle) und meta.json (Bildrate, Zeiten).
set -euo pipefail
NAME="$1"
MODE="${2:-smpl}"
E="$POD_DO_ENV/EasyMocap"
D="$JOB/seq"
OUT="$JOB/out"
step() { printf '\n==> %s\n' "$*"; }
fail() { printf '\nFEHLER: %s\n' "$*" >&2; exit 1; }
# shellcheck disable=SC1091
source "$POD_DO_ENV/.venv/bin/activate"

# SMPL (lizenziert) nur fuer diesen Lauf: im Job-Ordner entpacken, in EasyMocap verlinken, danach weg
mkdir -p "$JOB/bodymodels"
unzip -q -o "$JOB/SMPL_python_v.1.1.0.zip" 'SMPL_python_v.1.1.0/smpl/models/basicmodel_neutral*' -d "$JOB/bodymodels"
ln -sfn "$JOB/bodymodels" "$E/data/bodymodels"
trap 'rm -f "$E/data/bodymodels"; rm -rf "$JOB/bodymodels"' EXIT

rm -rf "$D" "$OUT"
mkdir -p "$D/videos" "$OUT"
cp "$JOB/video.mp4" "$D/videos/$NAME.mp4"
FPS=$(ffprobe -v error -select_streams v:0 -show_entries stream=r_frame_rate -of csv=p=0 "$JOB/video.mp4")
cd "$E"
T0=$(date +%s)

step "Bilder aus dem Video"
python apps/preprocess/extract_image.py "$D"
N=$(find "$D/images/$NAME" -name '*.jpg' | wc -l)
[ "$N" -gt 0 ] || fail "keine Bilder aus dem Video"
echo "$N Bilder, Bildrate $FPS"
T1=$(date +%s)

step "2D-Punkte mit MediaPipe Holistic"
python apps/preprocess/extract_keypoints.py "$D" --mode mp-holistic
[ "$(find "$D/annots/$NAME" -name '*.json' | wc -l)" -eq "$N" ] || fail "2D-Punkte unvollstaendig"
T2=$(date +%s)

step "SMPL anpassen (mono-$MODE)"
# Kontrollbilder nur, wenn der Pod ohne Bildschirm rendern kann (EGL, sonst OSMesa)
RENDER=()
for p in egl osmesa; do
  if PYOPENGL_PLATFORM=$p python -c "import pyrender; pyrender.OffscreenRenderer(64, 64)" 2>/dev/null; then
    export PYOPENGL_PLATFORM=$p; break
  fi
  unset PYOPENGL_PLATFORM
done
if [ -z "${PYOPENGL_PLATFORM:-}" ]; then
  echo "Hinweis: kein Renderer (EGL, OSMesa), darum ohne Kontrollvideo"
  RENDER=(--opt_data args.writer.render.enable False)
else
  echo "Renderer: $PYOPENGL_PLATFORM"
fi
python apps/demo/mocap.py "$D" --mono --mode "$MODE" --exp smpl "${RENDER[@]}"
# mocap.py startet seine Schritte mit os.system und beendet sich auch bei Fehlern mit Code 0
R="$D/output-smpl"
[ "$(find "$R/smpl/$NAME" -name '*.json' 2>/dev/null | wc -l)" -eq "$N" ] || fail "Anpassung ohne Ergebnis"
T3=$(date +%s)

step "Ergebnis sammeln"
cp -r "$R/smpl/$NAME" "$OUT/smpl"
cp -r "$R/smplfull/$NAME" "$OUT/smplfull"
cp -r "$D/annots/$NAME" "$OUT/keypoints2d"
cp "$D/intri.yml" "$D/extri.yml" "$OUT/"
cp "$R/smplmesh/$NAME.mp4" "$OUT/smplmesh.mp4" 2>/dev/null || true
python "$JOB/easymocap_export.py" "$OUT/smpl" "$OUT/joints3d.json"
python - "$OUT/meta.json" <<EOF
import json, subprocess, sys
import cv2
img = cv2.imread("$D/images/$NAME/000000.jpg")
json.dump({
    "name": "$NAME",
    "source": "EasyMocap",
    "commit": subprocess.check_output(["git", "rev-parse", "--short", "HEAD"], text=True).strip(),
    "mode": "mono-$MODE",
    "model": "smpl",
    "keypoints": "mediapipe-holistic",
    "fps": "$FPS",
    "frames": $N,
    "width": img.shape[1],
    "height": img.shape[0],
    "gpu": subprocess.check_output(
        ["nvidia-smi", "--query-gpu=name", "--format=csv,noheader"], text=True).strip(),
    "seconds": {"images": $((T1 - T0)), "keypoints": $((T2 - T1)), "fit": $((T3 - T2))},
}, open(sys.argv[1], "w"), indent=2)
EOF
cat "$OUT/meta.json"
echo
echo "Fertig: $N Bilder in $((T3 - T0)) s"
