import '../data/models/kugou_account.dart';
import '../services/kugou_api/kugou_identity.dart';

/// 两套酷狗身份互斥：概念版与标准版的凭证、签名参数不可混用。
KugouIdentity saverOtherIdentity(KugouIdentity current) =>
    current == KugouIdentity.lite ? KugouIdentity.standard : KugouIdentity.lite;

/// 在已保存账号中选出目标身份下最近登录且未标记过期的一条。
///
/// 找不到时返回 null，调用方应进入目标身份的登录流程，而不是强行切换
/// 当前账号或复用另一身份的凭证。
KugouAccount? saverLatestSavedAccountFor(
  Iterable<KugouAccount> accounts,
  KugouIdentity target,
) {
  KugouAccount? latest;
  for (final account in accounts) {
    if (account.identity != target || account.expired) continue;
    if (latest == null || account.loginTime > latest.loginTime) {
      latest = account;
    }
  }
  return latest;
}

/// 账号面板中「当前身份」行的说明文案。
String saverIdentitySwitchSubtitle(KugouIdentity current) {
  return current == KugouIdentity.lite
      ? '切换到标准版后，可使用标准版账号凭证与音质档位'
      : '可切换到概念版，两套身份的账号凭证相互独立';
}
