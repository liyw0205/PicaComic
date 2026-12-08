import 'dart:ffi';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/page_translation/ort.dart';
import 'package:pica_comic/pages/reader/comic_reading_page.dart';

void main() {
  for (final abi in Abi.values) {
    test('translation availability for $abi follows validated ABI coverage',
        () {
      expect(OrtRuntime.supportsTranslation(abi),
          abi == Abi.androidArm64 || abi == Abi.linuxX64);
    });
  }
  test('reader tasks and restoration use the shared runtime capability', () {
    expect(ReaderTranslationTasks.available,
        OrtRuntime.supportsTranslation(Abi.current()));
  });
}
