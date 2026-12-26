import 'dart:async';

import 'package:flutter/material.dart';

import '../services/kugou_api/kugou_models.dart';
import '../services/kugou_api/kugou_identity.dart';
import 'saver_account_stats.dart';

/// 保存器账号面板里的「账号数据」模块。
///
/// 只展示 [controller] 的绑定/加载/结果状态；不在 build 中发请求，也不持有
/// 或释放 controller（由调用方创建、在 auth 变化时调用 `syncFromAuth`，并在
/// 释放页面时 `dispose`）。未登录时渲染为空，便于直接放进可滚动的底部面板。
class SaverAccountStatsView extends StatelessWidget {
  const SaverAccountStatsView({
    super.key,
    required this.controller,
    this.compact = false,
  });

  final SaverAccountStatsController controller;

  /// 紧凑模式：缩小卡片内边距与间距，适合底部账号面板。
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        if (!controller.bound) return const SizedBox.shrink();
        final scheme = Theme.of(context).colorScheme;
        final textTheme = Theme.of(context).textTheme;
        final grade = controller.grade;
        final vip = controller.vip;
        final hasData = grade != null || vip != null;
        final padding = compact ? 12.0 : 14.0;
        final gap = compact ? 8.0 : 10.0;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildHeader(scheme, textTheme),
            if (controller.loading) ...[
              const SizedBox(height: 2),
              ClipRRect(
                borderRadius: BorderRadius.circular(99),
                child: const LinearProgressIndicator(
                  key: Key('saver-account-stats-loading'),
                  minHeight: 3,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '正在同步账号数据…',
                style: textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
            if (hasData) ...[
              SizedBox(height: gap),
              if (grade != null) ...[
                _buildGradeCard(grade, scheme, textTheme, padding),
                SizedBox(height: gap),
                _buildDurationCard(grade, scheme, textTheme, padding),
              ],
              if (grade != null && vip != null) SizedBox(height: gap),
              if (vip != null)
                _buildVipCard(
                  vip,
                  scheme,
                  textTheme,
                  padding,
                  controller.identity,
                ),
            ],
            if (controller.error != null) ...[
              SizedBox(height: gap),
              _buildErrorBar(scheme, textTheme),
            ],
            if (!controller.loading &&
                controller.loaded &&
                !hasData &&
                controller.error == null) ...[
              SizedBox(height: gap),
              Text(
                saverStatsNoDataText,
                style: textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _buildHeader(ColorScheme scheme, TextTheme textTheme) {
    final loading = controller.loading;
    return Row(
      children: [
        Expanded(
          child: Text(
            '账号数据',
            style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
          ),
        ),
        TextButton.icon(
          key: const Key('saver-account-stats-refresh'),
          onPressed: loading ? null : () => unawaited(controller.refresh()),
          icon: const Icon(Icons.refresh_rounded, size: 16),
          label: const Text('刷新'),
          style: TextButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            minimumSize: const Size(0, 32),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            visualDensity: VisualDensity.compact,
            foregroundColor: scheme.primary,
          ),
        ),
      ],
    );
  }

  Widget _buildGradeCard(
    KugouGradeInfo grade,
    ColorScheme scheme,
    TextTheme textTheme,
    double padding,
  ) {
    final progress = saverGradeProgress(
      grade.pCurrentPoint,
      grade.pNextGradePoint,
    );
    final hasLevel = grade.pGrade != null;
    return Container(
      key: const Key('saver-account-grade'),
      padding: EdgeInsets.all(padding),
      decoration: _saverStatsCardDecoration(scheme),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _StatsIconBadge(
                icon: Icons.equalizer_rounded,
                background: scheme.surfaceContainerHigh,
                foreground: scheme.primary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '听歌等级',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  saverGradeLevelText(grade),
                  key: const Key('saver-account-grade-level'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: hasLevel ? scheme.primary : scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: LinearProgressIndicator(
              key: const Key('saver-account-grade-progress'),
              value: progress,
              minHeight: 6,
              backgroundColor: scheme.surfaceContainerHighest,
              color: scheme.primary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            saverGradePointsText(grade),
            style: textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDurationCard(
    KugouGradeInfo grade,
    ColorScheme scheme,
    TextTheme textTheme,
    double padding,
  ) {
    return Container(
      key: const Key('saver-account-duration'),
      padding: EdgeInsets.all(padding),
      decoration: _saverStatsCardDecoration(scheme),
      child: Row(
        children: [
          _StatsIconBadge(
            icon: Icons.schedule_rounded,
            background: scheme.surfaceContainerHigh,
            foreground: scheme.primary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '累计听歌时长',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  saverFormatListenDuration(
                    saverGradeDurationSeconds(grade),
                  ),
                  key: const Key('saver-account-duration-value'),
                  style: textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildVipCard(
    KugouUserVipDetail vip,
    ColorScheme scheme,
    TextTheme textTheme,
    double padding,
    KugouIdentity identity,
  ) {
    final rows = saverMembershipRows(vip, identity: identity);
    final hasLevel = (vip.vipLevel ?? 0) > 0;
    return Container(
      key: const Key('saver-account-vip'),
      padding: EdgeInsets.all(padding),
      decoration: _saverStatsCardDecoration(scheme),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '会员等级',
                  style: textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  saverMembershipLevelText(vip),
                  key: const Key('saver-account-vip-level'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: hasLevel
                        ? scheme.primary
                        : scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            _buildMembershipRow(rows[i], scheme, textTheme),
          ],
        ],
      ),
    );
  }

  Widget _buildMembershipRow(
    SaverMembershipRow row,
    ColorScheme scheme,
    TextTheme textTheme,
  ) {
    final isTvip = row.productType == 'tvip';
    final isStandard = row.productType == 'standard';
    final active = row.active;
    final badgeBackground = active
        ? (isTvip ? scheme.secondaryContainer : scheme.primaryContainer)
        : scheme.surfaceContainerHighest;
    final badgeForeground = active
        ? (isTvip ? scheme.onSecondaryContainer : scheme.onPrimaryContainer)
        : scheme.onSurfaceVariant;
    return Row(
      key: Key('saver-account-vip-${row.productType}'),
      children: [
        _StatsIconBadge(
          icon: isStandard
              ? Icons.verified_rounded
              : isTvip
              ? Icons.headphones_rounded
              : Icons.workspace_premium_rounded,
          background: badgeBackground,
          foreground: badgeForeground,
        ),
        const SizedBox(width: 10),
        Expanded(
          flex: 5,
          child: Text(
            row.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textTheme.labelLarge?.copyWith(
              fontWeight: FontWeight.w700,
              color: active ? scheme.onSurface : scheme.onSurfaceVariant,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          flex: 6,
          child: Text(
            row.status,
            textAlign: TextAlign.right,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textTheme.bodySmall?.copyWith(
              color: active ? scheme.onSurfaceVariant : scheme.outline,
              fontWeight: active ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildErrorBar(ColorScheme scheme, TextTheme textTheme) {
    return Container(
      key: const Key('saver-account-stats-error'),
      padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
      decoration: BoxDecoration(
        color: scheme.errorContainer.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, size: 18, color: scheme.error),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              controller.error ?? '',
              style: textTheme.bodySmall?.copyWith(
                color: scheme.error,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 4),
          TextButton(
            key: const Key('saver-account-stats-retry'),
            onPressed: controller.loading
                ? null
                : () => unawaited(controller.refresh()),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              visualDensity: VisualDensity.compact,
              foregroundColor: scheme.error,
            ),
            child: const Text('重试'),
          ),
        ],
      ),
    );
  }
}

BoxDecoration _saverStatsCardDecoration(ColorScheme scheme) {
  return BoxDecoration(
    color: scheme.surfaceContainerLow,
    borderRadius: BorderRadius.circular(16),
    border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.55)),
  );
}

class _StatsIconBadge extends StatelessWidget {
  const _StatsIconBadge({
    required this.icon,
    required this.background,
    required this.foreground,
  });

  final IconData icon;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 30,
      height: 30,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(icon, size: 17, color: foreground),
    );
  }
}
