import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import '../camera/frame_source.dart';
import '../models/hit_event.dart';
import '../models/roi.dart';
import 'png_encoder.dart';

/// Картинки-доказательства к письму прогона.
///
/// Числа из CSV отвечают на «сколько», но не на «что там было за лампы»: как
/// стояли колпаки, куда реально попали рамки, лез ли ореол в чужую зону и
/// похожа ли вспышка на вспышку. Это видно только глазами, а на стенде нет ни
/// кабеля, ни человека со смартфоном, поэтому снимок сцены и кинолента первых
/// событий едут в том же письме, что и цифры.
///
/// Всё собрано из того, что уже есть в памяти: из яркостной плоскости кадра
/// берётся уменьшенный кадр, из цветности — один цветной снимок начала прогона.
/// Ничего не переснимается с экрана и не пишется на диск: буфер кольцевой и
/// короткий, картинки считаются один раз на «Стоп», а письмо обязано уйти и
/// без них (см. [buildImages]).
class EvidenceCollector {
  EvidenceCollector({
    this.thumbWidth = 64,
    this.thumbsPerStrip = 6,
    this.maxStrips = 8,
    this.windowSeconds = 4,
    this.sceneWidth = 256,
    this.maxImageBytes = 220 * 1024,
  });

  /// Ширина серой миниатюры кадра; высота считается с тем же соотношением
  /// сторон, что у кадра камеры, чтобы лампа не превратилась в полоску.
  final int thumbWidth;

  /// Сколько миниатюр в одной киноленте события.
  final int thumbsPerStrip;

  /// Сколько кинолент на прогон. Больше — и письмо раздувается, и сборка
  /// картинок на «Стопе» начинает тормозить.
  final int maxStrips;

  /// Глубина кольцевого буфера: столько секунд последних кадров доступны, когда
  /// событие уже подтверждено.
  final int windowSeconds;

  /// Ширина цветного снимка сцены.
  final int sceneWidth;

  /// Потолок суммарного размера картинок ещё до base64. Прикидка такая: письмо
  /// с CSV весит сотни килобайт, гигабайт на сети зала никто не довезёт.
  final int maxImageBytes;

  final Queue<_Shot> _shots = Queue<_Shot>();
  final List<_Strip> _strips = <_Strip>[];
  _Shot? _scene;
  Uint8List? _sceneRgb;
  RoiLayout? _sceneRoi;
  FrameMapping? _sceneMapping;
  int _thumbHeight = 0;
  int _eventsTotal = 0;

  /// Сколько кинолент реально уехало в письме: их может быть меньше, чем
  /// событий, а писать про все значило бы соврать.
  int _stripsShown = 0;

  /// Камера отдаёт формат, из которого нельзя взять картинку (нет яркостной
  /// плоскости), — прогон идёт, снимков нет, и это единственная причина, по
  /// которой их нет.
  bool _unsupportedFormat = false;

  bool get unsupported => _unsupportedFormat;

  int get stripCount => _strips.length;
  int get eventsTotal => _eventsTotal;

  /// Вызывается на каждый обработанный кадр, после того как признаки сняты.
  /// [roi] и [mapping] нужны ровно один раз — чтобы на снимке сцены нарисовать
  /// те рамки, по которым шло измерение.
  void onFrame(RawLampFrame frame, {RoiLayout? roi, FrameMapping? mapping}) {
    final Uint8List? luma = frame.luma;
    if (luma == null || frame.format != PixelFormatKind.yuv420) {
      _unsupportedFormat = true;
      return;
    }
    final int stride = (frame.lumaStride ?? frame.width).clamp(1, 1 << 30);
    final int height = _thumbHeight == 0
        ? (thumbWidth * frame.height / frame.width).round().clamp(8, 512)
        : _thumbHeight;
    if (_thumbHeight == 0) {
      _thumbHeight = height;
    } else if (height != _thumbHeight) {
      // Кадр сменил разрешение посреди прогона: сетка киноленты под это не
      // рассчитана, новые кадры просто пропускаем.
      return;
    }

    final _Shot shot = _Shot(
      at: frame.receivedAt,
      width: thumbWidth,
      height: height,
      gray: _grayOf(frame, luma, stride, thumbWidth, height),
    );
    _shots.addLast(shot);
    final DateTime cutoff = frame.receivedAt.subtract(
      Duration(seconds: windowSeconds),
    );
    while (_shots.isNotEmpty && _shots.first.at.isBefore(cutoff)) {
      _shots.removeFirst();
    }

    if (_scene == null) {
      final int w = math.min(sceneWidth, frame.width);
      final int h = (w * frame.height / frame.width).round();
      _scene = _Shot(
        at: frame.receivedAt,
        width: w,
        height: h,
        gray: _grayOf(frame, luma, stride, w, h),
      );
      _sceneRgb = _rgbOf(frame, luma, stride, w, h);
      _sceneRoi = roi;
      _sceneMapping = mapping;
    }
  }

  /// Подтверждённое событие: под него забирается окно последних кадров.
  void onEvent(HitEvent event) {
    _eventsTotal++;
    if (_strips.length >= maxStrips || _shots.isEmpty) {
      return;
    }
    // Отсчёт задержки обнаружения начинается в первом кадре подъёма, поэтому
    // окно берут от события назад: самое интересное уже случилось до него.
    final Duration back = Duration(seconds: math.max(1, windowSeconds ~/ 2));
    final List<_Shot> window = _shots
        .where((_Shot s) => event.detectedAt.difference(s.at) <= back)
        .toList();
    final List<_Shot> picked = <_Shot>[];
    final List<_Shot> source = window.length >= 2 ? window : _shots.toList();
    for (int i = 0; i < thumbsPerStrip; i++) {
      final int index = source.length == 1
          ? 0
          : (i * (source.length - 1) / (thumbsPerStrip - 1)).round();
      picked.add(source[index]);
    }
    _strips.add(
      _Strip(
        at: event.detectedAt,
        white: event.color == HitColor.white,
        shots: picked,
      ),
    );
  }

  /// Новый прогон — чистый буфер: старые кадры новой сцены не доказательство.
  void reset() {
    _shots.clear();
    _strips.clear();
    _scene = null;
    _sceneRgb = null;
    _sceneRoi = null;
    _sceneMapping = null;
    _eventsTotal = 0;
    _stripsShown = 0;
  }

  /// Картинки для письма. Возвращает ровно то, что влезло в [maxImageBytes];
  /// если не влезает даже снимок сцены — пустой список, и письмо уходит без
  /// вложений, а не перестаёт уходить.
  Map<String, Uint8List> buildImages() {
    final Map<String, Uint8List> out = <String, Uint8List>{};
    _stripsShown = 0;
    final _Shot? scene = _scene;
    if (scene != null) {
      try {
        final Uint8List png = _scenePng(scene);
        if (png.length <= maxImageBytes) {
          out['scene.png'] = png;
        }
      } on Object {
        // Снимок сцены не обязан быть: его отсутствие — строка в письме, а не
        // несостоявшийся прогон.
      }
    }
    for (int count = _strips.length; count > 0; count--) {
      try {
        final Uint8List sheet = _sheetPng(_strips.take(count).toList());
        if (_total(out) + sheet.length <= maxImageBytes) {
          out['events.png'] = sheet;
          _stripsShown = count;
          break;
        }
      } on Object {
        break;
      }
    }
    return out;
  }

  /// Как письмо должно рассказать о вложениях.
  String describe(Map<String, Uint8List> images) {
    if (_unsupportedFormat) {
      return 'снимков нет: камера отдаёт кадр в формате без яркостной плоскости';
    }
    if (images.isEmpty) {
      // Две разные причины, и путать их нельзя: «нечего снимать» и «не влезет».
      return _scene == null && _strips.isEmpty
          ? 'снимков нет: кадров для картинки не набралось'
          : 'снимки не влезли в лимит ${(maxImageBytes / 1024).round()} КБ, в '
                'письме только цифры';
    }
    final int kb =
        (images.values.fold(0, (int s, Uint8List b) => s + b.length) / 1024)
            .round();
    final int shown = _stripsShown;
    return 'сцена ${_scene == null ? 'не снята' : 'есть'}, '
        'киноленты: ${shown == 0 ? 'не влезли' : '$shown из $_eventsTotal событий'} '
        '· $kb КБ';
  }

  int _total(Map<String, Uint8List> images) =>
      images.values.fold(0, (int s, Uint8List b) => s + b.length);

  /// Серый кадр произвольного размера: по две строки источника на строку
  /// приёмника, 2×2 усреднение. Это единственное, что цена за кадр — при
  /// 64×43 выхода это ~5,5 тысячи чтений, доли миллисекунды.
  Uint8List _grayOf(
    RawLampFrame frame,
    Uint8List luma,
    int stride,
    int width,
    int height,
  ) {
    final Uint8List out = Uint8List(width * height);
    final int srcW = frame.width, srcH = frame.height;
    for (int y = 0; y < height; y++) {
      final int sy = (y * srcH / height).floor();
      final int row = sy * stride;
      final int dst = y * width;
      for (int x = 0; x < width; x++) {
        final int sx = (x * srcW / width).floor();
        final int p = row + sx;
        final int a = p < luma.length ? luma[p] : 0;
        final int b = p + 1 < luma.length ? luma[p + 1] : a;
        final int c = p + stride < luma.length ? luma[p + stride] : a;
        final int d = p + stride + 1 < luma.length ? luma[p + stride + 1] : c;
        out[dst + x] = (a + b + c + d + 2) >> 2;
      }
    }
    return out;
  }

  /// Цвет той же картинки: YUV420 -> RGB по BT.601, выборка 2×2 из яркости и
  /// одна точка цветности на пиксель. Нужен один раз за прогон, поэтому
  /// скорость тут не важна.
  Uint8List? _rgbOf(
    RawLampFrame frame,
    Uint8List luma,
    int stride,
    int width,
    int height,
  ) {
    final Uint8List? u = frame.chromaU, v = frame.chromaV;
    if (u == null || v == null) {
      return null;
    }
    final int cStride = (frame.chromaStride ?? frame.width ~/ 2).clamp(
      1,
      1 << 30,
    );
    final int cPixel = math.max(1, frame.chromaPixelStride ?? 1);
    final int srcW = frame.width, srcH = frame.height;
    final Uint8List out = Uint8List(width * height * 3);
    for (int y = 0; y < height; y++) {
      final int sy = (y * srcH / height).floor();
      final int row = sy * stride;
      for (int x = 0; x < width; x++) {
        final int sx = (x * srcW / width).floor();
        final int p = row + sx;
        final int y0 = p < luma.length ? luma[p] : 0;
        final int cp = (sy ~/ 2) * cStride + (sx ~/ 2) * cPixel;
        final int cu = cp < u.length ? u[cp] : 128;
        final int cv = cp < v.length ? v[cp] : 128;
        final int i = (y * width + x) * 3;
        out[i] = _clamp(y0 + (1.402 * (cv - 128)).round());
        out[i + 1] = _clamp(
          y0 - (0.344136 * (cu - 128) + 0.714136 * (cv - 128)).round(),
        );
        out[i + 2] = _clamp(y0 + (1.772 * (cu - 128)).round());
      }
    }
    return out;
  }

  static int _clamp(int value) => value < 0 ? 0 : (value > 255 ? 255 : value);

  /// Снимок сцены с наведенными рамками: белая — белая обводка, красная —
  /// пурпурная. Про цвета пишется в теле письма, потому что по одной картинке
  /// угадать, где чья рамка, нельзя.
  Uint8List _scenePng(_Shot scene) {
    final Uint8List gray = scene.gray;
    final Uint8List rgb = _sceneRgb ?? _toRgb(gray);
    final RoiLayout? roi = _sceneRoi;
    final FrameMapping? mapping = _sceneMapping;
    if (roi != null && mapping != null) {
      _rect(
        rgb,
        scene.width,
        scene.height,
        mapping.toFrameRoi(roi.white),
        0xFFFFFF,
      );
      _rect(
        rgb,
        scene.width,
        scene.height,
        mapping.toFrameRoi(roi.red),
        0xFF00FF,
      );
    }
    return encodePng(
      width: scene.width,
      height: scene.height,
      channels: 3,
      pixels: rgb,
    );
  }

  Uint8List _toRgb(Uint8List gray) {
    final Uint8List out = Uint8List(gray.length * 3);
    for (int i = 0; i < gray.length; i++) {
      final int v = gray[i];
      out[i * 3] = v;
      out[i * 3 + 1] = v;
      out[i * 3 + 2] = v;
    }
    return out;
  }

  /// Обводка прямоугольника [LampRoi] в нормализованных координатах кадра.
  /// [color] — 0xRRGGBB.
  void _rect(Uint8List rgb, int width, int height, LampRoi roi, int color) {
    final int l = (roi.left * width).round().clamp(1, width - 2);
    final int r = ((roi.left + roi.width) * width).round().clamp(1, width - 2);
    final int t = (roi.top * height).round().clamp(1, height - 2);
    final int b = ((roi.top + roi.height) * height).round().clamp(
      1,
      height - 2,
    );
    final int red = (color >> 16) & 0xFF,
        green = (color >> 8) & 0xFF,
        blue = color & 0xFF;
    void set(int x, int y) {
      if (x < 0 || x >= width || y < 0 || y >= height) {
        return;
      }
      final int i = (y * width + x) * 3;
      rgb[i] = red;
      rgb[i + 1] = green;
      rgb[i + 2] = blue;
    }

    for (int x = l; x <= r; x++) {
      set(x, t);
      set(x, b);
    }
    for (int y = t; y <= b; y++) {
      set(l, y);
      set(r, y);
    }
  }

  /// Киноленты в одну сетку: строка на событие, слева направо по времени.
  Uint8List _sheetPng(List<_Strip> strips) {
    if (strips.isEmpty) {
      throw StateError('пустая кинолента');
    }
    final int cols = strips.map((_Strip s) => s.shots.length).reduce(math.max);
    final int cellW = strips.first.shots.first.width;
    final int cellH = strips.first.shots.first.height;
    final int gap = 2;
    final int width = cols * cellW + (cols + 1) * gap;
    final int height = strips.length * cellH + (strips.length + 1) * gap;
    // Разделители — по краям диапазона: 0 для серого, 255 для белой сетки.
    final Uint8List out = Uint8List(width * height)
      ..fillRange(0, width * height, 255);
    for (int row = 0; row < strips.length; row++) {
      final List<_Shot> shots = strips[row].shots;
      for (int col = 0; col < shots.length; col++) {
        final _Shot shot = shots[col];
        final int x0 = gap + col * (cellW + gap);
        final int y0 = gap + row * (cellH + gap);
        for (int y = 0; y < cellH && y < shot.height; y++) {
          final int dst = (y0 + y) * width + x0;
          out.setRange(dst, dst + cellW, shot.gray, y * shot.width);
        }
      }
    }
    return encodePng(width: width, height: height, channels: 1, pixels: out);
  }
}

class _Shot {
  const _Shot({
    required this.at,
    required this.width,
    required this.height,
    required this.gray,
  });

  final DateTime at;
  final int width;
  final int height;
  final Uint8List gray;
}

class _Strip {
  const _Strip({required this.at, required this.white, required this.shots});

  final DateTime at;
  final bool white;

  /// Равномерно прореженные кадры окна вокруг события.
  final List<_Shot> shots;
}
