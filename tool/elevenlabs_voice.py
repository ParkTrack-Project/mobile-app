"""Offline recording sheet by default. --demo / --full spend ElevenLabs credits."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
from urllib.request import Request, urlopen

from navigation_voice import phrases

ROOT = Path(__file__).resolve().parents[1]
VOICES = json.loads((ROOT / 'distribution/releases/2.1.0/voices.json').read_text())
EVENTS = ('start', 'changed', 'arrived')


def lines(voice):
    for event in EVENTS:
        assert len(voice[event]) == 3
        for i, text in enumerate(voice[event]):
            yield f'{event}_{i}', text
    for cue, text in phrases():
        if cue not in EVENTS:
            yield cue, text.replace(' метров ', ' метров, ')


def render(voice, cue, text, folder):
    data = json.dumps({'text': text, 'model_id': 'eleven_multilingual_v2',
                       'language_code': 'ru', 'voice_settings': {
                           'speed': 0.85, 'stability': 0.50, 'similarity_boost': 0.75,
                       }}).encode()
    # Reuse finished takes after a partial generation or a network error.
    cache = folder / 'takes' / hashlib.sha256(voice['id'].encode() + data).hexdigest()
    cache.parent.mkdir(parents=True, exist_ok=True)
    if not cache.exists():
        request = Request('https://api.elevenlabs.io/v1/text-to-speech/' + voice['id'],
                          data=data, headers={'Content-Type': 'application/json',
                          'xi-api-key': os.environ['ELEVENLABS_API_KEY']})
        with urlopen(request, timeout=90) as response:
            raw = response.read()
        subprocess.run(['ffmpeg', '-v', 'error', '-xerror', '-i', '-', '-f', 'null', '-'],
                       input=raw, check=True)
        cache.write_bytes(raw)
    subprocess.run(['ffmpeg', '-v', 'error', '-y', '-i', cache, '-af',
                    'loudnorm=I=-17:TP=-2:LRA=7', '-ar', '44100', '-ac', '1', '-b:a',
                    '96k', folder / f'{cue}.mp3'], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--demo', action='store_true', help='One sample per voice (paid)')
    mode.add_argument('--full', action='store_true', help='45 clips per voice (paid)')
    parser.add_argument('--voice', choices=VOICES)
    args = parser.parse_args()
    if (args.full or args.demo) and not os.getenv('ELEVENLABS_API_KEY'):
        parser.error('Set ELEVENLABS_API_KEY locally before rendering.')
    for slug, voice in VOICES.items():
        if args.voice and slug != args.voice:
            continue
        clips = dict(lines(voice))
        if args.demo:
            clips = {'demo': ' '.join(clips[k] for k in ('start_0', 'right_200', 'changed_0', 'arrived_0'))}
        for key, text in clips.items():
            cue = f'{slug}_{key}'
            print(f'{cue}.mp3\t{text}', flush=True)
            if args.demo or args.full:
                render(voice, cue, text, ROOT / 'build/voices')


if __name__ == '__main__':
    main()
