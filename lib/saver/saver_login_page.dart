import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/kugou_api/kugou_identity.dart';
import '../services/kugou_api/kugou_models.dart';
import 'saver_auth.dart';

/// 登录成功后的提示文案：只陈述凭证状态，不承诺所有档位可下载。
String saverLoginSuccessMessage({
  required bool hasVipToken,
  required KugouIdentity identity,
}) {
  return hasVipToken
      ? '登录成功（${identity.label}）：VIP 凭证已就绪；实际可下载档位以歌曲核验为准'
      : '登录成功（${identity.label}），但未取得 VIP 凭证；请退出登录后改用手机验证码登录';
}

/// 账号面板的 VIP 状态说明：凭证就绪不等于任何歌曲、任何档位都可下载。
String saverVipCredentialStatusText({
  required bool refreshing,
  required bool vipReady,
}) {
  if (refreshing) return '正在同步 VIP 凭证…';
  if (vipReady) return 'VIP 凭证已就绪；实际可下载档位以歌曲核验为准';
  return '未取得 VIP 凭证；请刷新重试，或退出后改用手机验证码登录';
}

String? _credentialText(dynamic value) {
  if (value == null) return null;
  final text = value.toString();
  return text.isEmpty ? null : text;
}

Uint8List? _decodeBase64Image(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  var data = raw.trim();
  final comma = data.lastIndexOf(',');
  if (data.startsWith('data:') && comma >= 0) {
    data = data.substring(comma + 1);
  }
  try {
    return base64Decode(data);
  } catch (_) {
    return null;
  }
}

/// 极简登录页：只保留手机号验证码登录与酷狗 App 扫码登录。
class SaverLoginPage extends StatefulWidget {
  const SaverLoginPage({super.key, required this.auth, this.identity});

  final SaverAuthController auth;

  /// 本次登录要写入的身份；省略时沿用当前生效身份。
  ///
  /// 从「切换到另一身份」进入时显式传入目标身份：在登录成功前不修改
  /// 当前会话，手机验证码、扫码创建与轮询都使用同一目标身份。
  final KugouIdentity? identity;

  @override
  State<SaverLoginPage> createState() => _SaverLoginPageState();
}

class _SaverLoginPageState extends State<SaverLoginPage> {
  /// 本次登录使用的身份。可在登录页内切换；切换后旧身份的验证码、二维码
  /// 与在途请求全部作废，因此它不是 final。
  late KugouIdentity _identity;
  final _phoneCtrl = TextEditingController();
  final _codeCtrl = TextEditingController();
  int _mode = 0; // 0=手机验证码，1=酷狗扫码

  /// 身份代次：每次切换身份递增。验证码发送、手机登录与 adoptLogin 都用
  /// 它判断响应是否仍属于当前身份，避免旧身份的迟到响应更新 UI 或写入凭证。
  int _identityEpoch = 0;

  bool _sending = false;
  bool _loggingIn = false;
  int _countdown = 0;
  Timer? _countdownTimer;
  String _status = '输入手机号并获取验证码';
  String? _error;

  Timer? _qrTimer;
  int _qrGeneration = 0;
  bool _qrLoading = false;
  bool _qrPollInFlight = false;
  Uint8List? _qrBytes;
  String _qrStatus = '正在生成二维码…';
  bool _qrExpired = false;

  @override
  void initState() {
    super.initState();
    _identity = widget.identity ?? widget.auth.identity;
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _qrTimer?.cancel();
    _phoneCtrl.dispose();
    _codeCtrl.dispose();
    super.dispose();
  }

  /// 手机验证码链路（发送 / 登录 / adoptLogin）的响应是否仍属于当前身份。
  bool _isCurrentFlow(KugouIdentity identity, int epoch) {
    return mounted && identity == _identity && epoch == _identityEpoch;
  }

  /// 二维码链路（获取 key / 创建 / 轮询 / adoptLogin）的响应是否仍属于当前身份。
  bool _isCurrentQrFlow(int generation, KugouIdentity identity, int epoch) {
    return _isCurrentFlow(identity, epoch) && generation == _qrGeneration;
  }

  /// 在登录页内切换登录身份。
  ///
  /// 验证码与二维码都绑定身份，因此切换时必须重置整个登录流程：
  /// 取消倒计时与轮询定时器、递增二维码代次与身份代次、清空二维码与旧验证码、
  /// 复位 loading 标志，防止旧身份的迟到响应污染新身份界面或调用 adoptLogin。
  void _selectIdentity(KugouIdentity next) {
    if (next == _identity) return;
    _countdownTimer?.cancel();
    _countdownTimer = null;
    _qrTimer?.cancel();
    _qrTimer = null;
    _qrPollInFlight = false;
    _qrGeneration++;
    _identityEpoch++;
    _codeCtrl.clear();
    final reloadQr = _mode == 1;
    setState(() {
      _identity = next;
      _sending = false;
      _loggingIn = false;
      _countdown = 0;
      _error = null;
      _status = _mode == 0 ? '输入手机号并获取验证码' : '请使用酷狗音乐 App 扫码';
      _qrLoading = false;
      _qrBytes = null;
      _qrExpired = false;
      _qrStatus = '正在生成二维码…';
    });
    // 扫码模式下立即用新身份重新加载二维码；验证码模式保持当前表单，
    // 由用户重新获取绑定新身份的验证码。
    if (reloadQr) unawaited(_loadQr());
  }

  void _switchMode(int next) {
    if (next == _mode) return;
    _qrTimer?.cancel();
    _qrTimer = null;
    _qrGeneration++;
    _qrPollInFlight = false;
    setState(() {
      _mode = next;
      _error = null;
      _status = next == 0 ? '输入手机号并获取验证码' : '请使用酷狗音乐 App 扫码';
      _qrBytes = null;
      _qrExpired = false;
    });
    if (next == 1) unawaited(_loadQr());
  }

  void _startCountdown(int epoch) {
    _countdown = 60;
    _countdownTimer?.cancel();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted || epoch != _identityEpoch) {
        timer.cancel();
        return;
      }
      setState(() {
        _countdown--;
        if (_countdown <= 0) timer.cancel();
      });
    });
  }

  Future<void> _sendCode() async {
    if (_sending || _loggingIn) return;
    final phone = _phoneCtrl.text.trim();
    if (!RegExp(r'^1\d{10}$').hasMatch(phone)) {
      setState(() {
        _error = '请输入 11 位手机号';
        _status = '';
      });
      return;
    }
    final identity = _identity;
    final epoch = _identityEpoch;
    setState(() {
      _sending = true;
      _error = null;
      _status = '正在发送验证码…';
    });
    try {
      final res = await widget.auth.api.sendLoginCaptcha(
        phone,
        identity: identity,
      );
      if (!_isCurrentFlow(identity, epoch)) return;
      if (res?['status'] == 1) {
        setState(() {
          _status = '验证码已发送';
          _error = null;
        });
        _startCountdown(epoch);
      } else {
        setState(() {
          _error = res?['error_msg']?.toString() ?? res?['msg']?.toString() ?? '验证码发送失败，请稍后重试';
          _status = '';
        });
      }
    } catch (e) {
      if (!_isCurrentFlow(identity, epoch)) return;
      setState(() {
        _error = '验证码发送失败，请检查网络后重试';
        _status = '';
      });
    } finally {
      // 身份已切换时由切换逻辑复位 loading，旧响应不得再改写新身份的状态。
      if (_isCurrentFlow(identity, epoch)) {
        setState(() => _sending = false);
      }
    }
  }

  Future<void> _loginWithPhone() async {
    if (_loggingIn) return;
    final identity = _identity;
    final epoch = _identityEpoch;
    final phone = _phoneCtrl.text.trim();
    final code = _codeCtrl.text.trim();
    if (!RegExp(r'^1\d{10}$').hasMatch(phone)) {
      setState(() {
        _error = '请输入 11 位手机号';
        _status = '';
      });
      return;
    }
    if (code.length < 4) {
      setState(() {
        _error = '请输入短信验证码';
        _status = '';
      });
      return;
    }
    setState(() {
      _loggingIn = true;
      _error = null;
      _status = '正在登录…';
    });
    try {
      final res = await widget.auth.api.loginByCellphone(
        phone,
        code,
        identity: identity,
      );
      if (!_isCurrentFlow(identity, epoch)) return;
      if (res == null) {
        setState(() {
          _error = '登录请求失败，请检查网络或稍后重试';
          _status = '';
        });
        return;
      }
      final rawData = res['data'];
      final data = rawData is Map
          ? Map<String, dynamic>.from(rawData)
          : <String, dynamic>{};
      final candidates = data['info_list'] ?? data['user_list'] ?? data['userList'];
      if (candidates is List && candidates.isNotEmpty) {
        setState(() {
          _error = '该手机号绑定多个账号，请改用酷狗扫码登录';
          _status = '';
        });
        return;
      }
      final rawStatus = res['status'];
      final statusOk = rawStatus == 1 || rawStatus == '1' || rawStatus == 1.0;
      final token = _credentialText(data['token']) ?? _credentialText(res['token']);
      final userid = _credentialText(data['userid']) ?? _credentialText(res['userid']);
      final vipToken = _credentialText(data['vip_token']) ?? _credentialText(res['vip_token']);
      final t1 = _credentialText(data['t1']) ?? _credentialText(res['t1']);
      if (statusOk && token != null && userid != null) {
        setState(() => _status = '登录成功，正在获取 VIP 凭证…');
        final ok = await widget.auth.adoptLogin(
          token: token,
          userid: userid,
          vipToken: vipToken,
          t1: t1,
          identity: identity,
        );
        if (!_isCurrentFlow(identity, epoch)) return;
        if (ok) {
          Navigator.of(context).pop(true);
        } else {
          setState(() {
            _error = widget.auth.lastError ?? '登录凭证保存失败，请重试';
            _status = '';
          });
        }
      } else {
        setState(() {
          _error = res['error_msg']?.toString() ?? data['error_msg']?.toString() ?? res['msg']?.toString() ?? '登录失败，请检查验证码后重试';
          _status = '';
        });
      }
    } catch (e) {
      if (!_isCurrentFlow(identity, epoch)) return;
      setState(() {
        _error = '登录失败，请检查网络后重试';
        _status = '';
      });
    } finally {
      if (_isCurrentFlow(identity, epoch)) {
        setState(() => _loggingIn = false);
      }
    }
  }

  Future<void> _loadQr() async {
    final generation = ++_qrGeneration;
    final identity = _identity;
    final epoch = _identityEpoch;
    _qrTimer?.cancel();
    _qrTimer = null;
    _qrPollInFlight = false;
    setState(() {
      _qrLoading = true;
      _qrBytes = null;
      _qrExpired = false;
      _error = null;
      _qrStatus = '正在生成二维码…';
    });
    try {
      final key = await widget.auth.api.getLoginQrKey(identity: identity);
      if (!_isCurrentQrFlow(generation, identity, epoch)) return;
      final qrKey = key?.qrcode;
      if (qrKey == null || qrKey.isEmpty) {
        setState(() {
          _qrLoading = false;
          _qrExpired = true;
          _qrStatus = '二维码获取失败，请刷新重试';
        });
        return;
      }
      final created = await widget.auth.api.createLoginQr(
        qrKey,
        identity: identity,
      );
      if (!_isCurrentQrFlow(generation, identity, epoch)) return;
      final bytes = _decodeBase64Image(created?.base64);
      if (bytes == null) {
        setState(() {
          _qrLoading = false;
          _qrExpired = true;
          _qrStatus = '二维码生成失败，请刷新重试';
        });
        return;
      }
      setState(() {
        _qrLoading = false;
        _qrBytes = bytes;
        _qrStatus = '请用酷狗音乐 App 扫码登录';
      });
      _startQrPolling(generation, qrKey, identity, epoch);
    } catch (e) {
      if (!_isCurrentQrFlow(generation, identity, epoch)) return;
      setState(() {
        _qrLoading = false;
        _qrExpired = true;
        _qrStatus = '二维码生成失败，请刷新重试';
      });
    }
  }

  void _startQrPolling(
    int generation,
    String qrKey,
    KugouIdentity identity,
    int epoch,
  ) {
    _qrTimer?.cancel();
    _qrTimer = Timer.periodic(const Duration(seconds: 2), (timer) async {
      if (!_isCurrentQrFlow(generation, identity, epoch) || _mode != 1) {
        timer.cancel();
        return;
      }
      if (_qrPollInFlight) return;
      _qrPollInFlight = true;
      try {
        final result = await widget.auth.api.checkLoginQr(
          qrKey,
          identity: identity,
        );
        if (!_isCurrentQrFlow(generation, identity, epoch)) return;
        if (result == null) return;
        await _handleQrResult(
          timer,
          result,
          generation: generation,
          identity: identity,
          epoch: epoch,
        );
      } catch (e) {
        if (!_isCurrentQrFlow(generation, identity, epoch)) return;
        timer.cancel();
        setState(() {
          _qrExpired = true;
          _qrStatus = '扫码状态检查失败，请刷新二维码';
        });
      } finally {
        // 只有仍属于当前二维码代次时才归还 in-flight 标志：
        // 旧身份迟到的响应不能把新身份正在进行的轮询误标为空闲。
        if (generation == _qrGeneration) _qrPollInFlight = false;
      }
    });
  }

  Future<void> _handleQrResult(
    Timer timer,
    KugouQrCheck result, {
    required int generation,
    required KugouIdentity identity,
    required int epoch,
  }) async {
    if (!_isCurrentQrFlow(generation, identity, epoch) || _mode != 1) {
      timer.cancel();
      return;
    }
    final status = result.status;
    if (status == 4) {
      final token = result.token;
      final userid = result.userid;
      if (token == null || token.isEmpty || userid == null || userid.isEmpty) {
        timer.cancel();
        setState(() {
          _qrExpired = true;
          _qrStatus = '登录响应缺少凭证，请刷新二维码重试';
        });
        return;
      }
      timer.cancel();
      setState(() => _qrStatus = '扫码成功，正在获取 VIP 凭证…');
      final ok = await widget.auth.adoptLogin(
        token: token,
        userid: userid,
        vipToken: result.vipToken,
        t1: result.t1,
        identity: identity,
      );
      if (!_isCurrentQrFlow(generation, identity, epoch)) return;
      if (ok) {
        Navigator.of(context).pop(true);
      } else {
        setState(() {
          _qrExpired = true;
          _qrStatus = widget.auth.lastError ?? '登录凭证保存失败，请刷新二维码重试';
        });
      }
      return;
    }
    if (status == 800 || status == 0) {
      timer.cancel();
      setState(() {
        _qrExpired = true;
        _qrStatus = '二维码已过期，请点击刷新';
      });
      return;
    }
    if (status == 2 || status == 803) {
      setState(() => _qrStatus = '已扫码，请在手机上确认登录');
    } else if (status == 1) {
      setState(() => _qrStatus = '等待扫码…');
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('登录酷狗账号')),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: scheme.secondaryContainer.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(Icons.info_outline_rounded, color: scheme.onSecondaryContainer),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                '将使用${_identity.label}身份登录；两种身份凭证相互独立。',
                                style: textTheme.bodyMedium?.copyWith(color: scheme.onSecondaryContainer),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        SegmentedButton<KugouIdentity>(
                          key: const Key('saver-login-identity'),
                          segments: const [
                            ButtonSegment(
                              value: KugouIdentity.lite,
                              label: Text('概念版', key: Key('saver-login-identity-lite')),
                            ),
                            ButtonSegment(
                              value: KugouIdentity.standard,
                              label: Text('标准版', key: Key('saver-login-identity-standard')),
                            ),
                          ],
                          selected: {_identity},
                          onSelectionChanged: (selected) => _selectIdentity(selected.first),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          '标准版不提供概念版专属功能；切换身份后需重新获取验证码或扫码。',
                          style: textTheme.bodySmall?.copyWith(color: scheme.onSecondaryContainer),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '蝰蛇母带通常需要标准版 SVIP 权益；概念版最高常规档位为 Hi-Res，'
                          '实际可下载档位以歌曲核验为准。切换身份需重新验证，不能复用旧身份凭证。',
                          style: textTheme.bodySmall?.copyWith(color: scheme.onSecondaryContainer),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 18),
                  SegmentedButton<int>(
                    segments: const [
                      ButtonSegment(value: 0, icon: Icon(Icons.sms_outlined), label: Text('手机验证码')),
                      ButtonSegment(value: 1, icon: Icon(Icons.qr_code_2_rounded), label: Text('酷狗扫码')),
                    ],
                    selected: {_mode},
                    onSelectionChanged: (selected) => _switchMode(selected.first),
                  ),
                  const SizedBox(height: 22),
                  if (_mode == 0) _buildPhoneForm(scheme, textTheme) else _buildQrPanel(scheme, textTheme),
                  if (_status.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Text(_status, textAlign: TextAlign.center, style: textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(color: scheme.errorContainer, borderRadius: BorderRadius.circular(12)),
                      child: Text(_error!, style: textTheme.bodyMedium?.copyWith(color: scheme.onErrorContainer)),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPhoneForm(ColorScheme scheme, TextTheme textTheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _phoneCtrl,
          keyboardType: TextInputType.phone,
          textInputAction: TextInputAction.next,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(11)],
          decoration: const InputDecoration(
            labelText: '手机号',
            hintText: '输入 11 位手机号',
            prefixIcon: Icon(Icons.phone_android_rounded),
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 14),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                controller: _codeCtrl,
                keyboardType: TextInputType.number,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _loginWithPhone(),
                inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
                decoration: const InputDecoration(
                  labelText: '验证码',
                  hintText: '短信验证码',
                  prefixIcon: Icon(Icons.lock_outline_rounded),
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            const SizedBox(width: 10),
            SizedBox(
              height: 56,
              child: OutlinedButton(
                onPressed: _sending || _countdown > 0 || _loggingIn ? null : _sendCode,
                child: Text(_sending ? '发送中…' : _countdown > 0 ? '${_countdown}s' : '获取验证码'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),
        SizedBox(
          height: 52,
          child: FilledButton.icon(
            onPressed: _loggingIn ? null : _loginWithPhone,
            icon: _loggingIn
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.login_rounded),
            label: Text(_loggingIn ? '登录中…' : '登录'),
          ),
        ),
      ],
    );
  }

  Widget _buildQrPanel(ColorScheme scheme, TextTheme textTheme) {
    return Column(
      children: [
        Container(
          width: 240,
          height: 240,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: Center(
            child: _qrLoading
                ? const CircularProgressIndicator()
                : _qrBytes != null
                    ? Image.memory(_qrBytes!, fit: BoxFit.contain)
                    : Icon(Icons.qr_code_2_rounded, size: 96, color: scheme.outline),
          ),
        ),
        const SizedBox(height: 16),
        Text(_qrStatus, textAlign: TextAlign.center, style: textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
        const SizedBox(height: 14),
        OutlinedButton.icon(
          onPressed: _qrLoading ? null : _loadQr,
          icon: const Icon(Icons.refresh_rounded),
          label: Text(_qrExpired ? '刷新二维码' : '换一张二维码'),
        ),
      ],
    );
  }
}
