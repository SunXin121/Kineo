import 'dart:async';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/danmaku/danmaku_models.dart';
import '../../core/danmaku/danmaku_url_resolver.dart';
import '../../core/history/play_record_matcher.dart';
import '../../core/metadata/media_meta_service.dart';
import '../../core/models/playback_models.dart' as kineo_models
    show EpisodeProgressEntry, SearchChunk, SubtitleTrack;
import '../../core/models/vod_item.dart';
import '../../core/sources/source_manager.dart';
import '../../core/utils/poster_url_sanitizer.dart';
import '../../core/utils/title_cleaner.dart';
import '../pages/detail_page.dart';
import '../theme/kineo_theme.dart';
import 'danmaku_panel.dart';
import 'pansou_panel.dart';

enum PlayerRightTab { episodes, recommends, sources, danmaku }

/// MoonTV-Desktop style 3-tab right-hand player panel (`选集` | `换源` | `弹幕`).
///
/// Consolidates episode selection, route/line switching, multi-site + PanSou
/// source switching, external cloud subtitles, and complete danmaku matching,
/// styling, and filtering into a single docked panel so the video player's
/// bottom OSD stays uncluttered.
class PlayerRightPanel extends StatefulWidget {
  const PlayerRightPanel({
    super.key,
    required this.sourceManager,
    required this.vod,
    required this.routeIndex,
    required this.episodeIndex,
    required this.activeTab,
    required this.onTabChange,
    required this.onSelectRoute,
    required this.onSelectEpisode,
    required this.onSwitchVod,
    required this.episodeProgress,
    required this.externalSubtitles,
    required this.isLoadingExternalSubtitles,
    required this.activeExternalSubUrl,
    required this.onSelectExternalSubtitle,
    required this.danmakuInfo,
    required this.danmakuRenderedCount,
    required this.danmakuMatching,
    required this.danmakuVisible,
    required this.danmakuStatusNote,
    required this.danmakuSettings,
    required this.danmakuMediaKey,
    required this.durationSec,
    required this.onDanmakuSettingsChanged,
    required this.onDanmakuLoaded,
    required this.onToggleDanmakuVisible,
    required this.onDanmakuFiltersUpdated,
    this.onOpenCloudSettings,
    this.isLoadingEpisodes = false,
    this.isShortDrama = false,
    this.flatSurface = false,
    this.shortDramaQueue = const [],
    this.shortDramaQueueIndex = 0,
    this.isLoadingShortDramaQueue = false,
    this.onSelectShortDrama,
    this.onRefreshShortDramaQueue,
  });

  final SourceManager sourceManager;
  final VodItem vod;
  final int routeIndex;
  final int episodeIndex;
  final PlayerRightTab activeTab;
  final ValueChanged<PlayerRightTab> onTabChange;
  final ValueChanged<int> onSelectRoute;
  final ValueChanged<int> onSelectEpisode;
  final Future<void> Function(VodItem newVod) onSwitchVod;
  final Map<String, kineo_models.EpisodeProgressEntry> episodeProgress;
  final List<kineo_models.SubtitleTrack> externalSubtitles;
  final bool isLoadingExternalSubtitles;
  final String activeExternalSubUrl;
  final ValueChanged<kineo_models.SubtitleTrack> onSelectExternalSubtitle;

  // Danmaku bindings
  final DanmakuLoadedInfo? danmakuInfo;
  final int danmakuRenderedCount;
  final bool danmakuMatching;
  final bool danmakuVisible;
  final String danmakuStatusNote;
  final DanmakuSettings danmakuSettings;
  final String danmakuMediaKey;
  final double? durationSec;
  final ValueChanged<DanmakuSettings> onDanmakuSettingsChanged;
  final ValueChanged<DanmakuLoadResult> onDanmakuLoaded;
  final VoidCallback onToggleDanmakuVisible;
  final Future<void> Function() onDanmakuFiltersUpdated;
  final VoidCallback? onOpenCloudSettings;
  final bool isLoadingEpisodes;
  final bool isShortDrama;
  final bool flatSurface;
  final List<VodItem> shortDramaQueue;
  final int shortDramaQueueIndex;
  final bool isLoadingShortDramaQueue;
  final ValueChanged<int>? onSelectShortDrama;
  final VoidCallback? onRefreshShortDramaQueue;

  @override
  State<PlayerRightPanel> createState() => _PlayerRightPanelState();
}

class _PlayerRightPanelState extends State<PlayerRightPanel> {
  static const int _defaultEpisodesPerPage = 50;
  static const int _shortDramaEpisodesPerPage = 30;

  int get _episodesPerPage => widget.isShortDrama
      ? _shortDramaEpisodesPerPage
      : _defaultEpisodesPerPage;

  bool _descending = false;
  late bool _gridView;
  int _currentPage = 0;
  bool _subsExpanded = false;

  // Multi-site source switch state (Tab 2)
  late final TextEditingController _sourceSearchCtrl;
  bool _multiSiteExpanded = true;
  bool _searchingSites = false;
  bool _hasSearchedSites = false;
  String _lastSearchedTitle = '';
  StreamSubscription<kineo_models.SearchChunk>? _searchSub;
  List<({VodItem item, bool isPanSite})> _siteCandidates = const [];
  String? _switchingCandidateKey;

  PlaySource? get _activeSource {
    if (widget.vod.playSources.isEmpty) return null;
    final safe = widget.routeIndex.clamp(0, widget.vod.playSources.length - 1);
    return widget.vod.playSources[safe];
  }

  List<PlayEpisode> get _episodes => _activeSource?.episodes ?? const [];

  String get _cleanTitle {
    final cleaned = TitleCleaner.cleanTitle(widget.vod.title);
    return cleaned.isNotEmpty ? cleaned : widget.vod.title.trim();
  }

  bool _defaultGridMode(List<PlayEpisode> eps) {
    if (widget.isShortDrama && eps.length >= 2) return true;
    if (eps.length < 6) return false;
    // Sample up to 24 evenly spaced episodes instead of regex-parsing 2,000+
    // filenames synchronously on panel initialization.
    final step = math.max(1, eps.length ~/ 24);
    var sampled = 0;
    var numbered = 0;
    for (var i = 0; i < eps.length; i += step) {
      sampled++;
      final ep = eps[i];
      final parsed = PlayRecordMatcher.parseEpisodeFromName(
        ep.panFileName.isNotEmpty ? ep.panFileName : ep.name,
      );
      if (parsed.episode != null || ep.name.trim().length <= 10) {
        numbered++;
      }
    }
    return sampled > 0 && numbered >= (sampled * 0.5).ceil();
  }

  @override
  void initState() {
    super.initState();
    _gridView = _defaultGridMode(_episodes);
    _currentPage = widget.episodeIndex ~/ _episodesPerPage;
    _sourceSearchCtrl = TextEditingController(text: _cleanTitle);
    if (widget.activeTab == PlayerRightTab.sources) {
      _maybeAutoSearchSites();
    }
  }

  @override
  void didUpdateWidget(covariant PlayerRightPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.vod.vodKey != widget.vod.vodKey ||
        oldWidget.routeIndex != widget.routeIndex) {
      _gridView = _defaultGridMode(_episodes);
      _currentPage = widget.episodeIndex ~/ _episodesPerPage;
    } else if (oldWidget.episodeIndex != widget.episodeIndex) {
      _currentPage = widget.episodeIndex ~/ _episodesPerPage;
    }

    if (oldWidget.vod.title != widget.vod.title) {
      final nextClean = _cleanTitle;
      if (_sourceSearchCtrl.text.trim() != nextClean) {
        _sourceSearchCtrl.text = nextClean;
      }
      _hasSearchedSites = false;
      _siteCandidates = const [];
      _lastSearchedTitle = '';
    }

    if (widget.activeTab == PlayerRightTab.sources &&
        (oldWidget.activeTab != PlayerRightTab.sources ||
            !_hasSearchedSites)) {
      _maybeAutoSearchSites();
    }
  }

  @override
  void dispose() {
    _searchSub?.cancel();
    _sourceSearchCtrl.dispose();
    super.dispose();
  }

  void _maybeAutoSearchSites() {
    final kw = _cleanTitle;
    if (kw.isEmpty ||
        kw.startsWith('夸克分享') ||
        kw.startsWith('UC') ||
        kw.contains('://')) {
      return;
    }
    if (_lastSearchedTitle == kw && (_hasSearchedSites || _searchingSites)) {
      return;
    }
    final isShortDramaPool = (widget.isShortDrama ||
            widget.sourceManager.isDuanjuSiteKey(widget.vod.siteKey)) &&
        widget.sourceManager.duanjuSources.isNotEmpty;
    if (!isShortDramaPool && widget.sourceManager.sites.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _runSiteSearch(kw);
      }
    });
  }

  void _runSiteSearch(String rawKeyword) {
    final kw = rawKeyword.trim();
    if (kw.isEmpty) return;
    _searchSub?.cancel();
    _lastSearchedTitle = kw;

    final targetNorm = TitleCleaner.normalizeKey(kw);
    final seen = <String>{};
    final collected = <({VodItem item, bool isPanSite})>[];

    setState(() {
      _searchingSites = true;
      _hasSearchedSites = true;
      _siteCandidates = const [];
    });

    final useDuanjuSources = (widget.isShortDrama ||
            widget.sourceManager.isDuanjuSiteKey(widget.vod.siteKey)) &&
        widget.sourceManager.duanjuSources.isNotEmpty;
    _searchSub = widget.sourceManager
        .aggregateSearch(
          kw,
          sitesOverride:
              useDuanjuSources ? widget.sourceManager.duanjuSources : null,
        )
        .listen(
      (chunk) {
        if (!mounted) return;
        if (chunk.completed) {
          setState(() => _searchingSites = false);
          return;
        }
        var added = false;
        for (final item in chunk.items) {
          if (!seen.add(item.vodKey)) continue;
          collected.add((item: item, isPanSite: chunk.isPanSite));
          added = true;
        }
        if (added) {
          collected.sort((a, b) {
            final aCur = a.item.vodKey == widget.vod.vodKey ? 1 : 0;
            final bCur = b.item.vodKey == widget.vod.vodKey ? 1 : 0;
            if (aCur != bCur) return bCur - aCur;

            final aNorm = TitleCleaner.normalizeKey(
              TitleCleaner.cleanTitle(a.item.title),
            );
            final bNorm = TitleCleaner.normalizeKey(
              TitleCleaner.cleanTitle(b.item.title),
            );
            final aExact = aNorm == targetNorm ? 1 : 0;
            final bExact = bNorm == targetNorm ? 1 : 0;
            if (aExact != bExact) return bExact - aExact;

            final preferPan = widget.sourceManager.hasCloudDriveBound;
            if (a.isPanSite != b.isPanSite) {
              if (preferPan) return a.isPanSite ? -1 : 1;
              return a.isPanSite ? 1 : -1;
            }
            return 0;
          });
          setState(() => _siteCandidates = List.of(collected));
        }
      },
      onError: (_) {
        if (mounted) setState(() => _searchingSites = false);
      },
      onDone: () {
        if (mounted) setState(() => _searchingSites = false);
      },
    );
  }

  Future<void> _selectSiteCandidate(VodItem candidate) async {
    if (_switchingCandidateKey != null) return;
    if (candidate.vodKey == widget.vod.vodKey) return;
    setState(() => _switchingCandidateKey = candidate.vodKey);
    try {
      final detailed = candidate.playSources.isNotEmpty
          ? candidate
          : await widget.sourceManager.loadDetail(
              candidate,
              expandPanShares: true,
            );
      if (!mounted) return;
      if (detailed.playSources.isEmpty) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text('「${candidate.siteName}」暂无可播放线路')),
        );
        return;
      }
      await widget.onSwitchVod(detailed);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text('切换至 ${candidate.siteName} 失败：$e')),
        );
      }
    } finally {
      if (mounted) setState(() => _switchingCandidateKey = null);
    }
  }

  String _shortEpisodeLabel(PlayEpisode ep, int index) {
    final parsed = PlayRecordMatcher.parseEpisodeFromName(
      ep.panFileName.isNotEmpty ? ep.panFileName : ep.name,
    );
    if (parsed.isOva) {
      return parsed.episode != null ? 'SP${parsed.episode}' : 'SP${index + 1}';
    }
    if (parsed.episode != null) {
      return '${parsed.episode}';
    }
    final raw = ep.name.trim();
    if (raw.isNotEmpty && raw.length <= 6) {
      return raw;
    }
    return '${index + 1}';
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final eps = _episodes;
    final currentEp = (eps.isNotEmpty &&
            widget.episodeIndex >= 0 &&
            widget.episodeIndex < eps.length)
        ? eps[widget.episodeIndex]
        : null;
    final parsedCurEp = currentEp != null
        ? PlayRecordMatcher.parseEpisodeFromName(
            currentEp.panFileName.isNotEmpty
                ? currentEp.panFileName
                : currentEp.name,
          )
        : (season: null, episode: null, isOva: false);

    return Container(
      decoration: widget.flatSurface
          ? null
          : BoxDecoration(
              color: p.surface.withValues(alpha: p.isDark ? 0.92 : 0.96),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: p.hairlineStrong),
              boxShadow: p.isDark
                  ? const []
                  : [
                      BoxShadow(
                        color: p.shadowColor.withValues(alpha: 0.08),
                        blurRadius: 16,
                        offset: const Offset(0, 4),
                      ),
                    ],
            ),
      child: ClipRRect(
        borderRadius:
            widget.flatSurface ? BorderRadius.zero : BorderRadius.circular(13),
        child: Column(
          children: [
            // Seamless Tab Header (选集 | [连刷] | 换源 | 弹幕)
            Container(
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: p.hairline)),
              ),
              child: Row(
                children: [
                  _TabHeaderButton(
                    key: const ValueKey('player_tab_episodes'),
                    label: '选集',
                    badge: eps.length > 1 ? '${eps.length}' : null,
                    active: widget.activeTab == PlayerRightTab.episodes,
                    onTap: () => widget.onTabChange(PlayerRightTab.episodes),
                  ),
                  if (widget.isShortDrama && widget.onSelectShortDrama != null)
                    _TabHeaderButton(
                      key: const ValueKey('player_tab_recommends'),
                      label: '连刷',
                      badge: widget.shortDramaQueue.length > 1
                          ? '${widget.shortDramaQueue.length}'
                          : null,
                      active: widget.activeTab == PlayerRightTab.recommends,
                      onTap: () =>
                          widget.onTabChange(PlayerRightTab.recommends),
                    ),
                  _TabHeaderButton(
                    key: const ValueKey('player_tab_sources'),
                    label: '换源',
                    badge: _siteCandidates.isNotEmpty
                        ? '${_siteCandidates.length}'
                        : null,
                    active: widget.activeTab == PlayerRightTab.sources,
                    onTap: () => widget.onTabChange(PlayerRightTab.sources),
                  ),
                  _TabHeaderButton(
                    key: const ValueKey('player_tab_danmaku'),
                    label: '弹幕',
                    badge: widget.danmakuInfo != null
                        ? '${widget.danmakuRenderedCount}'
                        : null,
                    active: widget.activeTab == PlayerRightTab.danmaku,
                    onTap: () => widget.onTabChange(PlayerRightTab.danmaku),
                  ),
                ],
              ),
            ),

            // Tab Body
            Expanded(
              child: switch (widget.activeTab) {
                PlayerRightTab.episodes => _buildEpisodesTab(p, eps),
                PlayerRightTab.recommends =>
                  (widget.isShortDrama && widget.onSelectShortDrama != null)
                      ? _buildShortDramaRecommendsTab(p)
                      : _buildEpisodesTab(p, eps),
                PlayerRightTab.sources => _buildSourcesTab(p),
                PlayerRightTab.danmaku => Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                    child: DanmakuEmbeddedPanel(
                      danmakuService: widget.sourceManager.danmakuService,
                      mediaTitle: _cleanTitle,
                      fileName: currentEp == null
                          ? ''
                          : (currentEp.panFileName.isNotEmpty
                              ? currentEp.panFileName
                              : currentEp.name),
                      year: widget.vod.year,
                      episodeIndex: widget.episodeIndex,
                      episodeNumber: parsedCurEp.episode,
                      seasonNumber: parsedCurEp.season ??
                          PlayRecordMatcher.extractSeasonHint(widget.vod.title),
                      totalFiles: eps.isNotEmpty ? eps.length : 1,
                      mediaKey: widget.danmakuMediaKey,
                      durationSec: widget.durationSec,
                      sourceDanmakuUrl: currentEp == null
                          ? ''
                          : DanmakuSourceUrlResolver.resolve(
                              vod: widget.vod,
                              episode: currentEp,
                              site: widget.sourceManager
                                  .siteByKey(widget.vod.siteKey),
                              episodeIndex: widget.episodeIndex,
                              episodeNumber: parsedCurEp.episode,
                              seasonNumber: parsedCurEp.season ??
                                  PlayRecordMatcher.extractSeasonHint(
                                    widget.vod.title,
                                  ),
                              cleanTitle: _cleanTitle,
                            ),
                      sourceDanmakuLabel: widget.vod.siteName.trim().isNotEmpty
                          ? '${widget.vod.siteName.trim()} · 弹幕'
                          : '站源弹幕',
                      preferShortDramaSource: widget.isShortDrama,
                      loadedInfo: widget.danmakuInfo,
                      renderedCount: widget.danmakuRenderedCount,
                      isMatching: widget.danmakuMatching,
                      visible: widget.danmakuVisible,
                      statusNote: widget.danmakuStatusNote,
                      settings: widget.danmakuSettings,
                      onSettingsChanged: widget.onDanmakuSettingsChanged,
                      onDanmakuLoaded: widget.onDanmakuLoaded,
                      onToggleVisible: widget.onToggleDanmakuVisible,
                      onFiltersUpdated: widget.onDanmakuFiltersUpdated,
                    ),
                  ),
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildShortDramaRecommendsTab(KineoPalette p) {
    final queue = widget.shortDramaQueue;
    final activeIdx = widget.shortDramaQueueIndex;
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: p.hairline)),
          ),
          child: Row(
            children: [
              Icon(Icons.bolt_rounded, size: 15, color: p.red),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  queue.length > 1
                      ? '推荐连刷队列（共 ${queue.length} 部）'
                      : '推荐连刷短剧',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: p.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (widget.isLoadingShortDramaQueue)
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: p.red,
                  ),
                )
              else if (widget.onRefreshShortDramaQueue != null)
                InkWell(
                  key: const ValueKey('short_drama_refresh_queue_btn'),
                  borderRadius: BorderRadius.circular(8),
                  onTap: widget.onRefreshShortDramaQueue,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 3,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.refresh_rounded,
                          size: 13.5,
                          color: p.textSecondary,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          '加载更多',
                          style: TextStyle(
                            color: p.textSecondary,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: queue.isEmpty
              ? Center(
                  child: widget.isLoadingShortDramaQueue
                      ? CircularProgressIndicator(color: p.red)
                      : Text(
                          '暂无推荐短剧',
                          style: TextStyle(color: p.textMuted, fontSize: 13),
                        ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(10),
                  addAutomaticKeepAlives: false,
                  itemCount: queue.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (_, idx) {
                    final item = queue[idx];
                    final isCurrent = idx == activeIdx;
                    final isUpNext = idx == activeIdx + 1;
                    final cleanTitle = TitleCleaner.cleanTitle(item.title);
                    final title =
                        cleanTitle.isNotEmpty ? cleanTitle : item.title.trim();
                    final posterUrl =
                        PosterUrlSanitizer.sanitize(item.posterUrl);
                    return InkWell(
                      key: ValueKey('short_drama_queue_item_$idx'),
                      borderRadius: BorderRadius.circular(10),
                      onTap: () {
                        if (!isCurrent) {
                          widget.onSelectShortDrama?.call(idx);
                        }
                      },
                      child: Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: isCurrent
                              ? p.red.withValues(alpha: p.isDark ? 0.16 : 0.09)
                              : p.surfaceElevated,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: isCurrent
                                ? p.red.withValues(alpha: 0.65)
                                : (isUpNext
                                    ? p.gold.withValues(alpha: 0.45)
                                    : p.hairline),
                          ),
                        ),
                        child: Row(
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(7),
                              child: SizedBox(
                                width: 42,
                                height: 58,
                                child: posterUrl.isNotEmpty
                                    ? CachedNetworkImage(
                                        imageUrl: posterUrl,
                                        httpHeaders:
                                            MediaMetaService.imageHeadersFor(
                                          posterUrl,
                                        ),
                                        memCacheWidth: 120,
                                        fit: BoxFit.cover,
                                        errorWidget: (_, _, _) => ColoredBox(
                                          color: p.surface,
                                          child: Icon(
                                            Icons.bolt_rounded,
                                            size: 18,
                                            color: p.red.withValues(alpha: 0.7),
                                          ),
                                        ),
                                      )
                                    : ColoredBox(
                                        color: p.surface,
                                        child: Icon(
                                          Icons.bolt_rounded,
                                          size: 18,
                                          color: p.red.withValues(alpha: 0.7),
                                        ),
                                      ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Row(
                                    children: [
                                      if (isCurrent) ...[
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 5,
                                            vertical: 1.5,
                                          ),
                                          decoration: BoxDecoration(
                                            color: p.red,
                                            borderRadius:
                                                BorderRadius.circular(4),
                                          ),
                                          child: const Text(
                                            '正在播放',
                                            style: TextStyle(
                                              color: Colors.white,
                                              fontSize: 9.5,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 5),
                                      ] else if (isUpNext) ...[
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 5,
                                            vertical: 1.5,
                                          ),
                                          decoration: BoxDecoration(
                                            color: p.gold
                                                .withValues(alpha: 0.20),
                                            borderRadius:
                                                BorderRadius.circular(4),
                                            border: Border.all(
                                              color: p.gold
                                                  .withValues(alpha: 0.5),
                                            ),
                                          ),
                                          child: Text(
                                            '下一部',
                                            style: TextStyle(
                                              color: p.gold,
                                              fontSize: 9.5,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 5),
                                      ],
                                      Expanded(
                                        child: Text(
                                          title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: isCurrent
                                                ? (p.isDark
                                                    ? Colors.white
                                                    : p.red)
                                                : p.textPrimary,
                                            fontSize: 13,
                                            fontWeight: isCurrent || isUpNext
                                                ? FontWeight.w700
                                                : FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 5),
                                  Row(
                                    children: [
                                      if (item.remarks.trim().isNotEmpty) ...[
                                        Flexible(
                                          child: Text(
                                            item.remarks.trim(),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: p.textSecondary,
                                              fontSize: 11,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                      ],
                                      if (item.siteName.trim().isNotEmpty)
                                        Text(
                                          item.siteName.trim(),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: p.textMuted,
                                            fontSize: 10.5,
                                          ),
                                        ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 6),
                            Icon(
                              isCurrent
                                  ? Icons.graphic_eq_rounded
                                  : Icons.play_circle_outline_rounded,
                              size: 18,
                              color: isCurrent ? p.red : p.textMuted,
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  String _sharedRoutePrefix(List<PlaySource> sources) {
    if (sources.length < 2) return '';
    String? prefix;
    for (final src in sources) {
      final sepIdx = src.name.indexOf(' · ');
      if (sepIdx <= 0) return '';
      final pfx = src.name.substring(0, sepIdx).trim();
      final suffix = src.name.substring(sepIdx + 3).trim();
      if (pfx.isEmpty || suffix.isEmpty) return '';
      if (prefix == null) {
        prefix = pfx;
      } else if (prefix != pfx) {
        return '';
      }
    }
    return prefix ?? '';
  }

  Widget _buildRouteSwitcher(KineoPalette p) {
    final sources = widget.vod.playSources;
    final sharedPrefix = _sharedRoutePrefix(sources);

    Widget buildChip(int i) {
      final src = sources[i];
      final active = i == widget.routeIndex;
      final shortName = sharedPrefix.isNotEmpty
          ? src.name.substring(sharedPrefix.length + 3).trim()
          : src.name.trim();
      final displayText = '$shortName ${src.episodes.length}';
      return Tooltip(
        message: '${src.name}（共 ${src.episodes.length} 集）',
        waitDuration: const Duration(milliseconds: 350),
        child: InkWell(
          key: ValueKey('player_route_chip_$i'),
          borderRadius: BorderRadius.circular(14),
          onTap: () => widget.onSelectRoute(i),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: active ? p.red : p.surfaceElevated,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: active ? p.red : p.hairline),
            ),
            child: Text(
              displayText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: active ? Colors.white : p.textPrimary,
                fontSize: 11,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: p.hairline)),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 116),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (sharedPrefix.isNotEmpty) ...[
                Row(
                  children: [
                    Icon(Icons.layers_rounded, size: 13, color: p.red),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        '$sharedPrefix · 清晰度/版本',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: p.textSecondary,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
              ],
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (sharedPrefix.isEmpty)
                    Icon(Icons.layers_rounded, size: 14, color: p.red),
                  for (var i = 0; i < sources.length; i++) buildChip(i),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEpisodesTab(KineoPalette p, List<PlayEpisode> eps) {
    final total = eps.length;
    final pageCount = total == 0 ? 1 : (total / _episodesPerPage).ceil();
    final safePage = _currentPage.clamp(0, pageCount - 1);
    final startIdx = safePage * _episodesPerPage;
    final endIdx = (startIdx + _episodesPerPage).clamp(0, total);
    final visibleCount = endIdx - startIdx;

    return Column(
      children: [
        // Multi-line / Quality Version Switcher (auto-wrapping so all options remain visible)
        if (widget.vod.playSources.length > 1) _buildRouteSwitcher(p),

        // Virtualized Batch Range Tabs + Reverse Sort + Grid/List Toggle
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: p.hairline)),
          ),
          child: Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 31,
                  child: ListView.builder(
                    scrollDirection: Axis.horizontal,
                    addAutomaticKeepAlives: false,
                    itemCount: pageCount,
                    itemBuilder: (_, page) => InkWell(
                      borderRadius: BorderRadius.circular(6),
                      onTap: () => setState(() => _currentPage = page),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          border: Border(
                            bottom: BorderSide(
                              color: page == safePage
                                  ? p.red
                                  : Colors.transparent,
                              width: 2,
                            ),
                          ),
                        ),
                        child: Text(
                          total == 0
                              ? '0'
                              : '${page * _episodesPerPage + 1}-${((page + 1) * _episodesPerPage).clamp(1, total)}',
                          style: TextStyle(
                            color:
                                page == safePage ? p.red : p.textSecondary,
                            fontSize: 12,
                            fontWeight: page == safePage
                                ? FontWeight.w700
                                : FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              IconButton(
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                onPressed: () => setState(() => _descending = !_descending),
                icon: Icon(
                  Icons.swap_vert_rounded,
                  size: 16,
                  color: _descending ? p.red : p.textSecondary,
                ),
                tooltip: _descending ? '切换正序' : '切换倒序',
              ),
              IconButton(
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                onPressed: () => setState(() => _gridView = !_gridView),
                icon: Icon(
                  _gridView
                      ? Icons.view_list_rounded
                      : Icons.grid_view_rounded,
                  size: 16,
                  color: p.textSecondary,
                ),
                tooltip: _gridView ? '切换列表视图' : '切换网格视图',
              ),
            ],
          ),
        ),

        // Episode Grid / List
        Expanded(
          child: total == 0
              ? Center(
                  child: widget.isLoadingEpisodes
                      ? Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              width: 15,
                              height: 15,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: p.red,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '正在加载剧集列表...',
                              style: TextStyle(
                                color: p.textSecondary,
                                fontSize: 13,
                              ),
                            ),
                          ],
                        )
                      : Text(
                          '当前线路暂无分集',
                          style: TextStyle(color: p.textMuted, fontSize: 13),
                        ),
                )
              : _gridView
                  ? _buildEpisodeGrid(p, eps, startIdx, endIdx, visibleCount)
                  : _buildEpisodeList(p, eps, startIdx, endIdx, visibleCount),
        ),

        // Collapsible External Subtitles Tray (matching moontv-desktop)
        if (widget.isLoadingExternalSubtitles ||
            widget.externalSubtitles.isNotEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: p.hairline)),
              color: p.surfaceElevated.withValues(alpha: 0.45),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                InkWell(
                  onTap: () => setState(() => _subsExpanded = !_subsExpanded),
                  child: Row(
                    children: [
                      Icon(Icons.subtitles_rounded, size: 15, color: p.gold),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          widget.isLoadingExternalSubtitles &&
                                  widget.externalSubtitles.isEmpty
                              ? '正在发现网盘外挂字幕...'
                              : '外挂字幕 (${widget.externalSubtitles.length})',
                          style: TextStyle(
                            color: p.textPrimary,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (widget.isLoadingExternalSubtitles)
                        SizedBox(
                          width: 12,
                          height: 12,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.8,
                            color: p.gold,
                          ),
                        )
                      else
                        Icon(
                          _subsExpanded
                              ? Icons.keyboard_arrow_down_rounded
                              : Icons.keyboard_arrow_up_rounded,
                          size: 18,
                          color: p.textSecondary,
                        ),
                    ],
                  ),
                ),
                if (_subsExpanded && widget.externalSubtitles.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 112),
                    child: ListView.separated(
                      shrinkWrap: true,
                      addAutomaticKeepAlives: false,
                      itemCount: widget.externalSubtitles.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 4),
                      itemBuilder: (_, idx) {
                        final sub = widget.externalSubtitles[idx];
                        final active = widget.activeExternalSubUrl == sub.url;
                        return InkWell(
                          borderRadius: BorderRadius.circular(8),
                          onTap: () => widget.onSelectExternalSubtitle(sub),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: active
                                  ? p.red.withValues(alpha: 0.16)
                                  : p.surface,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: active ? p.red : p.hairline,
                              ),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    sub.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color:
                                          active ? p.red : p.textPrimary,
                                      fontSize: 11.5,
                                      fontWeight: active
                                          ? FontWeight.w700
                                          : FontWeight.w500,
                                    ),
                                  ),
                                ),
                                if (active)
                                  Icon(
                                    Icons.check_rounded,
                                    size: 14,
                                    color: p.red,
                                  ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildEpisodeGrid(
    KineoPalette p,
    List<PlayEpisode> eps,
    int startIdx,
    int endIdx,
    int visibleCount,
  ) {
    final shortDrama = widget.isShortDrama;
    return GridView.builder(
      padding: const EdgeInsets.all(12),
      addAutomaticKeepAlives: false,
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: shortDrama ? 66 : 74,
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
        childAspectRatio: shortDrama ? 1.25 : 1.55,
      ),
      itemCount: visibleCount,
      itemBuilder: (_, i) {
        final idx = _descending ? (endIdx - 1 - i) : (startIdx + i);
        final ep = eps[idx];
        final isActive = idx == widget.episodeIndex;
        final prog = widget.episodeProgress['$idx'];
        final pct = prog?.progress ?? 0.0;
        final watched = pct >= 0.9;
        final fullName =
            ep.panFileName.isNotEmpty ? ep.panFileName : ep.name;
        final label = _shortEpisodeLabel(ep, idx);

        return Tooltip(
          message: pct > 0.02
              ? '$fullName · 已看 ${(pct * 100).round()}%'
              : fullName,
          waitDuration: const Duration(milliseconds: 350),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () {
              if (!isActive) widget.onSelectEpisode(idx);
            },
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Container(
                decoration: BoxDecoration(
                  color: isActive ? p.red : p.surfaceElevated,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: isActive ? p.red : p.hairline,
                  ),
                ),
                child: Stack(
                  children: [
                    Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: isActive ? Colors.white : p.textPrimary,
                            fontSize: 12.5,
                            fontWeight:
                                isActive ? FontWeight.w700 : FontWeight.w500,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                    if (isActive)
                      Positioned(
                        top: shortDrama ? 3 : 4,
                        right: shortDrama ? 3 : 4,
                        child: shortDrama
                            ? const Icon(
                                Icons.graphic_eq_rounded,
                                size: 12,
                                color: Colors.white,
                              )
                            : const SizedBox(
                                width: 5,
                                height: 5,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                              ),
                      )
                    else if (watched)
                      Positioned(
                        top: 3,
                        right: 3,
                        child: Icon(
                          Icons.check_rounded,
                          size: 11,
                          color: p.success,
                        ),
                      ),
                    if (!isActive && pct > 0.02)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: LinearProgressIndicator(
                          value: pct,
                          minHeight: 2.5,
                          backgroundColor: Colors.transparent,
                          valueColor: AlwaysStoppedAnimation<Color>(p.red),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildEpisodeList(
    KineoPalette p,
    List<PlayEpisode> eps,
    int startIdx,
    int endIdx,
    int visibleCount,
  ) {
    final src = _activeSource;
    return ListView.separated(
      padding: const EdgeInsets.all(10),
      addAutomaticKeepAlives: false,
      itemCount: visibleCount,
      separatorBuilder: (_, _) => const SizedBox(height: 6),
      itemBuilder: (_, i) {
        final idx = _descending ? (endIdx - 1 - i) : (startIdx + i);
        final ep = eps[idx];
        final isActive = idx == widget.episodeIndex;
        final prog = widget.episodeProgress['$idx'];
        final pct = prog?.progress ?? 0.0;
        final watched = pct >= 0.9;
        final fullName =
            ep.panFileName.isNotEmpty ? ep.panFileName : ep.name;
        final displayLabel = DetailPage.formatEpisodeChipLabel(
          ep,
          source: src,
          index: idx,
          maxLen: 36,
        );

        return Tooltip(
          message: fullName,
          waitDuration: const Duration(milliseconds: 350),
          child: InkWell(
            borderRadius: BorderRadius.circular(9),
            onTap: () {
              if (!isActive) widget.onSelectEpisode(idx);
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: isActive ? p.red : p.surfaceElevated,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(
                  color: isActive ? p.red : p.hairline,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        constraints: const BoxConstraints(minWidth: 24),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: isActive
                              ? Colors.white.withValues(alpha: 0.2)
                              : p.surface,
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          _shortEpisodeLabel(ep, idx),
                          style: TextStyle(
                            color: isActive ? Colors.white : p.textSecondary,
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          displayLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: isActive ? Colors.white : p.textPrimary,
                            fontSize: 12.5,
                            fontWeight:
                                isActive ? FontWeight.w700 : FontWeight.w500,
                          ),
                        ),
                      ),
                      if (isActive)
                        const Padding(
                          padding: EdgeInsets.only(left: 4),
                          child: Icon(
                            Icons.graphic_eq_rounded,
                            size: 15,
                            color: Colors.white,
                          ),
                        )
                      else if (watched)
                        Padding(
                          padding: const EdgeInsets.only(left: 4),
                          child: Text(
                            '已看',
                            style: TextStyle(
                              color: p.success,
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                    ],
                  ),
                  if (!isActive && pct > 0.02) ...[
                    const SizedBox(height: 5),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: LinearProgressIndicator(
                        value: pct,
                        minHeight: 2.5,
                        backgroundColor: p.hairline,
                        valueColor: AlwaysStoppedAnimation<Color>(p.red),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSourcesTab(KineoPalette p) {
    final cleanTitle = _cleanTitle;
    final canAutoPansou = cleanTitle.isNotEmpty &&
        !cleanTitle.startsWith('夸克分享') &&
        !cleanTitle.contains('://');

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Section 1: Multi-Site Source Switcher (CMS + Pan Sites)
          Container(
            decoration: BoxDecoration(
              color: p.surfaceElevated.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(11),
              border: Border.all(color: p.hairline),
            ),
            child: Column(
              children: [
                InkWell(
                  borderRadius: BorderRadius.circular(11),
                  onTap: () =>
                      setState(() => _multiSiteExpanded = !_multiSiteExpanded),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 9,
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.swap_horiz_rounded, size: 15, color: p.red),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '多站源智能换源',
                            style: TextStyle(
                              color: p.textPrimary,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (_siteCandidates.isNotEmpty)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: p.red.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '${_siteCandidates.length}',
                              style: TextStyle(
                                color: p.red,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        const SizedBox(width: 4),
                        Icon(
                          _multiSiteExpanded
                              ? Icons.keyboard_arrow_up_rounded
                              : Icons.keyboard_arrow_down_rounded,
                          size: 18,
                          color: p.textSecondary,
                        ),
                      ],
                    ),
                  ),
                ),
                if (_multiSiteExpanded) ...[
                  Divider(height: 1, color: p.hairline),
                  Padding(
                    padding: const EdgeInsets.all(10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _sourceSearchCtrl,
                                style: TextStyle(
                                  color: p.textPrimary,
                                  fontSize: 12,
                                ),
                                decoration: const InputDecoration(
                                  isDense: true,
                                  hintText: '搜索同名片源...',
                                  contentPadding: EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 8,
                                  ),
                                ),
                                onSubmitted: _runSiteSearch,
                              ),
                            ),
                            const SizedBox(width: 6),
                            FilledButton(
                              onPressed: _searchingSites
                                  ? null
                                  : () => _runSiteSearch(
                                        _sourceSearchCtrl.text,
                                      ),
                              style: FilledButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 8,
                                ),
                                minimumSize: const Size(0, 32),
                              ),
                              child: _searchingSites
                                  ? const SizedBox(
                                      width: 13,
                                      height: 13,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white,
                                      ),
                                    )
                                  : const Icon(Icons.search_rounded, size: 15),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        if (widget.sourceManager.sites.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Text(
                              '尚未导入站源',
                              style: TextStyle(
                                color: p.textMuted,
                                fontSize: 11.5,
                              ),
                            ),
                          )
                        else if (_searchingSites && _siteCandidates.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: p.red,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  '正在搜索可用站源...',
                                  style: TextStyle(
                                    color: p.textSecondary,
                                    fontSize: 11.5,
                                  ),
                                ),
                              ],
                            ),
                          )
                        else if (_siteCandidates.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            child: Center(
                              child: Text(
                                _hasSearchedSites ? '未找到其他站源结果' : '点击搜索备用片源',
                                style: TextStyle(
                                  color: p.textMuted,
                                  fontSize: 11.5,
                                ),
                              ),
                            ),
                          )
                        else
                          Column(
                            children: [
                              for (var i = 0;
                                  i < _siteCandidates.length && i < 20;
                                  i++) ...[
                                if (i > 0) const SizedBox(height: 6),
                                _buildSiteCandidateCard(
                                  p,
                                  _siteCandidates[i].item,
                                  isPanSite: _siteCandidates[i].isPanSite,
                                ),
                              ],
                            ],
                          ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),

          const SizedBox(height: 10),

          // Section 2: Compact PanSou Netdisk Search Panel
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: p.surfaceElevated.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(11),
              border: Border.all(color: p.hairline),
            ),
            child: PansouPanel(
              key: ValueKey('player_pansou_$cleanTitle'),
              sourceManager: widget.sourceManager,
              keyword: cleanTitle,
              autoSearch: canAutoPansou,
              compact: true,
              posterUrl: widget.vod.posterUrl,
              year: widget.vod.year,
              onPlayVod: (newVod) => unawaited(widget.onSwitchVod(newVod)),
              onOpenSettings: widget.onOpenCloudSettings,
              onOpenCloudSettings: widget.onOpenCloudSettings,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSiteCandidateCard(
    KineoPalette p,
    VodItem item, {
    required bool isPanSite,
  }) {
    final isCurrent = item.vodKey == widget.vod.vodKey;
    final isSwitching = _switchingCandidateKey == item.vodKey;
    final cleanRemark = TitleCleaner.cleanRemarks(item.remarks);

    return InkWell(
      borderRadius: BorderRadius.circular(9),
      onTap: isCurrent || isSwitching ? null : () => _selectSiteCandidate(item),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: isCurrent
              ? p.red.withValues(alpha: p.isDark ? 0.18 : 0.10)
              : p.surface,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(
            color: isCurrent ? p.red : p.hairline,
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          item.siteName.isNotEmpty
                              ? item.siteName
                              : item.siteKey,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: p.textPrimary,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: 5),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: isPanSite
                              ? p.gold.withValues(alpha: 0.16)
                              : p.success.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          isPanSite ? '网盘' : '直连',
                          style: TextStyle(
                            color: isPanSite ? p.gold : p.success,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (isCurrent) ...[
                        const SizedBox(width: 5),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: p.red,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: const Text(
                            '当前',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 9.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    cleanRemark.isNotEmpty
                        ? '${TitleCleaner.cleanTitle(item.title)} · $cleanRemark'
                        : TitleCleaner.cleanTitle(item.title),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: p.textSecondary,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            if (isSwitching)
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: p.red,
                ),
              )
            else if (!isCurrent)
              Icon(
                Icons.play_circle_outline_rounded,
                size: 18,
                color: p.textMuted,
              ),
          ],
        ),
      ),
    );
  }
}

class _TabHeaderButton extends StatelessWidget {
  const _TabHeaderButton({
    super.key,
    required this.label,
    required this.active,
    required this.onTap,
    this.badge,
  });

  final String label;
  final String? badge;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    return Expanded(
      child: InkWell(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 6),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: active ? p.red : Colors.transparent,
                width: 2.5,
              ),
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: active ? p.red : p.textSecondary,
                  fontSize: 13.5,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                ),
              ),
              if (badge != null && badge!.isNotEmpty) ...[
                const SizedBox(width: 4),
                Text(
                  badge!,
                  style: TextStyle(
                    color: active ? p.red : p.textMuted,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
