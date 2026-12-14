#!/usr/bin/env bash
# Legt SMPL-X und SMPL dorthin, wo GVHMR sie erwartet (inputs/checkpoints/body_models). Laeuft AUF DEM POD
# vor jedem Lauf. Arg 1: Ordner mit den ZIP-Dateien von den MPI-Seiten (data/models/mpi/LIESMICH.md),
# Arg 2: GVHMR-Ordner.
set -euo pipefail
ZIPS="$1"
G="$2"
B="$G/inputs/checkpoints/body_models"
W=$(mktemp -d)
fail() { printf '\nFEHLER: %s\n' "$*" >&2; exit 1; }

for z in "$ZIPS"/models_smplx_v1_1.zip "$ZIPS"/SMPL_python_v.1.1.0.zip; do
  [ -f "$z" ] || fail "$(basename "$z") fehlt in data/models/mpi/"
  unzip -q -o "$z" -d "$W/$(basename "$z" .zip)"
done
find_one() {
  local hit
  hit=$(find "$W" -type f -name "$1" | head -n 1)
  [ -n "$hit" ] || fail "$1 nicht in den ZIPs"
  echo "$hit"
}
mkdir -p "$B/smplx" "$B/smpl"
for g in NEUTRAL MALE FEMALE; do cp "$(find_one "SMPLX_$g.npz")" "$B/smplx/SMPLX_$g.npz"; done
# GVHMR braucht SMPL nur fuer die Kontrollvideos
cp "$(find_one basicmodel_neutral_lbs_10_207_0_v1.1.0.pkl)" "$B/smpl/SMPL_NEUTRAL.pkl"
cp "$(find_one basicmodel_m_lbs_10_207_0_v1.1.0.pkl)" "$B/smpl/SMPL_MALE.pkl"
cp "$(find_one basicmodel_f_lbs_10_207_0_v1.1.0.pkl)" "$B/smpl/SMPL_FEMALE.pkl"
rm -rf "$W"
echo "Koerpermodelle fuer GVHMR abgelegt"
