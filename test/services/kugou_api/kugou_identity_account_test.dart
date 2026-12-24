// kugou-api-core v0.3.0 双身份（lite 概念版 / standard 标准版）适配回归。
//
// 钉住四组契约：
// 1. 每个请求显式带 X-Kugou-Platform；手工请求同样带头；
// 2. 登录请求用目标身份且不携带另一身份的旧凭证；
// 3. 同一 userid 在 lite/standard 下的 token/vip_token/t1 完全隔离；
// 4. 续期按当前身份进行，只更新该身份的凭证，不污染另一身份。
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/data/models/kugou_account.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';
import 'package:md3music/services/kugou_api/kugou_endpoints.dart';
import 'package:md3music/services/kugou_api/kugou_identity.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test_helpers/fake_secure_storage.dart';

class _RecordingAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = [];

  Map<String, dynamic> Function(RequestOptions options)? responder;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final body =
        responder?.call(options) ??
        <String, dynamic>{
          'status': 1,
          'error_code': 0,
          'data': <String, dynamic>{},
        };
    return ResponseBody.fromString(
      jsonEncode(body),
      200,
      headers: const {
        Headers.contentTypeHeader: ['application/json; charset=utf-8'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late KugouApiClient client;
  late HttpClientAdapter originalAdapter;
  late String originalBaseUrl;
  late _RecordingAdapter adapter;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    installFakeSecureStorage();
    KugouApiClient.markServerReady();
    client = KugouApiClient();
    await client.clearCookies();
    originalAdapter = client.dio.httpClientAdapter;
    originalBaseUrl = KugouEndpoints.baseUrl;
    adapter = _RecordingAdapter();
    client.dio.httpClientAdapter = adapter;
    client.updateBaseUrl('http://kugou-identity.invalid');
  });

  tearDown(() async {
    await client.clearCookies();
    client.dio.httpClientAdapter = originalAdapter;
    client.updateBaseUrl(originalBaseUrl);
    uninstallFakeSecureStorage();
  });

  group('KugouIdentity / KugouAccount 模型', () {
    test('身份别名解析与未知值回退 lite', () {
      expect(KugouIdentity.tryParse('standard'), KugouIdentity.standard);
      expect(KugouIdentity.tryParse(' STD '), KugouIdentity.standard);
      expect(KugouIdentity.tryParse('1005'), KugouIdentity.standard);
      expect(KugouIdentity.tryParse('lite'), KugouIdentity.lite);
      expect(KugouIdentity.tryParse('concept'), KugouIdentity.lite);
      expect(KugouIdentity.tryParse('3116'), KugouIdentity.lite);
      expect(KugouIdentity.tryParse('unknown'), isNull);
      expect(KugouIdentity.parseOrDefault('unknown'), KugouIdentity.lite);
      expect(KugouIdentity.parseOrDefault(null), KugouIdentity.lite);
    });

    test('两套身份的能力边界不同', () {
      expect(KugouIdentity.lite.conceptOnlyEnabled, isTrue);
      expect(KugouIdentity.lite.maxQualityHint, 'high');
      expect(KugouIdentity.standard.conceptOnlyEnabled, isFalse);
      expect(KugouIdentity.standard.maxQualityHint, 'viper_tape');
    });

    test('旧账号 JSON 缺 identity 时升级为 lite，standard 可完整往返', () {
      final legacy = KugouAccount.fromJson({
        'userid': '42',
        'nickname': '旧账号',
        'loginTime': 100,
      });
      expect(legacy.identity, KugouIdentity.lite);
      expect(legacy.copyWith(expired: true).identity, KugouIdentity.lite);

      final standard = KugouAccount(
        userid: '42',
        nickname: '标准版账号',
        loginTime: 200,
        identity: KugouIdentity.standard,
      );
      final restored = KugouAccount.decodeList(
        KugouAccount.encodeList([legacy, standard]),
      );
      expect(restored, hasLength(2));
      expect(restored[0].identity, KugouIdentity.lite);
      expect(restored[1].identity, KugouIdentity.standard);
      expect(restored[1].nickname, '标准版账号');
      expect(restored[1].key, isNot(restored[0].key));
    });
  });

  group('请求身份头与凭证注入', () {
    test(
      '默认 lite：请求带 X-Kugou-Platform= lite，Authorization 带历史凭证与身份标记',
      () async {
        await client.setLoginCookies(
          'lite-token',
          'same-user',
          vipToken: 'lite-vip',
          t1: 'lite-t1',
        );
        expect(client.identity, KugouIdentity.lite);
        adapter.requests.clear();

        await client.getUserDetail();

        final req = adapter.requests.single;
        expect(req.headers['X-Kugou-Platform'], 'lite');
        final auth = req.headers['Authorization'] as String;
        expect(auth, contains('token=lite-token'));
        expect(auth, contains('userid=same-user'));
        expect(auth, contains('vip_token=lite-vip'));
        expect(auth, contains('t1=lite-t1'));
        expect(auth, contains('KUGOU_API_PLATFORM=lite'));
      },
    );

    test('登录请求按目标身份下发：活动 lite 时用 standard 登录二维码不带 lite 凭证', () async {
      await client.setLoginCookies('lite-token', 'same-user');
      adapter.requests.clear();
      adapter.responder = (options) => {
        'status': 1,
        'data': {
          'qrcode': 'std-qr-key',
          'qrcode_img': 'data:image/png;base64,AA==',
        },
      };

      final stdKey = await client.getLoginQrKey(
        identity: KugouIdentity.standard,
      );
      expect(stdKey?.qrcode, 'std-qr-key');
      final stdReq = adapter.requests.last;
      expect(stdReq.path, KugouEndpoints.loginQrKey);
      expect(stdReq.headers['X-Kugou-Platform'], 'standard');
      expect(stdReq.headers.containsKey('Authorization'), isFalse);
      // 单次覆盖不改变当前活动身份与已保存凭证。
      expect(client.identity, KugouIdentity.lite);
      expect(client.token, 'lite-token');

      final liteKey = await client.getLoginQrKey();
      expect(liteKey?.qrcode, 'std-qr-key');
      final liteReq = adapter.requests.last;
      expect(liteReq.headers['X-Kugou-Platform'], 'lite');
      expect(
        liteReq.headers['Authorization'] as String,
        contains('token=lite-token'),
      );
    });

    test('手机验证码登录按显式身份发出且返回 t1 仍从 Set-Cookie 补齐', () async {
      await client.setLoginCookies('lite-token', 'same-user');
      adapter.requests.clear();
      client.dio.httpClientAdapter = _SetCookieAdapter();

      final res = await client.loginByCellphone(
        '13800000000',
        '123456',
        identity: KugouIdentity.standard,
      );
      expect(res, isNotNull);
      final data = res!['data'] as Map;
      expect(data['token'], 'std-sms-token');
      expect(data['t1'], 'std-cookie-t1');
      final req = _SetCookieAdapter.lastRequest!;
      expect(req.headers['X-Kugou-Platform'], 'standard');
      expect(req.headers.containsKey('Authorization'), isFalse);
      expect(client.identity, KugouIdentity.lite);
    });

    test('GET /identity 可按目标身份探测能力边界', () async {
      adapter.responder = (options) => {
        'status': 1,
        'identity': options.headers['X-Kugou-Platform'],
        'appid': options.headers['X-Kugou-Platform'] == 'standard'
            ? '1005'
            : '3116',
        'clientver': options.headers['X-Kugou-Platform'] == 'standard'
            ? '20489'
            : '11440',
        'concept_only_enabled':
            options.headers['X-Kugou-Platform'] != 'standard',
        'max_quality_hint': options.headers['X-Kugou-Platform'] == 'standard'
            ? 'viper_tape'
            : 'high',
      };

      final info = await client.getIdentityInfo(
        identity: KugouIdentity.standard,
      );
      expect(info, isNotNull);
      expect(info!.identity, KugouIdentity.standard);
      expect(info.appid, '1005');
      expect(info.clientver, '20489');
      expect(info.conceptOnlyEnabled, isFalse);
      expect(info.maxQualityHint, 'viper_tape');
      expect(adapter.requests.single.headers['X-Kugou-Platform'], 'standard');

      final lite = await client.getIdentityInfo();
      expect(lite!.identity, KugouIdentity.lite);
      expect(lite.conceptOnlyEnabled, isTrue);
      expect(adapter.requests.last.headers['X-Kugou-Platform'], 'lite');
    });
  });

  group('同一 userid 的双身份凭证隔离', () {
    test('保存 standard 凭证后切换 lite/standard 各自读取本身份 token/vip/t1', () async {
      await client.setLoginCookies(
        'lite-token',
        'same-user',
        vipToken: 'lite-vip',
        t1: 'lite-t1',
      );
      await client.setLoginCookies(
        'std-token',
        'same-user',
        vipToken: 'std-vip',
        t1: 'std-t1',
        identity: KugouIdentity.standard,
      );

      expect(client.identity, KugouIdentity.standard);
      expect(client.token, 'std-token');
      expect(client.vipToken, 'std-vip');
      expect(client.t1, 'std-t1');
      expect(client.savedAccounts, hasLength(2));
      expect(
        client.savedAccounts
            .where((a) => a.userid == 'same-user')
            .map((a) => a.identity)
            .toSet(),
        {KugouIdentity.lite, KugouIdentity.standard},
      );

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('kugou_current_userid'), 'same-user');
      expect(prefs.getString('kugou_current_identity'), 'standard');
      expect(prefs.getString('kugou_standard_userid_same-user'), 'same-user');
      expect(prefs.getString('kugou_userid_same-user'), 'same-user');
      final persisted = KugouAccount.decodeList(
        prefs.getString('kugou_accounts'),
      );
      expect(
        persisted.any(
          (a) =>
              a.userid == 'same-user' && a.identity == KugouIdentity.standard,
        ),
        isTrue,
      );

      adapter.requests.clear();
      await client.getUserDetail();
      final stdAuth =
          adapter.requests.single.headers['Authorization'] as String;
      expect(adapter.requests.single.headers['X-Kugou-Platform'], 'standard');
      expect(stdAuth, contains('token=std-token'));
      expect(stdAuth, contains('vip_token=std-vip'));
      expect(stdAuth, contains('t1=std-t1'));
      expect(stdAuth, contains('KUGOU_API_PLATFORM=standard'));
      expect(stdAuth, isNot(contains('lite-')));

      expect(
        await client.switchToUser('same-user', identity: KugouIdentity.lite),
        isTrue,
      );
      expect(client.identity, KugouIdentity.lite);
      expect(client.token, 'lite-token');
      expect(client.vipToken, 'lite-vip');
      expect(client.t1, 'lite-t1');
      await client.getUserDetail();
      final liteAuth = adapter.requests.last.headers['Authorization'] as String;
      expect(adapter.requests.last.headers['X-Kugou-Platform'], 'lite');
      expect(liteAuth, contains('token=lite-token'));
      expect(liteAuth, contains('vip_token=lite-vip'));
      expect(liteAuth, isNot(contains('std-')));
      expect(
        (await SharedPreferences.getInstance()).getString(
          'kugou_current_identity',
        ),
        'lite',
      );

      expect(
        await client.switchToUser(
          'same-user',
          identity: KugouIdentity.standard,
        ),
        isTrue,
      );
      expect(client.identity, KugouIdentity.standard);
      expect(client.token, 'std-token');
      expect(client.vipToken, 'std-vip');
      expect(client.t1, 'std-t1');
    });

    test('standard 续期只更新 standard 凭证，lite 同 userid 凭证不受影响', () async {
      await client.setLoginCookies(
        'lite-token',
        'same-user',
        vipToken: 'lite-vip',
        t1: 'lite-t1',
      );
      await client.setLoginCookies(
        'std-token',
        'same-user',
        vipToken: 'std-vip',
        t1: 'std-t1',
        identity: KugouIdentity.standard,
      );
      adapter.requests.clear();
      adapter.responder = (options) {
        if (options.path == KugouEndpoints.loginToken) {
          return {
            'status': 1,
            'data': {
              'token': 'std-token-renewed',
              'userid': 'same-user',
              'vip_token': 'std-vip-renewed',
              't1': 'std-t1-renewed',
            },
          };
        }
        return {'status': 1, 'data': <String, dynamic>{}};
      };

      expect(await client.refreshSession(), isTrue);

      final req = adapter.requests.single;
      expect(req.path, KugouEndpoints.loginToken);
      expect(req.headers['X-Kugou-Platform'], 'standard');
      final auth = req.headers['Authorization'] as String;
      expect(auth, contains('token=std-token'));
      expect(auth, contains('KUGOU_API_PLATFORM=standard'));
      expect(req.queryParameters['token'], 'std-token');
      expect(req.queryParameters['userid'], 'same-user');
      expect(client.identity, KugouIdentity.standard);
      expect(client.token, 'std-token-renewed');
      expect(client.vipToken, 'std-vip-renewed');
      expect(client.t1, 'std-t1-renewed');

      expect(
        await client.switchToUser('same-user', identity: KugouIdentity.lite),
        isTrue,
      );
      expect(client.token, 'lite-token');
      expect(client.vipToken, 'lite-vip');
      expect(client.t1, 'lite-t1');
    });

    test('删除 standard 账号不影响同 userid 的 lite 账号凭证', () async {
      await client.setLoginCookies('lite-token', 'same-user');
      await client.setLoginCookies(
        'std-token',
        'same-user',
        identity: KugouIdentity.standard,
      );
      expect(client.savedAccounts, hasLength(2));

      await client.removeAccount('same-user', identity: KugouIdentity.standard);

      expect(client.isLoggedIn, isFalse);
      expect(client.identity, KugouIdentity.lite);
      expect(client.savedAccounts, hasLength(1));
      expect(client.savedAccounts.single.identity, KugouIdentity.lite);
      expect(
        await client.switchToUser('same-user', identity: KugouIdentity.lite),
        isTrue,
      );
      expect(client.token, 'lite-token');
      expect(client.identity, KugouIdentity.lite);
    });
  });
}

/// 手机验证码登录响应仅在 Set-Cookie 下发 t1 的场景。
class _SetCookieAdapter implements HttpClientAdapter {
  static RequestOptions? lastRequest;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    lastRequest = options;
    return ResponseBody.fromString(
      jsonEncode({
        'status': 1,
        'data': {
          'token': 'std-sms-token',
          'userid': 'same-user',
          'vip_token': 'std-sms-vip',
        },
      }),
      200,
      headers: const {
        Headers.contentTypeHeader: ['application/json; charset=utf-8'],
        'set-cookie': ['t1=std-cookie-t1; PATH=/'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
