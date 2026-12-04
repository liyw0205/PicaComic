import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/comic_source/comic_source.dart' as custom;
import 'package:pica_comic/foundation/comment_snapshots/adapters.dart';
import 'package:pica_comic/foundation/comment_snapshots/models.dart';
import 'package:pica_comic/network/eh_network/eh_models.dart' as eh;
import 'package:pica_comic/network/jm_network/jm_models.dart' as jm;
import 'package:pica_comic/network/nhentai_network/models.dart' as nh;
import 'package:pica_comic/network/picacg_network/models.dart' as pica;

void main() {
  SavedComment roundTrip(SavedComment comment) =>
      CommentSnapshotPage.decode(CommentSnapshotPage(1, [comment]).encode())
          .comments
          .single;

  test('custom display fields and reported reply count round trip unchanged',
      () {
    final saved = roundTrip(savedCustomComment(const custom.Comment(
        'Author', 'https://example.org/avatar', 'text', 'date', 12, 'thread')));
    expect(saved.userName, 'Author');
    expect(saved.content, 'text');
    expect(saved.id, 'thread');
    expect(saved.replyCount, 12);
    expect(saved.replies, isEmpty);
    expect(saved.avatar, 'https://example.org/avatar');
    expect(saved.time, 'date');
  });

  test('picacg display metadata excludes user and authentication state', () {
    final saved = roundTrip(savedPicacgComment(pica.Comment(
        'Author',
        'avatar',
        'private-user-id',
        9,
        'text',
        5,
        'comment',
        true,
        7,
        'frame',
        'slogan',
        '2026-12-03T12:00:00Z')));
    expect(saved.id, 'comment');
    expect(saved.replyCount, 5);
    expect(saved.level, 9);
    expect(saved.likes, 7);
    expect(saved.isLiked, isTrue);
    expect(saved.frame, 'frame');
    expect(saved.slogan, 'slogan');
    expect(saved.toJson(), isNot(contains('userId')));
    expect(saved.toJson().values, isNot(contains('private-user-id')));
  });

  test('jm nested loaded replies do not invent a total count', () {
    final saved = roundTrip(savedJmComment(
        jm.Comment('parent', 'avatar', 'Author', 'date', 'parent text', [
      jm.Comment('reply', 'child-avatar', 'Reply author', 'child-date',
          'reply text', [])
    ])));
    expect(saved.id, 'parent');
    expect(saved.replyCount, isNull);
    expect(saved.replies.single.id, 'reply');
    expect(saved.replies.single.content, 'reply text');
    expect(saved.replies.single.time, 'child-date');
  });

  test('jm rejects cyclic or excessively nested reply data before encoding',
      () {
    final cycle = jm.Comment('id', '', 'Author', '', 'text', []);
    cycle.reply.add(cycle);
    expect(() => savedJmComment(cycle), throwsFormatException);
  });

  test(
      'eh preserves display text and score without creating a reply capability',
      () {
    final saved = roundTrip(savedEhComment(
        eh.Comment('id', 'Author', '<p>text</p>', 'date', -3, false)));
    expect(saved.content, '<p>text</p>');
    expect(saved.score, -3);
    expect(saved.voteUp, isFalse);
    expect(saved.replyCount, isNull);
    expect(saved.replies, isEmpty);
    expect(saved.avatar, isNull);
  });

  test('nh uses UTC seconds and leaves unsupported reply IDs absent', () {
    final saved = roundTrip(savedNhentaiComment(
        nh.NhentaiComment('Author', 'avatar', 'text', 1700000000)));
    expect(saved.time, '2023-11-14T22:13:20.000Z');
    expect(saved.id, isNull);
    expect(saved.replyCount, isNull);
    expect(saved.replies, isEmpty);
  });
}
