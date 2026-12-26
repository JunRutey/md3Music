// 保存器登录页「应用内选择登录身份」回归：
// 1. 默认 / 显式 identity 预选，以及点击切换后的选中态与文案；
// 2. 切换身份会重置验证码、倒计时、二维码与 loading，旧身份的迟到响应作废；
// 3. 验证码、手机登录、扫码获取 / 创建 / 轮询与 adoptLogin 全链路都携带当前身份。
//
// 测试不访问真实网络与真实安全存储：Dio 请求全部由进程内假适配器应答，
// FlutterSecureStorage 走仓库自带的内存替身，SharedPreferences 使用内存 mock。
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/saver/saver_auth.dart';
import 'package:md3music/saver/saver_login_page.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';
import 'package:md3music/services/kugou_api/kugou_endpoints.dart';
import 'package:md3music/services/kugou_api/kugou_identity.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers/fake_secure_storage.dart';

/// 1×1 透明 PNG，保证 `Image.memory` 拿到的是可解码的二维码字节。
const String _kQrBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

const _identityGroupKey = Key('saver-login-identity');
const _liteKey = Key('saver-login-identity-lite');
const _standardKey = Key('saver-login-identity-standard');

ResponseBody _json(Map<String, dynamic> body) {
  return ResponseBody.fromString(
    jsonEncode(body),
    200,
    headers: const {
      Headers.contentTypeHeader: ['application/json; charset=utf-8'],
    },
  );
}

String? _platformOf(RequestOptions request) =>
    request.headers['X-Kugou-Platform'] as String?;

/// 进程内假适配器：记录全部请求，并按路径交给测试注册的处理器；
/// 未注册的请求一律返回业务失败，绝不落到真实网络。
class _ScriptedAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = [];
  final Map<String, Future<ResponseBody> Function(RequestOptions)>
      _responders = {};

  void on(
    String path,
    Future<ResponseBody> Function(RequestOptions options) responder,
  ) {
    _responders[path] = responder;
  }

  void replyJson(String path, Map<String, dynamic> body) {
    on(path, (_) async => _json(body));
  }

  List<RequestOptions> requestsTo(String path) =>
      requests.where((request) => request.path == path).toList();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final responder = _responders[options.path];
    if (responder == null) {
      return _json(const {
        'status': 0,
        'error_code': 1,
        'error_msg': 'unexpected request in test',
      });
    }
    return responder(options);
  }

  @override
  void close({bool force = false}) {}
}

Future<void> _pumpLoginPage(
  WidgetTester tester, {
  required SaverAuthController auth,
  KugouIdentity? identity,
}) async {
  await tester.pumpWidget(
    MaterialApp(home: SaverLoginPage(auth: auth, identity: identity)),
  );
  await tester.pump();
  // KugouApiClient 的本地存储初始化经由平台通道完成，需要让测试时钟前进
  // 一小步（远小于倒计时 1s / 扫码轮询 2s）才能让后续请求真正发出。
  await tester.pump(const Duration(milliseconds: 50));
}

/// 卸载页面以取消倒计时 / 轮询 Timer，避免 testWidgets 报 pending timer。
Future<void> _disposeLoginPage(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
}

/// 连续 pump 若干帧并小幅推进测试时钟，以排干 Dio / 存储替身的异步链。
///
/// 只调用不带时长的 `pump()` 时假时钟不前进，KugouApiClient 的初始化与
/// Dio 拦截器链路不会继续推进，请求甚至不会到达假适配器。这里每次前进
/// 25ms、共 12 次（合计 300ms），既足够让请求/响应完成，又不会触发
/// 1s 的验证码倒计时或 2s 的扫码轮询定时器。
Future<void> _flushPumps(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 25));
  }
}

/// 宿主页面记录 push 返回值，用来验证登录成功后 `pop(true)` 的语义未变。
class _LoginHostResult {
  bool popped = false;
  bool? value;
}

Future<_LoginHostResult> _openLoginFromHost(
  WidgetTester tester, {
  required SaverAuthController auth,
  KugouIdentity? identity,
}) async {
  final result = _LoginHostResult();
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: FilledButton(
              onPressed: () async {
                final popped = await Navigator.of(context).push<bool>(
                  MaterialPageRoute<bool>(
                    builder: (_) =>
                        SaverLoginPage(auth: auth, identity: identity),
                  ),
                );
                result.popped = true;
                result.value = popped;
              },
              child: const Text('打开登录页'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开登录页'));
  await tester.pumpAndSettle();
  return result;
}

Finder _field(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.decoration?.labelText == label,
);

Set<KugouIdentity> _selectedIdentities(WidgetTester tester) {
  return tester
      .widget<SegmentedButton<KugouIdentity>>(find.byKey(_identityGroupKey))
      .selected;
}

/// 查找包住指定文案的按钮（`FilledButton.icon` 等子类同样能匹配到）。
FilledButton _filledButton(WidgetTester tester, String label) {
  return tester.widget<FilledButton>(
    find.ancestor(
      of: find.text(label),
      matching: find.byWidgetPredicate((widget) => widget is FilledButton),
    ),
  );
}

OutlinedButton _outlinedButton(WidgetTester tester, String label) {
  return tester.widget<OutlinedButton>(
    find.ancestor(
      of: find.text(label),
      matching: find.byWidgetPredicate((widget) => widget is OutlinedButton),
    ),
  );
}

String _codeInputText(WidgetTester tester) {
  return tester.widget<TextField>(_field('验证码')).controller?.text ?? '';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late KugouApiClient client;
  late HttpClientAdapter originalAdapter;
  late _ScriptedAdapter adapter;
  late SaverAuthController auth;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    installFakeSecureStorage();
    final generation = KugouApiClient.markServerStarting();
    KugouApiClient.markServerReady(generation);
    client = KugouApiClient();
    await client.clearCookies();
    originalAdapter = client.dio.httpClientAdapter;
    adapter = _ScriptedAdapter();
    client.dio.httpClientAdapter = adapter;
    auth = SaverAuthController(api: client);
  });

  tearDown(() async {
    await client.clearCookies();
    client.dio.httpClientAdapter = originalAdapter;
    auth.dispose();
    uninstallFakeSecureStorage();
  });

  group('登录身份选择器', () {
    testWidgets('默认选中当前生效身份并展示对应文案与说明', (tester) async {
      expect(auth.identity, KugouIdentity.lite);
      await _pumpLoginPage(tester, auth: auth);

      expect(find.byKey(_identityGroupKey), findsOneWidget);
      expect(find.byKey(_liteKey), findsOneWidget);
      expect(find.byKey(_standardKey), findsOneWidget);
      expect(_selectedIdentities(tester), {KugouIdentity.lite});
      expect(
        find.text('将使用概念版身份登录；两种身份凭证相互独立。'),
        findsOneWidget,
      );
      expect(find.textContaining('当前登录身份'), findsNothing);
      expect(find.textContaining('标准版不提供概念版专属功能'), findsOneWidget);
      await _disposeLoginPage(tester);
    });

    testWidgets('登录页说明蝰蛇母带需标准版 SVIP 且切换需重新验证', (tester) async {
      await _pumpLoginPage(tester, auth: auth);

      expect(
        find.textContaining('蝰蛇母带通常需要标准版 SVIP 权益'),
        findsOneWidget,
      );
      expect(
        find.textContaining('概念版最高常规档位为 Hi-Res'),
        findsOneWidget,
      );
      expect(
        find.textContaining('实际可下载档位以歌曲核验为准'),
        findsOneWidget,
      );
      expect(
        find.textContaining('切换身份需重新验证，不能复用旧身份凭证'),
        findsOneWidget,
      );
      await _disposeLoginPage(tester);
    });

    testWidgets('当前生效身份为标准版时默认选中标准版', (tester) async {
      await client.setLoginCookies(
        'token-std',
        'user-std',
        vipToken: 'vip-std',
        identity: KugouIdentity.standard,
      );
      expect(auth.identity, KugouIdentity.standard);

      await _pumpLoginPage(tester, auth: auth);

      expect(_selectedIdentities(tester), {KugouIdentity.standard});
      expect(
        find.text('将使用标准版身份登录；两种身份凭证相互独立。'),
        findsOneWidget,
      );
      await _disposeLoginPage(tester);
    });

    testWidgets('显式传入 identity 时预选目标身份且不修改当前会话', (tester) async {
      expect(auth.identity, KugouIdentity.lite);
      await _pumpLoginPage(
        tester,
        auth: auth,
        identity: KugouIdentity.standard,
      );

      expect(_selectedIdentities(tester), {KugouIdentity.standard});
      expect(
        find.text('将使用标准版身份登录；两种身份凭证相互独立。'),
        findsOneWidget,
      );
      expect(auth.identity, KugouIdentity.lite, reason: '登录成功前不修改当前会话身份');
      await _disposeLoginPage(tester);
    });

    testWidgets('点击另一身份后选中态与文案立即切换，并可再次切回', (tester) async {
      await _pumpLoginPage(tester, auth: auth);
      expect(_selectedIdentities(tester), {KugouIdentity.lite});

      await tester.tap(find.byKey(_standardKey));
      await tester.pump();

      expect(_selectedIdentities(tester), {KugouIdentity.standard});
      expect(
        find.text('将使用标准版身份登录；两种身份凭证相互独立。'),
        findsOneWidget,
      );
      expect(
        find.text('将使用概念版身份登录；两种身份凭证相互独立。'),
        findsNothing,
      );
      expect(auth.identity, KugouIdentity.lite, reason: '选择器只影响本次登录，不改当前会话');
      expect(find.text('输入手机号并获取验证码'), findsOneWidget);

      await tester.tap(find.byKey(_liteKey));
      await tester.pump();

      expect(_selectedIdentities(tester), {KugouIdentity.lite});
      expect(
        find.text('将使用概念版身份登录；两种身份凭证相互独立。'),
        findsOneWidget,
      );
      await _disposeLoginPage(tester);
    });

    testWidgets('320 宽窄屏下身份卡片与选择器可正常切换且不溢出', (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await _pumpLoginPage(tester, auth: auth);

      expect(tester.takeException(), isNull);
      expect(find.text('概念版'), findsOneWidget);
      expect(find.text('标准版'), findsOneWidget);
      expect(
        find.text('将使用概念版身份登录；两种身份凭证相互独立。'),
        findsOneWidget,
      );

      await tester.tap(find.byKey(_standardKey));
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(_selectedIdentities(tester), {KugouIdentity.standard});
      expect(
        find.text('将使用标准版身份登录；两种身份凭证相互独立。'),
        findsOneWidget,
      );

      // 切到扫码模式后整页仍由 SingleChildScrollView 承载，不产生溢出异常。
      await tester.tap(find.text('酷狗扫码'));
      await _flushPumps(tester);
      expect(tester.takeException(), isNull);
      await _disposeLoginPage(tester);
    });
  });

  group('切换身份重置登录流程', () {
    testWidgets('切换身份清空旧验证码、取消倒计时并复位状态与 loading', (tester) async {
      adapter.replyJson(KugouEndpoints.captchaSent, {
        'status': 1,
        'data': <String, dynamic>{},
      });
      await _pumpLoginPage(tester, auth: auth);

      await tester.enterText(_field('手机号'), '13800138000');
      await tester.enterText(_field('验证码'), '123456');
      await tester.pump();
      expect(_codeInputText(tester), '123456');

      await tester.tap(find.text('获取验证码'));
      await _flushPumps(tester);

      final captchaRequests = adapter.requestsTo(KugouEndpoints.captchaSent);
      expect(captchaRequests, hasLength(1));
      expect(_platformOf(captchaRequests.single), 'lite');
      expect(captchaRequests.single.queryParameters['mobile'], '13800138000');
      expect(find.text('验证码已发送'), findsOneWidget);
      expect(find.text('60s'), findsOneWidget);
      expect(
        _outlinedButton(tester, '60s').onPressed,
        isNull,
        reason: '倒计时期间不应重复发送',
      );

      await tester.tap(find.byKey(_standardKey));
      await tester.pump();

      expect(_selectedIdentities(tester), {KugouIdentity.standard});
      expect(
        find.text('将使用标准版身份登录；两种身份凭证相互独立。'),
        findsOneWidget,
      );
      expect(_codeInputText(tester), isEmpty, reason: '验证码与身份绑定，必须清空');
      expect(find.text('123456'), findsNothing);
      expect(find.text('验证码已发送'), findsNothing);
      expect(find.text('60s'), findsNothing);
      expect(find.text('输入手机号并获取验证码'), findsOneWidget);
      expect(
        _outlinedButton(tester, '获取验证码').onPressed,
        isNotNull,
        reason: '发送中 / 倒计时状态必须复位',
      );
      expect(_filledButton(tester, '登录').onPressed, isNotNull);
      expect(auth.identity, KugouIdentity.lite);

      // 旧倒计时已取消：时间推进后既不会出现秒数，也不会把状态改回去。
      await tester.pump(const Duration(seconds: 65));
      expect(find.text('60s'), findsNothing);
      expect(find.text('输入手机号并获取验证码'), findsOneWidget);
      expect(find.text('获取验证码'), findsOneWidget);
      await _disposeLoginPage(tester);
    });

    testWidgets('旧身份验证码发送的迟到响应被丢弃，新身份重新发送仍带正确身份', (tester) async {
      final liteResponse = Completer<ResponseBody>();
      adapter.on(KugouEndpoints.captchaSent, (options) {
        if (_platformOf(options) == 'lite') return liteResponse.future;
        return Future.value(
          _json({
            'status': 1,
            'data': <String, dynamic>{},
          }),
        );
      });
      await _pumpLoginPage(tester, auth: auth);
      await tester.enterText(_field('手机号'), '13800138000');
      await tester.pump();

      await tester.tap(find.text('获取验证码'));
      await _flushPumps(tester);

      expect(find.text('正在发送验证码…'), findsOneWidget);
      expect(_outlinedButton(tester, '发送中…').onPressed, isNull);
      expect(adapter.requestsTo(KugouEndpoints.captchaSent), hasLength(1));

      // 旧请求仍在途时切换身份：loading 立即复位，界面回到初始状态。
      await tester.tap(find.byKey(_standardKey));
      await tester.pump();

      expect(_selectedIdentities(tester), {KugouIdentity.standard});
      expect(find.text('输入手机号并获取验证码'), findsOneWidget);
      expect(find.text('正在发送验证码…'), findsNothing);
      expect(_outlinedButton(tester, '获取验证码').onPressed, isNotNull);

      // 旧身份迟到返回成功：不得显示已发送、不得启动倒计时。
      liteResponse.complete(
        _json({
          'status': 1,
          'data': <String, dynamic>{},
        }),
      );
      await _flushPumps(tester);

      expect(find.text('验证码已发送'), findsNothing);
      expect(find.text('60s'), findsNothing);
      expect(find.text('输入手机号并获取验证码'), findsOneWidget);
      expect(_outlinedButton(tester, '获取验证码').onPressed, isNotNull);

      // 用户在新身份下重新获取验证码：请求带标准版身份，响应正常生效。
      await tester.tap(find.text('获取验证码'));
      await _flushPumps(tester);

      final requests = adapter.requestsTo(KugouEndpoints.captchaSent);
      expect(requests, hasLength(2));
      expect(_platformOf(requests[0]), 'lite');
      expect(_platformOf(requests[1]), 'standard');
      expect(requests[1].queryParameters['mobile'], '13800138000');
      expect(find.text('验证码已发送'), findsOneWidget);
      expect(find.text('60s'), findsOneWidget);
      await _disposeLoginPage(tester);
    });
  });

  group('手机验证码登录链路', () {
    testWidgets('手机登录与 adoptLogin 使用选中身份，成功后 pop(true)', (tester) async {
      adapter.replyJson(KugouEndpoints.loginCellphone, {
        'status': 1,
        'error_code': 0,
        'data': <String, dynamic>{
          'token': 'token-std',
          'userid': 'uid-std',
          'vip_token': 'vip-std',
          't1': 't1-std',
        },
      });
      final host = await _openLoginFromHost(tester, auth: auth);
      expect(auth.identity, KugouIdentity.lite);
      expect(find.byKey(_identityGroupKey), findsOneWidget);

      await tester.tap(find.byKey(_standardKey));
      await tester.pump();
      expect(_selectedIdentities(tester), {KugouIdentity.standard});

      await tester.enterText(_field('手机号'), '13800138000');
      await tester.enterText(_field('验证码'), '654321');
      await tester.pump();

      await tester.tap(find.text('登录'));
      await _flushPumps(tester);
      await tester.pumpAndSettle();

      expect(host.popped, isTrue);
      expect(host.value, isTrue);
      final loginRequests = adapter.requestsTo(KugouEndpoints.loginCellphone);
      expect(loginRequests, hasLength(1));
      final request = loginRequests.single;
      expect(_platformOf(request), 'standard');
      expect(request.queryParameters['mobile'], '13800138000');
      expect(request.queryParameters['code'], '654321');

      // adoptLogin 以标准版写入并生效：当前会话在登录成功后才切到标准版。
      expect(auth.loggedIn, isTrue);
      expect(auth.hasVipToken, isTrue);
      expect(auth.userid, 'uid-std');
      expect(auth.identity, KugouIdentity.standard);
      final saved = auth.savedAccounts
          .where((account) => account.userid == 'uid-std')
          .toList();
      expect(saved, hasLength(1));
      expect(saved.single.identity, KugouIdentity.standard);
      await _disposeLoginPage(tester);
    });

    testWidgets('旧身份手机登录的迟到响应不会调用 adoptLogin 或更新界面', (tester) async {
      final liteLogin = Completer<ResponseBody>();
      adapter.on(KugouEndpoints.loginCellphone, (_) => liteLogin.future);
      await _pumpLoginPage(tester, auth: auth);
      await tester.enterText(_field('手机号'), '13800138000');
      await tester.enterText(_field('验证码'), '123456');
      await tester.pump();

      await tester.tap(find.text('登录'));
      await _flushPumps(tester);

      final loginRequests = adapter.requestsTo(KugouEndpoints.loginCellphone);
      expect(loginRequests, hasLength(1));
      expect(_platformOf(loginRequests.single), 'lite');
      expect(find.text('正在登录…'), findsOneWidget);
      expect(_filledButton(tester, '登录中…').onPressed, isNull);

      await tester.tap(find.byKey(_standardKey));
      await tester.pump();

      expect(_selectedIdentities(tester), {KugouIdentity.standard});
      expect(find.text('输入手机号并获取验证码'), findsOneWidget);
      expect(find.text('正在登录…'), findsNothing);
      expect(find.text('登录中…'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(_filledButton(tester, '登录').onPressed, isNotNull);
      expect(_codeInputText(tester), isEmpty);

      // 旧身份迟到返回成功凭证。
      liteLogin.complete(
        _json({
          'status': 1,
          'error_code': 0,
          'data': <String, dynamic>{
            'token': 'token-lite',
            'userid': 'uid-lite',
            'vip_token': 'vip-lite',
            't1': 't1-lite',
          },
        }),
      );
      await _flushPumps(tester);

      expect(auth.identity, KugouIdentity.lite, reason: 'adoptLogin 不应被旧身份的响应调用');
      expect(auth.loggedIn, isFalse);
      expect(auth.savedAccounts, isEmpty);
      expect(find.text('输入手机号并获取验证码'), findsOneWidget);
      expect(find.text('登录成功，正在获取 VIP 凭证…'), findsNothing);
      expect(find.text('登录请求失败，请检查网络或稍后重试'), findsNothing);
      expect(_filledButton(tester, '登录').onPressed, isNotNull);
      expect(_codeInputText(tester), isEmpty);
      await _disposeLoginPage(tester);
    });
  });

  group('扫码登录链路', () {
    void registerQrResponders({Completer<ResponseBody>? liteKey}) {
      adapter.on(KugouEndpoints.loginQrKey, (options) {
        final identity = _platformOf(options);
        if (identity == 'lite' && liteKey != null) return liteKey.future;
        return Future.value(
          _json({
            'status': 1,
            'data': <String, dynamic>{'qrcode': '$identity-qr-key'},
          }),
        );
      });
      adapter.on(KugouEndpoints.loginQrCreate, (options) async {
        return _json({
          'status': 1,
          'data': <String, dynamic>{'base64': _kQrBase64},
        });
      });
    }

    testWidgets('扫码模式下切换身份会自动用新身份重新加载二维码并轮询', (tester) async {
      registerQrResponders();
      adapter.replyJson(KugouEndpoints.loginQrCheck, {
        'status': 1,
        'data': <String, dynamic>{'status': 1},
      });

      await _pumpLoginPage(tester, auth: auth);
      await tester.tap(find.text('酷狗扫码'));
      await _flushPumps(tester);

      expect(find.text('请用酷狗音乐 App 扫码登录'), findsOneWidget);
      expect(
        _platformOf(adapter.requestsTo(KugouEndpoints.loginQrKey).single),
        'lite',
      );
      expect(
        _platformOf(adapter.requestsTo(KugouEndpoints.loginQrCreate).single),
        'lite',
      );
      expect(
        adapter.requestsTo(KugouEndpoints.loginQrCreate).single.queryParameters['key'],
        'lite-qr-key',
      );

      // 处于扫码模式时切到标准版：自动用新身份重新获取 key 并创建二维码。
      await tester.tap(find.byKey(_standardKey));
      await _flushPumps(tester);

      expect(_selectedIdentities(tester), {KugouIdentity.standard});
      final keyRequests = adapter.requestsTo(KugouEndpoints.loginQrKey);
      final createRequests = adapter.requestsTo(KugouEndpoints.loginQrCreate);
      expect(keyRequests, hasLength(2));
      expect(createRequests, hasLength(2));
      expect(_platformOf(keyRequests.last), 'standard');
      expect(_platformOf(createRequests.last), 'standard');
      expect(createRequests.last.queryParameters['key'], 'standard-qr-key');
      expect(find.text('请用酷狗音乐 App 扫码登录'), findsOneWidget);
      expect(find.text('正在生成二维码…'), findsNothing);

      // 旧身份的轮询定时器已取消：推进时间只产生标准版身份的状态检查。
      await tester.pump(const Duration(seconds: 2));
      await _flushPumps(tester);
      await tester.pump(const Duration(seconds: 4));
      await _flushPumps(tester);

      final checkRequests = adapter.requestsTo(KugouEndpoints.loginQrCheck);
      expect(checkRequests.length, greaterThanOrEqualTo(2));
      for (final request in checkRequests) {
        expect(_platformOf(request), 'standard');
        expect(request.queryParameters['key'], 'standard-qr-key');
      }
      expect(find.text('等待扫码…'), findsOneWidget);
      await _disposeLoginPage(tester);
    });

    testWidgets('旧身份二维码获取的迟到响应不会覆盖新身份二维码', (tester) async {
      final liteKey = Completer<ResponseBody>();
      registerQrResponders(liteKey: liteKey);
      adapter.replyJson(KugouEndpoints.loginQrCheck, {
        'status': 1,
        'data': <String, dynamic>{'status': 1},
      });

      await _pumpLoginPage(tester, auth: auth);
      await tester.tap(find.text('酷狗扫码'));
      await _flushPumps(tester);

      // 旧身份的二维码 key 还没返回：处于加载中，尚未请求创建二维码。
      expect(find.text('正在生成二维码…'), findsOneWidget);
      expect(adapter.requestsTo(KugouEndpoints.loginQrCreate), isEmpty);

      await tester.tap(find.byKey(_standardKey));
      await _flushPumps(tester);

      expect(_selectedIdentities(tester), {KugouIdentity.standard});
      expect(find.text('请用酷狗音乐 App 扫码登录'), findsOneWidget);
      expect(find.text('正在生成二维码…'), findsNothing);
      final createRequests = adapter.requestsTo(KugouEndpoints.loginQrCreate);
      expect(createRequests, hasLength(1));
      expect(_platformOf(createRequests.single), 'standard');
      expect(createRequests.single.queryParameters['key'], 'standard-qr-key');

      // 旧身份迟到的 key 响应被丢弃：不会用旧 key 创建二维码，也不回退界面状态。
      liteKey.complete(
        _json({
          'status': 1,
          'data': <String, dynamic>{'qrcode': 'lite-late-key'},
        }),
      );
      await _flushPumps(tester);

      expect(adapter.requestsTo(KugouEndpoints.loginQrCreate), hasLength(1));
      expect(find.text('请用酷狗音乐 App 扫码登录'), findsOneWidget);
      expect(find.text('正在生成二维码…'), findsNothing);
      expect(find.text('二维码获取失败，请刷新重试'), findsNothing);
      expect(_selectedIdentities(tester), {KugouIdentity.standard});
      await _disposeLoginPage(tester);
    });

    testWidgets('旧身份扫码状态检查的迟到响应不会更新界面或调用 adoptLogin', (tester) async {
      final liteCheck = Completer<ResponseBody>();
      registerQrResponders();
      adapter.on(KugouEndpoints.loginQrCheck, (options) {
        if (_platformOf(options) == 'lite') return liteCheck.future;
        return Future.value(
          _json({
            'status': 1,
            'data': <String, dynamic>{'status': 1},
          }),
        );
      });

      await _pumpLoginPage(tester, auth: auth);
      await tester.tap(find.text('酷狗扫码'));
      await _flushPumps(tester);
      expect(find.text('请用酷狗音乐 App 扫码登录'), findsOneWidget);

      // 2 秒后旧身份发起轮询并挂起。
      await tester.pump(const Duration(seconds: 2));
      await _flushPumps(tester);
      final firstChecks = adapter.requestsTo(KugouEndpoints.loginQrCheck);
      expect(firstChecks, hasLength(1));
      expect(_platformOf(firstChecks.single), 'lite');
      expect(firstChecks.single.queryParameters['key'], 'lite-qr-key');

      // 旧身份轮询仍在途时切到标准版：旧定时器取消，新身份重新加载二维码并轮询。
      await tester.tap(find.byKey(_standardKey));
      await _flushPumps(tester);

      expect(_selectedIdentities(tester), {KugouIdentity.standard});
      expect(find.text('请用酷狗音乐 App 扫码登录'), findsOneWidget);
      expect(
        adapter.requestsTo(KugouEndpoints.loginQrCreate).last.queryParameters['key'],
        'standard-qr-key',
      );

      // 旧身份迟到返回“扫码成功 + 凭证”：不得更新状态，也不得调用 adoptLogin。
      liteCheck.complete(
        _json({
          'status': 1,
          'data': <String, dynamic>{
            'status': 4,
            'token': 'lite-late-token',
            'userid': 'lite-late-uid',
            'vip_token': 'lite-late-vip',
            't1': 'lite-late-t1',
          },
        }),
      );
      await _flushPumps(tester);

      expect(find.text('扫码成功，正在获取 VIP 凭证…'), findsNothing);
      expect(find.text('请用酷狗音乐 App 扫码登录'), findsOneWidget);
      expect(auth.identity, KugouIdentity.lite, reason: '旧身份的迟到扫码结果不得写入凭证');
      expect(auth.loggedIn, isFalse);
      expect(auth.savedAccounts, isEmpty);
      expect(_selectedIdentities(tester), {KugouIdentity.standard});

      // 新身份的轮询继续正常进行。
      await tester.pump(const Duration(seconds: 2));
      await _flushPumps(tester);
      final allChecks = adapter.requestsTo(KugouEndpoints.loginQrCheck);
      expect(allChecks.length, greaterThanOrEqualTo(2));
      expect(_platformOf(allChecks.last), 'standard');
      expect(allChecks.last.queryParameters['key'], 'standard-qr-key');
      expect(find.text('等待扫码…'), findsOneWidget);
      await _disposeLoginPage(tester);
    });

    testWidgets('扫码登录成功时以当前选中的身份采纳凭证并 pop(true)', (tester) async {
      registerQrResponders();
      adapter.on(KugouEndpoints.loginQrCheck, (options) async {
        if (_platformOf(options) == 'standard' &&
            options.queryParameters['key'] == 'standard-qr-key') {
          return _json({
            'status': 1,
            'data': <String, dynamic>{
              'status': 4,
              'token': 'qr-std-token',
              'userid': 'qr-std-uid',
              'vip_token': 'qr-std-vip',
              't1': 'qr-std-t1',
            },
          });
        }
        return _json({
          'status': 1,
          'data': <String, dynamic>{'status': 1},
        });
      });

      final host = await _openLoginFromHost(tester, auth: auth);
      await tester.tap(find.text('酷狗扫码'));
      await _flushPumps(tester);

      await tester.tap(find.byKey(_standardKey));
      await _flushPumps(tester);
      expect(auth.identity, KugouIdentity.lite, reason: '登录成功前不切换当前会话');

      await tester.pump(const Duration(seconds: 2));
      await _flushPumps(tester);
      await tester.pumpAndSettle();

      final checks = adapter.requestsTo(KugouEndpoints.loginQrCheck);
      expect(checks, isNotEmpty);
      for (final request in checks) {
        expect(_platformOf(request), 'standard');
        expect(request.queryParameters['key'], 'standard-qr-key');
      }
      expect(host.popped, isTrue);
      expect(host.value, isTrue);
      expect(auth.identity, KugouIdentity.standard);
      expect(auth.loggedIn, isTrue);
      expect(auth.userid, 'qr-std-uid');
      expect(auth.hasVipToken, isTrue);
      final saved = auth.savedAccounts
          .where((account) => account.userid == 'qr-std-uid')
          .toList();
      expect(saved, hasLength(1));
      expect(saved.single.identity, KugouIdentity.standard);
      await _disposeLoginPage(tester);
    });
  });
}
