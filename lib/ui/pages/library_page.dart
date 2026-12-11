import 'dart:async';
import 'dart:io' show Platform;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/playback_models.dart';
import '../../core/models/vod_item.dart';
import '../../core/player/download_manager.dart';
import '../../core/player/player_utils.dart';
import '../../core/sources/source_manager.dart';
import '../theme/kineo_theme.dart';
import '../widgets/poster_card.dart';
import '../widgets/tv_focusable.dart';
import 'player_page.dart';

/// Library Page: segmented switch between "观影历史" (with red progress bar,
/// episode timestamp, one-tap resume, per-item delete & clear all), "我的收藏"
/// (favorites poster grid), and "离线缓存" (live download queue & one-tap
/// offline playback), plus quick-launch actions for local video files and
/// direct network stream URLs.
class LibraryPage extends StatefulWidget {
  const LibraryPage({
    super.key,
    required this.sourceManager,
    required this.onResumeHistory,
    required this.onOpenDetail,
    this.onLaunchVod,
    this.onPickLocalVideoPath,
    this.debugDisableNativePlayer = false,
  });

  final SourceManager sourceManager;
  final ValueChanged<WatchHistoryItem> onResumeHistory;
  final ValueChanged<VodItem> onOpenDetail;

  /// Optional override for launching a playable [VodItem] (e.g. local video,
  /// direct URL, or completed offline download). Defaults to pushing
  /// [PlayerPage.vod] onto the root navigator.
  final ValueChanged<VodItem>? onLaunchVod;

  /// Optional override for picking a local video path (used in tests or custom
  /// desktop/TV integrations). Defaults to `FilePicker.pickFile`.
  final Future<String?> Function()? onPickLocalVideoPath;

  /// Passed through to [PlayerPage.vod] when testing without native `libmpv`.
  final bool debugDisableNativePlayer;

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  static const List<String> _localVideoExtensions = [
    'mp4',
    'mkv',
    'mov',
    'avi',
    'flv',
    'webm',
    'ts',
    'm3u8',
  ];

  int _segment = 0; // 0 = history, 1 = favorites, 2 = offline downloads

  @override
  void initState() {
    super.initState();
    widget.sourceManager.addListener(_refresh);
    _maybeBackfillHistoryPosters();
  }

  @override
  void dispose() {
    widget.sourceManager.removeListener(_refresh);
    super.dispose();
  }

  void _maybeBackfillHistoryPosters() {
    final storage = widget.sourceManager.storage;
    if (!storage.isInitialized) return;
    final hasMissingPoster =
        storage.getWatchHistory().any((h) => h.posterUrl.trim().isEmpty);
    if (hasMissingPoster) {
      unawaited(widget.sourceManager.backfillMissingHistoryPosters());
    }
  }

  void _refresh() {
    if (!mounted) return;
    _maybeBackfillHistoryPosters();
    setState(() {});
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  void _launchVod(VodItem vod) {
    final customLaunch = widget.onLaunchVod;
    if (customLaunch != null) {
      customLaunch(vod);
      return;
    }
    Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerPage.vod(
          sourceManager: widget.sourceManager,
          vod: vod,
          debugDisableNativePlayer: widget.debugDisableNativePlayer,
        ),
      ),
    );
  }

  Future<void> _pickAndPlayLocalVideo() async {
    try {
      String? filePath;
      String? fileName;

      final customPicker = widget.onPickLocalVideoPath;
      if (customPicker != null) {
        filePath = await customPicker();
      } else {
        final isDesktop =
            Platform.isMacOS || Platform.isWindows || Platform.isLinux;
        PlatformFile? picked;
        try {
          picked = await FilePicker.pickFile(
            dialogTitle: '选择本地视频文件',
            type: FileType.custom,
            allowedExtensions: _localVideoExtensions,
          );
        } on PlatformException {
          if (!isDesktop) {
            picked = await FilePicker.pickFile(
              dialogTitle: '选择本地视频文件',
              type: FileType.video,
            );
          } else {
            rethrow;
          }
        }
        if (picked != null) {
          filePath = picked.path ?? picked.uri.toString();
          fileName = picked.name;
        }
      }

      if (!mounted || filePath == null || filePath.trim().isEmpty) return;

      String? titleOverride;
      if (fileName != null && fileName.trim().isNotEmpty) {
        final dot = fileName.lastIndexOf('.');
        final stem = (dot > 0 ? fileName.substring(0, dot) : fileName).trim();
        if (stem.isNotEmpty) titleOverride = stem;
      }

      final vod = buildLocalFileVodItem(filePath, title: titleOverride);
      _launchVod(vod);
    } on FormatException catch (e) {
      _toast(e.message);
    } catch (e) {
      if (!mounted) return;
      if (e is MissingPluginException ||
          e is UnsupportedError ||
          e is PlatformException) {
        _toast('当前设备暂不支持系统文件选择器');
      } else {
        _toast('打开本地视频失败：$e');
      }
    }
  }

  Future<void> _showDirectUrlDialog() async {
    final vod = await showDialog<VodItem>(
      context: context,
      builder: (_) => const _DirectUrlPlayDialog(),
    );
    if (!mounted || vod == null) return;
    _launchVod(vod);
  }

  void _playCompletedDownload(DownloadTask task) {
    if (!task.isCompleted || task.localPath.trim().isEmpty) {
      _toast('缓存尚未完成，暂无法播放');
      return;
    }
    final displayTitle =
        task.episodeName.isNotEmpty && task.episodeName != task.title
            ? '${task.title} · ${task.episodeName}'
            : task.title;
    try {
      final vod = buildLocalFileVodItem(
        task.localPath,
        title: displayTitle,
        posterUrl: task.posterUrl,
      );
      _launchVod(vod);
    } on FormatException catch (e) {
      _toast(e.message);
    }
  }

  Future<void> _confirmClearHistory() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空观影历史'),
        content: const Text('确认清空全部观影记录与断点进度吗？此操作不可撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('确认清空'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await widget.sourceManager.storage.clearWatchHistory();
      widget.sourceManager.notifyWatchHistoryChanged();
      if (mounted) setState(() {});
    }
  }

  Future<void> _confirmClearDownloads() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空离线缓存'),
        content: const Text('确认删除全部已下载及进行中的离线视频缓存吗？此操作不可撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('确认清空'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await widget.sourceManager.downloadManager.clearAll();
      _toast('已清空全部离线缓存');
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final isWide = KineoBreakpoints.isWide(context);
    final storage = widget.sourceManager.storage;
    final history = storage.isInitialized
        ? storage.getWatchHistory()
        : const <WatchHistoryItem>[];
    final favorites = storage.isInitialized
        ? storage.getFavorites()
        : const <FavoriteItem>[];
    final columns = isWide
        ? (MediaQuery.sizeOf(context).width >= 1240 ? 6 : 5)
        : 3;

    final viewPadding = MediaQuery.paddingOf(context);
    return ValueListenableBuilder<List<DownloadTask>>(
      valueListenable: widget.sourceManager.downloadManager.tasksListenable,
      builder: (context, downloads, _) {
        return Padding(
          padding: EdgeInsets.fromLTRB(
            isWide ? 32 : 16,
            20 + viewPadding.top,
            (isWide ? 32 : 16) + viewPadding.right,
            viewPadding.bottom,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              LayoutBuilder(
                builder: (_, headerConstraints) {
                  final useSingleRow = headerConstraints.maxWidth >= 820;
                  final compactBtnStyle = OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    minimumSize: const Size(0, 34),
                  );

                  final tabsStrip = SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        KineoFocusPill(
                          key: const ValueKey('library_seg_history'),
                          label: '观影历史 (${history.length})',
                          selected: _segment == 0,
                          autoSelectOnFocus: true,
                          fontSize: 13.5,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 9,
                          ),
                          onSelect: () => setState(() => _segment = 0),
                        ),
                        const SizedBox(width: 10),
                        KineoFocusPill(
                          key: const ValueKey('library_seg_favorites'),
                          label: '我的收藏 (${favorites.length})',
                          selected: _segment == 1,
                          autoSelectOnFocus: true,
                          fontSize: 13.5,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 9,
                          ),
                          onSelect: () => setState(() => _segment = 1),
                        ),
                        const SizedBox(width: 10),
                        KineoFocusPill(
                          key: const ValueKey('library_seg_downloads'),
                          label: '离线缓存 (${downloads.length})',
                          selected: _segment == 2,
                          autoSelectOnFocus: true,
                          fontSize: 13.5,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 9,
                          ),
                          onSelect: () => setState(() => _segment = 2),
                        ),
                      ],
                    ),
                  );

                  final localBtn = OutlinedButton.icon(
                    key: const ValueKey('library_play_local_btn'),
                    style: useSingleRow ? null : compactBtnStyle,
                    onPressed: _pickAndPlayLocalVideo,
                    icon: const Icon(Icons.folder_open_rounded, size: 17),
                    label: const Text(
                      '播放本地视频',
                      style: TextStyle(fontSize: 12.5),
                    ),
                  );

                  final directUrlBtn = OutlinedButton.icon(
                    key: const ValueKey('library_play_url_btn'),
                    style: useSingleRow ? null : compactBtnStyle,
                    onPressed: _showDirectUrlDialog,
                    icon: const Icon(Icons.link_rounded, size: 17),
                    label: const Text(
                      '打开网络直链',
                      style: TextStyle(fontSize: 12.5),
                    ),
                  );

                  final clearBtn = _segment == 0 && history.isNotEmpty
                      ? TextButton.icon(
                          onPressed: _confirmClearHistory,
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: const Size(0, 36),
                          ),
                          icon: Icon(
                            Icons.delete_sweep_outlined,
                            size: 18,
                            color: p.textSecondary,
                          ),
                          label: Text(
                            isWide ? '清空历史' : '清空',
                            style: TextStyle(color: p.textSecondary),
                          ),
                        )
                      : (_segment == 2 && downloads.isNotEmpty
                          ? TextButton.icon(
                              key: const ValueKey('library_clear_downloads_btn'),
                              onPressed: _confirmClearDownloads,
                              style: TextButton.styleFrom(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 8),
                                minimumSize: const Size(0, 36),
                              ),
                              icon: Icon(
                                Icons.delete_sweep_outlined,
                                size: 18,
                                color: p.textSecondary,
                              ),
                              label: Text(
                                isWide ? '清空缓存' : '清空',
                                style: TextStyle(color: p.textSecondary),
                              ),
                            )
                          : null);

                  if (useSingleRow) {
                    return Row(
                      children: [
                        Expanded(child: tabsStrip),
                        const SizedBox(width: 10),
                        localBtn,
                        const SizedBox(width: 8),
                        directUrlBtn,
                        if (clearBtn != null) ...[
                          const SizedBox(width: 6),
                          clearBtn,
                        ],
                      ],
                    );
                  }

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(child: tabsStrip),
                          if (clearBtn != null) ...[
                            const SizedBox(width: 6),
                            clearBtn,
                          ],
                        ],
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          localBtn,
                          directUrlBtn,
                        ],
                      ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 18),
              Expanded(
                child: switch (_segment) {
                  0 => _buildHistoryGrid(p, history, columns, isWide),
                  1 => _buildFavoritesGrid(p, favorites, columns, isWide),
                  _ => _buildDownloadsList(p, downloads),
                },
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildDownloadsList(
    KineoPalette p,
    List<DownloadTask> downloads,
  ) {
    if (downloads.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.download_for_offline_outlined,
              size: 48,
              color: p.textMuted,
            ),
            const SizedBox(height: 10),
            Text(
              '暂无离线缓存',
              style: TextStyle(
                color: p.textPrimary,
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '在播放页点击「离线缓存」即可下载影片到本地随时观看',
              style: TextStyle(
                color: p.textSecondary,
                fontSize: 12.5,
              ),
            ),
          ],
        ),
      );
    }

    final dm = widget.sourceManager.downloadManager;
    return ListView.separated(
      padding: const EdgeInsets.only(bottom: 32),
      itemCount: downloads.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (_, idx) {
        final task = downloads[idx];
        final statusColor = switch (task.status) {
          DownloadStatus.completed => p.success,
          DownloadStatus.downloading => p.red,
          DownloadStatus.paused => p.gold,
          DownloadStatus.failed => p.red,
          DownloadStatus.queued => p.textSecondary,
        };
        final pctLabel = '${(task.progress * 100).clamp(0, 100).round()}%';
        final metaParts = <String>[
          if (task.episodeName.isNotEmpty) task.episodeName,
          if (task.formattedSize.isNotEmpty) task.formattedSize,
          if (task.formattedSpeed.isNotEmpty) task.formattedSpeed,
          if (!task.isCompleted) pctLabel,
        ];

        return KineoFocusableBox(
          key: ValueKey('dl_task_${task.id}'),
          onTap: () {
            if (task.isCompleted) {
              _playCompletedDownload(task);
            } else if (task.isPaused || task.isFailed) {
              unawaited(dm.resume(task.id));
            } else if (task.isActive) {
              unawaited(dm.pause(task.id));
            }
          },
          builder: (_, focused, hovered) => AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: focused || hovered ? p.surfaceElevated : p.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: focused
                    ? p.focusBorder
                    : (hovered ? p.hairlineStrong : p.hairline),
                width: focused ? 2.0 : 1.0,
              ),
            ),
            child: Row(
              children: [
                _buildDownloadThumbnail(p, task, statusColor),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              task.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: focused ? p.textEmphasis : p.textPrimary,
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: statusColor.withValues(
                                alpha: p.isDark ? 0.18 : 0.12,
                              ),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: statusColor.withValues(alpha: 0.45),
                              ),
                            ),
                            child: Text(
                              task.status.label,
                              style: TextStyle(
                                color: statusColor,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (metaParts.isNotEmpty) ...[
                        const SizedBox(height: 5),
                        Text(
                          metaParts.join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: p.textSecondary,
                            fontSize: 12,
                          ),
                        ),
                      ],
                      if (task.isFailed && task.error.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          task.error,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: p.red,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                      const SizedBox(height: 7),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(
                          value: task.isCompleted ? 1.0 : task.progress,
                          minHeight: 4,
                          backgroundColor: p.hairline,
                          valueColor: AlwaysStoppedAnimation<Color>(
                            task.isCompleted ? p.success : statusColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (task.isCompleted)
                  IconButton(
                    key: ValueKey('dl_play_${task.id}'),
                    onPressed: () => _playCompletedDownload(task),
                    icon: Icon(
                      Icons.play_circle_fill_rounded,
                      color: p.success,
                      size: 24,
                    ),
                    tooltip: '播放离线文件',
                  )
                else if (task.isActive)
                  IconButton(
                    key: ValueKey('dl_pause_${task.id}'),
                    onPressed: () => unawaited(dm.pause(task.id)),
                    icon: Icon(
                      Icons.pause_circle_outline_rounded,
                      color: p.textPrimary,
                      size: 23,
                    ),
                    tooltip: '暂停下载',
                  )
                else
                  IconButton(
                    key: ValueKey('dl_resume_${task.id}'),
                    onPressed: () => unawaited(dm.resume(task.id)),
                    icon: Icon(
                      task.isFailed
                          ? Icons.refresh_rounded
                          : Icons.play_circle_outline_rounded,
                      color: p.textPrimary,
                      size: 23,
                    ),
                    tooltip: task.isFailed ? '重试下载' : '继续下载',
                  ),
                IconButton(
                  key: ValueKey('dl_delete_${task.id}'),
                  onPressed: () => unawaited(dm.delete(task.id)),
                  icon: Icon(
                    Icons.delete_outline_rounded,
                    color: p.textMuted,
                    size: 21,
                  ),
                  tooltip: '删除缓存',
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildDownloadThumbnail(
    KineoPalette p,
    DownloadTask task,
    Color statusColor,
  ) {
    final fallback = Container(
      width: 56,
      height: 74,
      decoration: BoxDecoration(
        color: statusColor.withValues(alpha: p.isDark ? 0.14 : 0.10),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.hairline),
      ),
      child: Icon(
        task.isCompleted
            ? Icons.offline_pin_rounded
            : Icons.downloading_rounded,
        color: statusColor,
        size: 24,
      ),
    );
    final poster = task.posterUrl.trim();
    if (poster.isEmpty ||
        (!poster.startsWith('http://') && !poster.startsWith('https://'))) {
      return fallback;
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: SizedBox(
        width: 56,
        height: 74,
        child: CachedNetworkImage(
          imageUrl: poster,
          fit: BoxFit.cover,
          memCacheWidth: 160,
          errorWidget: (_, _, _) => fallback,
        ),
      ),
    );
  }

  Widget _buildHistoryGrid(
    KineoPalette p,
    List<WatchHistoryItem> history,
    int columns,
    bool isWide,
  ) {
    if (history.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.history_rounded,
              size: 46,
              color: p.textMuted,
            ),
            const SizedBox(height: 10),
            Text(
              '暂无观影记录',
              style: TextStyle(color: p.textSecondary),
            ),
          ],
        ),
      );
    }

    return GridView.builder(
      padding: const EdgeInsets.only(bottom: 32),
      addAutomaticKeepAlives: false,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        mainAxisSpacing: 18,
        crossAxisSpacing: isWide ? 16 : 12,
        childAspectRatio: isWide ? 0.54 : 0.48,
      ),
      itemCount: history.length,
      itemBuilder: (_, idx) {
        final item = history[idx];
        final timeStr = item.positionMs > 0
            ? '${formatPlaybackTime(item.positionMs)} / ${formatPlaybackTime(item.durationMs)}'
            : item.siteName;

        return Stack(
          key: ValueKey('library_history_${item.vodKey}'),
          fit: StackFit.expand,
          children: [
            PosterCard(
              title: item.title,
              posterUrl: item.posterUrl,
              remarks: item.episodeName,
              subtitle: timeStr,
              progress: item.progress > 0 ? item.progress : 0.04,
              isPanSource: widget.sourceManager.isPanSiteKey(item.siteKey) ??
                  (item.panProvider.isNotEmpty ? true : null),
              onPosterInvalid: (badUrl) => unawaited(
                widget.sourceManager.reportBrokenHistoryPoster(
                  item.vodKey,
                  badUrl,
                ),
              ),
              onTap: () => widget.onResumeHistory(item),
            ),
            Positioned(
              top: 6,
              right: 6,
              child: KineoFocusableBox(
                onTap: () async {
                  await widget.sourceManager.storage
                      .removeWatchHistory(item.vodKey);
                  widget.sourceManager.notifyWatchHistoryChanged();
                  if (mounted) setState(() {});
                },
                builder: (_, focused, hovered) => Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: focused ? p.red : const Color(0xCC0A0B0E),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: focused ? Colors.white : KineoColors.hairline,
                      width: focused ? 1.8 : 1.0,
                    ),
                  ),
                  child: const Icon(
                    Icons.close_rounded,
                    size: 14,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildFavoritesGrid(
    KineoPalette p,
    List<FavoriteItem> favorites,
    int columns,
    bool isWide,
  ) {
    if (favorites.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.bookmark_border_rounded,
              size: 46,
              color: p.textMuted,
            ),
            const SizedBox(height: 10),
            Text(
              '暂无收藏',
              style: TextStyle(color: p.textSecondary),
            ),
          ],
        ),
      );
    }

    return GridView.builder(
      padding: const EdgeInsets.only(bottom: 32),
      addAutomaticKeepAlives: false,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        mainAxisSpacing: 18,
        crossAxisSpacing: isWide ? 16 : 12,
        childAspectRatio: isWide ? 0.56 : 0.50,
      ),
      itemCount: favorites.length,
      itemBuilder: (_, idx) {
        final fav = favorites[idx];
        return Stack(
          key: ValueKey('library_favorite_${fav.vodKey}'),
          fit: StackFit.expand,
          children: [
            PosterCard(
              title: fav.title,
              posterUrl: fav.posterUrl,
              remarks: fav.remarks,
              subtitle: fav.siteName,
              isPanSource: widget.sourceManager.isPanSiteKey(fav.siteKey),
              onPosterInvalid: (badUrl) => unawaited(
                widget.sourceManager.reportBrokenHistoryPoster(
                  fav.vodKey,
                  badUrl,
                ),
              ),
              onTap: () => widget.onOpenDetail(
                VodItem(
                  id: fav.vodId,
                  siteKey: fav.siteKey,
                  siteName: fav.siteName,
                  title: fav.title,
                  posterUrl: fav.posterUrl,
                  remarks: fav.remarks,
                  year: fav.year,
                ),
              ),
            ),
            Positioned(
              top: 6,
              right: 6,
              child: KineoFocusableBox(
                onTap: () async {
                  await widget.sourceManager.storage
                      .removeFavorite(fav.siteKey, fav.vodId);
                  if (mounted) setState(() {});
                },
                builder: (_, focused, hovered) => Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: focused ? p.red : const Color(0xCC0A0B0E),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: focused ? Colors.white : KineoColors.hairline,
                      width: focused ? 1.8 : 1.0,
                    ),
                  ),
                  child: const Icon(
                    Icons.close_rounded,
                    size: 14,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _DirectUrlPlayDialog extends StatefulWidget {
  const _DirectUrlPlayDialog();

  @override
  State<_DirectUrlPlayDialog> createState() => _DirectUrlPlayDialogState();
}

class _DirectUrlPlayDialogState extends State<_DirectUrlPlayDialog> {
  final TextEditingController _urlCtrl = TextEditingController();
  final TextEditingController _titleCtrl = TextEditingController();
  String _error = '';

  @override
  void dispose() {
    _urlCtrl.dispose();
    _titleCtrl.dispose();
    super.dispose();
  }

  Future<void> _pasteClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isNotEmpty && mounted) {
      _urlCtrl.text = text;
      setState(() => _error = '');
    }
  }

  void _submit() {
    try {
      final vod = buildDirectUrlVodItem(
        _urlCtrl.text.trim(),
        title: _titleCtrl.text.trim().isEmpty ? null : _titleCtrl.text.trim(),
      );
      Navigator.of(context).pop(vod);
    } on FormatException catch (e) {
      setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    return AlertDialog(
      title: const Text('打开网络直链'),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '支持 HTTP / HTTPS / HLS (.m3u8) / RTSP / RTMP / MP4 / MKV 直链播放',
              style: TextStyle(color: p.textSecondary, fontSize: 12.5),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('direct_url_input'),
                    controller: _urlCtrl,
                    autofocus: true,
                    decoration: const InputDecoration(
                      labelText: '流媒体地址 *',
                      hintText: 'https://example.com/video.m3u8',
                    ),
                    onChanged: (_) {
                      if (_error.isNotEmpty) setState(() => _error = '');
                    },
                    onSubmitted: (_) => _submit(),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  onPressed: _pasteClipboard,
                  icon: const Icon(Icons.content_paste_rounded, size: 19),
                  tooltip: '粘贴剪贴板',
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('direct_url_title_input'),
              controller: _titleCtrl,
              decoration: const InputDecoration(
                labelText: '视频标题（可选）',
                hintText: '留空自动从链接识别名称',
              ),
              onSubmitted: (_) => _submit(),
            ),
            if (_error.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                _error,
                style: TextStyle(color: p.red, fontSize: 12),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton.icon(
          key: const ValueKey('direct_url_submit_btn'),
          onPressed: _submit,
          icon: const Icon(Icons.play_arrow_rounded, size: 18),
          label: const Text('立即播放'),
        ),
      ],
    );
  }
}
