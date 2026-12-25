import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../../data/models/song.dart';
import '../../services/kugou_api/kugou_api_client.dart';
import '../../services/kugou_api/kugou_models.dart';
import '../../services/kugou_api/lyric_lookup_result.dart';
import '../../widgets/apple_lyrics/parsers/krc_parser.dart';
import 'audio_tag_writer.dart';

/// 默认封面下载超时。
const Duration _kDefaultCoverTimeout = Duration(seconds: 15);

/// 默认允许的最大封面字节数（8 MiB）。
const int _kDefaultMaxCoverBytes = 8 * 1024 * 1024;

/// 外部注入的封面下载器返回 null 时使用的诊断码。
const String _coverDownloadFailedCode = 'cover-download-failed';

/// 与 `lib/saver/saver_song_artwork.dart` 中
/// `saverArtworkDisplayUri(raw, highResolution: true)` 等价的纯 Dart 规则：
///
/// - 仅把酷狗封面域名 `imge.kugou.com` / `imgessl.kugou.com` 的
///   `stdmusic/<size>/...` 缩略图档位升到 1440；
/// - 已有 1440 或更高、无尺寸段、非酷狗域名、非 http(s) URI 都原样返回；
/// - 空值/纯空白返回 null。
///
/// 复用而不是直接依赖该 UI 文件，避免 core 层引入 Flutter/cached_network_image
/// 耦合。该规则变更时应同步修改这里与 UI 文件。
String? saverAudioCoverUri(String? raw) {
  if (raw == null) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      !uri.hasScheme ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      (uri.host != 'imge.kugou.com' && uri.host != 'imgessl.kugou.com')) {
    return trimmed;
  }
  final segments = uri.pathSegments;
  final index = segments.indexOf('stdmusic');
  if (index < 0 || index + 1 >= segments.length) return trimmed;
  final size = int.tryParse(segments[index + 1]);
  if (size == null || size >= 1440) return trimmed;
  final upgraded = List<String>.of(segments);
  upgraded[index + 1] = '1440';
  return uri.replace(pathSegments: upgraded).toString();
}

/// [SaverAudioMetadataResolver.resolve] 的聚合结果。
///
/// 标签写入器只读取 [metadata]；其余字段用于日志、诊断与上层提示，不影响保存
/// 音频本身。封面或歌词获取失败时对应字段为 null，其余元数据照常返回，绝不
/// 因这些非关键字段阻断保存。
class SaverResolvedAudioMetadata {
  const SaverResolvedAudioMetadata({
    required this.metadata,
    required this.hasCover,
    required this.hasLyrics,
    required this.lyricStatus,
    this.lyricError,
    this.coverError,
    this.hasTranslation = false,
    this.coverSource,
    this.coverUrl,
  });

  /// 交给 [writeAudioTagsToFile] / [writeAudioTagsBytes] 的元数据快照。
  final AudioTagMetadata metadata;

  /// 是否拿到可嵌入的 JPEG/PNG 封面。
  final bool hasCover;

  /// [metadata.lyrics] 是否为非空、可直接嵌入的 LRC 文本。
  final bool hasLyrics;

  /// 歌词查询状态；歌词加载器抛异常时记为 `transientFailure`。
  final LyricLookupStatus lyricStatus;

  /// 歌词查询失败/结果不可用时的诊断信息；成功或无歌词（notFound）通常为 null。
  ///
  /// 可能的值：`lyric-loader-failed: ...`、`lyrics-empty-or-unsupported`。
  final String? lyricError;

  /// 封面获取失败时的诊断码；成功时为 null。
  ///
  /// 可能的值：`no-cover-url`、`album-cover-not-found`、
  /// `album-detail-failed: ...`、`cover-invalid-url`、`cover-timeout`、
  /// `cover-too-large`、`cover-http-<status>`、`cover-non-image-content`、
  /// `cover-empty`、`cover-not-jpeg-or-png`、`cover-network-error`、
  /// `cover-download-failed`、`cover-fetch-failed: ...`。
  final String? coverError;

  /// 歌词结果带翻译（translatedContent 非空）。
  ///
  /// 当前策略只把原文/LRC 写入标签以保证最大播放器兼容性；翻译不拼进 LRC。
  final bool hasTranslation;

  /// 实际使用的封面来源：`song`（歌曲 artworkUri）或 `album`（专辑详情回退）。
  final String? coverSource;

  /// 实际尝试下载的（已升级档位/回退后的）封面 URL；仅用于诊断。
  final String? coverUrl;
}

class _LyricResolution {
  const _LyricResolution({
    required this.status,
    this.lyrics,
    this.error,
    this.hasTranslation = false,
  });

  final LyricLookupStatus status;
  final String? lyrics;
  final String? error;
  final bool hasTranslation;
}

class _CoverResolution {
  const _CoverResolution({
    this.bytes,
    this.mime,
    this.error,
    this.url,
    this.source,
  });

  final Uint8List? bytes;
  final String? mime;
  final String? error;
  final String? url;
  final String? source;
}

class _CoverFetchException implements Exception {
  const _CoverFetchException(this.code);

  final String code;

  @override
  String toString() => '_CoverFetchException($code)';
}

final RegExp _krcWordTagPattern = RegExp(
  r'<(-?\d+),(-?\d+)(?:,-?\d+)?>',
);

final RegExp _krcLineTimestampPattern = RegExp(
  r'^\[(\d+),(\d+)\]',
  multiLine: true,
);

final RegExp _lrcTimestampPattern = RegExp(
  r'^\[\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?\]',
  multiLine: true,
);

final RegExp _lrcMetadataPattern = RegExp(
  r'^\[(?:ar|ti|al|by|offset):',
  multiLine: true,
  caseSensitive: false,
);

String? _trimToNull(String? value) {
  if (value == null) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

String _normalizeLyricNewlines(String text) {
  return text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').trim();
}

bool _looksLikeKrcPlaintext(String text) {
  return _krcWordTagPattern.hasMatch(text) ||
      _krcLineTimestampPattern.hasMatch(text);
}

bool _looksLikeTimedLyricsPlaintext(String text) {
  return _looksLikeKrcPlaintext(text) ||
      _lrcTimestampPattern.hasMatch(text) ||
      _lrcMetadataPattern.hasMatch(text);
}

/// 把一个候选文本转成可直接嵌入的 LRC：
///
/// - 普通 LRC 直接规范化换行；
/// - KRC 明文（`[start,dur]<offset,dur,0>字`）经 [KrcParser.toWordLevelLrc]
///   转成标准 `[mm:ss.xxx]` 行级/字级 LRC；
/// - 转换失败或结果仍带 KRC 字级标签时返回 null，绝不把原始 `<ms,dur>` 塞进
///   标签。
String? _embeddableLyricCandidate(String? raw) {
  final trimmed = raw?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  if (_looksLikeKrcPlaintext(trimmed)) {
    final converted = KrcParser.toWordLevelLrc(trimmed).trim();
    if (converted.isEmpty || _krcWordTagPattern.hasMatch(converted)) {
      return null;
    }
    // 转换后的字级 LRC 仍可能带尖括号以外的 KRC 行时间戳？不会：
    // toWordLevelLrc 只输出 `[mm:ss.xxx]`，这里再做一次防御性检查。
    if (_krcLineTimestampPattern.hasMatch(converted)) return null;
    return _normalizeLyricNewlines(converted);
  }
  return _normalizeLyricNewlines(trimmed);
}

/// 从酷狗歌词模型里选可嵌入的 LRC 文本。
///
/// 优先级：
/// 1. `displayLrcLyric`（decodedContent）的行级 LRC；
/// 2. `displayKrcLyric`（decodedKrcContent）经 KrcParser 转字级 LRC；
/// 3. 两个解码字段都缺失时，仅当 `content` 明显是 LRC/KRC 明文才使用
///    （避免把酷狗原始 base64/加密 content 当成歌词嵌入）。
///
/// `translatedContent` 不拼接：它通常是独立的整段 LRC，直接追加会被播放器当作
/// 另一份歌词/无时间行；诊断保留在 [SaverResolvedAudioMetadata.hasTranslation]。
String? _extractEmbeddableLyrics(KugouLyric lyric) {
  final fromLrc = _embeddableLyricCandidate(lyric.displayLrcLyric);
  if (fromLrc != null) return fromLrc;

  final fromKrc = _embeddableLyricCandidate(lyric.displayKrcLyric);
  if (fromKrc != null) return fromKrc;

  final noDecodedFields =
      _trimToNull(lyric.decodedContent) == null &&
      _trimToNull(lyric.decodedKrcContent) == null;
  if (noDecodedFields) {
    final rawContent = lyric.content.trim();
    if (rawContent.isNotEmpty && _looksLikeTimedLyricsPlaintext(rawContent)) {
      return _embeddableLyricCandidate(rawContent);
    }
  }
  return null;
}

String? _sniffCoverImageMime(Uint8List bytes) {
  if (bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF) {
    return 'image/jpeg';
  }
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0D &&
      bytes[5] == 0x0A &&
      bytes[6] == 0x1A &&
      bytes[7] == 0x0A) {
    return 'image/png';
  }
  return null;
}

/// 保存音频时的元数据聚合器：歌曲模型 → 标签文本 + 歌词 + 封面。
///
/// 默认行为：
/// - 歌词复用 [KugouApiClient.getLyricResult]，传入歌曲 hash、displayName、
///   时长毫秒与 albumAudioId；
/// - 歌曲 artworkUri 为空时，若 albumId 非空则用 [KugouApiClient.getAlbumDetail]
///   取 `KugouAlbumDetail.coverUrl` 作为封面回退；
/// - 封面下载用 dart:io [HttpClient]，15 秒超时、8 MiB 上限，只接受 image/*
///   响应与带 JPEG/PNG 魔数的内容；
/// - 歌词/封面任一失败只记录诊断，仍返回其余元数据。
///
/// 测试通过注入 [api] / [coverFetcher] / [lyricLoader] / [albumDetailLoader]
/// 避免真实网络；未传入的依赖在首次使用时才懒创建 [KugouApiClient] 单例。
class SaverAudioMetadataResolver {
  SaverAudioMetadataResolver({
    KugouApiClient? api,
    Future<Uint8List?> Function(String url)? coverFetcher,
    Future<LyricLookupResult> Function(Song song)? lyricLoader,
    Future<KugouAlbumDetail?> Function(String albumId)? albumDetailLoader,
    Duration coverTimeout = _kDefaultCoverTimeout,
    int maxCoverBytes = _kDefaultMaxCoverBytes,
  }) : _api = api,
       _coverFetcher = coverFetcher,
       _lyricLoader = lyricLoader,
       _albumDetailLoader = albumDetailLoader,
       _coverTimeout = coverTimeout,
       _maxCoverBytes = maxCoverBytes,
       assert(coverTimeout.inMicroseconds > 0),
       assert(maxCoverBytes > 0);

  final KugouApiClient? _api;
  final Future<Uint8List?> Function(String url)? _coverFetcher;
  final Future<LyricLookupResult> Function(Song song)? _lyricLoader;
  final Future<KugouAlbumDetail?> Function(String albumId)? _albumDetailLoader;
  final Duration _coverTimeout;
  final int _maxCoverBytes;

  /// 聚合一歌曲的标题、歌手、专辑、歌词与封面；不抛出网络/解析异常。
  Future<SaverResolvedAudioMetadata> resolve(Song song) async {
    final rawTitle = _trimToNull(song.displayName) ?? _trimToNull(song.title);
    final artist = isUnknownArtist(song.artist) ? '' : song.artist.trim();
    final album = isUnknownAlbum(song.album) ? '' : song.album.trim();

    // 歌词与封面互不依赖，并行获取；两个内部方法都完整捕获异常并返回结果对象。
    final lyricsFuture = _resolveLyrics(song);
    final coverFuture = _resolveCover(song);
    final lyric = await lyricsFuture;
    final cover = await coverFuture;

    final metadata = AudioTagMetadata(
      title: rawTitle,
      artist: artist.isEmpty ? null : artist,
      album: album.isEmpty ? null : album,
      albumArtist: artist.isEmpty ? null : artist,
      lyrics: lyric.lyrics,
      coverBytes: cover.bytes,
      coverMime: cover.mime,
    );
    return SaverResolvedAudioMetadata(
      metadata: metadata,
      hasCover: cover.bytes != null,
      hasLyrics: lyric.lyrics != null,
      lyricStatus: lyric.status,
      lyricError: lyric.error,
      coverError: cover.bytes != null ? null : (cover.error ?? _coverDownloadFailedCode),
      hasTranslation: lyric.hasTranslation,
      coverSource: cover.bytes != null ? cover.source : null,
      coverUrl: cover.url,
    );
  }

  Future<LyricLookupResult> _loadLyricResult(Song song) {
    final loader = _lyricLoader;
    if (loader != null) return loader(song);
    final api = _api ?? KugouApiClient();
    return api.getLyricResult(
      song.id,
      songName: song.displayName,
      durationMs: song.duration.inMilliseconds,
      albumAudioId: song.albumAudioId,
    );
  }

  Future<KugouAlbumDetail?> _loadAlbumDetail(String albumId) {
    final loader = _albumDetailLoader;
    if (loader != null) return loader(albumId);
    final api = _api ?? KugouApiClient();
    return api.getAlbumDetail(albumId);
  }

  Future<_LyricResolution> _resolveLyrics(Song song) async {
    try {
      final result = await _loadLyricResult(song);
      final lyric = result.lyric;
      if (result.status != LyricLookupStatus.found || lyric == null) {
        return _LyricResolution(
          status: result.status == LyricLookupStatus.found
              ? LyricLookupStatus.invalidData
              : result.status,
        );
      }
      // hasTranslation 是纯诊断：即使歌词正文不可嵌入也照样记录。
      final hasTranslation = _trimToNull(lyric.translatedContent) != null;
      final lyrics = _extractEmbeddableLyrics(lyric);
      if (lyrics == null) {
        return _LyricResolution(
          status: result.status,
          error: 'lyrics-empty-or-unsupported',
          hasTranslation: hasTranslation,
        );
      }
      return _LyricResolution(
        status: result.status,
        lyrics: lyrics,
        hasTranslation: hasTranslation,
      );
    } catch (e) {
      // 歌词是非关键增强项：网络/解析异常不能阻断保存。
      return _LyricResolution(
        status: LyricLookupStatus.transientFailure,
        error: 'lyric-loader-failed: $e',
      );
    }
  }

  Future<_CoverResolution> _resolveCover(Song song) async {
    try {
      var candidate = saverAudioCoverUri(song.artworkUri);
      var source = candidate == null ? null : 'song';
      String? sourceError;

      if (candidate == null) {
        final albumId = _trimToNull(song.albumId);
        if (albumId != null) {
          // 仅当歌曲封面为空才请求专辑详情，避免无谓的额外网络请求。
          try {
            final detail = await _loadAlbumDetail(albumId);
            final albumCover = saverAudioCoverUri(detail?.coverUrl);
            if (albumCover != null) {
              candidate = albumCover;
              source = 'album';
            } else {
              sourceError = 'album-cover-not-found';
            }
          } catch (e) {
            sourceError = 'album-detail-failed: $e';
          }
        } else {
          sourceError = 'no-cover-url';
        }
      }

      if (candidate == null) {
        return _CoverResolution(error: sourceError);
      }

      Uint8List? rawBytes;
      try {
        final fetcher = _coverFetcher ?? _fetchCoverOverHttp;
        rawBytes = await fetcher(candidate).timeout(_coverTimeout);
      } on _CoverFetchException catch (e) {
        return _CoverResolution(error: e.code, url: candidate, source: source);
      } on TimeoutException {
        return _CoverResolution(
          error: 'cover-timeout',
          url: candidate,
          source: source,
        );
      } catch (e) {
        return _CoverResolution(
          error: 'cover-fetch-failed: $e',
          url: candidate,
          source: source,
        );
      }

      if (rawBytes == null) {
        return _CoverResolution(
          error: _coverDownloadFailedCode,
          url: candidate,
          source: source,
        );
      }
      if (rawBytes.isEmpty) {
        return _CoverResolution(
          error: 'cover-empty',
          url: candidate,
          source: source,
        );
      }
      if (rawBytes.length > _maxCoverBytes) {
        return _CoverResolution(
          error: 'cover-too-large',
          url: candidate,
          source: source,
        );
      }
      final mime = _sniffCoverImageMime(rawBytes);
      if (mime == null) {
        return _CoverResolution(
          error: 'cover-not-jpeg-or-png',
          url: candidate,
          source: source,
        );
      }
      return _CoverResolution(
        // 拷贝为独立 Uint8List，避免下载器复用/修改缓冲区影响待写入的标签字节。
        bytes: Uint8List.fromList(rawBytes),
        mime: mime,
        url: candidate,
        source: source,
      );
    } catch (e) {
      return _CoverResolution(error: 'cover-resolve-failed: $e');
    }
  }

  /// 默认封面下载：dart:io 流式读取，连接与读取阶段各有超时，超过上限立即中止。
  Future<Uint8List?> _fetchCoverOverHttp(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !uri.hasScheme ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      throw const _CoverFetchException('cover-invalid-url');
    }
    final client = HttpClient()..connectionTimeout = _coverTimeout;
    try {
      final request = await client.getUrl(uri).timeout(_coverTimeout);
      request.followRedirects = true;
      request.maxRedirects = 5;
      request.headers.set(
        HttpHeaders.acceptHeader,
        'image/jpeg,image/png,image/*;q=0.8',
      );
      final response = await request.close().timeout(_coverTimeout);
      if (response.statusCode != HttpStatus.ok) {
        // 必须关闭响应流；force close client 在 finally 中完成，这里不读取错误页。
        throw _CoverFetchException('cover-http-${response.statusCode}');
      }
      final contentType = response.headers.contentType?.mimeType.toLowerCase();
      if (contentType != null && !contentType.startsWith('image/')) {
        throw const _CoverFetchException('cover-non-image-content');
      }
      if (response.contentLength > _maxCoverBytes) {
        throw const _CoverFetchException('cover-too-large');
      }
      final builder = BytesBuilder(copy: false);
      var total = 0;
      // 流式累计并在超限时立即抛错；await for 退出时会取消底层订阅。
      await for (final chunk in response.timeout(_coverTimeout)) {
        total += chunk.length;
        if (total > _maxCoverBytes) {
          throw const _CoverFetchException('cover-too-large');
        }
        builder.add(chunk);
      }
      if (total == 0) throw const _CoverFetchException('cover-empty');
      return builder.takeBytes();
    } on _CoverFetchException {
      rethrow;
    } on TimeoutException {
      throw const _CoverFetchException('cover-timeout');
    } on SocketException {
      throw const _CoverFetchException('cover-network-error');
    } on HandshakeException {
      throw const _CoverFetchException('cover-tls-error');
    } on HttpException {
      throw const _CoverFetchException('cover-http-error');
    } finally {
      client.close(force: true);
    }
  }
}
