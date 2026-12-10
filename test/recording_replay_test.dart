import 'dart:convert';
import 'dart:io' as io;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:lamp_detection/lamp_detection.dart';
// Публичного export'а нет: сила ламп — внутренность HSV-отсчёта, наружу она
// идёт только через порог детектора.
import 'package:lamp_detection/src/detection/hsv_reference.dart';

/// §5 карты ветки «алгоритм следующий»: спор о пороге решают записи, а не слова.
///
/// Прогон пропускается, пока не сказано, где лежать файлы стенда:
///
/// ```powershell
/// $env:LAMP_REPLAY_DIR = "$env:TEMP\linchk\rec"
/// flutter test test/recording_replay_test.dart
/// ```
///
/// В папке лежат `*.csv` прогона (их пишет приложение в каталог базы:
/// `adb exec-out run-as dev.lampdetection.lamp_detection_example cat
/// databases/<имя>.csv`), `baseline.json` — калибровка той же сессии
/// (`flutter.lamp_detection.baseline` из SharedPreferences) и необязательный
/// `config.json` — конфиг прогона. Сами файлы в git не хранятся: это измерения
/// со стенда, а не исходники, и на другой машине они свои.
///
/// Что именно печатается и ради чего:
///
/// * `blindLampReason` по реальной калибровке — шаг 3 обязан сказать «некуда
///   расти» на залитом стенде, и это проверяется ещё до выезда на него;
/// * `whiteOnLevel` / `redOnLevel` по ходу записи — шаг 1 обещал, что пороги
///   двух ламп разойдутся (на телефоне то же число видно в `LAMPDBG`);
/// * счёт событий нынешним кодом — что стало с «ударами 3/3» от щелчка люстры;
/// * разбор `RunAnalyzer` — длительности провалов и пауз, то есть число для
///   `offConfirmMs`, а не догадка о нём.
///
/// Тест ничего не утверждает о числе ударов: у записей пока нет разметки
/// «сколько вспышек было на самом деле», а без неё разница в счётчике — только
/// наблюдение. Утверждается лишь то, что разбор честный: кадры прочитаны,
/// а детектор их решил, пороги измерены, а не выдуманы.

/// Каталог с записями; null — значит прогон не запрошен.
final String? _dir = io.Platform.environment['LAMP_REPLAY_DIR'];

Map<String, Object?>? _readJsonObject(String name) {
  final io.File f = io.File('${_dir!}${io.Platform.pathSeparator}$name');
  if (!f.existsSync()) {
    return null;
  }
  final Object? decoded = jsonDecode(f.readAsStringSync());
  return decoded is Map<String, Object?> ? decoded : null;
}

void main() {
  group('Разбор настоящих записей со стенда', () {
    test('нынешним кодом: порог, отказ, счёт событий', () {
      final String? dir = _dir;
      expect(dir, isNotNull, reason: 'LAMP_REPLAY_DIR не задан — пропуск');
      final List<io.File> csvs =
          io.Directory(dir!)
              .listSync()
              .whereType<io.File>()
              .where((io.File f) => f.path.endsWith('.csv'))
              .toList()
            ..sort((io.File a, io.File b) => a.path.compareTo(b.path));
      expect(csvs, isNotEmpty, reason: 'в $dir нет ни одного CSV прогона');

      // Конфиг берётся из прогона, а не из дефолтов: иначе разбирается не тот
      // способ, которым считалась запись.
      final LampConfig config = LampConfig.fromJson(
        _readJsonObject('config.json') ?? const <String, Object?>{},
      );
      final LampBaseline? baseline = _readJsonObject('baseline.json') == null
          ? null
          : LampBaseline.fromJson(_readJsonObject('baseline.json')!);

      // Шаг 3 проверяется по самой калибровке — этот ответ не зависит от записей
      // и нужен до выезда на стенд.
      if (baseline != null) {
        final LampDetector gate = LampDetector(config)..setBaseline(baseline);
        debugPrint(
          'КАЛИБРОВКА от ${DateTime.fromMillisecondsSinceEpoch(baseline.capturedAtMs)}',
        );
        debugPrint('  отказ шага 3: ${gate.blindLampReason ?? 'нет'}');
        debugPrint(
          '  сила ламп: ${HsvResponses.of(baseline)?.describe ?? 'не измерена'}',
        );
        // Два числа шага 3 по каждой лампе: яркость рамки на её же шаге и
        // подъём своего цвета. По ним видно, почему отказ есть или почему его
        // нет, — без этого строка «отказа нет» ничего не объясняет.
        debugPrint(
          '  потолок/свой цвет: белая ${baseline.whiteOn.white.p90Luma.round()}'
          ' из 255, ряд ${_rise(baseline.whiteOn.white.coolFrac, baseline.background.white.coolFrac)}; '
          'красная ${baseline.redOn.red.p90Luma.round()}'
          ' из 255, ряд ${_rise(baseline.redOn.red.warmFrac, baseline.background.red.warmFrac)}',
        );
      } else {
        debugPrint(
          'калибровки рядом нет — шаг 3 и шаг 1 по калибровке не проверены',
        );
      }

      for (final io.File file in csvs) {
        final List<FeatureCsvRow> rows = FeatureCsv.decode(
          file.readAsStringSync(),
        );
        expect(rows.length, greaterThan(1), reason: file.path);

        final LampDetector d = LampDetector(config);
        if (baseline != null) {
          d.setBaseline(baseline);
        }
        final HitStateMachine machine = HitStateMachine(sessionId: 'replay');
        int white = 0;
        int red = 0;
        // Порог пишется только с тех кадров, где HSV-окно уже набрано: до этого
        // reading отдаёт нули, и «минимум по всем кадрам» был бы нулём, а не
        // порогом лампы.
        final List<double> wLevels = <double>[];
        final List<double> rLevels = <double>[];
        // Сколько событий набрал ЖИВОЙ прогон: колонки on_* в CSV — решение
        // того кода, который снимал запись. На них же видно, каким порогом
        // живая программа тогда решилась.
        int liveWhite = 0;
        int liveRed = 0;
        final List<int> liveWhiteAt = <int>[];
        final List<int> liveRedAt = <int>[];
        final List<double> liveW = <double>[];
        final List<double> liveR = <double>[];
        bool pw = false;
        bool pr = false;
        // Моменты событий по КАДРУ записи, а не по часам разбора: они нужны,
        // чтобы увидеть, сколько ударов дала ОДНА вспышка.
        final List<int> whiteAt = <int>[];
        final List<int> redAt = <int>[];
        for (final FeatureCsvRow row in rows) {
          final LampEvaluation e = d.evaluate(row.toLampFrame());
          for (final HitEvent event in machine.onEvaluation(e)) {
            if (event.color == HitColor.white) {
              white++;
              whiteAt.add(row.timestampMs);
            } else {
              red++;
              redAt.add(row.timestampMs);
            }
          }
          final double? wl = d.whiteOnLevel;
          final double? rl = d.redOnLevel;
          if (wl != null && wl > 0) {
            wLevels.add(wl);
          }
          if (rl != null && rl > 0) {
            rLevels.add(rl);
          }
          if (row.whiteOn && !pw) {
            liveWhite++;
            liveWhiteAt.add(row.timestampMs);
          }
          if (row.redOn && !pr) {
            liveRed++;
            liveRedAt.add(row.timestampMs);
          }
          pw = row.whiteOn;
          pr = row.redOn;
          if (row.whiteLevel > 0) {
            liveW.add(row.whiteLevel);
          }
          if (row.redLevel > 0) {
            liveR.add(row.redLevel);
          }
        }

        final int start = rows.first.timestampMs;
        final int end = rows.last.timestampMs;
        // Калибровка переживает прогон: приложение берёт сохранённую, пока её
        // возраст не больше [LampConfig.baselineMaxAgeMinutes]. Значит «та же ли
        // она» решается возрастом на старте записи, а не совпадением минут.
        final int? ageMin = baseline == null
            ? null
            : (start - baseline.capturedAtMs) ~/ 60000;
        final bool sameRun =
            baseline == null ||
            (ageMin! >= 0 && ageMin <= config.baselineMaxAgeMinutes);
        debugPrint('');
        debugPrint('ЗАПИСЬ ${file.uri.pathSegments.last}');
        debugPrint(
          '  кадров ${rows.length} за ${(end - start) / 1000}s, '
          'медианный кадр ${_medianDelta(rows)} мс',
        );
        debugPrint(
          '  порог шага 1: белая ${_describeLevels(wLevels)}, '
          'красная ${_describeLevels(rLevels)} '
          '(живьём: белая ${_describeLevels(liveW)}, красная ${_describeLevels(liveR)})',
        );
        debugPrint(
          '  событий: живьём белая $liveWhite · красная $liveRed, '
          ' нынешним кодом белая $white · красная $red',
        );
        debugPrint(
          '  подряд ближе секунды (одна вспышка считается дважды): '
          'живьём белая ${_tight(liveWhiteAt)}, красная ${_tight(liveRedAt)}; '
          'нынешним кодом белая ${_tight(whiteAt)}, красная ${_tight(redAt)}',
        );
        if (!sameRun) {
          // Калибровка слишком стара или снята позже записи: живым она быть не
          // могла, поэтому счёт только справочный.
          debugPrint(
            '  ВНИМАНИЕ: калибровка не из этого прогона (возраст на старте '
            '$ageMin мин при лимите ${config.baselineMaxAgeMinutes}) — числа справочные',
          );
        } else {
          debugPrint(
            RunAnalyzer.analyze(
              file.readAsStringSync(),
              base: config,
              baseline: baseline,
            ).describe().split('\n').map((String s) => '  $s').join('\n'),
          );
        }
      }
    }, skip: _dir == null);
  });
}

/// Как жил порог лампы по ходу записи: минимум, медиана и максимум. Окно шума
/// двигается, поэтому одно число тут было бы неправдой.
String _describeLevels(List<double> levels) {
  if (levels.isEmpty) {
    return 'не измерен';
  }
  final List<double> sorted = List<double>.of(levels)..sort();
  return '${sorted.first.toStringAsFixed(3)}…${sorted[sorted.length ~/ 2].toStringAsFixed(3)}…'
      '${sorted.last.toStringAsFixed(3)}';
}

/// Подъём ряда между двумя шагами калибровки — в тех же долях, что и живой
/// отсчёт.
String _rise(double on, double bg) => (on - bg).toStringAsFixed(3);

/// Сколько событий случилось раньше секунды после предыдущего. На стенде
/// вспышка длится несколько кадров, поэтому такой пары быть не должно: это
/// тот же «удары 3/3» от одного щелчка, только посчитанный по времени.
int _tight(List<int> stamps) {
  int n = 0;
  for (int i = 1; i < stamps.length; i++) {
    if (stamps[i] - stamps[i - 1] < 1000) {
      n++;
    }
  }
  return n;
}

/// Медианный интервал между кадрами записи — по нему видно, сколько секунд
/// означает правило, записанное в кадрах.
int _medianDelta(List<FeatureCsvRow> rows) {
  final List<int> deltas = <int>[];
  for (int i = 1; i < rows.length; i++) {
    deltas.add(rows[i].timestampMs - rows[i - 1].timestampMs);
  }
  deltas.sort();
  return deltas[deltas.length ~/ 2];
}
