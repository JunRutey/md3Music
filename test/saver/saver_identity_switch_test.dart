import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/data/models/kugou_account.dart';
import 'package:md3music/saver/saver_identity_switch.dart';
import 'package:md3music/saver/saver_profile.dart';
import 'package:md3music/services/kugou_api/kugou_identity.dart';
import 'package:md3music/services/kugou_api/kugou_models.dart';

void main() {
  group('音频保存器身份切换', () {
    test('目标身份始终是当前身份的另一套身份', () {
      expect(saverOtherIdentity(KugouIdentity.lite), KugouIdentity.standard);
      expect(saverOtherIdentity(KugouIdentity.standard), KugouIdentity.lite);
    });

    test('优先选择目标身份下最近登录且未过期的已保存账号', () {
      final accounts = [
        KugouAccount(userid: 'current-lite', loginTime: 100),
        KugouAccount(
          userid: 'standard-old',
          loginTime: 10,
          identity: KugouIdentity.standard,
        ),
        KugouAccount(
          userid: 'standard-new',
          loginTime: 20,
          identity: KugouIdentity.standard,
        ),
        KugouAccount(
          userid: 'standard-expired',
          loginTime: 30,
          identity: KugouIdentity.standard,
          expired: true,
        ),
      ];

      final selected = saverLatestSavedAccountFor(
        accounts,
        KugouIdentity.standard,
      );
      expect(selected?.userid, 'standard-new');
      expect(selected?.identity, KugouIdentity.standard);
    });

    test('目标身份没有可用账号时返回 null 以进入该身份登录', () {
      final accounts = [
        KugouAccount(userid: 'current-lite', loginTime: 100),
        KugouAccount(
          userid: 'standard-expired',
          loginTime: 30,
          identity: KugouIdentity.standard,
          expired: true,
        ),
      ];
      expect(
        saverLatestSavedAccountFor(accounts, KugouIdentity.standard),
        isNull,
      );
    });
  });

  test('同一 userid 切换身份时资料重新拉取且旧身份响应不会覆盖新资料', () async {
    final oldIdentity = Completer<KugouUserDetail?>();
    final newIdentity = Completer<KugouUserDetail?>();
    var calls = 0;
    final controller = SaverProfileController(
      loadDetail: () {
        calls++;
        return calls == 1 ? oldIdentity.future : newIdentity.future;
      },
      readCached: (_) => null,
      writeCached: (String userid, {String? nickname, String? avatar}) async {},
    );
    addTearDown(controller.dispose);

    controller.syncFromAuth(
      loggedIn: true,
      userid: 'same-uid',
      identity: KugouIdentity.lite,
    );
    expect(calls, 1);

    controller.syncFromAuth(
      loggedIn: true,
      userid: 'same-uid',
      identity: KugouIdentity.standard,
    );
    expect(calls, 2, reason: 'userid 相同但身份不同，必须重新绑定资料');
    expect(controller.nickname, isNull);

    newIdentity.complete(
      const KugouUserDetail(nickname: '标准版资料', avatar: 'https://std/a.jpg'),
    );
    await pumpEventQueue();
    expect(controller.nickname, '标准版资料');
    expect(controller.avatarUrl, 'https://std/a.jpg');

    oldIdentity.complete(
      const KugouUserDetail(nickname: '概念版旧资料', avatar: 'https://lite/a.jpg'),
    );
    await pumpEventQueue();
    expect(controller.nickname, '标准版资料');
    expect(controller.avatarUrl, 'https://std/a.jpg');
  });
}
