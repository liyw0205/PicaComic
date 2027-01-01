import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/image_manager.dart';
import 'package:pica_comic/network/image_url.dart';

void main() {
  group('normalizeImageUrl', () {
    test('repairs the double-slash host written by older builds', () {
      expect(
        normalizeImageUrl('https:////t4.qy0.ru/data/t/4216/82/a.webp'),
        'https://t4.qy0.ru/data/t/4216/82/a.webp',
      );
      expect(
        normalizeImageUrl('http:////img.example.test/a.png'),
        'http://img.example.test/a.png',
      );
    });

    test('promotes a protocol-relative address', () {
      expect(
        normalizeImageUrl('//t4.qy0.ru/data/t/4216/77/b.webp'),
        'https://t4.qy0.ru/data/t/4216/77/b.webp',
      );
    });

    test('unescapes JavaScript string literals', () {
      expect(
        normalizeImageUrl(r'\/\/t4.qy0.ru\/data\/t\/4216\/82\/a.webp'),
        'https://t4.qy0.ru/data/t/4216/82/a.webp',
      );
    });

    test('leaves valid addresses alone', () {
      for (final url in [
        'https://ehgt.org/w/02/920/99144.webp',
        'https://t.nhentai.net/galleries/4443801/thumb.webp',
        'data:image/png;base64,iVBORw0KGgo=',
        'local-library://cover/42',
      ]) {
        expect(normalizeImageUrl(url), url);
      }
      expect(normalizeImageUrl(''), '');
    });
  });

  test('thumbnail failures still reach an active listener', () async {
    // The guard for cancelled image loads must not swallow a real failure that
    // a live listener still needs in order to show a placeholder.
    final source = StreamController<int>();
    final errors = <Object>[];
    final subscription =
        ImageManager.withTaskOwner(source.stream, Object())
            .listen((_) {}, onError: errors.add);
    source.addError(StateError('thumbnail failure'));
    await pumpEventQueue();
    expect(errors, hasLength(1));
    await subscription.cancel();
    await source.close();
  });
}
