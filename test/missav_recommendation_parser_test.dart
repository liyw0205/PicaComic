import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/missav/parser.dart';

void main() {
  test('placeholder alpine card hrefs are ignored and bad duration dropped', () {
    final page = '''
      <div class="grid">
        <div class="group">
          <div class="thumbnail group">
            <a href="/cn/undefined"><img src="https://d.surrit.com/a.jpg" alt=""><span class="duration">NaN:NaN</span></a>
          </div>
          <a x-text="item.full_title" href="/cn/undefined">UNDEFINED</a>
        </div>
        <div class="group">
          <div class="thumbnail group">
            <a href="/cn/ssis-698"><img src="https://d.surrit.com/b.jpg" alt=""><span class="duration">2:46:01</span></a>
          </div>
          <a href="/cn/ssis-698" x-text="item.full_title">Real title</a>
        </div>
      </div>
    ''';
    final videos = MissAvParser.videoList(page);
    print('videos=${videos.map((v) => '${v.id}:${v.duration}:${v.title}').toList()}');
    expect(videos.length, 1);
    expect(videos.single.id, 'ssis-698');
    expect(videos.single.duration, '2:46:01');
  });
}
