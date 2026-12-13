import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/models/playback_models.dart';
import '../../core/models/site_config.dart';
import '../../core/models/vod_item.dart';
import '../../core/sources/source_manager.dart';
import '../theme/kineo_theme.dart';
import '../widgets/poster_card.dart';
import '../widgets/tv_focusable.dart';

/// Dedicated Short Drama (短剧专区) discovery page backed exclusively by
/// user-configured [SourceManager.duanjuSources] (separated from regular VOD
/// sites, mirroring how [LivePage] manages [SourceManager.liveSources]).
class DuanjuPage extends StatefulWidget {
  const DuanjuPage({
    super.key,
    required this.sourceManager,
    required this.onOpenDetail,
    this.onPlayShortDrama,
    this.onPlayShortDramaQueue,
    this.onGoSettings,
    this.showBackButton = false,
  });

  final SourceManager sourceManager;
  final ValueChanged<VodItem> onOpenDetail;
  final ValueChanged<VodItem>? onPlayShortDrama;
  final void Function(List<VodItem> queue, int initialIndex)?
      onPlayShortDramaQueue;
  final VoidCallback? onGoSettings;
  final bool showBackButton;

  @override
  State<DuanjuPage> createState() => _DuanjuPageState();
}

class _DuanjuPageState extends State<DuanjuPage> {
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _searchCtrl = TextEditingController();

  int _selectedSourceIdx = 0;
  List<VodCategory> _categories = const [];
  List<VodItem> _homeItems = const [];
  final List<VodItem> _items = [];
  String _selectedTypeId = '';
  int _page = 1;
  bool _isLoading = false;
  bool _hasMore = false;
  String _error = '';
  int _requestSeq = 0;
  String _lastDuanjuSig = '';
  String _loadedSourceKey = '';

  // Remote search state across dedicated short-drama sources
  StreamSubscription<SearchChunk>? _searchSub;
  int _searchSeq = 0;
  String _searchDraft = '';
  String _activeSearchQuery = '';
  bool _isSearching = false;
  final List<SearchChunk> _searchChunks = [];
  String _searchSourceFilterKey = '';

  bool get _isSearchMode => _activeSearchQuery.isNotEmpty;

  List<SiteConfig> get _enabledSources => widget.sourceManager.duanjuSources
      .where((s) => s.enabled)
      .toList(growable: false);

  String _computeDuanjuSig() => widget.sourceManager.duanjuSources
      .map((s) => '${s.key}:${s.enabled}:${s.apiUrl}:${s.name}')
      .join('|');

  @override
  void initState() {
    super.initState();
    _lastDuanjuSig = _computeDuanjuSig();
    widget.sourceManager.addListener(_onManagerChanged);
    _scrollController.addListener(_onScroll);
    _syncAndLoad();
  }

  @override
  void dispose() {
    _searchSub?.cancel();
    widget.sourceManager.removeListener(_onManagerChanged);
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onManagerChanged() {
    if (!mounted) return;
    final nextSig = _computeDuanjuSig();
    if (nextSig != _lastDuanjuSig) {
      _lastDuanjuSig = nextSig;
      _syncAndLoad();
    }
  }

  void _onScroll() {
    if (_isSearchMode || _isLoading || !_hasMore) return;
    if (!_scrollController.hasClients) return;
    final sources = _enabledSources;
    if (sources.isEmpty) return;
    final safeIdx = _selectedSourceIdx.clamp(0, sources.length - 1);
    final pos = _scrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 360) {
      unawaited(
        _loadCategoryPage(
          sources[safeIdx],
          _selectedTypeId,
          append: true,
        ),
      );
    }
  }

  void _syncAndLoad({bool forceRefresh = false}) {
    final sources = _enabledSources;
    if (sources.isEmpty) {
      _requestSeq++;
      _searchSub?.cancel();
      _searchSub = null;
      setState(() {
        _selectedSourceIdx = 0;
        _loadedSourceKey = '';
        _categories = const [];
        _homeItems = const [];
        _items.clear();
        _selectedTypeId = '';
        _page = 1;
        _isLoading = false;
        _hasMore = false;
        _error = '';
        _searchChunks.clear();
        _isSearching = false;
      });
      return;
    }

    var safeIdx = _selectedSourceIdx.clamp(0, sources.length - 1);
    if (_loadedSourceKey.isNotEmpty) {
      final preservedIdx =
          sources.indexWhere((s) => s.key == _loadedSourceKey);
      if (preservedIdx >= 0) {
        safeIdx = preservedIdx;
      }
    }

    final target = sources[safeIdx];
    if (_isSearchMode) {
      setState(() => _selectedSourceIdx = safeIdx);
      unawaited(_submitSearch(_activeSearchQuery));
      return;
    }

    if (forceRefresh || target.key != _loadedSourceKey) {
      unawaited(_loadSource(safeIdx, forceRefresh: forceRefresh));
    } else {
      setState(() => _selectedSourceIdx = safeIdx);
    }
  }

  Future<void> _loadSource(int index, {bool forceRefresh = false}) async {
    final sources = _enabledSources;
    if (sources.isEmpty) return;
    final safeIdx = index.clamp(0, sources.length - 1);
    final source = sources[safeIdx];
    final seq = ++_requestSeq;

    setState(() {
      _selectedSourceIdx = safeIdx;
      _loadedSourceKey = source.key;
      _categories = const [];
      _homeItems = const [];
      _items.clear();
      _selectedTypeId = '';
      _page = 1;
      _isLoading = true;
      _hasMore = false;
      _error = '';
    });

    try {
      final home = await widget.sourceManager.loadDuanjuSourceHome(
        source,
        forceRefresh: forceRefresh,
      );
      if (!mounted || seq != _requestSeq) return;

      final dedupedHome = <VodItem>[];
      final seen = <String>{};
      for (final item in home.items) {
        if (seen.add(item.vodKey)) {
          dedupedHome.add(item);
        }
      }

      if (dedupedHome.isNotEmpty || home.categories.isEmpty) {
        setState(() {
          _categories = home.categories;
          _homeItems = List<VodItem>.unmodifiable(dedupedHome);
          _items
            ..clear()
            ..addAll(dedupedHome);
          _selectedTypeId = '';
          _page = 1;
          _hasMore = dedupedHome.isNotEmpty && source.type != SiteType.panHtml;
          _isLoading = false;
        });
        return;
      }

      // Source returned category list without home feed items -> auto-load category #1.
      final firstCat = home.categories.first;
      setState(() {
        _categories = home.categories;
        _homeItems = const [];
        _selectedTypeId = firstCat.typeId;
        _page = 1;
        _hasMore = true;
      });
      await _loadCategoryPage(
        source,
        firstCat.typeId,
        append: false,
        seqOverride: seq,
      );
    } catch (e) {
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        _isLoading = false;
        _hasMore = false;
        _error = '加载短剧源「${source.name}」失败：$e';
      });
    }
  }

  Future<void> _selectCategory(String typeId) async {
    final sources = _enabledSources;
    if (sources.isEmpty) return;
    final safeIdx = _selectedSourceIdx.clamp(0, sources.length - 1);
    final source = sources[safeIdx];

    if (typeId.isEmpty && _homeItems.isNotEmpty) {
      _requestSeq++;
      setState(() {
        _selectedTypeId = '';
        _page = 1;
        _error = '';
        _isLoading = false;
        _hasMore = source.type != SiteType.panHtml;
        _items
          ..clear()
          ..addAll(_homeItems);
      });
      return;
    }

    setState(() {
      _selectedTypeId = typeId;
      _page = 1;
      _hasMore = true;
      _error = '';
    });
    await _loadCategoryPage(source, typeId, append: false);
  }

  Future<void> _loadCategoryPage(
    SiteConfig source,
    String typeId, {
    required bool append,
    int? seqOverride,
  }) async {
    final nextPage = append ? _page + 1 : 1;
    final seq = seqOverride ?? ++_requestSeq;

    setState(() {
      _isLoading = true;
      if (!append) _error = '';
    });

    try {
      final list = await widget.sourceManager.loadDuanjuPage(
        source,
        typeId: typeId,
        page: nextPage,
      );
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        if (!append) _items.clear();
        final existing = _items.map((e) => e.vodKey).toSet();
        var added = 0;
        for (final item in list) {
          if (existing.add(item.vodKey)) {
            _items.add(item);
            added++;
          }
        }
        _page = nextPage;
        _hasMore = list.isNotEmpty && added > 0;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        _isLoading = false;
        _hasMore = false;
        if (!append) _error = '加载「${source.name}」短剧失败：$e';
      });
    }
  }

  void _clearSearch() {
    _searchSub?.cancel();
    _searchSub = null;
    _searchSeq++;
    if (_searchCtrl.text.isNotEmpty) {
      _searchCtrl.clear();
    }
    setState(() {
      _searchDraft = '';
      _activeSearchQuery = '';
      _isSearching = false;
      _searchChunks.clear();
      _searchSourceFilterKey = '';
    });
    final sources = _enabledSources;
    if (_items.isEmpty && sources.isNotEmpty && !_isLoading) {
      final safeIdx = _selectedSourceIdx.clamp(0, sources.length - 1);
      unawaited(_loadSource(safeIdx));
    }
  }

  Future<void> _submitSearch(String rawQuery) async {
    final kw = rawQuery.trim();
    if (kw.isEmpty) {
      _clearSearch();
      return;
    }

    _searchSub?.cancel();
    _searchSub = null;
    final seq = ++_searchSeq;

    if (_searchCtrl.text.trim() != kw) {
      _searchCtrl.value = TextEditingValue(
        text: kw,
        selection: TextSelection.collapsed(offset: kw.length),
      );
    }

    setState(() {
      _searchDraft = kw;
      _activeSearchQuery = kw;
      _isSearching = true;
      _searchChunks.clear();
      _searchSourceFilterKey = '';
    });

    final sources = _enabledSources;
    if (sources.isEmpty) {
      if (mounted && seq == _searchSeq) {
        setState(() => _isSearching = false);
      }
      return;
    }

    // Prioritize the currently selected short-drama source first while
    // searching all configured short-drama sources concurrently.
    final safeIdx = _selectedSourceIdx.clamp(0, sources.length - 1);
    final orderedSources = <SiteConfig>[
      sources[safeIdx],
      for (var i = 0; i < sources.length; i++)
        if (i != safeIdx) sources[i],
    ];

    _searchSub = widget.sourceManager
        .searchDuanjuSources(kw, sources: orderedSources)
        .listen(
      (chunk) {
        if (!mounted || seq != _searchSeq) return;
        if (chunk.completed) {
          setState(() => _isSearching = false);
          return;
        }
        if (chunk.items.isNotEmpty) {
          setState(() {
            _searchChunks.add(chunk);
            final sorted = SourceManager.sortSearchChunks(
              _searchChunks,
              panFirst: widget.sourceManager.hasCloudDriveBound,
            );
            final backfilled = SourceManager.backfillMissingPosters(sorted);
            _searchChunks
              ..clear()
              ..addAll(backfilled);
          });
        }
      },
      onDone: () {
        if (mounted && seq == _searchSeq) {
          setState(() => _isSearching = false);
        }
      },
      onError: (_) {
        if (mounted && seq == _searchSeq) {
          setState(() => _isSearching = false);
        }
      },
    );
  }

  List<VodItem> _collectSearchResults({String sourceKeyFilter = ''}) {
    final out = <VodItem>[];
    final seen = <String>{};
    for (final chunk in _searchChunks) {
      if (sourceKeyFilter.isNotEmpty && chunk.siteKey != sourceKeyFilter) {
        continue;
      }
      for (final item in chunk.items) {
        if (seen.add(item.vodKey)) {
          out.add(item);
        }
      }
    }
    return out;
  }

  void _openShortDramaAt(List<VodItem> list, int index) {
    if (index < 0 || index >= list.length) return;
    if (widget.onPlayShortDramaQueue != null) {
      widget.onPlayShortDramaQueue!(List<VodItem>.unmodifiable(list), index);
      return;
    }
    (widget.onPlayShortDrama ?? widget.onOpenDetail)(list[index]);
  }

  void _handleRefresh() {
    if (_isSearchMode) {
      unawaited(_submitSearch(_activeSearchQuery));
      return;
    }
    final sources = _enabledSources;
    if (sources.isEmpty) return;
    final safeIdx = _selectedSourceIdx.clamp(0, sources.length - 1);
    if (_selectedTypeId.isEmpty) {
      unawaited(_loadSource(safeIdx, forceRefresh: true));
    } else {
      unawaited(
        _loadCategoryPage(sources[safeIdx], _selectedTypeId, append: false),
      );
    }
  }

  Widget _buildSearchField(KineoPalette p) {
    final hasText = _searchDraft.isNotEmpty || _isSearchMode;
    return TextField(
      key: const ValueKey('duanju_search_input'),
      controller: _searchCtrl,
      textInputAction: TextInputAction.search,
      onSubmitted: _submitSearch,
      onChanged: (v) {
        setState(() => _searchDraft = v);
        if (v.trim().isEmpty && _isSearchMode) {
          _clearSearch();
        }
      },
      style: TextStyle(color: p.textPrimary, fontSize: 12.5),
      decoration: InputDecoration(
        hintText: '搜索短剧源...',
        prefixIcon: Icon(
          Icons.search_rounded,
          size: 16,
          color: p.textMuted,
        ),
        suffixIconConstraints: const BoxConstraints(
          minWidth: 32,
          minHeight: 32,
        ),
        suffixIcon: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (hasText)
              IconButton(
                key: const ValueKey('duanju_search_clear_btn'),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                tooltip: '清除搜索',
                icon: const Icon(Icons.close_rounded, size: 15),
                onPressed: _clearSearch,
              ),
            IconButton(
              key: const ValueKey('duanju_search_btn'),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 30, minHeight: 28),
              tooltip: '搜索短剧源',
              icon: _isSearching
                  ? SizedBox(
                      width: 13,
                      height: 13,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.8,
                        color: p.red,
                      ),
                    )
                  : Icon(
                      Icons.arrow_forward_rounded,
                      size: 16,
                      color: hasText ? p.red : p.textMuted,
                    ),
              onPressed: () => _submitSearch(_searchCtrl.text),
            ),
          ],
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 10,
          vertical: 0,
        ),
        isDense: true,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final isWide = KineoBreakpoints.isWide(context);
    final viewPadding = MediaQuery.paddingOf(context);
    final sources = _enabledSources;
    final safeSourceIdx =
        sources.isEmpty ? 0 : _selectedSourceIdx.clamp(0, sources.length - 1);
    final allSearchItems =
        _isSearchMode ? _collectSearchResults() : const <VodItem>[];
    final visibleItems = _isSearchMode
        ? (_searchSourceFilterKey.isEmpty
            ? allSearchItems
            : _collectSearchResults(sourceKeyFilter: _searchSourceFilterKey))
        : _items;

    return Scaffold(
      backgroundColor: p.canvas,
      body: Padding(
        padding: EdgeInsets.fromLTRB(
          isWide ? 32 : 16,
          16 + viewPadding.top,
          (isWide ? 32 : 16) + viewPadding.right,
          viewPadding.bottom,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header row
            Row(
              children: [
                if (widget.showBackButton) ...[
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icon(
                      Icons.arrow_back_rounded,
                      color: p.textPrimary,
                    ),
                    tooltip: '返回',
                  ),
                  const SizedBox(width: 4),
                ],
                Expanded(
                  child: Row(
                    children: [
                      Icon(Icons.bolt_rounded, color: p.red, size: 22),
                      const SizedBox(width: 6),
                      Text(
                        '短剧专区',
                        style: TextStyle(
                          color: p.textPrimary,
                          fontSize: isWide ? 20 : 18,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      if (sources.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Flexible(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: p.red
                                  .withValues(alpha: p.isDark ? 0.18 : 0.10),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              '${sources.length} 个短剧源',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: p.red,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (isWide && (sources.isNotEmpty || _isSearchMode))
                  SizedBox(
                    width: 248,
                    height: 36,
                    child: _buildSearchField(p),
                  ),
                if (visibleItems.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    key: const ValueKey('duanju_binge_btn'),
                    style: FilledButton.styleFrom(
                      backgroundColor: p.red,
                      foregroundColor: Colors.white,
                      visualDensity: isWide ? null : VisualDensity.compact,
                      padding: EdgeInsets.symmetric(
                        horizontal: isWide ? 12 : 9,
                        vertical: isWide ? 8 : 6,
                      ),
                      minimumSize: Size(0, isWide ? 36 : 34),
                    ),
                    onPressed: () => _openShortDramaAt(visibleItems, 0),
                    icon: const Icon(Icons.play_arrow_rounded, size: 17),
                    label: Text(
                      isWide ? '开启连刷' : '连刷',
                      style: TextStyle(
                        fontSize: isWide ? 13 : 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
                if (sources.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    key: const ValueKey('duanju_refresh_btn'),
                    style: isWide
                        ? null
                        : OutlinedButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            minimumSize: const Size(0, 34),
                          ),
                    onPressed: _isLoading ? null : _handleRefresh,
                    icon: _isLoading && !_isSearchMode
                        ? SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: p.red,
                            ),
                          )
                        : const Icon(Icons.refresh_rounded, size: 16),
                    label: Text(
                      '刷新',
                      style: isWide ? null : const TextStyle(fontSize: 12.5),
                    ),
                  ),
                ],
              ],
            ),

            if (!isWide && (sources.isNotEmpty || _isSearchMode)) ...[
              const SizedBox(height: 10),
              SizedBox(
                height: 38,
                child: _buildSearchField(p),
              ),
            ],

            if (_isSearchMode) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  if (_isSearching) ...[
                    SizedBox(
                      width: 13,
                      height: 13,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: p.red,
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: Text(
                      _isSearching
                          ? '正在搜索 ${sources.length} 个短剧源「$_activeSearchQuery」· 已找到 ${allSearchItems.length} 部'
                          : '搜索「$_activeSearchQuery」· 共找到 ${allSearchItems.length} 部短剧'
                              '${_searchChunks.isNotEmpty ? '（${_searchChunks.length} 个源）' : ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: p.textSecondary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    key: const ValueKey('duanju_exit_search_btn'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      minimumSize: const Size(0, 28),
                    ),
                    onPressed: _clearSearch,
                    child: const Text('返回短剧', style: TextStyle(fontSize: 12)),
                  ),
                ],
              ),
              if (_searchChunks.isNotEmpty) ...[
                const SizedBox(height: 6),
                SizedBox(
                  height: 40,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    addAutomaticKeepAlives: false,
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    itemCount: _searchChunks.length + 1,
                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                    itemBuilder: (_, idx) {
                      if (idx == 0) {
                        return KineoFocusPill(
                          key: const ValueKey('duanju_search_src_all'),
                          label: '全部结果 (${allSearchItems.length})',
                          selected: _searchSourceFilterKey.isEmpty,
                          fontSize: 12,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          onSelect: () =>
                              setState(() => _searchSourceFilterKey = ''),
                        );
                      }
                      final chunk = _searchChunks[idx - 1];
                      return KineoFocusPill(
                        key: ValueKey('duanju_search_src_${chunk.siteKey}'),
                        label: '${chunk.siteName} (${chunk.items.length})',
                        selected: _searchSourceFilterKey == chunk.siteKey,
                        fontSize: 12,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        onSelect: () => setState(
                          () => _searchSourceFilterKey = chunk.siteKey,
                        ),
                      );
                    },
                  ),
                ),
              ],
            ] else if (sources.isNotEmpty) ...[
              const SizedBox(height: 12),
              SizedBox(
                height: 44,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  addAutomaticKeepAlives: false,
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  itemCount: sources.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 8),
                  itemBuilder: (_, idx) {
                    return KineoFocusPill(
                      key: ValueKey('duanju_src_$idx'),
                      label: sources[idx].name,
                      selected: safeSourceIdx == idx,
                      autoSelectOnFocus: false,
                      fontSize: 12.5,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 7,
                      ),
                      onSelect: () => _loadSource(idx),
                    );
                  },
                ),
              ),
            ],

            if (!_isSearchMode && _categories.isNotEmpty) ...[
              const SizedBox(height: 6),
              SizedBox(
                height: 38,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  addAutomaticKeepAlives: false,
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  itemCount: _homeItems.isNotEmpty
                      ? _categories.length + 1
                      : _categories.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 6),
                  itemBuilder: (_, idx) {
                    if (_homeItems.isNotEmpty && idx == 0) {
                      return KineoFocusPill(
                        key: const ValueKey('duanju_cat_all'),
                        label: '全部',
                        selected: _selectedTypeId.isEmpty,
                        fontSize: 11.5,
                        selectedColor: p.secondarySelectedBg,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 5,
                        ),
                        onSelect: () => _selectCategory(''),
                      );
                    }
                    final cat =
                        _categories[_homeItems.isNotEmpty ? idx - 1 : idx];
                    return KineoFocusPill(
                      key: ValueKey('duanju_cat_${cat.typeId}'),
                      label: cat.typeName,
                      selected: _selectedTypeId == cat.typeId,
                      fontSize: 11.5,
                      selectedColor: p.secondarySelectedBg,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 5,
                      ),
                      onSelect: () => _selectCategory(cat.typeId),
                    );
                  },
                ),
              ),
            ],

            const SizedBox(height: 14),

            Expanded(
              child: _buildBody(p, isWide, sources, visibleItems),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(
    KineoPalette p,
    bool isWide,
    List<SiteConfig> sources,
    List<VodItem> visibleItems,
  ) {
    if (sources.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.bolt_rounded, color: p.textMuted, size: 48),
              const SizedBox(height: 12),
              Text(
                '尚未添加短剧源',
                style: TextStyle(
                  color: p.textPrimary,
                  fontSize: 16.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '请在设置中添加短剧源，或将已有站源移至短剧源',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: p.textSecondary,
                  fontSize: 13,
                ),
              ),
              if (widget.onGoSettings != null) ...[
                const SizedBox(height: 16),
                FilledButton.icon(
                  key: const ValueKey('duanju_go_settings_btn'),
                  onPressed: () {
                    if (widget.showBackButton &&
                        Navigator.of(context).canPop()) {
                      Navigator.of(context).pop();
                    }
                    widget.onGoSettings!.call();
                  },
                  icon: const Icon(Icons.settings_rounded, size: 16),
                  label: const Text('前往设置添加短剧源'),
                ),
              ],
            ],
          ),
        ),
      );
    }

    if (!_isSearchMode && _error.isNotEmpty && _items.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline_rounded, color: p.red, size: 40),
            const SizedBox(height: 10),
            Text(
              _error,
              textAlign: TextAlign.center,
              style: TextStyle(color: p.textSecondary, fontSize: 13.5),
            ),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              onPressed: _handleRefresh,
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: const Text('重试'),
            ),
          ],
        ),
      );
    }

    if (_isSearchMode) {
      if (_isSearching && visibleItems.isEmpty) {
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(color: p.red),
              const SizedBox(height: 14),
              Text(
                '正在并发搜索 ${sources.length} 个短剧源「$_activeSearchQuery」...',
                textAlign: TextAlign.center,
                style: TextStyle(color: p.textSecondary, fontSize: 13.5),
              ),
            ],
          ),
        );
      }
      if (visibleItems.isEmpty) {
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.search_off_rounded, color: p.textMuted, size: 42),
              const SizedBox(height: 10),
              Text(
                '未在短剧源中找到与「$_activeSearchQuery」相关的短剧',
                textAlign: TextAlign.center,
                style: TextStyle(color: p.textSecondary, fontSize: 13.5),
              ),
              const SizedBox(height: 14),
              OutlinedButton.icon(
                onPressed: _clearSearch,
                icon: const Icon(Icons.close_rounded, size: 16),
                label: const Text('返回短剧列表'),
              ),
            ],
          ),
        );
      }
    } else {
      if (_isLoading && visibleItems.isEmpty) {
        return Center(child: CircularProgressIndicator(color: p.red));
      }
      if (visibleItems.isEmpty) {
        return Center(
          child: Text(
            '当前短剧源暂无片单',
            style: TextStyle(color: p.textSecondary, fontSize: 13.5),
          ),
        );
      }
    }

    final showTailSpinner = !_isSearchMode && _isLoading;

    return GridView.builder(
      key: PageStorageKey(
        _isSearchMode ? 'kineo_duanju_search_grid' : 'kineo_duanju_grid',
      ),
      controller: _isSearchMode ? null : _scrollController,
      padding: const EdgeInsets.only(bottom: 36),
      addAutomaticKeepAlives: false,
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: isWide ? 172 : 138,
        mainAxisSpacing: 16,
        crossAxisSpacing: 14,
        childAspectRatio: isWide ? 0.52 : 0.47,
      ),
      itemCount: visibleItems.length + (showTailSpinner ? 1 : 0),
      itemBuilder: (_, idx) {
        if (idx >= visibleItems.length) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: CircularProgressIndicator(strokeWidth: 2, color: p.red),
            ),
          );
        }
        final item = visibleItems[idx];
        return PosterCard(
          title: item.title,
          posterUrl: item.posterUrl,
          remarks: item.remarks.isNotEmpty
              ? item.remarks
              : (item.typeName.isNotEmpty ? item.typeName : '短剧'),
          subtitle: item.siteName,
          isPanSource: widget.sourceManager.isPanSiteKey(item.siteKey),
          onTap: () => _openShortDramaAt(visibleItems, idx),
        );
      },
    );
  }
}
