import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/components/components.dart';

void main() {
  test('list covers decode at most twice the slot width', () {
    // A 3x phone panel must not decode every 170px card at 512px.
    expect(videoCoverDecodeWidth(170, 3), 384);
    expect(videoCoverDecodeWidth(170, 2), 384);
    expect(videoCoverDecodeWidth(320, 3), 640);
  });

  test('low density screens keep at least the slot size', () {
    expect(videoCoverDecodeWidth(170, 1), 192);
    expect(videoCoverDecodeWidth(64, 1), 64);
  });

  test('the cap never asks for fewer pixels than the slot needs', () {
    for (final slot in [48.0, 96.0, 170.0, 260.0, 420.0]) {
      for (final ratio in [1.0, 1.5, 2.0, 2.75, 3.5]) {
        expect(videoCoverDecodeWidth(slot, ratio)! >= slot, isTrue,
            reason: 'slot $slot at ${ratio}x');
      }
    }
  });

  test('unusable slots fall back to natural decoding', () {
    expect(videoCoverDecodeWidth(0, 3), isNull);
    expect(videoCoverDecodeWidth(-20, 3), isNull);
    expect(videoCoverDecodeWidth(170, 0), isNotNull);
  });
}
