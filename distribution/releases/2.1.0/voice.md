# Голосовые подсказки 2.1.0

В `cues.tsv` 58 записей на голос. Имена файлов в `assets/voice/ru/` начинаются с `oleg_`, `denis_`, `mark_` или `maxim_`. Все четыре пакета поставляются с приложением. Подсказки включены по умолчанию, выбран Олег. Потеря и восстановление GPS не озвучиваются. Прослушивание воспроизводит `right_300` и не меняет выбор. Данные поездки не отправляются синтезатору.

| Имя | Номер пробы | Профиль Supertonic 3 | Коэффициент высоты |
| --- | --- | --- | --- |
| Денис | 01 | M2 | 1,00 |
| Марк | 07 | 54% M2 + 46% M5 | 0,96 |
| Максим | 10 | 54% M1 + 46% M3 | 0,93 |

Это имена синтетических голосов. Темп во всех случаях 1,0. Синтез локальный, без платного API. Источники: [Supertonic 3](https://huggingface.co/Supertone/supertonic-3), [лицензия OpenRAIL-M, п. 6 о результатах синтеза](https://huggingface.co/Supertone/supertonic-3/blob/main/LICENSE). С приложением распространяются только MP3, не веса.

## Повторная генерация Дениса, Марка и Максима

Тексты отдельных реплик для Олега записаны в `takes.json` под именами `oleg_*.mp3`. Готовые записи лежат в `assets/voice/ru/`.

1. Установите NumPy, ONNX Runtime (проверено с 1.32.0) и FFmpeg с фильтром rubberband. Положите [официальный helper.py](https://github.com/supertone-inc/supertonic/blob/main/py/helper.py) в каталог из `PYTHONPATH`.
2. В каталоге модели нужны `voice_styles/M{1,2,3,5}.json`, `onnx/tts.json`, `onnx/unicode_indexer.json` из Supertonic 3. Четыре файла ONNX берутся из [INT8-сборки](https://huggingface.co/csukuangfj2/sherpa-onnx-supertonic-3-tts-int8-2026-05-11) в `onnx/` с заменой `.int8.onnx` на `.onnx`.
3. Запустите `python tool/navigation_voice.py /path/to/model --output build/voices`. Для одной подсказки добавьте `--voice mark --cue right_300`. `takes.json` содержит индивидуальные настройки повторных дублей. Для прослушивания сравните результат с `cues.tsv`, особенно расстояния и направления. Перенесите проверенные MP3 в `assets/voice/ru/`.
4. `flutter test test/presentation/providers/voice_guidance_test.dart` проверяет соответствие комплектов сценарию, ротацию реплик и выбор в настройках.
