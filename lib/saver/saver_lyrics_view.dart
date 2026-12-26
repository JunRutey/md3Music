import 'dart:async';

import 'package:flutter/material.dart';

import '../widgets/apple_lyrics/models/lyric_line.dart';
import 'saver_lyrics.dart';
import 'saver_player.dart';

/// 歌词面板的展示形态。
enum SaverLyricsPanelMode {
  /// 完整同步歌词列表，供全屏歌词页使用。
  full,

  /// 播放页封面下的两行迷你歌词，点按进入全屏歌词。
  mini,
}

/// 封面下迷你歌词的默认高度：当前行 + 下一行。
const double _kSaverMiniLyricsHeight = 76;

/// 保存器播放页的歌词面板（Material 3）。
///
/// 直接嵌入播放页即可：面板会跟随 [player] 的当前歌曲自动调用
/// [SaverLyricsController.load]（切歌时重新加载、无歌曲时清空），并随
/// [player] 的播放位置高亮/滚动当前歌词行。点击任意歌词行默认调用
/// `player.seek(Duration(milliseconds: line.startTime))`，也可用 [onSeek] 覆盖。
///
/// 页面持有 controller 的推荐用法：
/// ```dart
/// final SaverLyricsController _lyrics = SaverLyricsController();
///
/// @override
/// void dispose() {
///   _lyrics.dispose();
///   super.dispose();
/// }
/// ```
/// 然后把 `SaverLyricsPanel(player: player, controller: _lyrics)` 放进播放页布局。
/// 省略 [controller] 时面板会内部创建并自行 dispose。
///
/// 高度：父级给出有界高度（如 `Expanded` / `SizedBox(height: ...)`）时填满约束；
/// 在无界高度（如 `SingleChildScrollView` 的 Column）中使用 [height]；两者都没有
/// 时使用屏幕高度约 36%（180–360）。面板自身始终有确定高度，可直接放进滚动页。
///
/// 视觉：面板本身透明无卡片（交给页面外层容器/渐变背景决定表面），歌词行使用
/// 当前 Theme 的 colorScheme（primary / onSurface / onSurfaceVariant）与
/// textTheme，自动适配保存器的 Material 3 主题。
///
/// 只依赖 [SaverPlayerController] 的公开只读状态（`currentSong`、`position`），
/// 不会触发播放/暂停/切歌，也不会访问旧播放器的 Provider/Theme。
class SaverLyricsPanel extends StatefulWidget {
  const SaverLyricsPanel({
    super.key,
    required this.player,
    this.controller,
    this.onSeek,
    this.height,
    this.mode = SaverLyricsPanelMode.full,
    this.onMiniLyricsTap,
  }) : assert(height == null || height > 0);

  final SaverPlayerController player;

  /// 歌词控制器；页面可持有以便重试/清理。为 null 时面板内部创建并 dispose。
  final SaverLyricsController? controller;

  /// 点击歌词行的跳转回调；默认调用 `player.seek(position)`。
  final ValueChanged<Duration>? onSeek;

  /// 高度约束无界时使用的面板高度；有界时以父级约束为准。
  final double? height;

  /// 展示形态：默认完整歌词列表；[SaverLyricsPanelMode.mini] 为封面下迷你歌词。
  final SaverLyricsPanelMode mode;

  /// 迷你歌词被点按时的回调（通常用于展开全屏歌词）。
  final VoidCallback? onMiniLyricsTap;

  @override
  State<SaverLyricsPanel> createState() => _SaverLyricsPanelState();
}

class _SaverLyricsPanelState extends State<SaverLyricsPanel> {
  SaverLyricsController? _ownedController;
  bool _syncScheduled = false;

  SaverLyricsController get _controller =>
      widget.controller ?? _ownedController!;

  @override
  void initState() {
    super.initState();
    if (widget.controller == null) {
      _ownedController = SaverLyricsController();
    }
    _attachListeners(widget.player, _controller);
    _scheduleSync();
  }

  @override
  void didUpdateWidget(covariant SaverLyricsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool playerChanged = oldWidget.player != widget.player;
    final bool controllerChanged = oldWidget.controller != widget.controller;
    if (!playerChanged && !controllerChanged) return;

    final SaverLyricsController? oldAttachedController =
        oldWidget.controller ?? _ownedController;
    if (oldAttachedController != null) {
      _detachListeners(oldWidget.player, oldAttachedController);
    }
    if (oldWidget.controller == null && widget.controller != null) {
      // 从内部 controller 切换到外部传入：释放内部实例，避免泄漏。
      _ownedController?.dispose();
      _ownedController = null;
    } else if (oldWidget.controller != null && widget.controller == null) {
      // 从外部 controller 切换到内部创建。
      _ownedController = SaverLyricsController();
    }
    _attachListeners(widget.player, _controller);
    _scheduleSync();
  }

  void _attachListeners(
    SaverPlayerController player,
    SaverLyricsController controller,
  ) {
    player.addListener(_onPlayerChanged);
    controller.addListener(_onControllerChanged);
  }

  void _detachListeners(
    SaverPlayerController player,
    SaverLyricsController controller,
  ) {
    player.removeListener(_onPlayerChanged);
    controller.removeListener(_onControllerChanged);
  }

  /// 初始挂载 / 更换 player 或 controller 时延后到帧结束再同步，避免在 build
  /// 阶段触发 controller 通知。
  void _scheduleSync() {
    if (_syncScheduled) return;
    _syncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncScheduled = false;
      if (!mounted) return;
      _syncWithPlayer();
    });
  }

  void _syncWithPlayer() {
    if (!mounted) return;
    final SaverLyricsController controller = _controller;
    final song = widget.player.currentSong;
    if (song == null) {
      if (controller.songId != null ||
          controller.status != SaverLyricsStatus.idle) {
        controller.clear();
      }
      return;
    }
    if (controller.songId != song.id) {
      unawaited(controller.load(song));
    }
  }

  void _onPlayerChanged() {
    if (!mounted) return;
    // 播放位置更新、切歌、暂停都会走到这里；仅在歌曲变化时发起歌词加载。
    _syncWithPlayer();
    setState(() {});
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final SaverLyricsController controller = _controller;
    final song = widget.player.currentSong;
    if (song != null && controller.songId != song.id) {
      // 外部 clear() 后若本面板仍在展示当前歌曲，则自动补载。
      _syncWithPlayer();
    }
    setState(() {});
  }

  @override
  void dispose() {
    _detachListeners(widget.player, _controller);
    final SaverLyricsController? owned = _ownedController;
    _ownedController = null;
    owned?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final SaverPlayerController player = widget.player;
    final SaverLyricsController controller = _controller;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double height = _resolveHeight(context, constraints);
        final Widget content;
        final song = player.currentSong;
        final bool mini = widget.mode == SaverLyricsPanelMode.mini;
        if (song == null) {
          content = _SaverLyricsMessage(
            icon: Icons.lyrics_outlined,
            title: '暂无歌词',
            compact: mini,
          );
        } else if (mini) {
          content = SaverLyricsMiniView(
            controller: controller,
            position: player.position,
            onTap: widget.onMiniLyricsTap,
          );
        } else {
          content = SaverLyricsView(
            controller: controller,
            position: player.position,
            onSeek:
                widget.onSeek ??
                (Duration position) {
                  unawaited(player.seek(position));
                },
          );
        }
        // 面板本身不绘制卡片/背景：播放页通常已放入带圆角与描边的表面容器，
        // 透明底可避免双层边框，也能直接叠在页面渐变背景上保持 MD3 干净观感。
        return SizedBox(
          height: height,
          width: double.infinity,
          child: Material(
            type: MaterialType.transparency,
            child: content,
          ),
        );
      },
    );
  }

  double _resolveHeight(BuildContext context, BoxConstraints constraints) {
    final double? explicit = widget.height;
    final bool bounded =
        constraints.hasBoundedHeight && constraints.maxHeight.isFinite;
    if (explicit != null) {
      return bounded && explicit > constraints.maxHeight
          ? constraints.maxHeight
          : explicit;
    }
    if (widget.mode == SaverLyricsPanelMode.mini) {
      if (bounded && constraints.maxHeight < _kSaverMiniLyricsHeight) {
        return constraints.maxHeight;
      }
      return _kSaverMiniLyricsHeight;
    }
    if (bounded) return constraints.maxHeight;
    final double screenHeight = MediaQuery.sizeOf(context).height;
    return (screenHeight * 0.36).clamp(180.0, 360.0).toDouble();
  }
}

/// 播放页封面下的迷你歌词：左对齐展示当前行（高亮加粗）与下一行（弱化），
/// 尚未唱到第一句时两行都弱化；加载、空态与错误态也以同样的两行高度占位，
/// 不会撑开大卡片或挤动封面与播控。
///
/// 整块区域是一个按钮：点按触发 [onTap] 进入全屏歌词，不在迷你区做逐行跳转。
class SaverLyricsMiniView extends StatelessWidget {
  const SaverLyricsMiniView({
    super.key,
    required this.controller,
    required this.position,
    this.onTap,
    this.padding = const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
  });

  final SaverLyricsController controller;
  final Duration position;
  final VoidCallback? onTap;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: controller,
      builder: (BuildContext context, Widget? _) {
        return Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: const Key('saver-lyrics-preview'),
            onTap: onTap,
            borderRadius: BorderRadius.circular(12),
            child: Semantics(
              button: onTap != null,
              label: '展开全屏歌词',
              child: Padding(
                padding: padding,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: _buildContent(context, scheme, textTheme),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildContent(
    BuildContext context,
    ColorScheme scheme,
    TextTheme textTheme,
  ) {
    switch (controller.status) {
      case SaverLyricsStatus.idle:
      case SaverLyricsStatus.loading:
        return _SaverMiniLyricsSkeleton(color: scheme.onSurface);
      case SaverLyricsStatus.empty:
        return _SaverMiniLyricsMessage(
          title: '暂无歌词',
          subtitle: controller.emptyReason,
          scheme: scheme,
          textTheme: textTheme,
        );
      case SaverLyricsStatus.error:
        return _SaverMiniLyricsMessage(
          title: controller.error ?? SaverLyricsController.networkErrorMessage,
          subtitle: '点按查看并重试',
          scheme: scheme,
          textTheme: textTheme,
        );
      case SaverLyricsStatus.ready:
        final List<LyricLine> lines = controller.lines;
        if (lines.isEmpty) {
          return _SaverMiniLyricsMessage(
            title: '暂无歌词',
            scheme: scheme,
            textTheme: textTheme,
          );
        }
        final int activeIndex = controller.activeIndexFor(position);
        final List<_SaverMiniLyricEntry> entries = <_SaverMiniLyricEntry>[];
        if (activeIndex < 0) {
          // 前奏阶段还没唱到第一句：和椒盐音乐一样先弱化预告前两句。
          for (int index = 0; index < lines.length && index < 2; index++) {
            entries.add(
              _SaverMiniLyricEntry(index: index, active: false),
            );
          }
        } else {
          entries.add(
            _SaverMiniLyricEntry(index: activeIndex, active: true),
          );
          if (activeIndex + 1 < lines.length) {
            entries.add(
              _SaverMiniLyricEntry(index: activeIndex + 1, active: false),
            );
          }
        }
        final TextStyle base =
            textTheme.titleMedium ?? const TextStyle(fontSize: 16);
        final TextStyle activeStyle = base.copyWith(
          fontSize: 17,
          height: 1.32,
          fontWeight: FontWeight.w700,
          color: scheme.onSurface,
        );
        final TextStyle upcomingStyle = base.copyWith(
          fontSize: 17,
          height: 1.32,
          fontWeight: FontWeight.w500,
          color: scheme.onSurface.withValues(alpha: 0.46),
        );
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            for (final _SaverMiniLyricEntry entry in entries)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Text(
                  lines[entry.index].text,
                  key: ValueKey<String>('saver-mini-lyric-${entry.index}'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.left,
                  style: entry.active ? activeStyle : upcomingStyle,
                ),
              ),
          ],
        );
      }
  }
}

class _SaverMiniLyricEntry {
  const _SaverMiniLyricEntry({required this.index, required this.active});

  final int index;
  final bool active;
}

class _SaverMiniLyricsMessage extends StatelessWidget {
  const _SaverMiniLyricsMessage({
    required this.title,
    required this.scheme,
    required this.textTheme,
    this.subtitle,
  });

  final String title;
  final String? subtitle;
  final ColorScheme scheme;
  final TextTheme textTheme;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style:
              (textTheme.titleMedium ?? const TextStyle(fontSize: 16)).copyWith(
                fontSize: 17,
                height: 1.32,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface.withValues(alpha: 0.72),
              ),
        ),
        const SizedBox(height: 3),
        Text(
          subtitle ?? '',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: (textTheme.bodySmall ?? const TextStyle(fontSize: 12)).copyWith(
            fontSize: 12.5,
            color: scheme.onSurface.withValues(alpha: 0.46),
          ),
        ),
      ],
    );
  }
}

class _SaverMiniLyricsSkeleton extends StatelessWidget {
  const _SaverMiniLyricsSkeleton({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: '正在加载歌词',
      child: ExcludeSemantics(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            FractionallySizedBox(
              widthFactor: 0.56,
              alignment: Alignment.centerLeft,
              child: _SaverMiniSkeletonBar(color: color),
            ),
            const SizedBox(height: 12),
            FractionallySizedBox(
              widthFactor: 0.38,
              alignment: Alignment.centerLeft,
              child: _SaverMiniSkeletonBar(color: color),
            ),
          ],
        ),
      ),
    );
  }
}

class _SaverMiniSkeletonBar extends StatelessWidget {
  const _SaverMiniSkeletonBar({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 13,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(13),
      ),
    );
  }
}

/// 纯展示歌词视图：由外部传入 [position] 驱动当前行，不直接依赖播放器。
///
/// 适合已经自行管理状态/动画的页面，也便于在没有平台插件的 widget test 中测试。
/// 一般播放页直接用上方 [SaverLyricsPanel] 即可。
///
/// - [controller]：歌词状态来源；视图会监听它并随状态变化重建。
/// - [position]：当前播放位置，用于高亮并自动居中当前歌词行。
/// - [onSeek]：点击歌词行回调，参数为 `Duration(milliseconds: line.startTime)`；
///   为 null 时歌词行不可点击。
/// - [padding]：歌词内容左右留白。
/// - [scrollDuration] / [scrollCurve]：当前行变化时自动滚动的时长与曲线；
///   切歌/新歌词加载完成时直接定位，不播放跨越全曲的滚动动画。
///
/// 视图自身会保证有确定高度：父级有界时填满，否则退化到屏幕高度约 36%
/// （180–360）；不会出现无限高度。
class SaverLyricsView extends StatefulWidget {
  const SaverLyricsView({
    super.key,
    required this.controller,
    required this.position,
    this.onSeek,
    this.padding = const EdgeInsets.symmetric(horizontal: 24),
    this.scrollDuration = const Duration(milliseconds: 360),
    this.scrollCurve = Curves.easeOutCubic,
  });

  final SaverLyricsController controller;
  final Duration position;
  final ValueChanged<Duration>? onSeek;
  final EdgeInsets padding;
  final Duration scrollDuration;
  final Curve scrollCurve;

  @override
  State<SaverLyricsView> createState() => _SaverLyricsViewState();
}

class _SaverLyricsViewState extends State<SaverLyricsView> {
  final ScrollController _scrollController = ScrollController();
  final GlobalKey _viewportKey = GlobalKey(debugLabel: 'saver-lyrics-viewport');

  List<LyricLine> _lines = const <LyricLine>[];
  List<GlobalKey> _lineKeys = const <GlobalKey>[];
  String? _songId;
  SaverLyricsStatus _status = SaverLyricsStatus.idle;
  int _activeIndex = -1;

  /// 新歌词/切歌后的第一次滚动直接定位到当前行（或顶部），之后才使用动画。
  bool _jumpToActiveOnNextScroll = false;
  bool _scrollScheduled = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    final bool linesChanged = _syncFromController(force: true);
    if (linesChanged) _scheduleScroll();
  }

  @override
  void didUpdateWidget(covariant SaverLyricsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
      final bool linesChanged = _syncFromController(force: true);
      if (linesChanged) _scheduleScroll();
      return;
    }
    if (oldWidget.position != widget.position) {
      final int nextIndex = widget.controller.activeIndexFor(widget.position);
      if (nextIndex != _activeIndex) {
        _activeIndex = nextIndex;
        _scheduleScroll();
      }
    }
  }

  /// 把 controller 的歌词快照同步到本地；返回歌词行/状态是否发生了结构变化。
  bool _syncFromController({required bool force}) {
    final SaverLyricsController controller = widget.controller;
    final List<LyricLine> nextLines = controller.lines;
    final String? nextSongId = controller.songId;
    final SaverLyricsStatus nextStatus = controller.status;
    final bool changed =
        force ||
        !identical(nextLines, _lines) ||
        nextSongId != _songId ||
        nextStatus != _status;
    _songId = nextSongId;
    _status = nextStatus;
    if (!changed) return false;
    _lines = nextLines;
    _lineKeys = List<GlobalKey>.generate(
      nextLines.length,
      (int index) => GlobalKey(debugLabel: 'saver-lyric-$index'),
    );
    _activeIndex = controller.activeIndexFor(widget.position);
    _jumpToActiveOnNextScroll = true;
    return true;
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final bool linesChanged = _syncFromController(force: false);
    setState(() {});
    if (linesChanged) _scheduleScroll();
  }

  void _scheduleScroll() {
    if (_scrollScheduled) return;
    _scrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      if (!mounted) return;
      _scrollToActive();
    });
  }

  /// 只滚动本视图自己的 ScrollController，不调用 [Scrollable.ensureVisible]，
  /// 避免连带滚动播放页外层的滚动容器。歌词全部构建在 Column 中，离屏行也有
  /// RenderBox，可精确计算它相对视口中心的偏移量。
  void _scrollToActive() {
    if (!mounted || !_scrollController.hasClients) return;
    final ScrollPosition position = _scrollController.position;
    final RenderBox? viewportBox =
        _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (viewportBox == null || !viewportBox.hasSize) return;

    final bool animate = !_jumpToActiveOnNextScroll;
    final double viewportTop = viewportBox.localToGlobal(Offset.zero).dy;
    final double viewportHeight = viewportBox.size.height;
    final int index = _activeIndex;

    double target;
    if (index < 0) {
      // 尚未唱到第一句：回到顶部。
      target = position.minScrollExtent;
    } else if (index >= _lines.length || index >= _lineKeys.length) {
      return;
    } else {
      final RenderObject? rowObject = _lineKeys[index]
          .currentContext
          ?.findRenderObject();
      if (rowObject is! RenderBox || !rowObject.hasSize) return;
      final double rowTop = rowObject.localToGlobal(Offset.zero).dy;
      final double rowHeight = rowObject.size.height;
      if (rowHeight >= viewportHeight) {
        // 超高行以顶部对齐，保证开头可见。
        target = position.pixels + (rowTop - viewportTop);
      } else {
        final double rowCenter = rowTop + rowHeight / 2;
        final double viewportCenter = viewportTop + viewportHeight / 2;
        target = position.pixels + (rowCenter - viewportCenter);
      }
    }

    final double clamped = target
        .clamp(position.minScrollExtent, position.maxScrollExtent)
        .toDouble();
    _jumpToActiveOnNextScroll = false;
    if ((clamped - position.pixels).abs() < 0.5) return;
    if (animate && widget.scrollDuration > Duration.zero) {
      unawaited(
        _scrollController.animateTo(
          clamped,
          duration: widget.scrollDuration,
          curve: widget.scrollCurve,
        ),
      );
    } else {
      _scrollController.jumpTo(clamped);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final SaverLyricsController controller = widget.controller;
    final SaverLyricsStatus status = controller.status;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool bounded =
            constraints.hasBoundedHeight && constraints.maxHeight.isFinite;
        final double height;
        if (bounded) {
          height = constraints.maxHeight;
        } else {
          final double screenHeight = MediaQuery.sizeOf(context).height;
          height = (screenHeight * 0.36).clamp(180.0, 360.0).toDouble();
        }
        return SizedBox(
          height: height,
          width: double.infinity,
          child: _buildContent(context, controller, status, height),
        );
      },
    );
  }

  Widget _buildContent(
    BuildContext context,
    SaverLyricsController controller,
    SaverLyricsStatus status,
    double height,
  ) {
    switch (status) {
      case SaverLyricsStatus.idle:
      case SaverLyricsStatus.loading:
        return const _SaverLyricsSkeleton();
      case SaverLyricsStatus.empty:
        return _SaverLyricsMessage(
          icon: Icons.lyrics_outlined,
          title: '暂无歌词',
          subtitle: controller.emptyReason,
        );
      case SaverLyricsStatus.error:
        return _SaverLyricsMessage(
          icon: Icons.cloud_off_rounded,
          title: controller.error ?? SaverLyricsController.networkErrorMessage,
          action: FilledButton.tonalIcon(
            onPressed: () {
              unawaited(controller.retry());
            },
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('重试'),
          ),
        );
      case SaverLyricsStatus.ready:
        if (_lines.isEmpty) {
          return const _SaverLyricsMessage(
            icon: Icons.lyrics_outlined,
            title: '暂无歌词',
          );
        }
        return _buildLyricsList(context, height);
    }
  }

  Widget _buildLyricsList(BuildContext context, double height) {
    final EdgeInsets contentPadding = widget.padding;
    // 上下留白让首句/末句也能滚动到视口中央，同时保证短歌词列表仍有滚动空间。
    final double verticalInset = (height * 0.42)
        .clamp(24.0, 240.0)
        .toDouble();
    final List<LyricLine> lines = _lines;
    final int activeIndex = _activeIndex < lines.length ? _activeIndex : -1;
    return SingleChildScrollView(
      key: _viewportKey,
      controller: _scrollController,
      padding: EdgeInsets.fromLTRB(
        contentPadding.left,
        verticalInset + contentPadding.top,
        contentPadding.right,
        verticalInset + contentPadding.bottom,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (int index = 0; index < lines.length; index++)
            _SaverLyricRow(
              key: _lineKeys[index],
              line: lines[index],
              index: index,
              isActive: index == activeIndex,
              distance: activeIndex < 0 ? 0 : (index - activeIndex).abs(),
              onTap: widget.onSeek == null
                  ? null
                  : () => widget.onSeek!(
                      Duration(milliseconds: lines[index].startTime),
                    ),
            ),
        ],
      ),
    );
  }
}

bool _hasVisibleText(String? text) {
  if (text == null) return false;
  return text.replaceAll('\u00A0', ' ').trim().isNotEmpty;
}

double _inactiveOpacity(int distance) {
  switch (distance) {
    case 0:
      return 0.68;
    case 1:
      return 0.62;
    case 2:
      return 0.45;
    default:
      return 0.32;
  }
}

class _SaverLyricRow extends StatelessWidget {
  const _SaverLyricRow({
    super.key,
    required this.line,
    required this.index,
    required this.isActive,
    required this.distance,
    required this.onTap,
  });

  final LyricLine line;
  final int index;
  final bool isActive;
  final int distance;
  final VoidCallback? onTap;

  /// 副行优先显示翻译；没有翻译时降级显示整行罗马音/音译。
  String? _secondaryText() {
    final String? translation = line.translation;
    if (_hasVisibleText(translation)) return translation!.trim();
    final String? roma = line.roma;
    if (_hasVisibleText(roma)) return roma!.trim();
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    final double opacity = isActive ? 1.0 : _inactiveOpacity(distance);
    final TextStyle baseStyle =
        textTheme.titleMedium ?? const TextStyle(fontSize: 16);
    final TextStyle activeStyle =
        (textTheme.titleLarge ?? const TextStyle(fontSize: 22)).copyWith(
          color: scheme.primary,
          fontWeight: FontWeight.w800,
          height: 1.3,
        );
    final TextStyle inactiveStyle = baseStyle.copyWith(
      color: scheme.onSurface.withValues(alpha: opacity),
      fontWeight: FontWeight.w500,
      height: 1.4,
    );
    final TextStyle secondaryStyle =
        (textTheme.bodyMedium ?? const TextStyle(fontSize: 14)).copyWith(
          color: isActive
              ? scheme.onSurface.withValues(alpha: 0.86)
              : scheme.onSurfaceVariant.withValues(alpha: opacity * 0.9),
          fontSize: 13.5,
          height: 1.35,
          fontWeight: isActive ? FontWeight.w600 : FontWeight.w400,
        );
    final String? secondary = _secondaryText();
    return Semantics(
      button: onTap != null,
      selected: isActive,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: ValueKey<String>('saver-lyric-line-$index'),
          onTap: onTap,
          borderRadius: BorderRadius.circular(18),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(
                  line.text,
                  textAlign: TextAlign.center,
                  maxLines: isActive ? 4 : 3,
                  overflow: TextOverflow.ellipsis,
                  style: isActive ? activeStyle : inactiveStyle,
                ),
                if (secondary != null) ...<Widget>[
                  const SizedBox(height: 4),
                  Text(
                    secondary,
                    textAlign: TextAlign.center,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: secondaryStyle,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SaverLyricsMessage extends StatelessWidget {
  const _SaverLyricsMessage({
    required this.icon,
    required this.title,
    this.subtitle,
    this.action,
    this.compact = false,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? action;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    if (compact) {
      return Align(
        alignment: Alignment.centerLeft,
        child: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style:
              (textTheme.titleMedium ?? const TextStyle(fontSize: 16)).copyWith(
                fontSize: 17,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface.withValues(alpha: 0.72),
              ),
        ),
      );
    }
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              icon,
              size: 34,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.72),
            ),
            const SizedBox(height: 10),
            Text(
              title,
              textAlign: TextAlign.center,
              style:
                  (textTheme.titleMedium ?? const TextStyle(fontSize: 16))
                      .copyWith(
                        color: scheme.onSurface,
                        fontWeight: FontWeight.w700,
                      ),
            ),
            if (subtitle != null) ...<Widget>[
              const SizedBox(height: 6),
              Text(
                subtitle!,
                textAlign: TextAlign.center,
                style:
                    (textTheme.bodySmall ?? const TextStyle(fontSize: 12))
                        .copyWith(color: scheme.onSurfaceVariant, height: 1.4),
              ),
            ],
            if (action != null) ...<Widget>[
              const SizedBox(height: 16),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}

/// 静态骨架占位（无动画），加载态不会留下持续运行的 Ticker，便于测试稳定。
class _SaverLyricsSkeleton extends StatelessWidget {
  const _SaverLyricsSkeleton();

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final Color barColor = scheme.onSurface.withValues(alpha: 0.09);
    return Semantics(
      label: '正在加载歌词',
      child: ExcludeSemantics(
        child: Center(
          child: SingleChildScrollView(
            physics: const NeverScrollableScrollPhysics(),
            padding: const EdgeInsets.symmetric(horizontal: 36, vertical: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                _SkeletonBar(widthFactor: 0.66, height: 14, color: barColor),
                const SizedBox(height: 16),
                _SkeletonBar(widthFactor: 0.88, height: 18, color: barColor),
                const SizedBox(height: 16),
                _SkeletonBar(widthFactor: 0.56, height: 14, color: barColor),
                const SizedBox(height: 16),
                _SkeletonBar(widthFactor: 0.78, height: 14, color: barColor),
                const SizedBox(height: 16),
                _SkeletonBar(widthFactor: 0.44, height: 14, color: barColor),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SkeletonBar extends StatelessWidget {
  const _SkeletonBar({
    required this.widthFactor,
    required this.height,
    required this.color,
  });

  final double widthFactor;
  final double height;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return FractionallySizedBox(
      widthFactor: widthFactor,
      child: Container(
        height: height,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(height),
        ),
      ),
    );
  }
}
