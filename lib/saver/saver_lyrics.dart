import 'package:flutter/foundation.dart';

import '../data/models/song.dart';
import '../services/kugou_api/kugou_api_client.dart';
import '../services/kugou_api/kugou_models.dart';
import '../services/kugou_api/lyric_lookup_result.dart';
import '../widgets/apple_lyrics/models/lyric_line.dart';
import '../widgets/apple_lyrics/parsers/lyric_parser_chain.dart';

/// 播放页歌词加载器。测试或自定义歌词源可通过它替换默认的酷狗接口。
typedef SaverLyricsLoader = Future<LyricLookupResult> Function(Song song);

/// 可上报首包进度的歌词加载器；[onProgress] 可能在最终结果完成前多次调用。
/// 现有 [SaverLyricsLoader] 签名保持不变，自定义/测试可选用本类型注入进度。
typedef SaverLyricsProgressLoader =
    Future<LyricLookupResult> Function(
      Song song,
      void Function(KugouLyric lyric) onProgress,
    );

/// 保存器播放页歌词状态。
enum SaverLyricsStatus { idle, loading, ready, empty, error }

/// 保存器歌词控制器。
///
/// 只依赖酷狗歌词接口与统一的 [LyricParserChain] 解析结果，不依赖旧完整应用的
/// Provider/Theme。每次 [load] 都会递增代次号：切歌、[clear] 或 [dispose] 之后，
/// 在途旧请求即使迟到返回也会被丢弃，不会覆盖当前歌曲的歌词状态。
class SaverLyricsController extends ChangeNotifier {
  SaverLyricsController({
    KugouApiClient? api,
    SaverLyricsLoader? loader,
    SaverLyricsProgressLoader? progressLoader,
  }) : assert(
         loader == null || progressLoader == null,
         'loader 与 progressLoader 不能同时注入',
       ),
       _api = api,
       _loader = loader,
       _progressLoader = progressLoader;

  /// 网络/接口临时失败时的用户可见文案（可重试）。
  static const String networkErrorMessage = '歌词加载失败，请检查网络后重试';

  /// 接口返回结构异常、缺少歌词数据时的用户可见文案（可重试）。
  static const String invalidMessage = '歌词数据异常，请稍后重试';

  /// 歌词文本无法解析成带时间的歌词行时的用户可见文案（可重试）。
  static const String parseFailureMessage = '歌词解析失败，请稍后重试';

  /// 查询被上游取消但仍作用于当前歌曲时的用户可见文案（可重试）。
  static const String canceledMessage = '歌词加载已中断，请重试';

  /// 确认歌曲没有收录歌词时的空态说明。
  static const String notFoundReason = '这首歌暂未收录歌词';

  /// 歌词文本为空（或只有空白行）时的空态说明。
  static const String blankReason = '歌词内容为空';

  final KugouApiClient? _api;
  final SaverLyricsLoader? _loader;
  final SaverLyricsProgressLoader? _progressLoader;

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

  /// 仅当前代次且最终结果尚未到达时接受首包进度，防止迟到进度覆盖完整歌词。
  int? _progressGeneration;

  SaverLyricsStatus get status => _status;

  /// 当前可显示的歌词行（已过滤不可见占位行，按 startTime 升序，只读）。
  List<LyricLine> get lines => _lines;

  /// 最近一次 [load] 的目标歌曲 id；清空/未加载时为 null。加载开始即更新。
  String? get songId => _songId;

  /// 错误态的用户可见文案；非错误态为 null。
  String? get error => _error;

  /// 空态（[SaverLyricsStatus.empty]）的补充说明，例如「这首歌暂未收录歌词」。
  String? get emptyReason => _emptyReason;

  /// 当前歌词是否含任意翻译副行。
  bool get hasTranslation => _hasTranslation;

  /// 当前歌词是否含逐字时间戳（KRC / 逐字 LRC / TTML 等）。
  bool get hasWordTiming => _hasWordTiming;

  /// 当前歌词是否含整行罗马音或逐字音译。
  bool get hasRoma => _hasRoma;

  bool get isLoading => _status == SaverLyricsStatus.loading;

  Future<LyricLookupResult> _lookup(
    Song song, {
    required void Function(KugouLyric lyric) onProgress,
  }) {
    final SaverLyricsProgressLoader? progressLoader = _progressLoader;
    if (progressLoader != null) return progressLoader(song, onProgress);
    final SaverLyricsLoader? loader = _loader;
    if (loader != null) return loader(song);
    final KugouApiClient client = _client ??= _api ?? KugouApiClient();
    // 保存器中的 [Song.id] 就是酷狗 hash；时长/专辑 audio id 用于提高候选匹配精度。
    return client.getLyricResult(
      song.id,
      songName: song.displayName,
      durationMs: song.duration.inMilliseconds,
      albumAudioId: song.albumAudioId,
      onProgress: onProgress,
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
  /// 默认在线路径会把客户端首包 [KugouApiClient.getLyricResult] 的 `onProgress`
  /// 接到本控制器：首个可解析且带时间轴的进度立即进入 ready，后续完整结果仍会
  /// 按最新内容覆盖。异常进度直接忽略，不打断最终结果。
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
    _progressGeneration = generation;
    _notify();

    LyricLookupResult result;
    try {
      result = await _lookup(
        song,
        onProgress: (KugouLyric lyric) => _applyProgress(lyric, generation),
      );
    } catch (error) {
      if (!_isCurrent(generation)) return;
      _progressGeneration = null;
      debugPrint('[SaverLyrics] 歌词加载异常: $error');
      _fail(networkErrorMessage);
      return;
    }
    if (!_isCurrent(generation)) return;
    _progressGeneration = null;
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
    _progressGeneration = null;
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
    final _ParsedLyricContent parsed = _parseLyricContent(lyric);
    if (!parsed.isUsable) {
      if (parsed.failure == _LyricParseFailure.blank) {
        _empty(blankReason);
      } else {
        _fail(parseFailureMessage);
      }
      return;
    }
    _showLines(parsed.lines);
    _notify();
  }

  /// 消费客户端首包进度。
  ///
  /// 仅当前代次、最终结果到达前生效；解析失败/空白/无时间轴的进度一律忽略，
  /// 不清空也不改动现有 loading 或已展示歌词。有效进度立即进入 ready 并通知。
  void _applyProgress(KugouLyric lyric, int generation) {
    if (_progressGeneration != generation || !_isCurrent(generation)) return;
    if (_status != SaverLyricsStatus.loading &&
        _status != SaverLyricsStatus.ready) {
      return;
    }
    final _ParsedLyricContent parsed = _parseLyricContent(lyric);
    if (!parsed.isUsable) return;
    _showLines(parsed.lines);
    _notify();
  }

  /// 使用统一解析链得到可展示的带时间轴正文；不改动控制器状态。
  _ParsedLyricContent _parseLyricContent(KugouLyric lyric) {
    // displayLyric：首个非空白 KRC 明文 → LRC 明文 → 原始 content。
    final String raw = lyric.displayLyric;
    if (!_hasVisibleText(raw)) {
      return const _ParsedLyricContent(failure: _LyricParseFailure.blank);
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
      return const _ParsedLyricContent(
        failure: _LyricParseFailure.unparseable,
      );
    }

    // 在线歌词必须是带时间轴的 KRC/LRC/TTML。解析链对无法识别的文本会降级为
    // 纯文本（所有行 startTime=0），在这里按「解析失败」处理，避免整段文字
    // 在播放过程中失去同步语义。
    if (format == LyricFormat.plaintext) {
      return const _ParsedLyricContent(
        failure: _LyricParseFailure.unparseable,
      );
    }

    final List<LyricLine> visible = parsed
        .where((LyricLine line) => _hasVisibleText(line.text))
        .toList(growable: false);
    if (visible.isEmpty) {
      return const _ParsedLyricContent(failure: _LyricParseFailure.blank);
    }
    return _ParsedLyricContent(
      lines: List<LyricLine>.unmodifiable(visible),
    );
  }

  void _showLines(List<LyricLine> visible) {
    _lines = visible;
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
    _progressGeneration = null;
    super.dispose();
  }
}

enum _LyricParseFailure { blank, unparseable }

class _ParsedLyricContent {
  const _ParsedLyricContent({
    this.lines = const <LyricLine>[],
    this.failure,
  });

  final List<LyricLine> lines;
  final _LyricParseFailure? failure;

  bool get isUsable => failure == null;
}
