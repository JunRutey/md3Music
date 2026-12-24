import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/providers/kugou_provider.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';
import 'package:md3music/services/kugou_api/kugou_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers/fake_secure_storage.dart';

/// 返回固定 JSON 的假 adapter（避免真实网络/15s 超时）。
class _JsonAdapter implements HttpClientAdapter {
  _JsonAdapter(this.body);

  final Map<String, dynamic> body;
  int calls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls++;
    return ResponseBody.fromString(
      jsonEncode(body),
      200,
      headers: const {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

/// 登录完成统一入口 [KugouProvider.completeThirdPartyLogin] 的 Provider 层契约测试
/// （手机验证码登录与多账号二次登录都经 `_completePhoneLogin` 汇入这里）。
///
/// 覆盖：凭证落盘、多账号隔离、参数校验失败。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late KugouProvider provider;
  late _JsonAdapter adapter;
  late HttpClientAdapter original;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    installFakeSecureStorage();
    final client = KugouApiClient();
    final generation = KugouApiClient.markServerStarting();
    KugouApiClient.markServerReady(generation);
    await client.clearCookies();
    original = client.dio.httpClientAdapter;
    adapter = _JsonAdapter(const {'status': 0});
    client.dio.httpClientAdapter = adapter;
    provider = KugouProvider(registerDeviceOnStart: false);
  });

  tearDown(() {
    KugouApiClient().dio.httpClientAdapter = original;
    provider.dispose();
    uninstallFakeSecureStorage();
  });

  group('completeThirdPartyLogin', () {
    test('写入凭证后 isLoggedIn 为 true 且 userid 已切换', () async {
      final ok = await provider.completeThirdPartyLogin(
        token: 'tok-1',
        userid: '9001',
        vipToken: 'vip-token-1',
      );

      expect(ok, isTrue);
      expect(provider.isLoggedIn, isTrue);
      expect(provider.userid, '9001');
      expect(KugouApiClient().userid, '9001');
    });

    test('同一账号重复登录不会在账号列表里产生重复条目', () async {
      await provider.completeThirdPartyLogin(token: 't1', userid: '9002');
      await provider.completeThirdPartyLogin(token: 't2', userid: '9002');

      final accounts = provider.savedAccounts.where((a) => a.userid == '9002');
      expect(accounts, hasLength(1));
    });

    test('登录第二个账号后两个账号都在列表里（多账号隔离，不互相清除）', () async {
      await provider.completeThirdPartyLogin(token: 't-a', userid: '9003');
      await provider.completeThirdPartyLogin(token: 't-b', userid: '9004');

      final ids = provider.savedAccounts.map((a) => a.userid).toSet();
      expect(ids.containsAll({'9003', '9004'}), isTrue);
      expect(provider.userid, '9004');
    });

    test('空 token / 空 userid 直接失败且不改变登录态', () async {
      expect(
        await provider.completeThirdPartyLogin(token: '', userid: '9005'),
        isFalse,
      );
      expect(
        await provider.completeThirdPartyLogin(token: 'tok', userid: ''),
        isFalse,
      );
      expect(provider.isLoggedIn, isFalse);
      expect(provider.error, isNotNull);
    });
  });
}
