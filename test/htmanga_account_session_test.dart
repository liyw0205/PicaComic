import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/res.dart';

void main() {
  test('a web session never invokes password relogin', () async {
    var calls = 0;
    final source = ComicSource.named(
      name: 'HT fixture',
      key: 'htmanga',
      filePath: 'built-in',
      account: AccountConfig.named(
        login: (_, __) async {
          calls++;
          return const Res(true);
        },
        logout: () {},
      ),
    )..data['account'] = 'web';

    expect(await source.reLogin(), isFalse);
    expect(calls, 0);
  });

  test('a saved password session preserves relogin', () async {
    var calls = 0;
    final source = ComicSource.named(
      name: 'HT fixture',
      key: 'htmanga',
      filePath: 'built-in',
      account: AccountConfig.named(
        login: (account, password) async {
          expect([account, password], ['old', 'password']);
          calls++;
          return const Res(true);
        },
        logout: () {},
      ),
    )..data['account'] = ['old', 'password'];
    expect(await source.reLogin(), isTrue);
    expect(calls, 1);
  });

  for (final account in [
    null,
    'web',
    <String>[],
    ['name'],
    [1, 'password']
  ]) {
    test('malformed or non-password account does not relogin: $account',
        () async {
      final source = ComicSource.named(
        name: 'HT fixture',
        key: 'htmanga',
        filePath: 'built-in',
        account: AccountConfig.named(
          login: (_, __) async => throw StateError('must not run'),
          logout: () {},
        ),
      )..data['account'] = account;
      expect(await source.reLogin(), isFalse);
    });
  }
}
