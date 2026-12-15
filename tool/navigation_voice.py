"""Print the complete recording sheet, or render a local pack with Piper + ffmpeg.

python tool/navigation_voice.py [path/to/ru_RU-dmitri-medium.onnx]
The corresponding .onnx.json must be next to the model. Tested on piper-tts 1.9.1.
"""
from pathlib import Path
import subprocess
import sys
import tempfile
import wave

ACTIONS = {
    'left': 'поверните налево', 'right': 'поверните направо',
    'slightLeft': 'держитесь левее', 'slightRight': 'держитесь правее',
    'straight': 'продолжайте движение прямо', 'uTurn': 'выполните разворот',
}
METERS = {50: 'пятьдесят', 100: 'сто', 200: 'двести', 300: 'триста', 500: 'пятьсот'}


def phrases():
    yield 'start', 'Начинаем движение.'
    yield 'changed', 'Маршрут изменён.'
    yield 'arrived', 'Вы прибыли.'
    for key, action in ACTIONS.items():
        yield key, action.capitalize() + '.'
        for distance, number in METERS.items():
            yield f'{key}_{distance}', f'Через {number} метров {action}.'


def render(model):
    from piper_tts import PiperVoice
    voice = PiperVoice.load(model)
    out = Path(__file__).resolve().parents[1] / 'assets/voice/ru'
    out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as folder:
        src = Path(folder) / 'speech.wav'
        for key, text in phrases():
            print(key, text, flush=True)
            with wave.open(str(src), 'wb') as audio:
                voice.synthesize_wav(text, audio)
            subprocess.run(['ffmpeg', '-loglevel', 'error', '-y', '-i', src,
                            '-af', 'silenceremove=start_periods=1:start_threshold=-50dB:start_silence=0.06,loudnorm=I=-17:TP=-2:LRA=7',
                            '-ar', '24000', '-b:a', '64k', out / f'{key}.mp3'], check=True)


if __name__ == '__main__':
    if len(sys.argv) == 1:
        for name, phrase in phrases():
            print(f'{name}.mp3\t{phrase}')
    else:
        render(sys.argv[1])
