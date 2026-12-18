#!/bin/bash
# Puts the demo video together: the rendered animation (render.cjs), the ElevenLabs voiceover
# lines and music in audio/. Writes website/assets/demo.mp4, demo.webm and demo-poster.jpg.
#   scripts/demo/assemble.sh app.mp4
set -euo pipefail
cd "$(dirname "$0")"
APP="${1:?usage: assemble.sh rendered-app.mp4}"
OUT=../../website/assets
# Seconds into the video where each voiceover line starts (see audio/lines.json for the text).
declare -a CUES=(i0:0.25 l1:5.15 l2:7.1 l3:11.7 l4:21.5 l5:31.4 l6:40.2 l7:47.4 l8:57.0)
INPUTS=(-i "$APP" -i audio/music.mp3); FILTERS=""; MIX=""
for i in "${!CUES[@]}"; do
  name="${CUES[$i]%%:*}"; at="${CUES[$i]##*:}"; n=$((i + 2))
  INPUTS+=(-i "audio/$name.mp3")
  FILTERS+="[$n:a]adelay=$(awk "BEGIN{print int($at*1000)}")|$(awk "BEGIN{print int($at*1000)}"),volume=1.0[v$i];"
  MIX+="[v$i]"
done
LEN=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$APP")
FILTERS+="${MIX}amix=inputs=${#CUES[@]}:normalize=0[vo];[vo]asplit[vo1][vo2];"
FILTERS+="[1:a]atrim=0:$LEN,afade=t=in:d=1,afade=t=out:st=$(awk "BEGIN{print $LEN-3}"):d=3,volume=0.16[mus];"
FILTERS+="[mus][vo1]sidechaincompress=threshold=0.02:ratio=10:attack=20:release=400[duck];"
FILTERS+="[duck][vo2]amix=inputs=2:normalize=0,loudnorm=I=-16:TP=-1.5[a]"
ffmpeg -y -loglevel error "${INPUTS[@]}" -filter_complex "$FILTERS" -map 0:v -map "[a]" \
  -c:v libx264 -crf 22 -preset slow -pix_fmt yuv420p -movflags +faststart -c:a aac -b:a 160k "$OUT/demo.mp4"
ffmpeg -y -loglevel error -i "$OUT/demo.mp4" -c:v libvpx-vp9 -crf 36 -b:v 0 -row-mt 1 -c:a libopus -b:a 96k "$OUT/demo.webm"
ffmpeg -y -loglevel error -ss 14.9 -i "$OUT/demo.mp4" -frames:v 1 -q:v 3 "$OUT/demo-poster.jpg"
ls -la "$OUT"/demo*
