import 'dart:convert' show latin1, utf8;
import 'dart:io' show Directory, ZLibDecoder;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lamp_detection/lamp_detection.dart';

/// Кадры 64×48: формат, из которого сборщик умеет брать картинку.
RawLampFrame yuvFrame(int index, {int luma = 40}) {
  final Uint8List y = Uint8List(64 * 48)..fillRange(0, 64 * 48, luma);
  final Uint8List uv = Uint8List(32 * 24)..fillRange(0, 32 * 24, 128);
  return RawLampFrame(
    receivedAt: DateTime.fromMillisecondsSinceEpoch(index * 66),
    width: 64,
    height: 48,
    format: PixelFormatKind.yuv420,
    luma: y,
    lumaStride: 64,
    chromaU: uv,
    chromaV: uv,
    chromaStride: 32,
    chromaPixelStride: 1,
  );
}

void main() {
  test('PNG переживает свой же zlib и сохраняет пиксели', () {
    final Uint8List gray = Uint8List.fromList(<int>[1, 2, 3, 4, 5, 6]);
    final Uint8List png = encodePng(
      width: 3,
      height: 2,
      channels: 1,
      pixels: gray,
    );
    expect(png.sublist(0, 8), <int>[
      0x89,
      0x50,
      0x4E,
      0x47,
      0x0D,
      0x0A,
      0x1A,
      0x0A,
    ]);
    expect(latin1.decode(png.sublist(12, 16)), 'IHDR');
    // IHDR: ширина и высота big-endian.
    expect(ByteData.sublistView(png, 16, 24).getUint32(0), 3);
    expect(ByteData.sublistView(png, 16, 24).getUint32(4), 2);

    // Разделы фиксированы: сигнатура 8 байт, затем IHDR длиной 13.
    expect(ByteData.sublistView(png, 8, 12).getUint32(0), 13);
    expect(latin1.decode(png.sublist(37, 41)), 'IDAT');
    final int idatLen = ByteData.sublistView(png, 33, 37).getUint32(0);
    final Uint8List inflated = Uint8List.fromList(
      ZLibDecoder().convert(png.sublist(41, 41 + idatLen)),
    );
    // Две строки: байт фильтра + три пикселя.
    expect(inflated, <int>[0, 1, 2, 3, 0, 4, 5, 6]);
  });

  test('сборщик отдаёт сцену и киноленту, а формат без яркости — нет', () {
    final EvidenceCollector e = EvidenceCollector();
    for (int i = 0; i < 20; i++) {
      e.onFrame(
        yuvFrame(i, luma: i.isEven ? 40 : 200),
        roi: RoiLayout.defaults,
      );
    }
    e.onEvent(
      HitEvent(
        eventId: '1',
        lampId: HitEvent.whiteLampId,
        color: HitColor.white,
        detectedAt: DateTime.fromMillisecondsSinceEpoch(1200),
        sequenceNumber: 1,
        sessionId: 's',
      ),
    );
    final Map<String, Uint8List> images = e.buildImages();
    expect(images.keys, containsAll(<String>['scene.png', 'events.png']));
    expect(images['scene.png']!.sublist(1, 4), utf8.encode('PNG'));
    expect(e.describe(images), contains('киноленты: 1 из 1 событий'));

    final EvidenceCollector noPlane = EvidenceCollector();
    noPlane.onFrame(
      RawLampFrame(
        receivedAt: DateTime.fromMillisecondsSinceEpoch(0),
        width: 64,
        height: 48,
        format: PixelFormatKind.unsupported,
      ),
    );
    expect(noPlane.unsupported, isTrue);
    expect(noPlane.buildImages(), isEmpty);
  });

  test('потолок байтов соблюдён: что не влезло — не едет', () {
    final EvidenceCollector e = EvidenceCollector(
      maxStrips: 3,
      maxImageBytes: 4096,
    );
    for (int i = 0; i < 30; i++) {
      e.onFrame(yuvFrame(i, luma: i * 3 % 250));
    }
    for (int n = 0; n < 10; n++) {
      e.onEvent(
        HitEvent(
          eventId: '$n',
          lampId: HitEvent.whiteLampId,
          color: HitColor.white,
          detectedAt: DateTime.fromMillisecondsSinceEpoch(2000 + n * 66),
          sequenceNumber: n,
          sessionId: 's',
        ),
      );
    }
    final Map<String, Uint8List> images = e.buildImages();
    // Лента собирается ровно в потолок, сколько бы событий ни было.
    expect(e.stripCount, 3);
    expect(e.eventsTotal, 10);
    // письмо не может раздуться: вложения либо в лимите, либо их нет
    expect(
      images.values.fold(0, (int s, Uint8List b) => s + b.length),
      lessThanOrEqualTo(4096),
    );

    final EvidenceCollector tight = EvidenceCollector(maxImageBytes: 1);
    tight.onFrame(yuvFrame(0));
    tight.onEvent(
      HitEvent(
        eventId: 'x',
        lampId: HitEvent.whiteLampId,
        color: HitColor.white,
        detectedAt: DateTime.fromMillisecondsSinceEpoch(100),
        sequenceNumber: 1,
        sessionId: 's',
      ),
    );
    expect(tight.buildImages(), isEmpty);
    expect(tight.describe(<String, Uint8List>{}), contains('не влезли'));
  });

  test('горение обеих рамок считается кадрами и миллисекундами', () {
    final DiagnosticsCollector d = DiagnosticsCollector();
    final DateTime t0 = DateTime.fromMillisecondsSinceEpoch(0);
    for (int i = 0; i < 3; i++) {
      d.onFrameProcessed(
        timestamp: t0.add(Duration(milliseconds: i * 100)),
        whiteAmplitude: 1,
        redAmplitude: 1,
        whiteLit: true,
        redLit: true,
      );
    }
    d.onFrameProcessed(
      timestamp: t0.add(const Duration(milliseconds: 300)),
      whiteAmplitude: 1,
      redAmplitude: 0,
      whiteLit: true,
      redLit: false,
    );
    expect(d.snapshot.bothLitFrames, 3);
    // Эпизод закрылся на первом кадре, где красной уже нет: 0 → 300 мс.
    expect(d.snapshot.bothLitMs, 300);
    expect(d.snapshot.maxBothLitMs, 300);
  });

  test('бинарное вложение доходит до ящика и досылается байтами', () async {
    final Uint8List png = encodePng(
      width: 2,
      height: 1,
      channels: 1,
      pixels: Uint8List.fromList(<int>[7, 9]),
    );
    final RunPackage pkg = assembleRunPackage(
      runId: 'r1',
      subject: 'тема',
      body: 'тело',
      textFiles: <String, String>{'features.csv': 'a,b\n'},
      binaryFiles: <String, List<int>>{'events.png': png},
    );
    expect(pkg.attachments.last.contentType, 'image/png');
    expect(pkg.attachments.last.bytes, png);

    final Directory dir = Directory.systemTemp.createTempSync('lamp_queue');
    addTearDown(() => dir.deleteSync(recursive: true));
    List<int>? sent;
    final RunMailer mailer = RunMailer(
      directory: dir,
      config: const MailConfig(host: 'x', user: 'u', password: 'p'),
      send: (MailConfig c, RunPackage p) async {
        sent = p.attachments.last.bytes;
      },
    );
    expect(await mailer.submit(pkg), isTrue);
    expect(sent, png);
  });
}
