import 'dart:typed_data';

// A bounded SFNT directory for storage tests with an injected font loader.
Uint8List interfaceFontFixture([int variation = 0]) {
  const tables = {
    'head': 54,
    'hhea': 36,
    'maxp': 6,
    'cmap': 4,
    'hmtx': 4,
    'glyf': 4,
    'loca': 4
  };
  final directoryEnd = 12 + tables.length * 16;
  final bytes =
      Uint8List(directoryEnd + tables.values.fold(0, (a, b) => a + b));
  final data = ByteData.sublistView(bytes);
  data.setUint32(0, 0x00010000);
  data.setUint16(4, tables.length);
  var offset = directoryEnd;
  var entry = 12;
  for (final table in tables.entries) {
    bytes.setRange(entry, entry + 4, table.key.codeUnits);
    data.setUint32(entry + 8, offset);
    data.setUint32(entry + 12, table.value);
    entry += 16;
    offset += table.value;
  }
  bytes[bytes.length - 1] = variation;
  return bytes;
}
