import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/saver/saver_song_artwork.dart';

void main() {
  group('saverArtworkDisplayUri', () {
    test('播放页高清档把酷狗 stdmusic 缩略图升到 1440，列表档保持原地址', () {
      const raw =
          'http://imge.kugou.com/stdmusic/400/20260101/cover-abc.jpg';
      expect(
        saverArtworkDisplayUri(raw, highResolution: true),
        'http://imge.kugou.com/stdmusic/1440/20260101/cover-abc.jpg',
      );
      expect(saverArtworkDisplayUri(raw), raw);
    });

    test('https 与 imgessl 域名同样支持升级', () {
      expect(
        saverArtworkDisplayUri(
          'https://imgessl.kugou.com/stdmusic/240/20260101/cover.jpg',
          highResolution: true,
        ),
        'https://imgessl.kugou.com/stdmusic/1440/20260101/cover.jpg',
      );
    });

    test('已是高清、非 stdmusic、其它域名、本地路径和空值保持原样或返回 null', () {
      for (final raw in [
        'http://imge.kugou.com/stdmusic/1440/cover.jpg',
        'http://imge.kugou.com/stdmusic/4000/cover.jpg',
        'http://imge.kugou.com/kugouicon/165/avatar.jpg',
        'http://imge.kugou.com/stdmusic/cover.jpg',
        'https://cdn.example/stdmusic/400/cover.jpg',
        'file:///storage/emulated/0/Music/cover.jpg',
      ]) {
        expect(
          saverArtworkDisplayUri(raw, highResolution: true),
          raw,
          reason: raw,
        );
      }
      expect(saverArtworkDisplayUri(null, highResolution: true), isNull);
      expect(saverArtworkDisplayUri('   ', highResolution: true), isNull);
    });
  });
}
