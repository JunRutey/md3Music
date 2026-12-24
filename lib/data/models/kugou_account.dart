import 'dart:convert';

import '../../services/kugou_api/kugou_identity.dart';

/// 已保存的酷狗账号摘要（用于账号管理列表展示）。
///
/// 凭证本体（token / vip_token）存于按 userid 隔离的 SharedPreferences 键中，
/// 此处仅保存展示用信息 + 最近登录时间（用于排序，最近登录靠前）。
class KugouAccount {
  final String userid;

  /// 该账号所属的内核身份（概念版 lite / 标准版 standard）。
  ///
  /// 同一 userid 在两种身份下是两套独立账号（凭证不可互通），因此账号列表
  /// 以 (userid, identity) 唯一标识；旧版本持久化的条目没有该字段，按历史
  /// 行为视为概念版 lite。
  final KugouIdentity identity;

  /// 昵称/头像可变：登录或刷新用户信息后回填。
  String? nickname;
  String? avatar;

  /// 最近登录时间（epoch 秒）。
  final int loginTime;

  /// 该账号的登录态是否已过期（切换时校验 token 发现失效）。
  /// 过期账号在账号管理列表显示「登录已过期」，重新登录成功后被清除。
  final bool expired;

  KugouAccount({
    required this.userid,
    this.nickname,
    this.avatar,
    required this.loginTime,
    this.expired = false,
    this.identity = KugouIdentity.lite,
  });

  factory KugouAccount.fromJson(Map<String, dynamic> json) {
    return KugouAccount(
      userid: json['userid']?.toString() ?? '',
      nickname: json['nickname']?.toString(),
      avatar: json['avatar']?.toString(),
      loginTime: json['loginTime'] is int ? json['loginTime'] as int : 0,
      expired: json['expired'] == true,
      identity: KugouIdentity.parseOrDefault(json['identity']),
    );
  }

  Map<String, dynamic> toJson() => {
        'userid': userid,
        'identity': identity.id,
        'nickname': nickname,
        'avatar': avatar,
        'loginTime': loginTime,
        'expired': expired,
      };

  KugouAccount copyWith({
    String? nickname,
    String? avatar,
    int? loginTime,
    bool? expired,
  }) {
    return KugouAccount(
      userid: userid,
      identity: identity,
      nickname: nickname ?? this.nickname,
      avatar: avatar ?? this.avatar,
      loginTime: loginTime ?? this.loginTime,
      expired: expired ?? this.expired,
    );
  }

  /// 账号的稳定唯一键：userid 可能跨身份重复，必须带上身份标签。
  String get key => '${identity.id}:$userid';

  /// 序列化整个账号列表。
  static String encodeList(List<KugouAccount> accounts) =>
      jsonEncode(accounts.map((a) => a.toJson()).toList());

  /// 反序列化账号列表；解析失败返回空列表（容错）。
  static List<KugouAccount> decodeList(String? raw) {
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map<String, dynamic>>()
          .map(KugouAccount.fromJson)
          .where((a) => a.userid.isNotEmpty)
          .toList();
    } catch (_) {
      return [];
    }
  }
}
