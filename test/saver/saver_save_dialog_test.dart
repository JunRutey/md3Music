import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/services/vip_audio_save_service.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/saver/saver_save_dialog.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';
import 'package:md3music/services/kugou_api/kugou_endpoints.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers/fake_secure_storage.dart';

/// 下载音质弹窗：探针未确认的蝰蛇母带必须如实锁定并给出身份/权益引导；
/// 其他已核验可获取的档位仍可正常点选。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late KugouApiClient client;
  late String originalBaseUrl;
  late HttpClientAdapter originalAdapter;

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
    client.updateBaseUrl('http://quality-dialog.invalid');
  });

  tearDown(() async {
    client.dio.httpClientAdapter = originalAdapter;
    await client.clearCookies();
    client.updateBaseUrl(originalBaseUrl);
    VipAudioSaveService.debugAssumeSavePlatformSupported = false;
    uninstallFakeSecureStorage();
  });

  testWidgets('探针未确认的蝰蛇母带展示权益与身份引导，其他档位仍可选', (tester) async {
    final requests = <RequestOptions>[];
    client.dio.httpClientAdapter = _DialogJsonAdapter((options) {
      requests.add(options);
      if (options.path == KugouEndpoints.privilegeLite) {
        // high/flac 已有明确 obtainable，母带只声明“歌曲提供、需 suvip”。
        return {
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
      }
      if (options.path == KugouEndpoints.songUrlNew) {
        // 与内核 v0.4.0 一致：母带槽位不可用时按实际命中的 high 档回写。
        return {
          'status': 1,
          'data': {
            'url': 'https://cdn.example/quality-dialog-high.flac',
            'quality': 'high',
            'quality_info': {
              'code': 'high',
              'requested': 'viper_tape',
              'source': 'index',
              'confidence': 'exact',
              'aligned': true,
              'url_index': 3,
            },
            'priv_status': 1,
            'fail_process': <dynamic>[],
            'fileSize': 41932127,
            'bitRate': 1634000,
            'extName': 'flac',
          },
        };
      }
      return {'status': 1};
    });
    await client.setLoginCookies(
      'dialog-token',
      'dialog-user',
      vipToken: 'dialog-vip',
    );

    const song = Song(
      id: 'HASH-ABC',
      title: '测试歌曲',
      artist: '测试歌手',
      album: '测试专辑',
      duration: Duration(minutes: 4),
      isOnline: true,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () =>
                  unawaited(showSaverSaveDialog(context, song: song)),
              child: const Text('打开保存弹窗'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开保存弹窗'));
    await tester.pump();
    for (var i = 0; i < 24; i++) {
      await tester.pump(const Duration(milliseconds: 25));
    }

    expect(find.text('选择下载音质'), findsOneWidget);
    expect(
      requests
          .where((r) => r.path == KugouEndpoints.songUrlNew)
          .map((r) => r.queryParameters['quality'])
          .toList(),
      ['viper_tape'],
    );
    expect(find.text('蝰蛇母带'), findsOneWidget);
    expect(
      find.text('当前账号未取得此档位的完整音频（需 超级 VIP）'),
      findsOneWidget,
    );
    final guidance = find.byKey(
      const ValueKey<String>('saver-download-probe-guidance-viper_tape'),
    );
    expect(guidance, findsOneWidget);
    expect(
      find.textContaining('蝰蛇母带通常需要标准版 SVIP 权益'),
      findsOneWidget,
    );
    expect(find.textContaining('概念版最高常规档位为 Hi-Res'), findsOneWidget);
    expect(find.textContaining('实际以本歌曲核验结果为准'), findsOneWidget);

    // 母带锁定且未选择任何档位时，开始下载保持禁用。
    FilledButton startButton() => tester.widget<FilledButton>(
      find.byKey(const ValueKey<String>('saver-download-start')),
    );
    expect(startButton().onPressed, isNull);

    // 已核验的 Hi-Res 档位仍可点选，不会被母带失败连带锁死。
    final highOption = find.byKey(
      const ValueKey<String>('saver-download-quality-high'),
    );
    await tester.ensureVisible(highOption);
    await tester.pump();
    await tester.tap(highOption);
    await tester.pump();
    expect(startButton().onPressed, isNotNull);

    // 关闭弹窗，取消任何路由动画/计时器。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}

class _DialogJsonAdapter implements HttpClientAdapter {
  _DialogJsonAdapter(this.handler);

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
