import 'dart:async';

import 'package:flutter/foundation.dart';

import '../services/kugou_api/kugou_api_client.dart';

/// 极简保存器唯一的账号状态控制器。
///
/// 登录态、VIP 凭证都以 [KugouApiClient] 为唯一来源；界面不再维护第二份
/// `_isLoggedIn`，避免出现“页面显示已登录、保存服务却认为未登录”的分裂。
class SaverAuthController extends ChangeNotifier {
  final KugouApiClient _api = KugouApiClient();

  bool _initializing = true;
  bool _refreshing = false;
  bool _disposed = false;
  String? _lastError;

  KugouApiClient get api => _api;
  bool get initializing => _initializing;
  bool get refreshing => _refreshing;
  bool get loggedIn => _api.isLoggedIn;
  bool get hasVipToken => _api.hasVipToken;
  bool get vipReady => _api.isLoggedIn && _api.hasVipToken;
  String? get userid => _api.userid;
  String? get lastError => _lastError;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// 启动时恢复已有登录态，并在缺少 vip_token 时自动刷新一次。
  Future<void> initialize() async {
    await _api.isLoggedInWhenReady();
    unawaited(_api.registerDevice());
    debugPrint(
      '[VIP-DIAG] initialize loggedIn=${_api.isLoggedIn} hasVip=${_api.hasVipToken} '
      'userid=${_api.userid}',
    );
    if (_api.isLoggedIn && !_api.hasVipToken) {
      _refreshing = true;
      _notify();
      await _api.refreshSession();
      _refreshing = false;
      debugPrint('[VIP-DIAG] initialize after refresh hasVip=${_api.hasVipToken}');
      if (!_api.hasVipToken) {
        await _api.logAuthDiagnostics();
      }
    }
    _initializing = false;
    _notify();
  }

  /// 保存登录响应中的凭证，并立即补齐缺失的 VIP 凭证。
  Future<bool> adoptLogin({
    required String token,
    required String userid,
    String? vipToken,
  }) async {
    _refreshing = true;
    _lastError = null;
    _notify();
    try {
      final initialToken = token;
      debugPrint(
        '[VIP-DIAG] adoptLogin tokenLen=${initialToken.length} '
        'tokenHex32=${RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(initialToken)} '
        'userid=$userid vipLen=${vipToken?.length ?? 0}',
      );
      await _api.setLoginCookies(token, userid, vipToken: vipToken);
      if (!_api.hasVipToken) {
        await _api.refreshSession();
      }
      debugPrint(
        '[VIP-DIAG] adoptLogin done hasVip=${_api.hasVipToken} '
        'tokenLen=${_api.token?.length ?? 0}',
      );
      return _api.isLoggedIn;
    } catch (e) {
      debugPrint('[SaverAuth] 保存登录凭证失败: $e');
      _lastError = '登录凭证保存失败，请重试';
      return false;
    } finally {
      _refreshing = false;
      _notify();
    }
  }

  /// 主动刷新登录凭证；若 VIP 已过期，上游会在这里返回最新权益。
  Future<bool> refreshCredentials() async {
    if (!_api.isLoggedIn) return false;
    if (_refreshing) return _api.hasVipToken;
    _refreshing = true;
    _lastError = null;
    _notify();
    await _api.refreshSession();
    _refreshing = false;
    debugPrint(
      '[VIP-DIAG] manual refresh done loggedIn=${_api.isLoggedIn} hasVip=${_api.hasVipToken}',
    );
    if (!_api.hasVipToken) {
      await _api.logAuthDiagnostics();
    }
    _notify();
    return _api.hasVipToken;
  }

  /// 保存前调用：仅当已登录但本地缺少 vip_token 时才发起刷新。
  Future<bool> ensureVipCredentials() async {
    if (!_api.isLoggedIn) return false;
    if (_api.hasVipToken) return true;
    return refreshCredentials();
  }

  Future<void> logout() async {
    await _api.clearCookies();
    _lastError = null;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
