import 'dart:math' as math;

import '../models/frame_features.dart';

/// Сколько света в зоне, в единицах HSV-отсчёта: доля пикселей, которые стали
/// яркими ИЛИ окрашенными.
///
/// Одна величина на зону, а не две, потому что дальше кадр раскладывается на
/// вклады двух ламп, и каждому вкладу нужен один отклик. «Белый» и «красный»
/// признаки здесь сливаются намеренно: на этом стенде красная лампа пережигает
/// свой колпак в белое пятно (журнал 36), поэтому цвет рядов не является именем
/// лампы — именем лампы является матрица откликов, измеренная руками.
double zoneLight(FrameFeatures zone) =>
    (zone.coolFrac + zone.warmFrac).clamp(0.0, 1.0);

/// Линейная модель перетекания: два измерения (свет белой зоны и свет красной
/// зоны) разлагаются на вклады двух ламп решением системы 2×2.
///
/// Матрица берся из калибровки, где каждую лампу держали зажжённой отдельно:
///
///   [ tww twr ] [ белая ]   [ дельта белой зоны ]
///   [ trw trr ] [ красная ] = [ дельта красной зоны ]
///
/// `tww` — насколько прибелело В СВОЕЙ рамке, когда горела белая; `trw` —
/// насколько прибелело В ЧУЖОЙ рамке от белой лампы (перетекание); `twr` и
/// `trr` — то же для красной. Диагональ нормировать не нужно: решение даёт
/// амплитуды прямо в долях измеренного отклика, то есть `1.0` = «лампа светит
/// так же, как светила, когда её держали включённой».
///
/// Это другой способ назвать вспышку, чем перевес подъёма ([LampConfig.hsvGate])
/// и чем выученная граница ([HsvSignature]): здесь спор каналов решается
/// вычитанием вклада соседки, а не множителем и не правилом именования.
final class LinearSpillModel {
  const LinearSpillModel._({
    required this.tww,
    required this.twr,
    required this.trw,
    required this.trr,
    required this.det,
  });

  /// Матрица из трёх состояний калибровки. Null-модель (калибровки нет или она
  /// неразложима) получается, когда [identifiable] ложно — см. [from].
  factory LinearSpillModel.from(LampBaseline baseline) {
    final CalibrationState bg = baseline.background;
    final CalibrationState w = baseline.whiteOn;
    final CalibrationState r = baseline.redOn;
    final double tww = zoneLight(w.white) - zoneLight(bg.white);
    final double trw = zoneLight(w.red) - zoneLight(bg.red);
    final double twr = zoneLight(r.white) - zoneLight(bg.white);
    final double trr = zoneLight(r.red) - zoneLight(bg.red);
    return LinearSpillModel._(
      tww: tww,
      twr: twr,
      trw: trw,
      trr: trr,
      det: tww * trr - twr * trw,
    );
  }

  /// Вклады белой лампы (в белую зону — `tww`, в красную — `trw`) и красной
  /// лампы (в белую зону — `twr`, в красную — `trr`), в долях светящихся
  /// пикселей зоны.
  final double tww;
  final double twr;
  final double trw;
  final double trr;

  /// Определитель матрицы: чем он меньше относительно произведения диагонали,
  /// тем сильнее два отклика сливаются и тем громче шумит расклад.
  final double det;

  /// Собственные отклики зон на свои лампы — знаменатель нормировки.
  double get _diagonal => tww * trr;

  /// Расклад годен: обе лампы вообще что-то меняют в своих рамках, и их картины
  /// изменения не сливаются в одну. Негодный расклад обязан быть виден, а не
  /// прятаться за шумом амплитуд: при косых углах деление на почти-ноль
  /// выдаёт любые числа.
  bool get identifiable =>
      tww > 0 &&
      trr > 0 &&
      det > 0 &&
      det >= _minDeterminantFraction * _diagonal;

  /// Ниже этой доли произведения диагонали матрица считается вырожденной.
  /// 0.05 — то же ограничение, с какого[`LampResponseModel`] считает расклад
  /// неустойчивым (см. `_minDeterminant`).
  static const double _minDeterminantFraction = 0.05;

  /// Насколько две картины изменения похожи: 0 = различимы полностью,
  /// 1 = неразличимы. Это те же «перетекание», которые печатает калибровка.
  double get crosstalk {
    final double nw = math.sqrt(tww * tww + trw * trw);
    final double nr = math.sqrt(twr * twr + trr * trr);
    if (nw <= 0 || nr <= 0) {
      return 1;
    }
    return (tww * twr + trw * trr).abs() / (nw * nr);
  }

  /// Перетекание БЕЛОЙ лампы в красную зону и КРАСНОЙ в белую, долями от
  /// собственного отклика. Именно эти два числа (на стенде 0.61 и 0.64)
  /// система вычитает из наблюдения.
  double get whiteIntoRed => tww > 0 ? (trw / tww).abs() : 0;
  double get redIntoWhite => trr > 0 ? (twr / trr).abs() : 0;

  /// Вклады ламп в этот кадр по подъёмам света двух зон. Отрицательный вклад
  /// обнуляется: лампа не может «светить отрицательно», а уходит она в ноль,
  /// когда чужой свет превысил свой собственный (пересвет соседкой).
  ({double red, double white}) solve(double whiteDelta, double redDelta) {
    if (!identifiable) {
      return (white: 0, red: 0);
    }
    final double white = (trr * whiteDelta - twr * redDelta) / det;
    final double red = (tww * redDelta - trw * whiteDelta) / det;
    return (white: white > 0 ? white : 0, red: red > 0 ? red : 0);
  }

  String get describe =>
      'ww=${tww.toStringAsFixed(3)} rw=${trw.toStringAsFixed(3)} '
      'wr=${twr.toStringAsFixed(3)} rr=${trr.toStringAsFixed(3)} '
      'det=${det.toStringAsFixed(4)} '
      'перетекание ${(crosstalk * 100).toStringAsFixed(0)}%';
}
