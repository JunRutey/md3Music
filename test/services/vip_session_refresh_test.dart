import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';
import 'package:md3music/services/kugou_api/kugou_endpoints.dart';
import 'package:md3music/services/kugou_api/kugou_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers/fake_secure_storage.dart';

/// 登录/VIP 凭证修复链路回归测试。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late KugouApiClient client;
  late String originalBaseUrl;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    installFakeSecureStorage();
    KugouApiClient.markServerReady();
    client = KugouApiClient();
    await client.clearCookies();
    originalBaseUrl = KugouEndpoints.baseUrl;
    client.updateBaseUrl('http://vip-session.invalid');
  });

  tearDown(() async {
    client.updateBaseUrl(originalBaseUrl);
    uninstallFakeSecureStorage();
  });

  test('同一账号再次登录的响应缺少 vip_token 时保留已存 VIP 凭证', () async {
    await client.setLoginCookies('token-a', 'user-a', vipToken: 'vip-a');
    await client.setLoginCookies('token-a2', 'user-a');
    expect(client.token, 'token-a2');
    expect(client.vipToken, 'vip-a');
    expect(client.hasVipToken, isTrue);
  });

  test('切换到另一账号时不继承旧账号的 VIP 凭证', () async {
    await client.setLoginCookies('token-a', 'user-a', vipToken: 'vip-a');
    await client.setLoginCookies('token-b', 'user-b');
    expect(client.userid, 'user-b');
    expect(client.vipToken, isNull);
    expect(client.hasVipToken, isFalse);
    expect(await client.switchToUser('user-a'), isTrue);
    expect(client.vipToken, 'vip-a');
  });

  test('登录只拿到基础 token 时，ensureVipSession 自动刷新并补齐 vip_token', () async {
    final requests = <RequestOptions>[];
    client.dio.httpClientAdapter = _JsonAdapter((options) {
      requests.add(options);
      return {
        'status': 1,
        'data': {
          'token': 'fresh-token',
          'userid': 'user-a',
          'vip_token': 'fresh-vip',
        },
      };
    });
    await client.setLoginCookies('base-token', 'user-a');
    expect(client.isLoggedIn, isTrue);
    expect(client.hasVipToken, isFalse);

    final ready = await client.ensureVipSession();

    expect(ready, isTrue);
    expect(client.token, 'fresh-token');
    expect(client.vipToken, 'fresh-vip');
    expect(client.hasVipToken, isTrue);
    expect(requests, hasLength(1));
    expect(requests.single.path, '/login/token');
    expect(requests.single.queryParameters['token'], 'base-token');
    expect(requests.single.queryParameters['userid'], 'user-a');
  });

  test('刷新只返回根级 vip_token 时更新 VIP 凭证且保留原 token', () async {
    client.dio.httpClientAdapter = _JsonAdapter((options) {
      return {
        'status': '1',
        'data': {'vip_token': 'root-vip'},
      };
    });
    await client.setLoginCookies('keep-token', 'user-a');

    expect(await client.refreshSession(), isTrue);
    expect(client.token, 'keep-token');
    expect(client.userid, 'user-a');
    expect(client.vipToken, 'root-vip');
  });

  test('刷新响应仅通过 Set-Cookie 下发 vip_token 时仍能补齐凭证', () async {
    client.dio.httpClientAdapter = _JsonAdapter(
      (options) => {
        // 与 Rust /login/token 当前行为一致：body 里只有续期后的 token/userid，
        // vip_token 只在 Set-Cookie 响应头里。
        'status': 1,
        'data': {'token': 'renewed-token', 'userid': 'user-a'},
      },
      setCookies: const [
        't1=renewed-t1; PATH=/',
        'token=renewed-token; PATH=/',
        'userid=user-a; PATH=/',
        'vip_type=6; PATH=/',
        'vip_token=header-vip-token; PATH=/',
      ],
    );
    await client.setLoginCookies('base-token', 'user-a');
    expect(client.hasVipToken, isFalse);

    final ready = await client.ensureVipSession();

    expect(ready, isTrue);
    expect(client.token, 'renewed-token');
    expect(client.vipToken, 'header-vip-token');
    expect(client.hasVipToken, isTrue);
  });

  test('刷新接口返回非 200 + JSON 时仍读取响应体中的 VIP 凭证', () async {
    client.dio.httpClientAdapter = _JsonAdapter(
      (options) => {
        'status': 1,
        'data': {'vip_token': 'wrapped-vip'},
      },
      statusCode: 502,
    );
    await client.setLoginCookies('keep-token', 'user-a');

    expect(await client.ensureVipSession(), isTrue);
    expect(client.vipToken, 'wrapped-vip');
  });

  test('QR 检查响应把凭证放在根级时也能解析 vip_token', () {
    final parsed = KugouQrCheck.fromJson({
      'data': {'status': 4},
      'token': 'qr-token',
      'userid': 10086,
      'vip_token': 'qr-vip',
    });
    expect(parsed.status, 4);
    expect(parsed.token, 'qr-token');
    expect(parsed.userid, '10086');
    expect(parsed.vipToken, 'qr-vip');
  });
}

class _JsonAdapter implements HttpClientAdapter {
  _JsonAdapter(this.handler, {this.statusCode = 200, this.setCookies = const []});

  final Map<String, dynamic> Function(RequestOptions options) handler;
  final int statusCode;
  final List<String> setCookies;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final body = jsonEncode(handler(options));
    return ResponseBody.fromString(
      body,
      statusCode,
      headers: {
        Headers.contentTypeHeader: ['application/json; charset=utf-8'],
        if (setCookies.isNotEmpty) 'set-cookie': setCookies,
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
