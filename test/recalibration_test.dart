import 'package:flutter_test/flutter_test.dart';
import 'package:lamp_detection/lamp_detection.dart';

import 'support/session_fakes.dart';

/// Новая перекалибровка обязана забывать прежнюю.
///
/// Слово заказчика 10.12.2026 — «пусть калибровка сбрасывается при каждой новой
/// перекалибровки» — сказано вместе со снятием меню, в котором жил отдельный
/// пункт «Сброс калибровки». Пункта на экране больше нет, значит правило обязано
/// жить в самом шаге «1 ФОН»: прогон, начатый на другой сцене, не имеет права
/// молча решать по эталонам вчерашнего вечера. Отдельно переснятый шаг («2
/// БЕЛАЯ», «3 КРАСНАЯ») базы касать не должен — иначе каждая неудачная вспышка
/// роняла бы калибровку целиком, а переснимать тогда пришлось бы всё.

/// Нажимает кнопку шага и не ждёт набора: кадров тест не подаёт, поэтому
/// завершится набор ошибкой только на «Стоп». Это не случайность, а штатный
/// обрыв незаконченного набора — проверять нужно состояние сессии сразу после
/// нажатия, а не отчёт шага.
Future<void> _press(DetectionSession session, CalibrationStep step) {
  return session
      .calibrateStep(step)
      .then((CalibrationReport _) {}, onError: (Object _) {});
}

void main() {
  group('«1 ФОН» — это новая калибровка, а не пересъёмка шага', () {
    test('прежняя база забывается сразу по нажатию', () async {
      final TestRig rig = await TestRig.withCalibration(calibratedBaseline());
      expect(
        rig.session.canEvaluate,
        isTrue,
        reason: 'калибровка была рабочей',
      );

      final Future<void> pending = _press(
        rig.session,
        CalibrationStep.background,
      );

      expect(
        rig.session.baseline,
        isNull,
        reason: 'старый свет больше не решает',
      );
      // Счёт стоит до конца набора: без третьего шага сравнивать лампу не с
      // чем, а писать в протокол удары по чужой калибровке — врать.
      expect(rig.session.canEvaluate, isFalse);
      expect(rig.session.calibrationStep, CalibrationStep.background);

      await rig.session.dispose();
      await pending;
    });

    test('забытая база уходит и из сохранённых настроек', () async {
      // Иначе следующий запуск телефона достал бы вчерашний свет как свежий.
      final TestRig rig = await TestRig.withCalibration(calibratedBaseline());
      expect(rig.session.settings.readBaseline(), isNotNull);

      final Future<void> pending = _press(
        rig.session,
        CalibrationStep.background,
      );
      // Сброс в настройки уходит без ожидания: он `unawaited`, и тест обязан
      // дать ему цикл событий, а не читать настройку в том же такте.
      await Future<void>.delayed(Duration.zero);

      expect(rig.session.settings.readBaseline(), isNull);

      await rig.session.dispose();
      await pending;
      // «Стоп» сохраняет калибровку только если она есть — проверим, что он не
      // вернул стёртое.
      expect(rig.session.settings.readBaseline(), isNull);
    });

    test('после сброса «2 БЕЛАЯ» требует сначала снять фон', () async {
      final TestRig rig = await TestRig.withCalibration(calibratedBaseline());
      final Future<void> pending = _press(
        rig.session,
        CalibrationStep.background,
      );

      // Шаг, который можно нажать не дождавшись, ответил бы «готово», опираясь
      // на половину прежнего света. Отказ здесь — единственное честное слово.
      await expectLater(
        rig.session.calibrateStep(CalibrationStep.whiteOn),
        throwsStateError,
      );

      await rig.session.dispose();
      await pending;
    });
  });

  group('Пересъёмка одного шага базу не трогает', () {
    test(
      '«2 БЕЛАЯ» меняет ровно свою ячейку и не глушит идущий прогон',
      () async {
        final TestRig rig = await TestRig.withCalibration(calibratedBaseline());
        final LampBaseline before = rig.session.baseline!;

        final Future<void> pending = _press(
          rig.session,
          CalibrationStep.whiteOn,
        );

        expect(rig.session.baseline, same(before));
        expect(rig.session.canEvaluate, isTrue, reason: 'прогон продолжается');
        expect(rig.session.calibrationStep, CalibrationStep.whiteOn);

        await rig.session.dispose();
        await pending;
      },
    );
  });
}
