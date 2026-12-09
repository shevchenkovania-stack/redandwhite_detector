import 'package:flutter_test/flutter_test.dart';
import 'package:lamp_detection/lamp_detection.dart';

int _ids = 0;
String _nextId() => 'lin-${++_ids}';

/// Стенд, описанный ОДНИМ калибровочным замером: три состояния и четыре числа
/// матрицы перетекания (в единицах «свет зоны» = cool + warm).
///
/// Числа взяты не «для красоты», а с офисного стенда 25.11–03.12.2026:
/// перетекание белой лампы в красную рамку и красной в белую — примерно 0.6
/// от собственного отклика, то есть чужой колпак светит почти так же ярко, как
/// свой. Именно на таком стенде прежнее правило («общий ряд + перевес канала»)
/// теряло белую вспышку.
class _Stand {
  const _Stand({
    this.tww = 0.37,
    this.trw = 0.25,
    this.twr = 0.32,
    this.trr = 0.60,
  });

  /// Свет зон при выключенных лампах — фон зала, который никто не трогал.
  final double bgWhite = 0.03;
  final double bgRed = 0.05;

  /// Прирост белой зоны от белой лампы, красной зоны от белой, белой от красной,
  /// красной от красной.
  final double tww;
  final double trw;
  final double twr;
  final double trr;

  /// Зона по одному числу: оттенок делится 3:1, потому что для линейного
  /// расклада важна сумма (свет зоны), а не то, как она записана в ряды.
  FrameFeatures _zone(double light) => FrameFeatures(
    meanY: 255 * 0.5,
    p90Luma: 255 * 0.5,
    sampleCount: 400,
    coolFrac: light * 0.75,
    warmFrac: light * 0.25,
  );

  CalibrationState _state({required double white, required double red}) =>
      CalibrationState(
        white: _zone(white),
        red: _zone(red),
        whiteSigma: _zone(0.005),
        redSigma: _zone(0.005),
        frameCount: 15,
      );

  /// Три шага калибровки: фон, горит белая, горит красная.
  LampBaseline baseline() => LampBaseline(
    background: _state(white: bgWhite, red: bgRed),
    whiteOn: _state(white: bgWhite + tww, red: bgRed + trw),
    redOn: _state(white: bgWhite + twr, red: bgRed + trr),
    capturedAtMs: 0,
  );

  /// Кадр, в котором белая лампа светит на долю [whiteAct] от своего
  /// калибровочного горения, красная — на [redAct]. Прибавки [whiteExtra] и
  /// [redExtra] имитируют шум сцены.
  ({double white, double red}) lights({
    double whiteAct = 0,
    double redAct = 0,
    double whiteExtra = 0,
    double redExtra = 0,
  }) => (
    white: bgWhite + tww * whiteAct + twr * redAct + whiteExtra,
    red: bgRed + trw * whiteAct + trr * redAct + redExtra,
  );
}

/// Прогон линейного способа на этом стенде: кадры идут с шагом [dtMs], таким же,
/// каким телефон отдаёт рамки (~5 к/с), поэтому окно «пола» в 2 с — это 10
/// кадров, а не 20.
class _LinearBench {
  _LinearBench(this.stand, {LampConfig? config, LampBaseline? baseline})
    : detector = LampDetector(
        config ??
            const LampConfig(
              hsvReference: true,
              liveReference: false,
              perLampLinear: true,
              linearFloorMs: 2000,
            ),
      ) {
    detector.resetTracking();
    detector.setBaseline(baseline ?? stand.baseline());
  }

  final _Stand stand;
  final LampDetector detector;
  final HitStateMachine machine = HitStateMachine(
    sessionId: 'lin',
    idGenerator: _nextId,
  );
  final List<HitEvent> events = <HitEvent>[];
  LampEvaluation? last;
  final int dtMs = 200;
  int _frame = 0;

  /// Один кадр стенда: сколько светит каждая лампа плюс шум зон.
  List<HitEvent> feed({
    double whiteAct = 0,
    double redAct = 0,
    double whiteExtra = 0,
    double redExtra = 0,
  }) {
    final ({double white, double red}) zone = stand.lights(
      whiteAct: whiteAct,
      redAct: redAct,
      whiteExtra: whiteExtra,
      redExtra: redExtra,
    );
    final int index = _frame++;
    final LampEvaluation evaluation = detector.evaluate(
      LampFrame(
        timestamp: DateTime.fromMillisecondsSinceEpoch(index * dtMs),
        white: _light(zone.white),
        red: _light(zone.red),
      ),
    );
    last = evaluation;
    final List<HitEvent> produced = machine.onEvaluation(evaluation);
    events.addAll(produced);
    return produced;
  }

  FrameFeatures _light(double value) => stand._zone(value);

  void burn({int frames = 4, double whiteAct = 0, double redAct = 0}) {
    for (int i = 0; i < frames; i++) {
      feed(whiteAct: whiteAct, redAct: redAct);
    }
  }

  /// Окно «пола» набирается из тёмных кадров: минимум пять значений при окне в
  /// 2 с / 200 мс = 10 кадров.
  void warmup([int frames = 6]) {
    for (int i = 0; i < frames; i++) {
      feed();
    }
  }

  int get whiteHits =>
      events.where((HitEvent e) => e.color == HitColor.white).length;
  int get redHits =>
      events.where((HitEvent e) => e.color == HitColor.red).length;
}

void main() {
  const _Stand stand = _Stand();

  group('линейная модель перетекания', () {
    test('калибровка годна и измеряет перетекание ~0,6', () {
      final LinearSpillModel model = LinearSpillModel.from(stand.baseline());
      expect(model.identifiable, isTrue);
      expect(model.whiteIntoRed, closeTo(0.25 / 0.37, 1e-9));
      expect(model.redIntoWhite, closeTo(0.32 / 0.60, 1e-9));
      expect(model.crosstalk, lessThan(1));
    });

    test('расклад возвращает ровно те доли, которые светили', () {
      // Смысл всей схемы: два измерения → две амплитуды, и в них лампа
      // узнаётся по своей яркости, а не по цвету рамки.
      final LinearSpillModel model = LinearSpillModel.from(stand.baseline());
      for (final double w in <double>[0, 0.4, 1]) {
        for (final double r in <double>[0, 0.5, 1]) {
          final ({double white, double red}) delta = stand.lights(
            whiteAct: w,
            redAct: r,
          );
          final ({double red, double white}) amp = model.solve(
            delta.white - stand.bgWhite,
            delta.red - stand.bgRed,
          );
          expect(amp.white, closeTo(w, 1e-9), reason: 'белая при w=$w r=$r');
          expect(amp.red, closeTo(r, 1e-9), reason: 'красная при w=$w r=$r');
        }
      }
    });

    test('одинаковые состояния калибровки расклад не дают', () {
      // Так выглядела запись iPhone: красная лампа выбита в белый, и обе лампы
      // меняют кадр одинаково. Делить на почти-ноль нельзя — матрица обязана
      // быть признана неразложимой, а не выдавать любые числа.
      final LinearSpillModel model = LinearSpillModel.from(
        const _Stand(tww: 0.4, trw: 0.4, twr: 0.4, trr: 0.4).baseline(),
      );
      expect(model.identifiable, isFalse);
      expect(model.solve(0.4, 0.4), (white: 0.0, red: 0.0));
    });
  });

  group('счёт линейным раскладом', () {
    test('перетекание красной в белую рамку не становится белой вспышкой', () {
      // Белая зона от красной лампы прибеляется на 0.32 — сильнее, чем белая
      // лампа прибеляет ЧУЖУЮ рамку (0.25). Прежнее правило «перевес своего
      // канала» видело бы здесь белую; расклад вычитает вклад соседки.
      final _LinearBench bench = _LinearBench(stand)..warmup();
      bench.burn(frames: 4, redAct: 1);
      expect(bench.last!.redAmplitude, closeTo(1, 0.02));
      expect(bench.last!.whiteAmplitude, lessThan(0.05));
      bench.warmup(4);
      expect(bench.redHits, 1);
      expect(bench.whiteHits, 0);
    });

    test('слабая белая вспышка при горящей красной считается белой', () {
      // Тот же кадр с обеих сторон: белая лампа видна в ЧУЖОЙ рамке ярче, чем в
      // своей (замер 25.11.2026), и по цвету рамки она не отличима от красной.
      final _LinearBench bench = _LinearBench(stand)..warmup();
      bench.burn(frames: 4, whiteAct: 1);
      bench.warmup(4);
      expect(bench.whiteHits, 1);
      expect(bench.redHits, 0);
    });

    test('смена лампы без тёмного кадра даёт два события', () {
      // Главное отличие от прежней схемы: имя вспышки даёт матрица, а не
      // застывшее на подтверждении имя общего ряда, поэтому красная → белая без
      // паузы остаётся двумя ударами, а не одним.
      final _LinearBench bench = _LinearBench(stand)..warmup();
      bench.burn(frames: 5, redAct: 1);
      expect(bench.redHits, 1);
      expect(bench.last!.redLit, isTrue);
      bench.burn(frames: 5, whiteAct: 1);
      expect(bench.whiteHits, 1, reason: 'белая засчитана без тёмного кадра');
      expect(bench.redHits, 1, reason: 'красная не получила второй удар');
      expect(bench.last!.whiteLit, isTrue);
      expect(bench.last!.redLit, isFalse);
    });

    test('обе лампы горят вместе — счётчики замирают', () {
      // Замер 09.12.2026 на телефоне: оператор оставил обе лампы горящими на 8 с,
      // и оба счётчика накрутили по 11 событий. Виной тому правило «прав тот,
      // кто ещё не горит»: при двух лампах оно переключает победителя каждый
      // кадр, и проигравший гасится искусственно. Стенд так не работает, но
      // превращать аварию в мусор в цифрах счётчик не обязан.
      final _LinearBench bench = _LinearBench(stand)..warmup();
      bench.burn(frames: 40, whiteAct: 1, redAct: 1);
      expect(
        bench.whiteHits + bench.redHits,
        lessThanOrEqualTo(2),
        reason: 'белая ${bench.whiteHits} + красная ${bench.redHits} за 8 с',
      );
      expect(bench.last!.bothHeld, isTrue, reason: 'авария видна на экране');

      // Проверка, что тест действительно что-то сторожит, а не проходит боком:
      // с окном заморозки, до которого никогда не дожить, прежнее поведение
      // возвращается и счётчики снова сыплют.
      final _LinearBench loose = _LinearBench(
        stand,
        config: const LampConfig(
          hsvReference: true,
          liveReference: false,
          perLampLinear: true,
          linearFloorMs: 2000,
          offConfirmMs: 100000000,
        ),
      )..warmup();
      loose.burn(frames: 40, whiteAct: 1, redAct: 1);
      expect(
        loose.whiteHits + loose.redHits,
        greaterThan(2),
        reason: 'без заморозки победитель переключается каждый кадр',
      );
    });

    test('долгое горение не поднимает пол: серия вспышек считается целиком', () {
      // Горение замораживает полы обеих зон, поэтому 30 кадров света не
      // превращаются в новый «фон», и следующая вспышка той же лампы тонет не в
      // собственном поле.
      final _LinearBench bench = _LinearBench(stand)..warmup();
      for (int shot = 0; shot < 4; shot++) {
        bench.burn(frames: shot == 1 ? 30 : 6, whiteAct: 1);
        bench.warmup(5);
      }
      expect(bench.whiteHits, 4);
      expect(bench.redHits, 0);
    });

    test('вспышка вполовину тусклее калибровки ударом не считается', () {
      // Порог меряется в долях ОТВЕТА лампы: 1.0 = «горит как на калибровке»,
      // [LampConfig.hitFraction] = 0.6. Яркая и тусклая лампа получают одно
      // правило, потому что обе нормированы на свой собственный замер.
      final _LinearBench bench = _LinearBench(stand)..warmup();
      bench.burn(frames: 3, whiteAct: 0.5);
      expect(bench.last!.whiteAmplitude, closeTo(0.5, 0.02));
      expect(bench.whiteHits, 0);
      bench.burn(frames: 4, whiteAct: 1);
      expect(bench.whiteHits, 1, reason: 'полная яркость порог берёт');
    });

    test('шум тёмной сцены ударов не создаёт', () {
      // Мелкое дрожание света зон (лампы дневного света, ручной стол) обязано
      // остаться ниже порога, а не породить серию ложных вспышек.
      final _LinearBench bench = _LinearBench(stand)..warmup();
      for (int i = 0; i < 40; i++) {
        final double sign = i.isEven ? 1 : -1;
        bench.feed(whiteExtra: sign * 0.004, redExtra: -sign * 0.003);
      }
      expect(bench.whiteHits, 0);
      expect(bench.redHits, 0);
    });

    test('без разложимой калибровки линейный способ не включается', () {
      // Честный отказ: считать нечем → кадр решает прежний путь, а не набор
      // чисел, получившийся делением на ноль. Прежний путь меряет в долях
      // пикселей, поэтому подъём здесь 0.3, а не «единица отклика».
      final _LinearBench bench = _LinearBench(
        stand,
        baseline: const _Stand(
          tww: 0.4,
          trw: 0.4,
          twr: 0.4,
          trr: 0.4,
        ).baseline(),
      )..warmup();
      expect(bench.detector.linearModel, isNull);
      bench.burn(frames: 5, whiteAct: 1);
      expect(bench.last!.whiteAmplitude, lessThan(0.5));
    });
  });

  // Замер с телефона 08.12.2026 (прогон 21:51, `mode=hsv+linear`): способ НЕ
  // включился — годность матрицы проверялась «каждая лампа светит в своей
  // рамке». На стенде шаг «белая» дал в своей рамке 0,003, а шаг «красная» —
  // 0,197: обе лампы видны преимущественно в ЧУЖИХ рамках. Такая матрица
  // перекрёстная, её определитель отрицательный, и она прекрасно разрешима —
  // отказ по знаку был отказом ровно тому стенду, ради которого способ сделан.
  group('перекрёстный стенд: лампа видна в чужой рамке', () {
    const _Stand crossed = _Stand(tww: 0.01, trw: 0.30, twr: 0.35, trr: 0.02);

    test('отрицательный определитель — не вырожденная матрица', () {
      final LinearSpillModel model = LinearSpillModel.from(crossed.baseline());
      expect(model.crossed, isTrue);
      expect(model.identifiable, isTrue);

      final ({double white, double red}) byWhite = crossed.lights(whiteAct: 1);
      final ({double red, double white}) ampWhite = model.solve(
        byWhite.white - crossed.bgWhite,
        byWhite.red - crossed.bgRed,
      );
      expect(ampWhite.white, closeTo(1, 1e-9));
      expect(ampWhite.red, closeTo(0, 1e-9));

      final ({double white, double red}) byRed = crossed.lights(redAct: 1);
      final ({double red, double white}) ampRed = model.solve(
        byRed.white - crossed.bgWhite,
        byRed.red - crossed.bgRed,
      );
      expect(ampRed.white, closeTo(0, 1e-9));
      expect(ampRed.red, closeTo(1, 1e-9));
    });

    test('каждая вспышка считается своим ударом, хотя рамки перепутаны', () {
      final _LinearBench bench = _LinearBench(crossed)..warmup();
      expect(bench.detector.linearModel, isNotNull, reason: 'способ включился');
      bench.burn(frames: 4, whiteAct: 1);
      bench.warmup(4);
      bench.burn(frames: 4, redAct: 1);
      bench.warmup(4);
      expect(bench.whiteHits, 1);
      expect(bench.redHits, 1);
    });

    test('смена лампы без тёмного кадра даёт два события', () {
      final _LinearBench bench = _LinearBench(crossed)..warmup();
      bench.burn(frames: 5, whiteAct: 1);
      expect(bench.whiteHits, 1);
      bench.burn(frames: 5, redAct: 1);
      expect(bench.redHits, 1, reason: 'красная засчитана без тёмного кадра');
      expect(bench.whiteHits, 1, reason: 'белая не получила второй удар');
    });
  });
}
