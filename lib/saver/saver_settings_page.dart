import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/services/app_icon_service.dart';
import '../data/repositories/settings_repository.dart';
import 'saver_output_mode.dart';
import 'saver_release.dart';

/// 音频保存器的设置页。
///
/// 这里只放保存器自身真正会读取的设置，避免把原版 MD3Music 的完整设置树
/// 整体搬进来：小而完整，每个开关都有实际作用。
class SaverSettingsPage extends StatefulWidget {
  const SaverSettingsPage({
    super.key,
    this.settings,
    this.applyIcon,
    this.openUpdatePage,
    this.version,
    this.outputMode,
  });

  /// 测试注入点；生产环境使用默认仓库实现。
  final SettingsRepository? settings;
  final Future<bool> Function(String mode)? applyIcon;
  final Future<bool> Function(Uri uri)? openUpdatePage;
  final String? version;
  final SaverOutputModeController? outputMode;

  @override
  State<SaverSettingsPage> createState() => _SaverSettingsPageState();
}

class _SaverSettingsPageState extends State<SaverSettingsPage> {
  late final SettingsRepository _settings;
  bool _loading = true;
  bool _savingReminder = false;
  bool _applyingIcon = false;
  bool _updateReminderEnabled = true;
  String _appIcon = AppIconService.defaultMode;

  bool get _supportsIconSwitch =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  String get _version =>
      widget.version ??
      (kSaverBuildVersion.isEmpty ? '未知' : kSaverBuildVersion);

  @override
  void initState() {
    super.initState();
    _settings = widget.settings ?? SettingsRepository();
    unawaited(_load());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final outputMode = widget.outputMode;
      if (mounted && outputMode != null && outputMode.supported) {
        unawaited(outputMode.refresh());
      }
    });
  }

  Future<void> _load() async {
    var reminder = true;
    var icon = AppIconService.defaultMode;
    try {
      reminder = await _settings.getUpdateReminderEnabled();
      icon = await _settings.getAppIconMode();
    } catch (error) {
      debugPrint('[SaverSettings] 读取设置失败: $error');
    }
    if (!mounted) return;
    setState(() {
      _updateReminderEnabled = reminder;
      _appIcon = icon;
      _loading = false;
    });
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _setUpdateReminderEnabled(bool value) async {
    if (_savingReminder) return;
    final previous = _updateReminderEnabled;
    setState(() {
      _savingReminder = true;
      _updateReminderEnabled = value;
    });
    try {
      await _settings.setUpdateReminderEnabled(value);
      if (!mounted) return;
      setState(() => _savingReminder = false);
      _showMessage(value ? '已开启新版本提醒' : '已关闭新版本提醒');
    } catch (error) {
      debugPrint('[SaverSettings] 保存新版本提醒开关失败: $error');
      if (!mounted) return;
      setState(() {
        _updateReminderEnabled = previous;
        _savingReminder = false;
      });
      _showMessage('保存设置失败，请重试');
    }
  }

  Future<void> _setUsbExclusive(bool value) async {
    final mode = widget.outputMode;
    if (mode == null || mode.busy) return;
    final ok = await mode.setEnabled(value);
    if (!mounted) return;
    if (!ok) {
      _showMessage(mode.lastError ?? 'USB 独占切换失败，已恢复系统输出');
      return;
    }
    _showMessage(value ? 'USB 独占输出已开启' : '已恢复系统输出');
  }

  Future<void> _setUsbViaSystem(bool value) async {
    final mode = widget.outputMode;
    if (mode == null || mode.busy) return;
    final ok = await mode.setViaSystem(value);
    if (!mounted) return;
    if (!ok) {
      _showMessage(mode.lastError ?? '切换输出方案失败');
      return;
    }
    _showMessage(value ? '已改用系统 Direct PCM' : '已改用 USB 独占直写');
  }

  Future<void> _pickAppIcon() async {
    if (_applyingIcon) return;
    final selected = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) {
        final cs = Theme.of(sheetContext).colorScheme;
        final tt = Theme.of(sheetContext).textTheme;
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(
                    '选择桌面图标（切换后立即生效，不打断播放）',
                    style: tt.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
                for (final variant in AppIconService.variants)
                  _buildIconOption(sheetContext, variant),
              ],
            ),
          ),
        );
      },
    );
    if (selected == null || !mounted) return;
    await _applyAppIcon(selected);
  }

  Widget _buildIconOption(BuildContext sheetContext, AppIconVariant variant) {
    final cs = Theme.of(sheetContext).colorScheme;
    final selected = _appIcon == variant.mode;
    return ListTile(
      leading: _buildIconPreview(variant, 40),
      title: Text(variant.label),
      subtitle: Text('GitHub@${variant.source}'),
      trailing: Icon(
        selected ? Icons.check_circle_rounded : Icons.radio_button_unchecked,
        color: selected ? cs.primary : cs.outline,
      ),
      onTap: selected
          ? null
          : () => Navigator.of(sheetContext).pop(variant.mode),
    );
  }

  /// 图标缩略预览：红底投稿是分层图标三件套，其余使用预览图。
  Widget _buildIconPreview(AppIconVariant variant, double size) {
    if (variant.mode == 'minimal_red_note') {
      return ClipRRect(
        borderRadius: BorderRadius.circular(size * 0.22),
        child: SizedBox(
          width: size,
          height: size,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Image.asset(
                'assets/icon-contributions/minimal-red-note-background.png',
                fit: BoxFit.cover,
              ),
              Image.asset(
                'assets/icon-contributions/minimal-red-note-foreground.png',
                fit: BoxFit.contain,
              ),
            ],
          ),
        ),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.22),
      child: Image.asset(
        variant.previewAsset,
        width: size,
        height: size,
        fit: BoxFit.cover,
      ),
    );
  }

  Future<void> _applyAppIcon(String mode) async {
    if (_applyingIcon) return;
    setState(() => _applyingIcon = true);
    try {
      final apply = widget.applyIcon ?? AppIconService.instance.apply;
      final applied = await apply(mode);
      if (!applied) {
        _showMessage('当前平台不支持切换桌面图标');
        return;
      }
      await _settings.setAppIconMode(mode);
      if (!mounted) return;
      setState(() => _appIcon = mode);
      _showMessage('已切换桌面图标：${AppIconService.labelOf(mode)}');
    } on PlatformException catch (error) {
      debugPrint('[SaverSettings] 原生切换图标失败: $error');
      _showMessage('切换应用图标失败：${error.message ?? error.code}');
    } on MissingPluginException {
      _showMessage('当前 Android 构建不支持切换应用图标');
    } catch (error) {
      debugPrint('[SaverSettings] 切换应用图标失败: $error');
      _showMessage('切换应用图标失败，请重试');
    } finally {
      if (mounted) setState(() => _applyingIcon = false);
    }
  }

  Future<void> _openUpdatePage() async {
    final uri = Uri.parse(saverReleaseLatestUrl);
    try {
      final open =
          widget.openUpdatePage ??
          (Uri target) => launchUrl(target, mode: LaunchMode.externalApplication);
      final opened = await open(uri);
      if (!opened) {
        _showMessage('无法打开浏览器，请手动访问：$saverReleaseLatestUrl');
      }
    } catch (error) {
      debugPrint('[SaverSettings] 打开发布页失败: $error');
      _showMessage('无法打开浏览器，请手动访问：$saverReleaseLatestUrl');
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
              children: [
                _SectionLabel('应用设置', scheme: scheme, textTheme: textTheme),
                _SettingsCard(
                  scheme: scheme,
                  children: [
                    SwitchListTile(
                      key: const Key('saver-setting-update-reminder'),
                      secondary: const Icon(Icons.notifications_active_outlined),
                      title: const Text('新版本提醒'),
                      subtitle: const Text('启动时检查 GitHub 发布的新版本，发现后提示一次'),
                      value: _updateReminderEnabled,
                      onChanged: _savingReminder
                          ? null
                          : (value) =>
                                unawaited(_setUpdateReminderEnabled(value)),
                    ),
                    if (_supportsIconSwitch) ...[
                      const Divider(height: 1, indent: 72),
                      ListTile(
                        key: const Key('saver-setting-app-icon'),
                        leading: const Icon(Icons.apps_rounded),
                        title: const Text('切换图标'),
                        subtitle: Text(
                          '桌面图标：${AppIconService.labelOf(_appIcon)}（点击选择）',
                        ),
                        trailing: _applyingIcon
                            ? const SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.chevron_right_rounded),
                        onTap: _applyingIcon ? null : () => unawaited(_pickAppIcon()),
                      ),
                    ],
                  ],
                ),
                if (widget.outputMode != null && widget.outputMode!.supported) ...[
                  const SizedBox(height: 20),
                  _SectionLabel('音频输出', scheme: scheme, textTheme: textTheme),
                  ListenableBuilder(
                    listenable: widget.outputMode!,
                    builder: (context, _) {
                      final mode = widget.outputMode!;
                      return _SettingsCard(
                        scheme: scheme,
                        children: [
                          SwitchListTile(
                            key: const Key('saver-setting-usb-exclusive'),
                            secondary: const Icon(Icons.usb_rounded),
                            title: const Text('USB 独占输出'),
                            subtitle: Text(mode.statusText),
                            value: mode.enabled,
                            onChanged: mode.busy || (!mode.enabled && !mode.canEnable)
                                ? null
                                : (value) => unawaited(_setUsbExclusive(value)),
                          ),
                          if (mode.enabled) ...[
                            const Divider(height: 1, indent: 72),
                            SwitchListTile(
                              key: const Key('saver-setting-usb-direct-pcm'),
                              secondary: const Icon(Icons.tune_rounded),
                              title: const Text('使用系统 Direct PCM'),
                              subtitle: const Text('兼容性更好；关闭时走 USB 独占直写'),
                              value: mode.viaSystem,
                              onChanged: mode.busy
                                  ? null
                                  : (value) => unawaited(_setUsbViaSystem(value)),
                            ),
                          ],
                        ],
                      );
                    },
                  ),
                ],
                const SizedBox(height: 20),
                _SectionLabel('关于', scheme: scheme, textTheme: textTheme),
                _SettingsCard(
                  scheme: scheme,
                  children: [
                    ListTile(
                      leading: const Icon(Icons.info_outline_rounded),
                      title: const Text('应用版本'),
                      subtitle: const Text('MD3 音频保存器'),
                      trailing: Text(
                        _version,
                        style: textTheme.labelLarge?.copyWith(
                          color: scheme.onSurfaceVariant,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const Divider(height: 1, indent: 72),
                    ListTile(
                      key: const Key('saver-setting-updates'),
                      leading: const Icon(Icons.system_update_outlined),
                      title: const Text('检查更新与下载'),
                      subtitle: const Text('在浏览器中打开 GitHub Releases 查看最新版本'),
                      trailing: const Icon(Icons.open_in_new_rounded, size: 20),
                      onTap: () => unawaited(_openUpdatePage()),
                    ),
                  ],
                ),
              ],
            ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(
    this.text, {
    required this.scheme,
    required this.textTheme,
  });

  final String text;
  final ColorScheme scheme;
  final TextTheme textTheme;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 10, 8, 8),
      child: Text(
        text,
        style: textTheme.labelLarge?.copyWith(
          color: scheme.primary,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.4,
        ),
      ),
    );
  }
}

class _SettingsCard extends StatelessWidget {
  const _SettingsCard({required this.scheme, required this.children});

  final ColorScheme scheme;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: scheme.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: scheme.outlineVariant.withValues(alpha: 0.55),
        ),
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: children),
    );
  }
}
