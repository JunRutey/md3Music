import 'package:flutter_test/flutter_test.dart';

import 'package:md3music/core/services/vip_audio_save_service.dart';

void main() {
  group('VIP 高品质音频落盘文件名', () {
    test('生成第三方播放器可读的 歌手 - 歌名 [音质].扩展名', () {
      expect(
        buildVipAudioFileName(
          title: '晴天',
          artist: '周杰伦',
          qualityLabel: '无损音质',
          extension: 'FLAC',
        ),
        '周杰伦 - 晴天 [无损音质].flac',
      );
    });

    test('未知歌手不写入占位名，非法字符被清理', () {
      expect(
        buildVipAudioFileName(
          title: 'A/B:C?',
          artist: '未知歌手',
          qualityLabel: '蝰蛇母带',
          extension: 'flac',
        ),
        'A_B_C_ [蝰蛇母带].flac',
      );
    });

    test('保留 Windows 保留名安全前缀', () {
      expect(sanitizeVipAudioFileStem('CON'), '_CON');
    });
  });

  group('VIP 高品质音频格式识别', () {
    test('按魔数识别 FLAC/MP3/OGG/M4A', () {
      expect(
        detectVipAudioExtension('fLaC'.codeUnits, url: 'https://cdn/x?sign=1'),
        'flac',
      );
      expect(
        detectVipAudioExtension([0x49, 0x44, 0x33, 0x04], url: 'https://cdn/x'),
        'mp3',
      );
      expect(
        detectVipAudioExtension('OggS'.codeUnits, url: 'https://cdn/x'),
        'ogg',
      );
      expect(
        detectVipAudioExtension('xxxxftyp'.codeUnits, url: 'https://cdn/x'),
        'm4a',
      );
    });

    test('魔数未知时按 URL 后缀与 Content-Type 兜底', () {
      expect(
        detectVipAudioExtension([], url: 'https://cdn/a.FLAC?x=1'),
        'flac',
      );
      expect(
        detectVipAudioExtension([], contentType: 'audio/mpeg'),
        'mp3',
      );
      expect(detectVipAudioExtension([]), 'flac');
    });

    test('扩展名到 MIME 映射与 Android MediaStore 一致', () {
      expect(mimeTypeForAudioExtension('flac'), 'audio/flac');
      expect(mimeTypeForAudioExtension('mp3'), 'audio/mpeg');
      expect(mimeTypeForAudioExtension('m4a'), 'audio/mp4');
      expect(mimeTypeForAudioExtension('ogg'), 'audio/ogg');
    });
  });
}
