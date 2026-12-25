import 'package:flutter/foundation.dart';

import '../data/models/song.dart';
import '../services/kugou_api/kugou_api_client.dart';
import '../services/kugou_api/lyric_lookup_result.dart';
import '../widgets/apple_lyrics/models/lyric_line.dart';
import '../widgets/apple_lyrics/parsers/lyric_parser_chain.dart';

/// 播放页歌词加载器。测试或自定义歌词源可通过它替换默认的酷狗接口。
typedef SaverLyricsLoader = Future<LyricLookupResult> Function(Song song);

/// 保存器播放页歌词状态。
enum SaverLyricsStatus { idle, loading, ready, empty, error }

/// 保存器歌词控制器。
///
/// 只依赖酷狗歌词接口与统一的 [LyricParserChain] 解析结果，不依赖旧完整应用的
/// Provider/Theme。每次 [load] 都会递增代次号：切歌、[clear] 或 [dispose] 之后，
/// 在途旧请求即使迟到返回也会被丢弃，不会覆盖当前歌曲的歌词状态。
class SaverLyricsController extends ChangeNotifier {
  SaverLyricsController({KugouApiClient? api, SaverLyricsLoader? loader})
    : _api = api,
      _loader = loader;

  /// 网络/接口临时失败时的用户可见文案（可重试）。
  static const String networkErrorMessage = '歌词加载失败，请检查网络后重试';

  /// 接口返回结构异常、缺少歌词数据时的用户可见文案（可重试）。
  static const String invalidMessage = '歌词数据异常，请稍后重试';

  /// 歌词文本无法解析成带时间的歌词行时的用户可见文案（可重试）。
  static const String parseFailureMessage = '歌词解析失败，请稍后重试';

  /// 查询被上游取消但仍作用于当前歌曲时的用户可见文案（可重试）。
  static const String canceledMessage = '歌词加载已中断，请重试';

  /// 确认歌曲没有收录歌词时的空态说明。
  static const String notFoundReason = '这首歌暂时没有收录歌词';

  /// 歌词文本为空（或只有空白行）时的空态说明。
  static const String blankReason = '歌词内容为空';

  final KugouApiClient? _api;
  final SaverLyricsLoader? _loader;

  /// 默认客户端延迟到真正需要查询接口时才创建，注入 loader 的测试不会触碰它。
  KugouApiClient? _client;

  SaverLyricsStatus _status = SaverLyricsStatus.idle;
  List<LyricLine> _lines = const <LyricLine>[];
  Song? _song;
  String? _songId;
  String? _error;
  String? _emptyReason;
  bool _hasTranslation = false;
  bool _hasWordTiming = false;
  bool _hasRoma = false;
  bool _disposed = false;
  int _generation = 0;

  SaverLyricsStatus get status => _status;

  /// 当前可显示的歌词行（已过滤不可见占位行，按 startTime 升序，只读）。
  List<LyricLine> get lines => _lines;

  /// 最近一次 [load] 的目标歌曲 id；清空/未加载时为 null。加载开始即更新。
  String? get songId => _songId;

  /// 错误态的用户可见文案；非错误态为 null。
  String? get error => _error;

  /// 空态（[SaverLyricsStatus.empty]）的补充说明，例如「这首歌暂时没有收录歌词」。
  String? get emptyReason => _emptyReason;

  /// 当前歌词是否含任意翻译副行。
  bool get hasTranslation => _hasTranslation;

  /// 当前歌词是否含逐字时间戳（KRC / 逐字 LRC / TTML 等）。
  bool get hasWordTiming => _hasWordTiming;

  /// 当前歌词是否含整行罗马音或逐字音译。
  bool get hasRoma => _hasRoma;

  bool get isLoading => _status == SaverLyricsStatus.loading;

  Future<LyricLookupResult> _lookup(Song song) {
    final SaverLyricsLoader? loader = _loader;
    if (loader != null) return loader(song);
    final KugouApiClient client = _client ??= _api ?? KugouApiClient();
    // 保存器中的 [Song.id] 就是酷狗 hash；时长/专辑 audio id 用于提高候选匹配精度。
    return client.getLyricResult(
      song.id,
      songName: song.displayName,
      durationMs: song.duration.inMilliseconds,
      albumAudioId: song.albumAudioId,
    );
  }

  bool _isCurrent(int generation) => !_disposed && generation == _generation;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _resetDerivedFlags() {
    _hasTranslation = false;
    _hasWordTiming = false;
    _hasRoma = false;
  }

  /// 加载指定歌曲的歌词。任何网络/解析异常都会转成可重试的错误态，不会向外抛出。
  ///
  /// 返回的 Future 在本次查询被处理或被更新的代次取代后完成，调用方可以 await，
  /// 也可以不等待（面板内部即不等待）。
  Future<void> load(Song song) async {
    if (_disposed) return;
    final int generation = ++_generation;
    _song = song;
    _songId = song.id;
    _status = SaverLyricsStatus.loading;
    _lines = const <LyricLine>[];
    _error = null;
    _emptyReason = null;
    _resetDerivedFlags();
    _notify();

    LyricLookupResult result;
    try {
      result = await _lookup(song);
    } catch (error) {
      if (!_isCurrent(generation)) return;
      debugPrint('[SaverLyrics] 歌词加载异常: $error');
      _fail(networkErrorMessage);
      return;
    }
    if (!_isCurrent(generation)) return;
    _applyResult(result);
  }

  /// 重新请求当前歌曲的歌词；没有目标歌曲或正在加载时忽略。
  Future<void> retry() async {
    if (_disposed) return;
    final Song? song = _song;
    if (song == null) return;
    if (_status == SaverLyricsStatus.loading) return;
    await load(song);
  }

  /// 清空歌词并丢弃所有在途请求的结果。
  void clear() {
    if (_disposed) return;
    _generation++;
    _song = null;
    _songId = null;
    _status = SaverLyricsStatus.idle;
    _lines = const <LyricLine>[];
    _error = null;
    _emptyReason = null;
    _resetDerivedFlags();
    _notify();
  }

  /// 返回最后一条 `startTime <= position` 的歌词行下标；没有匹配时返回 -1。
  ///
  /// 歌词行按 startTime 升序，使用二分查找；相同时间戳取最后一行。
  int activeIndexFor(Duration position) {
    final List<LyricLine> lines = _lines;
    if (lines.isEmpty) return -1;
    final int ms = position.inMilliseconds;
    int low = 0;
    int high = lines.length - 1;
    int result = -1;
    while (low <= high) {
      final int mid = (low + high) >> 1;
      if (lines[mid].startTime <= ms) {
        result = mid;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    return result;
  }

  bool _hasVisibleText(String? text) {
    if (text == null) return false;
    // KRC/LRC 用 NBSP 表示间奏占位行；Dart 的 trim 会把 NBSP 去掉，但显式替换更直观。
    return text.replaceAll('\u00A0', ' ').trim().isNotEmpty;
  }

  void _applyResult(LyricLookupResult result) {
    switch (result.status) {
      case LyricLookupStatus.found:
        _applyFound(result);
        return;
      case LyricLookupStatus.notFound:
        _empty(notFoundReason);
        return;
      case LyricLookupStatus.transientFailure:
        _fail(networkErrorMessage);
        return;
      case LyricLookupStatus.invalidData:
        _fail(invalidMessage);
        return;
      case LyricLookupStatus.canceled:
        _fail(canceledMessage);
        return;
    }
  }

  void _applyFound(LyricLookupResult result) {
    final lyric = result.lyric;
    if (lyric == null) {
      _fail(invalidMessage);
      return;
    }
    // displayLyric：KRC 明文优先，降级 LRC 明文，最后降级原始 content。
    final String raw = lyric.displayLyric;
    if (!_hasVisibleText(raw)) {
      _empty(blankReason);
      return;
    }

    LyricFormat format = LyricFormat.plaintext;
    List<LyricLine> parsed = const <LyricLine>[];
    try {
      format = LyricParserChain.detectFormat(raw);
      parsed = LyricParserChain.parse(
        raw,
        translationText: lyric.translatedContent,
        romaText: lyric.romaContent,
      );
    } catch (error) {
      debugPrint('[SaverLyrics] 歌词解析异常: $error');
      _fail(parseFailureMessage);
      return;
    }

    // 在线歌词必须是带时间轴的 KRC/LRC/TTML。解析链对无法识别的文本会降级为
    // 纯文本（所有行 startTime=0），在这里按「解析失败」处理，避免整段文字
    // 在播放过程中失去同步语义。
    if (format == LyricFormat.plaintext) {
      _fail(parseFailureMessage);
      return;
    }

    final List<LyricLine> visible = parsed
        .where((LyricLine line) => _hasVisibleText(line.text))
        .toList(growable: false);
    if (visible.isEmpty) {
      _empty(blankReason);
      return;
    }

    _lines = List<LyricLine>.unmodifiable(visible);
    _status = SaverLyricsStatus.ready;
    _error = null;
    _emptyReason = null;
    _hasTranslation = visible.any(
      (LyricLine line) => _hasVisibleText(line.translation),
    );
    _hasWordTiming = visible.any((LyricLine line) => line.hasWordTiming);
    _hasRoma = visible.any(
      (LyricLine line) =>
          _hasVisibleText(line.roma) || line.hasWordPronunciation,
    );
    _notify();
  }

  void _empty(String reason) {
    _status = SaverLyricsStatus.empty;
    _lines = const <LyricLine>[];
    _error = null;
    _emptyReason = reason;
    _resetDerivedFlags();
    _notify();
  }

  void _fail(String message) {
    _status = SaverLyricsStatus.error;
    _lines = const <LyricLine>[];
    _error = message;
    _emptyReason = null;
    _resetDerivedFlags();
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _song = null;
    _songId = null;
    _status = SaverLyricsStatus.idle;
    _lines = const <LyricLine>[];
    _error = null;
    _emptyReason = null;
    _resetDerivedFlags();
    super.dispose();
  }
}
