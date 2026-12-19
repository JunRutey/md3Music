import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/models/song.dart';
import '../services/kugou_api/kugou_api_client.dart';
import '../services/kugou_api/kugou_models.dart';
import '../utils/playlist_write_payload.dart';

typedef SaverFavoritePlaylistResolver = Future<KugouPlaylistBrief?> Function();
typedef SaverFavoritePageFetcher =
    Future<KugouPlaylistSongs?> Function(
      String listId,
      int page,
      int pageSize,
    );
typedef SaverFavoriteAddAction =
    Future<bool> Function(String listId, Song song);
typedef SaverFavoriteRemoveAction =
    Future<bool> Function(String listId, Song song);

class SaverFavoritesException implements Exception {
  const SaverFavoritesException(this.message);
  final String message;

  @override
  String toString() => 'SaverFavoritesException: $message';
}

/// 从 `/user/playlist` 的响应里找出账号的默认喜欢歌单。
///
/// 兼容两层结构（`data.info` / `data.list`）及多页合并后的结果；优先认
/// `is_def == 2`，其次认酷狗默认名称「我喜欢」「默认收藏」。返回原始
/// [KugouPlaylistBrief]，其 `listId` 用于后续分页取歌。
KugouPlaylistBrief? findSaverFavoritePlaylist(Map<String, dynamic>? result) {
  if (result == null) return null;
  final data = result['data'];
  final List<dynamic> rows;
  if (data is List) {
    rows = data;
  } else if (data is Map) {
    final raw = data['info'] ?? data['list'] ?? data['data'];
    rows = raw is List ? raw : const [];
  } else {
    rows = const [];
  }
  KugouPlaylistBrief? byName;
  for (final row in rows) {
    if (row is! Map) continue;
    final map = Map<String, dynamic>.from(row);
    final name = (map['name'] ?? map['specialname'] ?? '').toString().trim();
    final isDef = int.tryParse('${map['is_def'] ?? ''}') ?? 0;
    final brief = KugouPlaylistBrief.fromJson(map);
    if (isDef == 2) return brief;
    if (byName == null &&
        (name == '我喜欢' ||
            name == '默认收藏' ||
            name == '我喜欢的音乐' ||
            name == '默认收藏夹')) {
      byName = brief;
    }
  }
  return byName;
}

/// 账号收藏（云端「我喜欢」）控制器。
///
/// 只读酷狗账号：先解析默认收藏歌单，再按页拉取歌曲。收藏数可能很多，
/// 因此首屏只取一页，其余在滚动到底或显式 `loadAll()` 时继续，不会把
/// 全部请求压在进入页面的那一刻。切账号/退出时用代次号丢弃在途响应。
class SaverFavoritesController extends ChangeNotifier {
  SaverFavoritesController({
    KugouApiClient? api,
    SaverFavoritePlaylistResolver? resolvePlaylist,
    SaverFavoritePageFetcher? fetchPage,
    SaverFavoriteAddAction? addFavorite,
    SaverFavoriteRemoveAction? removeFavorite,
    this.pageSize = 100,
    this.maxPages = 1000,
  }) : assert(pageSize > 0),
       _api = api ?? KugouApiClient(),
       _resolveOverride = resolvePlaylist,
       _fetchOverride = fetchPage,
       _addOverride = addFavorite,
       _removeOverride = removeFavorite;

  final KugouApiClient _api;
  final SaverFavoritePlaylistResolver? _resolveOverride;
  final SaverFavoritePageFetcher? _fetchOverride;
  final SaverFavoriteAddAction? _addOverride;
  final SaverFavoriteRemoveAction? _removeOverride;
  final int pageSize;
  final int maxPages;

  SaverFavoritesStatus _status = SaverFavoritesStatus.idle;
  final List<Song> _songs = <Song>[];
  final Set<String> _songIds = <String>{};
  final Map<String, bool> _favoriteOverrides = <String, bool>{};
  final Set<String> _favoriteUpdating = <String>{};
  KugouPlaylistBrief? _playlist;
  String? _error;
  String? _favoriteError;
  String? _loadMoreError;
  bool _loadingMore = false;
  bool _hasMore = false;
  bool _disposed = false;
  int _generation = 0;
  int _favoriteEpoch = 0;
  int _nextPage = 1;
  int _totalCount = 0;
  int _serverTotal = 0;
  String _resolvedListId = '';
  bool _usingGlobalFallback = false;

  SaverFavoritesStatus get status => _status;
  List<Song> get songs => List<Song>.unmodifiable(_songs);
  KugouPlaylistBrief? get playlist => _playlist;
  String? get error => _error;
  String? get loadMoreError => _loadMoreError;
  bool get loadingMore => _loadingMore;
  bool get hasMore => _hasMore;
  int get totalCount => _totalCount;
  int get loadedCount => _songs.length;
  String? get favoriteError => _favoriteError;

  /// 当前歌曲是否已在「我喜欢」。已加载的云端收藏与本次会话刚写入的状态合并判断。
  bool isFavorite(String songId) {
    final override = _favoriteOverrides[songId];
    if (override != null) return override;
    return _songIds.contains(songId);
  }

  bool isFavoriteUpdating(String songId) =>
      _favoriteUpdating.contains(songId);

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<KugouPlaylistBrief?> _resolvePlaylist() {
    final override = _resolveOverride;
    if (override != null) return override();
    return _resolveDefaultPlaylist();
  }

  Future<KugouPlaylistBrief?> _resolveDefaultPlaylist() async {
    final result = await _api.getAllUserPlaylists(noCache: true);
    if (result == null) {
      throw const SaverFavoritesException('读取账号歌单失败，请检查登录状态或网络后重试');
    }
    return findSaverFavoritePlaylist(result);
  }

  Future<KugouPlaylistSongs?> _fetchPage(
    String listId,
    int page,
    int size,
  ) {
    final override = _fetchOverride;
    if (override != null) return override(listId, page, size);
    if (_usingGlobalFallback) {
      return _api.getPlaylistSongs(
        listId,
        page: page,
        pagesize: size,
        noCache: true,
      );
    }
    return _api.getPlaylistSongsByListid(
      listid: listId,
      page: page,
      pagesize: size,
      noCache: true,
    );
  }

  /// 清空当前账号的收藏视图并作废在途请求。
  void clear() {
    _generation++;
    _favoriteEpoch++;
    _status = SaverFavoritesStatus.idle;
    _songs.clear();
    _songIds.clear();
    _favoriteOverrides.clear();
    _favoriteUpdating.clear();
    _playlist = null;
    _error = null;
    _favoriteError = null;
    _loadMoreError = null;
    _loadingMore = false;
    _hasMore = false;
    _nextPage = 1;
    _totalCount = 0;
    _serverTotal = 0;
    _resolvedListId = '';
    _usingGlobalFallback = false;
    _notify();
  }

  /// 进入收藏页时调用：未加载过或上次失败才发起请求。
  Future<void> ensureLoaded() {
    if (_status == SaverFavoritesStatus.ready ||
        _status == SaverFavoritesStatus.loading) {
      return Future<void>.value();
    }
    return refresh();
  }

  /// 强制从云端重新读取收藏；下拉刷新/登录后调用。
  Future<void> refresh() => _loadFirstPage();

  Future<void> _loadFirstPage() async {
    final generation = ++_generation;
    _status = SaverFavoritesStatus.loading;
    _error = null;
    _favoriteError = null;
    _loadMoreError = null;
    _songs.clear();
    _songIds.clear();
    _playlist = null;
    _loadingMore = false;
    _hasMore = false;
    _nextPage = 1;
    _totalCount = 0;
    _serverTotal = 0;
    _resolvedListId = '';
    _usingGlobalFallback = false;
    _notify();

    try {
      final playlist = await _resolvePlaylist();
      if (_isStale(generation)) return;
      if (playlist == null) {
        throw const SaverFavoritesException('未找到账号的「我喜欢」收藏歌单');
      }
      final listId = playlist.listId.isNotEmpty
          ? playlist.listId
          : (playlist.globalCollectionId ?? '');
      if (listId.isEmpty) {
        throw const SaverFavoritesException('收藏歌单缺少可用标识，无法读取歌曲');
      }
      _resolvedListId = listId;
      _usingGlobalFallback = playlist.listId.isEmpty;
      final page = await _fetchPage(listId, 1, pageSize);
      if (_isStale(generation)) return;
      if (page == null) {
        throw const SaverFavoritesException('读取收藏歌曲失败，请检查登录状态或网络后重试');
      }
      _playlist = playlist;
      _append(page.songs);
      _serverTotal = page.total > 0 ? page.total : 0;
      _totalCount = _serverTotal > 0
          ? _serverTotal
          : (playlist.songCount > 0 ? playlist.songCount : _songs.length);
      _nextPage = 2;
      _hasMore = _computeHasMore(
        rawCount: page.songs.length,
        addedCount: _songs.length,
      );
      if (!_hasMore) _totalCount = _songs.length;
      _status = SaverFavoritesStatus.ready;
    } catch (e) {
      if (_isStale(generation)) return;
      debugPrint('[SaverFavorites] 加载收藏失败: $e');
      _status = SaverFavoritesStatus.error;
      _error = e is SaverFavoritesException
          ? e.message
          : '加载账号收藏失败，请检查网络后重试';
    } finally {
      if (!_isStale(generation)) _notify();
    }
  }

  bool _computeHasMore({required int rawCount, required int addedCount}) {
    if (rawCount < pageSize || rawCount <= 0) return false;
    if (addedCount <= 0) return false;
    if (_nextPage > maxPages) return false;
    if (_serverTotal > 0 && _songs.length >= _serverTotal) return false;
    return true;
  }

  void _append(List<KugouSongDetail> incoming) {
    for (final detail in incoming) {
      final song = detail.toSong();
      if (song.id.isEmpty) continue;
      if (_songIds.add(song.id)) {
        _songs.add(song);
        if (_favoriteOverrides[song.id] == true) {
          _favoriteOverrides.remove(song.id);
        }
      }
    }
  }

  bool _isStale(int generation) => _disposed || generation != _generation;

  /// 追加下一页；滚动到底或批量全选前调用。失败只影响本页，可再次调用重试。
  Future<void> loadMore() async {
    if (_status != SaverFavoritesStatus.ready ||
        _loadingMore ||
        !_hasMore ||
        _disposed) {
      return;
    }
    final generation = _generation;
    final listId = _resolvedListId;
    if (listId.isEmpty) return;
    final pageNumber = _nextPage;
    _loadingMore = true;
    _loadMoreError = null;
    _notify();
    try {
      final page = await _fetchPage(listId, pageNumber, pageSize);
      if (_isStale(generation)) return;
      if (page == null) {
        _loadMoreError = '加载更多收藏失败，点击重试';
        return;
      }
      final before = _songs.length;
      _append(page.songs);
      final added = _songs.length - before;
      if (page.total > 0) {
        _serverTotal = page.total;
        _totalCount = _serverTotal;
      }
      if (_totalCount > 0 && _songs.length > _totalCount) {
        _totalCount = _songs.length;
      }
      _nextPage = pageNumber + 1;
      if (added <= 0) {
        _hasMore = false;
      } else {
        _hasMore = _computeHasMore(
          rawCount: page.songs.length,
          addedCount: added,
        );
      }
      if (!_hasMore) _totalCount = _songs.length;
    } catch (e) {
      if (_isStale(generation)) return;
      debugPrint('[SaverFavorites] 加载更多收藏失败: $e');
      _loadMoreError = '加载更多收藏失败，点击重试';
    } finally {
      if (!_isStale(generation)) {
        _loadingMore = false;
        _notify();
      }
    }
  }

  /// 把剩余页全部拉完（批量全选前使用）；失败时保留已加载部分并设置错误。
  Future<void> loadAll() async {
    if (_status == SaverFavoritesStatus.idle ||
        _status == SaverFavoritesStatus.error) {
      await refresh();
    }
    if (_status != SaverFavoritesStatus.ready) return;
    while (_hasMore && !_disposed) {
      await loadMore();
      if (_loadMoreError != null || !_hasMore) break;
    }
  }

  static bool _isFavoriteWriteOk(Map<String, dynamic>? response) {
    if (response == null) return false;
    final status = response['status'];
    if (status != null) return '$status' == '1';
    final errorCode = response['error_code'];
    return errorCode == null || '$errorCode' == '0';
  }

  Future<String> _favoriteListIdForWrite() async {
    if (_resolvedListId.isNotEmpty) return _resolvedListId;
    final playlist = await _resolvePlaylist();
    if (playlist == null) return '';
    final listId = playlist.listId.isNotEmpty
        ? playlist.listId
        : (playlist.globalCollectionId ?? '');
    if (listId.isEmpty) return '';
    _resolvedListId = listId;
    _usingGlobalFallback = playlist.listId.isEmpty;
    _playlist ??= playlist;
    return listId;
  }

  Future<bool> _addFavoriteApi(String listId, Song song) async {
    final override = _addOverride;
    if (override != null) return override(listId, song);
    final response = await _api.addPlaylistTracks(
      listId,
      buildTrackAddData(song),
    );
    return _isFavoriteWriteOk(response);
  }

  int? _matchRecordFileId(List<KugouSongDetail> songs, String hash) {
    for (final detail in songs) {
      if (detail.hash == hash &&
          detail.fileId != null &&
          detail.fileId! > 0) {
        return detail.fileId;
      }
    }
    return null;
  }

  /// 删除接口只认歌单记录 fileid，不能直接传歌曲 hash。
  Future<String> _resolveRecordFileId(String listId, Song song) async {
    if (song.fileId != null && song.fileId! > 0) {
      return song.fileId.toString();
    }
    try {
      const lookupPageSize = 200;
      final first = await _api.getPlaylistSongsByListid(
        listid: listId,
        page: 1,
        pagesize: lookupPageSize,
        noCache: true,
      );
      if (first != null) {
        final hit = _matchRecordFileId(first.songs, song.id);
        if (hit != null) return hit.toString();
        final lastPage = (first.total + lookupPageSize - 1) ~/ lookupPageSize;
        if (lastPage > 1) {
          final last = await _api.getPlaylistSongsByListid(
            listid: listId,
            page: lastPage,
            pagesize: lookupPageSize,
            noCache: true,
          );
          final tailHit = _matchRecordFileId(
            last?.songs ?? const <KugouSongDetail>[],
            song.id,
          );
          if (tailHit != null) return tailHit.toString();
        }
      }
    } catch (e) {
      debugPrint('[SaverFavorites] 反查收藏记录 fileid 失败: $e');
    }
    return song.id;
  }

  Future<bool> _removeFavoriteApi(String listId, Song song) async {
    final override = _removeOverride;
    if (override != null) return override(listId, song);
    final fileId = await _resolveRecordFileId(listId, song);
    final response = await _api.deletePlaylistTracks(listId, fileId);
    return _isFavoriteWriteOk(response);
  }

  void _applyFavoriteToggle(Song song, bool favorite) {
    if (favorite) {
      _favoriteOverrides[song.id] = true;
      if (_status == SaverFavoritesStatus.ready &&
          _songIds.add(song.id)) {
        _songs.add(song);
        _favoriteOverrides.remove(song.id);
        if (_totalCount > 0) _totalCount++;
        if (_serverTotal > 0) _serverTotal++;
        if (!_hasMore) _totalCount = _songs.length;
      }
      return;
    }
    _favoriteOverrides[song.id] = false;
    if (_songIds.remove(song.id)) {
      _songs.removeWhere((item) => item.id == song.id);
      if (_totalCount > 0) _totalCount--;
      if (_serverTotal > 0) _serverTotal--;
      if (!_hasMore) _totalCount = _songs.length;
    }
  }

  /// 红心按钮：把当前歌曲写入或移出账号「我喜欢」；失败回滚并给出可读错误。
  Future<bool> toggleFavorite(Song song) async {
    if (!song.supportsLibraryWrite) {
      _favoriteError = '云盘或本地歌曲不支持写入账号收藏';
      _notify();
      return false;
    }
    if (_favoriteUpdating.contains(song.id)) return false;
    final wasFavorite = isFavorite(song.id);
    final favoriteEpoch = _favoriteEpoch;
    _favoriteUpdating.add(song.id);
    _favoriteError = null;
    _notify();
    try {
      final listId = await _favoriteListIdForWrite();
      if (listId.isEmpty) {
        throw const SaverFavoritesException('未找到账号的「我喜欢」歌单');
      }
      final ok = wasFavorite
          ? await _removeFavoriteApi(listId, song)
          : await _addFavoriteApi(listId, song);
      if (!ok) {
        _favoriteError = wasFavorite ? '取消收藏未生效，请稍后重试' : '收藏未生效，请稍后重试';
        return false;
      }
      if (_disposed || favoriteEpoch != _favoriteEpoch) return false;
      _applyFavoriteToggle(song, !wasFavorite);
      return true;
    } on SaverFavoritesException catch (e) {
      _favoriteError = e.message;
      return false;
    } catch (e) {
      debugPrint('[SaverFavorites] 收藏操作失败: $e');
      _favoriteError = '收藏操作失败，请检查网络后重试';
      return false;
    } finally {
      _favoriteUpdating.remove(song.id);
      _notify();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    super.dispose();
  }
}

enum SaverFavoritesStatus { idle, loading, ready, error }
