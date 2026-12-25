import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/models/kugou_account.dart';
import '../services/kugou_api/kugou_api_client.dart';
import '../services/kugou_api/kugou_identity.dart';
import '../services/kugou_api/kugou_models.dart';

typedef SaverUserDetailLoader = Future<KugouUserDetail?> Function();
typedef SaverProfileCacheReader = KugouAccount? Function(String userid);
typedef SaverProfileCacheWriter =
    Future<void> Function(String userid, {String? nickname, String? avatar});

/// 保存器的账号资料控制器：只负责展示用的头像与昵称。
///
/// 凭证、VIP 刷新仍全部由 `SaverAuthController` / [KugouApiClient] 管理。
/// 这里从 `/user/detail` 读取公开资料，并复用客户端已持久化的账号摘要
/// （`KugouAccount.nickname/avatar`）做离线首屏缓存，避免重启后只看到占位图。
class SaverProfileController extends ChangeNotifier {
  SaverProfileController({
    KugouApiClient? api,
    SaverUserDetailLoader? loadDetail,
    SaverProfileCacheReader? readCached,
    SaverProfileCacheWriter? writeCached,
  }) : _api = api ?? KugouApiClient(),
       _loadDetailOverride = loadDetail,
       _readCachedOverride = readCached,
       _writeCachedOverride = writeCached;

  final KugouApiClient _api;
  final SaverUserDetailLoader? _loadDetailOverride;
  final SaverProfileCacheReader? _readCachedOverride;
  final SaverProfileCacheWriter? _writeCachedOverride;

  String? _boundUserId;
  KugouIdentity _boundIdentity = KugouIdentity.lite;
  String? _nickname;
  String? _avatarUrl;
  bool _loading = false;
  bool _disposed = false;
  String? _lastError;
  int _generation = 0;

  /// 当前资料所属账号；未登录为 null。
  String? get userid => _boundUserId;
  bool get bound => _boundUserId != null;

  /// 酷狗昵称；尚未取得时为 null。
  String? get nickname => _nickname;

  /// 酷狗头像地址（已由模型把 `{size}` 替换为 400 档）。
  String? get avatarUrl => _avatarUrl;
  bool get loading => _loading;
  String? get lastError => _lastError;

  /// 界面展示名：资料未到或拉取失败时给出可读兜底，而不是裸露 userid。
  String get displayName {
    final name = _nickname;
    if (name != null && name.isNotEmpty) return name;
    if (_boundUserId == null) return '未登录';
    if (_loading) return '正在获取昵称…';
    return '酷狗用户';
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  KugouAccount? _readCached(String userid) {
    final override = _readCachedOverride;
    if (override != null) return override(userid);
    for (final account in _api.savedAccounts) {
      if (account.userid == userid && account.identity == _boundIdentity) {
        return account;
      }
    }
    return null;
  }

  Future<KugouUserDetail?> _loadDetail() {
    final override = _loadDetailOverride;
    if (override != null) return override();
    return _api.getUserDetail();
  }

  Future<void> _writeCached(
    String userid, {
    String? nickname,
    String? avatar,
  }) async {
    final override = _writeCachedOverride;
    if (override != null) {
      await override(userid, nickname: nickname, avatar: avatar);
      return;
    }
    await _api.updateAccountProfile(
      userid,
      nickname: nickname,
      avatar: avatar,
    );
  }

  static String? _clean(dynamic value) {
    if (value == null) return null;
    final text = value.toString().trim();
    return text.isEmpty ? null : text;
  }

  /// 跟随登录态变化（由页面在 auth 通知时调用）。
  ///
  /// 同一账号的重复通知不会重复请求；账号切换会立即清掉旧头像和旧昵称，
  /// 防止短暂显示上一个账号的资料。
  void syncFromAuth({
    required bool loggedIn,
    String? userid,
    KugouIdentity? identity,
  }) {
    if (_disposed) return;
    final uid = _clean(userid);
    final effectiveIdentity = identity ?? KugouIdentity.lite;
    if (!loggedIn || uid == null) {
      if (_boundUserId == null) return;
      _generation++;
      _boundUserId = null;
      _boundIdentity = KugouIdentity.lite;
      _nickname = null;
      _avatarUrl = null;
      _loading = false;
      _lastError = null;
      _notify();
      return;
    }
    if (_boundUserId == uid && _boundIdentity == effectiveIdentity) return;
    final generation = ++_generation;
    _boundUserId = uid;
    _boundIdentity = effectiveIdentity;
    _lastError = null;
    final cached = _readCached(uid);
    _nickname = _clean(cached?.nickname);
    _avatarUrl = _clean(cached?.avatar);
    _loading = true;
    _notify();
    unawaited(_fetch(generation, uid));
  }

  /// 手动重试/刷新资料（进入账号面板或刷新 VIP 凭证后调用）。
  Future<void> refresh() async {
    final uid = _boundUserId;
    if (_disposed || uid == null) return;
    final generation = ++_generation;
    if (!_loading) {
      _loading = true;
      _notify();
    }
    await _fetch(generation, uid);
  }

  Future<void> _fetch(int generation, String uid) async {
    try {
      final detail = await _loadDetail();
      if (_disposed ||
          generation != _generation ||
          _boundUserId != uid) {
        return;
      }
      if (detail == null) {
        _lastError = '账号资料获取失败';
        return;
      }
      final nickname = _clean(detail.nickname) ?? _clean(detail.username);
      final avatar = _clean(detail.avatar);
      if (nickname == null && avatar == null) {
        _lastError = '账号资料为空';
        return;
      }
      if (nickname != null) _nickname = nickname;
      if (avatar != null) _avatarUrl = avatar;
      _lastError = null;
      try {
        await _writeCached(uid, nickname: nickname, avatar: avatar);
      } catch (e) {
        // 缓存写入失败不影响本次展示，下次进入仍会重新请求。
        debugPrint('[SaverProfile] 缓存账号资料失败: $e');
      }
    } catch (e) {
      if (!_disposed && generation == _generation && _boundUserId == uid) {
        _lastError = '账号资料获取失败';
        debugPrint('[SaverProfile] 获取账号资料失败: $e');
      }
    } finally {
      if (!_disposed && generation == _generation && _boundUserId == uid) {
        _loading = false;
        _notify();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    super.dispose();
  }
}
