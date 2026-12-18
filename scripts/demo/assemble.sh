#!/bin/bash
# Puts the demo video together: the Veo intro (veo/intro.mp4), the rendered app animation
# (render.cjs), the Veo outro (veo/outro.mp4), the end card, the ElevenLabs voiceover lines and
# music in audio/. Writes website/assets/demo.mp4, demo.webm, demo-poster.jpg and demo.vtt.
#   scripts/demo/assemble.sh app.mp4
set -euo pipefail
cd "$(dirname "$0")"
APP="${1:?usage: assemble.sh rendered-app.mp4}"
OUT=../../website/assets
X=0.8            # crossfade length
INTRO=9          # seconds of the intro used
APP_END=56.6     # where the app part stops (the end card follows the outro)
OUTRO=7
APP_START=$(awk "BEGIN{print $INTRO-$X}")                 # 8.2: where the app part starts
O2=$(awk "BEGIN{print $APP_START+$APP_END-$X}")          # outro starts
O3=$(awk "BEGIN{print $O2+$OUTRO-$X}")                   # end card starts
LEN=$(awk "BEGIN{print $O3+62-$APP_END-0.2}")
# Voiceover cues, in seconds of the final video.
CUES=(i0:1.0 l1:$(awk "BEGIN{print $APP_START+0.6}") l2:$(awk "BEGIN{print $APP_START+5.6}") l3:$(awk "BEGIN{print $APP_START+11.7}")
      l4:$(awk "BEGIN{print $APP_START+21.5}") l5:$(awk "BEGIN{print $APP_START+31.4}") l6:$(awk "BEGIN{print $APP_START+40.2}")
      l7:$(awk "BEGIN{print $APP_START+47.4}") l8:$(awk "BEGIN{print $O3+0.6}"))
V="fps=30,scale=1920:1080,format=yuv420p,settb=AVTB"
F="[1:v]trim=0:$INTRO,setpts=PTS-STARTPTS,$V[in];[0:v]trim=0:$APP_END,setpts=PTS-STARTPTS,$V[a1];"
F+="[2:v]trim=0:$OUTRO,setpts=PTS-STARTPTS,$V[out];[0:v]trim=56.8:62,setpts=PTS-STARTPTS,$V[a2];"
F+="[in][a1]xfade=transition=fade:duration=$X:offset=$APP_START[x1];[x1][out]xfade=transition=fade:duration=$X:offset=$O2[x2];"
F+="[x2][a2]xfade=transition=fade:duration=$X:offset=$O3[v];"
INPUTS=(-i "$APP" -i veo/intro.mp4 -i veo/outro.mp4 -i audio/music.mp3); MIX=""
for i in "${!CUES[@]}"; do
  name="${CUES[$i]%%:*}"; at="${CUES[$i]##*:}"; n=$((i + 4)); ms=$(awk "BEGIN{print int($at*1000)}")
  INPUTS+=(-i "audio/$name.mp3"); F+="[$n:a]adelay=$ms|$ms[v$i];"; MIX+="[v$i]"
done
F+="${MIX}amix=inputs=${#CUES[@]}:normalize=0[vo];[vo]asplit[vo1][vo2];"
F+="[3:a]atrim=0:$LEN,afade=t=in:d=1.5,afade=t=out:st=$(awk "BEGIN{print $LEN-3}"):d=3,volume=0.16[mus];"
F+="[mus][vo1]sidechaincompress=threshold=0.02:ratio=10:attack=20:release=400[duck];"
F+="[duck][vo2]amix=inputs=2:normalize=0,loudnorm=I=-16:TP=-1.5,atrim=0:$LEN[a]"
ffmpeg -y -loglevel error "${INPUTS[@]}" -filter_complex "$F" -map "[v]" -map "[a]" \
  -c:v libx264 -crf 22 -preset slow -pix_fmt yuv420p -movflags +faststart -c:a aac -b:a 160k "$OUT/demo.mp4"
ffmpeg -y -loglevel error -i "$OUT/demo.mp4" -c:v libvpx-vp9 -crf 36 -b:v 0 -row-mt 1 -c:a libopus -b:a 96k "$OUT/demo.webm"
ffmpeg -y -loglevel error -ss 6.5 -i "$OUT/demo.mp4" -frames:v 1 -q:v 3 "$OUT/demo-poster.jpg"
# Captions from the voiceover lines.
python3 - "$OUT/demo.vtt" "${CUES[@]}" <<'PY'
import json, subprocess, sys
lines = dict(json.load(open('audio/lines.json'))); out = ['WEBVTT', '']
f = lambda t: '%02d:%06.3f' % (t // 60, t % 60)
for cue in sys.argv[2:]:
    n, t = cue.split(':'); t = float(t)
    d = float(subprocess.run(['ffprobe', '-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', f'audio/{n}.mp3'], capture_output=True, text=True).stdout)
    out += [f'00:{f(t)} --> 00:{f(t + d)}', lines[n], '']
open(sys.argv[1], 'w').write('\n'.join(out))
PY
echo "app starts at $APP_START s; length $LEN s"
ls -la "$OUT"/demo*
