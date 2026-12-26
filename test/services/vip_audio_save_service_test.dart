import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:md3music/core/services/vip_audio_save_service.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';
import 'package:md3music/services/kugou_api/kugou_endpoints.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers/fake_secure_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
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

  group('下载必须由用户手动选择音质', () {
    Song onlineSong() => const Song(
      id: 'HASH-ABC',
      title: '测试歌曲',
      artist: '测试歌手',
      album: '测试专辑',
      duration: Duration(minutes: 4),
      isOnline: true,
    );

    test('未传所选音质时直接拒绝，不自动取最高，也不进入解析/下载', () async {
      final result = await VipAudioSaveService.instance.saveSong(onlineSong());
      expect(result.success, isFalse);
      expect(result.canceled, isFalse);
      expect(result.error, contains('请先手动选择下载音质'));
      expect(VipAudioSaveService.instance.isBusy, isFalse);
      expect(VipAudioSaveService.instance.qualityLabel, isNull);
    });

    test('未验证/未知档位直接拒绝，不映射成更高档', () async {
      for (final quality in ['', 'wav', 'viper_atmos', 'unknown']) {
        final result = await VipAudioSaveService.instance.saveSong(
          onlineSong(),
          quality: quality,
        );
        expect(result.success, isFalse, reason: 'quality=$quality');
        expect(result.error, isNotNull, reason: 'quality=$quality');
        expect(VipAudioSaveService.instance.isBusy, isFalse);
      }
    });
  });

  group('下载音质探测始终覆盖待确认档位', () {
    late KugouApiClient client;
    late String originalBaseUrl;
    late HttpClientAdapter originalAdapter;

    Song onlineSong() => const Song(
      id: 'HASH-ABC',
      title: '测试歌曲',
      artist: '测试歌手',
      album: '测试专辑',
      duration: Duration(minutes: 4),
      isOnline: true,
    );

    /// 上游已明确 high/flac 可获取，但母带只声明“歌曲提供、需 suvip”，
    /// 没有给出 obtainable，因此它仍属于待探针档位。
    Map<String, dynamic> privilegeWithTapeUnconfirmed() => {
      'status': 1,
      'quality_vip': [
        {
          'hash': 'hash-abc',
          'qualities': [
            {
              'quality': 'viper_tape',
              'exists': 1,
              'need_vip': 1,
              'require_vip_type': 'suvip',
            },
            {'quality': 'high', 'exists': 1, 'obtainable': 1},
            {'quality': 'flac', 'exists': 1, 'obtainable': 1},
          ],
        },
      ],
    };

    /// 模拟内核 /song/url/new 已如实回写实际返回的档位。
    Map<String, dynamic> resolvedUrl(String quality) => {
      'status': 1,
      'data': {
        'url': 'https://cdn.example/quality-probe-${quality}.flac',
        'quality': quality,
        'quality_info': {
          'code': quality,
          'requested': 'viper_tape',
          'source': 'index',
          'confidence': 'exact',
          'aligned': true,
          'url_index': quality == 'viper_tape' ? 6 : 3,
        },
        'priv_status': 1,
        'fail_process': <dynamic>[],
        'fileSize': 41932127,
        'bitRate': 1634000,
        'extName': 'flac',
      },
    };

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      installFakeSecureStorage();
      VipAudioSaveService.debugAssumeSavePlatformSupported = true;
      final generation = KugouApiClient.markServerStarting();
      KugouApiClient.markServerReady(generation);
      client = KugouApiClient();
      await client.clearCookies();
      originalBaseUrl = KugouEndpoints.baseUrl;
      originalAdapter = client.dio.httpClientAdapter;
      client.updateBaseUrl('http://quality-probe.invalid');
    });

    tearDown(() async {
      client.dio.httpClientAdapter = originalAdapter;
      await client.clearCookies();
      client.updateBaseUrl(originalBaseUrl);
      VipAudioSaveService.debugAssumeSavePlatformSupported = false;
      uninstallFakeSecureStorage();
    });

    test('已有可获取档位时仍探针未知母带，探针失败不降级已有可选项', () async {
      final requests = <RequestOptions>[];
      client.dio.httpClientAdapter = _ProbeJsonAdapter((options) {
        requests.add(options);
        if (options.path == KugouEndpoints.privilegeLite) {
          return privilegeWithTapeUnconfirmed();
        }
        if (options.path == KugouEndpoints.songUrlNew) {
          // 母带探针实际收到内核按下标回写的 high，不能冒充 viper_tape。
          return resolvedUrl('high');
        }
        return {'status': 1};
      });
      await client.setLoginCookies(
        'probe-token',
        'probe-user',
        vipToken: 'probe-vip',
      );

      final result = await VipAudioSaveService.instance.loadDownloadOptions(
        onlineSong(),
      );

      expect(result.error, isNull);
      expect(result.ok, isTrue);
      final probeRequests = requests
          .where((r) => r.path == KugouEndpoints.songUrlNew)
          .toList();
      expect(
        probeRequests.map((r) => r.queryParameters['quality']).toList(),
        ['viper_tape'],
        reason: '已有可获取档位时也必须核验未确认的母带',
      );
      expect(
        requests.any((r) => r.path == KugouEndpoints.loginToken),
        isFalse,
        reason: '已有可选项且持有 VIP 凭证时无需先刷新会话',
      );

      final options = {
        for (final option in result.options) option.quality: option,
      };
      expect(options['high']!.selectable, isTrue);
      expect(options['high']!.reason, 'available');
      expect(options['flac']!.selectable, isTrue);
      expect(options['flac']!.reason, 'available');
      final tape = options['viper_tape']!;
      expect(tape.selectable, isFalse);
      expect(tape.reason, 'probe_not_obtainable');
      expect(tape.statusText, '当前账号未取得此档位的完整音频（需 超级 VIP）');
      expect(tape.probeGuidance, contains('标准版 SVIP'));
      expect(tape.probeGuidance, contains('Hi-Res'));
      expect(tape.probeGuidance, contains('以本歌曲核验结果为准'));
    });

    test('已有可获取档位时探针确认母带则同时保留原可选项', () async {
      final requests = <RequestOptions>[];
      client.dio.httpClientAdapter = _ProbeJsonAdapter((options) {
        requests.add(options);
        if (options.path == KugouEndpoints.privilegeLite) {
          return privilegeWithTapeUnconfirmed();
        }
        if (options.path == KugouEndpoints.songUrlNew) {
          return resolvedUrl('viper_tape');
        }
        return {'status': 1};
      });
      await client.setLoginCookies(
        'probe-token',
        'probe-user',
        vipToken: 'probe-vip',
      );

      final result = await VipAudioSaveService.instance.loadDownloadOptions(
        onlineSong(),
      );

      expect(result.error, isNull);
      expect(result.ok, isTrue);
      expect(
        requests
            .where((r) => r.path == KugouEndpoints.songUrlNew)
            .map((r) => r.queryParameters['quality'])
            .toList(),
        ['viper_tape'],
      );
      final selected = result.options
          .where((o) => o.selectable)
          .map((o) => o.quality)
          .toList();
      expect(selected, ['viper_tape', 'high', 'flac']);
      final tape = result.options.firstWhere((o) => o.quality == 'viper_tape');
      expect(tape.selectable, isTrue);
      expect(tape.statusText, '账号可获取');
      expect(tape.probeGuidance, isNull);
      expect(
        result.options.firstWhere((o) => o.quality == 'high').selectable,
        isTrue,
      );
    });
  });
}

class _ProbeJsonAdapter implements HttpClientAdapter {
  _ProbeJsonAdapter(this.handler);

  final Map<String, dynamic> Function(RequestOptions options) handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromString(
      jsonEncode(handler(options)),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json; charset=utf-8'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
