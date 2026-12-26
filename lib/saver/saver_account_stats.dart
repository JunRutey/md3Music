import 'dart:async';

import 'package:flutter/foundation.dart';

import '../modules/user/vip_status.dart';
import '../services/kugou_api/kugou_api_client.dart';
import '../services/kugou_api/kugou_identity.dart';
import '../services/kugou_api/kugou_models.dart';

/// 听歌等级/累计时长加载器（测试可注入 fake，不访问真实网络）。
typedef SaverGradeLoader = Future<KugouGradeInfo?> Function();

/// 会员详情加载器（测试可注入 fake，不访问真实网络）。
typedef SaverVipLoader = Future<KugouUserVipDetail?> Function();

/// 接口字段缺失（但请求本身成功）时的统一可读文案。
const String saverStatsNoDataText = '暂无数据';

/// 累计听歌秒数 → 可读时长：`X天Y小时Z分` / `X小时Y分` / `Z分钟`。
///
/// [seconds] 为 null 表示接口没有返回该字段，展示 [saverStatsNoDataText]，
/// 不把「未返回」伪装成 0；显式 0 或负数展示 `0分钟`。
String saverFormatListenDuration(int? seconds) {
  if (seconds == null) return saverStatsNoDataText;
  if (seconds <= 0) return '0分钟';
  final days = seconds ~/ 86400;
  final hours = (seconds % 86400) ~/ 3600;
  final minutes = (seconds % 3600) ~/ 60;
  if (days > 0) return '$days天$hours小时$minutes分';
  if (hours > 0) return '$hours小时$minutes分';
  return '$minutes分钟';
}

/// 听歌时长优先取服务器累计 `d_sec`，缺失时回退 `duration`。
int? saverGradeDurationSeconds(KugouGradeInfo? grade) =>
    grade?.dSec ?? grade?.duration;

/// 解析 `/user/grade/info` 的原始响应：null、业务失败或解析异常都返回 null。
///
/// 供默认加载器使用，也便于纯函数测试覆盖字段解析与异常安全。
KugouGradeInfo? saverParseGradeResponse(Map<String, dynamic>? json) {
  if (json == null) return null;
  // 业务失败（如凭证失效）与传输失败同样视为该路失败，避免把错误响应
  // 当成空等级展示成「暂无数据」。
  if (!KugouApiClient.isBizOk(json)) return null;
  try {
    final parsed = KugouGradeInfo.fromJson(json);
    final rawData = json['data'];
    final data = rawData is Map ? rawData : json;
    // KugouGradeInfo.fromJson 内部用 _parseInt，缺失字段会被填成 0。
    // 这里按原始响应里键是否存在（且非 null）还原为 null，让 UI 能展示
    // 「暂无数据」，而不是把未返回的等级/时长/成长值伪装成 0。
    bool present(List<String> keys) =>
        keys.any((key) => data[key] != null);
    return KugouGradeInfo(
      dSec: present(const ['d_sec', 'dSec']) ? parsed.dSec : null,
      duration: present(const ['duration']) ? parsed.duration : null,
      pGrade: present(const ['p_grade', 'pGrade']) ? parsed.pGrade : null,
      pCurrentPoint: present(const ['p_current_point', 'pCurrentPoint'])
          ? parsed.pCurrentPoint
          : null,
      pGradePoint: present(const ['p_grade_point', 'pGradePoint'])
          ? parsed.pGradePoint
          : null,
      pNextGrade: present(const ['p_next_grade', 'pNextGrade'])
          ? parsed.pNextGrade
          : null,
      pNextGradePoint: present(
        const ['p_next_grade_point', 'pNextGradePoint'],
      )
          ? parsed.pNextGradePoint
          : null,
      serverTime: parsed.serverTime,
    );
  } catch (error) {
    debugPrint('[SaverAccountStats] 听歌等级响应解析失败: $error');
    return null;
  }
}

/// 听歌等级进度：当前成长值 / 下一等级成长值，clamp 到 `[0, 1]`。
///
/// 任一值缺失、当前值非正或下一等级值非正（含 0 分母）时回退 `0`。
double saverGradeProgress(int? currentPoint, int? nextPoint) {
  if (currentPoint == null || nextPoint == null) return 0.0;
  if (currentPoint <= 0 || nextPoint <= 0) return 0.0;
  return (currentPoint / nextPoint).clamp(0.0, 1.0).toDouble();
}

/// 听歌等级文案：`LV.N`；接口未返回等级时为 [saverStatsNoDataText]。
String saverGradeLevelText(KugouGradeInfo? grade) {
  final level = grade?.pGrade;
  if (level == null) return saverStatsNoDataText;
  return 'LV.$level';
}

/// 成长值文案：`当前 / 下一等级 成长值`；只缺一侧时该侧显示 `--`，
/// 两侧都缺失时为 [saverStatsNoDataText]。
String saverGradePointsText(KugouGradeInfo? grade) {
  final current = grade?.pCurrentPoint;
  final next = grade?.pNextGradePoint;
  if (current == null && next == null) return saverStatsNoDataText;
  return '${current ?? '--'} / ${next ?? '--'} 成长值';
}

/// 会员等级文案：超级会员 `SVIP N`，普通会员 `VIP N`；
/// 接口未返回等级（或 `member_type=none`）时为 [saverStatsNoDataText]。
///
/// kugou-api-core v0.4.0 起 [KugouUserVipDetail.vipLevel] 只从
/// `data.membership_summary.level`（会员且正整数）解析；`<= 0` 或 null
/// 按「未返回等级」处理。上游允许普通会员（member_type=vip）也携带
/// 正 level（如 Lite 成长等级），不能一律称作 SVIP。
String saverMembershipLevelText(KugouUserVipDetail? vip) {
  final level = vip?.vipLevel;
  if (level == null || level <= 0) return saverStatsNoDataText;
  final type = vip?.memberType?.trim().toLowerCase();
  if (type == 'none') return saverStatsNoDataText;
  if (type == 'vip') return 'VIP $level';
  return 'SVIP $level';
}

/// 相对到期时间文案，口径与旧版 [formatVipExpireText] 一致。
///
/// [now] 仅供测试注入固定时间；缺省时直接复用旧版实现（系统当前时间）。
String? saverFormatVipExpireText(String? endTime, {DateTime? now}) {
  if (now == null) return formatVipExpireText(endTime);
  if (endTime == null || endTime.isEmpty) return null;
  final expireDate = DateTime.tryParse(endTime.replaceFirst(' ', 'T'));
  if (expireDate == null) return null;
  final diff = expireDate.difference(now);
  if (diff.isNegative) return '已过期';
  final totalMinutes = diff.inMinutes;
  final totalHours = diff.inHours;
  final days = diff.inDays;
  if (days > 365) return '${days ~/ 365}年后到期';
  if (days > 30) return '${days ~/ 30}个月后到期';
  if (days > 0) return '$days天后到期';
  if (totalHours > 0) return '$totalHours小时后到期';
  if (totalMinutes > 0) return '$totalMinutes分钟后到期';
  return '即将到期';
}

/// 单条会员状态的展示摘要：Lite 为畅听 `tvip` / 概念 `svip` 业务线，
/// Standard 为基于 `membership_summary` 的单一 `standard` 行。
class SaverMembershipRow {
  const SaverMembershipRow({
    required this.productType,
    required this.title,
    required this.active,
    required this.status,
    this.expireTime,
    this.expireAtText,
  });

  /// `tvip`=畅听会员，`svip`=概念会员，`standard`=标准版主站会员。
  final String productType;

  /// 展示标题：畅听会员 / 概念会员 / 超级会员 / 音乐会员 / 会员状态。
  final String title;

  /// Lite 是否命中 `busi_vip.is_vip == 1`；Standard 取 `membership_summary.is_member`。
  final bool active;

  /// 可直接展示的状态：未开通 / 相对到期文案（如 `5天后到期`）/ 已开通；
  /// 会员接口整体缺失（`vip == null`）时为 [saverStatsNoDataText]。
  final String status;

  /// 生效记录的原始 `vip_end_time`；无生效记录或字段缺失时为 null。
  final String? expireTime;

  /// `yyyy-MM-dd HH:mm` 格式的到期时间；无生效记录或无法解析时为 null。
  final String? expireAtText;
}

/// Lite：畅听会员（`tvip`）、概念会员（`svip`）两条业务线的展示摘要；
/// Standard：由 `membership_summary` 生成的单一 `standard` 会员状态行。
///
/// 同一业务线可能同时存在签到短期会员与购买的长期会员（均为 `is_vip == 1`），
/// 这里通过旧版 [findActiveBusiVip] 取 `vip_end_time` 最晚的一条，避免把签到
/// 短期权益当成最终状态。
///
/// - [vip] 为 null（会员接口未取到）：两行都标记未生效、状态为「暂无数据」；
/// - 接口成功但没有生效记录：状态为「未开通」；
/// - 生效记录缺少或无法解析到期时间：状态为「已开通」；
/// - [now] 仅用于测试固定相对到期时间，缺省使用系统当前时间。
List<SaverMembershipRow> saverMembershipRows(
  KugouUserVipDetail? vip, {
  DateTime? now,
  KugouIdentity identity = KugouIdentity.lite,
}) {
  // Standard 走官方 V3/V2 链路，没有概念版 tvip/svip 业务线；只展示
  // 规范化摘要给出的主站会员状态，避免「SVIP 3 + 两个未开通」的自相矛盾。
  if (identity == KugouIdentity.standard) {
    return <SaverMembershipRow>[_saverStandardMembershipRow(vip, now: now)];
  }
  return <SaverMembershipRow>[
    _saverMembershipRow(vip, productType: 'tvip', title: '畅听会员', now: now),
    _saverMembershipRow(vip, productType: 'svip', title: '概念会员', now: now),
  ];
}

SaverMembershipRow _saverStandardMembershipRow(
  KugouUserVipDetail? vip, {
  DateTime? now,
}) {
  const productType = 'standard';
  final memberType = vip?.memberType?.trim().toLowerCase();
  final title = memberType == 'suvip'
      ? '超级会员'
      : memberType == 'vip'
      ? '音乐会员'
      : '会员状态';
  if (vip == null || vip.isMember == null) {
    return SaverMembershipRow(
      productType: productType,
      title: title,
      active: false,
      status: saverStatsNoDataText,
    );
  }
  if (vip.isMember != true) {
    return SaverMembershipRow(
      productType: productType,
      title: title,
      active: false,
      status: '未开通',
    );
  }
  return _saverActiveMembershipRow(
    productType: productType,
    title: title,
    endTime: vip.expireTime?.trim() ?? '',
    now: now,
  );
}

SaverMembershipRow _saverMembershipRow(
  KugouUserVipDetail? vip, {
  required String productType,
  required String title,
  DateTime? now,
}) {
  if (vip == null) {
    return SaverMembershipRow(
      productType: productType,
      title: title,
      active: false,
      status: saverStatsNoDataText,
    );
  }
  final active = findActiveBusiVip(vip.busiVipList, productType);
  if (active == null) {
    return SaverMembershipRow(
      productType: productType,
      title: title,
      active: false,
      status: '未开通',
    );
  }
  return _saverActiveMembershipRow(
    productType: productType,
    title: title,
    endTime: active['vip_end_time']?.toString().trim() ?? '',
    now: now,
  );
}

SaverMembershipRow _saverActiveMembershipRow({
  required String productType,
  required String title,
  required String endTime,
  DateTime? now,
}) {
  if (endTime.isEmpty) {
    return SaverMembershipRow(
      productType: productType,
      title: title,
      active: true,
      status: '已开通',
    );
  }
  final parsed = DateTime.tryParse(endTime.replaceFirst(' ', 'T'));
  if (parsed == null) {
    return SaverMembershipRow(
      productType: productType,
      title: title,
      active: true,
      status: '已开通',
      expireTime: endTime,
    );
  }
  final absolute = formatVipDateTime(endTime);
  return SaverMembershipRow(
    productType: productType,
    title: title,
    active: true,
    status: saverFormatVipExpireText(endTime, now: now) ?? absolute,
    expireTime: endTime,
    expireAtText: absolute,
  );
}

/// 保存器账号面板的云端统计控制器：听歌等级/累计时长 + 会员等级/会员状态。
///
/// 只负责展示数据的加载与账号绑定，不修改凭证，也不向服务器上报时长。
/// 数据源默认来自 [KugouApiClient.getGradeInfo] 与
/// [KugouApiClient.getUserVipDetail]，测试可通过 [loadGrade]/[loadVip] 注入
/// fake（此时不会构造 [KugouApiClient]，不触碰平台存储）。
///
/// 两路接口并行请求、独立容错：
/// - 只有一路失败：保留另一路成功结果，[error] 给出可重试提示；
/// - 两路都失败：[error] 为统一失败提示，数据为空，可调用 [refresh] 重试；
/// - 退出登录、切换 userid 或身份（概念版/标准版）：立即清空旧绑定数据，
///   旧代次的迟到响应（无论成功或失败）都会被丢弃。
class SaverAccountStatsController extends ChangeNotifier {
  SaverAccountStatsController({
    KugouApiClient? api,
    SaverGradeLoader? loadGrade,
    SaverVipLoader? loadVip,
  }) : _api = api,
       _loadGradeOverride = loadGrade,
       _loadVipOverride = loadVip;

  /// 两路都失败时的统一错误文案。
  static const String syncFailedMessage = '账号数据同步失败，请稍后重试';

  /// 仅听歌等级/时长这一路失败时的错误文案。
  static const String gradeSyncFailedMessage = '听歌等级与时长暂未同步';

  /// 仅会员信息这一路失败时的错误文案。
  static const String vipSyncFailedMessage = '会员信息暂未同步';

  KugouApiClient? _api;
  final SaverGradeLoader? _loadGradeOverride;
  final SaverVipLoader? _loadVipOverride;

  KugouGradeInfo? _grade;
  KugouUserVipDetail? _vip;
  bool _loading = false;
  bool _loaded = false;
  String? _error;
  bool _gradeFailed = false;
  bool _vipFailed = false;
  String? _boundUserId;
  KugouIdentity _boundIdentity = KugouIdentity.lite;
  bool _disposed = false;
  int _generation = 0;

  /// 最近一次同步成功的听歌等级；未加载、该路失败或未登录时为 null。
  KugouGradeInfo? get grade => _grade;

  /// 最近一次同步成功的会员详情；未加载、该路失败或未登录时为 null。
  KugouUserVipDetail? get vip => _vip;

  /// 当前绑定是否正在同步（首次加载或手动刷新）。
  bool get loading => _loading;

  /// 当前绑定是否已完成过至少一次同步（成功或失败均算完成）。
  bool get loaded => _loaded;

  /// 最近一次同步的错误提示；两路都成功或同步中时为 null。
  String? get error => _error;

  /// 最近一次同步中，听歌等级/时长这一路是否失败。
  bool get gradeFailed => _gradeFailed;

  /// 最近一次同步中，会员信息这一路是否失败。
  bool get vipFailed => _vipFailed;

  /// 当前绑定的账号 userid；未登录为 null。
  String? get userid => _boundUserId;

  /// 当前绑定的身份；未登录时为默认 [KugouIdentity.lite]。
  KugouIdentity get identity => _boundIdentity;

  /// 是否已绑定登录账号。
  bool get bound => _boundUserId != null;

  /// 是否已有任一可展示的云端结果。
  bool get hasData => _grade != null || _vip != null;

  /// 仅在真正需要请求默认接口时创建客户端单例。
  KugouApiClient get _client => _api ?? (_api = KugouApiClient());

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  static String? _cleanUserId(String? userid) {
    final trimmed = userid?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  /// 跟随登录态变化（由页面在 auth 通知时调用）。
  ///
  /// - 未登录或 userid 为空：清空绑定、数据与错误，不再发起请求；
  /// - 同一 userid + 身份重复通知：直接忽略，不重复请求也不重置状态；
  /// - 登录、切换账号，或同一 userid 在概念版/标准版之间切换：立即清空
  ///   旧数据并以新代次自动加载两路接口。
  ///
  /// [identity] 缺省按 [KugouIdentity.lite] 处理（与保存器个人资料一致）。
  void syncFromAuth({
    required bool loggedIn,
    String? userid,
    KugouIdentity? identity,
  }) {
    if (_disposed) return;
    final uid = _cleanUserId(userid);
    final effectiveIdentity = identity ?? KugouIdentity.lite;
    if (!loggedIn || uid == null) {
      if (_boundUserId == null &&
          !_loading &&
          !_loaded &&
          _error == null &&
          _grade == null &&
          _vip == null) {
        return;
      }
      _generation++;
      _boundUserId = null;
      _boundIdentity = KugouIdentity.lite;
      _grade = null;
      _vip = null;
      _loading = false;
      _loaded = false;
      _error = null;
      _gradeFailed = false;
      _vipFailed = false;
      _notify();
      return;
    }
    if (_boundUserId == uid && _boundIdentity == effectiveIdentity) return;
    _boundUserId = uid;
    _boundIdentity = effectiveIdentity;
    unawaited(_beginLoad(clearPrevious: true));
  }

  /// 手动刷新 / 失败重试；未登录或已销毁时不发请求。
  ///
  /// 调用后立即进入 [loading] 并清除旧 [error]；刷新期间保留当前已展示的
  /// 数据，待本次两路都返回后再统一替换。若期间被更新的刷新或账号切换取代，
  /// 本次结果会被丢弃，以新代次为准。
  ///
  /// 完成后以本次结果为准：失败的那一路会被清空（不把旧数据当最新展示），
  /// 两路都失败时数据为空、可继续用 [refresh] 重试。
  Future<void> refresh() async {
    if (_disposed || _boundUserId == null) return;
    await _beginLoad(clearPrevious: false);
  }

  Future<void> _beginLoad({required bool clearPrevious}) {
    final token = ++_generation;
    if (clearPrevious) {
      _grade = null;
      _vip = null;
      _loaded = false;
    }
    _loading = true;
    _error = null;
    _gradeFailed = false;
    _vipFailed = false;
    _notify();
    return _runLoad(token);
  }

  Future<KugouGradeInfo?> _defaultLoadGrade() async {
    final json = await _client.getGradeInfo();
    return saverParseGradeResponse(json);
  }

  Future<KugouUserVipDetail?> _defaultLoadVip() {
    return _client.getUserVipDetail();
  }

  Future<({KugouGradeInfo? value, bool ok})> _fetchGrade() async {
    try {
      final loader = _loadGradeOverride ?? _defaultLoadGrade;
      final value = await loader();
      return (value: value, ok: value != null);
    } catch (error) {
      debugPrint('[SaverAccountStats] 听歌等级获取失败: $error');
      return (value: null, ok: false);
    }
  }

  Future<({KugouUserVipDetail? value, bool ok})> _fetchVip() async {
    try {
      final loader = _loadVipOverride ?? _defaultLoadVip;
      final value = await loader();
      return (value: value, ok: value != null);
    } catch (error) {
      debugPrint('[SaverAccountStats] 会员信息获取失败: $error');
      return (value: null, ok: false);
    }
  }

  Future<void> _runLoad(int token) async {
    // 两路同时发起，各自内部捕获异常，互不丢弃对方结果。
    final gradeFuture = _fetchGrade();
    final vipFuture = _fetchVip();
    final gradeResult = await gradeFuture;
    final vipResult = await vipFuture;
    if (_disposed || token != _generation) return;
    _grade = gradeResult.ok ? gradeResult.value : null;
    _vip = vipResult.ok ? vipResult.value : null;
    _gradeFailed = !gradeResult.ok;
    _vipFailed = !vipResult.ok;
    _loading = false;
    _loaded = true;
    _error = _gradeFailed && _vipFailed
        ? syncFailedMessage
        : _gradeFailed
        ? gradeSyncFailedMessage
        : _vipFailed
        ? vipSyncFailedMessage
        : null;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    super.dispose();
  }
}
