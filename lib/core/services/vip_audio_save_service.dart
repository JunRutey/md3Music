import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../data/models/song.dart';
import '../../services/kugou_api/kugou_api_client.dart';
import '../../services/kugou_api/kugou_download_quality.dart';
import '../../services/kugou_api/kugou_models.dart';
import 'audio_tag_writer.dart';
import 'saver_audio_metadata.dart';

/// VIP 高品质音频落盘阶段。
enum VipAudioSaveStage {
  idle,
  resolving,
  downloading,
  publishing,
  completed,
  failed,
  canceled,
}

/// 一次 VIP 高品质音频保存的结果。
class VipAudioSaveResult {
  const VipAudioSaveResult._({
    required this.success,
    this.path,
    this.fileName,
    this.qualityLabel,
    this.error,
    this.canceled = false,
    this.metadataSummary,
    this.metadataWarning,
  });

  final bool success;
  final String? path;
  final String? fileName;
  final String? qualityLabel;
  final String? error;
  final bool canceled;
  final String? metadataSummary;
  final String? metadataWarning;

  factory VipAudioSaveResult.success({
    required String path,
    required String fileName,
    required String qualityLabel,
    String? metadataSummary,
    String? metadataWarning,
  }) => VipAudioSaveResult._(
    success: true,
    path: path,
    fileName: fileName,
    qualityLabel: qualityLabel,
    metadataSummary: metadataSummary,
    metadataWarning: metadataWarning,
  );

  factory VipAudioSaveResult.failure(String message) =>
      VipAudioSaveResult._(success: false, error: message);

  factory VipAudioSaveResult.canceled() =>
      const VipAudioSaveResult._(success: false, canceled: true);
}

class _VipAudioSaveFailure implements Exception {
  const _VipAudioSaveFailure(this.message);
  final String message;
}

/// 下载前的音质能力探测结果。`options` 按固定从高到低给出五档已验证音质；
/// 只有 `selectable` 为 true 的档位可点选，未返回/不可获取的档位附原因但不可选。
class VipDownloadOptionsResult {
  const VipDownloadOptionsResult._({
    required this.options,
    this.error,
    this.source = 'unavailable',
  });

  final List<KugouQualityOption> options;
  final String? error;
  final String source;

  bool get ok => error == null && options.any((o) => o.selectable);

  factory VipDownloadOptionsResult.success(
    List<KugouQualityOption> options,
    String source,
  ) => VipDownloadOptionsResult._(options: options, source: source);

  factory VipDownloadOptionsResult.failure(
    String message, {
    List<KugouQualityOption> options = const <KugouQualityOption>[],
    String source = 'unavailable',
  }) => VipDownloadOptionsResult._(options: options, error: message, source: source);
}

/// 已知可落盘的音频扩展名。
const Set<String> kVipAudioExtensions = <String>{
  'flac',
  'mp3',
  'ogg',
  'opus',
  'm4a',
  'aac',
  'wav',
  'ape',
  'wv',
  'dsf',
  'aiff',
  'aif',
};

/// 清理文件名主干：去掉 Windows/Android 都不接受的路径字符和控制字符。
String sanitizeVipAudioFileStem(String raw) {
  var s = raw
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  s = s.replaceAll(RegExp(r'[. ]+$'), '');
  if (s.isEmpty) s = '未命名音频';
  const reserved = <String>{
    'CON', 'PRN', 'AUX', 'NUL',
    'COM1', 'COM2', 'COM3', 'COM4', 'COM5', 'COM6', 'COM7', 'COM8', 'COM9',
    'LPT1', 'LPT2', 'LPT3', 'LPT4', 'LPT5', 'LPT6', 'LPT7', 'LPT8', 'LPT9',
  };
  if (reserved.contains(s.toUpperCase())) s = '_$s';
  if (s.runes.length > 120) {
    s = String.fromCharCodes(s.runes.take(120)).trim();
  }
  return s.isEmpty ? '未命名音频' : s;
}

/// 生成第三方播放器可读的文件名：`歌手 - 歌名 [音质].扩展名`。
String buildVipAudioFileName({
  required String title,
  required String artist,
  required String qualityLabel,
  required String extension,
}) {
  final cleanTitle = sanitizeVipAudioFileStem(title);
  final cleanArtist = isUnknownArtist(artist)
      ? ''
      : sanitizeVipAudioFileStem(artist);
  final cleanQuality = sanitizeVipAudioFileStem(qualityLabel);
  final cleanExt = extension.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
  final safeExt = cleanExt.isEmpty ? 'flac' : cleanExt;
  final stem = cleanArtist.isEmpty
      ? '$cleanTitle [$cleanQuality]'
      : '$cleanArtist - $cleanTitle [$cleanQuality]';
  return '${sanitizeVipAudioFileStem(stem)}.$safeExt';
}

/// 扩展名 → MIME（Android MediaStore 与原生落盘共用同一口径）。
String mimeTypeForAudioExtension(String extension) {
  switch (extension.toLowerCase()) {
    case 'flac':
      return 'audio/flac';
    case 'mp3':
      return 'audio/mpeg';
    case 'ogg':
      return 'audio/ogg';
    case 'opus':
      return 'audio/opus';
    case 'm4a':
    case 'mp4':
      return 'audio/mp4';
    case 'aac':
      return 'audio/aac';
    case 'wav':
      return 'audio/wav';
    case 'ape':
      return 'audio/x-ape';
    case 'wv':
      return 'audio/x-wavpack';
    case 'dsf':
      return 'audio/dsd';
    case 'aiff':
    case 'aif':
      return 'audio/aiff';
    default:
      return 'audio/flac';
  }
}

String? _asciiAt(List<int> bytes, int start, int length) {
  if (bytes.length < start + length) return null;
  return String.fromCharCodes(bytes.sublist(start, start + length));
}

/// 根据文件头魔数识别音频格式；识别不出时再看 URL 后缀与 Content-Type。
///
/// 只做容器/编码格式判断，不解析音频内容、不解密任何私有加密格式。
String detectVipAudioExtension(
  List<int> headerBytes, {
  String? url,
  String? contentType,
}) {
  final magic = _asciiAt(headerBytes, 0, 4);
  if (magic == 'fLaC') return 'flac';
  if (magic == 'OggS') return 'ogg';
  if (magic == 'RIFF') return 'wav';
  if (magic == 'MAC ') return 'ape';
  if (magic == 'wvpk') return 'wv';
  if (magic == 'DSD ') return 'dsf';
  if (magic == 'FORM') return 'aiff';
  if (_asciiAt(headerBytes, 4, 4) == 'ftyp') return 'm4a';
  if (headerBytes.length >= 3 &&
      headerBytes[0] == 0x49 &&
      headerBytes[1] == 0x44 &&
      headerBytes[2] == 0x33) {
    final mime = contentType?.toLowerCase() ?? '';
    if (mime.contains('flac')) return 'flac';
    return 'mp3';
  }
  if (headerBytes.length >= 2 &&
      headerBytes[0] == 0xFF &&
      (headerBytes[1] & 0xE0) == 0xE0) {
    final mime = contentType?.toLowerCase() ?? '';
    return mime.contains('aac') ? 'aac' : 'mp3';
  }

  final path = Uri.tryParse(url ?? '')?.path ?? '';
  final dot = path.lastIndexOf('.');
  if (dot > 0 && dot < path.length - 1) {
    final ext = path.substring(dot + 1).toLowerCase();
    if (kVipAudioExtensions.contains(ext)) return ext;
  }

  final mime = (contentType ?? '').toLowerCase();
  if (mime.contains('flac')) return 'flac';
  if (mime.contains('mpeg') || mime.contains('mp3')) return 'mp3';
  if (mime.contains('ogg')) return 'ogg';
  if (mime.contains('opus')) return 'opus';
  if (mime.contains('mp4') || mime.contains('m4a')) return 'm4a';
  if (mime.contains('aac')) return 'aac';
  if (mime.contains('wav')) return 'wav';
  if (mime.contains('ape')) return 'ape';
  if (mime.contains('wavpack')) return 'wv';
  if (mime.contains('dsd')) return 'dsf';
  if (mime.contains('aiff')) return 'aiff';
  // 无损及以上档位在酷狗 CDN 上绝大多数是 FLAC；无法识别时按 FLAC 落盘，
  // 第三方播放器仍会按真实容器探测，不会因为后缀错误而破坏文件内容。
  return 'flac';
}

Future<File> _uniqueTargetFile(Directory dir, String fileName) async {
  final sep = Platform.pathSeparator;
  var candidate = File('${dir.path}$sep$fileName');
  if (!await candidate.exists()) return candidate;
  final dot = fileName.lastIndexOf('.');
  final stem = dot > 0 ? fileName.substring(0, dot) : fileName;
  final ext = dot > 0 ? fileName.substring(dot) : '';
  for (var i = 2; i < 10000; i++) {
    candidate = File('${dir.path}$sep$stem ($i)$ext');
    if (!await candidate.exists()) return candidate;
  }
  throw const FileSystemException('无法生成唯一文件名');
}

/// 面向已有有效 VIP 权益账号的高品质音频落盘服务。
///
/// 安全边界：
/// - 没有登录态或没有 `vip_token` 时直接拒绝，不发起任何取流请求；
/// - 下载前先展示权益允许的档位，**必须由用户手动选择**后才取流，绝不自动取最高；
/// - 只接受服务端判定的实际档位与所选档位完全一致且非试听的完整音频，
///   上游降级时明确失败并保留用户重新选择权，不静默替换；
/// - 下载走独立的干净 Dio 实例，不把本地 API 的 Authorization/酷狗 Cookie
///   带给 CDN；
/// - 先写应用临时目录，成功后再交给 Android MediaStore（公共音乐库）或
///   Windows 下载目录，失败/取消时清理临时文件。
class VipAudioSaveService extends ChangeNotifier {
  VipAudioSaveService._();

  static final VipAudioSaveService instance = VipAudioSaveService._();

  /// 仅测试宿主使用：允许在非 Android/Windows 的单元测试主机上覆盖平台门槛，
  /// 覆盖到门槛之后的探测/保存流程。生产环境保持 false，不改变真实平台支持范围。
  static bool debugAssumeSavePlatformSupported = false;

  static bool get _platformSupportsVipSave =>
      !kIsWeb &&
      (Platform.isAndroid ||
          Platform.isWindows ||
          debugAssumeSavePlatformSupported);

  static const MethodChannel _channel = MethodChannel(
    'com.md3music.md3music/vip_audio_saver',
  );

  VipAudioSaveStage _stage = VipAudioSaveStage.idle;
  String? _songId;
  String? _title;
  String? _qualityLabel;
  String? _savedPath;
  String? _fileName;
  String? _error;
  String? _metadataSummary;
  String? _metadataWarning;
  int _receivedBytes = 0;
  int _totalBytes = 0;
  int _operation = 0;
  CancelToken? _cancelToken;
  final SaverAudioMetadataResolver _metadataResolver =
      SaverAudioMetadataResolver();

  VipAudioSaveStage get stage => _stage;
  String? get songId => _songId;
  String? get title => _title;
  String? get qualityLabel => _qualityLabel;
  String? get savedPath => _savedPath;
  String? get fileName => _fileName;
  String? get error => _error;
  String? get metadataSummary => _metadataSummary;
  String? get metadataWarning => _metadataWarning;
  int get receivedBytes => _receivedBytes;
  int get totalBytes => _totalBytes;
  bool get isBusy =>
      _stage == VipAudioSaveStage.resolving ||
      _stage == VipAudioSaveStage.downloading ||
      _stage == VipAudioSaveStage.publishing;

  double? get progress {
    if (_totalBytes <= 0) return null;
    return (_receivedBytes / _totalBytes).clamp(0.0, 1.0);
  }

  /// 取消正在进行的解析或下载；发布阶段是本地原子落盘，不提供中途取消。
  void cancel() {
    if (_stage == VipAudioSaveStage.resolving) {
      // 解析请求本身没有暴露取消令牌，递增操作代次让它的迟到结果被忽略。
      _operation++;
      _stage = VipAudioSaveStage.canceled;
      _error = null;
      notifyListeners();
      return;
    }
    final token = _cancelToken;
    if (token != null && !token.isCancelled) {
      token.cancel('user canceled vip audio save');
    }
  }

  void _notify(int operation, VoidCallback update) {
    if (operation != _operation) return;
    update();
    notifyListeners();
  }

  VipAudioSaveResult _fail(int operation, String message) {
    _notify(operation, () {
      _stage = VipAudioSaveStage.failed;
      _error = message;
    });
    return VipAudioSaveResult.failure(message);
  }

  VipAudioSaveResult _canceled(int operation) {
    _notify(operation, () {
      _stage = VipAudioSaveStage.canceled;
      _error = null;
    });
    return VipAudioSaveResult.canceled();
  }

  /// 下载前探测当前账号对这首歌曲可获取的音质档位，不下载任何音频。
  ///
  /// 先读取 `/privilege/lite` 的歌曲档位元数据。上游原始响应并不总是返回
  /// `quality_vip[].obtainable`：旧的 `relate_goods` 只描述歌曲提供哪些档位以及
  /// 付费门槛，`privilege != 0` 不能当作当前登录账号无权获取。对这类
  /// “歌曲有该档、但上游未给账号可取状态”的已验证档位，再用当前账号凭证调用
  /// 与正式下载相同的解析接口逐档核验；只有解析到档位严格一致、非试听、非空的
  /// 链接才标记为可选。核验只解析地址，不请求音频字节，不自动勾选任何档位，
  /// 选择权与开始下载仍由用户显式操作。
  Future<VipDownloadOptionsResult> loadDownloadOptions(Song song) async {
    if (isBusy) {
      return VipDownloadOptionsResult.failure('已有高品质音频保存任务进行中');
    }
    if (!_platformSupportsVipSave) {
      return VipDownloadOptionsResult.failure('当前平台暂不支持保存高品质音频');
    }
    if (!song.isOnline || song.isCloud) {
      return VipDownloadOptionsResult.failure(
        '仅支持保存酷狗在线曲库中的歌曲（云盘/本地歌曲请直接使用原文件）',
      );
    }

    final api = KugouApiClient();
    String? sessionError;
    try {
      sessionError = await _ensureVipSession(api);
    } catch (e) {
      debugPrint('[VipAudioSave] 查询音质前检查登录凭证失败: $e');
      return VipDownloadOptionsResult.failure('检查登录状态失败，请检查网络后重试');
    }
    if (sessionError != null) {
      return VipDownloadOptionsResult.failure(sessionError);
    }

    Future<KugouQualityCapabilities> fetch() async {
      final resp = await api.getPrivilegeLite(song.id, albumId: song.albumId);
      return KugouQualityCapabilities.parse(resp, song.id);
    }

    KugouQualityCapabilities caps;
    try {
      caps = await fetch();
    } catch (e) {
      debugPrint('[VipAudioSave] 查询音质能力失败: $e');
      return VipDownloadOptionsResult.failure('无法获取该歌曲的音质列表，请检查网络后重试');
    }

    // 与取流一致：本地缓存的 vip_token 可能已过期，导致上游把所有档位标成不可获取。
    // 仅在没有任何可下载档位时刷新会话并重查一次，不改变用户选择与权益边界。
    if (!caps.hasSelectable) {
      try {
        await api.refreshSession();
        if (api.isLoggedIn && api.hasVipToken) {
          caps = await fetch();
        }
      } catch (e) {
        debugPrint('[VipAudioSave] 刷新会话后查询音质能力失败: $e');
      }
    }

    if (caps.options.isEmpty) {
      return VipDownloadOptionsResult.failure(
        '未能获取该歌曲的音质信息（凭证可能失效或上游未返回），请刷新 VIP 凭证或稍后重试',
        source: caps.source,
      );
    }

    // 上游没有给出账号可获取状态时，用当前已登录凭证实际解析一遍。
    // 这与正式下载使用同一套服务端校验，因此不会把歌曲的“付费门槛”误判为
    // 当前账号无权，也不会仅凭会员自称就把不可取的档位放出来。
    // 即使其他档位已由上游标记为可获取，也仍要核验这些未确认档位：
    // withProbedObtainability 只修改待核验项，不会降级已有可选项。
    final needProbe = caps.tiersNeedingEntitlementProbe;
    if (needProbe.isNotEmpty) {
      final confirmed = await _probeObtainableTiers(api, song, needProbe);
      caps = caps.withProbedObtainability(confirmed);
    }

    final options = List<KugouQualityOption>.unmodifiable(caps.downloadOptions);
    if (!caps.hasSelectable) {
      return VipDownloadOptionsResult.failure(
        '已用当前账号核验各档位，但没有取得与档位一致、非试听的完整音频。会员等级本身不代表每首歌都提供对应档位；也可能是凭证已过期、歌曲权益受限或上游暂时不可用。不会自动替你选择或降级。',
        options: options,
        source: caps.source,
      );
    }
    return VipDownloadOptionsResult.success(options, caps.source);
  }

  /// 用当前登录凭证逐档解析音频地址，返回确认可获取完整音频的档位代号。
  ///
  /// 只调用与 [saveSong] 相同的 [KugouApiClient.getSongUrlForSelectedQuality]，
  /// 不跟随链接、不下载音频；单档失败或异常只代表该档未通过核验，不中断其他档位。
  Future<Set<String>> _probeObtainableTiers(
    KugouApiClient api,
    Song song,
    List<String> tiers,
  ) async {
    final confirmed = <String>{};
    for (final code in tiers) {
      final cancelToken = CancelToken();
      final deadline = Timer(
        const Duration(seconds: 15),
        () => cancelToken.cancel('tier entitlement probe timed out'),
      );
      try {
        final resolved = await api.getSongUrlForSelectedQuality(
          song.id,
          quality: code,
          albumId: song.albumId,
          albumAudioId: song.albumAudioId,
          cancelToken: cancelToken,
        );
        if (resolved != null &&
            resolved.url.isNotEmpty &&
            !resolved.isTrial &&
            KugouDownloadQuality.normalizeCode(resolved.quality) == code &&
            KugouDownloadQuality.byCode(code) != null) {
          confirmed.add(code);
        }
      } catch (e) {
        debugPrint('[VipAudioSave] 核验档位 $code 失败: $e');
      } finally {
        deadline.cancel();
      }
    }
    debugPrint(
      '[VipAudioSave] 实际取址核验完成: 待核验=${tiers.join(",")} 已确认=${confirmed.join(",")}',
    );
    return confirmed;
  }

  /// 确认登录与 VIP 凭证；返回 null 表示就绪，否则返回可直接展示的失败原因。
  Future<String?> _ensureVipSession(KugouApiClient api) async {
    await api.isLoggedInWhenReady();
    if (!api.isLoggedIn) {
      return '尚未登录酷狗账号，请先登录后再保存';
    }
    // 扫码/手机/第三方登录响应可能只返回基础 token，vip_token 需要再走
    // /login/token 刷新获取。缺少 vip_token 时先补齐，而不是直接判定未登录。
    if (!api.hasVipToken) {
      await api.refreshSession();
    }
    if (!api.isLoggedIn) {
      return '登录状态已失效，请重新登录后再保存';
    }
    if (!api.hasVipToken) {
      return '已登录酷狗，但账号未返回 VIP 凭证。请确认该账号仍是有效酷狗 VIP，或退出后重新登录再试';
    }
    return null;
  }

  /// 在临时音频文件落盘前写入曲名/歌手/专辑/封面/歌词标签。
  ///
  /// 标签属于增强信息：任何失败都只记录警告，不阻断音频保存；真正是否支持
  /// 内嵌标签由 [writeAudioTagsToFile] 按容器格式决定。
  Future<({String summary, String? warning})> _embedAudioTags(
    File file,
    Song song,
    String extension,
  ) async {
    var summary = '基础标签（曲名/歌手/专辑）';
    String? warning;
    try {
      final resolved = await _metadataResolver.resolve(song);
      final result = await writeAudioTagsToFile(
        file,
        extension: extension,
        metadata: resolved.metadata,
      );
      if (result.applied) {
        const labels = <String, String>{
          'title': '曲名',
          'artist': '歌手',
          'album': '专辑',
          'albumArtist': '专辑歌手',
          'lyrics': '歌词',
          'cover': '封面',
          'year': '年份',
          'trackNumber': '曲目号',
        };
        final written = <String>[];
        for (final field in result.writtenFields) {
          final label = labels[field];
          if (label != null && !written.contains(label)) written.add(label);
        }
        summary = written.isEmpty ? '基础标签' : '已写入 ${written.join('、')}';
        final missing = <String>[
          if (!resolved.hasCover) '封面',
          if (!resolved.hasLyrics) '歌词',
        ];
        if (missing.isNotEmpty) {
          warning = '${missing.join('、')}暂未取得，已写入其余标签';
        }
      } else if (result.unsupported) {
        summary = '基础标签（曲名/歌手/专辑）';
        warning =
            '${result.format.toUpperCase()} 暂不支持内嵌封面/歌词，已写入系统音乐库基础信息';
      } else {
        warning = '未写入内嵌音乐标签（${result.skippedReason ?? '未知原因'}）';
      }
    } catch (e) {
      debugPrint('[VipAudioSave] 写入音乐标签失败，继续保存音频: $e');
      warning = '内嵌音乐标签写入失败，音频仍会正常保存';
    }
    return (summary: summary, warning: warning);
  }

  /// 按用户手动选择的音质保存当前在线歌曲。
  ///
  /// [quality] 必须由下载面板的用户选择传入；缺失或不在已验证的五档内直接拒绝，
  /// 不会退回“自动取最高”。解析时严格校验服务端实际档位等于所选档位，不自动降级。
  /// 每次只允许一个任务；重复调用返回失败结果而不并发下载。
  Future<VipAudioSaveResult> saveSong(Song song, {String? quality}) async {
    final normalizedQuality = quality == null
        ? ''
        : KugouDownloadQuality.normalizeCode(quality);
    final selected = normalizedQuality.isEmpty
        ? null
        : KugouDownloadQuality.byCode(normalizedQuality);
    if (selected == null) {
      return VipAudioSaveResult.failure(
        normalizedQuality.isEmpty
            ? '请先手动选择下载音质'
            : '所选音质暂不支持保存，请重新选择',
      );
    }
    if (isBusy) {
      return VipAudioSaveResult.failure('已有高品质音频保存任务进行中');
    }
    final operation = ++_operation;
    _songId = song.id;
    _title = song.displayName;
    _qualityLabel = null;
    _savedPath = null;
    _fileName = null;
    _error = null;
    _metadataSummary = null;
    _metadataWarning = null;
    _receivedBytes = 0;
    _totalBytes = 0;
    _cancelToken = null;

    if (!_platformSupportsVipSave) {
      return _fail(operation, '当前平台暂不支持保存高品质音频');
    }
    if (!song.isOnline || song.isCloud) {
      return _fail(operation, '仅支持保存酷狗在线曲库中的歌曲（云盘/本地歌曲请直接使用原文件）');
    }

    _notify(operation, () {
      _stage = VipAudioSaveStage.resolving;
    });
    final api = KugouApiClient();
    String? sessionError;
    try {
      sessionError = await _ensureVipSession(api);
    } catch (e) {
      debugPrint('[VipAudioSave] 检查登录凭证失败: $e');
      if (operation != _operation) return VipAudioSaveResult.canceled();
      return _fail(operation, '检查登录状态失败，请检查网络后重试');
    }
    if (operation != _operation) {
      return VipAudioSaveResult.canceled();
    }
    if (sessionError != null) {
      return _fail(operation, sessionError);
    }
    KugouPlayUrl? playUrl;
    Future<KugouPlayUrl?> resolveSelected() =>
        api.getSongUrlForSelectedQuality(
          song.id,
          quality: normalizedQuality,
          albumId: song.albumId,
          albumAudioId: song.albumAudioId,
        );
    try {
      playUrl = await resolveSelected();
    } catch (e) {
      debugPrint('[VipAudioSave] 解析所选音质地址失败: $e');
      return _fail(operation, '解析所选音质地址失败，请检查网络后重试');
    }
    // 本地缓存的 vip_token 可能已过期：解析不到时刷新一次会话再重试。
    if (playUrl == null && operation == _operation) {
      try {
        await api.refreshSession();
      } catch (e) {
        debugPrint('[VipAudioSave] 刷新会话失败: $e');
      }
      if (operation != _operation) {
        return VipAudioSaveResult.canceled();
      }
      if (api.isLoggedIn && api.hasVipToken) {
        try {
          playUrl = await resolveSelected();
        } catch (e) {
          debugPrint('[VipAudioSave] 刷新会话后解析所选音质失败: $e');
        }
      }
    }
    if (operation != _operation) {
      return VipAudioSaveResult.canceled();
    }
    if (playUrl == null || playUrl.url.isEmpty || playUrl.isTrial) {
      return _fail(
        operation,
        '当前账号未能取得所选「${selected.label}」的完整音频。请确认该歌曲提供此档位且账号具备对应权益，或重新选择其他音质。',
      );
    }
    if (KugouDownloadQuality.normalizeCode(playUrl.quality) != normalizedQuality) {
      return _fail(
        operation,
        '上游实际提供的音质与所选「${selected.label}」不一致，已停止下载；请重新选择音质。',
      );
    }
    final qualityLabel = selected.label;
    final cancelToken = CancelToken();
    _cancelToken = cancelToken;
    _notify(operation, () {
      _stage = VipAudioSaveStage.downloading;
      _qualityLabel = qualityLabel;
    });

    File? tempFile;
    try {
      final tempDir = await getTemporaryDirectory();
      final sep = Platform.pathSeparator;
      final stagingDir = Directory('${tempDir.path}${sep}vip_audio_staging');
      if (!await stagingDir.exists()) {
        await stagingDir.create(recursive: true);
      }
      final partFile = File(
        '${stagingDir.path}$sep${DateTime.now().microsecondsSinceEpoch}.part',
      );
      tempFile = partFile;

      // 独立 Dio：不注册 KugouApiClient 的拦截器，避免把 token 发给 CDN。
      final dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 20),
          sendTimeout: const Duration(seconds: 20),
          receiveTimeout: const Duration(minutes: 30),
          followRedirects: true,
          maxRedirects: 5,
          validateStatus: (status) =>
              status != null && status >= 200 && status < 300,
        ),
      );
      final response = await dio.download(
        playUrl.url,
        partFile.path,
        cancelToken: cancelToken,
        deleteOnError: true,
        onReceiveProgress: (received, total) {
          if (operation != _operation) return;
          _receivedBytes = received;
          _totalBytes = total;
          notifyListeners();
        },
        options: Options(headers: const {'Accept': '*/*'}),
      );
      dio.close(force: true);
      if (operation != _operation) return VipAudioSaveResult.canceled();

      final contentType =
          (response.headers.value('content-type') ?? '').toLowerCase();
      if (contentType.startsWith('text/') ||
          contentType.contains('html') ||
          contentType.contains('json')) {
        throw const _VipAudioSaveFailure('音频地址返回了非音频内容，已取消保存');
      }
      if (!await partFile.exists()) {
        throw const _VipAudioSaveFailure('下载完成但临时文件不存在');
      }
      final downloadedBytes = await partFile.length();
      if (downloadedBytes <= 0) {
        throw const _VipAudioSaveFailure('下载的音频文件为空');
      }
      final expectedBytes = int.tryParse(
        response.headers.value('content-length') ?? '',
      );
      if (expectedBytes != null &&
          expectedBytes > 0 &&
          downloadedBytes != expectedBytes) {
        throw const _VipAudioSaveFailure('音频文件不完整，请重试');
      }

      final raf = await partFile.open();
      final List<int> header;
      try {
        header = await raf.read(32);
      } finally {
        await raf.close();
      }
      final extension = detectVipAudioExtension(
        header,
        url: response.realUri.toString(),
        contentType: contentType,
      );
      final fileName = buildVipAudioFileName(
        title: song.displayName,
        artist: song.artist,
        qualityLabel: qualityLabel,
        extension: extension,
      );
      final mimeType = mimeTypeForAudioExtension(extension);

      _notify(operation, () {
        _stage = VipAudioSaveStage.publishing;
      });
      final tagOutcome = await _embedAudioTags(partFile, song, extension);
      if (operation != _operation) return VipAudioSaveResult.canceled();
      _notify(operation, () {
        _metadataSummary = tagOutcome.summary;
        _metadataWarning = tagOutcome.warning;
      });
      String savedPath;
      if (Platform.isAndroid) {
        final saved = await _channel.invokeMethod<String>('saveAudio', {
          'path': partFile.path,
          'fileName': fileName,
          'title': song.displayName,
          'artist': song.artist,
          'album': song.album,
          'mimeType': mimeType,
        });
        if (saved == null || saved.isEmpty) {
          throw const _VipAudioSaveFailure('系统媒体库未返回保存位置');
        }
        savedPath = saved;
      } else {
        final downloads = await getDownloadsDirectory();
        final baseDir = downloads ?? await getApplicationDocumentsDirectory();
        final sep = Platform.pathSeparator;
        final dir = Directory('${baseDir.path}${sep}MD3Music');
        if (!await dir.exists()) await dir.create(recursive: true);
        final target = await _uniqueTargetFile(dir, fileName);
        await partFile.copy(target.path);
        savedPath = target.path;
      }
      if (operation != _operation) return VipAudioSaveResult.canceled();
      _notify(operation, () {
        _stage = VipAudioSaveStage.completed;
        _savedPath = savedPath;
        _fileName = fileName;
        _receivedBytes = downloadedBytes;
        _totalBytes = downloadedBytes;
        _metadataSummary = tagOutcome.summary;
        _metadataWarning = tagOutcome.warning;
      });
      return VipAudioSaveResult.success(
        path: savedPath,
        fileName: fileName,
        qualityLabel: qualityLabel,
        metadataSummary: tagOutcome.summary,
        metadataWarning: tagOutcome.warning,
      );
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) {
        return _canceled(operation);
      }
      debugPrint('[VipAudioSave] 下载失败: ${e.type} ${e.message ?? ''}');
      return _fail(operation, '下载失败，请检查网络后重试');
    } on _VipAudioSaveFailure catch (e) {
      return _fail(operation, e.message);
    } on PlatformException catch (e) {
      debugPrint('[VipAudioSave] 原生落盘失败: ${e.code} ${e.message ?? ''}');
      return _fail(operation, e.message ?? '写入系统音乐库失败');
    } on FileSystemException catch (e) {
      debugPrint('[VipAudioSave] 文件写入失败: $e');
      return _fail(operation, '写入文件失败：${e.message}');
    } catch (e) {
      debugPrint('[VipAudioSave] 保存失败: $e');
      return _fail(operation, '保存失败，请稍后重试');
    } finally {
      if (operation == _operation) _cancelToken = null;
      final file = tempFile;
      if (file != null) {
        try {
          if (await file.exists()) await file.delete();
        } catch (_) {}
      }
    }
  }
}
