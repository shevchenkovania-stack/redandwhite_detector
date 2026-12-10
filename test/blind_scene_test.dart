import 'package:flutter_test/flutter_test.dart';
import 'package:lamp_detection/lamp_detection.dart';

import 'support/session_fakes.dart';

/// Шаг 3 «алгоритма следующего» (10.12.2026): если лампе некуда расти, счёт не
/// начинается.
///
/// Замер 09.12.2026 при включённой комнате: рамка красной лампы стояла в покое
/// на 241 из 255, а на вспышке упиралась в 246-255; тёплый ряд при этом падал
/// (0,134 → 0,025), холодный рос (0,591 → 0,659). Кадр белеет — детектор видит
/// засветку зала, а не лампу. По такой сцене программа обязана сказать «некуда
/// расти», а не писать в протокол числа, которых никто не видел.

/// Калибровка обязана быть свежей: сессия отбрасывает старую по возрасту, и под
/// отказ она тогда не попадает вовсе.
final int _fresh = DateTime.now().millisecondsSinceEpoch;

/// Зона калибровки: своя яркость `p90` и доли холодного/тёплого цвета.
FrameFeatures _zone({
  required double luma,
  required double cool,
  required double warm,
}) => FrameFeatures(
  meanY: luma,
  p90Luma: luma,
  sampleCount: 400,
  coolFrac: cool,
  warmFrac: warm,
);

/// Шаг калибровки: четыре ряда и их σ внутри шага.
CalibrationState _state({
  required double wLuma,
  required double rLuma,
  required double wCool,
  required double wWarm,
  required double rCool,
  required double rWarm,
}) {
  return CalibrationState(
    white: _zone(luma: wLuma, cool: wCool, warm: wWarm),
    red: _zone(luma: rLuma, cool: rCool, warm: rWarm),
    whiteSigma: _zone(luma: 0, cool: 0.005, warm: 0.005),
    redSigma: _zone(luma: 0, cool: 0.005, warm: 0.005),
    frameCount: 15,
  );
}

/// Сцена 09.12.2026: красная рамка в покое стоит на 241 (это ниже потолка 247),
/// а когда лампа горит — уже на 249, и красным цветом она кадр не меняет
/// (0,03 → 0,02). Белая при этом рабочая.
LampBaseline _blindRedStand() => LampBaseline(
  background: _state(
    wLuma: 120,
    rLuma: 241,
    wCool: 0.02,
    wWarm: 0.01,
    rCool: 0.03,
    rWarm: 0.03,
  ),
  whiteOn: _state(
    wLuma: 200,
    rLuma: 241,
    wCool: 0.30,
    wWarm: 0.02,
    rCool: 0.03,
    rWarm: 0.03,
  ),
  redOn: _state(
    wLuma: 120,
    rLuma: 249,
    wCool: 0.02,
    wWarm: 0.01,
    rCool: 0.09,
    rWarm: 0.02,
  ),
  capturedAtMs: _fresh,
);

/// Та же залитая красная рамка, но лампа в ней всё-таки даёт свой цвет
/// (0,03 → 0,40): пересвет есть, сигнала нет только по яркости, а доля тёплых
/// пикселей двигается — такую сцену отменять нельзя.
LampBaseline _brightButColoredStand() => LampBaseline(
  background: _state(
    wLuma: 120,
    rLuma: 241,
    wCool: 0.02,
    wWarm: 0.01,
    rCool: 0.03,
    rWarm: 0.03,
  ),
  whiteOn: _state(
    wLuma: 200,
    rLuma: 241,
    wCool: 0.30,
    wWarm: 0.02,
    rCool: 0.03,
    rWarm: 0.03,
  ),
  redOn: _state(
    wLuma: 120,
    rLuma: 249,
    wCool: 0.02,
    wWarm: 0.01,
    rCool: 0.09,
    rWarm: 0.40,
  ),
  capturedAtMs: _fresh,
);

/// Нормальный тёмный стенд: потолка нет, оба цвета двигаются.
LampBaseline _darkStand() => LampBaseline(
  background: _state(
    wLuma: 40,
    rLuma: 40,
    wCool: 0.02,
    wWarm: 0.01,
    rCool: 0.02,
    rWarm: 0.03,
  ),
  whiteOn: _state(
    wLuma: 250,
    rLuma: 60,
    wCool: 0.30,
    wWarm: 0.02,
    rCool: 0.02,
    rWarm: 0.04,
  ),
  redOn: _state(
    wLuma: 60,
    rLuma: 252,
    wCool: 0.02,
    wWarm: 0.01,
    rCool: 0.06,
    rWarm: 0.25,
  ),
  capturedAtMs: _fresh,
);

/// Белая лампа в выбеленной рамке — тот же отказ, только с другой стороны.
LampBaseline _blindWhiteStand() => LampBaseline(
  background: _state(
    wLuma: 241,
    rLuma: 60,
    wCool: 0.05,
    wWarm: 0.01,
    rCool: 0.02,
    rWarm: 0.03,
  ),
  whiteOn: _state(
    wLuma: 250,
    rLuma: 60,
    wCool: 0.04,
    wWarm: 0.01,
    rCool: 0.02,
    rWarm: 0.03,
  ),
  redOn: _state(
    wLuma: 241,
    rLuma: 200,
    wCool: 0.05,
    wWarm: 0.01,
    rCool: 0.06,
    rWarm: 0.25,
  ),
  capturedAtMs: _fresh,
);

LampDetector _detector(LampBaseline? baseline) {
  final LampDetector d = LampDetector(
    const LampConfig(hsvReference: true, liveReference: false),
  );
  if (baseline != null) {
    d.setBaseline(baseline);
  }
  return d;
}

void main() {
  group('Лампе некуда расти — счёт не начинается', () {
    test('залитая рамка без своего цвета — отказ с причиной', () {
      final String? reason = _detector(_blindRedStand()).blindLampReason;
      expect(reason, isNotNull);
      expect(reason, contains('красной'));
      expect(reason, contains('некуда расти'));
      // Потолок ищется именно по кадру ГОРЯЩЕЙ лампы: в покое эта рамка стояла
      // на 241, то есть ниже потолка 247, и ждать отказа от фона значит лишать
      // стенд права работать там, где цвет ещё различим.
      expect(reason, contains('241'));
      // Причина обязана быть объяснением, а не кодом: оператор у лампы читает
      // её вслух и по ней же что-то делает.
      expect(reason, contains('тёмную ткань'));
    });

    test('отказ называется по каждой лампе отдельно', () {
      final String? reason = _detector(_blindWhiteStand()).blindLampReason;
      expect(reason, isNotNull);
      expect(reason, contains('белой'));
    });

    test(
      'пересвет сам по себе не отказ: если свой цвет растёт, сцена рабочая',
      () {
        // Иначе шаг 3 съел бы настоящий стенд 09.12.2026, где белая лампа даёт
        // подъём 0,24 и сама же выбеливает рамку до 255.
        expect(_detector(_brightButColoredStand()).blindLampReason, isNull);
        expect(_detector(_darkStand()).blindLampReason, isNull);
      },
    );

    test('потолок сенсора без своего цвета — тоже не отказ: калибровки нет', () {
      // До «3 КРАСНАЯ» измерять нечем, а выдумывать причину программа не имеет
      // права: отказ звучал бы как «калибровка не нужна».
      expect(_detector(null).blindLampReason, isNull);
    });

    test('яркостный счёт под отказ не попадает: правило только про HSV', () {
      final LampDetector d = LampDetector(
        const LampConfig(hsvReference: false, liveReference: false),
      );
      d.setBaseline(_blindRedStand());
      expect(d.blindLampReason, isNull);
    });
  });

  group('Отказ видно оператору, а не только в логе', () {
    test(
      'слепая сцена: кадры идут, событий и оценок нет, причина названа',
      () async {
        final TestRig rig = await TestRig.withCalibration(
          _blindRedStand(),
          config: const LampConfig(hsvReference: true, liveReference: false),
        );
        for (int i = 0; i < 30; i++) {
          rig.source.emit(pixelFrame(index: i, redOn: true, brightness: 252));
        }

        expect(rig.session.blindLampReason, contains('некуда расти'));
        expect(rig.session.readiness.ready, isFalse);
        expect(rig.session.readiness.why, contains('некуда расти'));
        // Кадр не выбрасывается: экран, CSV и диагностика живы, потому что
        // переснять калибровку можно только видя сцену.
        expect(rig.session.lastFeatures, isNotNull);
        expect(rig.session.lastEvaluation, isNull, reason: 'считать нельзя');
        expect(rig.session.whiteHits + rig.session.redHits, 0);
        expect(rig.storage.saved, isEmpty);
        expect(
          rig.session.lastErrors.any((String e) => e.contains('некуда расти')),
          isTrue,
        );
        await rig.session.dispose();
      },
    );

    test(
      'та же яркость, но цвет есть — оценка считается (дело в отказе)',
      () async {
        final TestRig rig = await TestRig.withCalibration(
          _brightButColoredStand(),
          config: const LampConfig(hsvReference: true, liveReference: false),
        );
        for (int i = 0; i < 30; i++) {
          rig.source.emit(pixelFrame(index: i, redOn: true, brightness: 252));
        }

        expect(rig.session.blindLampReason, isNull);
        expect(rig.session.lastEvaluation, isNotNull);
        expect(
          rig.session.lastErrors.any((String e) => e.contains('некуда расти')),
          isFalse,
        );
        await rig.session.dispose();
      },
    );
  });
}
