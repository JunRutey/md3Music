import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/data/models/kugou_account.dart';
import 'package:md3music/saver/saver_profile.dart';
import 'package:md3music/services/kugou_api/kugou_models.dart';

void main() {
  group('SaverProfileController', () {
    test('先用账号缓存立即展示，再用云端资料刷新头像和昵称', () async {
      final detail = Completer<KugouUserDetail?>();
      final cache = <String, KugouAccount>{
        '100': KugouAccount(
          userid: '100',
          nickname: '缓存昵称',
          avatar: 'https://cache.example/a.jpg',
          loginTime: 1,
        ),
      };
      final writes = <String>[];
      final controller = SaverProfileController(
        loadDetail: () => detail.future,
        readCached: (userid) => cache[userid],
        writeCached: (String userid, {String? nickname, String? avatar}) async {
          writes.add('$userid|$nickname|$avatar');
        },
      );
      addTearDown(controller.dispose);

      controller.syncFromAuth(loggedIn: true, userid: '100');
      expect(controller.nickname, '缓存昵称');
      expect(controller.avatarUrl, 'https://cache.example/a.jpg');
      expect(controller.displayName, '缓存昵称');
      expect(controller.loading, isTrue);

      detail.complete(
        const KugouUserDetail(
          nickname: '云端昵称',
          avatar: 'https://cdn.example/avatar.jpg',
          userid: '100',
        ),
      );
      await pumpEventQueue();

      expect(controller.nickname, '云端昵称');
      expect(controller.avatarUrl, 'https://cdn.example/avatar.jpg');
      expect(controller.loading, isFalse);
      expect(controller.lastError, isNull);
      expect(writes, ['100|云端昵称|https://cdn.example/avatar.jpg']);
    });

    test('切换账号立即清掉旧资料，迟到的旧账号响应不会覆盖新账号', () async {
      final first = Completer<KugouUserDetail?>();
      final second = Completer<KugouUserDetail?>();
      var calls = 0;
      final controller = SaverProfileController(
        loadDetail: () {
          calls++;
          return calls == 1 ? first.future : second.future;
        },
        readCached: (_) => null,
        writeCached: (String userid, {String? nickname, String? avatar}) async {},
      );
      addTearDown(controller.dispose);

      controller.syncFromAuth(loggedIn: true, userid: 'A');
      controller.syncFromAuth(loggedIn: true, userid: 'A');
      expect(calls, 1, reason: '同一账号重复通知不应重复请求');
      expect(controller.loading, isTrue);
      expect(controller.displayName, '正在获取昵称…');

      controller.syncFromAuth(loggedIn: true, userid: 'B');
      expect(calls, 2);
      expect(controller.userid, 'B');
      expect(controller.nickname, isNull);

      second.complete(
        const KugouUserDetail(nickname: '账号B', avatar: 'https://b.example/a.jpg'),
      );
      await pumpEventQueue();
      expect(controller.nickname, '账号B');
      expect(controller.avatarUrl, 'https://b.example/a.jpg');

      first.complete(
        const KugouUserDetail(nickname: '账号A', avatar: 'https://a.example/a.jpg'),
      );
      await pumpEventQueue();
      expect(controller.userid, 'B');
      expect(controller.nickname, '账号B');
      expect(controller.avatarUrl, 'https://b.example/a.jpg');
    });

    test('资料请求失败保留缓存，退出登录清空头像昵称', () async {
      final controller = SaverProfileController(
        loadDetail: () async => throw StateError('network down'),
        readCached: (userid) => userid == '100'
            ? KugouAccount(
                userid: '100',
                nickname: '离线昵称',
                avatar: 'https://cache.example/offline.jpg',
                loginTime: 1,
              )
            : null,
        writeCached: (String userid, {String? nickname, String? avatar}) async {},
      );
      addTearDown(controller.dispose);

      controller.syncFromAuth(loggedIn: true, userid: '100');
      await pumpEventQueue();
      expect(controller.loading, isFalse);
      expect(controller.nickname, '离线昵称');
      expect(controller.avatarUrl, 'https://cache.example/offline.jpg');
      expect(controller.lastError, '账号资料获取失败');

      controller.syncFromAuth(loggedIn: false, userid: '100');
      expect(controller.bound, isFalse);
      expect(controller.nickname, isNull);
      expect(controller.avatarUrl, isNull);
      expect(controller.displayName, '未登录');
      expect(controller.lastError, isNull);
    });

    test('无缓存且未返回昵称头像时给出可读兜底，昵称为空串时回退用户名', () async {
      final controller = SaverProfileController(
        loadDetail: () async => const KugouUserDetail(
          nickname: '   ',
          username: 'kugou_user',
          avatar: '   ',
        ),
        readCached: (_) => null,
        writeCached: (String userid, {String? nickname, String? avatar}) async {},
      );
      addTearDown(controller.dispose);

      controller.syncFromAuth(loggedIn: true, userid: '200');
      await pumpEventQueue();
      expect(controller.nickname, 'kugou_user');
      expect(controller.displayName, 'kugou_user');
      expect(controller.avatarUrl, isNull);
    });
  });
}
