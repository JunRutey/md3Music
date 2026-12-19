import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import '../data/models/song.dart';
import '../services/kugou_api/kugou_api_client.dart';
import '../services/kugou_api/kugou_models.dart';
import 'saver_auth.dart';
import 'saver_login_page.dart';
import 'saver_player.dart';
import 'saver_save_dialog.dart';

/// MD3 音频保存器：只保留搜索歌曲、播放歌曲、保存高品质音频。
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

String _formatDuration(Duration value) {
  final totalSeconds = value.inSeconds.clamp(0, 359999);
  final minutes = (totalSeconds ~/ 60).toString().padLeft(2, '0');
  final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
  return '$minutes:$seconds';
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
  late final SaverPlayerController _player;
  late final Future<void> _authReady;

  List<Song> _results = const [];
  bool _searching = false;
  bool _searched = false;
  String? _searchError;
  int _searchGeneration = 0;

  @override
  void initState() {
    super.initState();
    _auth = SaverAuthController();
    _player = SaverPlayerController(api: _api);
    _authReady = _auth.initialize();
    unawaited(_authReady);
  }

  @override
  void dispose() {
    _searchGeneration++;
    _player.dispose();
    _auth.dispose();
    _searchCtrl.dispose();
    super.dispose();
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

  Future<bool> _openLogin() async {
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => SaverLoginPage(auth: _auth)),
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

  Future<void> _playSong(Song song) async {
    final current = _player.currentSong;
    if (current?.id == song.id) {
      if (_player.resolving) return;
      if (_player.hasUrl && _player.error == null) {
        await _player.togglePlayback();
        return;
      }
    }
    await _player.playSong(song);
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

  void _showAccountSheet() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        return ListenableBuilder(
          listenable: _auth,
          builder: (context, _) {
            final scheme = Theme.of(context).colorScheme;
            final textTheme = Theme.of(context).textTheme;
            final loggedIn = _auth.loggedIn;
            final vipReady = _auth.vipReady;
            return SafeArea(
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
                          Icon(vipReady ? Icons.verified_user_rounded : Icons.account_circle_outlined, color: vipReady ? scheme.primary : scheme.onSurfaceVariant),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(loggedIn ? '已登录${_auth.userid == null ? '' : ' · ID ${_auth.userid}'}' : '未登录', style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                                const SizedBox(height: 4),
                                Text(
                                  _auth.refreshing ? '正在同步 VIP 凭证…' : vipReady ? 'VIP 凭证已就绪，可保存无损及以上音频' : '未取得 VIP 凭证；请刷新重试，或退出后改用手机验证码登录',
                                  style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (_auth.lastError != null) ...[
                      const SizedBox(height: 10),
                      Text(_auth.lastError!, style: textTheme.bodySmall?.copyWith(color: scheme.error)),
                    ],
                    const SizedBox(height: 16),
                    if (loggedIn) ...[
                      FilledButton.tonalIcon(
                        onPressed: _auth.refreshing ? null : () => _auth.refreshCredentials(),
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
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: ListenableBuilder(
              listenable: _auth,
              builder: (context, _) {
                final busy = _auth.initializing || _auth.refreshing;
                final label = _auth.initializing
                    ? '检查中…'
                    : _auth.refreshing
                        ? '同步中…'
                        : !_auth.loggedIn
                            ? '登录'
                            : _auth.hasVipToken
                                ? 'VIP 已就绪'
                                : '已登录';
                return TextButton.icon(
                  onPressed: busy ? null : (_auth.loggedIn ? _showAccountSheet : () => unawaited(_openLogin())),
                  icon: Icon(_auth.hasVipToken ? Icons.verified_user_rounded : Icons.account_circle_outlined, size: 19),
                  label: Text(label, maxLines: 1),
                  style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 10), minimumSize: const Size(0, 36), visualDensity: VisualDensity.compact),
                );
              },
            ),
          ),
        ],
      ),
      body: Column(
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
          ListenableBuilder(
            listenable: _player,
            builder: (context, _) {
              final song = _player.currentSong;
              if (song == null) return const SizedBox.shrink();
              return _NowPlayingPanel(
                player: _player,
                song: song,
                onSave: () => unawaited(_saveSong(song)),
              );
            },
          ),
        ],
      ),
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
        subtitle: '只保留：搜索 · 播放 · 保存高品质音频',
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
                leading: CircleAvatar(
                  backgroundColor: isCurrent ? scheme.primary : scheme.surfaceContainerHighest,
                  foregroundColor: isCurrent ? scheme.onPrimary : scheme.onSurfaceVariant,
                  child: isResolving
                      ? SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: scheme.primary))
                      : Icon(isPlaying ? Icons.graphic_eq_rounded : Icons.music_note_rounded, size: 20),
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
                onTap: () => unawaited(_playSong(song)),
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

class _NowPlayingPanel extends StatelessWidget {
  const _NowPlayingPanel({required this.player, required this.song, required this.onSave});

  final SaverPlayerController player;
  final Song song;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final total = player.duration;
    final totalMs = total?.inMilliseconds ?? 0;
    final positionMs = player.position.inMilliseconds.clamp(0, totalMs > 0 ? totalMs : 1 << 31);
    final canSeek = player.hasUrl && !player.resolving && totalMs > 0;
    final status = player.resolving
        ? '正在解析音频地址…'
        : player.error != null
            ? player.error!
            : [
                if (player.qualityLabel != null) player.qualityLabel!,
                if (player.isTrial) '试听片段',
                player.completed ? '播放结束' : player.playing ? '正在播放' : '已暂停',
              ].join(' · ');
    return Material(
      color: scheme.surfaceContainerHigh,
      elevation: 8,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  IconButton.filled(
                    onPressed: player.resolving ? null : () => unawaited(player.togglePlayback()),
                    tooltip: player.playing ? '暂停' : '播放',
                    icon: player.resolving
                        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : Icon(player.playing ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 28),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(song.displayName, maxLines: 1, overflow: TextOverflow.ellipsis, style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                        const SizedBox(height: 2),
                        Text(song.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                      ],
                    ),
                  ),
                  IconButton(onPressed: onSave, tooltip: '保存高品质音频', icon: const Icon(Icons.save_alt_rounded)),
                  IconButton(onPressed: () => unawaited(player.stop()), tooltip: '停止并关闭播放条', icon: const Icon(Icons.close_rounded)),
                ],
              ),
              const SizedBox(height: 2),
              Padding(
                padding: const EdgeInsets.only(left: 6, right: 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        status,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodySmall?.copyWith(color: player.error != null ? scheme.error : scheme.onSurfaceVariant),
                      ),
                    ),
                    if (player.error != null)
                      TextButton(onPressed: () => unawaited(player.retry()), child: const Text('重试')),
                  ],
                ),
              ),
              if (!player.resolving && player.error == null)
                Row(
                  children: [
                    Text(_formatDuration(player.position), style: textTheme.labelSmall),
                    Expanded(
                      child: Slider(
                        value: positionMs.toDouble(),
                        max: totalMs > 0 ? totalMs.toDouble() : 1.0,
                        onChanged: canSeek ? (value) => unawaited(player.seek(Duration(milliseconds: value.round()))) : null,
                      ),
                    ),
                    Text(_formatDuration(total ?? Duration.zero), style: textTheme.labelSmall),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}
