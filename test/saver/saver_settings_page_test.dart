import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/data/repositories/settings_repository.dart';
import 'package:md3music/saver/saver_release.dart';
import 'package:md3music/saver/saver_settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _pumpSettings(
  WidgetTester tester, {
  Future<bool> Function(String mode)? applyIcon,
  Future<bool> Function(Uri uri)? openUpdatePage,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: SaverSettingsPage(
        settings: SettingsRepository(),
        applyIcon: applyIcon,
        openUpdatePage: openUpdatePage,
        version: '6.6.10',
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('设置页展示新版本提醒开关并持久化修改', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await _pumpSettings(tester);

    expect(find.text('设置'), findsOneWidget);
    expect(find.text('新版本提醒'), findsOneWidget);
    final reminder = find.byKey(const Key('saver-setting-update-reminder'));
    expect(tester.widget<SwitchListTile>(reminder).value, isTrue);

    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();

    expect(tester.widget<SwitchListTile>(reminder).value, isFalse);
    expect(await SettingsRepository().getUpdateReminderEnabled(), isFalse);
    expect(find.text('已关闭新版本提醒'), findsOneWidget);
  });

  testWidgets('已持久化关闭的新版本提醒在重新进入时保持关闭', (tester) async {
    SharedPreferences.setMockInitialValues({
      'settings_update_reminder_enabled': false,
    });
    await _pumpSettings(tester);

    final reminder = find.byKey(const Key('saver-setting-update-reminder'));
    expect(tester.widget<SwitchListTile>(reminder).value, isFalse);
  });

  testWidgets('Windows 设置页不显示仅 Android 可用的图标切换', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      SharedPreferences.setMockInitialValues({});
      await _pumpSettings(tester);

      expect(find.text('新版本提醒'), findsOneWidget);
      expect(find.text('切换图标'), findsNothing);
      expect(find.text('应用版本'), findsOneWidget);
      expect(find.text('6.6.10'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('Android 设置页可选择图标并持久化新模式', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      SharedPreferences.setMockInitialValues({});
      final applied = <String>[];
      await _pumpSettings(
        tester,
        applyIcon: (mode) async {
          applied.add(mode);
          return true;
        },
      );

      expect(find.textContaining('桌面图标：默认图标'), findsOneWidget);
      await tester.tap(find.byKey(const Key('saver-setting-app-icon')));
      await tester.pumpAndSettle();
      expect(find.text('旧版图标（紫底音符）'), findsOneWidget);

      await tester.tap(find.text('旧版图标（紫底音符）'));
      await tester.pumpAndSettle();

      expect(applied, ['legacy']);
      expect(await SettingsRepository().getAppIconMode(), 'legacy');
      expect(
        find.text('桌面图标：旧版图标（紫底音符）（点击选择）'),
        findsOneWidget,
      );
      expect(find.textContaining('已切换桌面图标：旧版图标'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('原生图标切换失败时不写入偏好并提示原因', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      SharedPreferences.setMockInitialValues({});
      await _pumpSettings(
        tester,
        applyIcon: (_) async => throw PlatformException(
          code: 'ICON_FAILED',
          message: '启动器拒绝切换',
        ),
      );

      await tester.tap(find.byKey(const Key('saver-setting-app-icon')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('红底音符图标'));
      await tester.pumpAndSettle();

      expect(await SettingsRepository().getAppIconMode(), 'modern');
      expect(find.textContaining('切换应用图标失败：启动器拒绝切换'), findsOneWidget);
      expect(find.textContaining('桌面图标：默认图标'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('关于中的检查更新打开保存器自己的发布页', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      SharedPreferences.setMockInitialValues({});
      final opened = <Uri>[];
      await _pumpSettings(
        tester,
        openUpdatePage: (uri) async {
          opened.add(uri);
          return true;
        },
      );

      await tester.tap(find.byKey(const Key('saver-setting-updates')));
      await tester.pumpAndSettle();

      expect(opened, [Uri.parse(saverReleaseLatestUrl)]);
      expect(
        opened.single.toString(),
        contains('/JunRutey/md3Music/releases/latest'),
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
