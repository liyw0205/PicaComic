import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/page_translation/page_translation.dart';
import 'package:pica_comic/foundation/page_translation/translation_glossary.dart';

void main() {
  test('glossary revisions are canonical and immutable snapshots', () {
    final values = {'b': '乙', 'a': '甲'};
    final glossary = TranslationGlossary(values);
    expect(
        glossary.revision, TranslationGlossary({'a': '甲', 'b': '乙'}).revision);
    values['a'] = 'changed';
    expect(glossary.terms['a'], '甲');
    expect(() => glossary.terms['c'] = '丙', throwsUnsupportedError);
    expect(glossary.relevant(['b+c']), {'b': '乙'});
  });
  test(
      'term protection prefers longer matches and never reprocesses replacements',
      () {
    final glossary = TranslationGlossary(
        {'Alice Smith': '爱丽丝', 'Alice': 'Alice Smith', 'a.b': r'$value'});
    final input = glossary.protect('Alice Smith met Alice a.b');
    expect(input.text, isNot(contains('Alice')));
    expect(input.restore(input.text), r'爱丽丝 met Alice Smith $value');
    expect(() => input.restore('tokens removed'), throwsFormatException);
    expect(() => input.restore('${input.text} ${input.text}'),
        throwsFormatException);
    final collision = glossary.protect('__PICA_TERM_0__ Alice');
    expect(collision.restore(collision.text), '__PICA_TERM_0__ Alice Smith');
  });
  test('empty, wrong and excessive glossary fields are rejected', () {
    for (final value in [
      [],
      {'a': 1},
      {'': 'x'},
      {'a': ''},
      {'a' * 201: 'b'},
      {for (var i = 0; i < 201; i++) '$i': 'term'}
    ]) {
      expect(() => TranslationGlossary.fromJson(value), throwsFormatException);
    }
    expect(TranslationGlossary.fromJson(null).terms, isEmpty);
  });
  test('glossaries persist and isolate source, book and target language',
      () async {
    final root = await Directory.systemTemp.createTemp('pica-glossary-');
    addTearDown(() => root.delete(recursive: true));
    final path = '${root.path}/db';
    var library = PageTranslation(path, (_) => fail('no OCR'));
    final first = TranslationGlossary({'name': '名字'});
    library.saveGlossary('a', '1', '简体中文', first);
    library.saveGlossary(
        'a', '1', 'English', TranslationGlossary({'name': 'Name'}));
    library.saveGlossary('b', '1', '简体中文', TranslationGlossary({'name': '姓名'}));
    library.close();
    library = PageTranslation(path, (_) => fail('no OCR'));
    addTearDown(library.close);
    expect(library.glossary('a', '1', '简体中文').revision, first.revision);
    expect(library.glossary('a', '2', '简体中文').terms, isEmpty);
    library.saveGlossary('a', '1', '简体中文', TranslationGlossary({}));
    expect(library.glossary('a', '1', '简体中文').terms, isEmpty);
    expect(library.glossary('a', '1', 'English').terms, {'name': 'Name'});
    expect(library.glossary('b', '1', '简体中文').terms, {'name': '姓名'});
  });
}
