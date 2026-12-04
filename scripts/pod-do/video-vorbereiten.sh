#!/usr/bin/env bash
# Bereitet ein Video fuer EasyMocap vor: SDR, aufrecht, 30 Bilder pro Sekunde, lange Seite hoechstens
# 1280 Pixel, ohne Ton. Laeuft LOKAL als `before` von pod-do (siehe pod-do.toml), mit $VIDEO und $NAME.
# Ergebnis: data/mocap/easymocap/<name>/video.mp4
set -euo pipefail

src="${VIDEO:?VIDEO fehlt}"
[ -f "$src" ] || { echo "FEHLER: $src gibt es nicht" >&2; exit 1; }
out="data/mocap/easymocap/$NAME"
mkdir -p "$out"

# iPhone-Videos sind HDR (HLG, Dolby Vision): avconvert (macOS) rechnet sauber nach SDR um
transfer=$(ffprobe -v error -select_streams v:0 -show_entries stream=color_transfer -of csv=p=0 "$src")
tmp=""
if [ "$transfer" = "arib-std-b67" ] || [ "$transfer" = "smpte2084" ]; then
  command -v avconvert >/dev/null || { echo "FEHLER: HDR-Video, avconvert fehlt (nur macOS)" >&2; exit 1; }
  tmp="$out/sdr.mov"
  avconvert --source "$src" --preset Preset1920x1080 --output "$tmp" --replace >/dev/null
  src="$tmp"
fi
# ffmpeg dreht nach dem Vermerk im Container von selbst aufrecht
ffmpeg -y -v error -i "$src" -an -r 30 -c:v libx264 -crf 18 -pix_fmt yuv420p \
  -vf "scale='if(gt(iw,ih),min(1280,iw),-2)':'if(gt(iw,ih),-2,min(1280,ih))'" "$out/video.mp4"
[ -z "$tmp" ] || rm -f "$tmp"
ffprobe -v error -select_streams v:0 -show_entries stream=width,height,nb_frames:format=duration \
  -of default=nw=1 "$out/video.mp4"
echo "Video in $out/video.mp4"
