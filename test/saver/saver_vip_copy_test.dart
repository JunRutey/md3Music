import 'package:flutter_test/flutter_test.dart';

import 'package:md3music/saver/saver_login_page.dart';
import 'package:md3music/services/kugou_api/kugou_identity.dart';

void main() {
  group('保存器登录与账号面板文案', () {
    test('VIP 凭证就绪只陈述凭证，不承诺所有档位可下载', () {
      final lite = saverLoginSuccessMessage(
        hasVipToken: true,
        identity: KugouIdentity.lite,
      );
      expect(lite, contains('概念版'));
      expect(lite, contains('VIP 凭证已就绪'));
      expect(lite, contains('实际可下载档位以歌曲核验为准'));
      expect(lite, isNot(contains('高品质音频已就绪')));
      expect(lite, isNot(contains('无损及以上')));

      final standard = saverLoginSuccessMessage(
        hasVipToken: true,
        identity: KugouIdentity.standard,
      );
      expect(standard, contains('标准版'));
      expect(standard, contains('实际可下载档位以歌曲核验为准'));
      expect(standard, isNot(contains('高品质音频已就绪')));
    });

    test('没有 VIP 凭证时仍明确提示重新登录', () {
      final message = saverLoginSuccessMessage(
        hasVipToken: false,
        identity: KugouIdentity.lite,
      );
      expect(message, contains('未取得 VIP 凭证'));
      expect(message, contains('退出登录后改用手机验证码登录'));
      expect(message, isNot(contains('已就绪')));
    });

    test('账号面板 VIP 状态不夸大实际可保存档位', () {
      final ready = saverVipCredentialStatusText(
        refreshing: false,
        vipReady: true,
      );
      expect(ready, 'VIP 凭证已就绪；实际可下载档位以歌曲核验为准');
      expect(ready, isNot(contains('可保存无损及以上')));
      expect(ready, isNot(contains('高品质音频已就绪')));

      expect(
        saverVipCredentialStatusText(refreshing: true, vipReady: true),
        '正在同步 VIP 凭证…',
      );
      expect(
        saverVipCredentialStatusText(refreshing: false, vipReady: false),
        '未取得 VIP 凭证；请刷新重试，或退出后改用手机验证码登录',
      );
    });
  });
}
