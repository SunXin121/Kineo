import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/media_meta.dart';
import '../../core/models/playback_models.dart';
import '../../core/models/vod_item.dart';
import '../../core/sources/source_manager.dart';
import '../../core/utils/title_cleaner.dart';
import '../theme/cupo_theme.dart';
import '../widgets/cinema_backdrop.dart';
import '../widgets/tv_focusable.dart';
import 'player_page.dart';

/// Full-bleed immersive detail page (zero mini-player window!) featuring
/// `CinemaBackdrop`, metadata & expandable synopsis, primary red Play/Resume
/// CTA, Favorite / Search-same-title / Reverse-order controls, route pills
/// with automatic cloud-drive share expansion, and paginated episode grid.
class DetailPage extends StatefulWidget {
  const DetailPage({
    super.key,
    required this.sourceManager,
    required this.initialItem,
    this.onSearchSameTitle,
    this.onOpenCloudSettings,
  });

  final SourceManager sourceManager;
  final VodItem initialItem;
  final ValueChanged<String>? onSearchSameTitle;
  final VoidCallback? onOpenCloudSettings;

  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  static const int _pageChunkSize = 20;

  late VodItem _vod;
  MediaMeta? _meta;
  WatchHistoryItem? _history;
  bool _isFavorite = false;
  bool _isLoadingDetail = true;
  bool _synopsisExpanded = false;
  bool _reversedOrder = false;
  int _selectedRouteIndex = 0;
  int _selectedChunkIndex = 0;

  @override
  void initState() {
    super.initState();
    _vod = widget.initialItem;
    _refreshLocalState();
    _loadMetadataAndDetail();
  }

  void _refreshLocalState() {
    final storage = widget.sourceManager.storage;
    _history = storage.findWatchHistory(_vod.siteKey, _vod.id);
    _isFavorite = storage.isFavorite(_vod.siteKey, _vod.id);
    if (_history != null && _vod.playSources.isNotEmpty) {
      _selectedRouteIndex =
          _history!.routeIndex.clamp(0, _vod.playSources.length - 1);
    }
  }

  Future<void> _loadMetadataAndDetail() async {
    final metaFuture = widget.sourceManager.mediaMetaService.fetchMeta(
      _vod.title,
      rawYear: _vod.year,
    );
    final detailFuture = widget.sourceManager.loadDetail(
      _vod,
      expandPanShares: true,
    );

    metaFuture.then((meta) {
      if (mounted && meta != null) {
        setState(() => _meta = meta);
      }
    }).catchError((_) {});

    try {
      final detailed = await detailFuture;
      if (!mounted) return;
      setState(() {
        _vod = detailed;
        _isLoadingDetail = false;
        if (_history != null && _vod.playSources.isNotEmpty) {
          _selectedRouteIndex =
              _history!.routeIndex.clamp(0, _vod.playSources.length - 1);
        } else {
          _selectedRouteIndex = 0;
        }
      });
    } catch (_) {
      if (mounted) setState(() => _isLoadingDetail = false);
    }
  }

  Future<void> _toggleFavorite() async {
    final added = await widget.sourceManager.storage.toggleFavorite(
      FavoriteItem(
        vodKey: _vod.vodKey,
        siteKey: _vod.siteKey,
        siteName: _vod.siteName,
        vodId: _vod.id,
        title: TitleCleaner.cleanTitle(_vod.title),
        posterUrl: _vod.posterUrl,
        remarks: _vod.remarks,
        year: _vod.year,
        addedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    if (!mounted) return;
    setState(() => _isFavorite = added);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(added ? '已加入我的片单' : '已从我的片单移除')),
    );
  }

  Future<void> _openPlayer({
    required int routeIndex,
    required int episodeIndex,
    int positionMs = 0,
  }) async {
    if (_vod.playSources.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('当前影片暂无可播放线路')),
      );
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerPage.vod(
          sourceManager: widget.sourceManager,
          vod: _vod,
          initialRouteIndex: routeIndex,
          initialEpisodeIndex: episodeIndex,
          initialPositionMs: positionMs,
          onOpenCloudSettings: () {
            Navigator.of(context).maybePop();
            widget.onOpenCloudSettings?.call();
          },
        ),
      ),
    );
    if (mounted) {
      setState(_refreshLocalState);
    }
  }

  bool _routeNeedsCloudBinding(PlaySource source) {
    final storage = widget.sourceManager.storage;
    for (final ep in source.episodes) {
      if (ep.panProvider == 'quark' && storage.quarkCookie.trim().isEmpty) {
        return true;
      }
      if (ep.panProvider == 'uc' && storage.ucCookie.trim().isEmpty) {
        return true;
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final isWide = CupoBreakpoints.isWide(context);
    final viewPadding = MediaQuery.paddingOf(context);
    final cleanTitle = TitleCleaner.cleanTitle(_vod.title);
    final effectiveYear =
        _vod.year.isNotEmpty ? _vod.year : (_meta?.year ?? '');
    final parsedScore = TitleCleaner.extractScore(_vod.score) ??
        ((_meta != null && _meta!.hasValidRating) ? _meta!.rating : null);
    final overview =
        _vod.content.isNotEmpty ? _vod.content : (_meta?.overview ?? '');
    final metaGenres = _meta?.genres ?? const <String>[];
    final existingGenreTags = <String>[
      if (_vod.typeName.isNotEmpty) _vod.typeName,
      ...metaGenres,
    ];
    final cleanRemark = TitleCleaner.cleanRemarks(_vod.remarks);
    final showRemarkPill = cleanRemark.isNotEmpty &&
        !TitleCleaner.isDuplicateRemarks(cleanRemark, existingGenreTags);

    final cleanDirector = TitleCleaner.cleanPeopleList(_vod.director);
    final cleanActor = TitleCleaner.cleanPeopleList(_vod.actor);

    final activeSource = _vod.playSources.isNotEmpty
        ? _vod.playSources[_selectedRouteIndex.clamp(0, _vod.playSources.length - 1)]
        : null;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        // Keep Escape / browserBack for desktop keyboards; Android TV hardware
        // KEYCODE_BACK natively pops this route once via didPopRoute without
        // leaking a second back event to the underlying CupoShell.
        const SingleActivator(LogicalKeyboardKey.escape): () {
          Navigator.of(context).maybePop();
        },
        const SingleActivator(LogicalKeyboardKey.browserBack): () {
          Navigator.of(context).maybePop();
        },
      },
      child: Focus(
        canRequestFocus: false,
        child: Scaffold(
          backgroundColor: CupoColors.canvas,
          body: Stack(
            children: [
              CustomScrollView(
                slivers: [
                  SliverToBoxAdapter(
                    child: CinemaBackdrop(
                      title: cleanTitle,
                      posterUrl: _vod.posterUrl,
                      meta: _meta,
                      height: isWide ? 420 : 350,
                      overlay: SafeArea(
                        bottom: false,
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                            isWide ? 36 : 18,
                            68,
                            isWide ? 36 : 18,
                            16,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Spacer(),
                              // Title + Metadata Badges
                              ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxWidth: isWide ? 620 : double.infinity,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      cleanTitle,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: CupoColors.textPrimary,
                                        fontSize: isWide ? 34 : 24,
                                        fontWeight: FontWeight.w800,
                                        height: 1.15,
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    Wrap(
                                      spacing: 8,
                                      runSpacing: 8,
                                      children: [
                                        if (parsedScore != null)
                                          _MetaPill(
                                            text:
                                                '★ ${parsedScore.toStringAsFixed(1)}',
                                            color: CupoColors.gold,
                                            background: CupoColors.gold
                                                .withValues(alpha: 0.16),
                                          ),
                                        if (effectiveYear.isNotEmpty)
                                          _MetaPill(text: effectiveYear),
                                        if (_vod.area.isNotEmpty)
                                          _MetaPill(text: _vod.area),
                                        if (_vod.typeName.isNotEmpty)
                                          _MetaPill(text: _vod.typeName),
                                        if (_vod.siteName.isNotEmpty)
                                          _MetaPill(text: _vod.siteName),
                                        if (showRemarkPill)
                                          _MetaPill(text: cleanRemark),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),

                  // Actions, Cast & Synopsis
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        (isWide ? 36 : 18) + viewPadding.left,
                        0,
                        (isWide ? 36 : 18) + viewPadding.right,
                        viewPadding.bottom,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const SizedBox(height: 8),
                          _buildActionBar(),
                          if (cleanDirector.isNotEmpty ||
                              cleanActor.isNotEmpty) ...[
                            const SizedBox(height: 18),
                            if (cleanDirector.isNotEmpty)
                              Text(
                                '导演：$cleanDirector',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: CupoColors.textSecondary,
                                  fontSize: 13,
                                ),
                              ),
                            if (cleanActor.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                '主演：$cleanActor',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: CupoColors.textSecondary,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ],
                          if (overview.isNotEmpty) ...[
                            const SizedBox(height: 12),
                            CupoFocusableBox(
                              onTap: () => setState(
                                () => _synopsisExpanded = !_synopsisExpanded,
                              ),
                              builder: (_, focused, hovered) => Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  color: focused
                                      ? Colors.white.withValues(alpha: 0.06)
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: focused
                                        ? Colors.white.withValues(alpha: 0.85)
                                        : Colors.transparent,
                                    width: 1.5,
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      overview,
                                      maxLines: _synopsisExpanded ? 20 : 3,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: CupoColors.textSecondary,
                                        fontSize: 14,
                                        height: 1.6,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      _synopsisExpanded ? '收起简介' : '展开完整简介',
                                      style: const TextStyle(
                                        color: CupoColors.textPrimary,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                          const SizedBox(height: 24),
                          _buildRoutesAndEpisodes(activeSource, isWide),
                          const SizedBox(height: 48),
                        ],
                      ),
                    ),
                  ),
                ],
              ),

              // Floating glass Back pill pinned at top-left regardless of scroll
              Positioned(
                top: 0,
                left: 0,
                child: SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 16, left: 20),
                    child: CupoFocusableBox(
                      ensureVisibleOnFocus: false,
                      onTap: () => Navigator.of(context).maybePop(),
                      builder: (_, focused, hovered) => ClipRRect(
                        borderRadius: BorderRadius.circular(24),
                        child: BackdropFilter(
                          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 140),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 9,
                            ),
                            decoration: BoxDecoration(
                              color: focused || hovered
                                  ? const Color(0xDD222736)
                                  : const Color(0xB814171F),
                              borderRadius: BorderRadius.circular(24),
                              border: Border.all(
                                color: focused
                                    ? Colors.white
                                    : CupoColors.hairlineStrong,
                                width: focused ? 2.0 : 1.0,
                              ),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.arrow_back_ios_new_rounded,
                                  size: 15,
                                  color: Colors.white,
                                ),
                                SizedBox(width: 6),
                                Text(
                                  '返回',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildActionBar() {
    final hasResume = _history != null && _history!.positionMs > 3000;
    final primaryLabel = hasResume
        ? '继续播放 ${_history!.episodeName} ${formatPlaybackTime(_history!.positionMs)}'
        : '立即播放';

    return Wrap(
      spacing: 12,
      runSpacing: 10,
      children: [
        FilledButton.icon(
          autofocus: true,
          onPressed: () {
            if (hasResume) {
              _openPlayer(
                routeIndex: _history!.routeIndex,
                episodeIndex: _history!.episodeIndex,
                positionMs: _history!.positionMs,
              );
            } else {
              _openPlayer(routeIndex: _selectedRouteIndex, episodeIndex: 0);
            }
          },
          icon: const Icon(Icons.play_arrow_rounded, size: 22),
          label: Text(primaryLabel),
        ),
        OutlinedButton.icon(
          onPressed: _toggleFavorite,
          icon: Icon(
            _isFavorite ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
            size: 18,
            color: _isFavorite ? CupoColors.gold : CupoColors.textPrimary,
          ),
          label: Text(_isFavorite ? '已收藏' : '收藏'),
        ),
        OutlinedButton.icon(
          onPressed: () {
            final kw = TitleCleaner.cleanTitle(_vod.title);
            Navigator.of(context).pop();
            widget.onSearchSameTitle?.call(kw);
          },
          icon: const Icon(Icons.search_rounded, size: 18),
          label: const Text('搜同名'),
        ),
        OutlinedButton.icon(
          onPressed: () => setState(() => _reversedOrder = !_reversedOrder),
          icon: const Icon(Icons.swap_vert_rounded, size: 18),
          label: Text(_reversedOrder ? '正序' : '倒序'),
        ),
      ],
    );
  }

  Widget _buildRoutesAndEpisodes(PlaySource? activeSource, bool isWide) {
    if (_isLoadingDetail && _vod.playSources.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 28),
        child: Row(
          children: [
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                color: CupoColors.red,
              ),
            ),
            SizedBox(width: 12),
            Text(
              '正在加载片源线路并展开网盘分集...',
              style: TextStyle(color: CupoColors.textSecondary, fontSize: 13.5),
            ),
          ],
        ),
      );
    }

    if (_vod.playSources.isEmpty || activeSource == null) {
      return Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: CupoColors.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: CupoColors.hairline),
        ),
        child: const Text(
          '当前站点未解析到可播放线路，可点击上方「搜同名」切换其他站源。',
          style: TextStyle(color: CupoColors.textSecondary),
        ),
      );
    }

    final needsCloudAuth = _routeNeedsCloudBinding(activeSource);
    final total = activeSource.episodes.length;
    final indexedEpisodes = List<({int originalIndex, PlayEpisode ep})>.generate(
      total,
      (i) => (originalIndex: i, ep: activeSource.episodes[i]),
    );
    final ordered =
        _reversedOrder ? indexedEpisodes.reversed.toList() : indexedEpisodes;

    // Paginate into 20-episode ranges when > 24 episodes
    final useChunks = ordered.length > 24;
    final chunkCount = useChunks ? (ordered.length / _pageChunkSize).ceil() : 1;
    final safeChunk = _selectedChunkIndex.clamp(0, chunkCount - 1);
    final visible = useChunks
        ? ordered.sublist(
            safeChunk * _pageChunkSize,
            ((safeChunk + 1) * _pageChunkSize).clamp(0, ordered.length),
          )
        : ordered;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Route switcher pills
        Row(
          children: [
            const Text(
              '播放线路',
              style: TextStyle(
                color: CupoColors.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (_isLoadingDetail) ...[
              const SizedBox(width: 10),
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: CupoColors.red,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 10),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: [
              for (var i = 0; i < _vod.playSources.length; i++) ...[
                if (i > 0) const SizedBox(width: 10),
                CupoFocusPill(
                  key: ValueKey('detail_route_$i'),
                  label:
                      '${_vod.playSources[i].name} (${_vod.playSources[i].episodes.length})',
                  selected: i == _selectedRouteIndex,
                  autoSelectOnFocus: true,
                  onSelect: () {
                    setState(() {
                      _selectedRouteIndex = i;
                      _selectedChunkIndex = 0;
                    });
                  },
                ),
              ],
            ],
          ),
        ),

        if (needsCloudAuth) ...[
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: CupoColors.gold.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: CupoColors.gold.withValues(alpha: 0.35)),
            ),
            child: Row(
              children: [
                const Icon(Icons.cloud_outlined, color: CupoColors.gold),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text(
                    '该线路为 4K 原画网盘资源，绑定夸克扫码登录或 UC Cookie 后即可免转码秒播。',
                    style: TextStyle(
                      color: CupoColors.textPrimary,
                      fontSize: 13,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                FilledButton(
                  onPressed: () {
                    Navigator.of(context).pop();
                    widget.onOpenCloudSettings?.call();
                  },
                  child: const Text('去扫码绑定'),
                ),
              ],
            ),
          ),
        ],

        if (useChunks) ...[
          const SizedBox(height: 14),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                for (var c = 0; c < chunkCount; c++) ...[
                  if (c > 0) const SizedBox(width: 8),
                  CupoFocusPill(
                    key: ValueKey('detail_chunk_$c'),
                    label:
                        '${c * _pageChunkSize + 1}-${((c + 1) * _pageChunkSize).clamp(1, ordered.length)}',
                    selected: c == safeChunk,
                    autoSelectOnFocus: true,
                    fontSize: 12,
                    borderRadius: 8,
                    selectedColor: CupoColors.surfaceElevated,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    onSelect: () => setState(() => _selectedChunkIndex = c),
                  ),
                ],
              ],
            ),
          ),
        ],

        const SizedBox(height: 14),
        Builder(
          builder: (_) {
            final hasLongNames = visible.any((e) => e.ep.name.length > 16);
            return GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent:
                    hasLongNames ? (isWide ? 360 : 320) : 170,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                childAspectRatio:
                    hasLongNames ? (isWide ? 5.6 : 4.8) : 3.1,
              ),
              itemCount: visible.length,
              itemBuilder: (_, idx) {
                final entry = visible[idx];
                final isResumedEp = _history != null &&
                    _history!.routeIndex == _selectedRouteIndex &&
                    _history!.episodeIndex == entry.originalIndex;
                final fullName = entry.ep.panFileName.isNotEmpty
                    ? entry.ep.panFileName
                    : entry.ep.name;
                final displayLabel = _formatEpisodeLabel(
                  entry.ep.name,
                  maxLen: isWide ? 34 : 28,
                );

                return Tooltip(
                  message: fullName,
                  waitDuration: const Duration(milliseconds: 350),
                  child: CupoFocusableBox(
                    onTap: () => _openPlayer(
                      routeIndex: _selectedRouteIndex,
                      episodeIndex: entry.originalIndex,
                      positionMs: isResumedEp ? _history!.positionMs : 0,
                    ),
                    builder: (_, focused, hovered) => AnimatedContainer(
                      duration: const Duration(milliseconds: 140),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        color: isResumedEp
                            ? CupoColors.red.withValues(alpha: 0.22)
                            : (focused || hovered
                                ? CupoColors.surfaceElevated
                                : CupoColors.surface),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: focused
                              ? Colors.white
                              : (isResumedEp
                                  ? CupoColors.red
                                  : CupoColors.hairline),
                          width: focused ? 2.0 : (isResumedEp ? 1.3 : 1.0),
                        ),
                        boxShadow: focused
                            ? [
                                BoxShadow(
                                  color: Colors.white.withValues(alpha: 0.16),
                                  blurRadius: 10,
                                ),
                              ]
                            : const [],
                      ),
                      alignment: hasLongNames
                          ? Alignment.centerLeft
                          : Alignment.center,
                      child: Row(
                        mainAxisAlignment: hasLongNames
                            ? MainAxisAlignment.start
                            : MainAxisAlignment.center,
                        children: [
                          if (isResumedEp) ...[
                            const Icon(
                              Icons.play_arrow_rounded,
                              size: 16,
                              color: CupoColors.red,
                            ),
                            const SizedBox(width: 4),
                          ],
                          Flexible(
                            child: Text(
                              displayLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: isResumedEp || focused
                                    ? Colors.white
                                    : CupoColors.textPrimary,
                                fontSize: 13,
                                fontWeight: isResumedEp || focused
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            );
          },
        ),
      ],
    );
  }

  /// Preserves both leading title and trailing quality/edition tokens when
  /// displaying long cloud-drive filenames so different 4K versions remain distinct.
  static String _formatEpisodeLabel(String raw, {int maxLen = 32}) {
    final s = raw.trim();
    if (s.length <= maxLen) return s;
    final head = (maxLen * 0.56).floor();
    final tail = maxLen - head - 1;
    if (head <= 4 || tail <= 4) return s;
    return '${s.substring(0, head)}…${s.substring(s.length - tail)}';
  }
}

class _MetaPill extends StatelessWidget {
  const _MetaPill({
    required this.text,
    this.color = CupoColors.textPrimary,
    this.background = const Color(0x991C202B),
  });

  final String text;
  final Color color;
  final Color background;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: CupoColors.hairline),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
