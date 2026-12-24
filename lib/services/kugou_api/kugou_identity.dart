/// 酷狗账号身份（决定 Rust 内核使用哪一套 appid / clientver / 签名参数）。
///
/// 内核 `kugou-api-core` v0.3.0 起支持两套彼此独立的账号身份：
/// - [lite]：酷狗概念版，appid=3116 / clientver=11440，历史默认身份；
/// - [standard]：酷狗音乐标准版，appid=1005 / clientver=20489，可上探更高音质档位。
///
/// 两套身份的 token / vip_token / t1 不可混用，因此调用方必须：
/// 1. 登录时显式选择身份；
/// 2. 每个请求带 `X-Kugou-Platform: <id>`；
/// 3. 按 (userid, identity) 隔离账号凭证。
enum KugouIdentity {
  lite(
    id: 'lite',
    label: '概念版',
    appid: '3116',
    clientver: '11440',
    conceptOnlyEnabled: true,
    maxQualityHint: 'high',
  ),
  standard(
    id: 'standard',
    label: '标准版',
    appid: '1005',
    clientver: '20489',
    conceptOnlyEnabled: false,
    maxQualityHint: 'viper_tape',
  );

  const KugouIdentity({
    required this.id,
    required this.label,
    required this.appid,
    required this.clientver,
    required this.conceptOnlyEnabled,
    required this.maxQualityHint,
  });

  /// 传给内核的值：`lite` / `standard`。
  final String id;

  /// 界面展示名。
  final String label;

  final String appid;
  final String clientver;

  /// 是否允许概念版专属能力（`/youth/*`、`/ai/free/*` 等）。
  final bool conceptOnlyEnabled;

  /// 内核给出的最高常规音质提示（实际可用档位仍取决于账号权益与歌曲资源）。
  final String maxQualityHint;

  /// 宽松解析内核/旧数据的身份值；无法识别时返回 null。
  static KugouIdentity? tryParse(Object? raw) {
    if (raw == null) return null;
    switch (raw.toString().trim().toLowerCase()) {
      case 'lite':
      case 'concept':
      case 'youth':
      case '3116':
        return KugouIdentity.lite;
      case 'standard':
      case 'std':
      case 'normal':
      case '1005':
        return KugouIdentity.standard;
      default:
        return null;
    }
  }

  /// 解析身份；缺失或未知时回退到历史默认身份 lite。
  static KugouIdentity parseOrDefault(Object? raw) =>
      tryParse(raw) ?? KugouIdentity.lite;
}

/// 内核 `GET /identity` 的响应：当前请求实际解析到的身份与能力边界。
class KugouIdentityInfo {
  const KugouIdentityInfo({
    required this.identity,
    required this.appid,
    required this.clientver,
    required this.conceptOnlyEnabled,
    required this.maxQualityHint,
  });

  final KugouIdentity identity;
  final String appid;
  final String clientver;
  final bool conceptOnlyEnabled;
  final String maxQualityHint;

  factory KugouIdentityInfo.fromJson(Map<String, dynamic> json) {
    final identity = KugouIdentity.parseOrDefault(json['identity']);
    return KugouIdentityInfo(
      identity: identity,
      appid: json['appid']?.toString() ?? identity.appid,
      clientver: json['clientver']?.toString() ?? identity.clientver,
      conceptOnlyEnabled: json['concept_only_enabled'] is bool
          ? json['concept_only_enabled'] as bool
          : identity.conceptOnlyEnabled,
      maxQualityHint:
          json['max_quality_hint']?.toString() ?? identity.maxQualityHint,
    );
  }
}
