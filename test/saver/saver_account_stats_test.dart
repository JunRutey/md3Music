import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/saver/saver_account_stats.dart';
import 'package:md3music/saver/saver_account_stats_view.dart';
import 'package:md3music/services/kugou_api/kugou_identity.dart';
import 'package:md3music/services/kugou_api/kugou_models.dart';

KugouGradeInfo _grade({
  int? level = 7,
  int? current = 320,
  int? next = 1000,
  int? seconds = 90061,
}) => KugouGradeInfo(
  pGrade: level,
  pCurrentPoint: current,
  pNextGradePoint: next,
  dSec: seconds,
);

KugouUserVipDetail _vip({
  int? vipLevel = 6,
  bool isVip = true,
  List<Map<String, dynamic>> busiVipList = const [],
}) => KugouUserVipDetail(
  vipLevel: vipLevel,
  isVip: isVip,
  busiVipList: busiVipList,
);

Map<String, dynamic> _busi({
  required String productType,
  int isVip = 1,
  String? endTime,
}) => <String, dynamic>{
  'product_type': productType,
  'is_vip': isVip,
  if (endTime != null) 'vip_end_time': endTime,
};

Future<SaverAccountStatsController> _pumpView(
  WidgetTester tester, {
  required SaverGradeLoader loadGrade,
  required SaverVipLoader loadVip,
  bool compact = true,
}) async {
  final controller = SaverAccountStatsController(
    loadGrade: loadGrade,
    loadVip: loadVip,
  );
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF0F766E)),
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: SaverAccountStatsView(controller: controller, compact: compact),
        ),
      ),
    ),
  );
  return controller;
}

void main() {
  group('saver 账号统计格式化', () {
    test('累计听歌时长按天/小时/分钟格式化，空值不伪装成 0', () {
      expect(saverFormatListenDuration(null), '暂无数据');
      expect(saverFormatListenDuration(0), '0分钟');
      expect(saverFormatListenDuration(-10), '0分钟');
      expect(saverFormatListenDuration(59), '0分钟');
      expect(saverFormatListenDuration(60), '1分钟');
      expect(saverFormatListenDuration(3599), '59分钟');
      expect(saverFormatListenDuration(3600), '1小时0分');
      expect(saverFormatListenDuration(3660), '1小时1分');
      expect(saverFormatListenDuration(86399), '23小时59分');
      expect(saverFormatListenDuration(86400), '1天0小时0分');
      expect(saverFormatListenDuration(90061), '1天1小时1分');
      expect(saverFormatListenDuration(90000), '1天1小时0分');
      expect(
        saverFormatListenDuration(3 * 86400 + 5 * 3600 + 7 * 60 + 9),
        '3天5小时7分',
      );
    });

    test('等级进度 clamp 到 0..1，缺失或非法分母回退 0', () {
      expect(saverGradeProgress(null, 100), 0);
      expect(saverGradeProgress(50, null), 0);
      expect(saverGradeProgress(null, null), 0);
      expect(saverGradeProgress(50, 0), 0);
      expect(saverGradeProgress(50, -5), 0);
      expect(saverGradeProgress(-1, 100), 0);
      expect(saverGradeProgress(150, 100), 1);
      expect(saverGradeProgress(100, 100), 1);
      expect(saverGradeProgress(1, 4), 0.25);
    });

    test('等级/成长值/时长缺失字段给出暂无数据，时长优先 d_sec', () {
      expect(saverGradeLevelText(null), '暂无数据');
      expect(saverGradeLevelText(const KugouGradeInfo()), '暂无数据');
      expect(saverGradeLevelText(const KugouGradeInfo(pGrade: 3)), 'LV.3');

      expect(saverGradePointsText(null), '暂无数据');
      expect(saverGradePointsText(const KugouGradeInfo()), '暂无数据');
      expect(
        saverGradePointsText(
          const KugouGradeInfo(pCurrentPoint: 120, pNextGradePoint: 500),
        ),
        '120 / 500 成长值',
      );
      expect(
        saverGradePointsText(const KugouGradeInfo(pCurrentPoint: 120)),
        '120 / -- 成长值',
      );
      expect(
        saverGradePointsText(const KugouGradeInfo(pNextGradePoint: 500)),
        '-- / 500 成长值',
      );

      expect(saverGradeDurationSeconds(null), isNull);
      expect(saverGradeDurationSeconds(const KugouGradeInfo()), isNull);
      expect(
        saverGradeDurationSeconds(const KugouGradeInfo(dSec: 90, duration: 70)),
        90,
      );
      expect(saverGradeDurationSeconds(const KugouGradeInfo(duration: 70)), 70);
      expect(
        saverGradeDurationSeconds(const KugouGradeInfo(dSec: 0, duration: 70)),
        0,
      );
      expect(
        saverFormatListenDuration(
          saverGradeDurationSeconds(const KugouGradeInfo()),
        ),
        '暂无数据',
      );
    });

    test('听歌等级响应解析成功，null/业务失败/异常响应安全返回 null', () {
      expect(saverParseGradeResponse(null), isNull);
      expect(
        saverParseGradeResponse({'status': 0, 'error_code': 1, 'data': null}),
        isNull,
      );

      final parsed = saverParseGradeResponse({
        'status': 1,
        'error_code': 0,
        'data': {
          'd_sec': 90061,
          'p_grade': 7,
          'p_current_point': 320,
          'p_next_grade_point': 1000,
        },
      });
      expect(parsed, isNotNull);
      final grade = parsed!;
      expect(grade.pGrade, 7);
      expect(grade.pCurrentPoint, 320);
      expect(grade.pNextGradePoint, 1000);
      expect(saverGradeLevelText(grade), 'LV.7');
      expect(
        saverFormatListenDuration(saverGradeDurationSeconds(grade)),
        '1天1小时1分',
      );

      // 响应为空对象时保留「暂无数据」，不把缺失字段显示成 LV.0 / 0分钟。
      final empty = saverParseGradeResponse({
        'status': 1,
        'data': <String, dynamic>{},
      });
      expect(empty, isNotNull);
      final emptyGrade = empty!;
      expect(emptyGrade.pGrade, isNull);
      expect(emptyGrade.dSec, isNull);
      expect(saverGradeLevelText(emptyGrade), '暂无数据');
      expect(
        saverFormatListenDuration(saverGradeDurationSeconds(emptyGrade)),
        '暂无数据',
      );

      // 只返回部分字段时，其余缺失字段仍保持 null。
      final partial = saverParseGradeResponse({
        'status': 1,
        'data': {'p_grade': 3},
      });
      expect(partial, isNotNull);
      final partialGrade = partial!;
      expect(partialGrade.pGrade, 3);
      expect(partialGrade.pCurrentPoint, isNull);
      expect(partialGrade.pNextGradePoint, isNull);
      expect(saverGradePointsText(partialGrade), '暂无数据');

      // fromJson 对非 Map 的 data 会抛 TypeError，这里必须被吞掉而不是崩 UI。
      expect(saverParseGradeResponse({'status': 1, 'data': []}), isNull);
      expect(saverParseGradeResponse({'status': 1, 'data': 'bad'}), isNull);
    });

    test('相对到期文案覆盖已过期/分钟/小时/天/月/年，并复用旧版默认路径', () {
      final now = DateTime(2026, 6, 1, 10);
      expect(saverFormatVipExpireText(null, now: now), isNull);
      expect(saverFormatVipExpireText('', now: now), isNull);
      expect(saverFormatVipExpireText('not-a-date', now: now), isNull);
      expect(
        saverFormatVipExpireText('2026-06-01 09:59:59', now: now),
        '已过期',
      );
      expect(
        saverFormatVipExpireText('2026-06-01 10:00:00', now: now),
        '即将到期',
      );
      expect(
        saverFormatVipExpireText('2026-06-01 10:20:00', now: now),
        '20分钟后到期',
      );
      expect(
        saverFormatVipExpireText('2026-06-01 12:30:00', now: now),
        '2小时后到期',
      );
      expect(
        saverFormatVipExpireText('2026-06-05 10:00:00', now: now),
        '4天后到期',
      );
      expect(
        saverFormatVipExpireText('2026-08-15 10:00:00', now: now),
        '2个月后到期',
      );
      expect(
        saverFormatVipExpireText('2029-06-01 10:00:00', now: now),
        '3年后到期',
      );

      // 缺省 now 走旧版 formatVipExpireText（系统当前时间）；用远未来日期避免时钟抖动。
      expect(saverFormatVipExpireText('2099-01-01 00:00:00'), endsWith('年后到期'));
    });

    test('会员等级与两条业务线摘要：缺失/未开通可读', () {
      expect(saverMembershipLevelText(null), '暂无数据');
      expect(saverMembershipLevelText(const KugouUserVipDetail()), '暂无数据');
      expect(
        saverMembershipLevelText(const KugouUserVipDetail(vipLevel: 0)),
        '暂无数据',
        reason: 'v0.4.0 从 membership_summary.level 解析，缺失时不能展示成 SVIP 0',
      );
      expect(
        saverMembershipLevelText(
          KugouUserVipDetail.fromJson({'status': 1, 'data': <String, dynamic>{}}),
        ),
        '暂无数据',
      );
      expect(
        saverMembershipLevelText(const KugouUserVipDetail(vipLevel: 8)),
        'SVIP 8',
      );
      expect(
        saverMembershipLevelText(
          const KugouUserVipDetail(vipLevel: 5, memberType: 'vip'),
        ),
        'VIP 5',
        reason: '上游 Lite 普通会员也可携带正 level，不能一律标成 SVIP',
      );
      expect(
        saverMembershipLevelText(
          const KugouUserVipDetail(vipLevel: 5, memberType: 'suvip'),
        ),
        'SVIP 5',
      );
      expect(
        saverMembershipLevelText(
          const KugouUserVipDetail(vipLevel: 5, memberType: 'none'),
        ),
        '暂无数据',
      );
      // kugou-api-core v0.4.0：只认 membership_summary.level（会员且正整数），
      // 不回退 vip_level / vip_type（vip_type=6 是类型码而非等级）。
      expect(
        KugouUserVipDetail.fromJson({
          'status': 1,
          'data': {
            'vip_type': 6,
            'vip_level': 9,
            'membership_summary': {'is_member': true, 'level': 6, 'member_type': 'suvip'},
          },
        }).vipLevel,
        6,
      );
      expect(
        KugouUserVipDetail.fromJson({
          'status': 1,
          'data': {'vip_type': 6, 'membership_summary': {'is_member': false, 'level': 6}},
        }).vipLevel,
        isNull,
      );
      expect(
        KugouUserVipDetail.fromJson({
          'status': 1,
          'data': {'membership_summary': {'is_member': true, 'level': 0}},
        }).vipLevel,
        isNull,
      );

      final noVip = saverMembershipRows(
        const KugouUserVipDetail(isVip: false),
      );
      expect(noVip, hasLength(2));
      expect(noVip.map((row) => row.productType), ['tvip', 'svip']);
      expect(noVip.map((row) => row.title), ['畅听会员', '概念会员']);
      expect(noVip.every((row) => !row.active), isTrue);
      expect(noVip.map((row) => row.status), ['未开通', '未开通']);
      expect(noVip.every((row) => row.expireTime == null), isTrue);
      expect(noVip.every((row) => row.expireAtText == null), isTrue);

      final missing = saverMembershipRows(null);
      expect(missing.map((row) => row.status), ['暂无数据', '暂无数据']);
      expect(missing.every((row) => !row.active), isTrue);
    });

    test('v0.4.0 Standard：状态/到期取 membership_summary，不再用概念 busi_vip', () {
      final vip = KugouUserVipDetail.fromJson({
        'status': 1,
        'data': {
          'vip_type': 6,
          'user_type': 24,
          'svip_level': 3,
          'svip_score': 3456,
          'vip_end_time': '2026-01-01 00:00:00',
          // 官方顶层到期时间；busi_vip 是概念版遗留记录（未生效）。
          'su_vip_end_time': '2099-09-22 00:00:00',
          'busi_vip': [
            {
              'product_type': 'svip',
              'is_vip': 0,
              'vip_end_time': '2099-09-22 00:00:00',
            },
          ],
          'membership_summary': {
            'identity': 'standard',
            'is_member': true,
            'member_type': 'suvip',
            'level': 3,
            'growth_score': 3456,
            'level_source': 'svip_level',
          },
        },
      });
      expect(vip.vipLevel, 3);
      expect(vip.growthScore, 3456);
      expect(vip.membershipIdentity, 'standard');
      expect(vip.memberType, 'suvip');
      expect(vip.isMember, isTrue);
      expect(vip.isVip, isTrue);
      expect(vip.expireTime, '2099-09-22 00:00:00');

      final rows = saverMembershipRows(
        vip,
        identity: KugouIdentity.standard,
        now: DateTime(2026, 12, 26),
      );
      expect(rows, hasLength(1));
      final row = rows.single;
      expect(row.productType, 'standard');
      expect(row.title, '超级会员');
      expect(row.active, isTrue);
      expect(row.expireTime, '2099-09-22 00:00:00');
      expect(row.status, contains('年后到期'));
      expect(row.expireAtText, '2099-09-22 00:00');

      // 反向：Standard 非会员即使概念 busi_vip 生效，也不能被当作主站会员。
      final nonMember = KugouUserVipDetail.fromJson({
        'status': 1,
        'data': {
          'is_vip': 0,
          'busi_vip': [
            {
              'product_type': 'svip',
              'is_vip': 1,
              'vip_end_time': '2099-09-22 00:00:00',
            },
          ],
          'membership_summary': {
            'identity': 'standard',
            'is_member': false,
            'member_type': 'none',
            'level': null,
          },
        },
      });
      expect(nonMember.isVip, isFalse);
      expect(nonMember.vipLevel, isNull);
      final nonRows = saverMembershipRows(
        nonMember,
        identity: KugouIdentity.standard,
      );
      expect(nonRows, hasLength(1));
      expect(nonRows.single.productType, 'standard');
      expect(nonRows.single.title, '会员状态');
      expect(nonRows.single.active, isFalse);
      expect(nonRows.single.status, '未开通');

      // 摘要缺失时是未知，不能伪装成确认未开通。
      final unknownRows = saverMembershipRows(
        const KugouUserVipDetail(isVip: true),
        identity: KugouIdentity.standard,
      );
      expect(unknownRows.single.active, isFalse);
      expect(unknownRows.single.status, '暂无数据');
    });

    test('同一业务线多条生效记录取最晚到期，忽略未开通与签到短期记录', () {
      final now = DateTime(2026, 6, 1, 10);
      final vip = KugouUserVipDetail(
        vipLevel: 6,
        isVip: true,
        busiVipList: [
          // 签到领取的 4 天短期会员排在最前，不能当成最终权益。
          _busi(productType: 'tvip', endTime: '2026-06-05 10:00:00'),
          _busi(productType: 'tvip', endTime: '2029-06-01 10:00:00'),
          // 未开通记录即便到期时间更晚也忽略。
          _busi(
            productType: 'tvip',
            isVip: 0,
            endTime: '2030-01-01 00:00:00',
          ),
          _busi(productType: 'svip', endTime: '2028-01-05 08:30:00'),
        ],
      );
      final rows = saverMembershipRows(vip, now: now);
      final tvip = rows[0];
      final svip = rows[1];
      expect(tvip.productType, 'tvip');
      expect(tvip.title, '畅听会员');
      expect(tvip.active, isTrue);
      expect(tvip.expireTime, '2029-06-01 10:00:00');
      expect(tvip.status, '3年后到期');
      expect(tvip.expireAtText, '2029-06-01 10:00');

      expect(svip.productType, 'svip');
      expect(svip.title, '概念会员');
      expect(svip.active, isTrue);
      expect(svip.expireTime, '2028-01-05 08:30:00');
      expect(svip.status, '1年后到期');
      expect(svip.expireAtText, '2028-01-05 08:30');
    });

    test('生效记录缺到期时间、无法解析或已过期时仍有可读状态', () {
      final now = DateTime(2026, 6, 1, 10);
      final noEnd = saverMembershipRows(
        KugouUserVipDetail(
          busiVipList: [
            _busi(productType: 'tvip'),
            _busi(productType: 'svip', endTime: '2026-05-31 10:00:00'),
          ],
        ),
        now: now,
      );
      expect(noEnd[0].active, isTrue);
      expect(noEnd[0].status, '已开通');
      expect(noEnd[0].expireTime, isNull);
      expect(noEnd[0].expireAtText, isNull);
      expect(noEnd[1].active, isTrue);
      expect(noEnd[1].status, '已过期');
      expect(noEnd[1].expireAtText, '2026-05-31 10:00');

      final invalid = saverMembershipRows(
        KugouUserVipDetail(
          busiVipList: [
            _busi(productType: 'tvip', endTime: '不是日期'),
            _busi(productType: 'svip', endTime: '   '),
          ],
        ),
        now: now,
      );
      expect(invalid[0].active, isTrue);
      expect(invalid[0].status, '已开通');
      expect(invalid[0].expireTime, '不是日期');
      expect(invalid[0].expireAtText, isNull);
      expect(invalid[1].active, isTrue);
      expect(invalid[1].status, '已开通');
      expect(invalid[1].expireTime, isNull);
    });
  });

  group('SaverAccountStatsController', () {
    test('登录后自动并行加载两路数据，完成后发布并清除 loading', () async {
      final gradeCompleter = Completer<KugouGradeInfo?>();
      final vipCompleter = Completer<KugouUserVipDetail?>();
      var gradeCalls = 0;
      var vipCalls = 0;
      final controller = SaverAccountStatsController(
        loadGrade: () {
          gradeCalls++;
          return gradeCompleter.future;
        },
        loadVip: () {
          vipCalls++;
          return vipCompleter.future;
        },
      );
      addTearDown(controller.dispose);

      expect(controller.bound, isFalse);
      expect(controller.loading, isFalse);
      expect(controller.loaded, isFalse);
      expect(controller.error, isNull);
      expect(controller.grade, isNull);
      expect(controller.vip, isNull);
      expect(controller.hasData, isFalse);
      expect(controller.identity, KugouIdentity.lite);

      var notifications = 0;
      controller.addListener(() => notifications++);
      controller.syncFromAuth(
        loggedIn: true,
        userid: '100',
        identity: KugouIdentity.standard,
      );

      expect(controller.userid, '100');
      expect(controller.identity, KugouIdentity.standard);
      expect(controller.bound, isTrue);
      expect(controller.loading, isTrue);
      expect(controller.loaded, isFalse);
      expect(controller.error, isNull);
      expect(controller.hasData, isFalse);
      expect(gradeCalls, 1);
      expect(vipCalls, 1, reason: '两路接口应同时发起，而不是串行等待');
      expect(notifications, 1);

      final vipDetail = _vip(
        vipLevel: 6,
        busiVipList: [
          _busi(productType: 'tvip', endTime: '2029-06-01 10:00:00'),
        ],
      );
      gradeCompleter.complete(_grade());
      await pumpEventQueue();
      expect(controller.loading, isTrue);
      expect(controller.loaded, isFalse, reason: '一路先返回时仍保持加载中');
      expect(controller.grade, isNull, reason: '两路都结束后才发布，避免半成品闪烁');

      vipCompleter.complete(vipDetail);
      await pumpEventQueue();
      expect(controller.loading, isFalse);
      expect(controller.loaded, isTrue);
      expect(controller.error, isNull);
      expect(controller.grade?.pGrade, 7);
      expect(controller.grade?.pCurrentPoint, 320);
      expect(controller.grade?.pNextGradePoint, 1000);
      expect(controller.grade?.dSec, 90061);
      expect(controller.vip, same(vipDetail));
      expect(controller.vip?.vipLevel, 6);
      expect(controller.gradeFailed, isFalse);
      expect(controller.vipFailed, isFalse);
      expect(controller.hasData, isTrue);
      expect(notifications, 2);
    });

    test('未登录或空 userid 不发请求不通知，视为未绑定', () async {
      var calls = 0;
      final controller = SaverAccountStatsController(
        loadGrade: () async {
          calls++;
          return _grade();
        },
        loadVip: () async {
          calls++;
          return _vip();
        },
      );
      addTearDown(controller.dispose);
      var notifications = 0;
      controller.addListener(() => notifications++);

      controller.syncFromAuth(loggedIn: false);
      controller.syncFromAuth(loggedIn: true, userid: '   ');
      await controller.refresh();
      await pumpEventQueue();

      expect(calls, 0);
      expect(notifications, 0);
      expect(controller.bound, isFalse);
      expect(controller.loading, isFalse);
      expect(controller.loaded, isFalse);
      expect(controller.error, isNull);
    });

    test('同账号重复同步不重复请求；切换账号立即清空旧数据并加载新账号', () async {
      final gradeA = Completer<KugouGradeInfo?>();
      final vipA = Completer<KugouUserVipDetail?>();
      final gradeB = Completer<KugouGradeInfo?>();
      final vipB = Completer<KugouUserVipDetail?>();
      var gradeCalls = 0;
      var vipCalls = 0;
      final controller = SaverAccountStatsController(
        loadGrade: () => (++gradeCalls == 1) ? gradeA.future : gradeB.future,
        loadVip: () => (++vipCalls == 1) ? vipA.future : vipB.future,
      );
      addTearDown(controller.dispose);

      controller.syncFromAuth(
        loggedIn: true,
        userid: 'A',
        identity: KugouIdentity.lite,
      );
      controller.syncFromAuth(
        loggedIn: true,
        userid: 'A',
        identity: KugouIdentity.lite,
      );
      expect(gradeCalls, 1, reason: '同一绑定重复通知不重复请求');
      expect(vipCalls, 1);
      expect(controller.loading, isTrue);

      gradeA.complete(_grade(level: 2, seconds: 120));
      vipA.complete(_vip(vipLevel: 2));
      await pumpEventQueue();
      expect(controller.grade?.pGrade, 2);
      expect(controller.vip?.vipLevel, 2);
      expect(controller.loaded, isTrue);
      expect(controller.loading, isFalse);

      controller.syncFromAuth(
        loggedIn: true,
        userid: 'B',
        identity: KugouIdentity.lite,
      );
      expect(gradeCalls, 2);
      expect(vipCalls, 2);
      expect(controller.userid, 'B');
      expect(controller.grade, isNull, reason: '切换账号立即清空旧等级');
      expect(controller.vip, isNull, reason: '切换账号立即清空旧会员');
      expect(controller.loading, isTrue);
      expect(controller.loaded, isFalse);
      expect(controller.error, isNull);
      expect(controller.hasData, isFalse);

      gradeB.complete(_grade(level: 9, seconds: 90061));
      vipB.complete(_vip(vipLevel: 9));
      await pumpEventQueue();
      expect(controller.loading, isFalse);
      expect(controller.loaded, isTrue);
      expect(controller.grade?.pGrade, 9);
      expect(controller.vip?.vipLevel, 9);
      expect(controller.error, isNull);
    });

    test('旧账号迟到响应（成功或失败）不会覆盖新账号状态', () async {
      final gradeA = Completer<KugouGradeInfo?>();
      final vipA = Completer<KugouUserVipDetail?>();
      final gradeB = Completer<KugouGradeInfo?>();
      final vipB = Completer<KugouUserVipDetail?>();
      var gradeCalls = 0;
      var vipCalls = 0;
      final controller = SaverAccountStatsController(
        loadGrade: () => (++gradeCalls == 1) ? gradeA.future : gradeB.future,
        loadVip: () => (++vipCalls == 1) ? vipA.future : vipB.future,
      );
      addTearDown(controller.dispose);

      controller.syncFromAuth(loggedIn: true, userid: 'A');
      controller.syncFromAuth(loggedIn: true, userid: 'B');
      expect(gradeCalls, 2);
      expect(vipCalls, 2);

      gradeB.complete(_grade(level: 5, seconds: 3660));
      vipB.complete(_vip(vipLevel: 5));
      await pumpEventQueue();
      expect(controller.userid, 'B');
      expect(controller.loading, isFalse);
      expect(controller.loaded, isTrue);
      expect(controller.grade?.pGrade, 5);
      expect(controller.vip?.vipLevel, 5);

      // 旧账号 A 的两路此刻才返回：等级成功但会员抛错，必须整代丢弃。
      gradeA.complete(_grade(level: 1, seconds: 60));
      vipA.completeError(StateError('account A vip failed'));
      await pumpEventQueue();

      expect(controller.userid, 'B');
      expect(controller.grade?.pGrade, 5);
      expect(controller.vip?.vipLevel, 5);
      expect(controller.error, isNull);
      expect(controller.gradeFailed, isFalse);
      expect(controller.vipFailed, isFalse);
      expect(controller.loading, isFalse);
      expect(controller.loaded, isTrue);
    });

    test('同一 userid 切换概念版/标准版身份视为新绑定并刷新，旧身份响应被丢弃', () async {
      final liteGrade = Completer<KugouGradeInfo?>();
      final liteVip = Completer<KugouUserVipDetail?>();
      final stdGrade = Completer<KugouGradeInfo?>();
      final stdVip = Completer<KugouUserVipDetail?>();
      var gradeCalls = 0;
      var vipCalls = 0;
      final controller = SaverAccountStatsController(
        loadGrade: () =>
            (++gradeCalls == 1) ? liteGrade.future : stdGrade.future,
        loadVip: () => (++vipCalls == 1) ? liteVip.future : stdVip.future,
      );
      addTearDown(controller.dispose);

      controller.syncFromAuth(
        loggedIn: true,
        userid: 'same',
        identity: KugouIdentity.lite,
      );
      expect(gradeCalls, 1);
      expect(vipCalls, 1);

      controller.syncFromAuth(
        loggedIn: true,
        userid: 'same',
        identity: KugouIdentity.standard,
      );
      expect(gradeCalls, 2, reason: 'userid 相同但身份不同，必须重新绑定并刷新');
      expect(vipCalls, 2);
      expect(controller.userid, 'same');
      expect(controller.identity, KugouIdentity.standard);
      expect(controller.grade, isNull);
      expect(controller.vip, isNull);
      expect(controller.loading, isTrue);

      stdGrade.complete(_grade(level: 8, seconds: 86400));
      stdVip.complete(_vip(vipLevel: 8));
      await pumpEventQueue();
      expect(controller.grade?.pGrade, 8);
      expect(controller.vip?.vipLevel, 8);

      liteGrade.complete(_grade(level: 1, seconds: 60));
      liteVip.complete(_vip(vipLevel: 1));
      await pumpEventQueue();
      expect(controller.identity, KugouIdentity.standard);
      expect(controller.grade?.pGrade, 8);
      expect(controller.vip?.vipLevel, 8);
      expect(controller.error, isNull);
      expect(controller.loading, isFalse);
    });

    test('退出登录清空数据与错误，并丢弃退出前的在途响应', () async {
      final firstGrade = Completer<KugouGradeInfo?>();
      final firstVip = Completer<KugouUserVipDetail?>();
      final secondGrade = Completer<KugouGradeInfo?>();
      final secondVip = Completer<KugouUserVipDetail?>();
      var gradeCalls = 0;
      var vipCalls = 0;
      final controller = SaverAccountStatsController(
        loadGrade: () =>
            (++gradeCalls == 1) ? firstGrade.future : secondGrade.future,
        loadVip: () =>
            (++vipCalls == 1) ? firstVip.future : secondVip.future,
      );
      addTearDown(controller.dispose);

      controller.syncFromAuth(loggedIn: true, userid: 'A');
      firstGrade.complete(_grade(level: 3));
      firstVip.complete(_vip(vipLevel: 3));
      await pumpEventQueue();
      expect(controller.hasData, isTrue);

      // 发起一次刷新后立刻退出，模拟退出时仍有在途请求。
      final pendingRefresh = controller.refresh();
      expect(controller.loading, isTrue);
      controller.syncFromAuth(loggedIn: false, userid: 'A');
      expect(controller.bound, isFalse);
      expect(controller.userid, isNull);
      expect(controller.grade, isNull);
      expect(controller.vip, isNull);
      expect(controller.loading, isFalse);
      expect(controller.loaded, isFalse);
      expect(controller.error, isNull);
      expect(controller.gradeFailed, isFalse);
      expect(controller.vipFailed, isFalse);
      expect(controller.hasData, isFalse);

      secondGrade.complete(_grade(level: 4));
      secondVip.complete(_vip(vipLevel: 4));
      await pendingRefresh;
      await pumpEventQueue();

      expect(controller.bound, isFalse);
      expect(controller.userid, isNull);
      expect(controller.grade, isNull);
      expect(controller.vip, isNull);
      expect(controller.loading, isFalse);
      expect(controller.loaded, isFalse);
      expect(controller.error, isNull);
    });

    test('等级成功、会员失败时保留等级并给可重试提示；重试成功后补齐会员', () async {
      var vipFails = true;
      final grade = _grade(level: 4, current: 100, next: 400, seconds: 3660);
      final controller = SaverAccountStatsController(
        loadGrade: () async => grade,
        loadVip: () async {
          if (vipFails) return null;
          return _vip(vipLevel: 6);
        },
      );
      addTearDown(controller.dispose);

      controller.syncFromAuth(loggedIn: true, userid: '100');
      await pumpEventQueue();

      expect(controller.loading, isFalse);
      expect(controller.loaded, isTrue);
      expect(controller.grade, same(grade));
      expect(controller.vip, isNull);
      expect(controller.gradeFailed, isFalse);
      expect(controller.vipFailed, isTrue);
      expect(
        controller.error,
        SaverAccountStatsController.vipSyncFailedMessage,
      );
      expect(controller.hasData, isTrue);

      vipFails = false;
      await controller.refresh();
      expect(controller.loading, isFalse);
      expect(controller.loaded, isTrue);
      expect(controller.grade?.pGrade, 4);
      expect(controller.vip?.vipLevel, 6);
      expect(controller.error, isNull);
      expect(controller.gradeFailed, isFalse);
      expect(controller.vipFailed, isFalse);
    });

    test('会员成功、等级加载抛错时保留会员并提示等级暂未同步', () async {
      final vip = _vip(vipLevel: 6);
      final controller = SaverAccountStatsController(
        loadGrade: () async => throw StateError('grade down'),
        loadVip: () async => vip,
      );
      addTearDown(controller.dispose);

      controller.syncFromAuth(loggedIn: true, userid: '100');
      await pumpEventQueue();

      expect(controller.loading, isFalse);
      expect(controller.loaded, isTrue);
      expect(controller.grade, isNull);
      expect(controller.vip, same(vip));
      expect(controller.gradeFailed, isTrue);
      expect(controller.vipFailed, isFalse);
      expect(
        controller.error,
        SaverAccountStatsController.gradeSyncFailedMessage,
      );
    });

    test('两路都失败时设置统一可重试错误并结束 loading', () async {
      final controller = SaverAccountStatsController(
        loadGrade: () async => throw StateError('grade down'),
        loadVip: () async => null,
      );
      addTearDown(controller.dispose);

      controller.syncFromAuth(loggedIn: true, userid: '100');
      await pumpEventQueue();

      expect(controller.loading, isFalse);
      expect(controller.loaded, isTrue);
      expect(controller.grade, isNull);
      expect(controller.vip, isNull);
      expect(controller.hasData, isFalse);
      expect(controller.gradeFailed, isTrue);
      expect(controller.vipFailed, isTrue);
      expect(controller.error, SaverAccountStatsController.syncFailedMessage);
    });

    test('手动刷新期间保留旧数据，完成后用新结果替换', () async {
      final nextGrade = Completer<KugouGradeInfo?>();
      final nextVip = Completer<KugouUserVipDetail?>();
      var refreshStarted = false;
      final controller = SaverAccountStatsController(
        loadGrade: () => refreshStarted
            ? nextGrade.future
            : Future<KugouGradeInfo?>.value(_grade(level: 1, seconds: 60)),
        loadVip: () => refreshStarted
            ? nextVip.future
            : Future<KugouUserVipDetail?>.value(_vip(vipLevel: 1)),
      );
      addTearDown(controller.dispose);

      controller.syncFromAuth(loggedIn: true, userid: '100');
      await pumpEventQueue();
      expect(controller.grade?.pGrade, 1);
      expect(controller.vip?.vipLevel, 1);

      refreshStarted = true;
      final pending = controller.refresh();
      expect(controller.loading, isTrue);
      expect(controller.loaded, isTrue, reason: '刷新不算首次加载，已加载状态保持');
      expect(controller.grade?.pGrade, 1, reason: '刷新期间旧等级继续展示');
      expect(controller.vip?.vipLevel, 1, reason: '刷新期间旧会员继续展示');
      expect(controller.error, isNull);

      nextGrade.complete(_grade(level: 2, seconds: 120));
      await pumpEventQueue();
      expect(controller.loading, isTrue);
      nextVip.complete(_vip(vipLevel: 2));
      await pending;

      expect(controller.loading, isFalse);
      expect(controller.loaded, isTrue);
      expect(controller.grade?.pGrade, 2);
      expect(controller.grade?.dSec, 120);
      expect(controller.vip?.vipLevel, 2);
      expect(controller.error, isNull);
    });

    test('刷新时两路都失败会清空旧数据并保留可重试错误', () async {
      var shouldFail = false;
      final controller = SaverAccountStatsController(
        loadGrade: () async =>
            shouldFail ? null : _grade(level: 3, seconds: 3600),
        loadVip: () async {
          if (shouldFail) throw StateError('vip down');
          return _vip(vipLevel: 3);
        },
      );
      addTearDown(controller.dispose);

      controller.syncFromAuth(loggedIn: true, userid: '100');
      await pumpEventQueue();
      expect(controller.hasData, isTrue);
      expect(controller.error, isNull);

      shouldFail = true;
      await controller.refresh();
      expect(controller.loading, isFalse);
      expect(controller.loaded, isTrue);
      expect(controller.grade, isNull);
      expect(controller.vip, isNull);
      expect(controller.hasData, isFalse);
      expect(controller.gradeFailed, isTrue);
      expect(controller.vipFailed, isTrue);
      expect(controller.error, SaverAccountStatsController.syncFailedMessage);
    });

    test('dispose 后迟到响应不再写状态或通知，refresh 也不再请求', () async {
      final gradeCompleter = Completer<KugouGradeInfo?>();
      final vipCompleter = Completer<KugouUserVipDetail?>();
      var calls = 0;
      final controller = SaverAccountStatsController(
        loadGrade: () {
          calls++;
          return gradeCompleter.future;
        },
        loadVip: () {
          calls++;
          return vipCompleter.future;
        },
      );
      var notifications = 0;
      controller.addListener(() => notifications++);
      controller.syncFromAuth(loggedIn: true, userid: '100');
      expect(notifications, 1);
      expect(calls, 2);

      controller.dispose();
      gradeCompleter.complete(_grade());
      vipCompleter.complete(_vip());
      await pumpEventQueue();
      await controller.refresh();

      expect(calls, 2, reason: 'dispose 后 refresh 不再发请求');
      expect(notifications, 1);
      expect(controller.grade, isNull);
      expect(controller.vip, isNull);
      expect(controller.loaded, isFalse);
      expect(controller.loading, isTrue, reason: '迟到响应被丢弃，不再改动 loading');
    });
  });

  group('SaverAccountStatsView', () {
    testWidgets('加载中展示小型进度条与同步文案', (tester) async {
      final gradeCompleter = Completer<KugouGradeInfo?>();
      final vipCompleter = Completer<KugouUserVipDetail?>();
      final controller = await _pumpView(
        tester,
        loadGrade: () => gradeCompleter.future,
        loadVip: () => vipCompleter.future,
      );
      controller.syncFromAuth(loggedIn: true, userid: '100');
      await tester.pump();

      expect(find.text('账号数据'), findsOneWidget);
      expect(
        find.byKey(const Key('saver-account-stats-loading')),
        findsOneWidget,
      );
      expect(find.text('正在同步账号数据…'), findsOneWidget);
      expect(find.byKey(const Key('saver-account-grade')), findsNothing);
      expect(find.byKey(const Key('saver-account-duration')), findsNothing);
      expect(find.byKey(const Key('saver-account-vip')), findsNothing);
      expect(find.text('重试'), findsNothing);

      // 收尾：完成挂起请求并等不确定进度条消失，避免测试结束时仍有动画。
      gradeCompleter.complete(_grade());
      vipCompleter.complete(_vip());
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('saver-account-stats-loading')),
        findsNothing,
      );
      expect(find.text('正在同步账号数据…'), findsNothing);
    });

    testWidgets('成功后展示等级进度、累计时长、会员等级与两种会员状态', (tester) async {
      final controller = await _pumpView(
        tester,
        loadGrade: () async => const KugouGradeInfo(
          pGrade: 7,
          pCurrentPoint: 320,
          pNextGradePoint: 1000,
          dSec: 90061,
        ),
        loadVip: () async => KugouUserVipDetail(
          vipLevel: 6,
          isVip: true,
          busiVipList: [
            _busi(productType: 'tvip', endTime: '2099-09-22 00:00:00'),
            _busi(
              productType: 'svip',
              isVip: 0,
              endTime: '2099-09-22 00:00:00',
            ),
          ],
        ),
      );
      controller.syncFromAuth(
        loggedIn: true,
        userid: '100',
        identity: KugouIdentity.lite,
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('saver-account-grade')), findsOneWidget);
      expect(find.byKey(const Key('saver-account-duration')), findsOneWidget);
      expect(find.byKey(const Key('saver-account-vip')), findsOneWidget);
      expect(find.text('听歌等级'), findsOneWidget);
      expect(find.text('LV.7'), findsOneWidget);
      expect(find.text('320 / 1000 成长值'), findsOneWidget);
      final progress = tester.widget<LinearProgressIndicator>(
        find.byKey(const Key('saver-account-grade-progress')),
      );
      expect(progress.value, closeTo(0.32, 0.0001));

      expect(find.text('累计听歌时长'), findsOneWidget);
      expect(find.text('1天1小时1分'), findsOneWidget);

      expect(find.text('会员等级'), findsOneWidget);
      expect(find.text('SVIP 6'), findsOneWidget);
      expect(find.text('畅听会员'), findsOneWidget);
      expect(find.text('概念会员'), findsOneWidget);
      // 2099 年必然远于当前时间；具体年数随执行时间变化，只断言关键后缀。
      expect(find.textContaining('年后到期'), findsOneWidget);
      expect(find.text('未开通'), findsOneWidget);
      expect(find.text('重试'), findsNothing);
      expect(find.text('正在同步账号数据…'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('标准版账号展示摘要会员状态，不再出现概念业务线未开通', (tester) async {
      final controller = await _pumpView(
        tester,
        loadGrade: () async => const KugouGradeInfo(
          pGrade: 7,
          pCurrentPoint: 320,
          pNextGradePoint: 1000,
          dSec: 90061,
        ),
        loadVip: () async => KugouUserVipDetail.fromJson({
          'status': 1,
          'data': {
            'vip_type': 6,
            'user_type': 24,
            'svip_level': 3,
            'su_vip_end_time': '2099-09-22 00:00:00',
            'membership_summary': {
              'identity': 'standard',
              'is_member': true,
              'member_type': 'suvip',
              'level': 3,
              'growth_score': 3456,
              'level_source': 'svip_level',
            },
          },
        }),
      );
      controller.syncFromAuth(
        loggedIn: true,
        userid: '200',
        identity: KugouIdentity.standard,
      );
      await tester.pumpAndSettle();

      expect(find.text('SVIP 3'), findsOneWidget);
      expect(find.text('超级会员'), findsOneWidget);
      expect(find.textContaining('年后到期'), findsOneWidget);
      expect(find.byKey(const Key('saver-account-vip-standard')), findsOneWidget);
      expect(find.text('概念会员'), findsNothing);
      expect(find.text('畅听会员'), findsNothing);
      expect(find.text('未开通'), findsNothing);
      expect(find.byKey(const Key('saver-account-stats-error')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('两路失败展示简短错误与重试按钮，点击重试后展示成功数据', (tester) async {
      var fail = true;
      final controller = await _pumpView(
        tester,
        loadGrade: () async {
          if (fail) return null;
          return const KugouGradeInfo(
            pGrade: 3,
            pCurrentPoint: 10,
            pNextGradePoint: 100,
            dSec: 3660,
          );
        },
        loadVip: () async {
          if (fail) throw StateError('vip down');
          return KugouUserVipDetail(
            vipLevel: 4,
            isVip: true,
            busiVipList: [
              _busi(productType: 'tvip', endTime: '2099-09-22 00:00:00'),
            ],
          );
        },
      );
      controller.syncFromAuth(loggedIn: true, userid: '100');
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('saver-account-stats-error')), findsOneWidget);
      expect(find.text(SaverAccountStatsController.syncFailedMessage), findsOneWidget);
      expect(find.byKey(const Key('saver-account-stats-retry')), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      expect(find.byKey(const Key('saver-account-grade')), findsNothing);
      expect(find.byKey(const Key('saver-account-duration')), findsNothing);
      expect(find.byKey(const Key('saver-account-vip')), findsNothing);
      expect(tester.takeException(), isNull);

      fail = false;
      await tester.tap(find.byKey(const Key('saver-account-stats-retry')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('saver-account-stats-error')), findsNothing);
      expect(find.text('重试'), findsNothing);
      expect(find.text('LV.3'), findsOneWidget);
      expect(find.text('10 / 100 成长值'), findsOneWidget);
      expect(find.text('1小时1分'), findsOneWidget);
      expect(find.byKey(const Key('saver-account-vip')), findsOneWidget);
      expect(find.text('SVIP 4'), findsOneWidget);
      expect(find.text('畅听会员'), findsOneWidget);
      expect(find.text('未开通'), findsOneWidget);
    });

    testWidgets('部分失败保留成功项并展示可重试提示，重试后补齐会员', (tester) async {
      var vipFails = true;
      final controller = await _pumpView(
        tester,
        loadGrade: () async => const KugouGradeInfo(
          pGrade: 5,
          pCurrentPoint: 500,
          pNextGradePoint: 500,
          dSec: 86400 + 2 * 3600 + 3 * 60,
        ),
        loadVip: () async {
          if (vipFails) return null;
          return KugouUserVipDetail(
            vipLevel: 6,
            isVip: true,
            busiVipList: [
              _busi(productType: 'tvip', endTime: '2099-09-22 00:00:00'),
            ],
          );
        },
      );
      controller.syncFromAuth(loggedIn: true, userid: '100');
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('saver-account-grade')), findsOneWidget);
      expect(find.byKey(const Key('saver-account-duration')), findsOneWidget);
      expect(find.byKey(const Key('saver-account-vip')), findsNothing);
      expect(find.text('LV.5'), findsOneWidget);
      expect(find.text('500 / 500 成长值'), findsOneWidget);
      expect(find.text('1天2小时3分'), findsOneWidget);
      expect(find.byKey(const Key('saver-account-stats-error')), findsOneWidget);
      expect(
        find.text(SaverAccountStatsController.vipSyncFailedMessage),
        findsOneWidget,
      );
      expect(find.byKey(const Key('saver-account-stats-retry')), findsOneWidget);

      vipFails = false;
      await tester.tap(find.byKey(const Key('saver-account-stats-retry')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('saver-account-stats-error')), findsNothing);
      expect(find.byKey(const Key('saver-account-vip')), findsOneWidget);
      expect(find.text('SVIP 6'), findsOneWidget);
      expect(find.text('畅听会员'), findsOneWidget);
      expect(find.text('概念会员'), findsOneWidget);
      expect(find.text('未开通'), findsOneWidget);
      expect(find.text('LV.5'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('接口字段为空时展示可读的暂无数据且不崩溃', (tester) async {
      final controller = await _pumpView(
        tester,
        loadGrade: () async => const KugouGradeInfo(),
        loadVip: () async => const KugouUserVipDetail(),
      );
      controller.syncFromAuth(loggedIn: true, userid: '100');
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('saver-account-grade')), findsOneWidget);
      expect(find.byKey(const Key('saver-account-duration')), findsOneWidget);
      expect(find.byKey(const Key('saver-account-vip')), findsOneWidget);
      // 等级、成长值、时长、会员等级各一处「暂无数据」；两条会员行显示未开通。
      expect(find.text('LV.0'), findsNothing);
      expect(find.text('0分钟'), findsNothing);
      expect(find.text('SVIP 0'), findsNothing);
      expect(find.text('暂无数据'), findsNWidgets(4));
      expect(find.text('未开通'), findsNWidgets(2));
      final progress = tester.widget<LinearProgressIndicator>(
        find.byKey(const Key('saver-account-grade-progress')),
      );
      expect(progress.value, 0);
      expect(find.byKey(const Key('saver-account-stats-error')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('未登录不展示账号数据，登录后显示，退出后隐藏并清空', (tester) async {
      final controller = await _pumpView(
        tester,
        loadGrade: () async => _grade(),
        loadVip: () async => _vip(),
      );

      expect(find.text('账号数据'), findsNothing);
      expect(find.byKey(const Key('saver-account-stats-refresh')), findsNothing);
      expect(find.byKey(const Key('saver-account-grade')), findsNothing);

      controller.syncFromAuth(loggedIn: true, userid: '100');
      await tester.pumpAndSettle();
      expect(find.text('账号数据'), findsOneWidget);
      expect(find.byKey(const Key('saver-account-grade')), findsOneWidget);

      controller.syncFromAuth(loggedIn: false);
      await tester.pump();
      expect(find.text('账号数据'), findsNothing);
      expect(find.byKey(const Key('saver-account-grade')), findsNothing);
      expect(find.byKey(const Key('saver-account-vip')), findsNothing);
    });

    testWidgets('窄屏紧凑布局下长文案可换行或省略，不出现溢出', (tester) async {
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final controller = await _pumpView(
        tester,
        loadGrade: () async => const KugouGradeInfo(
          pGrade: 12,
          pCurrentPoint: 1234567,
          pNextGradePoint: 9876543,
          dSec: 123456789,
        ),
        loadVip: () async => KugouUserVipDetail(
          vipLevel: 10,
          isVip: true,
          busiVipList: [
            _busi(productType: 'tvip', endTime: '2099-09-22 23:59:59'),
            _busi(productType: 'svip', endTime: '2099-09-22 23:59:59'),
          ],
        ),
      );
      controller.syncFromAuth(loggedIn: true, userid: '100');
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('saver-account-grade')), findsOneWidget);
      expect(find.byKey(const Key('saver-account-duration')), findsOneWidget);
      expect(find.byKey(const Key('saver-account-vip')), findsOneWidget);
      expect(find.text('LV.12'), findsOneWidget);
      expect(find.text('SVIP 10'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
