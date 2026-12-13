import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/media_meta.dart';
import '../../core/models/playback_models.dart';
import '../../core/models/vod_item.dart';
import '../../core/sources/source_manager.dart';
import '../../core/utils/title_cleaner.dart';
import '../theme/kineo_theme.dart';
import '../widgets/cinema_backdrop.dart';
import '../widgets/poster_card.dart';

/// Cinema Home Page: top `CinemaBackdrop` hero stage (live-updated on hover/focus),
/// "继续观看" horizontal history rail with red progress bars, "热门推荐" poster
/// wall, and a sleek first-run onboarding card when no sites are configured.
class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.sourceManager,
    required this.onOpenDetail,
    required this.onPlayItem,
    required this.onResumeHistory,
    required this.onGoSettings,
    this.onOpenBrowse,
    this.onOpenDuanju,
    this.onPlayShortDrama,
    this.onPlayShortDramaQueue,
    this.scrollController,
  });

  final SourceManager sourceManager;
  final ValueChanged<VodItem> onOpenDetail;
  final ValueChanged<VodItem> onPlayItem;
  final ValueChanged<WatchHistoryItem> onResumeHistory;
  final VoidCallback onGoSettings;
  final VoidCallback? onOpenBrowse;
  final VoidCallback? onOpenDuanju;
  final ValueChanged<VodItem>? onPlayShortDrama;
  final void Function(List<VodItem> queue, int initialIndex)?
      onPlayShortDramaQueue;
  final ScrollController? scrollController;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  late final ScrollController _scrollController;
  late final bool _ownsScrollController;
  final ValueNotifier<({VodItem? item, MediaMeta? meta})> _heroNotifier =
      ValueNotifier<({VodItem? item, MediaMeta? meta})>(
    (item: null, meta: null),
  );
  Timer? _metaDebounceTimer;
  VodItem? _featuredItem;
  MediaMeta? _featuredMeta;
  String _lastMetaKey = '';
  List<VodItem> _duanjuRecommends = const [];
  String _lastDuanjuSitesSig = '';
  bool _isLoadingDuanju = false;
  int _duanjuLoadSeq = 0;

  @override
  void initState() {
    super.initState();
    _ownsScrollController = widget.scrollController == null;
    _scrollController = widget.scrollController ?? ScrollController();
    widget.sourceManager.addListener(_onManagerChanged);
    _syncDefaultFeatured();
    unawaited(_maybeLoadDuanjuRecommends());
    _maybeBackfillHistoryPosters();
  }

  @override
  void dispose() {
    _metaDebounceTimer?.cancel();
    _heroNotifier.dispose();
    widget.sourceManager.removeListener(_onManagerChanged);
    if (_ownsScrollController) {
      _scrollController.dispose();
    }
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

  void _onManagerChanged() {
    if (!mounted) return;
    _syncDefaultFeatured();
    unawaited(_maybeLoadDuanjuRecommends());
    _maybeBackfillHistoryPosters();
    setState(() {});
  }

  Future<void> _maybeLoadDuanjuRecommends({bool forceRefresh = false}) async {
    if (widget.onOpenDuanju == null) return;
    final duanjuSources = widget.sourceManager.duanjuSources;
    if (duanjuSources.isEmpty) {
      if (_duanjuRecommends.isNotEmpty ||
          _isLoadingDuanju ||
          _lastDuanjuSitesSig.isNotEmpty) {
        _duanjuLoadSeq++;
        _duanjuRecommends = const [];
        _isLoadingDuanju = false;
        _lastDuanjuSitesSig = '';
      }
      return;
    }
    final sig =
        '${widget.sourceManager.duanjuCacheVersion}|${duanjuSources.map((s) => '${s.key}:${s.enabled}:${s.apiUrl}').join('|')}';
    if (!forceRefresh && sig == _lastDuanjuSitesSig) return;
    _lastDuanjuSitesSig = sig;
    final seq = ++_duanjuLoadSeq;
    _isLoadingDuanju = true;
    try {
      final list = await widget.sourceManager.loadDuanjuRecommends(
        limit: 12,
        forceRefresh: forceRefresh,
        allowNetworkProbe: true,
      );
      if (!mounted || seq != _duanjuLoadSeq) return;
      setState(() {
        _isLoadingDuanju = false;
        _duanjuRecommends = list;
      });
    } catch (_) {
      if (!mounted || seq != _duanjuLoadSeq) return;
      setState(() {
        _isLoadingDuanju = false;
      });
    }
  }

  void _syncDefaultFeatured() {
    final items = widget.sourceManager.homeData.items;
    if (items.isEmpty) {
      _metaDebounceTimer?.cancel();
      _featuredItem = null;
      _featuredMeta = null;
      _lastMetaKey = '';
      _heroNotifier.value = (item: null, meta: null);
      return;
    }
    final stillExists = _featuredItem != null &&
        items.any((e) => e.vodKey == _featuredItem!.vodKey);
    if (!stillExists) {
      _selectFeatured(items.first, immediateMeta: true);
    }
  }

  void _selectFeatured(VodItem item, {bool immediateMeta = false}) {
    final sameItem = _featuredItem?.vodKey == item.vodKey;
    _featuredItem = item;
    final key = '${item.title}|${item.year}';
    if (key != _lastMetaKey) {
      _lastMetaKey = key;
      _featuredMeta = null;
      _heroNotifier.value = (item: item, meta: null);
      _metaDebounceTimer?.cancel();
      void runFetch() {
        widget.sourceManager.mediaMetaService
            .fetchMeta(item.title, rawYear: item.year)
            .then((meta) {
          if (!mounted || _lastMetaKey != key) return;
          _featuredMeta = meta;
          _heroNotifier.value = (item: _featuredItem, meta: meta);
        }).catchError((_) {});
      }

      if (immediateMeta) {
        runFetch();
      } else {
        _metaDebounceTimer = Timer(
          const Duration(milliseconds: 85),
          runFetch,
        );
      }
    } else if (!sameItem) {
      _heroNotifier.value = (item: item, meta: _featuredMeta);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final manager = widget.sourceManager;
    final sites = manager.sites;
    final items = manager.homeData.items;
    final history = manager.storage.isInitialized
        ? manager.storage.getWatchHistory()
        : const <WatchHistoryItem>[];
    final isWide = KineoBreakpoints.isWide(context);
    final viewPadding = MediaQuery.paddingOf(context);
    final rightInset = viewPadding.right;
    final topInset = viewPadding.top;
    final bottomInset = viewPadding.bottom;
    final leftPad = isWide ? 32.0 : 16.0;
    final rightPad = (isWide ? 32.0 : 16.0) + rightInset;

    if (sites.isEmpty && items.isEmpty && !manager.isLoadingHome) {
      return _buildOnboarding(p, isWide, viewPadding);
    }

    final hasHeroCandidate =
        (_featuredItem ?? (items.isNotEmpty ? items.first : null)) != null;

    return RefreshIndicator(
      color: p.red,
      backgroundColor: p.surface,
      onRefresh: () async {
        final duanjuTask = _maybeLoadDuanjuRecommends(forceRefresh: true);
        if (mounted) setState(() {});
        await Future.wait([
          manager.loadHome(forceRefresh: true),
          duanjuTask,
        ]);
      },
      child: CustomScrollView(
        key: const PageStorageKey('kineo_home_scroll'),
        controller: _scrollController,
        slivers: [
          if (hasHeroCandidate)
            SliverToBoxAdapter(
              child: ValueListenableBuilder<({VodItem? item, MediaMeta? meta})>(
                valueListenable: _heroNotifier,
                builder: (heroCtx, state, _) {
                  final heroItem =
                      state.item ?? (items.isNotEmpty ? items.first : null);
                  if (heroItem == null) return const SizedBox.shrink();
                  return _buildHeroStage(
                    heroCtx,
                    p,
                    heroItem,
                    state.meta,
                    isWide,
                    topInset,
                    rightInset,
                  );
                },
              ),
            )
          else if (manager.isLoadingHome)
            SliverToBoxAdapter(
              child: SizedBox(
                height: 300,
                child: Center(
                  child: CircularProgressIndicator(color: p.red),
                ),
              ),
            ),

          if (sites.isEmpty && items.isNotEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  leftPad,
                  10,
                  rightPad,
                  4,
                ),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: p.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: p.hairline),
                  ),
                  child: Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        '当前为豆瓣榜单，导入订阅即可播',
                        style: TextStyle(
                          color: p.textSecondary,
                          fontSize: 13,
                        ),
                      ),
                      FilledButton.icon(
                        onPressed: widget.onGoSettings,
                        icon: const Icon(Icons.link_rounded, size: 16),
                        label: const Text('导入订阅'),
                      ),
                      OutlinedButton.icon(
                        onPressed: widget.onGoSettings,
                        icon: const Icon(
                          Icons.qr_code_scanner_rounded,
                          size: 16,
                        ),
                        label: const Text('绑定夸克 4K'),
                      ),
                    ],
                  ),
                ),
              ),
            ),

          if (manager.homeError.isNotEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(leftPad, 8, rightPad, 4),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: p.red.withValues(alpha: p.isDark ? 0.14 : 0.08),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: p.red.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        color: p.red,
                        size: 18,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          manager.homeError,
                          style: TextStyle(
                            color: p.textPrimary,
                            fontSize: 12.5,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () => manager.loadHome(forceRefresh: true),
                        child: const Text('重试'),
                      ),
                    ],
                  ),
                ),
              ),
            ),

          // Continue Watching rail
          if (history.isNotEmpty) ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  leftPad,
                  18,
                  rightPad,
                  12,
                ),
                child: Text(
                  '继续观看',
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: SizedBox(
                height: 254,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  addAutomaticKeepAlives: false,
                  padding: EdgeInsets.fromLTRB(leftPad, 6, rightPad, 0),
                  itemCount: history.length.clamp(0, 16),
                  separatorBuilder: (_, _) => const SizedBox(width: 14),
                  itemBuilder: (_, idx) {
                    final h = history[idx];
                    return PosterCard(
                      key: ValueKey('home_history_${h.vodKey}'),
                      width: 122,
                      title: h.title,
                      posterUrl: h.posterUrl,
                      remarks: h.episodeName,
                      subtitle: h.positionMs > 0
                          ? '已看 ${formatPlaybackTime(h.positionMs)}'
                          : h.siteName,
                      progress: h.progress > 0 ? h.progress : 0.05,
                      isPanSource: widget.sourceManager.isPanSiteKey(h.siteKey) ??
                          (h.panProvider.isNotEmpty ? true : null),
                      onPosterInvalid: (badUrl) => unawaited(
                        widget.sourceManager.reportBrokenHistoryPoster(
                          h.vodKey,
                          badUrl,
                        ),
                      ),
                      onTap: () => widget.onResumeHistory(h),
                    );
                  },
                ),
              ),
            ),
          ],

          // Trending / Recommended wall
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                leftPad,
                16,
                rightPad,
                12,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        Text(
                          '热门推荐',
                          style: TextStyle(
                            color: p.textPrimary,
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(width: 10),
                        if (manager.activeSite != null)
                          Flexible(
                            child: Text(
                              manager.activeSite!.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: p.textSecondary,
                                fontSize: 13,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (manager.isLoadingHome) ...[
                    SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: p.red,
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  if (widget.onOpenBrowse != null)
                    TextButton(
                      key: const ValueKey('home_browse_more_btn'),
                      onPressed: widget.onOpenBrowse,
                      style: TextButton.styleFrom(
                        foregroundColor: p.textSecondary,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text('更多'),
                          SizedBox(width: 2),
                          Icon(Icons.chevron_right_rounded, size: 18),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),

          if (items.isEmpty && !manager.isLoadingHome)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(36),
                child: Center(
                  child: Column(
                    children: [
                      Icon(
                        Icons.movie_filter_outlined,
                        color: p.textMuted,
                        size: 40,
                      ),
                      const SizedBox(height: 10),
                      Text(
                        '暂无推荐片单',
                        style: TextStyle(color: p.textSecondary),
                      ),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: () => manager.loadHome(forceRefresh: true),
                        icon: const Icon(Icons.refresh_rounded, size: 18),
                        label: const Text('刷新片单'),
                      ),
                    ],
                  ),
                ),
              ),
            )
          else
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                leftPad,
                4,
                rightPad,
                widget.onOpenDuanju != null ? 24 : 36 + bottomInset,
              ),
              sliver: SliverGrid(
                gridDelegate: PosterCard.gridDelegate(
                  isWide: isWide,
                  childAspectRatio: 0.56,
                ),
                delegate: SliverChildBuilderDelegate(
                  (_, idx) {
                    final item = items[idx];
                    return PosterCard(
                      title: item.title,
                      posterUrl: item.posterUrl,
                      remarks: item.remarks,
                      score: item.score,
                      playSources: item.playSources,
                      isPanSource:
                          widget.sourceManager.isPanSiteKey(item.siteKey),
                      onHighlight: () => _selectFeatured(item),
                      onTap: () => widget.onOpenDetail(item),
                    );
                  },
                  childCount: items.length,
                  addAutomaticKeepAlives: false,
                ),
              ),
            ),

          // Hot Short Dramas (热门短剧) section below 热门推荐
          if (widget.onOpenDuanju != null) ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(leftPad, 8, rightPad, 12),
                child: Row(
                  children: [
                    Icon(Icons.bolt_rounded, color: p.red, size: 20),
                    const SizedBox(width: 6),
                    Text(
                      '热门短剧',
                      style: TextStyle(
                        color: p.textPrimary,
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    if (_isLoadingDuanju) ...[
                      SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: p.red,
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    TextButton(
                      key: const ValueKey('home_duanju_more_btn'),
                      onPressed: widget.onOpenDuanju,
                      style: TextButton.styleFrom(
                        foregroundColor: p.textSecondary,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text('更多'),
                          SizedBox(width: 2),
                          Icon(Icons.chevron_right_rounded, size: 18),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (_duanjuRecommends.isNotEmpty)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  leftPad,
                  4,
                  rightPad,
                  36 + bottomInset,
                ),
                sliver: SliverGrid(
                  gridDelegate: PosterCard.gridDelegate(
                    isWide: isWide,
                    childAspectRatio: isWide ? 0.52 : 0.49,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (_, idx) {
                      final item = _duanjuRecommends[idx];
                      return PosterCard(
                        key: ValueKey('home_duanju_${item.vodKey}'),
                        title: item.title,
                        posterUrl: item.posterUrl,
                        remarks: item.remarks.isNotEmpty ? item.remarks : '短剧',
                        subtitle: item.siteName,
                        isPanSource:
                            widget.sourceManager.isPanSiteKey(item.siteKey),
                        onTap: () {
                          if (widget.onPlayShortDramaQueue != null) {
                            widget.onPlayShortDramaQueue!(
                              List<VodItem>.unmodifiable(_duanjuRecommends),
                              idx,
                            );
                          } else {
                            (widget.onPlayShortDrama ?? widget.onOpenDetail)(
                              item,
                            );
                          }
                        },
                      );
                    },
                    childCount: _duanjuRecommends.length,
                    addAutomaticKeepAlives: false,
                  ),
                ),
              )
            else if (_isLoadingDuanju)
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    leftPad,
                    4,
                    rightPad,
                    36 + bottomInset,
                  ),
                  child: Container(
                    height: 112,
                    decoration: BoxDecoration(
                      color: p.surface,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: p.hairline),
                    ),
                    child: Center(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: p.red,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Text(
                            '正在加载热门短剧...',
                            style: TextStyle(
                              color: p.textSecondary,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              )
            else
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    leftPad,
                    4,
                    rightPad,
                    36 + bottomInset,
                  ),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                    decoration: BoxDecoration(
                      color: p.surface,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: p.hairline),
                    ),
                    child: Wrap(
                      spacing: 12,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.bolt_rounded,
                              size: 18,
                              color: p.textMuted,
                            ),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                manager.duanjuSources.isEmpty
                                    ? '尚未添加短剧源，添加后即可浏览热门短剧'
                                    : '当前短剧源暂无片单，可前往短剧专区查看',
                                style: TextStyle(
                                  color: p.textSecondary,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ],
                        ),
                        OutlinedButton(
                          onPressed: manager.duanjuSources.isEmpty
                              ? widget.onGoSettings
                              : widget.onOpenDuanju,
                          style: OutlinedButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                          ),
                          child: Text(
                            manager.duanjuSources.isEmpty ? '添加短剧源' : '进入短剧',
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildHeroStage(
    BuildContext context,
    KineoPalette p,
    VodItem item,
    MediaMeta? featuredMeta,
    bool isWide,
    double topInset,
    double rightInset,
  ) {
    final cleanTitle = TitleCleaner.cleanTitle(item.title);
    final score = TitleCleaner.extractScore(item.score) ??
        ((featuredMeta != null && featuredMeta.hasValidRating)
            ? featuredMeta.rating
            : null);
    final year = item.year.isNotEmpty ? item.year : (featuredMeta?.year ?? '');
    final genres = featuredMeta?.genres ?? const <String>[];
    final overview = featuredMeta?.overview.isNotEmpty == true
        ? featuredMeta!.overview
        : item.content;
    final logoUrl = featuredMeta?.clearLogoUrl ?? '';
    final logoHeight = isWide ? 56.0 : 42.0;
    final logoCacheHeight =
        (logoHeight * MediaQuery.devicePixelRatioOf(context))
            .round()
            .clamp(64, 180);
    final cleanRemark = TitleCleaner.cleanRemarks(item.remarks);
    final showRemarkTag = cleanRemark.isNotEmpty &&
        !TitleCleaner.isDuplicateRemarks(cleanRemark, genres);

    return CinemaBackdrop(
      title: cleanTitle,
      posterUrl: item.posterUrl,
      meta: featuredMeta,
      height: (isWide ? 380 : 320) + topInset,
      overlay: Padding(
        padding: EdgeInsets.fromLTRB(
          isWide ? 32 : 18,
          (isWide ? 28 : 20) + topInset,
          (isWide ? 32 : 18) + rightInset,
          20,
        ),
        child: Align(
          alignment: Alignment.bottomLeft,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: isWide ? 520 : double.infinity),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (logoUrl.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: CachedNetworkImage(
                      imageUrl: logoUrl,
                      height: logoHeight,
                      memCacheHeight: logoCacheHeight,
                      maxHeightDiskCache: 240,
                      fit: BoxFit.contain,
                      alignment: Alignment.centerLeft,
                      errorWidget: (_, _, _) => Text(
                        cleanTitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: p.textPrimary,
                          fontSize: isWide ? 32 : 24,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  )
                else
                  Text(
                    cleanTitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: p.textPrimary,
                      fontSize: isWide ? 32 : 24,
                      fontWeight: FontWeight.w800,
                      height: 1.15,
                    ),
                  ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    if (score != null)
                      _HeroTag(
                        label: '★ ${score.toStringAsFixed(1)}',
                        color: p.gold,
                        bg: p.gold.withValues(alpha: p.isDark ? 0.16 : 0.14),
                      ),
                    if (year.isNotEmpty) _HeroTag(label: year),
                    for (final g in genres.take(3)) _HeroTag(label: g),
                    if (showRemarkTag) _HeroTag(label: cleanRemark),
                  ],
                ),
                if (overview.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    overview,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: p.textSecondary,
                      fontSize: 13.5,
                      height: 1.5,
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                Row(
                  children: [
                    FilledButton.icon(
                      onPressed: () => widget.onPlayItem(item),
                      icon: const Icon(Icons.play_arrow_rounded, size: 20),
                      label: const Text('立即播放'),
                    ),
                    const SizedBox(width: 12),
                    OutlinedButton.icon(
                      onPressed: () => widget.onOpenDetail(item),
                      style: OutlinedButton.styleFrom(
                        backgroundColor: p.heroOutlinedBg,
                      ),
                      icon: const Icon(Icons.info_outline_rounded, size: 18),
                      label: const Text('更多详情'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildOnboarding(
    KineoPalette p,
    bool isWide,
    EdgeInsets viewPadding,
  ) {
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          isWide ? 40 : 20,
          (isWide ? 40 : 20) + viewPadding.top,
          (isWide ? 40 : 20) + viewPadding.right,
          (isWide ? 40 : 20) + viewPadding.bottom,
        ),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 640),
          padding: EdgeInsets.all(isWide ? 36 : 24),
          decoration: BoxDecoration(
            color: p.surface,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: p.hairline),
            boxShadow: [
              BoxShadow(
                color: p.shadowColor,
                blurRadius: p.isDark ? 36 : 24,
                offset: const Offset(0, 14),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const KineoBrandMark(logoSize: 42, fontSize: 24),
              const SizedBox(height: 18),
              Text(
                '欢迎来到 Kineo 私人影院',
                style: TextStyle(
                  color: p.textPrimary,
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 20),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  FilledButton.icon(
                    onPressed: widget.onGoSettings,
                    icon: const Icon(Icons.link_rounded, size: 19),
                    label: const Text('导入订阅'),
                  ),
                  OutlinedButton.icon(
                    onPressed: widget.onGoSettings,
                    icon: const Icon(Icons.add_circle_outline_rounded, size: 19),
                    label: const Text('添加网盘站'),
                  ),
                  OutlinedButton.icon(
                    onPressed: widget.onGoSettings,
                    icon: const Icon(Icons.qr_code_scanner_rounded, size: 19),
                    label: const Text('绑定夸克 4K'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HeroTag extends StatelessWidget {
  const _HeroTag({
    required this.label,
    this.color,
    this.bg,
  });

  final String label;
  final Color? color;
  final Color? bg;

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
      decoration: BoxDecoration(
        color: bg ?? p.heroTagBg,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: p.hairline),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color ?? p.textPrimary,
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
