import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import '../data/models/song.dart';
import '../modules/update/github_release_client.dart';
import '../modules/update/update_check_service.dart';
import '../core/services/output_mode_coordinator.dart';
import '../services/kugou_api/kugou_identity.dart';
import '../services/kugou_api/kugou_api_client.dart';
import '../services/kugou_api/kugou_models.dart';
import 'saver_account_avatar.dart';
import 'saver_account_stats.dart';
import 'saver_account_stats_view.dart';
import 'saver_auth.dart';
import 'saver_batch_save_dialog.dart';
import 'saver_favorites.dart';
import 'saver_favorites_view.dart';
import 'saver_identity_switch.dart';
import 'saver_login_page.dart';
import 'saver_media_notification.dart';
import 'saver_now_playing.dart';
import 'saver_output_mode.dart';
import 'saver_player.dart';
import 'saver_profile.dart';
import 'saver_release.dart';
import 'saver_save_dialog.dart';
import 'saver_settings_page.dart';
import 'saver_song_artwork.dart';

/// MD3 音频保存器：搜索歌曲、读取账号收藏，播放并保存高品质音频。
class SaverApp extends StatelessWidget {
  const SaverApp({super.key});

  ThemeData _theme(Brightness brightness) {
    final scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF0F766E),
      brightness: brightness,
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: scheme.surface,
      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
      ),
      snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
    );
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'MD3 音频保存器',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.system,
      theme: _theme(Brightness.light),
      darkTheme: _theme(Brightness.dark),
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: const SaverHomePage(),
    );
  }
}

class SaverHomePage extends StatefulWidget {
  const SaverHomePage({super.key});

  @override
  State<SaverHomePage> createState() => _SaverHomePageState();
}

class _SaverHomePageState extends State<SaverHomePage> {
  final KugouApiClient _api = KugouApiClient();
  final TextEditingController _searchCtrl = TextEditingController();
  late final SaverAuthController _auth;
  late final SaverProfileController _profile;
  late final SaverAccountStatsController _accountStats;
  late final SaverFavoritesController _favorites;
  late final SaverOutputModeController _outputMode;
  late final SaverPlayerController _player;
  late final SaverMediaNotificationBridge _mediaNotification;
  late final Future<void> _authReady;
  late final UpdateCheckService _updateCheckService;
  Timer? _updateCheckTimer;

  int _tabIndex = 0;
  String? _favoriteAccountKey;
  List<Song> _results = const [];
  bool _searching = false;
  bool _searched = false;
  String? _searchError;
  int _searchGeneration = 0;

  @override
  void initState() {
    super.initState();
    _auth = SaverAuthController();
    _profile = SaverProfileController(api: _api);
    _accountStats = SaverAccountStatsController(api: _api);
    _favorites = SaverFavoritesController(api: _api);
    _auth.addListener(_handleAuthChanged);
    _outputMode = SaverOutputModeController();
    _player = SaverPlayerController(api: _api, outputMode: _outputMode);
    if (_outputMode.supported) {
      OutputModeCoordinator.instance.rebuildRequester =
          _player.rebuildOutputForModeChange;
    }
    unawaited(_outputMode.init());
    _mediaNotification = SaverMediaNotificationBridge(
      player: _player,
      favorites: _favorites,
    )..start();
    _authReady = _auth.initialize().whenComplete(() {
      if (mounted) _handleAuthChanged();
    });
    unawaited(_authReady);
    _updateCheckService = UpdateCheckService(
      source: GithubReleaseClient(
        owner: saverReleaseOwner,
        repo: saverReleaseRepo,
      ),
      notifier: _showUpdateReminder,
    );
    _updateCheckTimer = Timer(UpdateCheckService.startupDelay, () {
      unawaited(_updateCheckService.checkAndNotify());
    });
  }

  @override
  void dispose() {
    _searchGeneration++;
    _updateCheckTimer?.cancel();
    _auth.removeListener(_handleAuthChanged);
    _mediaNotification.dispose();
    _player.dispose();
    if (_outputMode.supported) {
      OutputModeCoordinator.instance.rebuildRequester = null;
    }
    _outputMode.dispose();
    _favorites.dispose();
    _accountStats.dispose();
    _profile.dispose();
    _auth.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  /// 登录、退出或切换账号时同步展示资料；不会触碰任何凭证。
  void _handleAuthChanged() {
    if (!mounted) return;
    _profile.syncFromAuth(
      loggedIn: _auth.loggedIn,
      userid: _auth.userid,
      identity: _auth.identity,
    );
    _accountStats.syncFromAuth(
      loggedIn: _auth.loggedIn,
      userid: _auth.userid,
      identity: _auth.identity,
    );
    final accountKey = _auth.loggedIn && _auth.userid != null
        ? '${_auth.identity.id}:${_auth.userid}'
        : null;
    if (accountKey == _favoriteAccountKey) return;
    _favoriteAccountKey = accountKey;
    _favorites.clear();
    if (accountKey != null && _tabIndex == 1) {
      unawaited(_favorites.refresh());
    }
  }

  /// 新版本提醒：保存器没有原版的桌面 SnackBar 宿主，统一用本页的 SnackBar。
  void _showUpdateReminder(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _search() async {
    final keyword = _searchCtrl.text.trim();
    if (keyword.isEmpty) {
      _searchGeneration++;
      setState(() {
        _searching = false;
        _searched = false;
        _searchError = null;
        _results = const [];
      });
      return;
    }
    FocusScope.of(context).unfocus();
    final generation = ++_searchGeneration;
    setState(() {
      _searching = true;
      _searched = true;
      _searchError = null;
    });
    try {
      final result = await _api.search(keyword, page: 1, pagesize: 30, type: 'song');
      if (!mounted || generation != _searchGeneration) return;
      final seen = <String>{};
      final songs = <Song>[];
      for (final detail in result?.songs ?? const <KugouSongDetail>[]) {
        final song = detail.toSong();
        if (song.id.isEmpty || !seen.add(song.id)) continue;
        songs.add(song);
      }
      setState(() {
        _searching = false;
        _results = songs;
        _searchError = result == null ? '搜索失败，请检查网络或稍后重试' : null;
      });
    } catch (e) {
      debugPrint('[SaverSearch] 搜索失败: $e');
      if (!mounted || generation != _searchGeneration) return;
      setState(() {
        _searching = false;
        _results = const [];
        _searchError = '搜索失败，请检查网络或稍后重试';
      });
    }
  }

  void _clearSearch() {
    _searchGeneration++;
    _searchCtrl.clear();
    setState(() {
      _searching = false;
      _searched = false;
      _searchError = null;
      _results = const [];
    });
  }

  Future<bool> _openLogin({KugouIdentity? identity}) async {
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => SaverLoginPage(auth: _auth, identity: identity),
      ),
    );
    if (!mounted) return false;
    if (ok == true) {
      final message = _auth.hasVipToken
          ? '登录成功，VIP 高品质音频已就绪'
          : '登录成功，但未取得 VIP 凭证；请退出登录后改用手机验证码登录';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
      return true;
    }
    return false;
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => SaverSettingsPage(outputMode: _outputMode),
      ),
    );
  }

  /// 账号面板里的「当前身份」：优先切到目标身份已保存的最近账号；
  /// 没有可用账号时，先确认再进入目标身份登录，取消不会影响当前会话。
  Future<void> _switchIdentity(
    BuildContext sheetContext,
    KugouIdentity target,
  ) async {
    if (_auth.refreshing || !_auth.loggedIn) return;
    final messenger = ScaffoldMessenger.of(context);
    final account = saverLatestSavedAccountFor(_auth.savedAccounts, target);
    if (account == null) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('登录${target.label}账号'),
          content: Text(
            '两种身份的账号凭证相互独立。此设备还没有已保存的${target.label}账号，'
            '需要先登录；当前账号会保留，登录成功后再切换身份。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('前往登录'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      if (sheetContext.mounted) Navigator.of(sheetContext).pop();
      await _openLogin(identity: target);
      return;
    }

    final nickname = account.nickname?.trim() ?? '';
    final displayName = nickname.isEmpty ? '酷狗用户 ${account.userid}' : nickname;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('切换账号'),
        content: Text(
          '将切换到${target.label}身份下的「$displayName」。'
          '当前账号仍会保留，可随时再切回。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('切换'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final ok = await _auth.switchToSavedAccount(account);
    if (!mounted) return;
    if (ok) {
      if (sheetContext.mounted) Navigator.of(sheetContext).pop();
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text('已切换到 ${_auth.identity.label}身份：$displayName')),
        );
      return;
    }
    final error = _auth.lastError ?? '切换账号失败，请重试';
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(error)));
  }

  Future<void> _playFromList(List<Song> songs, int index) async {
    if (index < 0 || index >= songs.length) return;
    final song = songs[index];
    final current = _player.currentSong;
    if (current?.id == song.id) {
      if (_player.resolving) return;
      if (_player.hasUrl && _player.error == null) {
        await _player.togglePlayback();
        return;
      }
    }
    await _player.playFromQueue(songs, index);
  }

  Future<void> _openNowPlaying() async {
    if (_player.currentSong == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => SaverNowPlayingPage(
          player: _player,
          favorites: _favorites,
          onSave: _saveSong,
          outputMode: _outputMode,
        ),
      ),
    );
  }

  void _openQueueSheet() {
    if (_player.currentSong == null) return;
    unawaited(
      showSaverQueueSheet(
        context,
        player: _player,
        favorites: _favorites,
      ),
    );
  }

  Future<void> _saveSong(Song song) async {
    await _authReady;
    if (!mounted) return;
    if (!_auth.loggedIn) {
      final loggedIn = await _openLogin();
      if (!loggedIn || !mounted) return;
    }
    if (!_auth.hasVipToken) {
      await _auth.ensureVipCredentials();
      if (!mounted) return;
    }
    await showSaverSaveDialog(context, song: song);
  }

  /// 批量保存前确认登录与 VIP 凭证，避免每首歌都重复失败。
  Future<bool> _ensureBatchSaveReady() async {
    await _authReady;
    if (!mounted) return false;
    if (!_auth.loggedIn) {
      final loggedIn = await _openLogin();
      if (!loggedIn || !mounted) return false;
    }
    if (!_auth.hasVipToken) {
      await _auth.ensureVipCredentials();
      if (!mounted) return false;
    }
    if (!_auth.hasVipToken) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('尚未取得有效的 VIP 凭证，无法批量保存；请刷新凭证或重新登录后重试')),
      );
      return false;
    }
    return true;
  }

  Future<void> _batchSaveFavorites(List<Song> songs) async {
    if (songs.isEmpty) return;
    final ready = await _ensureBatchSaveReady();
    if (!ready || !mounted) return;
    await showSaverBatchSaveDialog(context, songs: songs);
  }

  void _selectTab(int index) {
    if (index == _tabIndex) {
      if (index == 1 && _auth.loggedIn) unawaited(_favorites.ensureLoaded());
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() => _tabIndex = index);
    if (index == 1 && _auth.loggedIn) unawaited(_favorites.ensureLoaded());
  }

  void _showAccountSheet() {
    if (_auth.loggedIn) {
      unawaited(_profile.refresh());
      if (!_accountStats.loading) unawaited(_accountStats.refresh());
    }
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) {
        return ListenableBuilder(
          listenable: Listenable.merge([_auth, _profile]),
          builder: (context, _) {
            final scheme = Theme.of(context).colorScheme;
            final textTheme = Theme.of(context).textTheme;
            final loggedIn = _auth.loggedIn;
            final identity = _auth.identity;
            final targetIdentity = saverOtherIdentity(identity);
            final vipReady = _auth.vipReady;
            final vipStatus = _auth.refreshing
                ? '正在同步 VIP 凭证…'
                : vipReady
                    ? 'VIP 凭证已就绪，可保存无损及以上音频'
                    : '未取得 VIP 凭证；请刷新重试，或退出后改用手机验证码登录';
            return SafeArea(
              child: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                  child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('酷狗账号', style: textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(color: scheme.surfaceContainerHigh, borderRadius: BorderRadius.circular(16)),
                      child: Row(
                        children: [
                          SaverAccountAvatar(
                            avatarUrl: _profile.avatarUrl,
                            radius: 30,
                            fallbackIcon: loggedIn ? Icons.person_rounded : Icons.account_circle_outlined,
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        loggedIn ? _profile.displayName : '未登录',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                                      ),
                                    ),
                                    if (vipReady) ...[
                                      const SizedBox(width: 6),
                                      Icon(Icons.verified_rounded, size: 17, color: scheme.primary, semanticLabel: 'VIP 凭证已就绪'),
                                    ],
                                  ],
                                ),
                                if (loggedIn && _auth.userid != null) ...[
                                  const SizedBox(height: 2),
                                  Text('酷狗 ID ${_auth.userid}', style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                                ],
                                const SizedBox(height: 4),
                                Text(
                                  vipStatus,
                                  style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (loggedIn && _profile.lastError != null && _profile.nickname == null) ...[
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(child: Text('头像与昵称暂未同步：${_profile.lastError}', style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant))),
                          TextButton(
                            onPressed: _profile.loading ? null : () => unawaited(_profile.refresh()),
                            child: Text(_profile.loading ? '获取中…' : '重试'),
                          ),
                        ],
                      ),
                    ],
                    if (_auth.lastError != null) ...[
                      const SizedBox(height: 10),
                      Text(_auth.lastError!, style: textTheme.bodySmall?.copyWith(color: scheme.error)),
                    ],
                    if (loggedIn) ...[
                      const SizedBox(height: 14),
                      SaverAccountStatsView(
                        controller: _accountStats,
                        compact: true,
                      ),
                    ],
                    if (loggedIn) ...[
                      const SizedBox(height: 12),
                      Container(
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerLow,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: scheme.outlineVariant.withValues(alpha: 0.6),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            ListTile(
                              leading: Icon(
                                identity.conceptOnlyEnabled
                                    ? Icons.swap_horiz_rounded
                                    : Icons.high_quality_outlined,
                                color: scheme.primary,
                              ),
                              title: Text(
                                '当前身份：${identity.label}',
                                style: textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              subtitle: Text(
                                saverIdentitySwitchSubtitle(identity),
                                style: textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                              child: FilledButton.tonalIcon(
                                onPressed: _auth.refreshing
                                    ? null
                                    : () => unawaited(
                                        _switchIdentity(
                                          sheetContext,
                                          targetIdentity,
                                        ),
                                      ),
                                icon: const Icon(Icons.swap_horiz_rounded),
                                label: Text('切换到${targetIdentity.label}'),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    if (loggedIn) ...[
                      FilledButton.tonalIcon(
                        onPressed: _auth.refreshing
                            ? null
                            : () async {
                                await _auth.refreshCredentials();
                                if (mounted) unawaited(_profile.refresh());
                              },
                        icon: const Icon(Icons.sync_rounded),
                        label: Text(_auth.refreshing ? '同步中…' : '刷新 VIP 凭证'),
                      ),
                      const SizedBox(height: 10),
                      OutlinedButton.icon(
                        onPressed: _auth.refreshing
                            ? null
                            : () async {
                                await _auth.logout();
                                if (sheetContext.mounted) Navigator.of(sheetContext).pop();
                              },
                        icon: const Icon(Icons.logout_rounded),
                        label: const Text('退出登录'),
                      ),
                    ] else ...[
                      FilledButton.icon(
                        onPressed: () {
                          Navigator.of(sheetContext).pop();
                          unawaited(_openLogin());
                        },
                        icon: const Icon(Icons.login_rounded),
                        label: const Text('去登录'),
                      ),
                    ],
                    const SizedBox(height: 10),
                    TextButton(onPressed: () => Navigator.of(sheetContext).pop(), child: const Text('关闭')),
                  ],
                ),
              ),
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 16,
        title: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(10)),
              child: Icon(Icons.graphic_eq_rounded, size: 21, color: scheme.onPrimaryContainer),
            ),
            const SizedBox(width: 10),
            const Flexible(child: Text('音频保存器', overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w800))),
          ],
        ),
        actions: [
          IconButton(
            key: const Key('saver-settings-entry'),
            onPressed: () => unawaited(_openSettings()),
            tooltip: '设置',
            icon: const Icon(Icons.settings_outlined),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: ListenableBuilder(
              listenable: Listenable.merge([_auth, _profile]),
              builder: (context, _) {
                if (_auth.initializing) {
                  return TextButton.icon(
                    onPressed: null,
                    icon: const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                    label: const Text('检查中…'),
                    style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 10), minimumSize: const Size(0, 36), visualDensity: VisualDensity.compact),
                  );
                }
                if (!_auth.loggedIn) {
                  return TextButton.icon(
                    onPressed: () => unawaited(_openLogin()),
                    icon: const Icon(Icons.account_circle_outlined, size: 20),
                    label: const Text('登录'),
                    style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 10), minimumSize: const Size(0, 36), visualDensity: VisualDensity.compact),
                  );
                }
                return TextButton.icon(
                  onPressed: _showAccountSheet,
                  icon: SaverAccountAvatar(avatarUrl: _profile.avatarUrl, radius: 16),
                  label: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 104),
                    child: Text(_profile.displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.only(left: 4, right: 8),
                    minimumSize: const Size(0, 40),
                    visualDensity: VisualDensity.compact,
                    textStyle: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                );
              },
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: IndexedStack(
              index: _tabIndex,
              children: [
                _buildSearchTab(scheme, textTheme),
                SaverFavoritesView(
                  auth: _auth,
                  favorites: _favorites,
                  player: _player,
                  onLogin: () => unawaited(_openLogin()),
                  onPlay: (song, queue, index) => _playFromList(queue, index),
                  onSave: _saveSong,
                  onBatchSave: _batchSaveFavorites,
                ),
              ],
            ),
          ),
          SaverMiniPlayerBar(
            player: _player,
            favorites: _favorites,
            onOpen: () => unawaited(_openNowPlaying()),
            onOpenQueue: _openQueueSheet,
          ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tabIndex,
        onDestinationSelected: _selectTab,
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.search_rounded),
            selectedIcon: Icon(Icons.manage_search_rounded),
            label: '搜索',
          ),
          NavigationDestination(
            icon: Icon(Icons.favorite_outline_rounded),
            selectedIcon: Icon(Icons.favorite_rounded),
            label: '收藏',
          ),
        ],
      ),
    );
  }

  Widget _buildSearchTab(ColorScheme scheme, TextTheme textTheme) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
          child: TextField(
            controller: _searchCtrl,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => unawaited(_search()),
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              hintText: '搜索歌曲、歌手或专辑',
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_searchCtrl.text.isNotEmpty)
                    IconButton(onPressed: _clearSearch, tooltip: '清空', icon: const Icon(Icons.close_rounded, size: 20)),
                  IconButton(onPressed: () => unawaited(_search()), tooltip: '搜索', icon: const Icon(Icons.arrow_forward_rounded)),
                ],
              ),
              filled: true,
              fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(18), borderSide: BorderSide.none),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(18), borderSide: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.7))),
              focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(18), borderSide: BorderSide(color: scheme.primary, width: 1.5)),
            ),
          ),
        ),
        if (_searching) const LinearProgressIndicator(minHeight: 2),
        Expanded(child: _buildResults(scheme, textTheme)),
      ],
    );
  }

  Widget _buildResults(ColorScheme scheme, TextTheme textTheme) {
    if (_searching && _results.isEmpty) {
      return const _CenteredMessage(icon: Icons.manage_search_rounded, title: '正在搜索歌曲…', subtitle: '请稍候');
    }
    if (_searchError != null && _results.isEmpty) {
      return _CenteredMessage(
        icon: Icons.wifi_off_rounded,
        title: _searchError!,
        subtitle: '确认网络正常后重试',
        action: FilledButton.tonalIcon(onPressed: () => unawaited(_search()), icon: const Icon(Icons.refresh_rounded), label: const Text('重新搜索')),
      );
    }
    if (!_searched) {
      return const _CenteredMessage(
        icon: Icons.library_music_outlined,
        title: '搜索歌曲，即可播放或保存',
        subtitle: '支持账号收藏、带封面的精简播放器、切歌、红心收藏与高品质保存',
      );
    }
    if (_results.isEmpty) {
      return const _CenteredMessage(icon: Icons.search_off_rounded, title: '没有找到相关歌曲', subtitle: '换一个歌名、歌手或关键词再试' );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 16),
      itemCount: _results.length,
      separatorBuilder: (_, index) => const SizedBox(height: 6),
      itemBuilder: (context, index) {
        final song = _results[index];
        return ListenableBuilder(
          listenable: _player,
          builder: (context, _) {
            final isCurrent = _player.currentSong?.id == song.id;
            final isPlaying = isCurrent && _player.playing;
            final isResolving = isCurrent && _player.resolving;
            return Material(
              color: isCurrent ? scheme.secondaryContainer.withValues(alpha: 0.55) : scheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(16),
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                contentPadding: const EdgeInsets.fromLTRB(12, 4, 10, 4),
                leading: SaverSongThumbnail(
                  artworkUri: song.artworkUri,
                  size: 52,
                  isCurrent: isCurrent,
                  isPlaying: isPlaying,
                  isResolving: isResolving,
                ),
                title: Text(song.displayName, maxLines: 1, overflow: TextOverflow.ellipsis, style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                subtitle: Text(
                  song.album.trim().isEmpty ? song.artist : '${song.artist} · ${song.album}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
                trailing: FilledButton.tonalIcon(
                  onPressed: () => unawaited(_saveSong(song)),
                  icon: const Icon(Icons.save_alt_rounded, size: 17),
                  label: const Text('保存'),
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    minimumSize: const Size(0, 38),
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
                onTap: () => unawaited(_playFromList(_results, index)),
              ),
            );
          },
        );
      },
    );
  }
}

class _CenteredMessage extends StatelessWidget {
  const _CenteredMessage({required this.icon, required this.title, required this.subtitle, this.action});

  final IconData icon;
  final String title;
  final String subtitle;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 76,
              height: 76,
              decoration: BoxDecoration(color: scheme.primaryContainer.withValues(alpha: 0.55), shape: BoxShape.circle),
              child: Icon(icon, size: 38, color: scheme.primary),
            ),
            const SizedBox(height: 18),
            Text(title, textAlign: TextAlign.center, style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            Text(subtitle, textAlign: TextAlign.center, style: textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
            if (action != null) ...[const SizedBox(height: 18), action!],
          ],
        ),
      ),
    );
  }
}
