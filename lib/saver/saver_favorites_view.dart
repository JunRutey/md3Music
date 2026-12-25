import 'dart:async';

import 'package:flutter/material.dart';

import '../data/models/song.dart';
import 'saver_auth.dart';
import 'saver_favorites.dart';
import 'saver_favorites_query.dart';
import 'saver_player.dart';
import 'saver_song_artwork.dart';

/// 保存器的账号收藏视图：只读云端「我喜欢」，支持大数据量分页、播放、
/// 单首保存、关键词搜索、按歌手分组，以及进入选择模式后批量保存。
///
/// 搜索与分组只作用于当前已加载的收藏；点歌队列始终是当前可见歌曲的
/// 扁平顺序。批量选择模式固定展示全部已加载歌曲，不受搜索与分组影响。
class SaverFavoritesView extends StatefulWidget {
  const SaverFavoritesView({
    super.key,
    required this.auth,
    required this.favorites,
    required this.player,
    required this.onLogin,
    required this.onPlay,
    required this.onSave,
    required this.onBatchSave,
  });

  final SaverAuthController auth;
  final SaverFavoritesController favorites;
  final SaverPlayerController player;
  final VoidCallback onLogin;
  final Future<void> Function(Song song, List<Song> queue, int index) onPlay;
  final Future<void> Function(Song song) onSave;
  final Future<void> Function(List<Song> songs) onBatchSave;

  @override
  State<SaverFavoritesView> createState() => _SaverFavoritesViewState();
}

class _SaverFavoritesViewState extends State<SaverFavoritesView> {
  final ScrollController _scroll = ScrollController();
  final TextEditingController _searchCtrl = TextEditingController();
  final Set<String> _selectedIds = <String>{};
  late String _authKey;
  String _keyword = '';
  bool _groupedByArtist = true;
  bool _selecting = false;
  bool _selectingAll = false;

  @override
  void initState() {
    super.initState();
    _authKey = _readAuthKey();
    _scroll.addListener(_onScroll);
    widget.auth.addListener(_onAuthChanged);
    widget.favorites.addListener(_onFavoritesChanged);
  }

  @override
  void didUpdateWidget(covariant SaverFavoritesView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.auth != widget.auth) {
      oldWidget.auth.removeListener(_onAuthChanged);
      widget.auth.addListener(_onAuthChanged);
      _authKey = _readAuthKey();
      _resetSearchState();
      _groupedByArtist = true;
      _selectedIds.clear();
      _selecting = false;
    }
    if (oldWidget.favorites != widget.favorites) {
      oldWidget.favorites.removeListener(_onFavoritesChanged);
      widget.favorites.addListener(_onFavoritesChanged);
      _resetSearchState();
      _groupedByArtist = true;
      _selectedIds.clear();
      _selecting = false;
    }
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    widget.auth.removeListener(_onAuthChanged);
    widget.favorites.removeListener(_onFavoritesChanged);
    _scroll.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  String _readAuthKey() {
    final auth = widget.auth;
    return '${auth.loggedIn}|${auth.userid ?? ''}|${auth.identity.id}';
  }

  /// 登录态、账号或身份变化时清空搜索与选择，分组视图回到默认的「按歌手」。
  void _onAuthChanged() {
    final key = _readAuthKey();
    if (key == _authKey) return;
    _authKey = key;
    if (!mounted) return;
    final hasState =
        _keyword.isNotEmpty ||
        _searchCtrl.text.isNotEmpty ||
        _selecting ||
        _selectedIds.isNotEmpty ||
        !_groupedByArtist;
    if (!hasState) return;
    setState(() {
      _resetSearchState();
      _groupedByArtist = true;
      _selectedIds.clear();
      _selecting = false;
    });
  }

  void _resetSearchState() {
    if (_searchCtrl.text.isNotEmpty) _searchCtrl.clear();
    _keyword = '';
  }

  void _clearSearch() {
    if (_keyword.isEmpty && _searchCtrl.text.isEmpty) return;
    setState(_resetSearchState);
  }

  void _onFavoritesChanged() {
    if (!mounted) return;
    final favorites = widget.favorites;
    var changed = false;
    // 刷新开始（loading + 清空列表）或账号切换调用 clear()（idle + 空列表）时，
    // 之前输入的关键词已不再对应当前数据，统一清空，避免停留在旧结果里。
    final reloading =
        favorites.songs.isEmpty &&
        (favorites.status == SaverFavoritesStatus.loading ||
            favorites.status == SaverFavoritesStatus.idle);
    if (reloading && (_keyword.isNotEmpty || _searchCtrl.text.isNotEmpty)) {
      _resetSearchState();
      changed = true;
    }
    if (favorites.songs.isEmpty &&
        favorites.status == SaverFavoritesStatus.idle &&
        !_groupedByArtist) {
      _groupedByArtist = true;
      changed = true;
    }
    final available = favorites.songs.map((s) => s.id).toSet();
    final beforeSelected = _selectedIds.length;
    _selectedIds.removeWhere((id) => !available.contains(id));
    final selectionChanged = beforeSelected != _selectedIds.length;
    final shouldExit = _selecting &&
        favorites.songs.isEmpty &&
        favorites.status == SaverFavoritesStatus.ready;
    if (shouldExit) _selecting = false;
    if (selectionChanged || shouldExit || changed) setState(() {});
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final favorites = widget.favorites;
    if (!favorites.hasMore ||
        favorites.loadingMore ||
        favorites.loadMoreError != null) {
      return;
    }
    if (_scroll.position.extentAfter < 480) {
      unawaited(favorites.loadMore());
    }
  }

  void _toggleSelecting() {
    setState(() {
      _selecting = !_selecting;
      if (_selecting) {
        _resetSearchState();
      } else {
        _selectedIds.clear();
      }
    });
  }

  void _enterSelectingWith(Song song) {
    FocusScope.of(context).unfocus();
    setState(() {
      _selecting = true;
      // 批量选择始终针对全部已加载收藏：退出搜索与分组，展示扁平列表。
      _resetSearchState();
      _selectedIds
        ..clear()
        ..add(song.id);
    });
  }

  void _toggleSong(Song song) {
    setState(() {
      if (!_selectedIds.remove(song.id)) _selectedIds.add(song.id);
    });
  }

  Future<void> _refresh() async {
    if (widget.favorites.status == SaverFavoritesStatus.loading) return;
    setState(() {
      _selectedIds.clear();
      _selecting = false;
      _resetSearchState();
    });
    await widget.favorites.refresh();
  }

  Future<void> _selectAll() async {
    if (_selectingAll || widget.favorites.status != SaverFavoritesStatus.ready) {
      return;
    }
    final favorites = widget.favorites;
    final loadedIds = favorites.songs.map((s) => s.id).toList(growable: false);
    final allLoadedSelected =
        loadedIds.isNotEmpty && loadedIds.every(_selectedIds.contains);
    final allAvailableLoaded = !favorites.hasMore && !favorites.loadingMore;
    if (allLoadedSelected && allAvailableLoaded) {
      setState(_selectedIds.clear);
      return;
    }
    setState(() => _selectingAll = true);
    try {
      if (favorites.hasMore || favorites.loadingMore) {
        await favorites.loadAll();
      }
      if (!mounted) return;
      final ids = favorites.songs.map((s) => s.id).toList(growable: false);
      setState(() => _selectedIds.addAll(ids));
      if (favorites.loadMoreError != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${favorites.loadMoreError}；已选择已加载的 ${ids.length} 首')),
        );
      }
    } finally {
      if (mounted) setState(() => _selectingAll = false);
    }
  }

  Future<void> _saveSelected() async {
    if (_selectingAll || _selectedIds.isEmpty) return;
    final songs = widget.favorites.songs
        .where((song) => _selectedIds.contains(song.id))
        .toList(growable: false);
    if (songs.isEmpty) return;
    await widget.onBatchSave(songs);
    if (!mounted) return;
    setState(() {
      _selectedIds.clear();
      _selecting = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.auth,
      builder: (context, _) {
        if (widget.auth.initializing) {
          return const _FavoritesMessage(
            icon: Icons.hourglass_top_rounded,
            title: '正在恢复登录状态…',
            subtitle: '稍等片刻即可查看账号收藏',
            loading: true,
          );
        }
        if (!widget.auth.loggedIn) {
          return _FavoritesMessage(
            icon: Icons.favorite_border_rounded,
            title: '登录后查看账号收藏',
            subtitle: '直接读取酷狗账号的「我喜欢」，不必逐首搜索即可播放或保存',
            action: FilledButton.icon(
              onPressed: widget.onLogin,
              icon: const Icon(Icons.login_rounded),
              label: const Text('登录酷狗账号'),
            ),
          );
        }
        return ListenableBuilder(
          listenable: widget.favorites,
          builder: (context, _) => _buildLoggedIn(context),
        );
      },
    );
  }

  Widget _buildLoggedIn(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final favorites = widget.favorites;
    final status = favorites.status;
    if ((status == SaverFavoritesStatus.idle ||
            status == SaverFavoritesStatus.loading) &&
        favorites.songs.isEmpty) {
      return _FavoritesMessage(
        icon: Icons.favorite_rounded,
        title: '正在读取账号收藏…',
        subtitle: favorites.playlist == null
            ? '正在定位「我喜欢」歌单'
            : '正在加载「${favorites.playlist!.name}」',
        loading: true,
      );
    }
    if (status == SaverFavoritesStatus.error && favorites.songs.isEmpty) {
      return _FavoritesMessage(
        icon: Icons.cloud_off_rounded,
        title: '账号收藏加载失败',
        subtitle: favorites.error ?? '请检查网络后重试',
        action: FilledButton.tonalIcon(
          onPressed: () => unawaited(_refresh()),
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('重新加载'),
        ),
      );
    }
    if (favorites.songs.isEmpty) {
      return _FavoritesMessage(
        icon: Icons.favorite_border_rounded,
        title: '收藏里还没有歌曲',
        subtitle: '在酷狗账号收藏喜欢的歌曲后，回到这里下拉刷新即可',
        action: OutlinedButton.icon(
          onPressed: () => unawaited(_refresh()),
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('刷新收藏'),
        ),
      );
    }

    final songs = favorites.songs;
    final filtered = filterSaverFavoriteSongs(songs, _keyword);
    final groups = _groupedByArtist
        ? groupSaverFavoriteSongs(filtered)
        : const <SaverFavoriteGroup>[];
    final visibleSongs = _selecting
        ? songs
        : _groupedByArtist
            ? <Song>[for (final group in groups) ...group.songs]
            : filtered;
    return Column(
      children: [
        _buildHeader(context, scheme, favorites),
        if (_selecting)
          _buildSelectionBar(context, scheme, favorites)
        else
          _buildSearchControls(context, scheme, favorites),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _refresh,
            child: _selecting
                ? _buildSelectionList(scheme, favorites)
                : visibleSongs.isEmpty
                    ? _buildNoMatch()
                    : _buildFavoritesList(context, scheme, favorites, visibleSongs, groups),
          ),
        ),
      ],
    );
  }

  Widget _buildSearchControls(
    BuildContext context,
    ColorScheme scheme,
    SaverFavoritesController favorites,
  ) {
    final textTheme = Theme.of(context).textTheme;
    final hasKeyword = _keyword.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const Key('saver-favorites-search'),
            controller: _searchCtrl,
            onChanged: (value) => setState(() => _keyword = value),
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: '搜索收藏歌曲、歌手或专辑',
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: hasKeyword
                  ? IconButton(
                      key: const Key('saver-favorites-clear-search'),
                      onPressed: _clearSearch,
                      tooltip: '清空搜索',
                      icon: const Icon(Icons.close_rounded, size: 20),
                    )
                  : null,
              filled: true,
              fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(18), borderSide: BorderSide.none),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(18),
                borderSide: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.7)),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(18),
                borderSide: BorderSide(color: scheme.primary, width: 1.5),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: SegmentedButton<bool>(
              key: const Key('saver-favorites-view-mode'),
              segments: const [
                ButtonSegment<bool>(
                  value: true,
                  icon: Icon(Icons.person_rounded, size: 18),
                  label: Text('按歌手'),
                ),
                ButtonSegment<bool>(
                  value: false,
                  icon: Icon(Icons.view_list_rounded, size: 18),
                  label: Text('列表'),
                ),
              ],
              selected: {_groupedByArtist},
              onSelectionChanged: (selection) {
                if (selection.isEmpty) return;
                final grouped = selection.first;
                if (grouped == _groupedByArtist) return;
                setState(() => _groupedByArtist = grouped);
              },
              showSelectedIcon: false,
            ),
          ),
          if (favorites.hasMore) ...[
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(Icons.info_outline_rounded, size: 15, color: scheme.onSurfaceVariant),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '仅搜索已加载的 ${favorites.loadedCount} 首，可加载更多，或在批量保存时全选全部',
                    key: const Key('saver-favorites-search-scope-hint'),
                    style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSelectionList(
    ColorScheme scheme,
    SaverFavoritesController favorites,
  ) {
    final songs = favorites.songs;
    return ListView.separated(
      controller: _scroll,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 16),
      itemCount: songs.length + 1,
      separatorBuilder: (_, index) =>
          index == songs.length - 1 ? const SizedBox.shrink() : const SizedBox(height: 6),
      itemBuilder: (context, index) {
        if (index == songs.length) {
          return _buildFooter(context, scheme, favorites);
        }
        return _buildSelectableTile(scheme, songs[index]);
      },
    );
  }

  /// 收藏列表：按歌手模式下在每位歌手的歌曲前插入分组标题；传给点歌的队列
  /// 始终是当前可见歌曲的扁平顺序（分组模式即各分组依次展开后的顺序）。
  Widget _buildFavoritesList(
    BuildContext context,
    ColorScheme scheme,
    SaverFavoritesController favorites,
    List<Song> visibleSongs,
    List<SaverFavoriteGroup> groups,
  ) {
    final rows = <_FavoritesRow>[];
    if (_groupedByArtist) {
      var index = 0;
      for (final group in groups) {
        rows.add(_FavoritesGroupRow(group));
        for (final song in group.songs) {
          rows.add(_FavoritesSongRow(song, index++));
        }
      }
    } else {
      for (var index = 0; index < visibleSongs.length; index++) {
        rows.add(_FavoritesSongRow(visibleSongs[index], index));
      }
    }
    return ListView.separated(
      controller: _scroll,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 16),
      itemCount: rows.length + 1,
      separatorBuilder: (_, index) =>
          index == rows.length - 1 ? const SizedBox.shrink() : const SizedBox(height: 6),
      itemBuilder: (context, index) {
        if (index == rows.length) {
          return _buildFooter(context, scheme, favorites);
        }
        final row = rows[index];
        if (row is _FavoritesSongRow) {
          return _buildSongTile(scheme, row.song, visibleSongs, row.index);
        }
        return _buildGroupHeader(context, scheme, (row as _FavoritesGroupRow).group);
      },
    );
  }

  Widget _buildGroupHeader(
    BuildContext context,
    ColorScheme scheme,
    SaverFavoriteGroup group,
  ) {
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      key: ValueKey<String>('saver-favorites-group-${group.artist}'),
      padding: const EdgeInsets.fromLTRB(4, 10, 4, 2),
      child: Row(
        children: [
          Icon(Icons.person_rounded, size: 18, color: scheme.primary),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              group.artist,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
            ),
          ),
          const SizedBox(width: 8),
          Container(
            key: ValueKey<String>('saver-favorites-group-count-${group.artist}'),
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 2),
            decoration: BoxDecoration(
              color: scheme.secondaryContainer,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              '${group.count} 首',
              style: textTheme.labelSmall?.copyWith(
                color: scheme.onSecondaryContainer,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNoMatch() {
    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Center(
              child: _FavoritesSearchEmpty(onClear: _clearSearch),
            ),
          ),
        );
      },
    );
  }

  Widget _buildHeader(
    BuildContext context,
    ColorScheme scheme,
    SaverFavoritesController favorites,
  ) {
    final textTheme = Theme.of(context).textTheme;
    final loaded = favorites.loadedCount;
    final total = favorites.totalCount;
    final countText = total > loaded && total > 0 ? '已加载 $loaded / $total 首' : '$loaded 首';
    final name = favorites.playlist?.name ?? '我喜欢';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 8, 4),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(12)),
            child: Icon(Icons.favorite_rounded, size: 21, color: scheme.onPrimaryContainer),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                const SizedBox(height: 1),
                Text(countText, maxLines: 1, overflow: TextOverflow.ellipsis, style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
              ],
            ),
          ),
          if (!_selecting)
            TextButton.icon(
              onPressed: () => _enterSelectingWith(favorites.songs.first),
              icon: const Icon(Icons.checklist_rounded, size: 19),
              label: const Text('批量保存'),
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            ),
          IconButton(
            onPressed: favorites.status == SaverFavoritesStatus.loading ? null : () => unawaited(_refresh()),
            tooltip: '刷新收藏',
            icon: favorites.status == SaverFavoritesStatus.loading
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
    );
  }

  Widget _buildSelectionBar(
    BuildContext context,
    ColorScheme scheme,
    SaverFavoritesController favorites,
  ) {
    final textTheme = Theme.of(context).textTheme;
    final loadedIds = favorites.songs.map((s) => s.id).toList(growable: false);
    final allLoadedSelected =
        loadedIds.isNotEmpty && loadedIds.every(_selectedIds.contains);
    final allAvailableLoaded = !favorites.hasMore && !favorites.loadingMore;
    final canClear = allLoadedSelected && allAvailableLoaded;
    final needsLoad = (favorites.hasMore || favorites.loadingMore) && !_selectingAll;
    final selectLabel = _selectingAll
        ? '加载中…'
        : canClear
            ? '取消全选'
            : needsLoad
                ? '全选全部'
                : '全选';
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 2, 12, 6),
      padding: const EdgeInsets.fromLTRB(6, 4, 8, 4),
      decoration: BoxDecoration(color: scheme.secondaryContainer.withValues(alpha: 0.65), borderRadius: BorderRadius.circular(14)),
      child: Row(
        children: [
          TextButton(
            onPressed: _selectingAll ? null : () => unawaited(_selectAll()),
            child: Text(selectLabel),
          ),
          Expanded(
            child: Text(
              '已选 ${_selectedIds.length} 首',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700),
            ),
          ),
          FilledButton.icon(
            onPressed: _selectedIds.isEmpty || _selectingAll ? null : () => unawaited(_saveSelected()),
            icon: const Icon(Icons.download_rounded, size: 18),
            label: const Text('保存所选'),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              minimumSize: const Size(0, 36),
              visualDensity: VisualDensity.compact,
            ),
          ),
          IconButton(
            onPressed: _selectingAll ? null : _toggleSelecting,
            tooltip: '退出批量选择',
            icon: const Icon(Icons.close_rounded, size: 20),
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }

  Widget _buildSelectableTile(ColorScheme scheme, Song song) {
    final selected = _selectedIds.contains(song.id);
    final textTheme = Theme.of(context).textTheme;
    return Material(
      color: selected ? scheme.secondaryContainer.withValues(alpha: 0.7) : scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _toggleSong(song),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 12, 8),
          child: Row(
            children: [
              Checkbox(
                value: selected,
                onChanged: (_) => _toggleSong(song),
                semanticLabel: '选择 ${song.displayName}',
              ),
              const SizedBox(width: 2),
              SaverSongThumbnail(artworkUri: song.artworkUri, size: 46),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(song.displayName, maxLines: 1, overflow: TextOverflow.ellipsis, style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 2),
                    Text(
                      song.album.trim().isEmpty ? song.artist : '${song.artist} · ${song.album}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSongTile(
    ColorScheme scheme,
    Song song,
    List<Song> queue,
    int index,
  ) {
    final textTheme = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: widget.player,
      builder: (context, _) {
        final isCurrent = widget.player.currentSong?.id == song.id;
        final isPlaying = isCurrent && widget.player.playing;
        final isResolving = isCurrent && widget.player.resolving;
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
              onPressed: () => unawaited(widget.onSave(song)),
              icon: const Icon(Icons.save_alt_rounded, size: 17),
              label: const Text('保存'),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                minimumSize: const Size(0, 38),
                visualDensity: VisualDensity.compact,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
            onTap: () => unawaited(widget.onPlay(song, queue, index)),
            onLongPress: () => _enterSelectingWith(song),
          ),
        );
      },
    );
  }

  Widget _buildFooter(
    BuildContext context,
    ColorScheme scheme,
    SaverFavoritesController favorites,
  ) {
    final textTheme = Theme.of(context).textTheme;
    if (favorites.loadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 18),
        child: Center(child: SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.4))),
      );
    }
    if (favorites.loadMoreError != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Center(
          child: TextButton.icon(
            onPressed: () => unawaited(favorites.loadMore()),
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: Text(favorites.loadMoreError!),
          ),
        ),
      );
    }
    if (favorites.hasMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Center(
          child: OutlinedButton.icon(
            onPressed: () => unawaited(favorites.loadMore()),
            icon: const Icon(Icons.expand_more_rounded, size: 19),
            label: const Text('加载更多收藏'),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Center(
        child: Text(
          '已加载全部 ${favorites.loadedCount} 首收藏',
          style: textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
      ),
    );
  }
}

class _FavoritesMessage extends StatelessWidget {
  const _FavoritesMessage({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.action,
    this.loading = false,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Widget? action;
  final bool loading;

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
              child: loading
                  ? Padding(
                      padding: const EdgeInsets.all(25),
                      child: CircularProgressIndicator(strokeWidth: 2.8, color: scheme.primary),
                    )
                  : Icon(icon, size: 38, color: scheme.primary),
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

sealed class _FavoritesRow {
  const _FavoritesRow();
}

final class _FavoritesGroupRow extends _FavoritesRow {
  const _FavoritesGroupRow(this.group);

  final SaverFavoriteGroup group;
}

final class _FavoritesSongRow extends _FavoritesRow {
  const _FavoritesSongRow(this.song, this.index);

  final Song song;

  /// 目标歌曲在当前可见扁平队列中的索引。
  final int index;
}

/// 搜索无匹配时的空态：说明原因并保留清空搜索入口，可随父级下拉刷新。
class _FavoritesSearchEmpty extends StatelessWidget {
  const _FavoritesSearchEmpty({required this.onClear});

  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 76,
            height: 76,
            decoration: BoxDecoration(
              color: scheme.primaryContainer.withValues(alpha: 0.55),
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.search_off_rounded, size: 38, color: scheme.primary),
          ),
          const SizedBox(height: 18),
          Text(
            '没有匹配的收藏歌曲',
            textAlign: TextAlign.center,
            style: textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 8),
          Text(
            '换一个歌名、歌手或专辑关键词试试',
            textAlign: TextAlign.center,
            style: textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 18),
          FilledButton.tonalIcon(
            key: const Key('saver-favorites-empty-clear'),
            onPressed: onClear,
            icon: const Icon(Icons.close_rounded, size: 18),
            label: const Text('清空搜索'),
          ),
        ],
      ),
    );
  }
}
