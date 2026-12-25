import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/services/audio_tag_writer.dart';

// ---------------------------------------------------------------------------
// 测试侧独立实现的格式辅助（不调用被测写入器的私有实现，避免“自己验自己”）。
// ---------------------------------------------------------------------------

Uint8List _concat(List<List<int>> parts) {
  final builder = BytesBuilder(copy: false);
  for (final part in parts) {
    builder.add(part);
  }
  return builder.takeBytes();
}

List<int> _u32le(int value) => <int>[
  value & 0xFF,
  (value >> 8) & 0xFF,
  (value >> 16) & 0xFF,
  (value >> 24) & 0xFF,
];

List<int> _u32be(int value) => <int>[
  (value >> 24) & 0xFF,
  (value >> 16) & 0xFF,
  (value >> 8) & 0xFF,
  value & 0xFF,
];

List<int> _synchsafeBytes(int value) => <int>[
  (value >> 21) & 0x7F,
  (value >> 14) & 0x7F,
  (value >> 7) & 0x7F,
  value & 0x7F,
];

Uint8List _streamInfo() =>
    Uint8List.fromList(List<int>.generate(34, (i) => (i * 7 + 3) & 0xFF));

Uint8List _fakeFlacAudio() => Uint8List.fromList(<int>[
  0xFF, 0xF8, 0x69, 0x08, 0x00, 0x00, 0x12, 0x34,
  ...List<int>.generate(53, (i) => (i * 11 + 1) & 0xFF),
]);

Uint8List _fakeMpegFrames() => Uint8List.fromList(<int>[
  0xFF, 0xFB, 0x90, 0x64, 0x00, 0x00, 0x00, 0x00,
  ...List<int>.generate(64, (i) => (0x80 + i) & 0xFF),
  0xFF, 0xFB, 0x90, 0x64,
]);

Uint8List _jpegBytes() => Uint8List.fromList(<int>[
  0xFF, 0xD8, 0xFF, 0xE0,
  ...List<int>.generate(40, (i) => (i * 5 + 7) & 0xFF),
]);

Uint8List _pngBytes() => Uint8List.fromList(<int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  ...List<int>.generate(33, (i) => (i * 3 + 11) & 0xFF),
]);

Uint8List _flacBlock(int type, List<int> payload, {bool last = false}) {
  final length = payload.length;
  return Uint8List.fromList(<int>[
    (last ? 0x80 : 0) | (type & 0x7F),
    (length >> 16) & 0xFF,
    (length >> 8) & 0xFF,
    length & 0xFF,
    ...payload,
  ]);
}

Uint8List _flacFile(List<Uint8List> blocks, Uint8List audio) {
  return _concat(<List<int>>[
    ascii.encode('fLaC'),
    ...blocks,
    audio,
  ]);
}

Uint8List _vorbisCommentPayload({
  String vendor = 'legacy-vendor',
  required List<String> comments,
}) {
  final vendorBytes = utf8.encode(vendor);
  final parts = <List<int>>[
    _u32le(vendorBytes.length),
    vendorBytes,
    _u32le(comments.length),
  ];
  for (final comment in comments) {
    final bytes = utf8.encode(comment);
    parts.add(_u32le(bytes.length));
    parts.add(bytes);
  }
  return _concat(parts);
}

Uint8List _flacPicturePayload({
  required String mime,
  required Uint8List data,
  String description = '',
}) {
  final mimeBytes = ascii.encode(mime);
  final descriptionBytes = utf8.encode(description);
  return _concat(<List<int>>[
    _u32be(3),
    _u32be(mimeBytes.length),
    mimeBytes,
    _u32be(descriptionBytes.length),
    descriptionBytes,
    _u32be(0),
    _u32be(0),
    _u32be(0),
    _u32be(0),
    _u32be(data.length),
    data,
  ]);
}

Uint8List _legacyId3Tag({
  int majorVersion = 3,
  int flags = 0,
  String marker = 'OLD_TAG_SHOULD_BE_STRIPPED',
}) {
  final body = <int>[
    ...ascii.encode(marker),
    ...List<int>.generate(24, (i) => i + 1),
  ];
  final parts = <List<int>>[
    <int>[0x49, 0x44, 0x33, majorVersion, 0x00, flags],
    _synchsafeBytes(body.length),
    body,
  ];
  if (majorVersion == 4 && (flags & 0x10) != 0) {
    // ID3v2.4 footer（10 字节）不在头部 size 内，必须被一并剥离。
    parts.add(<int>[
      0x33, 0x44, 0x49, 0x04, 0x00, 0x10,
      ..._synchsafeBytes(body.length),
    ]);
  }
  return _concat(parts);
}

int _indexOfBytes(Uint8List haystack, List<int> needle) {
  if (needle.isEmpty) return 0;
  for (var i = 0; i + needle.length <= haystack.length; i++) {
    var matched = true;
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) {
        matched = false;
        break;
      }
    }
    if (matched) return i;
  }
  return -1;
}

class _ParsedFlacBlock {
  _ParsedFlacBlock(this.type, this.last, this.payload);

  final int type;
  final bool last;
  final Uint8List payload;
}

class _ParsedFlac {
  _ParsedFlac(this.blocks, this.audio);

  final List<_ParsedFlacBlock> blocks;
  final Uint8List audio;

  List<int> get types => blocks.map((b) => b.type).toList();
}

_ParsedFlac _parseFlac(Uint8List data) {
  expect(data.length >= 4, isTrue, reason: 'FLAC 至少要有 4 字节魔数');
  expect(String.fromCharCodes(data.sublist(0, 4)), 'fLaC');
  var offset = 4;
  final blocks = <_ParsedFlacBlock>[];
  while (true) {
    expect(offset + 4 <= data.length, isTrue, reason: 'FLAC 元数据块头被截断');
    final header = data[offset];
    final last = (header & 0x80) != 0;
    final type = header & 0x7F;
    final length =
        (data[offset + 1] << 16) | (data[offset + 2] << 8) | data[offset + 3];
    offset += 4;
    expect(offset + length <= data.length, isTrue, reason: 'FLAC 块正文越界');
    final payload = Uint8List.fromList(
      data.sublist(offset, offset + length),
    );
    offset += length;
    blocks.add(_ParsedFlacBlock(type, last, payload));
    if (last) break;
  }
  return _ParsedFlac(blocks, Uint8List.fromList(data.sublist(offset)));
}

class _ParsedVorbis {
  _ParsedVorbis(this.vendor, this.comments);

  final String vendor;
  final List<String> comments;
}

_ParsedVorbis _parseVorbisComment(Uint8List payload) {
  var offset = 0;
  int readLength() {
    expect(offset + 4 <= payload.length, isTrue);
    final value = payload[offset] |
        (payload[offset + 1] << 8) |
        (payload[offset + 2] << 16) |
        (payload[offset + 3] << 24);
    offset += 4;
    return value;
  }

  String readString() {
    final length = readLength();
    expect(offset + length <= payload.length, isTrue);
    final value = utf8.decode(payload.sublist(offset, offset + length));
    offset += length;
    return value;
  }

  final vendor = readString();
  final count = readLength();
  final comments = <String>[for (var i = 0; i < count; i++) readString()];
  expect(offset, payload.length, reason: 'VORBIS_COMMENT 不应有多余尾字节');
  return _ParsedVorbis(vendor, comments);
}

class _ParsedPicture {
  _ParsedPicture({
    required this.type,
    required this.mime,
    required this.description,
    required this.width,
    required this.height,
    required this.depth,
    required this.colors,
    required this.data,
  });

  final int type;
  final String mime;
  final String description;
  final int width;
  final int height;
  final int depth;
  final int colors;
  final Uint8List data;
}

_ParsedPicture _parseFlacPicture(Uint8List payload) {
  var offset = 0;
  int readU32() {
    expect(offset + 4 <= payload.length, isTrue);
    final value = (payload[offset] << 24) |
        (payload[offset + 1] << 16) |
        (payload[offset + 2] << 8) |
        payload[offset + 3];
    offset += 4;
    return value;
  }

  final type = readU32();
  final mimeLength = readU32();
  expect(offset + mimeLength <= payload.length, isTrue);
  final mime = ascii.decode(payload.sublist(offset, offset + mimeLength));
  offset += mimeLength;
  final descriptionLength = readU32();
  expect(offset + descriptionLength <= payload.length, isTrue);
  final description = utf8.decode(
    payload.sublist(offset, offset + descriptionLength),
  );
  offset += descriptionLength;
  final width = readU32();
  final height = readU32();
  final depth = readU32();
  final colors = readU32();
  final dataLength = readU32();
  expect(offset + dataLength <= payload.length, isTrue);
  final data = Uint8List.fromList(
    payload.sublist(offset, offset + dataLength),
  );
  offset += dataLength;
  expect(offset, payload.length, reason: 'PICTURE 不应有多余尾字节');
  return _ParsedPicture(
    type: type,
    mime: mime,
    description: description,
    width: width,
    height: height,
    depth: depth,
    colors: colors,
    data: data,
  );
}

class _ParsedId3Frame {
  _ParsedId3Frame(this.id, this.size, this.flags, this.payload);

  final String id;
  final int size;
  final int flags;
  final Uint8List payload;
}

class _ParsedId3 {
  _ParsedId3({
    required this.majorVersion,
    required this.revision,
    required this.flags,
    required this.tagSize,
    required this.frames,
    required this.paddingBytes,
    required this.audio,
  });

  final int majorVersion;
  final int revision;
  final int flags;
  final int tagSize;
  final List<_ParsedId3Frame> frames;
  final int paddingBytes;
  final Uint8List audio;

  List<String> get frameIds => frames.map((f) => f.id).toList();

  _ParsedId3Frame? frame(String id) {
    for (final frame in frames) {
      if (frame.id == id) return frame;
    }
    return null;
  }
}

_ParsedId3 _parseId3(Uint8List data) {
  expect(data.length >= 10, isTrue, reason: 'ID3v2 头至少 10 字节');
  expect(String.fromCharCodes(data.sublist(0, 3)), 'ID3');
  final majorVersion = data[3];
  final revision = data[4];
  final flags = data[5];
  final sizeBytes = data.sublist(6, 10);
  for (final b in sizeBytes) {
    expect(b & 0x80, 0, reason: '标签头 size 必须是 synchsafe（高位为 0）');
  }
  final tagSize = (sizeBytes[0] << 21) |
      (sizeBytes[1] << 14) |
      (sizeBytes[2] << 7) |
      sizeBytes[3];
  final tagEnd = 10 + tagSize;
  expect(tagEnd <= data.length, isTrue, reason: 'ID3 标签长度不能超过文件');
  var offset = 10;
  final frames = <_ParsedId3Frame>[];
  var paddingBytes = 0;
  while (offset < tagEnd) {
    if (data[offset] == 0) {
      paddingBytes = tagEnd - offset;
      for (var i = offset; i < tagEnd; i++) {
        expect(data[i], 0, reason: '帧结束后的 padding 必须全为 0');
      }
      offset = tagEnd;
      break;
    }
    expect(offset + 10 <= tagEnd, isTrue, reason: '帧头被截断');
    final id = ascii.decode(data.sublist(offset, offset + 4));
    final frameSize = (data[offset + 4] << 24) |
        (data[offset + 5] << 16) |
        (data[offset + 6] << 8) |
        data[offset + 7];
    final frameFlags = (data[offset + 8] << 8) | data[offset + 9];
    offset += 10;
    expect(offset + frameSize <= tagEnd, isTrue, reason: '帧正文越界');
    final payload = Uint8List.fromList(
      data.sublist(offset, offset + frameSize),
    );
    offset += frameSize;
    frames.add(_ParsedId3Frame(id, frameSize, frameFlags, payload));
  }
  return _ParsedId3(
    majorVersion: majorVersion,
    revision: revision,
    flags: flags,
    tagSize: tagSize,
    frames: frames,
    paddingBytes: paddingBytes,
    audio: Uint8List.fromList(data.sublist(tagEnd)),
  );
}

String _decodeUtf16LeBytes(Uint8List bytes) {
  expect(bytes.length.isEven, isTrue, reason: 'UTF-16LE 字节数必须是偶数');
  final codeUnits = <int>[];
  for (var i = 0; i + 1 < bytes.length; i += 2) {
    codeUnits.add(bytes[i] | (bytes[i + 1] << 8));
  }
  return String.fromCharCodes(codeUnits);
}

String _decodeTextFrame(_ParsedId3Frame frame) {
  final p = frame.payload;
  expect(p.length >= 3, isTrue);
  expect(p[0], 0x01, reason: 'encoding=1（UTF-16 with BOM）');
  expect(p[1], 0xFF);
  expect(p[2], 0xFE);
  return _decodeUtf16LeBytes(p.sublist(3));
}

String _decodeUslt(_ParsedId3Frame frame) {
  final p = frame.payload;
  expect(p.length >= 8, isTrue);
  expect(p[0], 0x01, reason: 'USLT encoding=1');
  expect(ascii.decode(p.sublist(1, 4)), 'und');
  expect(p[4], 0x00, reason: '空 descriptor 的 UTF-16 终止符高位');
  expect(p[5], 0x00, reason: '空 descriptor 的 UTF-16 终止符低位');
  expect(p[6], 0xFF, reason: '歌词正文 BOM');
  expect(p[7], 0xFE);
  return _decodeUtf16LeBytes(p.sublist(8));
}

class _DecodedApic {
  _DecodedApic(this.mime, this.pictureType, this.description, this.data);

  final String mime;
  final int pictureType;
  final String description;
  final Uint8List data;
}

_DecodedApic _decodeApic(_ParsedId3Frame frame) {
  final p = frame.payload;
  expect(p.length >= 4, isTrue);
  expect(p[0], 0x00, reason: 'APIC encoding=0（ISO-8859-1）');
  var cursor = 1;
  var end = p.indexOf(0, cursor);
  expect(end, greaterThan(cursor), reason: 'MIME 以 0 结尾');
  final mime = ascii.decode(p.sublist(cursor, end));
  cursor = end + 1;
  expect(cursor < p.length, isTrue);
  final pictureType = p[cursor++];
  end = p.indexOf(0, cursor);
  expect(end, cursor, reason: '空 description 只占一个 0 字节');
  final description = ascii.decode(p.sublist(cursor, end));
  cursor = end + 1;
  return _DecodedApic(
    mime,
    pictureType,
    description,
    Uint8List.fromList(p.sublist(cursor)),
  );
}

void main() {
  group('AudioTagMetadata', () {
    test('isEmpty 忽略纯空白、空封面与非正数年份/曲号；copyWith 保留未覆盖字段', () {
      final blank = AudioTagMetadata(
        title: '   ',
        artist: '',
        album: '\n',
        albumArtist: ' \t',
        lyrics: '\r\n',
        coverBytes: Uint8List(0),
        coverMime: 'image/png',
        year: 0,
        trackNumber: -3,
      );
      expect(blank.isEmpty, isTrue);
      expect(const AudioTagMetadata().isEmpty, isTrue);
      expect(const AudioTagMetadata(year: 2001).isEmpty, isFalse);
      expect(const AudioTagMetadata(lyrics: '歌词').isEmpty, isFalse);
      expect(
        AudioTagMetadata(coverBytes: _jpegBytes()).isEmpty,
        isFalse,
      );

      const base = AudioTagMetadata(
        title: '旧标题',
        artist: '歌手',
        year: 2001,
      );
      final copied = base.copyWith(title: '新标题', trackNumber: 2);
      expect(copied.title, '新标题');
      expect(copied.artist, '歌手');
      expect(copied.year, 2001);
      expect(copied.trackNumber, 2);
    });
  });

  group('FLAC 标签写入', () {
    const metadata = AudioTagMetadata(
      title: '晴天',
      artist: '周杰伦',
      album: '叶惠美',
      albumArtist: '周杰伦',
      lyrics: '[00:00.00]故事的小黄花\n[00:10.00]从出生那年就飘着',
      coverMime: 'image/png',
      year: 2003,
      trackNumber: 3,
    );

    test('写入 VORBIS_COMMENT 与 PICTURE，STREAMINFO/音频帧原样保留，last 标志仅最后块为 1', () {
      final streamInfo = _streamInfo();
      final audio = _fakeFlacAudio();
      final source = _flacFile(
        <Uint8List>[_flacBlock(0, streamInfo, last: true)],
        audio,
      );
      final cover = _pngBytes();
      final fullMetadata = metadata.copyWith(coverBytes: cover);

      final result = writeAudioTagsBytes(
        source,
        extension: 'FLAC',
        metadata: fullMetadata,
      );
      final parsed = _parseFlac(result);

      expect(parsed.types, <int>[0, 4, 6]);
      expect(parsed.blocks[0].payload, streamInfo);
      for (var i = 0; i < parsed.blocks.length; i++) {
        expect(
          parsed.blocks[i].last,
          i == parsed.blocks.length - 1,
          reason: '只有最后一个元数据块可以带 last 标志（块 $i）',
        );
      }

      final vorbis = _parseVorbisComment(parsed.blocks[1].payload);
      expect(vorbis.vendor, 'MD3Music');
      expect(vorbis.comments, <String>[
        'TITLE=晴天',
        'ARTIST=周杰伦',
        'ALBUM=叶惠美',
        'ALBUMARTIST=周杰伦',
        'LYRICS=[00:00.00]故事的小黄花\n[00:10.00]从出生那年就飘着',
        'YEAR=2003',
        'TRACKNUMBER=3',
      ]);

      final picture = _parseFlacPicture(parsed.blocks[2].payload);
      expect(picture.type, 3, reason: 'front cover');
      expect(picture.mime, 'image/png');
      expect(picture.description, '');
      expect(picture.width, 0);
      expect(picture.height, 0);
      expect(picture.depth, 0);
      expect(picture.colors, 0);
      expect(picture.data, cover);
      expect(parsed.audio, audio);
    });

    test('保留其他块与自定义字段，替换旧注释/旧封面；幂等重写不重复，无新封面时去掉 PICTURE', () {
      final streamInfo = _streamInfo();
      final audio = _fakeFlacAudio();
      final paddingPayload = Uint8List.fromList(List<int>.filled(16, 0));
      final applicationPayload = Uint8List.fromList(<int>[1, 2, 3, 4, 5]);
      final oldPictureData = Uint8List.fromList(<int>[0xDE, 0xAD, 0xBE, 0xEF, 0x99, 0x88]);
      final source = _flacFile(<Uint8List>[
        _flacBlock(0, streamInfo),
        _flacBlock(
          4,
          _vorbisCommentPayload(
            comments: const <String>[
              'TITLE=旧歌名',
              'ARTIST=旧歌手',
              'YEAR=1999',
              'CUSTOM_FIELD=keep me',
              'REPLAYGAIN_TRACK_GAIN=-3.00 dB',
            ],
          ),
        ),
        _flacBlock(1, paddingPayload),
        _flacBlock(
          6,
          _flacPicturePayload(
            mime: 'image/png',
            data: oldPictureData,
            description: 'legacy cover',
          ),
        ),
        _flacBlock(2, applicationPayload, last: true),
      ], audio);

      final cover = _pngBytes();
      final newMetadata = AudioTagMetadata(
        title: '新歌名',
        artist: '新歌手',
        album: '新专辑',
        coverBytes: cover,
        coverMime: 'image/png',
      );
      final first = writeAudioTagsBytes(
        source,
        extension: 'flac',
        metadata: newMetadata,
      );
      final parsedFirst = _parseFlac(first);

      // PADDING(1) 与 APPLICATION(2) 原样保留，新 VORBIS_COMMENT/PICTURE 放在前面。
      expect(parsedFirst.types, <int>[0, 4, 6, 1, 2]);
      expect(parsedFirst.blocks[0].payload, streamInfo);
      expect(parsedFirst.blocks[3].payload, paddingPayload);
      expect(parsedFirst.blocks[4].payload, applicationPayload);
      expect(parsedFirst.audio, audio);
      for (var i = 0; i < parsedFirst.blocks.length; i++) {
        expect(parsedFirst.blocks[i].last, i == parsedFirst.blocks.length - 1);
      }

      final firstVorbis = _parseVorbisComment(parsedFirst.blocks[1].payload);
      expect(firstVorbis.vendor, 'MD3Music');
      expect(firstVorbis.comments, <String>[
        'TITLE=新歌名',
        'ARTIST=新歌手',
        'ALBUM=新专辑',
        'CUSTOM_FIELD=keep me',
        'REPLAYGAIN_TRACK_GAIN=-3.00 dB',
      ]);
      final firstPicture = _parseFlacPicture(parsedFirst.blocks[2].payload);
      expect(firstPicture.data, cover);
      expect(firstPicture.description, '');
      // 旧图片的 tag 类型/描述/数据都不应残留在新图片块里。
      expect(firstPicture.mime, 'image/png');

      // 同一元数据再次写入：输出逐字节相同，块与字段都不重复。
      final second = writeAudioTagsBytes(
        first,
        extension: 'flac',
        metadata: newMetadata,
      );
      expect(second, first);
      final parsedSecond = _parseFlac(second);
      expect(parsedSecond.types, <int>[0, 4, 6, 1, 2]);
      final secondVorbis = _parseVorbisComment(parsedSecond.blocks[1].payload);
      expect(secondVorbis.comments, firstVorbis.comments);
      expect(
        secondVorbis.comments.where((c) => c.startsWith('CUSTOM_FIELD=')).length,
        1,
      );
      expect(secondVorbis.comments.where((c) => c.startsWith('TITLE=')).length, 1);
      expect(parsedSecond.audio, audio);

      // 新元数据没有封面/歌词：旧 PICTURE 与旧 LYRICS 被移除，自定义字段继续保留。
      final third = writeAudioTagsBytes(
        second,
        extension: 'flac',
        metadata: const AudioTagMetadata(title: '再次改名'),
      );
      final parsedThird = _parseFlac(third);
      expect(parsedThird.types, <int>[0, 4, 1, 2]);
      final thirdVorbis = _parseVorbisComment(parsedThird.blocks[1].payload);
      expect(thirdVorbis.comments, <String>[
        'TITLE=再次改名',
        'CUSTOM_FIELD=keep me',
        'REPLAYGAIN_TRACK_GAIN=-3.00 dB',
      ]);
      expect(parsedThird.blocks[2].payload, paddingPayload);
      expect(parsedThird.blocks[3].payload, applicationPayload);
      expect(parsedThird.audio, audio);
      for (var i = 0; i < parsedThird.blocks.length; i++) {
        expect(parsedThird.blocks[i].last, i == parsedThird.blocks.length - 1);
      }
      expect(
        _indexOfBytes(first, oldPictureData),
        -1,
        reason: '旧封面数据不应出现在重写后的文件里',
      );
    });

    test('无封面无歌词时省略对应字段和 PICTURE 块；coverMime 缺失时按 JPEG 魔数识别', () {
      final source = _flacFile(
        <Uint8List>[_flacBlock(0, _streamInfo(), last: true)],
        _fakeFlacAudio(),
      );
      final withoutCover = writeAudioTagsBytes(
        source,
        extension: 'flac',
        metadata: const AudioTagMetadata(title: '只有标题', artist: '只有歌手'),
      );
      final parsed = _parseFlac(withoutCover);
      expect(parsed.types, <int>[0, 4]);
      final vorbis = _parseVorbisComment(parsed.blocks[1].payload);
      expect(vorbis.comments, <String>['TITLE=只有标题', 'ARTIST=只有歌手']);
      expect(parsed.blocks.last.last, isTrue);

      final jpeg = _jpegBytes();
      final withSniffedCover = writeAudioTagsBytes(
        withoutCover,
        extension: 'flac',
        metadata: AudioTagMetadata(title: '只有标题', coverBytes: jpeg),
      );
      final parsedCover = _parseFlac(withSniffedCover);
      expect(parsedCover.types, <int>[0, 4, 6]);
      final picture = _parseFlacPicture(parsedCover.blocks[2].payload);
      expect(picture.mime, 'image/jpeg');
      expect(picture.data, jpeg);
    });

    test('空文件、非 FLAC 魔数、截断块、缺少 last 标志均抛 FormatException', () {
      const meta = AudioTagMetadata(title: 'x');
      Uint8List write(Uint8List bytes) =>
          writeAudioTagsBytes(bytes, extension: 'flac', metadata: meta);

      expect(() => write(Uint8List(0)), throwsFormatException);
      expect(
        () => write(Uint8List.fromList(ascii.encode('not a flac file'))),
        throwsFormatException,
      );
      // 头声称 STREAMINFO 长 34 字节，但文件只剩 2 字节正文。
      expect(
        () => write(Uint8List.fromList(<int>[
          0x66, 0x4C, 0x61, 0x43, 0x80, 0x00, 0x00, 0x22, 0x01, 0x02,
        ])),
        throwsFormatException,
      );
      // STREAMINFO 未带 last 标志，后续音频字节被当作下一块头且不完整。
      final missingLastFlag = _concat(<List<int>>[
        ascii.encode('fLaC'),
        _flacBlock(0, _streamInfo(), last: false),
        Uint8List.fromList(<int>[0x01]),
      ]);
      expect(() => write(missingLastFlag), throwsFormatException);
    });

    test('封面 MIME 非 JPEG/PNG 且魔数无法识别时抛 ArgumentError', () {
      final source = _flacFile(
        <Uint8List>[_flacBlock(0, _streamInfo(), last: true)],
        _fakeFlacAudio(),
      );
      expect(
        () => writeAudioTagsBytes(
          source,
          extension: 'flac',
          metadata: AudioTagMetadata(
            title: 'x',
            coverBytes: Uint8List.fromList(<int>[1, 2, 3, 4]),
            coverMime: 'image/webp',
          ),
        ),
        throwsArgumentError,
      );
    });
  });

  group('MP3 ID3v2.3 标签写入', () {
    test('剥离旧 ID3，写入 TIT2/TPE1/TALB/TPE2/TYER/TRCK/USLT/APIC，保留假 MPEG 帧', () {
      final audio = _fakeMpegFrames();
      final legacy = _legacyId3Tag(majorVersion: 3);
      final source = _concat(<List<int>>[legacy, audio]);
      final cover = _jpegBytes();
      const lyrics = '[00:01.00]故事的小黄花🎵\n[00:05.50]从出生那年就飘着';
      final metadata = AudioTagMetadata(
        title: '晴天',
        artist: '周杰伦',
        album: '叶惠美',
        albumArtist: '周杰伦',
        lyrics: lyrics,
        coverBytes: cover,
        coverMime: 'image/jpeg',
        year: 2003,
        trackNumber: 3,
      );

      final result = writeAudioTagsBytes(
        source,
        extension: 'mp3',
        metadata: metadata,
      );
      final parsed = _parseId3(result);

      expect(parsed.majorVersion, 3);
      expect(parsed.revision, 0);
      expect(parsed.flags, 0);
      expect(
        parsed.frameIds,
        <String>['TIT2', 'TPE1', 'TALB', 'TPE2', 'TYER', 'TRCK', 'USLT', 'APIC'],
      );
      for (final frame in parsed.frames) {
        expect(frame.flags, 0, reason: '${frame.id} flags 应为 0');
      }
      expect(parsed.paddingBytes, 1024);
      expect(
        parsed.frames.fold<int>(0, (sum, f) => sum + 10 + f.size) +
            parsed.paddingBytes,
        parsed.tagSize,
        reason: '标签头 size = 所有帧字节 + padding',
      );
      expect(result.length, 10 + parsed.tagSize + audio.length);
      expect(parsed.audio, audio, reason: '音频帧字节必须原样保留在标签之后');
      expect(
        _indexOfBytes(result, ascii.encode('OLD_TAG_SHOULD_BE_STRIPPED')),
        -1,
        reason: '旧 ID3 标签正文应被整体剥离',
      );

      final tit2 = parsed.frame('TIT2')!;
      // '晴' U+6674 -> LE 74 66；'天' U+5929 -> LE 29 59。
      expect(
        tit2.payload,
        <int>[0x01, 0xFF, 0xFE, 0x74, 0x66, 0x29, 0x59],
        reason: '文本帧 encoding=1 + 小端 BOM + UTF-16LE',
      );
      expect(_decodeTextFrame(tit2), '晴天');
      expect(_decodeTextFrame(parsed.frame('TPE1')!), '周杰伦');
      expect(_decodeTextFrame(parsed.frame('TALB')!), '叶惠美');
      expect(_decodeTextFrame(parsed.frame('TPE2')!), '周杰伦');
      expect(_decodeTextFrame(parsed.frame('TYER')!), '2003');
      expect(_decodeTextFrame(parsed.frame('TRCK')!), '3');
      expect(_decodeUslt(parsed.frame('USLT')!), lyrics);

      final apic = _decodeApic(parsed.frame('APIC')!);
      expect(apic.mime, 'image/jpeg');
      expect(apic.pictureType, 3);
      expect(apic.description, '');
      expect(apic.data, cover);
    });

    test('重复写入幂等；重写替换旧帧，无歌词/封面时省略 USLT/APIC', () {
      final audio = _fakeMpegFrames();
      final source = _concat(<List<int>>[_legacyId3Tag(), audio]);
      final cover = _jpegBytes();
      final metadata = AudioTagMetadata(
        title: '晴天',
        artist: '周杰伦',
        album: '叶惠美',
        albumArtist: '周杰伦',
        lyrics: '[00:01.00]故事的小黄花',
        coverBytes: cover,
        coverMime: 'image/jpeg',
        year: 2003,
        trackNumber: 3,
      );
      final first = writeAudioTagsBytes(
        source,
        extension: 'mp3',
        metadata: metadata,
      );
      final second = writeAudioTagsBytes(
        first,
        extension: 'mp3',
        metadata: metadata,
      );
      expect(second, first, reason: '同元数据重复写入应产生完全相同字节');
      final parsedSecond = _parseId3(second);
      expect(parsedSecond.frameIds.toSet().length, parsedSecond.frameIds.length,
          reason: '不应出现重复帧');
      expect(parsedSecond.audio, audio);

      final third = writeAudioTagsBytes(
        first,
        extension: 'mp3',
        metadata: const AudioTagMetadata(title: '新标题', artist: '新歌手'),
      );
      final parsedThird = _parseId3(third);
      expect(parsedThird.frameIds, <String>['TIT2', 'TPE1']);
      expect(_decodeTextFrame(parsedThird.frame('TIT2')!), '新标题');
      expect(_decodeTextFrame(parsedThird.frame('TPE1')!), '新歌手');
      expect(parsedThird.frame('USLT'), isNull);
      expect(parsedThird.frame('APIC'), isNull);
      expect(parsedThird.frame('TALB'), isNull);
      expect(parsedThird.frame('TPE2'), isNull);
      expect(parsedThird.frame('TYER'), isNull);
      expect(parsedThird.frame('TRCK'), isNull);
      expect(parsedThird.audio, audio);
      // 旧标题、旧歌词、旧封面字节都不应残留。
      // 文本帧统一写成 UTF-16LE（带 BOM），因此按 UTF-16LE 与 UTF-8 两种
      // 编码检查旧标题是否残留，避免用 ascii.encode 编码中文触发参数错误。
      final oldTitleUtf16Le = <int>[
        for (final unit in '晴天'.codeUnits) ...[unit & 0xFF, (unit >> 8) & 0xFF],
      ];
      expect(_indexOfBytes(third, oldTitleUtf16Le), -1);
      expect(_indexOfBytes(third, utf8.encode('晴天')), -1);
      expect(_indexOfBytes(third, cover), -1);
    });

    test('仅标题 + PNG 封面（未给 MIME）时按魔数写 APIC，不写 USLT', () {
      final audio = _fakeMpegFrames();
      final cover = _pngBytes();
      final result = writeAudioTagsBytes(
        audio,
        extension: 'mp3',
        metadata: AudioTagMetadata(title: 'Only Title', coverBytes: cover),
      );
      final parsed = _parseId3(result);
      expect(parsed.frameIds, <String>['TIT2', 'APIC']);
      expect(_decodeTextFrame(parsed.frame('TIT2')!), 'Only Title');
      expect(parsed.frame('USLT'), isNull);
      final apic = _decodeApic(parsed.frame('APIC')!);
      expect(apic.mime, 'image/png');
      expect(apic.pictureType, 3);
      expect(apic.description, '');
      expect(apic.data, cover);
      expect(parsed.audio, audio);
    });

    test('剥离带 footer 的旧 ID3v2.4 标签时保留音频帧', () {
      final audio = _fakeMpegFrames();
      final legacy = _legacyId3Tag(
        majorVersion: 4,
        flags: 0x10,
        marker: 'V24_OLD_TAG',
      );
      final source = _concat(<List<int>>[legacy, audio]);
      final result = writeAudioTagsBytes(
        source,
        extension: 'mp3',
        metadata: const AudioTagMetadata(title: 'v24'),
      );
      final parsed = _parseId3(result);
      expect(parsed.majorVersion, 3, reason: '新标签统一为 ID3v2.3');
      expect(parsed.audio, audio);
      expect(_indexOfBytes(result, ascii.encode('V24_OLD_TAG')), -1);
    });

    test('全空元数据与不支持的扩展名原样返回同一个 bytes 实例', () {
      final audio = _fakeMpegFrames();
      final empty = AudioTagMetadata(
        title: '   ',
        artist: '',
        lyrics: '\n\n',
        coverBytes: Uint8List(0),
        coverMime: 'image/png',
        year: 0,
        trackNumber: -1,
      );
      expect(empty.isEmpty, isTrue);
      final resultForEmpty = writeAudioTagsBytes(
        audio,
        extension: 'mp3',
        metadata: empty,
      );
      expect(identical(resultForEmpty, audio), isTrue);

      for (final ext in <String>[
        'ogg', 'opus', 'm4a', 'aac', 'wav', 'ape', 'wv', 'dsf', 'aiff', 'aif',
      ]) {
        final result = writeAudioTagsBytes(
          audio,
          extension: ext,
          metadata: const AudioTagMetadata(title: 'x', artist: 'y'),
        );
        expect(identical(result, audio), isTrue, reason: ext);
      }
    });

    test('空文件、截断 ID3 头、非法 synchsafe 长度、越界标签长度均抛 FormatException', () {
      const meta = AudioTagMetadata(title: 'x');
      Uint8List write(Uint8List bytes) =>
          writeAudioTagsBytes(bytes, extension: 'mp3', metadata: meta);

      expect(() => write(Uint8List(0)), throwsFormatException);
      expect(
        () => write(Uint8List.fromList(ascii.encode('ID3'))),
        throwsFormatException,
      );
      // 头部 size=0x3FFF（16383），但文件只有 14 字节。
      expect(
        () => write(Uint8List.fromList(<int>[
          0x49, 0x44, 0x33, 0x03, 0x00, 0x00, 0x00, 0x00, 0x7F, 0x7F,
          0xFF, 0xFB, 0x90, 0x64,
        ])),
        throwsFormatException,
      );
      // 最后一个 size 字节最高位为 1，不是合法 synchsafe。
      expect(
        () => write(Uint8List.fromList(<int>[
          0x49, 0x44, 0x33, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80,
          0xFF, 0xFB,
        ])),
        throwsFormatException,
      );
    });
  });

  group('writeAudioTagsToFile', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('md3_audio_tag_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    File fileNamed(String name) =>
        File('${tempDir.path}${Platform.pathSeparator}$name');

    test('FLAC 原子写入成功、二次写入 unchanged、无临时文件残留', () async {
      final audio = _fakeFlacAudio();
      final source = _flacFile(
        <Uint8List>[_flacBlock(0, _streamInfo(), last: true)],
        audio,
      );
      final file = fileNamed('track.flac');
      await file.writeAsBytes(source);
      final cover = _pngBytes();
      final metadata = AudioTagMetadata(
        title: '晴天',
        artist: '周杰伦',
        album: '叶惠美',
        albumArtist: '周杰伦',
        lyrics: '[00:00.00]故事的小黄花',
        coverBytes: cover,
        coverMime: 'image/png',
      );
      final expected = writeAudioTagsBytes(
        source,
        extension: 'flac',
        metadata: metadata,
      );

      final first = await writeAudioTagsToFile(
        file,
        extension: 'flac',
        metadata: metadata,
      );
      expect(first.applied, isTrue);
      expect(first.skipped, isFalse);
      expect(first.format, 'flac');
      expect(first.unsupported, isFalse);
      expect(first.skippedReason, isNull);
      expect(first.writtenFields, <String>[
        'title',
        'artist',
        'album',
        'albumArtist',
        'lyrics',
        'cover',
      ]);
      expect(await file.readAsBytes(), expected);
      expect(tempDir.listSync().length, 1, reason: '临时文件必须已被 rename/清理');

      final second = await writeAudioTagsToFile(
        file,
        extension: '.FLAC',
        metadata: metadata,
      );
      expect(second.applied, isFalse);
      expect(second.skipped, isTrue);
      expect(second.format, 'flac');
      expect(second.unsupported, isFalse);
      expect(second.skippedReason, 'unchanged');
      expect(second.writtenFields, first.writtenFields);
      expect(await file.readAsBytes(), expected);
      expect(tempDir.listSync().length, 1);
    });

    test('MP3 写入后音频帧完整；损坏文件/非法封面抛异常时原文件不变且无临时文件', () async {
      final audio = _fakeMpegFrames();
      final source = _concat(<List<int>>[_legacyId3Tag(), audio]);
      final mp3 = fileNamed('track.mp3');
      await mp3.writeAsBytes(source);
      const metadata = AudioTagMetadata(
        title: '晴天',
        artist: '周杰伦',
        lyrics: '[00:01.00]故事的小黄花',
      );
      final expected = writeAudioTagsBytes(
        source,
        extension: 'mp3',
        metadata: metadata,
      );

      final result = await writeAudioTagsToFile(
        mp3,
        extension: 'mp3',
        metadata: metadata,
      );
      expect(result.applied, isTrue);
      expect(result.format, 'mp3');
      expect(result.skippedReason, isNull);
      expect(result.writtenFields, <String>['title', 'artist', 'lyrics']);
      final written = await mp3.readAsBytes();
      expect(written, expected);
      final parsed = _parseId3(written);
      expect(parsed.audio, audio);
      expect(
        _indexOfBytes(written, ascii.encode('OLD_TAG_SHOULD_BE_STRIPPED')),
        -1,
      );
      expect(tempDir.listSync().length, 1);

      // 封面字节既非声明 MIME、魔数也不可识别：在写临时文件前失败，原文件保持。
      await expectLater(
        writeAudioTagsToFile(
          mp3,
          extension: 'mp3',
          metadata: AudioTagMetadata(
            title: 'x',
            coverBytes: Uint8List.fromList(<int>[1, 2, 3, 4]),
            coverMime: 'image/webp',
          ),
        ),
        throwsArgumentError,
      );
      expect(await mp3.readAsBytes(), written);

      final broken = fileNamed('broken.flac');
      final brokenSource = Uint8List.fromList(ascii.encode('this is not flac'));
      await broken.writeAsBytes(brokenSource);
      await expectLater(
        writeAudioTagsToFile(
          broken,
          extension: 'flac',
          metadata: const AudioTagMetadata(title: 'x'),
        ),
        throwsFormatException,
      );
      expect(await broken.readAsBytes(), brokenSource);
      expect(tempDir.listSync().length, 2, reason: '失败路径不得留下 .md3tag 临时文件');
    });

    test('POSIX 平台重写后保留原文件权限位（Windows 跳过）', () async {
      if (Platform.isWindows) return;
      final audio = _fakeFlacAudio();
      final source = _flacFile(
        <Uint8List>[_flacBlock(0, _streamInfo(), last: true)],
        audio,
      );
      final file = fileNamed('perm.flac');
      await file.writeAsBytes(source);
      final chmod = await Process.run('chmod', <String>['600', file.path]);
      expect(chmod.exitCode, 0, reason: '测试前置 chmod 600 应成功');
      final before = (await file.stat()).mode & 0x1FF;
      expect(before, 0x180, reason: '0600 八进制');

      final result = await writeAudioTagsToFile(
        file,
        extension: 'flac',
        metadata: const AudioTagMetadata(title: '权限保持'),
      );
      expect(result.applied, isTrue);
      final after = (await file.stat()).mode & 0x1FF;
      expect(after, before, reason: 'rename 临时文件前应恢复原权限位');
      expect(tempDir.listSync().length, 1);
      final parsed = _parseFlac(await file.readAsBytes());
      expect(parsed.audio, audio);
    });

    test('不支持的扩展名与空元数据原样跳过，不产生/修改文件', () async {
      const metadata = AudioTagMetadata(title: '晴天', artist: '周杰伦');
      for (final ext in <String>[
        'ogg', 'opus', 'm4a', 'aac', 'wav', 'ape', 'wv', 'dsf', 'aiff',
      ]) {
        final file = fileNamed('sample.$ext');
        final original = _concat(<List<int>>[
          ascii.encode('not-a-$ext-audio'),
          Uint8List.fromList(<int>[1, 2, 3, 4, 5]),
        ]);
        await file.writeAsBytes(original);
        final result = await writeAudioTagsToFile(
          file,
          extension: ext,
          metadata: metadata,
        );
        expect(result.applied, isFalse, reason: ext);
        expect(result.skipped, isTrue, reason: ext);
        expect(result.unsupported, isTrue, reason: ext);
        expect(result.format, ext, reason: ext);
        expect(result.writtenFields, isEmpty, reason: ext);
        expect(result.skippedReason, 'unsupported-format', reason: ext);
        expect(await file.readAsBytes(), original, reason: ext);
      }
      expect(tempDir.listSync().length, 9);

      // 不存在的非支持文件也不应被读取/创建，直接返回 unsupported。
      final missing = fileNamed('missing.ogg');
      final missingResult = await writeAudioTagsToFile(
        missing,
        extension: 'ogg',
        metadata: metadata,
      );
      expect(missingResult.unsupported, isTrue);
      expect(await missing.exists(), isFalse);

      final mp3 = fileNamed('empty-meta.mp3');
      final source = _fakeMpegFrames();
      await mp3.writeAsBytes(source);
      final skipped = await writeAudioTagsToFile(
        mp3,
        extension: 'mp3',
        metadata: const AudioTagMetadata(title: '   ', lyrics: '\n'),
      );
      expect(skipped.applied, isFalse);
      expect(skipped.unsupported, isFalse);
      expect(skipped.format, 'mp3');
      expect(skipped.skippedReason, 'empty-metadata');
      expect(skipped.writtenFields, isEmpty);
      expect(await mp3.readAsBytes(), source);
      expect(tempDir.listSync().length, 10);
    });
  });
}
