import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/comic_source/comic_source.dart';
import 'package:pica_comic/network/res.dart';

void main() {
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

  test('non-password accounts never invoke password relogin', () async {
    for (final account in [
      null,
      'web',
      <String>[],
      ['name'],
      [1, 'password']
    ]) {
      final source = ComicSource.named(
        name: 'HT fixture',
        key: 'htmanga',
        filePath: 'built-in',
        account: AccountConfig.named(
          login: (_, __) async => throw StateError('must not run'),
          logout: () {},
        ),
      )..data['account'] = account;
      expect(await source.reLogin(), isFalse, reason: '$account');
    }
  });
}
