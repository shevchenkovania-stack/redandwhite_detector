import 'package:flutter_test/flutter_test.dart';
import 'package:lamp_detection/lamp_detection.dart';

/// Куда попадают рамки, когда телефон поворачивают. Ошибиться здесь дешевле
/// всего: картинка на экране выглядит правильно, а считается другая четверть
/// кадра — на стенде это выглядело как «лампа горит, а цифр нет».
void main() {
  group('соответствие превью и кадра', () {
    test('поворот экрана вычитается из поворота сенсора', () {
      // Pixel 8 Pro в портрете, измерено живым дампом кадра: попадает только
      // turns=1, при turns=3 рамка с лампы уходила в тёмный фон.
      expect(previewToFrameTurns(sensorTurns: 1, deviceTurns: 0), 1);
      // Тот же сенсор, но телефон лежит боком (стенд 08.12): превью
      // показывается прямым без доворота, значит кадр и превью совпадают.
      expect(previewToFrameTurns(sensorTurns: 1, deviceTurns: 1), 0);
      expect(previewToFrameTurns(sensorTurns: 1, deviceTurns: 2), 3);
      expect(previewToFrameTurns(sensorTurns: 1, deviceTurns: 3), 2);
      // Другой сенсор и ручной сдвиг кнопки «поворот ROI» не должны вылезать
      // за 0..3 — иначе FrameMapping.toFrame пройдёт лишнюю четверть.
      expect(previewToFrameTurns(sensorTurns: 3, deviceTurns: 1), 2);
      expect(previewToFrameTurns(sensorTurns: 0, deviceTurns: 3), 1);
      expect(previewToFrameTurns(sensorTurns: 1, deviceTurns: 1, extra: 3), 3);
      expect(previewToFrameTurns(sensorTurns: 2, deviceTurns: 3, extra: 2), 1);
    });

    test('рамка на лампе остаётся на ней при повороте экрана', () {
      // Рамка WHITE с сегодняшнего стенда.
      const LampRoi roi = LampRoi(
        left: 0.245,
        top: 0.202,
        width: 0.189,
        height: 0.329,
      );
      final Offset dome = Offset(
        roi.left + roi.width / 2,
        roi.top + roi.height / 2,
      );
      final Offset landscape = FrameMapping(
        quarterTurns: previewToFrameTurns(sensorTurns: 1, deviceTurns: 1),
      ).toFrame(dome);
      final Offset portrait = FrameMapping(
        quarterTurns: previewToFrameTurns(sensorTurns: 1, deviceTurns: 0),
      ).toFrame(dome);

      // В ландшафте кадр = превью, поэтому точка стоит ровно на колпаке.
      expect(landscape.dx, closeTo(dome.dx, 1e-9));
      expect(landscape.dy, closeTo(dome.dy, 1e-9));
      // В портрете та же точка обязана уехать: кадр повёрнут относительно
      // картинки. Если бы оба поворота давали одно — тест ничего не сторожил.
      expect(portrait.dx, closeTo(dome.dy, 1e-9));
      expect(portrait.dy, closeTo(1 - dome.dx, 1e-9));
    });
  });
}
