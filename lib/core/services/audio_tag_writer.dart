import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// 一次保存音频时要嵌入文件的元数据快照。
///
/// 文本字段允许为 null/空串；写入器会忽略纯空白值。写入时以本快照为准：
/// FLAC 的 Vorbis Comment 中由本类管理的键、以及 FLAC/MP3 中内嵌的封面都会
/// 被整体替换（未提供歌词/封面时不会保留旧的内嵌歌词/封面）。
class AudioTagMetadata {
  const AudioTagMetadata({
    this.title,
    this.artist,
    this.album,
    this.albumArtist,
    this.lyrics,
    this.coverBytes,
    this.coverMime,
    this.year,
    this.trackNumber,
  });

  /// 曲名（如 `晴天`）。
  final String? title;

  /// 歌手（如 `周杰伦`）。
  final String? artist;

  /// 专辑名（如 `叶惠美`）。
  final String? album;

  /// 专辑歌手；通常与 [artist] 相同。
  final String? albumArtist;

  /// 完整歌词文本（推荐标准 LRC；UTF-8 经 ID3 USLT / FLAC LYRICS 嵌入）。
  final String? lyrics;

  /// 封面图片原始字节（仅支持 JPEG/PNG）。
  final Uint8List? coverBytes;

  /// 封面 MIME，如 `image/jpeg`、`image/png`；缺失或不受支持时按魔数识别。
  final String? coverMime;

  /// 发行年份，仅在大于 0 时写入。
  final int? year;

  /// 曲目序号，仅在大于 0 时写入。
  final int? trackNumber;

  /// 是否存在至少一个会真正写入的字段。
  ///
  /// 仅空白文本、空封面字节以及非正数的年份/曲号都视为“没有内容”，
  /// 这样上层在歌词/封面获取失败时可以零成本跳过重写。
  bool get isEmpty =>
      _normalizeText(title) == null &&
      _normalizeText(artist) == null &&
      _normalizeText(album) == null &&
      _normalizeText(albumArtist) == null &&
      _normalizeLyrics(lyrics) == null &&
      (coverBytes == null || coverBytes!.isEmpty) &&
      _positiveInt(year) == null &&
      _positiveInt(trackNumber) == null;

  /// 标准 copyWith；传入 null 表示保持原值，不支持主动清空某个字段。
  AudioTagMetadata copyWith({
    String? title,
    String? artist,
    String? album,
    String? albumArtist,
    String? lyrics,
    Uint8List? coverBytes,
    String? coverMime,
    int? year,
    int? trackNumber,
  }) {
    return AudioTagMetadata(
      title: title ?? this.title,
      artist: artist ?? this.artist,
      album: album ?? this.album,
      albumArtist: albumArtist ?? this.albumArtist,
      lyrics: lyrics ?? this.lyrics,
      coverBytes: coverBytes ?? this.coverBytes,
      coverMime: coverMime ?? this.coverMime,
      year: year ?? this.year,
      trackNumber: trackNumber ?? this.trackNumber,
    );
  }
}

/// [writeAudioTagsToFile] 的结果；根代理据此决定是否/如何记录保存链路日志。
class AudioTagWriteResult {
  const AudioTagWriteResult({
    required this.applied,
    required this.format,
    required this.writtenFields,
    required this.skippedReason,
    required this.unsupported,
  });

  /// 是否已把重写后的字节原子替换回原文件。
  ///
  /// 纯内存入口 [writeAudioTagsBytes] 没有该结果；文件入口在内容未变化、
  /// 元数据为空或扩展名不受支持时返回 false，原文件保持一个字节都不动。
  final bool applied;

  /// 归一化后的格式：`flac`、`mp3`；不受支持时为原扩展名（空则 `unknown`）。
  final String format;

  /// 本次元数据对应的逻辑字段，取值：`title`、`artist`、`album`、`albumArtist`、
  /// `lyrics`、`year`、`trackNumber`、`cover`。
  /// `unsupported-format`/`empty-metadata` 时为空；`unchanged` 时仍列出已就位字段。
  final List<String> writtenFields;

  /// 未写入的原因：`unsupported-format`、`empty-metadata`、`unchanged`；
  /// 成功写入时为 null。
  final String? skippedReason;

  /// 扩展名是否不受支持（ogg/opus/m4a/aac/wav/ape/wv/dsf/aiff 等均不处理）。
  final bool unsupported;

  bool get skipped => !applied;

  @override
  String toString() =>
      'AudioTagWriteResult(applied: $applied, format: $format, '
      'writtenFields: $writtenFields, skippedReason: $skippedReason, '
      'unsupported: $unsupported)';
}

/// 支持写入标签的扩展名（不含点、已小写）。
const Set<String> _supportedAudioTagFormats = <String>{'flac', 'mp3'};

/// FLAC 块头中 24 位长度字段的上限。
const int _flacMaxBlockLength = 0xFFFFFF;

/// FLAC 块头高位的 last-metadata-block 标志。
const int _flacLastBlockFlag = 0x80;

/// FLAC 元数据块类型：Vorbis Comment。
const int _flacVorbisComment = 4;

/// FLAC 元数据块类型：PICTURE。
const int _flacPicture = 6;

/// FLAC PICTURE 中的封面类型：3 = 文件正面封面。
const int _flacPictureFrontCover = 3;

/// 写入的 Vorbis Comment vendor 标识。
const String _tagVendor = 'MD3Music';

/// 由写入器管理的 Vorbis Comment 键（大小写不敏感）；其余旧自定义字段会保留。
const Set<String> _managedVorbisKeys = <String>{
  'TITLE',
  'ARTIST',
  'ALBUM',
  'ALBUMARTIST',
  'LYRICS',
  'YEAR',
  'TRACKNUMBER',
};

/// ID3v2.3 标签中的填充字节数。便于其它标签软件原地修改帧，不属于任何帧。
const int _id3PaddingLength = 1024;

/// ID3v2 synchsafe 长度可表示的最大值（28 位）。
const int _id3MaxTagBodyLength = 0x0FFFFFFF;

int _tempFileSequence = 0;

final RegExp _lineBreakPattern = RegExp(r'\r\n|\r|\n');

/// 单行文本规范：去除 NUL、把换行折叠为空格并 trim；空白返回 null。
String? _normalizeText(String? raw) {
  if (raw == null) return null;
  final cleaned = raw
      .replaceAll('\u0000', '')
      .replaceAll(_lineBreakPattern, ' ')
      .trim();
  return cleaned.isEmpty ? null : cleaned;
}

/// 歌词规范：去除 NUL、统一为 `\n` 换行并 trim；空白返回 null。
String? _normalizeLyrics(String? raw) {
  if (raw == null) return null;
  final cleaned = raw
      .replaceAll('\u0000', '')
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .trim();
  return cleaned.isEmpty ? null : cleaned;
}

int? _positiveInt(int? value) {
  if (value == null || value <= 0) return null;
  return value;
}

String _normalizeExtension(String extension) {
  var normalized = extension.trim().toLowerCase();
  while (normalized.startsWith('.')) {
    normalized = normalized.substring(1);
  }
  return normalized;
}

List<String> _collectWrittenFields(AudioTagMetadata metadata) {
  final fields = <String>[];
  if (_normalizeText(metadata.title) != null) fields.add('title');
  if (_normalizeText(metadata.artist) != null) fields.add('artist');
  if (_normalizeText(metadata.album) != null) fields.add('album');
  if (_normalizeText(metadata.albumArtist) != null) fields.add('albumArtist');
  if (_normalizeLyrics(metadata.lyrics) != null) fields.add('lyrics');
  if (_positiveInt(metadata.year) != null) fields.add('year');
  if (_positiveInt(metadata.trackNumber) != null) {
    fields.add('trackNumber');
  }
  if (metadata.coverBytes != null && metadata.coverBytes!.isNotEmpty) {
    fields.add('cover');
  }
  return fields;
}

class _ResolvedCover {
  const _ResolvedCover(this.bytes, this.mime);

  final Uint8List bytes;
  final String mime;
}

String? _sniffCoverMime(Uint8List bytes) {
  // JPEG SOI + 第一个标记的高位：FF D8 FF。
  if (bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF) {
    return 'image/jpeg';
  }
  // PNG 完整 8 字节签名，避免把普通数据误判成图片。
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

_ResolvedCover? _resolveCover(AudioTagMetadata metadata) {
  final raw = metadata.coverBytes;
  if (raw == null || raw.isEmpty) return null;
  final declared = metadata.coverMime?.split(';').first.trim().toLowerCase();
  String? mime;
  if (declared == 'image/jpeg' || declared == 'image/jpg') {
    mime = 'image/jpeg';
  } else if (declared == 'image/png') {
    mime = 'image/png';
  } else {
    mime = _sniffCoverMime(raw);
  }
  if (mime == null) {
    throw ArgumentError.value(
      metadata.coverMime,
      'metadata.coverMime',
      '仅支持 image/jpeg 与 image/png 封面；MIME 缺失或不受支持时按 JPEG/PNG 魔数识别',
    );
  }
  return _ResolvedCover(raw, mime);
}

bool _bytesEqual(Uint8List a, Uint8List b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// 小端/大端整数与零填充的顺序写入器。
class _ByteWriter {
  final BytesBuilder _builder = BytesBuilder(copy: false);

  void u8(int value) {
    _builder.addByte(value & 0xFF);
  }

  void u32le(int value) {
    _builder.addByte(value & 0xFF);
    _builder.addByte((value >> 8) & 0xFF);
    _builder.addByte((value >> 16) & 0xFF);
    _builder.addByte((value >> 24) & 0xFF);
  }

  void u32be(int value) {
    _builder.addByte((value >> 24) & 0xFF);
    _builder.addByte((value >> 16) & 0xFF);
    _builder.addByte((value >> 8) & 0xFF);
    _builder.addByte(value & 0xFF);
  }

  void add(List<int> bytes) {
    _builder.add(bytes);
  }

  void zero(int count) {
    if (count > 0) _builder.add(Uint8List(count));
  }

  Uint8List takeBytes() => _builder.takeBytes();
}

/// 带边界检查的大端/小端读取器；越界统一抛 [FormatException]。
class _ByteReader {
  _ByteReader(this.bytes);

  final Uint8List bytes;
  int offset = 0;

  int get remaining => bytes.length - offset;

  void _require(int count) {
    if (count < 0 || offset + count > bytes.length) {
      throw const FormatException('音频标签数据被截断或长度越界');
    }
  }

  int readU8() {
    _require(1);
    return bytes[offset++];
  }

  int readU24be() {
    _require(3);
    final value = (bytes[offset] << 16) |
        (bytes[offset + 1] << 8) |
        bytes[offset + 2];
    offset += 3;
    return value;
  }

  int readU32le() {
    _require(4);
    final value = bytes[offset] |
        (bytes[offset + 1] << 8) |
        (bytes[offset + 2] << 16) |
        (bytes[offset + 3] << 24);
    offset += 4;
    return value;
  }

  Uint8List readBytes(int count) {
    _require(count);
    final view = Uint8List.sublistView(bytes, offset, offset + count);
    offset += count;
    return view;
  }
}

class _TagPayload {
  const _TagPayload(this.bytes);

  final Uint8List bytes;
}

class _FlacBlock {
  const _FlacBlock({
    required this.type,
    required this.payload,
    required this.isLast,
  });

  final int type;
  final Uint8List payload;
  final bool isLast;
}

class _PreparedTagWrite {
  const _PreparedTagWrite({
    required this.bytes,
    required this.format,
    required this.unsupported,
    required this.writtenFields,
    required this.skippedReason,
    required this.changed,
  });

  final Uint8List bytes;
  final String format;
  final bool unsupported;
  final List<String> writtenFields;
  final String? skippedReason;
  final bool changed;
}

_PreparedTagWrite _prepareTagWrite(
  Uint8List bytes,
  String extension,
  AudioTagMetadata metadata,
) {
  final format = _normalizeExtension(extension);
  if (!_supportedAudioTagFormats.contains(format)) {
    return _PreparedTagWrite(
      bytes: bytes,
      format: format.isEmpty ? 'unknown' : format,
      unsupported: true,
      writtenFields: const <String>[],
      skippedReason: 'unsupported-format',
      changed: false,
    );
  }
  if (metadata.isEmpty) {
    return _PreparedTagWrite(
      bytes: bytes,
      format: format,
      unsupported: false,
      writtenFields: const <String>[],
      skippedReason: 'empty-metadata',
      changed: false,
    );
  }
  final payload = format == 'flac'
      ? _buildFlacPayload(bytes, metadata)
      : _buildMp3Payload(bytes, metadata);
  return _PreparedTagWrite(
    bytes: payload.bytes,
    format: format,
    unsupported: false,
    writtenFields: List<String>.unmodifiable(_collectWrittenFields(metadata)),
    skippedReason: null,
    changed: !_bytesEqual(bytes, payload.bytes),
  );
}

/// 纯内存写入音频标签，返回完整的新字节序列。
///
/// [extension] 大小写不敏感，可带或不带前导点。`flac` 与 `mp3` 以外的格式、
/// 没有任何有效字段的 [metadata] 都原样返回同一个 [bytes] 实例，不破坏数据。
/// 受支持的格式在遇到空文件、损坏的标签头/块、越界的块长度时抛出
/// [FormatException]；封面 MIME 无法识别时抛出 [ArgumentError]。
/// 调用方（根代理）应捕获这些异常并继续保存原始音频。
Uint8List writeAudioTagsBytes(
  Uint8List bytes, {
  required String extension,
  required AudioTagMetadata metadata,
}) {
  final prepared = _prepareTagWrite(bytes, extension, metadata);
  return prepared.changed ? prepared.bytes : bytes;
}

/// 把音频标签写入磁盘文件：同目录写临时文件并以 rename 原子替换。
///
/// - 不受支持的扩展名或空元数据不会读取/修改原文件；
/// - 重写结果与原文件完全一致时也不落盘（`skippedReason == 'unchanged'`）；
/// - 临时文件使用独占的随机后缀名，写入失败/rename 失败时尽力删除，原文件不动；
/// - POSIX 平台在 rename 前尽力用 `chmod` 恢复原文件权限位（标准 dart:io 没有
///   设置权限的 API），Windows 不做额外处理；
/// - 原文件不存在、无权限或损坏时异常向上抛出，由调用方决定是否忽略标签失败。
Future<AudioTagWriteResult> writeAudioTagsToFile(
  File file, {
  required String extension,
  required AudioTagMetadata metadata,
}) async {
  final format = _normalizeExtension(extension);
  if (!_supportedAudioTagFormats.contains(format)) {
    return AudioTagWriteResult(
      applied: false,
      format: format.isEmpty ? 'unknown' : format,
      writtenFields: const <String>[],
      skippedReason: 'unsupported-format',
      unsupported: true,
    );
  }
  if (metadata.isEmpty) {
    return AudioTagWriteResult(
      applied: false,
      format: format,
      writtenFields: const <String>[],
      skippedReason: 'empty-metadata',
      unsupported: false,
    );
  }
  final original = await file.readAsBytes();
  final prepared = _prepareTagWrite(original, extension, metadata);
  if (prepared.skippedReason != null) {
    return AudioTagWriteResult(
      applied: false,
      format: prepared.format,
      writtenFields: prepared.writtenFields,
      skippedReason: prepared.skippedReason,
      unsupported: prepared.unsupported,
    );
  }
  if (!prepared.changed) {
    return AudioTagWriteResult(
      applied: false,
      format: prepared.format,
      writtenFields: prepared.writtenFields,
      skippedReason: 'unchanged',
      unsupported: false,
    );
  }
  final originalMode = (await file.stat()).mode;
  await _replaceFileAtomically(file, prepared.bytes, originalMode);
  return AudioTagWriteResult(
    applied: true,
    format: prepared.format,
    writtenFields: prepared.writtenFields,
    skippedReason: null,
    unsupported: false,
  );
}

Future<void> _replaceFileAtomically(
  File target,
  Uint8List bytes,
  int originalMode,
) async {
  final unique = '${pid}-${DateTime.now().microsecondsSinceEpoch}-'
      '${_tempFileSequence++}';
  final temp = File('${target.path}.md3tag-$unique.tmp');
  var renamed = false;
  try {
    await temp.writeAsBytes(bytes, mode: FileMode.writeOnly, flush: true);
    if (!Platform.isWindows) {
      await _copyPosixPermissions(temp.path, originalMode);
    }
    await temp.rename(target.path);
    renamed = true;
  } finally {
    if (!renamed) {
      try {
        if (await temp.exists()) await temp.delete();
      } catch (_) {
        // 清理临时文件是尽力而为，不能掩盖导致写入失败的原始异常。
      }
    }
  }
}

Future<void> _copyPosixPermissions(String path, int originalMode) async {
  final permissions = (originalMode & 0x1FF).toRadixString(8);
  try {
    await Process.run('chmod', <String>[permissions, path]);
  } catch (_) {
    // chmod 不可用或失败时只能放弃恢复权限位，标签写入仍继续。
  }
}

// ---------------------------------------------------------------------------
// FLAC（RFC 9639 / 原 FLAC 规范）
//
// 文件结构：
//   "fLaC"
//   若干 metadata block：1 字节头 (last << 7 | type)、24 位大端长度、payload
//   音频帧字节流（这里完全不解析，原样保留）
//
// 保留 STREAMINFO(type 0) 与其他无关块；移除所有旧 VORBIS_COMMENT(type 4)
// 与旧 PICTURE(type 6)，再写入新的 Vorbis Comment 和封面（若提供）。
// ---------------------------------------------------------------------------

/// 返回重写后的完整 FLAC 字节：新元数据块 + 原音频帧。
_TagPayload _buildFlacPayload(Uint8List bytes, AudioTagMetadata metadata) {
  if (bytes.length < 4 ||
      bytes[0] != 0x66 || // f
      bytes[1] != 0x4C || // L
      bytes[2] != 0x61 || // a
      bytes[3] != 0x43) { // C
    throw const FormatException('FLAC 文件缺少 fLaC 魔数，可能为空文件或已损坏');
  }
  // 先验证封面 MIME，避免写完大段数据后才抛参数错误。
  final cover = _resolveCover(metadata);

  final reader = _ByteReader(bytes)..offset = 4;
  final first = _readFlacBlock(reader);
  if (first.type != 0 || first.payload.length != 34) {
    throw const FormatException('FLAC 首个元数据块必须是长度 34 的 STREAMINFO');
  }
  final otherBlocks = <_FlacBlock>[];
  final preservedComments = <Uint8List>[];
  var lastSeen = first.isLast;
  while (!lastSeen) {
    final block = _readFlacBlock(reader);
    if (block.type == _flacVorbisComment) {
      // 旧注释块整体丢弃，仅带走非本写入器管理的自定义键。
      preservedComments.addAll(_preservedVorbisComments(block.payload));
    } else if (block.type == _flacPicture) {
      // 旧图片块全部丢弃，避免重写后出现多张封面/重复图片。
    } else {
      otherBlocks.add(block);
    }
    lastSeen = block.isLast;
  }
  // 所有块的最后一个块结束后紧跟音频帧；不解析帧内容，原样拼接。
  final audioFrames = Uint8List.sublistView(bytes, reader.offset);

  final commentPayload = _buildVorbisCommentPayload(
    metadata,
    preservedComments,
  );
  final newBlocks = <_FlacBlock>[
    // STREAMINFO 的 34 字节 payload 与头部类型原样保留；last 标志在重建时重算。
    _FlacBlock(type: first.type, payload: first.payload, isLast: false),
    _FlacBlock(
      type: _flacVorbisComment,
      payload: commentPayload,
      isLast: false,
    ),
    if (cover != null)
      _FlacBlock(
        type: _flacPicture,
        payload: _buildFlacPicturePayload(cover),
        isLast: false,
      ),
    ...otherBlocks,
  ];

  final writer = _ByteWriter();
  writer.add(const <int>[0x66, 0x4C, 0x61, 0x43]);
  for (var i = 0; i < newBlocks.length; i++) {
    _writeFlacBlock(writer, newBlocks[i], i == newBlocks.length - 1);
  }
  writer.add(audioFrames);
  return _TagPayload(writer.takeBytes());
}

_FlacBlock _readFlacBlock(_ByteReader reader) {
  final header = reader.readU8();
  final isLast = (header & _flacLastBlockFlag) != 0;
  final type = header & 0x7F;
  final length = reader.readU24be();
  // readBytes 内部做边界检查；长度超过剩余数据时抛 FormatException。
  final payload = reader.readBytes(length);
  return _FlacBlock(type: type, payload: payload, isLast: isLast);
}

void _writeFlacBlock(_ByteWriter writer, _FlacBlock block, bool isLast) {
  final length = block.payload.length;
  if (length > _flacMaxBlockLength) {
    throw const FormatException('FLAC 元数据块长度超过 24 位上限（0xFFFFFF）');
  }
  writer.u8((isLast ? _flacLastBlockFlag : 0) | (block.type & 0x7F));
  writer.u8((length >> 16) & 0xFF);
  writer.u8((length >> 8) & 0xFF);
  writer.u8(length & 0xFF);
  writer.add(block.payload);
}

/// 从旧 VORBIS_COMMENT payload 中尽力解析可保留的自定义字段（原始 UTF-8 字节）。
///
/// 旧块损坏时不会让整个写入失败：最多丢掉损坏块里剩余的自定义字段，因为
/// 该块本来就会被新块替换。每个字段都带小端 32 位长度；循环次数受 payload
/// 剩余长度约束，不会被伪造的超大 count 拖入死循环。
List<Uint8List> _preservedVorbisComments(Uint8List payload) {
  final preserved = <Uint8List>[];
  final reader = _ByteReader(payload);
  try {
    if (reader.remaining < 4) return preserved;
    final vendorLength = reader.readU32le();
    if (vendorLength > reader.remaining) return preserved;
    reader.readBytes(vendorLength);
    if (reader.remaining < 4) return preserved;
    final count = reader.readU32le();
    final maxPossible = reader.remaining ~/ 4;
    final limit = count <= maxPossible ? count : maxPossible;
    for (var i = 0; i < limit; i++) {
      if (reader.remaining < 4) break;
      final length = reader.readU32le();
      if (length > reader.remaining) break;
      final raw = reader.readBytes(length);
      final text = utf8.decode(raw, allowMalformed: true);
      final equalsIndex = text.indexOf('=');
      final key = equalsIndex < 0
          ? ''
          : text.substring(0, equalsIndex).toUpperCase();
      if (!_managedVorbisKeys.contains(key)) {
        // 拷贝成独立字节，避免保留对旧 payload 的视图引用。
        preserved.add(Uint8List.fromList(raw));
      }
    }
  } on FormatException {
    // 旧注释块损坏：保留已解析出的自定义字段即可。
  }
  return preserved;
}

Uint8List _buildVorbisCommentPayload(
  AudioTagMetadata metadata,
  List<Uint8List> preserved,
) {
  final vendor = utf8.encode(_tagVendor);
  final comments = <List<int>>[];
  void addComment(String key, String? value) {
    if (value == null) return;
    comments.add(utf8.encode('$key=$value'));
  }

  addComment('TITLE', _normalizeText(metadata.title));
  addComment('ARTIST', _normalizeText(metadata.artist));
  addComment('ALBUM', _normalizeText(metadata.album));
  addComment('ALBUMARTIST', _normalizeText(metadata.albumArtist));
  addComment('LYRICS', _normalizeLyrics(metadata.lyrics));
  final year = _positiveInt(metadata.year);
  if (year != null) addComment('YEAR', year.toString());
  final trackNumber = _positiveInt(metadata.trackNumber);
  if (trackNumber != null) {
    addComment('TRACKNUMBER', trackNumber.toString());
  }
  comments.addAll(preserved);

  final writer = _ByteWriter();
  writer.u32le(vendor.length);
  writer.add(vendor);
  writer.u32le(comments.length);
  for (final comment in comments) {
    writer.u32le(comment.length);
    writer.add(comment);
  }
  final payload = writer.takeBytes();
  if (payload.length > _flacMaxBlockLength) {
    throw const FormatException('FLAC VORBIS_COMMENT 超过 24 位块长度上限');
  }
  return payload;
}

/// FLAC PICTURE 块 payload（所有整数均为大端 32 位）：
///   type(3=front cover) | MIME len + MIME(ASCII) | desc len + desc(UTF-8) |
///   width | height | depth | colors | data len + data
/// 尺寸/色深/调色板数填 0 是规范允许的“未知”。
Uint8List _buildFlacPicturePayload(_ResolvedCover cover) {
  final mime = ascii.encode(cover.mime);
  final description = utf8.encode('');
  final writer = _ByteWriter();
  writer.u32be(_flacPictureFrontCover);
  writer.u32be(mime.length);
  writer.add(mime);
  writer.u32be(description.length);
  writer.add(description);
  writer.u32be(0); // width：未知
  writer.u32be(0); // height：未知
  writer.u32be(0); // color depth：未知
  writer.u32be(0); // indexed colors：未知
  writer.u32be(cover.bytes.length);
  writer.add(cover.bytes);
  final payload = writer.takeBytes();
  if (payload.length > _flacMaxBlockLength) {
    throw const FormatException('FLAC PICTURE 超过 24 位块长度上限');
  }
  return payload;
}

// ---------------------------------------------------------------------------
// MP3 / ID3v2.3
//
// 文件结构：可选 ID3v2 标签头 + 音频帧。这里只处理 ID3v2：
// - 文件以 "ID3" 开头时按头部 synchsafe size 整体剥离旧标签（v2.2/v2.3/v2.4
//   均可剥离；v2.4 footer 额外占 10 字节），只保留其后的音频帧字节；
// - 新写 ID3v2.3 标签：10 字节头 + 若干帧 + 1024 字节零填充。
//   ID3v2.3 不支持 UTF-8，所有文本帧用 encoding=1（UTF-16 + BOM）。
// ---------------------------------------------------------------------------

_TagPayload _buildMp3Payload(Uint8List bytes, AudioTagMetadata metadata) {
  if (bytes.isEmpty) throw const FormatException('MP3 数据为空');
  final cover = _resolveCover(metadata);

  var audioOffset = 0;
  if (bytes.length >= 3 &&
      bytes[0] == 0x49 && // I
      bytes[1] == 0x44 && // D
      bytes[2] == 0x33) { // 3
    audioOffset = _existingId3v2Length(bytes);
  }
  // 只移除 ID3v2 标签本身，MPEG 帧（以及尾部的 ID3v1/APEv2 等字节）原样保留。
  final audio = Uint8List.sublistView(bytes, audioOffset);

  final frames = _ByteWriter();
  void addTextFrame(String id, String? raw) {
    final value = _normalizeText(raw);
    if (value == null) return;
    _writeId3Frame(frames, id, _encodeUtf16TextPayload(value));
  }

  addTextFrame('TIT2', metadata.title);
  addTextFrame('TPE1', metadata.artist);
  addTextFrame('TALB', metadata.album);
  addTextFrame('TPE2', metadata.albumArtist);
  final year = _positiveInt(metadata.year);
  if (year != null) addTextFrame('TYER', year.toString());
  final trackNumber = _positiveInt(metadata.trackNumber);
  if (trackNumber != null) addTextFrame('TRCK', trackNumber.toString());

  final lyrics = _normalizeLyrics(metadata.lyrics);
  if (lyrics != null) {
    _writeId3Frame(frames, 'USLT', _buildUsltPayload(lyrics));
  }
  if (cover != null) {
    _writeId3Frame(frames, 'APIC', _buildApicPayload(cover));
  }
  final frameBytes = frames.takeBytes();

  final tagBodyLength = frameBytes.length + _id3PaddingLength;
  if (tagBodyLength > _id3MaxTagBodyLength) {
    throw const FormatException('ID3v2.3 标签正文超过 synchsafe 长度上限');
  }
  final writer = _ByteWriter();
  // "ID3" + 主版本 3 + 修订号 0 + flags 0（无 unsync/扩展头/实验位）。
  writer.add(const <int>[0x49, 0x44, 0x33, 0x03, 0x00, 0x00]);
  _writeSynchsafe(writer, tagBodyLength);
  writer.add(frameBytes);
  writer.zero(_id3PaddingLength);
  writer.add(audio);
  return _TagPayload(writer.takeBytes());
}

/// 计算已有 ID3v2 标签占用的总字节数（含 10 字节头与可能的 v2.4 footer）。
int _existingId3v2Length(Uint8List bytes) {
  if (bytes.length < 10) {
    throw const FormatException('ID3v2 标签头不完整');
  }
  final majorVersion = bytes[3];
  if (majorVersion < 2 || majorVersion > 4) {
    throw const FormatException('不支持或已损坏的 ID3v2 主版本');
  }
  final flags = bytes[5];
  var bodySize = 0;
  for (var i = 6; i < 10; i++) {
    final octet = bytes[i];
    if ((octet & 0x80) != 0) {
      throw const FormatException('ID3v2 标签长度不是合法的 synchsafe 编码');
    }
    bodySize = (bodySize << 7) | octet;
  }
  var total = 10 + bodySize;
  // ID3v2.4 的 footer 不在头部声明的大小内，位于正文之后，额外 10 字节。
  if (majorVersion == 4 && (flags & 0x10) != 0) {
    total += 10;
  }
  if (total > bytes.length) {
    throw const FormatException('ID3v2 标签长度超出文件范围');
  }
  return total;
}

/// synchsafe 整数：每个字节只使用低 7 位，高位恒为 0。
void _writeSynchsafe(_ByteWriter writer, int value) {
  if (value < 0 || value > _id3MaxTagBodyLength) {
    throw const FormatException('ID3v2 synchsafe 长度超出 28 位可表示范围');
  }
  writer.u8((value >> 21) & 0x7F);
  writer.u8((value >> 14) & 0x7F);
  writer.u8((value >> 7) & 0x7F);
  writer.u8(value & 0x7F);
}

/// ID3v2.3 帧头：4 字节 ASCII ID + 4 字节大端正文长度（非 synchsafe）+ 2 字节 flags(0)。
void _writeId3Frame(_ByteWriter writer, String id, List<int> payload) {
  assert(id.length == 4);
  if (payload.length > 0xFFFFFFFF) {
    throw const FormatException('ID3v2.3 帧长度超过 32 位上限');
  }
  writer.add(ascii.encode(id));
  writer.u32be(payload.length);
  writer.u8(0x00);
  writer.u8(0x00);
  writer.add(payload);
}

/// 把 Dart UTF-16 码元写成小端字节。String.codeUnits 保留代理对（emoji 等）。
void _writeUtf16Le(_ByteWriter writer, String text) {
  for (final unit in text.codeUnits) {
    writer.u8(unit & 0xFF);
    writer.u8((unit >> 8) & 0xFF);
  }
}

/// 文本帧正文：encoding=0x01（UTF-16 with BOM）+ FF FE（小端 BOM）+ 文本。
Uint8List _encodeUtf16TextPayload(String text) {
  final writer = _ByteWriter();
  writer.u8(0x01);
  writer.u8(0xFF);
  writer.u8(0xFE);
  _writeUtf16Le(writer, text);
  return writer.takeBytes();
}

/// USLT 正文：
///   encoding(0x01) | language("und") | 空描述 + 0x0000 终止 |
///   lyrics（FF FE BOM + UTF-16LE 文本）
/// 只写原文；翻译若存在由聚合器作为诊断保留，不在这里拼接。
Uint8List _buildUsltPayload(String lyrics) {
  final writer = _ByteWriter();
  writer.u8(0x01);
  writer.add(ascii.encode('und'));
  // 空描述：encoding=1 下用两个 0 字节作为终止符；后面紧跟歌词的 BOM。
  writer.u8(0x00);
  writer.u8(0x00);
  writer.u8(0xFF);
  writer.u8(0xFE);
  _writeUtf16Le(writer, lyrics);
  return writer.takeBytes();
}

/// APIC 正文：
///   encoding(0x00=ISO-8859-1) | MIME(ASCII) + 0x00 | picture type(3=front) |
///   description 空 + 0x00 | 图片原始字节
Uint8List _buildApicPayload(_ResolvedCover cover) {
  final writer = _ByteWriter();
  writer.u8(0x00);
  writer.add(ascii.encode(cover.mime));
  writer.u8(0x00);
  writer.u8(0x03);
  writer.u8(0x00);
  writer.add(cover.bytes);
  return writer.takeBytes();
}
