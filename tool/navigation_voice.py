"""Render ParkTrack's Russian offline cues with Supertonic 3 (see voice.md)."""
import argparse
import json
import subprocess
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
SHEET = ROOT / 'distribution/releases/2.1.0/cues.tsv'
# (primary style, secondary style, pitch ratio) from demos 01, 07 and 10.
VOICES = {'denis': (2, 2, 1.0), 'mark': (2, 5, .96), 'maxim': (1, 3, .93)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('model', type=Path, help='Supertonic 3 folder with onnx and voice_styles')
    parser.add_argument('--output', type=Path, default=ROOT / 'assets/voice/ru')
    parser.add_argument('--voice', choices=VOICES)
    parser.add_argument('--cue', help='Only render one cue, without extension')
    args = parser.parse_args()
    takes = json.loads(SHEET.with_name('takes.json').read_text(encoding='utf8'))
    import helper  # Official Supertonic Python helper on PYTHONPATH.
    tts = helper.load_text_to_speech(str(args.model / 'onnx'))
    args.output.mkdir(parents=True, exist_ok=True)
    for voice, (x, y, pitch) in VOICES.items():
        if args.voice and args.voice != voice:
            continue
        a, b = (helper.load_voice_style([str(args.model / f'voice_styles/M{i}.json')])
                for i in (x, y))
        style = helper.Style(.54*a.ttl + .46*b.ttl, .54*a.dp + .46*b.dp)
        filters = []
        if pitch != 1:
            filters.append(f'rubberband=pitch={pitch}:tempo=1:formant=shifted')
        filters.extend(['highpass=f=60', 'equalizer=f=1150:t=q:w=1.25:g=-1.6',
                        'loudnorm=I=-17:TP=-2:LRA=7'])
        for line in SHEET.read_text(encoding='utf8').splitlines():
            filename, text = line.split('\t')
            cue = Path(filename).stem
            if args.cue and args.cue != cue:
                continue
            dest = args.output / f'{voice}_{filename}'
            take = takes.get(dest.name, {})
            np.random.seed(take.get('seed', 421 + 10*(x-1) + y-1))
            text = take.get('text', text.replace('GPS', 'джи пи эс'))
            audio, duration = tts(text, 'ru', style, 10, 1.0)
            samples = audio.flatten()[:int(duration[0]*tts.sample_rate)]
            samples = samples / max(.001, np.abs(samples).max()) * .9
            subprocess.run(['ffmpeg', '-v', 'error', '-y', '-f', 's16le', '-ar',
                            str(tts.sample_rate), '-ac', '1', '-i', '-', '-af', ','.join(filters),
                            '-ar', '44100', '-ac', '1', '-b:a', '96k', dest],
                           input=(samples * 32767).astype('<i2').tobytes(), check=True)
            print(dest.name, flush=True)


if __name__ == '__main__':
    main()
