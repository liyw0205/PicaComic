import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/update.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ReleaseAdapter implements HttpClientAdapter {
  _ReleaseAdapter(this.payload);

  final Object payload;
  Uri? lastRequest;

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    lastRequest = options.uri;
    return ResponseBody.fromBytes(
      utf8.encode(jsonEncode(payload)),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  test('compares numeric version components without dynamic type errors', () {
    expect(compareSemVer('4.2.18', '4.2.17'), isTrue);
    expect(compareSemVer('4.3.0', '4.20.0'), isFalse);
    expect(compareSemVer('4.2.17', '4.2.17'), isFalse);
  });

  test('release versions sort after prereleases and invalid tags are ignored',
      () {
    expect(compareSemVer('4.2.17', '4.2.17-beta.1'), isTrue);
    expect(compareSemVer('4.2.17-beta.1', '4.2.17'), isFalse);
    expect(compareSemVer('not-a-version', '4.2.17'), isFalse);
    expect(compareSemVer('v4.2.18+4218', '4.2.17+4217'), isTrue);
  });

  test('prerelease identifiers use SemVer ordering', () {
    expect(compareSemVer('4.2.17-beta.10', '4.2.17-beta.2'), isTrue);
    expect(compareSemVer('4.2.17-beta.2', '4.2.17-beta.10'), isFalse);
    expect(compareSemVer('4.2.17-1', '4.2.17-alpha'), isFalse);
    expect(compareSemVer('4.2.17-alpha', '4.2.17-1'), isTrue);
    expect(compareSemVer('4.2.17+build.10', '4.2.17+build.2'), isFalse);
    expect(compareSemVer('01.0.0', '1.0.0'), isFalse);
    expect(
      compareSemVer('1.0.0-alpha.999999999999999999999999', '1.0.0-alpha.2'),
      isTrue,
    );
    expect(
      compareSemVer('999999999999999999999.0.0', '1.0.0'),
      isTrue,
    );
    expect(compareSemVer('1.0.0-alpha.01', '1.0.0-alpha.1'), isFalse);
  });

  test('release with a null body remains a valid update response', () async {
    final dio = Dio()
      ..httpClientAdapter = _ReleaseAdapter({
        'tag_name': 'v4.2.18',
        'body': null,
      });
    addTearDown(() => dio.close(force: true));

    expect(await getLatestVersion(client: dio), '4.2.18');
    expect(await getUpdatesInfo(), '');
  });

  test('release notes longer than five lines are preserved', () async {
    const notes = 'one\ntwo\nthree\nfour\nfive\nsix\nseven';
    final dio = Dio()
      ..httpClientAdapter = _ReleaseAdapter({
        'tag_name': 'v4.2.19',
        'body': notes,
      });
    addTearDown(() => dio.close(force: true));

    expect(await getLatestVersion(client: dio), '4.2.19');
    expect(await getUpdatesInfo(), notes);
  });

  test('history pages use this fork and skip drafts and malformed tags',
      () async {
    final adapter = _ReleaseAdapter([
      {'tag_name': 'v4.3.95', 'draft': true},
      {'tag_name': '../other'},
      for (var i = 1; i <= 18; i++) {'tag_name': 'v4.3.$i', 'body': 'notes $i'},
    ]);
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(() => dio.close(force: true));
    final page = await releaseHistory(2, client: dio);
    expect(adapter.lastRequest?.path, '/repos/$updateRepository/releases');
    expect(adapter.lastRequest?.queryParameters['page'], '2');
    expect(page.more, isTrue);
    expect(page.releases.length, 18);
    expect(page.releases.last.notes, 'notes 18');
  });

  test('failed update checks can retry while completed checks are throttled',
      () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final now = DateTime(2026, 11, 22, 12);
    var attempts = 0;

    Future<bool?> check() async {
      attempts++;
      return attempts == 1 ? null : false;
    }

    expect(
      await checkUpdateWithThrottle(preferences, check, clock: () => now),
      isNull,
    );
    expect(preferences.getInt('lastCheckUpdate'), isNull);

    expect(
      await checkUpdateWithThrottle(preferences, check, clock: () => now),
      isFalse,
    );
    expect(preferences.getInt('lastCheckUpdate'), now.millisecondsSinceEpoch);

    expect(
      await checkUpdateWithThrottle(preferences, check, clock: () => now),
      isNull,
    );
    expect(attempts, 2);
  });
}
