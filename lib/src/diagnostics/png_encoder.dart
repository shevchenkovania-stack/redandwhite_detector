/// PNG, собранный вручную — единственная причина его существования в том, что
/// доказательство прогона должно ехать в письме, а тащить ради этого плагин
/// кодирования изображений в пакет, который живёт на чистых числах кадра,
/// значит сделать зависимость из мелочи.
///
/// Поддержаны ровно два формата, какие нужны снимкам: оттенки серого
/// (`colorType 0`) и цвет (`colorType 2`), битовая глубина 8, без интерлейса и
/// без фильтров строк. Такого хватает для кадра с камеры, и любой просмотрщик
/// открывает файл так же, как собранный библиотекой.
library;

import 'dart:io' show ZLibEncoder;
import 'dart:typed_data';

/// Собирает PNG из плотных пиксельных байтов.
///
/// [channels] — 1 (серый) или 3 (RGB), [pixels] — ровно `width * height *
/// channels` байтов, строки подряд, без выравнивания.
Uint8List encodePng({
  required int width,
  required int height,
  required int channels,
  required Uint8List pixels,
}) {
  if (channels != 1 && channels != 3) {
    throw ArgumentError.value(channels, 'channels', 'PNG умеет 1 или 3 канала');
  }
  final int rowBytes = width * channels;
  if (pixels.length != rowBytes * height) {
    throw ArgumentError(
      'PNG: пикселей ${pixels.length}, а должно быть ${rowBytes * height}',
    );
  }
  final int colorType = channels == 1 ? 0 : 2;

  // Сканлайн в PNG обязан начинаться с байта фильтра; 0 = «как есть».
  final Uint8List raw = Uint8List(height * (rowBytes + 1));
  for (int y = 0; y < height; y++) {
    final int dst = y * (rowBytes + 1);
    raw[dst] = 0;
    raw.setRange(dst + 1, dst + 1 + rowBytes, pixels, y * rowBytes);
  }
  final Uint8List idat = Uint8List.fromList(ZLibEncoder(level: 6).convert(raw));

  final BytesBuilder out = BytesBuilder(copy: false)
    ..add(_signature)
    ..add(_chunk('IHDR', _ihdr(width, height, colorType)))
    ..add(_chunk('IDAT', idat))
    ..add(_chunk('IEND', Uint8List(0)));
  return out.takeBytes();
}

Uint8List _ihdr(int width, int height, int colorType) {
  final Uint8List d = Uint8List(13);
  d.buffer.asByteData()
    ..setUint32(0, width)
    ..setUint32(4, height);
  d[8] = 8; // битовая глубина
  d[9] = colorType;
  // 10..12: compression method, filter method, interlace — везде ноль.
  return d;
}

const List<int> _signature = <int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
];

/// length + type + data + crc(type и data вместе), как требует RFC 2083.
Uint8List _chunk(String type, Uint8List data) {
  final BytesBuilder body = BytesBuilder(copy: false)
    ..add(_be32(data.length))
    ..add(type.codeUnits)
    ..add(data);
  final List<int> payload = body.takeBytes();
  final BytesBuilder out = BytesBuilder(copy: false)
    ..add(payload)
    ..add(_be32(_crc32(payload)));
  return out.takeBytes();
}

Uint8List _be32(int value) =>
    (ByteData(4)..setUint32(0, value)).buffer.asUint8List();

/// Таблица CRC считается один раз на процесс: снимков в прогоне десятки, а
/// пересобирать 256 значений под каждый чанк незачем.
final Uint32List _crcTable = _buildCrcTable();

Uint32List _buildCrcTable() {
  final Uint32List table = Uint32List(256);
  for (int i = 0; i < 256; i++) {
    int c = i;
    for (int k = 0; k < 8; k++) {
      c = (c & 1) == 1 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
    }
    table[i] = c;
  }
  return table;
}

int _crc32(List<int> bytes) {
  int crc = 0xFFFFFFFF;
  for (final int b in bytes) {
    crc = _crcTable[(crc ^ b) & 0xFF] ^ (crc >> 8);
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}
