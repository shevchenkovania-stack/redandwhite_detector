# Памятка: «белая лампа детектится, но не считается»

Дата записи: 08.12.2026. Файл для возобновления работы после потери контекста.
Источник истины — код ветки `feat/per-lamp-linear` @ `bbf15fd` и замеры стенда.
История решений и всех прошлых замеров — в `docs/ЖУРНАЛ.md` (3555 строк, записи до
§67); эта памятка его не дублирует, только сводит в одном месте актуальное.

## 1. Статус одной строкой

Баг рамок (ROI) исправлен и запушен (`bbf15fd`); механизмы, при которых белая
вспышка теряется, описаны (L1/L2/L3, §6); вердикт ждёт 2–3 строки LAMPDBG
(по одной на белую и на красную вспышку) из одного прогона. До цифр код не
трогается.

## 2. Проблема и режим стенда

Симптом: белая вспышка видна на стенде (в логе есть подъём), но счётчик
`hits W` не растёт.

Режим стенда (ПРЕДПОЛОЖЕНИЕ, подтверждается первой строкой LAMPDBG):
`mode=hsv` — дефолты `hsvReference=true`, `hsvSignatureNaming=true`,
`perLampLinear=false`, `v6ProfileDecision=false` (lamp_config.dart:48, 60, 66, 88).
В логе строка `LAMPDBG hsv …`, в хвосте `sign=… имя=Б|К|-*`.

Критерий подтверждения: строка начинается с `LAMPDBG hsv` и в ней НЕТ
`linear=`. Если `linear=` появился — режим другой, анализ переделать по §9.

## 3. Стенд и устройства

- Flutter 3.41.4 / Dart 3.11.1, SDK `C:\WORK\FLUTTER\flutter` (stable).
- Телефоны: Mi A2 Lite — sensorTurns=1, deviceTurns=1 → эффективный поворот 0;
  Pixel 8 Pro — то же, extra=0 (live-верификация маппинга).
- Flutter 3.41.4: `Display.rotation`/`Rotation` удалены из `dart:ui`,
  `SystemUiOrientation` из публичного API — ориентация берётся из
  `DeviceOrientation` (flutter/services.dart).
- Плагин `camera` использует нативный `DeviceOrientationManager` — это не
  конфликтует с замком ориентации.

## 4. Баг рамок (ROI) и его фикс — коммит `bbf15fd`

Причина: ROI хранятся в координатах превью, а соответствие превью<->кадра
считалось один раз при старте по одной лишь sensorOrientation. Телефон положили
боком — картинка на экране повёрнулась, а рамки остались на прежнем месте
экрана и перестали покрывать лампы (на стенде 08.12 это стоило суток: одна
лампа светила в чужой ROI).

Фикс (шаг 1, закоммичен и запушен):

- `lib/main.dart` (строки 9, 16, 23) — жёсткий `landscapeLeft` на всю сессию;
- `lib/src/camera/camera_frame_source.dart` — маппинг считается на каждое
  чтение (:74); `_deviceTurns = 1` — константа, а не живое чтение (:84–88, :94);
- `lib/src/models/roi.dart` — `previewToFrameTurns(sensorTurns, deviceTurns,
  extra)` (:368), `toFrameRoi` (:412);
- `MemorySettingsStore`: `readRoiSyncSize`/`writeRoiSyncSize` —
  `lib/src/session/settings_store.dart:46-48` (зеркало в
  `sim_app/lib/opencv_runner.dart:215,231`).

Проверки: `flutter analyze --no-pub` — 0 замечаний; `flutter test` — 136/136.

Последствия:

1. Старые рамки в SharedPreferences — в старой системе координат: их надо
   перерисовать, и калибровку переснять (§8).
2. Шаг 2 (репроекция ROI при повороте) ОТЛОЖЕН до явного разрешения.

## 5. Как устроен режим выученного правила (путь: кадр → счётчик)

Номера строк — ветка `feat/per-lamp-linear` @ `bbf15fd` (сборка 08.12.2026).

1. `lib/src/session/detection_session.dart:1080` —
   `machine.onEvaluation(detector.evaluate(row.toLampFrame()))`
   (`toLampFrame` — `lib/src/diagnostics/feature_csv_recorder.dart:346`).
2. `lib/src/detection/lamp_detector.dart:903-1062` — `_evaluateHsv`:
   `reading = _hsv.step(frame)` (hsv_reference.dart:632); если правило
   выучено — ходит `_stepSignature` (hsv_reference.dart:857-929).
3. Внутри `_stepSignature`:
   - четыре ряда: `[white.coolFrac, white.warmFrac, red.coolFrac,
     red.warmFrac]`;
   - `peak = max(4 ряда)` — ОДИН общий канал: вспышка ищется без догадки о
     том, какой канал «свой» (на этом стенде свой канал ни у одной лампы
     нет);
   - окно `_all`: 20 кадров, «пол» — 20-й перцентиль;
   - `rise` — подъём peak над полом; порог `onW`/`onR` в логе =
     `_level(_all)` (hsv_reference.dart:938-952): `referenceNoiseSigmas(6)×σ`,
     но не ниже `hsvMinRise(0.06)` и не выше `min(hsvMaxLevel(0.40), 0.5×span)`;
   - `hot = ready && rise > level`;
     `cold = ready && peak ≤ floor + offRatio(0.6)×level`;
   - имя: пока `hot && !_nameFrozen` —
     `sign.nameOf([rises четырёх рядов])` (hsv_reference.dart:891-898);
     при `cold` — имя сбрасывается, замороженность снимается (:899-902);
   - результат: `whiteAboveOn = hot && name == white`,
     `redAboveOn = hot && name == red` (:919-920) — ИМЯ решает, какая лампа
     загорелась;
   - `_clipped` (hsv_reference.dart:956-959) пишет пересвет в лог, но на
     решение в этом режиме не влияет.
4. `nameOf` (hsv_reference.dart:220-223):
   `feature.of(rises) >= threshold == highIsWhite ? white : red`.
   Правило выучивается на калибровке (`probe`, :247-279): лучший из 16
   кандидатов (`HsvFeature.candidates`, :165-171: 4 ряда + 12 упорядоченных
   разностей) по `separation = |w−r|/spread`, где
   `spread = (σw+σr)/2 + noiseFloor(0.002)`; `threshold = (w+r)/2`;
   `highIsWhite = (w>r)`; `learn` (:231-241) требует
   `separation ≥ hsvSignatureMinSigmas(2.0)`.
   `sign.describe` (:299-303): `признак>=порог высокий=Б|К sep=Nσ Б=… К=…` —
   в логе как `sign=…`.
5. Остаток `_evaluateHsv` (lamp_detector.dart:903-1062):
   - профили v6 выключены (`v6ProfileDecision=false`); если включены — дают
     право только ОТКАЗАТЬ в rising edge;
   - неоднозначность (оба кандидата) — выбирается победитель; в линейном
     режиме выигрывает «ещё не горящая» лампа;
   - автоматы состояний по каждой лампе: `onConfirmFrames=2`,
     `offConfirmFrames=3`, `offConfirmMs=400`, `floorAmplitude=hsvMinRise`;
   - одна корзина `_oneBasket` (lamp_detector.dart:540-568): одна вспышка —
     одно событие;
   - `_hsv.hold`: горящему каналу «пол» не двигается.
6. `lib/src/detection/hit_state_machine.dart:65-98` — `onEvaluation`:
   `evaluation.whiteOn` → `_emit` (:113-123) → `HitEvent`; `_whiteLit` и
   `_redLit` ведутся раздельно.
7. `lib/src/session/detection_session.dart:1733-1754` — `_handleEvents`:
   `_whiteHits++` (:1751), `_redHits++` (:1753).
8. Строка LAMPDBG печатается `_dumpNumbers`
   (lib/src/app/home_page.dart:388-503, ~5 раз/с, комментарий :378):
   `hsv` — :418-446, `live` — :450-481, `etalon` — :484 и далее. После
   «Стопа» — одна строка `LAMPDBG live — камера остановлена, числа ниже не
   свежие` (:399).

Формат hsv-строки (home_page.dart:418-445):

```text
LAMPDBG hsv <modeTag>
W cf=… wr=… | R cf=… wr=…
| aW=… aR=… onW=… onR=…
| lit W=… R=… amb=… both=… hold=…
| prof cw=… cr=… sw=… sr=… rej=x/y unk=…
| p90 w=… r=… dark W=…ms R=…ms exp=lock|auto
| hits W=… R=… <debugTag>
```

В режиме выученного правила `aW` и `aR` — ОДНО число (подъём общего канала),
не по каналам. `amb=` — неоднозначные кадры, `both=` — двойные корзины
(detection_session.dart:483-499), `hold=true` — «горят обе» дольше
`offConfirmMs`, счётчики заморожены (то же слово на экране в `_StatusRow`),
`rej=`/`unk=` — отказы и недоказанные кадры v6 (в hsv-режиме без профилей —
прочерк/ноль).

`debugTag` (hsv_reference.dart:599-619):

```text
hsv samples W=…/… R=…/… floor W=…/… R=…/… sigma W=…/… span W=… R=…
clip=… reset=… left=… sign=… имя=Б|К|-* aggFloor=… agg=…
```

В линейном режиме вместо `sign=…` печатается `linear=…`, и в хвосте
`lin …/… окно=… кадров по … мс`.

## 6. Точки потери белой вспышки (L1 / L2 / L3)

**L1 — имя** (hsv_reference.dart:891-902, 919-920).

- Механизм: вспышка найдена общим каналом, но имя даёт выученная граница
  `nameOf` по вектору из 4 подъёмов рядов. Если вектор отличается от
  выученного (дрейф рамок, смена экспозиции), имя не совпадает: белая
  вспышка получает имя «К» — или наследует ЗАЛИПШЕЕ «К*» от предыдущей
  красной вспышки (имя сбрасывается только при `cold`). Тогда
  `whiteAboveOn` никогда не становится true: вспышка либо уходит в красную
  (когда `hot`), либо не считается вовсе.
- Признаки в логе: в момент белой вспышки `aW ≥ onW`, `lit R=true`
  (или `lit W=true` без нового события), `hits W` не растёт,
  `имя=К`/`имя=К*` не соответствует горящей лампе.

**L2 — порог** (hsv_reference.dart:884, 938-952).

- Механизм: `onW = 6σ` окна `_all` (окно максимума четырёх рядов) с потолком
  `min(0.40, 0.5×span)` и полом `0.06`. Сильная вспышка (на этом стенде —
  красная) и пересвет раздувают σ и span окна → порог растёт → амплитуда
  белой вспышки его не достигает: `aW < onW`, `hot=false`, вспышка даже
  кандидатом не становится. Белая вспышка на этом стенде слабая: свой ряд
  0.003, чужой 0.036 (замер 08.12.2026, коммит `ae94376`) — ЧИСЛЕННО НИЖЕ
  пола 0.06.
- Признаки в логе: в момент белой вспышки `aW < onW`, `onW` заметно выше
  тишего, `span W=…`/`sigma W=…` раздуты, `agg=` мал.

**L3 — warmup** (hsv_reference.dart:877-880; `left=…` в debugTag).

- Механизм: пока окно не заполнено, чтение — `warmup`. Актуально только
  первые секунды после «Пуска»/после шага калибровки. Причиной сбоя на
  длинном прогоне быть не может.
- Признак в логе: `left > 0`.

**Связь с багом рамок — правдоподобный, но НЕ доказанный корень.**

- Счётчик напрямую на рамки не смотрит: рамки входят в алгоритм через входы
  `nameOf` (4 ряда) и `onW` (span/σ).
- Баг рамок (`bbf15fd`) ломает эти входы, когда геометрия ламп относительно
  рамок между калибровкой и прогоном дёрнулась: паттерн рядов меняется →
  имя перекрашивается (L1) либо порог раздувается (L2).
- Сигнатура выучена с теми же рамками, что и прогон: при одной геометрии
  перекрашивание светом невозможно; сбой — именно в дрейфе рамок после
  калибровки (в коде баг исправлен, но СТАРЫЕ РАМКИ в настройках до сих пор в
  старых координатах — см. §4) или в пороге (L2 — от рамок не зависит).

## 7. Что нужно для вердикта: один прогон через LAMPDBG

- Команда: `adb logcat -s LAMPDBG` (тег `LAMPDBG`, строка ~5 Гц).
- Взять хотя бы по одной строке в момент БЕЛОЙ и в момент КРАСНОЙ вспышки
  (обе `mode=hsv`).
- Числа для чтения: `aW`, `aR` (подъём общего канала — по одному числу),
  `onW`, `onR` (порог этого же прогона), `lit W=… R=…`, `dark W=…ms
  R=…ms`, `sigma W=…`, `span W=…`, `p90 w=… r=…`, `cf`/`wr` обеих рамок,
  `hits W=… R=…`, `exp=auto|lock`, `sign=…` (признак, порог, sep,
  Б=… К=…), `имя=…` (звёздочка — имя заморожено после подтверждения
  трекером).
- Решение:
  1. `aW ≥ onW` и имя не соответствует горящей лампе (или залипшее
     `имя=К*`) → **L1 (имя)**.
  2. `aW < onW` при раздутых `span`/`sigma` → **L2 (порог)**.
  3. `left > 0` → **L3** (только первые секунды; на длинном прогоне не наша).
  4. Ни в что не укладывается → заподозрить рамки: посмотреть CSV (колонки
     `white_cool_frac, white_warm_frac, red_cool_frac, red_warm_frac`,
     шапка — feature_csv_recorder.dart:116-146, колонки `linear_*` — :137) —
     действительно ли ряды сидят в рамках.

## 8. Предлагаемое решение (БЕЗ изменения кода)

1. Перерисовать обе рамки — старые (нарисованные до `bbf15fd`) в старой
   системе координат и невалидны.
2. Переснять калибровку: `1 ФОН` (лампы обе выключены) → `2 БЕЛАЯ`
   (горит только белая) → `3 КРАСНАЯ` (горит только красная).
3. Прогон:
   - белая считается → корень был в рамках; работа завершена (шаг 2 по
     репроекции рамок — только если потребуется);
   - белая не считается → цифры LAMPDBG укажут механизм:
     - **L2 (порог)**: обсуждать `hsvMinRise` (0.06, lamp_config.dart:54),
       `referenceNoiseSigmas` (6, :36), `hsvMaxLevel` (0.40, :55); проверить
       `exp=` — если `auto`, автоэкспозиция пересчитывает сцену (зафиксировать
       экспозицию; в логе будет `exp=lock`);
     - **L1 (имя)**: переснять калибровку — граница переучится на новой
       геометрии. Если свет стенда неразделим (`sep < 2σ`), правило не
       выучится — тогда фолбэк: режим без правила (прежний путь с вето
       `hsvGate=3.0`, lamp_config.dart:56).

## 9. Если на стенде окажется `perLampLinear=true` (НЕ дефолт)

Дефолт: `perLampLinear=false` (lamp_config.dart:66); режим стенда
предположительно `hsv` — подтверждается первой строкой LAMPDBG.

Если линейный режим всё-таки включён, точки потери другие:

- Пересвет: `clean = !whiteClip && !redClip` (hsv_reference.dart:806) —
  пересвеченный кадр лишается права ОТКРЫТЬ событие
  (`whiteAboveOn/redAboveOn = ready && clean && …`, :820-821), но не гасит
  уже горящее.
- 2×2-расклад (`lib/src/detection/linear_spill.dart:39-138`) перекладывает
  свет одной лампы на канал другой: на этом стенде матрица ПЕРЕКРЁСТНАЯ —
  белая видна в красной рамке, красная — в белой (`ae94376`: 0.003 в своей
  рамке, 0.036 в чужой).
- Числа: `linear=…` в debugTag (`describe`, :137-138;
  `det = tww·trr − twr·trw`, :57, :78; `crossed = tww·trr ≤ twr·trw`, :103;
  годность — по `|det|` относительно произведения длин столбцов, :93;
  проверка по знаку убрана в `ae94376`), в логе `mode=hsv+linear`.
- Порог линейного режима `_linearLevel` (hsv_reference.dart:836-844):
  `max(hitFraction, 6σ)`, сверху `linearMaxLevel`.

## 10. Ключевые файлы и строки (ветка `feat/per-lamp-linear` @ `bbf15fd`)

| файл | что |
|---|---|
| `lib/src/detection/hsv_reference.dart` | `HsvFeature.candidates` (165-171); `HsvSignature` (192-304: `nameOf` 220, `learn` 231, `probe` 247, `describe` 299); `HsvReference` (354+); `_nameFrozen` (387, 442, 488); `debugTag` (599-619); `step` (632); `_stepLinear` (755-830, `clean` 806, 820-821); `_stepSignature` (857-929); `_level` (938-952); `_clipped` (956-959) |
| `lib/src/detection/lamp_detector.dart` | `LampEvaluation` (18); `_oneBasket` (540-568); `_evaluateHsv` (903-1062) |
| `lib/src/detection/hit_state_machine.dart` | `HitStateMachine` (22); `onEvaluation` (65-98); `_emit` (113-123) |
| `lib/src/detection/linear_spill.dart` | `LinearSpillModel` (33+); `det` (57, 78); годность (93); `crossed` (103); расклад (129-130); `describe` (137-138) |
| `lib/src/session/detection_session.dart` | поток кадра (1080); `_handleEvents` (1733-1754; `_whiteHits++` 1751, `_redHits++` 1753); `_modeShort` (891-897); `liveDebugTag` (500); счётчики для LAMPDBG (483-499) |
| `lib/src/app/home_page.dart` | `_dumpNumbers` (388-503; hsv 418-446, live 450-481, etalon 484+; «камера остановлена» 399); панель 200px, увеличенные кнопки калибровки |
| `lib/src/models/lamp_config.dart` | дефолты: `offRatio` 0.6 (17), `onConfirmFrames` 2 (18), `offConfirmFrames` 3 (19), `offConfirmMs` 400 (20), `liveReference` false (33), `referenceNoiseSigmas` 6 (36), `hsvReference` true (48), `hsvMinRise` 0.06 (54), `hsvMaxLevel` 0.40 (55), `hsvGate` 3.0 (56), `hsvClip*` 0.97/0.90/0.20 (57-59), `hsvSignatureNaming` true (60), `hsvSignatureMinSigmas` 2.0 (61), `perLampLinear` false (66), `v6ProfileDecision` false (88); `LampCountMode` (904-932) |
| `lib/src/models/roi.dart` | `previewToFrameTurns` (368); `toFrameRoi` (412) |
| `lib/src/camera/camera_frame_source.dart` | живое соответствие (74); `_deviceTurns = 1` (94) |
| `lib/main.dart` | жёсткий `landscapeLeft` (9, 16, 23) |
| `lib/src/session/settings_store.dart` | `readRoiSyncSize`/`writeRoiSyncSize` (46-48) |
| `lib/src/diagnostics/feature_csv_recorder.dart` | шапка CSV (116-146; hsv-доли 130, `linear_*` 137); `toLampFrame` (346) |
| `lib/src/diagnostics/run_mailer.dart` | письмо прогона (25-49): `--dart-define LAMP_MAIL_HOST/PORT/USER/PASS/FROM/TO` |
| `lib/src/detection/response_model.dart` | `looksLikeLamps` (138) — только etalon-режим, в hsv не используется |

## 11. Команды

- SDK: `C:\WORK\FLUTTER\flutter` (Flutter 3.41.4 / Dart 3.11.1).
- Проверки: `flutter analyze --no-pub` (0 замечаний), `flutter test` (152 проходят,
  1 пропуск).
- Разбор настоящих записей (шаги 1-3, §5 карты ветки): `*.csv` прогона,
  `baseline.json` и `config.json` в папку, затем `$env:LAMP_REPLAY_DIR = <папка>` и
  `flutter test test/recording_replay_test.dart`. Файлы с телефона:
  `adb exec-out run-as dev.lampdetection.lamp_detection_example cat databases/<csv>`
  (записи лежат в каталоге базы, не во внешнем хранилище), калибровка —
  `flutter.lamp_detection.baseline` из `shared_prefs/FlutterSharedPreferences.xml`.
- Сборка и установка: `cd example && flutter build apk --debug`, затем
  `adb install -r -d build\app\outputs\flutter-apk\app-debug.apk`.
  `-r -d` сохраняет SharedPreferences (рамки, калибровку, id сессии);
  `flutter install` ставит с удалением — всё стирается, рамки надо
  заново навести.
- Лог: `adb logcat -s LAMPDBG`.
- Запуск с телефона: `flutter run -d <android-id>`.
- Письмо прогона (опционально): `--dart-define
  LAMP_MAIL_HOST=smtp.yandex.ru` и т.д. (run_mailer.dart:25-49).

## 12. Ветки, коммиты, стиль

- Текущая: `feat/algorithm-next` — три правки алгоритма, каждая своим шагом
  (`docs/АЛГОРИТМ_СЛЕДУЮЩИЙ.md`): шаг 1 `e8d8f71` (порог каждой лампы из её силы и
  шума), шаг 2 `258f102` (горение обязано погаснуть, имя одно), шаг 3 `42da87f` +
  `a3693a9` (лампе некуда расти — счёт не идёт), проверка по записям `0b43435`,
  экран `4da0f81` (ровный отступ «ПУСК»-шаги, из меню сняты лишние режимы и
  сброс калибровки), замеры на телефоне `39ac255` + `51d980b` (граница группы
  `_runGap = 16`), меню снято совсем и «1 ФОН» стал сбросом `2dd641a`.
  Отпочкована от стейбла
  `fix/both-lit-freeze` @ `2782f81` (тег `v8-stand-stable-2026-12-09`).
  Запушена в origin 10.12.2026 по слову заказчика («сохрани запуш эту версию»).
- Измерено по записям 09.12.2026 (разбор, §5 карты): порог красной 0,011 вместо
  0,060 — шаг 1 работает; шаг 3 на реальной калибровке молчит (шаг «3 КРАСНАЯ» на
  233 из 255, ниже потолка 247); черед у одной вспышки остаётся (провалы до 711 мс,
  паузы от 83 мс — делить по времени нечем).
- Прежние: `feat/per-lamp-linear` @ `bbf15fd` (08.12.2026), в origin.
- Новее стабильной точки:
  - `a35c4f2` — файл цифр: линейный расклад стал видимым (CSV-колонки
    `linear_on, linear_ww, linear_rw, linear_wr, linear_rr, linear_det`);
  - `ae94376` — линейный расклад: перекрёстная матрица годна, отказ по знаку
    убран (замер: белая 0.003 в своей рамке, 0.036 в чужой);
  - `a597e9e` — линейный расклад кадра: свой ряд и свой пол на лампу.
- Стабильная: `feat/hsv-lamp-model` @ `c717383`; точка
  `hsv-calib-stable-2026-11-26` = `5657e61` (в origin).
- Стиль коммитов: тема (короткая русская фраза) + подробное тело с замерами и
  причинами (пример — `bbf15fd`).
- Рабочее дерево: untracked `.qoder/` — не наш, в коммиты не брать.

## 13. Открытые вопросы и допущения

- ДОПУЩЕНИЕ (проверить первой строкой LAMPDBG): режим стенда `mode=hsv`
  (`perLampLinear=false`) — строка `LAMPDBG hsv …` без `linear=`.
- ДОПУЩЕНИЕ: калибровка снята с теми же рамками, что и прогон. Тогда перекрас
  имени светом невозможен; сбой — либо в дрейфе рамок после калибровки
  (`bbf15fd`: код исправлен, рамки к перерисовке), либо в пороге (L2).
- НЕ ДОКАЗАНО: что баг рамок — корень. Он самый правдоподобный, но счётчик
  на рамки напрямую не смотрит.
- Свет стенда: на офисном стенде красная лампа даёт больший подъём
  обесцвеченных пикселей, чем белая (комментарий lamp_config.dart:390-406),
  матрица перекрёстная; белая вспышка слабая (0.003/0.036) — риск L2 реален
  даже при идеальных рамках.

## 14. Следующие шаги

1. Получить строки LAMPDBG (белая + красная вспышка, `mode=hsv`) — алгоритм
   §7.
2. Решить L1/L2/L3. Если подтверждены рамки — перерисовать их и переснять
   калибровку (без кода, §8).
3. Если порог — обсуждать параметры (`hsvMinRise`/`referenceNoiseSigmas`/
   `hsvMaxLevel`) или фиксацию экспозиции (`exp=`).
4. Если окажется `perLampLinear=true` — переанализировать по §9.
5. Код (шаг 2: репроекция ROI при повороте) — только после явного
   разрешения.

## 15. Что не трогать

- Шаг 2 (репроекция ROI) — отложен.
- Код детекции — до цифр LAMPDBG.
- `docs/ЖУРНАЛ.md` — живой журнал проекта (решения, замеры, слова заказчика);
  новые записи туда вешать по мере событий, эту памятку — обновлять при
  смене статуса.
