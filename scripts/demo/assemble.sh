#!/bin/bash
# Puts the demo video together: the Veo intro (veo/intro.mp4), the rendered app animation
# (render.cjs, played SPEED times faster), the Veo outro (veo/outro.mp4), the end card, the
# ElevenLabs voiceover lines, music and a whoosh on each scene change, all in audio/.
# Writes website/assets/demo.mp4, demo.webm, demo-poster.jpg, demo-thumb.jpg and demo.vtt.
#   scripts/demo/assemble.sh app.mp4
# Windows and Linux: the end card and its voice line say "coming soon" by default. Once their
# packages are released, render and assemble with PLATFORMS=out:
#   PLATFORMS=out node render.cjs app.mp4 && PLATFORMS=out ./assemble.sh app.mp4
set -euo pipefail
cd "$(dirname "$0")"
APP="${1:?usage: assemble.sh rendered-app.mp4}"
OUT=../../website/assets
calc() { awk "BEGIN{printf \"%.3f\", $1}"; }
SPEED=1.15       # the animation plays this much faster than it was made
X=0.6            # crossfade length
INTRO=6          # seconds of the intro used
OUTRO=5
FILM=75          # length of the animation (demo.html TOTAL)
APP_END=68.6     # where the app part stops in the animation (the end card follows the outro)
CARD=68.8        # where the end card starts in the animation
END_LINE=l8; [ "${PLATFORMS:-soon}" = out ] && END_LINE=l8out   # the end card's voice line
APP_START=$(calc "$INTRO-$X")                              # where the app part starts
O2=$(calc "$APP_START+$APP_END/$SPEED-$X")                 # outro starts
O3=$(calc "$O2+$OUTRO-$X")                                 # end card starts
LEN=$(calc "$O3+($FILM-$CARD)/$SPEED-0.15")
at() { calc "$APP_START+$1/$SPEED"; }                     # animation time -> video time
# Voiceover cues, in seconds of the final video.
CUES=(i0:0.6 l1:$(at 0.6) l2:$(at 5.6) lw:$(at 11.5) l3:$(at 18.7) l4:$(at 28.5) l5:$(at 38.4) l6:$(at 47.2) lp:$(at 54.5) l7:$(at 59.4) $END_LINE:$(calc "$O3+0.4"))
# Whooshes: into the app, each scene of the animation, the outro and the end card.
WHOOSH=($(calc "$APP_START-0.3"))
for s in 5 11 18 28 38 47 54 59; do WHOOSH+=($(calc "$(at $s)-0.25")); done
WHOOSH+=($(calc "$O2-0.3") $(calc "$O3-0.3"))

V="fps=30,scale=1920:1080,format=yuv420p,settb=AVTB"
F="[1:v]trim=0:$INTRO,setpts=PTS-STARTPTS,$V[in];"
F+="[0:v]trim=0:$APP_END,setpts=(PTS-STARTPTS)/$SPEED,$V[a1];"
F+="[2:v]trim=0:$OUTRO,setpts=PTS-STARTPTS,$V[out];"
F+="[0:v]trim=$CARD:$FILM,setpts=(PTS-STARTPTS)/$SPEED,$V[a2];"
F+="[in][a1]xfade=transition=fade:duration=$X:offset=$APP_START[x1];[x1][out]xfade=transition=fade:duration=$X:offset=$O2[x2];"
F+="[x2][a2]xfade=transition=fade:duration=$X:offset=$O3[v];"
INPUTS=(-i "$APP" -i veo/intro.mp4 -i veo/outro.mp4 -i audio/music.mp3 -i audio/whoosh.mp3); MIX=""
for i in "${!CUES[@]}"; do
  name="${CUES[$i]%%:*}"; t="${CUES[$i]##*:}"; n=$((i + 5)); ms=$(awk "BEGIN{print int($t*1000)}")
  INPUTS+=(-i "audio/$name.mp3"); F+="[$n:a]adelay=$ms|$ms[v$i];"; MIX+="[v$i]"
done
F+="${MIX}amix=inputs=${#CUES[@]}:normalize=0,apad=whole_dur=$LEN[vo];[vo]asplit[vo1][vo2];"   # padded: the ducking stops when its sidechain ends
F+="[4:a]asplit=${#WHOOSH[@]}"; for i in "${!WHOOSH[@]}"; do F+="[w$i]"; done; F+=";"
WM=""; for i in "${!WHOOSH[@]}"; do ms=$(awk "BEGIN{print int(${WHOOSH[$i]}*1000)}"); F+="[w$i]adelay=$ms|$ms,volume=0.45[wd$i];"; WM+="[wd$i]"; done
F+="${WM}amix=inputs=${#WHOOSH[@]}:normalize=0[sfx];"
# The track is 124 beats a minute and ends at 71.0 s, shorter than the video. Two bars (REPEAT s)
# from its steady middle are played twice, joined on the beat at SPLICE, so it reaches the end;
# its own ending is lined up with the end of the video.
REPEAT=3.871; SPLICE=44.0; XF=0.06
MUSIC_END=$(calc "71.0+$REPEAT")
MSTART=$(calc "$MUSIC_END-$LEN"); MSTART=$(awk "BEGIN{print ($MSTART<0)?0:$MSTART}")
F+="[3:a]asplit[ma][mb];[ma]atrim=0:$(calc "$SPLICE+$XF"),asetpts=PTS-STARTPTS[m1];[mb]atrim=start=$(calc "$SPLICE-$REPEAT"),asetpts=PTS-STARTPTS[m2];"
F+="[m1][m2]acrossfade=d=$XF:c1=tri:c2=tri[mlong];"
F+="[mlong]atrim=$MSTART:$MUSIC_END,asetpts=PTS-STARTPTS,afade=t=in:d=0.6,afade=t=out:st=$(calc "$LEN-0.6"):d=0.6,volume=0.12[mus];"
F+="[mus][vo1]sidechaincompress=threshold=0.02:ratio=9:attack=12:release=350[duck];"
F+="[duck][sfx][vo2]amix=inputs=3:normalize=0,loudnorm=I=-15:TP=-1.5,atrim=0:$LEN[a]"
ffmpeg -y -loglevel error "${INPUTS[@]}" -filter_complex "$F" -map "[v]" -map "[a]" \
  -c:v libx264 -crf 22 -preset slow -pix_fmt yuv420p -movflags +faststart -c:a aac -b:a 160k "$OUT/demo.mp4"
ffmpeg -y -loglevel error -i "$OUT/demo.mp4" -c:v libvpx-vp9 -crf 36 -b:v 0 -row-mt 1 -c:a libopus -b:a 96k "$OUT/demo.webm"
ffmpeg -y -loglevel error -ss 4.5 -i "$OUT/demo.mp4" -frames:v 1 -q:v 3 "$OUT/demo-poster.jpg"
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
# The README's thumbnail: the poster with a play button and the length.
SECS=$(awk "BEGIN{printf \"%d\", $LEN+0.5}")
node thumb.cjs "$OUT/demo-poster.jpg" "$OUT/demo-thumb.jpg" "$SECS"   # needs Playwright, like render.cjs
echo "app starts at $APP_START s; scenes at:$(for s in 11 18 28 38 47 54 59; do printf ' %s' $(at $s); done); length $LEN s"
ls -la "$OUT"/demo*
