import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/cloud/pan_resolver.dart';
import '../../core/history/play_record_matcher.dart';
import '../../core/models/media_meta.dart';
import '../../core/models/playback_models.dart';
import '../../core/models/vod_item.dart';
import '../../core/sources/duanju_engine.dart';
import '../../core/sources/source_manager.dart';
import '../../core/utils/title_cleaner.dart';
import '../theme/kineo_theme.dart';
import '../widgets/cinema_backdrop.dart';
import '../widgets/pansou_panel.dart';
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
    this.isShortDrama = false,
    this.onSearchSameTitle,
    this.onOpenCloudSettings,
  });

  final SourceManager sourceManager;
  final VodItem initialItem;
  final bool isShortDrama;
  final ValueChanged<String>? onSearchSameTitle;
  final VoidCallback? onOpenCloudSettings;

  /// Resolves the cloud drive provider for a single episode.
  static PanProvider? detectPanProviderForEpisode(PlayEpisode ep) {
    switch (ep.panProvider.trim().toLowerCase()) {
      case 'quark':
        return PanProvider.quark;
      case 'uc':
        return PanProvider.uc;
      case 'baidu':
        return PanProvider.baidu;
    }
    return PanResolver.detectProvider(ep.url);
  }

  /// Resolves the cloud drive provider representing [source], if any.
  static PanProvider? detectPanProviderForSource(PlaySource source) {
    final eps = source.episodes;
    if (eps.isNotEmpty) {
      // Sample leading + trailing episodes instead of scanning 2,000+ URLs on
      // direct HTTP routes where every episode is non-pan.
      final headLimit = eps.length < 8 ? eps.length : 8;
      for (var i = 0; i < headLimit; i++) {
        final p = detectPanProviderForEpisode(eps[i]);
        if (p != null) return p;
      }
      if (eps.length > headLimit) {
        final lastP = detectPanProviderForEpisode(eps.last);
        if (lastP != null) return lastP;
      }
    }
    final lower = source.name.toLowerCase();
    if (lower.contains('百度')) return PanProvider.baidu;
    if (lower.contains('夸克')) return PanProvider.quark;
    if (lower.contains('uc')) return PanProvider.uc;
    return null;
  }

  static final RegExp _genericPanNameRegExp = RegExp(
    r'^(?:夸克|UC|百度)?(?:网盘)?\s*#?\d+$',
    caseSensitive: false,
  );
  static final RegExp _httpUrlRegExp = RegExp(r'https?://\S+');
  static final RegExp _videoExtRegExp = RegExp(
    r'\.(?:mp4|mkv|avi|mov|flv|ts|m4v|webm|rmvb|wmv|mpg|mpeg|iso)$',
    caseSensitive: false,
  );
  static final RegExp _promoBracketRegExp = RegExp(
    r'[【\[](?:更多|关注|微信|资源|分享|首发|压制|字幕组)[^】\]]*[】\]]',
  );
  static final RegExp _panBoilerplateRegExp = RegExp(
    r'(?:百度网盘|夸克网盘|UC\s*网盘|网盘资源|转存观看|复制链接|立即下载)',
    caseSensitive: false,
  );
  static final RegExp _bareNumberRegExp = RegExp(r'^#?\d+$');
  static final RegExp _seTokenRegExp = RegExp(
    r'\b(S\d{1,2}E\d{1,3})\b',
    caseSensitive: false,
  );
  static final RegExp _zhEpRegExp = RegExp(r'第\s*0*(\d{1,4})\s*[集话期]');
  static final RegExp _epTokenRegExp = RegExp(
    r'(?:^|[\s._\-\[\(])(EP?\d{1,4}|SP\d{1,2}|OVA\d{1,2})(?:$|[\s._\-\]\)])',
    caseSensitive: false,
  );
  static final RegExp _dvTokenRegExp = RegExp(r'(?:^|[\s._\-])DV(?:$|[\s._\-])');
  static final RegExp _releaseCodecRegExp = RegExp(
    r'\b(?:WEB-?DL|WEBRip|x26[45]|H\.?26[45]|HEVC|AVC|AAC|DDP?5\.1|Atmos|DTS(?:-HD)?)\b',
    caseSensitive: false,
  );
  static final RegExp _dotUnderscoreRegExp = RegExp(r'[._]+');
  static final RegExp _multiSpaceRegExp = RegExp(r'\s+');

  /// Formats an episode/resource chip with an unmistakable `[夸克]` / `[UC]` /
  /// `[百度]` source badge plus purified quality/episode spec so cluttered raw
  /// release names or bare `#1` labels never confuse the user.
  static String formatEpisodeChipLabel(
    PlayEpisode ep, {
    PlaySource? source,
    int index = 0,
    int maxLen = 34,
  }) {
    final provider = detectPanProviderForEpisode(ep) ??
        (source != null ? detectPanProviderForSource(source) : null);
    if (provider == null) {
      return _formatEpisodeLabel(ep.name, maxLen: maxLen);
    }

    final prefix = switch (provider) {
      PanProvider.quark => '[夸克]',
      PanProvider.uc => '[UC]',
      PanProvider.baidu => '[百度]',
    };
    final bodyMaxLen = (maxLen - prefix.length - 1).clamp(10, maxLen);
    final rawCandidate = _chooseCleanCandidate(ep, provider);
    final purified = _purifyPanResourceSpec(
      rawCandidate,
      index: index,
      maxLen: bodyMaxLen,
    );
    return '$prefix $purified';
  }

  static String _chooseCleanCandidate(PlayEpisode ep, PanProvider provider) {
    final name = ep.name.trim();
    final fileName = ep.panFileName.trim();
    final isGenericName = name.isEmpty ||
        _genericPanNameRegExp.hasMatch(name) ||
        name == provider.displayName;
    if (isGenericName && fileName.isNotEmpty) return fileName;
    if (name.isNotEmpty) return name;
    return fileName;
  }

  static String _purifyPanResourceSpec(
    String raw, {
    required int index,
    required int maxLen,
  }) {
    var s = raw
        .replaceAll(_httpUrlRegExp, ' ')
        .replaceAll(_videoExtRegExp, '')
        .replaceAll(_promoBracketRegExp, ' ')
        .replaceAll(_panBoilerplateRegExp, ' ')
        .trim();

    if (s.isEmpty || _bareNumberRegExp.hasMatch(s)) {
      return '资源${index + 1}';
    }

    // Extract explicit episode marker (S01E01 / EP01 / E01 / 第01集 / SP01).
    String? epToken;
    final seMatch = _seTokenRegExp.firstMatch(s);
    if (seMatch != null) {
      epToken = seMatch.group(1)!.toUpperCase();
    } else {
      final zhEpMatch = _zhEpRegExp.firstMatch(s);
      if (zhEpMatch != null) {
        final numStr = zhEpMatch.group(1)!.padLeft(2, '0');
        epToken = '第$numStr集';
      } else {
        final eMatch = _epTokenRegExp.firstMatch(s);
        if (eMatch != null) {
          epToken = eMatch.group(1)!.toUpperCase();
        }
      }
    }

    // Extract standardized quality & edition tags.
    final specs = <String>[];
    void addSpec(String tag) {
      if (!specs.contains(tag)) specs.add(tag);
    }

    final upper = s.toUpperCase();
    if (upper.contains('4K') || upper.contains('2160P')) {
      addSpec('4K');
    } else if (upper.contains('1080P')) {
      addSpec('1080P');
    } else if (upper.contains('720P')) {
      addSpec('720P');
    }

    if (s.contains('杜比视界') ||
        upper.contains('DOLBY VISION') ||
        _dvTokenRegExp.hasMatch(upper)) {
      addSpec('杜比视界');
    }
    if (upper.contains('HDR10+')) {
      addSpec('HDR10+');
    } else if (upper.contains('HDR')) {
      addSpec('HDR');
    }
    if (s.contains('原盘') ||
        upper.contains('REMUX') ||
        upper.contains('BDMV')) {
      addSpec('原盘');
    } else if (s.contains('蓝光') || upper.contains('BLURAY')) {
      addSpec('蓝光');
    }
    if (upper.contains('60FPS') || s.contains('高帧率') || s.contains('高码')) {
      addSpec('高码');
    }
    if (s.contains('特效字幕')) {
      addSpec('特效字幕');
    } else if (s.contains('国粤双语') || s.contains('双语')) {
      addSpec('双语');
    } else if (s.contains('中字') || s.contains('内嵌字幕')) {
      addSpec('中字');
    }

    if (epToken != null) {
      if (specs.isEmpty) return epToken;
      return '$epToken · ${specs.take(2).join(' ')}';
    }

    if (specs.isNotEmpty) {
      // Preserve short edition qualifiers if present (e.g. IMAX / 导剪版).
      if (upper.contains('IMAX')) addSpec('IMAX');
      if (s.contains('导剪版') || s.contains('导演剪辑版')) addSpec('导剪版');
      if (s.contains('加长版')) addSpec('加长版');
      return _formatEpisodeLabel(specs.take(3).join(' '), maxLen: maxLen);
    }

    // No standard spec token matched (e.g. custom named folder/edition):
    // clean separators & release-group clutter into a concise readable label.
    final normalized = s
        .replaceAll(_releaseCodecRegExp, ' ')
        .replaceAll(_dotUnderscoreRegExp, ' ')
        .replaceAll(_multiSpaceRegExp, ' ')
        .trim();
    if (normalized.isEmpty) return '资源${index + 1}';
    return _formatEpisodeLabel(normalized, maxLen: maxLen);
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

  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  static const int _pageChunkSize = 20;

  late VodItem _vod;
  MediaMeta? _meta;
  WatchHistoryItem? _history;
  SyncedResumeResult? _syncedResume;
  bool _isFavorite = false;
  bool _isLoadingDetail = true;
  bool _synopsisExpanded = false;
  bool _reversedOrder = false;
  int _selectedRouteIndex = 0;
  int _selectedChunkIndex = 0;
  int _resourceTab = 0; // 0 = 站源线路, 1 = 网盘搜索 (PanSou)

  @override
  void initState() {
    super.initState();
    _vod = _withOrderedRoutes(widget.initialItem);
    _refreshLocalState();
    _loadMetadataAndDetail();
  }

  void _refreshLocalState() {
    final storage = widget.sourceManager.storage;
    _history = storage.findWatchHistoryForVod(_vod);
    _syncedResume = _history != null
        ? PlayRecordMatcher.resolveSyncedResume(_history!, _vod)
        : null;
    _isFavorite = storage.isFavorite(_vod.siteKey, _vod.id);
    if (_syncedResume != null && _vod.playSources.isNotEmpty) {
      _selectedRouteIndex =
          _syncedResume!.routeIndex.clamp(0, _vod.playSources.length - 1);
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
        setState(() {
          _meta = meta;
          _refreshLocalState();
        });
      }
    }).catchError((_) {});

    try {
      final detailed = _withOrderedRoutes(await detailFuture);
      if (!mounted) return;
      setState(() {
        _vod = detailed;
        _isLoadingDetail = false;
        _refreshLocalState();
        if (_syncedResume == null) {
          _selectedRouteIndex = 0;
        }
      });
    } catch (_) {
      if (mounted) setState(() => _isLoadingDetail = false);
    }
  }

  Future<void> _toggleFavorite() async {
    final poster = _vod.posterUrl.trim().isNotEmpty
        ? _vod.posterUrl
        : (_meta?.posterUrl ?? '');
    final added = await widget.sourceManager.storage.toggleFavorite(
      FavoriteItem(
        vodKey: _vod.vodKey,
        siteKey: _vod.siteKey,
        siteName: _vod.siteName,
        vodId: _vod.id,
        title: TitleCleaner.cleanTitle(_vod.title),
        posterUrl: poster,
        remarks: _vod.remarks,
        year: _vod.year.isNotEmpty ? _vod.year : (_meta?.year ?? ''),
        addedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    if (!mounted) return;
    setState(() => _isFavorite = added);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(added ? '已加入我的片单' : '已从我的片单移除')),
    );
  }

  bool get _isShortDrama =>
      widget.isShortDrama ||
      widget.sourceManager.isDuanjuSiteKey(_vod.siteKey) ||
      DuanjuEngine.isDuanjuVod(_vod);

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
          initialMeta: _meta,
          isShortDrama: _isShortDrama,
          onOpenCloudSettings: () {
            Navigator.of(context).maybePop();
            widget.onOpenCloudSettings?.call();
          },
          onSearchTitle: widget.onSearchSameTitle == null
              ? null
              : (q) {
                  Navigator.of(context).maybePop();
                  widget.onSearchSameTitle?.call(q);
                },
        ),
      ),
    );
    if (mounted) {
      setState(_refreshLocalState);
    }
  }

  PanProvider? _detectSourcePanProvider(PlaySource source) =>
      DetailPage.detectPanProviderForSource(source);

  bool _routeNeedsCloudBinding(PlaySource source) {
    final provider = _detectSourcePanProvider(source);
    if (provider == null) return false;
    final storage = widget.sourceManager.storage;
    return switch (provider) {
      PanProvider.quark => storage.quarkCookie.trim().isEmpty,
      PanProvider.uc => storage.ucCookie.trim().isEmpty,
      PanProvider.baidu => storage.baiduCookie.trim().isEmpty,
    };
  }

  VodItem _withOrderedRoutes(VodItem item) {
    if (item.playSources.length <= 1) return item;
    final indexed = item.playSources.asMap().entries.toList();
    int tierFor(PlaySource source) {
      final pan = _detectSourcePanProvider(source);
      if (pan == null) return 1; // Direct HTTP / HLS immediately playable
      return _routeNeedsCloudBinding(source) ? 2 : 0; // Bound pan routes #1!
    }

    indexed.sort((a, b) {
      final cmp = tierFor(a.value).compareTo(tierFor(b.value));
      return cmp != 0 ? cmp : a.key.compareTo(b.key);
    });
    return item.copyWith(
      playSources: [for (final e in indexed) e.value],
    );
  }

  String _buildRoutePillLabel(PlaySource source) {
    final count = source.episodes.length;
    final pan = _detectSourcePanProvider(source);
    if (pan == null) {
      final clean = source.name.trim();
      return clean.contains('直连') ? '$clean ($count)' : '$clean ($count) · 直连';
    }
    final bound = !_routeNeedsCloudBinding(source);
    final bindTag = bound ? '已绑定' : '未绑·点此扫码';
    final rawName = source.name.trim();
    final routeTitle = rawName.isNotEmpty &&
            (rawName.contains(pan.displayName) || rawName.contains('·'))
        ? rawName
        : pan.displayName;
    if (pan == PanProvider.baidu) {
      return '$routeTitle ($count) · $bindTag · 自动: SVIP原画/普通1080P';
    }
    return '$routeTitle ($count) · $bindTag';
  }

  String _bindingPromptForRoute(PlaySource source) {
    final pan = _detectSourcePanProvider(source);
    return pan != null
        ? '未绑定${pan.displayName}，绑定后即可播放'
        : '未绑定网盘账号，绑定后即可播放';
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final isWide = KineoBreakpoints.isWide(context);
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
        // leaking a second back event to the underlying KineoShell.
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
          backgroundColor: p.canvas,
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
                                        color: p.textPrimary,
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
                                            color: p.gold,
                                            background: p.gold.withValues(
                                              alpha: p.isDark ? 0.16 : 0.14,
                                            ),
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
                          _buildActionBar(p),
                          if (cleanDirector.isNotEmpty ||
                              cleanActor.isNotEmpty) ...[
                            const SizedBox(height: 18),
                            if (cleanDirector.isNotEmpty)
                              Text(
                                '导演：$cleanDirector',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: p.textSecondary,
                                  fontSize: 13,
                                ),
                              ),
                            if (cleanActor.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                '主演：$cleanActor',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: p.textSecondary,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ],
                          if (overview.isNotEmpty) ...[
                            const SizedBox(height: 12),
                            KineoFocusableBox(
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
                                      ? p.hoverFill
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: focused
                                        ? p.focusBorder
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
                                      style: TextStyle(
                                        color: p.textSecondary,
                                        fontSize: 14,
                                        height: 1.6,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      _synopsisExpanded ? '收起简介' : '展开完整简介',
                                      style: TextStyle(
                                        color: p.textPrimary,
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
                          _buildResourceSection(
                            p,
                            activeSource,
                            isWide,
                            cleanTitle: cleanTitle,
                            effectiveYear: effectiveYear,
                          ),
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
                    child: RepaintBoundary(
                      child: KineoFocusableBox(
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
                                  ? p.floatingGlassHoverBg
                                  : p.floatingGlassBg,
                              borderRadius: BorderRadius.circular(24),
                              border: Border.all(
                                color: focused
                                    ? p.focusBorder
                                    : p.hairlineStrong,
                                width: focused ? 2.0 : 1.0,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.arrow_back_ios_new_rounded,
                                  size: 15,
                                  color: p.textPrimary,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  '返回',
                                  style: TextStyle(
                                    color: p.textPrimary,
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
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildActionBar(KineoPalette p) {
    final synced = _syncedResume;
    final hasResume = _history != null &&
        (_history!.positionMs > 3000 || _history!.episodeIndex > 0);
    final resumePosMs = synced?.positionMs ?? _history?.positionMs ?? 0;
    final primaryLabel = hasResume
        ? '继续播放 ${_history!.episodeName}${resumePosMs > 0 ? ' ${formatPlaybackTime(resumePosMs)}' : ''}'
        : '立即播放';

    return Wrap(
      spacing: 12,
      runSpacing: 10,
      children: [
        FilledButton.icon(
          autofocus: true,
          onPressed: () {
            if (hasResume && synced != null) {
              _openPlayer(
                routeIndex: synced.routeIndex,
                episodeIndex: synced.episodeIndex,
                positionMs: synced.positionMs,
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
            color: _isFavorite ? p.gold : p.textPrimary,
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

  Future<void> _openPansouVod(VodItem panVod) async {
    final history = widget.sourceManager.storage.findWatchHistoryForVod(panVod);
    final synced = history != null
        ? PlayRecordMatcher.resolveSyncedResume(history, panVod)
        : null;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerPage.vod(
          sourceManager: widget.sourceManager,
          vod: panVod,
          initialRouteIndex: synced?.routeIndex ?? 0,
          initialEpisodeIndex: synced?.episodeIndex ?? 0,
          initialPositionMs: synced?.positionMs ?? 0,
          initialMeta: _meta,
          isShortDrama: _isShortDrama || DuanjuEngine.isDuanjuVod(panVod),
          onOpenCloudSettings: () {
            Navigator.of(context).maybePop();
            widget.onOpenCloudSettings?.call();
          },
          onSearchTitle: widget.onSearchSameTitle == null
              ? null
              : (q) {
                  Navigator.of(context).maybePop();
                  widget.onSearchSameTitle?.call(q);
                },
        ),
      ),
    );
    if (mounted) {
      setState(_refreshLocalState);
    }
  }

  Widget _buildResourceSection(
    KineoPalette p,
    PlaySource? activeSource,
    bool isWide, {
    required String cleanTitle,
    required String effectiveYear,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            KineoFocusPill(
              key: const ValueKey('detail_tab_routes'),
              label: '播放线路',
              selected: _resourceTab == 0,
              autoSelectOnFocus: false,
              fontSize: 13,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              onSelect: () => setState(() => _resourceTab = 0),
            ),
            const SizedBox(width: 10),
            KineoFocusPill(
              key: const ValueKey('detail_tab_pansou'),
              leading: Icon(
                Icons.cloud_outlined,
                size: 15,
                color: _resourceTab == 1 ? Colors.white : p.gold,
              ),
              label: '网盘搜索 (PanSou)',
              selected: _resourceTab == 1,
              autoSelectOnFocus: false,
              fontSize: 13,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              onSelect: () => setState(() => _resourceTab = 1),
            ),
          ],
        ),
        const SizedBox(height: 16),
        if (_resourceTab == 1)
          PansouPanel(
            key: ValueKey('detail_pansou_$cleanTitle'),
            sourceManager: widget.sourceManager,
            keyword: cleanTitle,
            autoSearch: true,
            posterUrl: _vod.posterUrl.trim().isNotEmpty
                ? _vod.posterUrl
                : (_meta?.posterUrl ?? ''),
            year: effectiveYear,
            onPlayVod: _openPansouVod,
            onOpenSettings: () {
              Navigator.of(context).maybePop();
              widget.onOpenCloudSettings?.call();
            },
            onOpenCloudSettings: () {
              Navigator.of(context).maybePop();
              widget.onOpenCloudSettings?.call();
            },
          )
        else
          _buildRoutesAndEpisodes(p, activeSource, isWide),
      ],
    );
  }

  Widget _buildRoutesAndEpisodes(
    KineoPalette p,
    PlaySource? activeSource,
    bool isWide,
  ) {
    if (_isLoadingDetail && _vod.playSources.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 28),
        child: Row(
          children: [
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                color: p.red,
              ),
            ),
            const SizedBox(width: 12),
            Text(
              '正在加载片源线路并展开网盘分集...',
              style: TextStyle(color: p.textSecondary, fontSize: 13.5),
            ),
          ],
        ),
      );
    }

    if (_vod.playSources.isEmpty || activeSource == null) {
      return Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: p.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: p.hairline),
        ),
        child: Text(
          '当前站点暂无可播放线路',
          style: TextStyle(color: p.textSecondary),
        ),
      );
    }

    final needsCloudAuth = _routeNeedsCloudBinding(activeSource);
    final total = activeSource.episodes.length;

    // Paginate into 20-episode ranges when > 24 episodes in O(visible) without
    // allocating or reversing 2,000-element episode lists on build.
    final useChunks = total > 24;
    final chunkCount = useChunks ? (total / _pageChunkSize).ceil() : 1;
    final safeChunk = _selectedChunkIndex.clamp(0, chunkCount - 1);
    final sliceStart = useChunks ? safeChunk * _pageChunkSize : 0;
    final sliceEnd = useChunks
        ? ((safeChunk + 1) * _pageChunkSize).clamp(0, total)
        : total;
    final visibleCount = sliceEnd - sliceStart;
    final visible = List<({int originalIndex, PlayEpisode ep})>.generate(
      visibleCount,
      (i) {
        final orderedPos = sliceStart + i;
        final origIdx = _reversedOrder ? (total - 1 - orderedPos) : orderedPos;
        return (originalIndex: origIdx, ep: activeSource.episodes[origIdx]);
      },
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Route switcher pills
        Row(
          children: [
            Text(
              '播放线路',
              style: TextStyle(
                color: p.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (_isLoadingDetail) ...[
              const SizedBox(width: 10),
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: p.red,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 10),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              for (var i = 0; i < _vod.playSources.length; i++)
                KineoFocusPill(
                  key: ValueKey('detail_route_$i'),
                  label: _buildRoutePillLabel(_vod.playSources[i]),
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
          ),
        ),

        if (needsCloudAuth) ...[
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: p.gold.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: p.gold.withValues(alpha: 0.35)),
            ),
            child: Row(
              children: [
                Icon(Icons.cloud_outlined, color: p.gold),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    _bindingPromptForRoute(activeSource),
                    style: TextStyle(
                      color: p.textPrimary,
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
          SizedBox(
            height: 38,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              addAutomaticKeepAlives: false,
              padding: const EdgeInsets.symmetric(vertical: 4),
              itemCount: chunkCount,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (_, c) => KineoFocusPill(
                key: ValueKey('detail_chunk_$c'),
                label:
                    '${c * _pageChunkSize + 1}-${((c + 1) * _pageChunkSize).clamp(1, total)}',
                selected: c == safeChunk,
                autoSelectOnFocus: true,
                fontSize: 12,
                borderRadius: 8,
                selectedColor: p.secondarySelectedBg,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                onSelect: () => setState(() => _selectedChunkIndex = c),
              ),
            ),
          ),
        ],

        const SizedBox(height: 14),
        Builder(
          builder: (_) {
            final labels = [
              for (final e in visible)
                DetailPage.formatEpisodeChipLabel(
                  e.ep,
                  source: activeSource,
                  index: e.originalIndex,
                  maxLen: isWide ? 36 : 30,
                ),
            ];
            final hasLongNames = labels.any((l) => l.length > 14);
            return GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              addAutomaticKeepAlives: false,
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
                final synced = _syncedResume;
                final isResumedEp = synced != null &&
                    synced.routeIndex == _selectedRouteIndex &&
                    synced.episodeIndex == entry.originalIndex;
                final fullName = entry.ep.panFileName.isNotEmpty
                    ? entry.ep.panFileName
                    : entry.ep.name;
                final displayLabel = labels[idx];

                return Tooltip(
                  message: fullName,
                  waitDuration: const Duration(milliseconds: 350),
                  child: KineoFocusableBox(
                    onTap: () => _openPlayer(
                      routeIndex: _selectedRouteIndex,
                      episodeIndex: entry.originalIndex,
                      positionMs: isResumedEp ? synced.positionMs : 0,
                    ),
                    builder: (_, focused, hovered) => AnimatedContainer(
                      duration: const Duration(milliseconds: 140),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        color: isResumedEp
                            ? p.red.withValues(alpha: p.isDark ? 0.22 : 0.12)
                            : (focused || hovered
                                ? p.surfaceElevated
                                : p.surface),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: focused
                              ? p.focusBorder
                              : (isResumedEp ? p.red : p.hairline),
                          width: focused ? 2.0 : (isResumedEp ? 1.3 : 1.0),
                        ),
                        boxShadow: focused
                            ? [
                                BoxShadow(
                                  color: p.focusGlow,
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
                            Icon(
                              Icons.play_arrow_rounded,
                              size: 16,
                              color: p.red,
                            ),
                            const SizedBox(width: 4),
                          ],
                          Flexible(
                            child: Text(
                              displayLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: isResumedEp
                                    ? (p.isDark ? Colors.white : p.red)
                                    : (focused
                                        ? p.textEmphasis
                                        : p.textPrimary),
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

  /// Formats display string nicely.
}

class _MetaPill extends StatelessWidget {
  const _MetaPill({
    required this.text,
    this.color,
    this.background,
  });

  final String text;
  final Color? color;
  final Color? background;

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: background ?? p.heroTagBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: p.hairline),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color ?? p.textPrimary,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
