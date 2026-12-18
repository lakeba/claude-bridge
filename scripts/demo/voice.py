#!/usr/bin/env python3
"""Makes voiceover lines for the demo video with ElevenLabs.
  scripts/demo/voice.py lp l8 l8out      writes audio/<name>.mp3 from the text in audio/lines.json
The API key is read from ~/.config/elevenlabs/key and never printed."""
import json, os, sys, urllib.request
here = os.path.dirname(os.path.abspath(__file__))
lines = dict(json.load(open(os.path.join(here, 'audio/lines.json'))))
key = open(os.path.expanduser('~/.config/elevenlabs/key')).read().strip()
VOICE = 'cjVigY5qzO86Huf0OWal'   # "Eric"
for name in sys.argv[1:]:
    body = {'text': lines[name], 'model_id': 'eleven_multilingual_v2',
            'voice_settings': {'stability': 0.45, 'similarity_boost': 0.8, 'style': 0.35, 'speed': 1.15}}
    req = urllib.request.Request(f'https://api.elevenlabs.io/v1/text-to-speech/{VOICE}?output_format=mp3_44100_128',
                                 data=json.dumps(body).encode(), headers={'xi-api-key': key, 'Content-Type': 'application/json'})
    try:
        audio = urllib.request.urlopen(req).read()
    except urllib.error.HTTPError as e:
        sys.exit(f'{name}: ElevenLabs answered {e.code}')
    open(os.path.join(here, f'audio/{name}.mp3'), 'wb').write(audio)
    print(f'wrote audio/{name}.mp3 ({len(audio)} bytes)')
