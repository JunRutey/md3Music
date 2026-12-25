import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/services/saver_audio_metadata.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/services/kugou_api/kugou_models.dart';
import 'package:md3music/services/kugou_api/lyric_lookup_result.dart';

Uint8List _jpegBytes() => Uint8List.fromList(<int>[
  0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4, 5,
]);

Uint8List _pngBytes() => Uint8List.fromList(<int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4,
]);

Song _song({
  String id = 'hash-1',
  String title = '晴天.mp3',
  String artist = '周杰伦',
  String album = '叶惠美',
  Duration duration = const Duration(minutes: 4, seconds: 29),
  String? artworkUri,
  String? albumId,
  String? albumAudioId = 'album-audio-1',
}) {
  return Song(
    id: id,
    title: title,
    artist: artist,
    album: album,
    duration: duration,
    artworkUri: artworkUri,
    albumId: albumId,
    albumAudioId: albumAudioId,
    isOnline: true,
  );
}

Future<LyricLookupResult> _found(KugouLyric lyric) async =>
    LyricLookupResult.found(lyric);

void main() {
  group('saverAudioCoverUri', () {
    test('酷狗 stdmusic 缩略图升到 1440，https 与 imgessl 域名同样生效', () {
      expect(
        saverAudioCoverUri(
          'http://imge.kugou.com/stdmusic/400/20260101/cover-abc.jpg',
        ),
        'http://imge.kugou.com/stdmusic/1440/20260101/cover-abc.jpg',
      );
      expect(
        saverAudioCoverUri(
          'https://imgessl.kugou.com/stdmusic/240/20260101/cover.jpg',
        ),
        'https://imgessl.kugou.com/stdmusic/1440/20260101/cover.jpg',
      );
      expect(
        saverAudioCoverUri(
          '  http://imge.kugou.com/stdmusic/480/a/b.png  ',
        ),
        'http://imge.kugou.com/stdmusic/1440/a/b.png',
      );
    });

    test('已高清/更高档/非 stdmusic/非数字档位/其它域名/本地 URI 原样，空值返回 null', () {
      for (final raw in <String>[
        'http://imge.kugou.com/stdmusic/1440/cover.jpg',
        'http://imge.kugou.com/stdmusic/4000/cover.jpg',
        'http://imge.kugou.com/stdmusic/cover.jpg',
        'http://imge.kugou.com/stdmusic/abc/cover.jpg',
        'http://imge.kugou.com/kugouicon/165/avatar.jpg',
        'https://cdn.example/stdmusic/400/cover.jpg',
        'https://example.test/cover.jpg',
        'file:///storage/emulated/0/Music/cover.jpg',
      ]) {
        expect(saverAudioCoverUri(raw), raw, reason: raw);
      }
      expect(saverAudioCoverUri(null), isNull);
      expect(saverAudioCoverUri('   \t'), isNull);
    });
  });

  group('SaverAudioMetadataResolver', () {
    test('标题剥离扩展名，映射歌手/专辑/专辑歌手，优先 LRC，封面升级并识别 PNG', () async {
      const lrc = '[00:01.00]故事的小黄花\n[00:05.00]从出生那年就飘着';
      final seenSongs = <Song>[];
      final requestedUrls = <String>[];
      final cover = _pngBytes();
      final resolver = SaverAudioMetadataResolver(
        lyricLoader: (song) async {
          seenSongs.add(song);
          return _found(
            const KugouLyric(
              // 模拟原始 content 是酷狗编码串；有 decodedContent 时必须优先用它。
              content: 'aGVsbG86ZW5jb2RlZC1jb250ZW50',
              decodedContent: lrc,
              decodedKrcContent: '[1000,2000]<0,500,0>故<500,500,0>事',
              translatedContent: '[00:01.00]translated-line',
            ),
          );
        },
        coverFetcher: (url) async {
          requestedUrls.add(url);
          return cover;
        },
      );
      const rawCover =
          'http://imge.kugou.com/stdmusic/400/20260101/cover-abc.jpg';
      final song = _song(
        title: '晴天.mp3',
        artworkUri: rawCover,
        duration: const Duration(minutes: 4, seconds: 29),
      );

      final resolved = await resolver.resolve(song);

      expect(seenSongs, hasLength(1));
      expect(seenSongs.single.id, 'hash-1');
      expect(seenSongs.single.displayName, '晴天');
      expect(seenSongs.single.duration.inMilliseconds, 269000);
      expect(resolved.metadata.title, '晴天');
      expect(resolved.metadata.artist, '周杰伦');
      expect(resolved.metadata.album, '叶惠美');
      expect(resolved.metadata.albumArtist, '周杰伦');
      expect(resolved.metadata.lyrics, lrc);
      expect(resolved.hasLyrics, isTrue);
      expect(resolved.lyricStatus, LyricLookupStatus.found);
      expect(resolved.lyricError, isNull);
      // 翻译只做诊断保留，不直接拼进 LRC。
      expect(resolved.hasTranslation, isTrue);
      expect(resolved.metadata.lyrics, isNot(contains('translated-line')));

      expect(requestedUrls, <String>[
        'http://imge.kugou.com/stdmusic/1440/20260101/cover-abc.jpg',
      ]);
      expect(resolved.metadata.coverBytes, cover);
      expect(resolved.metadata.coverMime, 'image/png');
      expect(resolved.hasCover, isTrue);
      expect(resolved.coverError, isNull);
      expect(resolved.coverSource, 'song');
      expect(
        resolved.coverUrl,
        'http://imge.kugou.com/stdmusic/1440/20260101/cover-abc.jpg',
      );
    });

    test('只有 KRC 明文时用 KrcParser 转字级 LRC，不嵌入 <ms,dur> 标签', () async {
      const krc =
          '[ti:测试]\n[1000,2000]<0,500,0>你<500,500,0>好\n'
          '[3000,1500]<0,700,0>世<700,800,0>界';
      final resolver = SaverAudioMetadataResolver(
        lyricLoader: (_) async => _found(
          const KugouLyric(
            content: 'raw-encoded-content',
            decodedKrcContent: krc,
            translatedContent: '[00:01.000]你好',
          ),
        ),
        coverFetcher: (_) async => null,
      );

      final resolved = await resolver.resolve(_song());

      const expected =
          '[00:01.000]你[00:01.500]好\n[00:03.000]世[00:03.700]界';
      expect(resolved.metadata.lyrics, expected);
      expect(resolved.hasLyrics, isTrue);
      expect(resolved.metadata.lyrics, isNot(contains('<')));
      expect(resolved.metadata.lyrics, isNot(contains('>')));
      expect(resolved.lyricStatus, LyricLookupStatus.found);
      expect(resolved.lyricError, isNull);
      expect(resolved.hasTranslation, isTrue);
      expect(resolved.hasCover, isFalse);
      expect(resolved.coverError, 'no-cover-url');
    });

    test('无歌词/结果不可嵌入不抛异常；原始 base64 content 或损坏 KRC 不会被嵌入', () async {
      const artwork = 'http://imge.kugou.com/stdmusic/400/cover.jpg';
      final notFound = await SaverAudioMetadataResolver(
        lyricLoader: (_) async => const LyricLookupResult.notFound(),
        coverFetcher: (_) async => null,
      ).resolve(_song(artworkUri: artwork));
      expect(notFound.hasLyrics, isFalse);
      expect(notFound.metadata.lyrics, isNull);
      expect(notFound.lyricStatus, LyricLookupStatus.notFound);
      expect(notFound.lyricError, isNull);
      expect(notFound.metadata.title, '晴天');
      expect(notFound.metadata.artist, '周杰伦');
      expect(notFound.hasCover, isFalse);
      expect(notFound.coverError, 'cover-download-failed');

      final encodedOnly = await SaverAudioMetadataResolver(
        lyricLoader: (_) async => _found(
          const KugouLyric(
            content: 'aGVsbG86ZW5jb2RlZC1jb250ZW50',
            decodedContent: '   ',
            decodedKrcContent: null,
          ),
        ),
        coverFetcher: (_) async => null,
      ).resolve(_song());
      expect(encodedOnly.hasLyrics, isFalse);
      expect(encodedOnly.metadata.lyrics, isNull);
      expect(encodedOnly.lyricStatus, LyricLookupStatus.found);
      expect(encodedOnly.lyricError, 'lyrics-empty-or-unsupported');

      final brokenKrc = await SaverAudioMetadataResolver(
        lyricLoader: (_) async => _found(
          const KugouLyric(
            content: '',
            decodedContent: null,
            decodedKrcContent: '<0,500,0>没有行时间戳',
          ),
        ),
        coverFetcher: (_) async => null,
      ).resolve(_song());
      expect(brokenKrc.hasLyrics, isFalse);
      expect(brokenKrc.metadata.lyrics, isNull);
      expect(brokenKrc.lyricError, 'lyrics-empty-or-unsupported');
      expect(brokenKrc.metadata.title, '晴天');
    });

    test('歌词加载抛异常不阻断：仍返回封面与其余元数据，状态为 transientFailure', () async {
      final cover = _jpegBytes();
      final resolver = SaverAudioMetadataResolver(
        lyricLoader: (_) async => throw Exception('lyric boom'),
        coverFetcher: (_) async => cover,
      );

      final resolved = await resolver.resolve(
        _song(artworkUri: 'http://imge.kugou.com/stdmusic/400/cover.jpg'),
      );

      expect(resolved.metadata.title, '晴天');
      expect(resolved.metadata.artist, '周杰伦');
      expect(resolved.metadata.album, '叶惠美');
      expect(resolved.metadata.albumArtist, '周杰伦');
      expect(resolved.metadata.lyrics, isNull);
      expect(resolved.hasLyrics, isFalse);
      expect(resolved.lyricStatus, LyricLookupStatus.transientFailure);
      expect(resolved.lyricError, contains('lyric boom'));
      expect(resolved.hasTranslation, isFalse);
      expect(resolved.hasCover, isTrue);
      expect(resolved.metadata.coverBytes, cover);
      expect(resolved.metadata.coverMime, 'image/jpeg');
      expect(resolved.coverError, isNull);
      expect(resolved.coverSource, 'song');
    });

    test('封面失败（抛异常/返回 null/非图片/超过上限/超时）仍返回歌词与其余标签', () async {
      Future<SaverResolvedAudioMetadata> resolveWith(
        Future<Uint8List?> Function(String url) fetcher,
      ) {
        final resolver = SaverAudioMetadataResolver(
          lyricLoader: (_) async => _found(
            const KugouLyric(content: '', decodedContent: '[00:01.00]歌词'),
          ),
          coverFetcher: fetcher,
          coverTimeout: const Duration(milliseconds: 50),
          maxCoverBytes: 16,
        );
        return resolver.resolve(
          _song(artworkUri: 'http://imge.kugou.com/stdmusic/400/cover.jpg'),
        );
      }

      final oversized = Uint8List.fromList(<int>[
        0xFF, 0xD8, 0xFF, 0xE0,
        ...List<int>.filled(20, 0),
      ]);
      final cases = <(String, Future<Uint8List?> Function(String), String)>[
        (
          '抛异常',
          (_) async => throw Exception('cover boom'),
          'cover-fetch-failed: Exception: cover boom',
        ),
        ('返回 null', (_) async => null, 'cover-download-failed'),
        (
          '空正文',
          (_) async => Uint8List(0),
          'cover-empty',
        ),
        (
          '非图片字节',
          (_) async => Uint8List.fromList(utf8.encode('not an image')),
          'cover-not-jpeg-or-png',
        ),
        ('超过大小上限', (_) async => oversized, 'cover-too-large'),
        (
          '超时',
          (_) => Completer<Uint8List?>().future,
          'cover-timeout',
        ),
      ];

      for (final item in cases) {
        final resolved = await resolveWith(item.$2);
        expect(resolved.hasCover, isFalse, reason: item.$1);
        expect(resolved.metadata.coverBytes, isNull, reason: item.$1);
        expect(resolved.metadata.coverMime, isNull, reason: item.$1);
        expect(resolved.coverError, item.$3, reason: item.$1);
        expect(resolved.coverSource, isNull, reason: item.$1);
        // 其余标签不受封面失败影响。
        expect(resolved.metadata.title, '晴天', reason: item.$1);
        expect(resolved.metadata.artist, '周杰伦', reason: item.$1);
        expect(resolved.metadata.album, '叶惠美', reason: item.$1);
        expect(resolved.metadata.albumArtist, '周杰伦', reason: item.$1);
        expect(resolved.metadata.lyrics, '[00:01.00]歌词', reason: item.$1);
        expect(resolved.hasLyrics, isTrue, reason: item.$1);
        expect(resolved.lyricError, isNull, reason: item.$1);
      }
    });

    test('artworkUri 为空时回退专辑详情封面并升级；有 artworkUri 时不请求专辑详情', () async {
      var detailCalls = 0;
      final requestedUrls = <String>[];
      final resolver = SaverAudioMetadataResolver(
        lyricLoader: (_) async => const LyricLookupResult.notFound(),
        albumDetailLoader: (albumId) async {
          detailCalls++;
          expect(albumId, 'album-123');
          return const KugouAlbumDetail(
            id: 'album-123',
            name: '叶惠美',
            coverUrl: 'http://imge.kugou.com/stdmusic/240/20260101/album.jpg',
          );
        },
        coverFetcher: (url) async {
          requestedUrls.add(url);
          return _jpegBytes();
        },
      );

      final resolved = await resolver.resolve(
        _song(artworkUri: '   ', albumId: 'album-123', title: '晴天.flac'),
      );
      expect(detailCalls, 1);
      expect(requestedUrls, <String>[
        'http://imge.kugou.com/stdmusic/1440/20260101/album.jpg',
      ]);
      expect(resolved.metadata.title, '晴天');
      expect(resolved.hasCover, isTrue);
      expect(resolved.metadata.coverBytes, _jpegBytes());
      expect(resolved.metadata.coverMime, 'image/jpeg');
      expect(resolved.coverError, isNull);
      expect(resolved.coverSource, 'album');
      expect(resolved.hasLyrics, isFalse);
      expect(resolved.lyricStatus, LyricLookupStatus.notFound);

      // 歌曲自己带封面时走歌曲封面，绝不额外请求专辑详情。
      detailCalls = 0;
      requestedUrls.clear();
      final direct = await resolver.resolve(
        _song(artworkUri: 'https://cdn.example/cover.jpg', albumId: 'album-123'),
      );
      expect(detailCalls, 0);
      expect(requestedUrls, <String>['https://cdn.example/cover.jpg']);
      expect(direct.coverSource, 'song');
      expect(direct.hasCover, isTrue);
    });

    test('专辑详情无封面或抛异常时仅记录 coverError，仍返回其余元数据', () async {
      var fetchCalls = 0;
      Future<Uint8List?> fetcher(String url) async {
        fetchCalls++;
        return _jpegBytes();
      }

      final noAlbumCover = await SaverAudioMetadataResolver(
        lyricLoader: (_) async => _found(
          const KugouLyric(content: '', decodedContent: '[00:01.00]歌词'),
        ),
        albumDetailLoader: (albumId) async =>
            KugouAlbumDetail(id: albumId, name: '没有封面的专辑'),
        coverFetcher: fetcher,
      ).resolve(_song(artworkUri: null, albumId: 'album-empty'));

      expect(fetchCalls, 0, reason: '没有封面 URL 时不应发起下载');
      expect(noAlbumCover.hasCover, isFalse);
      expect(noAlbumCover.coverError, 'album-cover-not-found');
      expect(noAlbumCover.metadata.coverBytes, isNull);
      expect(noAlbumCover.metadata.title, '晴天');
      expect(noAlbumCover.metadata.artist, '周杰伦');
      expect(noAlbumCover.metadata.lyrics, '[00:01.00]歌词');
      expect(noAlbumCover.hasLyrics, isTrue);
      expect(noAlbumCover.coverSource, isNull);

      final albumError = await SaverAudioMetadataResolver(
        lyricLoader: (_) async => _found(
          const KugouLyric(content: '', decodedContent: '[00:01.00]歌词'),
        ),
        albumDetailLoader: (_) async => throw Exception('album boom'),
        coverFetcher: fetcher,
      ).resolve(_song(artworkUri: null, albumId: 'album-error'));

      expect(fetchCalls, 0);
      expect(albumError.hasCover, isFalse);
      expect(albumError.coverError, contains('album boom'));
      expect(albumError.metadata.title, '晴天');
      expect(albumError.metadata.artist, '周杰伦');
      expect(albumError.metadata.lyrics, '[00:01.00]歌词');
      expect(albumError.hasLyrics, isTrue);
    });

    test('未知歌手/未知专辑占位符不写入标签；封面不可识别字节记录错误', () async {
      final resolver = SaverAudioMetadataResolver(
        lyricLoader: (_) async => _found(
          const KugouLyric(content: '', decodedContent: '[00:01.00]歌词'),
        ),
        coverFetcher: (_) async => Uint8List.fromList(utf8.encode('not image')),
      );

      final resolved = await resolver.resolve(
        _song(
          title: '未知歌曲.mp3',
          artist: kUnknownArtistPlaceholder,
          album: kUnknownAlbumPlaceholder,
          artworkUri: 'https://cdn.example/cover.jpg',
        ),
      );

      expect(resolved.metadata.title, '未知歌曲');
      expect(resolved.metadata.artist, isNull);
      expect(resolved.metadata.album, isNull);
      expect(resolved.metadata.albumArtist, isNull);
      expect(resolved.metadata.lyrics, '[00:01.00]歌词');
      expect(resolved.hasLyrics, isTrue);
      expect(resolved.hasCover, isFalse);
      expect(resolved.metadata.coverBytes, isNull);
      expect(resolved.metadata.coverMime, isNull);
      expect(resolved.coverError, 'cover-not-jpeg-or-png');
      expect(resolved.coverSource, isNull);
    });
  });
}
