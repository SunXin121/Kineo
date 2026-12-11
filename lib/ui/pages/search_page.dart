import 'dart:async';
import 'dart:collection';

import 'package:material_ui/material_ui.dart';

import '../../core/cloud/pan_resolver.dart';
import '../../core/models/playback_models.dart';
import '../../core/models/vod_item.dart';
import '../../core/sources/pinyin_suggest_service.dart';
import '../../core/sources/source_manager.dart';
import '../../core/utils/poster_url_sanitizer.dart';
import '../../core/utils/title_cleaner.dart';
import '../theme/kineo_theme.dart';
import '../widgets/pansou_panel.dart';
import '../widgets/poster_card.dart';
import '../widgets/tv_focusable.dart';

/// Single-shell multi-source live aggregate search page.
/// Uses a `CustomScrollView` (Slivers) so search input, Pinyin suggestions,
/// history, and status collapse cleanly on scroll while keeping the compact
/// 44px site-filter strip pinned at the top for maximum poster viewport.
class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.sourceManager,
    required this.onOpenDetail,
    this.onPlayVod,
    this.onOpenSettings,
    this.externalQuery,
    this.externalQueryNonce = 0,
    this.scrollController,
  });

  final SourceManager sourceManager;
  final ValueChanged<VodItem> onOpenDetail;
  final ValueChanged<VodItem>? onPlayVod;
  final VoidCallback? onOpenSettings;
  final String? externalQuery;
  final int externalQueryNonce;
  final ScrollController? scrollController;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  late final ScrollController _scrollController;
  late final bool _ownsScrollController;
  final TextEditingController _controller = TextEditingController();
  final FocusNode _firstResultFocusNode =
      FocusNode(debugLabel: 'SearchFirstResult');

  static const int _maxDoubanBackfillsPerSearch = 8;
  static const int _maxDoubanBackfillConcurrency = 2;

  StreamSubscription<SearchChunk>? _searchSub;
  Timer? _suggestDebounce;
  final List<SearchChunk> _chunks = [];
  int _chunksVersion = 0;
  int _cachedFilterVersion = -1;
  String _cachedFilterSite = '';
  List<VodItem> _cachedFilteredItems = const [];
  Map<String, bool> _panBySiteKey = const {};
  int _cachedTotalCount = 0;
  final Set<String> _brokenPosterUrls = {};
  final Map<String, String> _doubanBackfilledPosters = {};
  final Set<String> _doubanAttemptedKeys = {};
  final Queue<({String key, String title, String year})> _doubanQueue =
      Queue<({String key, String title, String year})>();
  int _doubanInFlight = 0;
  int _searchSeq = 0;
  List<String> _suggestions = const [];
  bool _isSearching = false;
  bool _isSuggesting = false;
  bool _pendingFocusFirstResult = false;
  int _suggestSeq = 0;
  String _lastSuggestQuery = '';
  String _activeKeyword = '';
  String _selectedSiteFilter = ''; // '' = all sites
  int _searchMode = 0; // 0 = 视频源, 1 = 网盘搜索 (PanSou)
  bool _openingDirectPan = false;

  @override
  void initState() {
    super.initState();
    _ownsScrollController = widget.scrollController == null;
    _scrollController = widget.scrollController ?? ScrollController();
    if (widget.externalQuery != null &&
        widget.externalQuery!.trim().isNotEmpty) {
      _controller.text = widget.externalQuery!.trim();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _startSearch(_controller.text);
      });
    }
  }

  @override
  void didUpdateWidget(covariant SearchPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.externalQueryNonce != oldWidget.externalQueryNonce &&
        widget.externalQuery != null &&
        widget.externalQuery!.trim().isNotEmpty) {
      final q = widget.externalQuery!.trim();
      _controller.text = q;
      _startSearch(q);
    }
  }

  @override
  void dispose() {
    _suggestDebounce?.cancel();
    _searchSub?.cancel();
    _firstResultFocusNode.dispose();
    _controller.dispose();
    if (_ownsScrollController) {
      _scrollController.dispose();
    }
    super.dispose();
  }

  void _onSearchTextChanged(String raw) {
    _suggestDebounce?.cancel();
    final trimmed = raw.trim();
    if (!PinyinSuggestService.isPinyinInitialQuery(trimmed)) {
      _suggestSeq++;
      setState(() {
        _suggestions = const [];
        _isSuggesting = false;
        _lastSuggestQuery = '';
      });
      return;
    }

    setState(() {});
    _suggestDebounce = Timer(const Duration(milliseconds: 200), () {
      if (!mounted) return;
      _fetchSuggestions(trimmed);
    });
  }

  Future<void> _fetchSuggestions(String query) async {
    final trimmed = query.trim();
    if (!PinyinSuggestService.isPinyinInitialQuery(trimmed)) return;

    final seq = ++_suggestSeq;
    final lower = trimmed.toLowerCase();
    setState(() {
      _isSuggesting = true;
      _lastSuggestQuery = lower;
    });

    final results = await widget.sourceManager.suggestTitles(trimmed, limit: 8);
    if (!mounted || seq != _suggestSeq) return;

    final currentInput = _controller.text.trim().toLowerCase();
    final currentActive = _activeKeyword.trim().toLowerCase();
    if (currentInput != lower && currentActive != lower) {
      return;
    }

    setState(() {
      _suggestions = results;
      _isSuggesting = false;
    });
  }

  void _selectSuggestion(String title) {
    final clean = title.trim();
    if (clean.isEmpty) return;
    _suggestDebounce?.cancel();
    _suggestSeq++;
    _controller.value = TextEditingValue(
      text: clean,
      selection: TextSelection.collapsed(offset: clean.length),
    );
    setState(() {
      _suggestions = const [];
      _isSuggesting = false;
      _lastSuggestQuery = '';
    });
    _startSearch(clean, focusFirstResultOnArrive: true);
  }

  Future<void> _openDirectPanFromInput(String rawInput) async {
    if (_openingDirectPan) return;
    final links = PanResolver.extractPanLinksFromText(rawInput);
    if (links.isEmpty) return;
    final parsed = links.first;
    setState(() => _openingDirectPan = true);
    try {
      final vod = await widget.sourceManager.buildPlayableVodFromPanLink(
        shareUrl: parsed.canonicalUrl,
        passcode: parsed.passcode,
      );
      if (!mounted) return;
      if (widget.onPlayVod != null) {
        widget.onPlayVod!(vod);
      } else {
        widget.onOpenDetail(vod);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(PanResolver.formatErrorMessage(e))),
        );
      }
    } finally {
      if (mounted) setState(() => _openingDirectPan = false);
    }
  }

  void _startSearch(
    String rawKeyword, {
    bool focusFirstResultOnArrive = false,
  }) {
    final kw = rawKeyword.trim();
    if (kw.isEmpty) return;

    if (PanResolver.extractPanLinksFromText(kw).isNotEmpty) {
      unawaited(_openDirectPanFromInput(kw));
      return;
    }

    _searchSub?.cancel();
    _searchSeq++;
    widget.sourceManager.storage.addSearchHistory(kw);

    if (_searchMode == 1) {
      setState(() {
        _activeKeyword = kw;
        _isSearching = false;
        _suggestions = const [];
        _isSuggesting = false;
      });
      return;
    }

    final isInitials = PinyinSuggestService.isPinyinInitialQuery(kw);
    setState(() {
      _activeKeyword = kw;
      _isSearching = true;
      _selectedSiteFilter = '';
      _chunks.clear();
      _chunksVersion++;
      _brokenPosterUrls.clear();
      _doubanBackfilledPosters.clear();
      _doubanAttemptedKeys.clear();
      _doubanQueue.clear();
      _doubanInFlight = 0;
      _pendingFocusFirstResult = focusFirstResultOnArrive;
      if (!isInitials) {
        _suggestions = const [];
        _isSuggesting = false;
        _lastSuggestQuery = '';
      }
    });

    if (isInitials && _lastSuggestQuery != kw.toLowerCase()) {
      _fetchSuggestions(kw);
    }

    final currentSearchSeq = _searchSeq;
    _searchSub = widget.sourceManager.searchStream(kw).listen(
      (chunk) {
        if (!mounted || currentSearchSeq != _searchSeq) return;
        if (chunk.completed) {
          setState(() => _isSearching = false);
          _scheduleDoubanPosterBackfills(currentSearchSeq);
          return;
        }
        if (chunk.items.isNotEmpty) {
          final shouldFocusFirst = _pendingFocusFirstResult;
          if (shouldFocusFirst) {
            _pendingFocusFirstResult = false;
          }
          setState(() {
            _chunks.add(chunk);
            _sortAndBackfillChunks();
          });
          _scheduleDoubanPosterBackfills(currentSearchSeq);
          if (shouldFocusFirst) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              if (_firstResultFocusNode.canRequestFocus &&
                  _firstResultFocusNode.context != null) {
                _firstResultFocusNode.requestFocus();
              }
            });
          }
        }
      },
      onDone: () {
        if (mounted && currentSearchSeq == _searchSeq) {
          setState(() => _isSearching = false);
          _scheduleDoubanPosterBackfills(currentSearchSeq);
        }
      },
      onError: (_) {
        if (mounted && currentSearchSeq == _searchSeq) {
          setState(() => _isSearching = false);
        }
      },
    );
  }

  void _sortAndBackfillChunks() {
    final sorted = SourceManager.sortSearchChunks(
      _chunks,
      panFirst: widget.sourceManager.hasCloudDriveBound,
    );
    final backfilled = SourceManager.backfillMissingPosters(
      sorted,
      blockedUrls: _brokenPosterUrls,
      externalPosters: _doubanBackfilledPosters,
    );
    _chunks
      ..clear()
      ..addAll(backfilled);
    _chunksVersion++;
  }

  void _handlePosterInvalid(String badUrl) {
    final trimmed = badUrl.trim();
    if (trimmed.isEmpty || !_brokenPosterUrls.add(trimmed)) return;
    if (!mounted) return;
    setState(_sortAndBackfillChunks);
    _scheduleDoubanPosterBackfills(_searchSeq);
  }

  void _scheduleDoubanPosterBackfills(int seq) {
    if (!mounted || seq != _searchSeq) return;
    if (!widget.sourceManager.storage.isInitialized ||
        !widget.sourceManager.storage.doubanScrapeEnabled) {
      return;
    }

    for (final chunk in _chunks) {
      for (final item in chunk.items) {
        if (_doubanAttemptedKeys.length >= _maxDoubanBackfillsPerSearch) {
          break;
        }
        if (item.posterUrl.trim().isNotEmpty &&
            !_brokenPosterUrls.contains(item.posterUrl.trim()) &&
            !PosterUrlSanitizer.isPlaceholderUrl(item.posterUrl)) {
          continue;
        }
        final key = SourceManager.posterLookupKey(item.title);
        if (key.isEmpty || !_doubanAttemptedKeys.add(key)) continue;
        final cleanTitle = TitleCleaner.cleanTitle(item.title);
        if (cleanTitle.isEmpty) continue;
        _doubanQueue.add((key: key, title: cleanTitle, year: item.year));
      }
      if (_doubanAttemptedKeys.length >= _maxDoubanBackfillsPerSearch) break;
    }

    _drainDoubanPosterQueue(seq);
  }

  void _drainDoubanPosterQueue(int seq) {
    while (_doubanInFlight < _maxDoubanBackfillConcurrency &&
        _doubanQueue.isNotEmpty) {
      final job = _doubanQueue.removeFirst();
      _doubanInFlight++;
      unawaited(
        widget.sourceManager.mediaMetaService
            .fetchMeta(job.title, rawYear: job.year)
            .then((meta) {
          if (!mounted || seq != _searchSeq) return;
          final rawPoster = meta?.posterUrl.trim() ?? '';
          final sanitized = PosterUrlSanitizer.sanitize(rawPoster);
          if (sanitized.isNotEmpty && !_brokenPosterUrls.contains(sanitized)) {
            _doubanBackfilledPosters[job.key] = sanitized;
            setState(_sortAndBackfillChunks);
          }
        }).catchError((_) {
          // Silent best-effort fallback; keep placeholder intact.
        }).whenComplete(() {
          if (!mounted || seq != _searchSeq) return;
          _doubanInFlight--;
          _drainDoubanPosterQueue(seq);
        }),
      );
    }
  }

  String _bestKnownPosterForKeyword(String rawKw) {
    final targetKey = SourceManager.posterLookupKey(rawKw);
    if (targetKey.isEmpty) return '';
    final backfilled = _doubanBackfilledPosters[targetKey];
    if (backfilled != null &&
        backfilled.isNotEmpty &&
        !_brokenPosterUrls.contains(backfilled)) {
      return backfilled;
    }
    for (final chunk in _chunks) {
      for (final item in chunk.items) {
        if (SourceManager.posterLookupKey(item.title) != targetKey) continue;
        final url = PosterUrlSanitizer.sanitize(item.posterUrl);
        if (url.isNotEmpty && !_brokenPosterUrls.contains(url)) {
          return url;
        }
      }
    }
    return '';
  }

  void _ensureFilteredCache() {
    if (_cachedFilterVersion == _chunksVersion &&
        _cachedFilterSite == _selectedSiteFilter) {
      return;
    }
    final out = <VodItem>[];
    final panMap = <String, bool>{};
    var total = 0;
    for (final chunk in _chunks) {
      panMap[chunk.siteKey] = chunk.isPanSite;
      total += chunk.items.length;
      if (_selectedSiteFilter.isNotEmpty &&
          chunk.siteKey != _selectedSiteFilter) {
        continue;
      }
      out.addAll(chunk.items);
    }
    _cachedFilteredItems = out;
    _panBySiteKey = panMap;
    _cachedTotalCount = total;
    _cachedFilterVersion = _chunksVersion;
    _cachedFilterSite = _selectedSiteFilter;
  }

  List<VodItem> get _filteredItems {
    _ensureFilteredCache();
    return _cachedFilteredItems;
  }

  int get _totalResultCount {
    _ensureFilteredCache();
    return _cachedTotalCount;
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final isWide = KineoBreakpoints.isWide(context);
    final history = widget.sourceManager.storage.isInitialized
        ? widget.sourceManager.storage.getSearchHistory()
        : const <String>[];
    final results = _filteredItems;
    final columns = isWide
        ? (MediaQuery.sizeOf(context).width >= 1240 ? 6 : 5)
        : 3;

    final viewPadding = MediaQuery.paddingOf(context);
    final hPad = isWide ? 32.0 : 16.0;
    final showHistory = history.isNotEmpty &&
        (_controller.text.trim().isEmpty ||
            !(_activeKeyword.isNotEmpty &&
                (_chunks.isNotEmpty || _isSearching)));

    return Padding(
      padding: EdgeInsets.only(top: viewPadding.top),
      child: CustomScrollView(
        key: const PageStorageKey('kineo_search_scroll'),
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          // Collapsible header: Search bar + Pinyin suggestions + History + Status
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              hPad,
              isWide ? 18 : 10,
              hPad + viewPadding.right,
              0,
            ),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: KineoTvTextField(
                          controller: _controller,
                          textInputAction: TextInputAction.search,
                          onSubmitted: _startSearch,
                          style: TextStyle(color: p.textPrimary),
                          decoration: InputDecoration(
                            hintText: '搜索片名、剧集、演员',
                            prefixIcon: Icon(
                              Icons.search_rounded,
                              color: p.textSecondary,
                            ),
                            suffixIcon: _controller.text.isNotEmpty
                                ? IconButton(
                                    onPressed: () {
                                      _suggestDebounce?.cancel();
                                      _suggestSeq++;
                                      _controller.clear();
                                      setState(() {
                                        _suggestions = const [];
                                        _isSuggesting = false;
                                        _lastSuggestQuery = '';
                                      });
                                    },
                                    icon: Icon(
                                      Icons.close_rounded,
                                      size: 18,
                                      color: p.textSecondary,
                                    ),
                                  )
                                : null,
                          ),
                          onChanged: _onSearchTextChanged,
                        ),
                      ),
                      const SizedBox(width: 10),
                      FilledButton(
                        onPressed: () => _startSearch(_controller.text),
                        child: const Text('搜索'),
                      ),
                    ],
                  ),

                  // Search Mode Switcher: 视频源 vs 网盘搜索 (PanSou)
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      KineoFocusPill(
                        key: const ValueKey('search_mode_sources'),
                        label: '视频源',
                        selected: _searchMode == 0,
                        autoSelectOnFocus: false,
                        fontSize: 12.5,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 13,
                          vertical: 6,
                        ),
                        onSelect: () {
                          if (_searchMode == 0) return;
                          setState(() => _searchMode = 0);
                          if (_activeKeyword.isNotEmpty && _chunks.isEmpty) {
                            _startSearch(_activeKeyword);
                          }
                        },
                      ),
                      const SizedBox(width: 8),
                      KineoFocusPill(
                        key: const ValueKey('search_mode_pansou'),
                        leading: Icon(
                          Icons.cloud_outlined,
                          size: 14,
                          color: _searchMode == 1 ? Colors.white : p.gold,
                        ),
                        label: '网盘搜索',
                        selected: _searchMode == 1,
                        autoSelectOnFocus: false,
                        fontSize: 12.5,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 13,
                          vertical: 6,
                        ),
                        onSelect: () {
                          if (_searchMode == 1) return;
                          setState(() => _searchMode = 1);
                          final kw = _controller.text.trim();
                          if (kw.isNotEmpty && kw != _activeKeyword) {
                            _activeKeyword = kw;
                          }
                        },
                      ),
                    ],
                  ),

                  // Direct cloud share link quick-play banner
                  if (PanResolver.extractPanLinksFromText(_controller.text)
                      .isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: p.gold.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: p.gold.withValues(alpha: 0.4),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.link_rounded, color: p.gold, size: 18),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '检测到网盘分享链接，可直接展开分集播放',
                              style: TextStyle(
                                color: p.textPrimary,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton(
                            onPressed: _openingDirectPan
                                ? null
                                : () =>
                                    _openDirectPanFromInput(_controller.text),
                            child: Text(_openingDirectPan ? '解析中...' : '直连播放'),
                          ),
                        ],
                      ),
                    ),
                  ],

                  // Pinyin-initial live suggestions
                  if (_isSuggesting || _suggestions.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Icon(
                          Icons.auto_awesome_rounded,
                          size: 14,
                          color: p.gold,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          _activeKeyword.isNotEmpty &&
                                  PinyinSuggestService.isPinyinInitialQuery(
                                    _activeKeyword,
                                  )
                              ? '猜你想搜'
                              : '拼音联想',
                          style: TextStyle(
                            color: p.textSecondary,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (_isSuggesting) ...[
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 11,
                            height: 11,
                            child: CircularProgressIndicator(
                              strokeWidth: 1.6,
                              color: p.gold,
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (_suggestions.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final title in _suggestions)
                            KineoFocusPill(
                              key: ValueKey('search_suggest_$title'),
                              label: title,
                              selected: false,
                              autoSelectOnFocus: false,
                              fontSize: 12.5,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 7,
                              ),
                              borderRadius: 10,
                              backgroundColor: p.surfaceElevated,
                              leading: Icon(
                                Icons.movie_filter_rounded,
                                size: 13,
                                color: p.gold,
                              ),
                              onSelect: () => _selectSuggestion(title),
                            ),
                        ],
                      ),
                    ],
                  ],

                  // Search history pills (auto-hidden when searching or showing results)
                  if (showHistory) ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Text(
                          '历史搜索',
                          style: TextStyle(
                            color: p.textSecondary,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const Spacer(),
                        TextButton(
                          onPressed: () async {
                            await widget.sourceManager.storage
                                .clearSearchHistory();
                            if (mounted) setState(() {});
                          },
                          child: Text(
                            '清空',
                            style: TextStyle(
                              color: p.textMuted,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final kw in history.take(16))
                          KineoFocusPill(
                            key: ValueKey('search_hist_$kw'),
                            label: kw,
                            selected: false,
                            autoSelectOnFocus: false,
                            fontSize: 12.5,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 7,
                            ),
                            borderRadius: 10,
                            trailing: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () async {
                                await widget.sourceManager.storage
                                    .removeSearchHistory(kw);
                                if (mounted) setState(() {});
                              },
                              child: Padding(
                                padding: const EdgeInsets.all(2),
                                child: Icon(
                                  Icons.close_rounded,
                                  size: 14,
                                  color: p.textMuted,
                                ),
                              ),
                            ),
                            onSelect: () {
                              _controller.text = kw;
                              _startSearch(kw);
                            },
                          ),
                      ],
                    ),
                  ],

                  // Search aggregation status line (video sources mode)
                  if (_searchMode == 0 && _activeKeyword.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        if (_isSearching) ...[
                          SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: p.red,
                            ),
                          ),
                          const SizedBox(width: 8),
                        ],
                        Text(
                          '已聚合 $_totalResultCount 条 · ${_chunks.length} 站',
                          style: TextStyle(
                            color: p.textSecondary,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ],
                  SizedBox(height: (_searchMode == 0 && _chunks.isNotEmpty) ? 6 : 12),
                ],
              ),
            ),
          ),

          // PanSou Cloud Search Mode
          if (_searchMode == 1)
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                hPad,
                4,
                hPad + viewPadding.right,
                32 + viewPadding.bottom,
              ),
              sliver: SliverToBoxAdapter(
                child: PansouPanel(
                  key: ValueKey('search_pansou_${_activeKeyword.trim()}'),
                  sourceManager: widget.sourceManager,
                  keyword: _activeKeyword.isNotEmpty
                      ? _activeKeyword
                      : _controller.text.trim(),
                  autoSearch: _activeKeyword.trim().isNotEmpty,
                  posterUrl: _bestKnownPosterForKeyword(
                    _activeKeyword.isNotEmpty
                        ? _activeKeyword
                        : _controller.text.trim(),
                  ),
                  onPlayVod: (vod) {
                    if (widget.onPlayVod != null) {
                      widget.onPlayVod!(vod);
                    } else {
                      widget.onOpenDetail(vod);
                    }
                  },
                  onOpenSettings: widget.onOpenSettings,
                  onOpenCloudSettings: widget.onOpenSettings,
                ),
              ),
            )
          else ...[
            // Pinned compact 44px site-filter bar (pan/wogg sites pinned right after 全部)
            if (_activeKeyword.isNotEmpty && _chunks.isNotEmpty)
              SliverPersistentHeader(
                pinned: true,
                delegate: _SiteFilterHeaderDelegate(
                  palette: p,
                  chunks: List<SearchChunk>.unmodifiable(_chunks),
                  selectedSiteFilter: _selectedSiteFilter,
                  totalResultCount: _totalResultCount,
                  horizontalPadding: hPad,
                  rightInset: viewPadding.right,
                  onSelectFilter: (siteKey) =>
                      setState(() => _selectedSiteFilter = siteKey),
                ),
              ),

            // Results grid or empty state
            if (_activeKeyword.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    hPad,
                    0,
                    hPad + viewPadding.right,
                    viewPadding.bottom,
                  ),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.manage_search_rounded,
                          size: 46,
                          color: p.textMuted,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          '输入关键词搜索影片',
                          style: TextStyle(color: p.textSecondary),
                        ),
                      ],
                    ),
                  ),
                ),
              )
            else if (results.isEmpty && !_isSearching)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    hPad,
                    0,
                    hPad + viewPadding.right,
                    viewPadding.bottom,
                  ),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '未找到匹配影片',
                          style: TextStyle(color: p.textSecondary),
                        ),
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          onPressed: () => setState(() => _searchMode = 1),
                          icon: Icon(Icons.cloud_outlined, size: 17, color: p.gold),
                          label: const Text('去 PanSou 盘搜'),
                        ),
                      ],
                    ),
                  ),
                ),
              )
            else
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  hPad,
                  12,
                  hPad + viewPadding.right,
                  32 + viewPadding.bottom,
                ),
                sliver: SliverGrid(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    mainAxisSpacing: 18,
                    crossAxisSpacing: isWide ? 16 : 12,
                    childAspectRatio: 0.56,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (_, idx) {
                      final item = results[idx];
                      final isPan = _panBySiteKey[item.siteKey] ??
                          widget.sourceManager.isPanSiteKey(item.siteKey);
                      return PosterCard(
                        focusNode: idx == 0 ? _firstResultFocusNode : null,
                        title: item.title,
                        posterUrl: item.posterUrl,
                        remarks: item.remarks,
                        score: item.score,
                        siteBadge: item.siteName,
                        playSources: item.playSources,
                        isPanSource: isPan,
                        onPosterInvalid: _handlePosterInvalid,
                        onTap: () => widget.onOpenDetail(item),
                      );
                    },
                    childCount: results.length,
                    addAutomaticKeepAlives: false,
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

class _SiteFilterHeaderDelegate extends SliverPersistentHeaderDelegate {
  _SiteFilterHeaderDelegate({
    required this.palette,
    required this.chunks,
    required this.selectedSiteFilter,
    required this.totalResultCount,
    required this.horizontalPadding,
    required this.rightInset,
    required this.onSelectFilter,
  }) : _signature = chunks
            .map((c) => '${c.siteKey}:${c.items.length}:${c.isPanSite}')
            .join('|');

  final KineoPalette palette;
  final List<SearchChunk> chunks;
  final String selectedSiteFilter;
  final int totalResultCount;
  final double horizontalPadding;
  final double rightInset;
  final ValueChanged<String> onSelectFilter;
  final String _signature;

  static const double _barHeight = 44.0;

  @override
  double get minExtent => _barHeight;

  @override
  double get maxExtent => _barHeight;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    final p = context.kineo;
    return Container(
      height: _barHeight,
      decoration: BoxDecoration(
        color: p.pinnedBarBg,
        border: Border(
          bottom: BorderSide(color: p.hairline, width: 0.6),
        ),
      ),
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        addAutomaticKeepAlives: false,
        padding: EdgeInsets.fromLTRB(
          horizontalPadding,
          4,
          horizontalPadding + rightInset,
          4,
        ),
        itemCount: chunks.length + 1,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (_, idx) {
          if (idx == 0) {
            return KineoFocusPill(
              key: const ValueKey('search_site_all'),
              label: '全部 ($totalResultCount)',
              selected: selectedSiteFilter.isEmpty,
              autoSelectOnFocus: true,
              fontSize: 12.5,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
              onSelect: () => onSelectFilter(''),
            );
          }
          final chunk = chunks[idx - 1];
          return KineoFocusPill(
            key: ValueKey('search_site_${chunk.siteKey}'),
            leading: chunk.isPanSite
                ? Icon(
                    Icons.cloud_done_rounded,
                    size: 14,
                    color: selectedSiteFilter == chunk.siteKey
                        ? p.goldOnMedia
                        : p.gold,
                  )
                : null,
            label: '${chunk.siteName} (${chunk.items.length})',
            selected: selectedSiteFilter == chunk.siteKey,
            autoSelectOnFocus: true,
            fontSize: 12.5,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            onSelect: () => onSelectFilter(chunk.siteKey),
          );
        },
      ),
    );
  }

  @override
  bool shouldRebuild(covariant _SiteFilterHeaderDelegate oldDelegate) {
    return oldDelegate.palette != palette ||
        oldDelegate.selectedSiteFilter != selectedSiteFilter ||
        oldDelegate.totalResultCount != totalResultCount ||
        oldDelegate.horizontalPadding != horizontalPadding ||
        oldDelegate.rightInset != rightInset ||
        oldDelegate._signature != _signature;
  }
}
