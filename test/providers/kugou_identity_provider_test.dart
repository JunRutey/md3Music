// Provider 层双身份行为：标准版登录后不得调度概念版自动签到，
// 且本次登录产生的所有请求都使用 standard 身份头。
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/providers/kugou_provider.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';
import 'package:md3music/services/kugou_api/kugou_identity.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers/fake_secure_storage.dart';

class _IdentityProbeAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = [];
  int claimCalls = 0;
  int upgradeCalls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final path = options.uri.path;
    if (path.endsWith('/upgrade')) upgradeCalls++;
    if (path.endsWith('/youth/day/vip')) claimCalls++;
    return ResponseBody.fromString(
      jsonEncode({'status': 1, 'error_code': 0}),
      200,
      headers: const {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late KugouProvider provider;
  late _IdentityProbeAdapter probe;
  late HttpClientAdapter original;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'settings_auto_receive_vip': true,
    });
    installFakeSecureStorage();
    final client = KugouApiClient();
    final generation = KugouApiClient.markServerStarting();
    KugouApiClient.markServerReady(generation);
    await client.clearCookies();
    original = client.dio.httpClientAdapter;
    probe = _IdentityProbeAdapter();
    client.dio.httpClientAdapter = probe;
    provider = KugouProvider(registerDeviceOnStart: false);
  });

  tearDown(() {
    KugouApiClient().dio.httpClientAdapter = original;
    provider.dispose();
    uninstallFakeSecureStorage();
  });

  test('选择标准版登录后凭证标记 standard，请求全部带 standard 头，且 10s 后不触发概念版签到', () async {
    provider.setLoginIdentity(KugouIdentity.standard);
    expect(provider.loginIdentity, KugouIdentity.standard);
    final result = await provider.completeThirdPartyLogin(
      token: 'std-tok',
      userid: 'same-user',
    );

    expect(result, isTrue);
    expect(provider.isLoggedIn, isTrue);
    expect(provider.identity, KugouIdentity.standard);
    expect(provider.supportsConceptOnly, isFalse);
    expect(provider.savedAccounts, hasLength(1));
    expect(provider.savedAccounts.single.identity, KugouIdentity.standard);
    expect(probe.requests, isNotEmpty);
    expect(
      probe.requests.every(
        (r) => r.headers['X-Kugou-Platform'] == 'standard',
      ),
      isTrue,
      reason: '登录后拉资料等请求也必须带 standard 身份头',
    );
    expect(probe.requests.any((r) => r.path.startsWith('/youth/')), isFalse);
    expect(probe.claimCalls, 0);
    expect(probe.upgradeCalls, 0);

    // 标准版登录不得像概念版那样调度 10s 后的自动双签到。
    await Future<void>.delayed(const Duration(seconds: 11));

    expect(probe.claimCalls, 0, reason: '标准版不得调用 /youth/day/vip');
    expect(probe.upgradeCalls, 0);
    expect(probe.requests.any((r) => r.path.startsWith('/youth/')), isFalse);
  });

  test('标准版手动签到与广告领取在宿主侧直接拒绝，不发网络请求', () async {
    provider.setLoginIdentity(KugouIdentity.standard);
    expect(
      provider.loginIdentity,
      KugouIdentity.standard,
    );
    // 直接保存凭证并把 provider 置为已登录态，覆盖宿主门控而不是内核 403。
    final ok = await provider.completeThirdPartyLogin(
      token: 'std-tok',
      userid: 'same-user',
    );
    expect(ok, isTrue);
    probe.requests.clear();

    final (signOk, signMsg) = await provider.manualSignIn();
    expect(signOk, isFalse);
    expect(signMsg, contains('概念版专属'));
    final (adOk, adMsg) = await provider.claimAdVip();
    expect(adOk, isFalse);
    expect(adMsg, contains('概念版专属'));
    expect(probe.requests, isEmpty);
  });
}
