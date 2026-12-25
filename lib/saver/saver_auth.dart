import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/models/kugou_account.dart';
import '../services/kugou_api/kugou_api_client.dart';
import '../services/kugou_api/kugou_identity.dart';

/// 极简保存器唯一的账号状态控制器。
///
/// 登录态、VIP 凭证都以 [KugouApiClient] 为唯一来源；界面不再维护第二份
/// `_isLoggedIn`，避免出现“页面显示已登录、保存服务却认为未登录”的分裂。
class SaverAuthController extends ChangeNotifier {
  SaverAuthController({KugouApiClient? api})
    : _api = api ?? KugouApiClient();

  final KugouApiClient _api;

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

  /// 当前生效的酷狗身份（概念版 / 标准版）。
  KugouIdentity get identity => _api.identity;

  /// 已保存的账号摘要，最近登录的排在前面。
  List<KugouAccount> get savedAccounts => _api.sortedAccounts;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// 启动时恢复已有登录态，并在缺少 vip_token 时自动刷新一次。
  Future<void> initialize() async {
    await _api.isLoggedInWhenReady();
    unawaited(_api.registerDevice());
    if (_api.isLoggedIn && !_api.hasVipToken) {
      _refreshing = true;
      _notify();
      await _api.refreshSession();
      _refreshing = false;
    }
    _initializing = false;
    _notify();
  }

  /// 保存登录响应中的凭证，并立即补齐缺失的 VIP 凭证。
  Future<bool> adoptLogin({
    required String token,
    required String userid,
    String? vipToken,
    String? t1,
    KugouIdentity? identity,
  }) async {
    _refreshing = true;
    _lastError = null;
    _notify();
    try {
      await _api.setLoginCookies(
        token,
        userid,
        vipToken: vipToken,
        t1: t1,
        identity: identity ?? _api.identity,
      );
      debugPrint(
        '[SaverAuth] 登录凭证已保存 hasVip=${_api.hasVipToken} '
        'hasT1=${_api.t1 != null}',
      );
      if (!_api.hasVipToken) {
        await _api.refreshSession();
        debugPrint(
          '[SaverAuth] VIP 凭证补齐结果 hasVip=${_api.hasVipToken}',
        );
      }
      if (!_api.hasVipToken) {
        _lastError = '登录成功，但未取得 VIP 凭证；请退出后改用手机验证码登录';
      }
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

  /// 切换到另一身份下已保存的账号。
  ///
  /// 凭证按 (userid, identity) 隔离，由 [KugouApiClient.switchToUser] 读取；
  /// 切换失败时旧账号仍然有效，不会出现半切换状态。
  Future<bool> switchToSavedAccount(KugouAccount account) async {
    if (_refreshing) return false;
    _refreshing = true;
    _lastError = null;
    _notify();
    try {
      final switched = await _api.switchToUser(
        account.userid,
        identity: account.identity,
      );
      if (!switched) {
        _lastError = '切换账号失败，请重新登录${account.identity.label}账号';
        return false;
      }
      if (!_api.hasVipToken) {
        await _api.refreshSession();
      }
      return _api.isLoggedIn;
    } catch (e) {
      debugPrint('[SaverAuth] 切换身份失败: $e');
      _lastError = '切换账号失败，请重试';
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
