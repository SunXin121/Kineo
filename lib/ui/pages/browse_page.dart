import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/media_meta.dart';
import '../../core/models/vod_item.dart';
import '../../core/sources/douban_discovery_engine.dart';
import '../../core/sources/source_manager.dart';
import '../../core/utils/title_cleaner.dart';
import '../theme/kineo_theme.dart';
import '../widgets/cinema_backdrop.dart';
import '../widgets/poster_card.dart';
import '../widgets/tv_focusable.dart';

/// Browse Cinema Wall: compact `CinemaBackdrop` synced to hovered/focused card,
/// category pill strip, deterministic 2D D-Pad multi-dimensional filter drawer,
/// adaptive multi-column poster grid, and automatic infinite scroll pagination.
class BrowsePage extends StatefulWidget {
  const BrowsePage({
    super.key,
    required this.sourceManager,
    required this.onOpenDetail,
    this.scrollController,
  });

  final SourceManager sourceManager;
  final ValueChanged<VodItem> onOpenDetail;
  final ScrollController? scrollController;

  @override
  State<BrowsePage> createState() => BrowsePageState();
}

class BrowsePageState extends State<BrowsePage> {
  late final ScrollController _scrollController;
  late final bool _ownsScrollController;

  final FocusNode _filterToggleNode =
      FocusNode(debugLabel: 'BrowseFilterToggle');
  final FocusNode _filterResetNode = FocusNode(debugLabel: 'BrowseFilterReset');
  final FocusNode _filterApplyNode = FocusNode(debugLabel: 'BrowseFilterApply');
  final FocusNode _firstPosterNode = FocusNode(debugLabel: 'BrowseFirstPoster');
  final Map<String, FocusNode> _catNodes = {};
  final Map<String, List<FocusNode>> _filterRowNodes = {};

  String _selectedTypeId = '';
  String _settledTypeId = '';
  String _lastSiteKey = '';
  Timer? _settleTimer;
  Timer? _transientWindowTimer;
  bool _recentTransientSwitch = false;
  int _requestSeq = 0;
  int _filterSeq = 0;
  int _page = 1;
  bool _isLoading = false;
  bool _hasMore = true;
  bool _filterOpen = false;
  BrowseFilterSelection _filters = const BrowseFilterSelection();
  List<BrowseFilterGroup> _filterGroups = BrowseFilterSelection.defaultGroups;
  final List<VodItem> _items = [];

  VodItem? _previewItem;
  String _previewCategoryId = '';
  MediaMeta? _previewMeta;
  String _lastMetaKey = '';
  final ValueNotifier<({VodItem? item, MediaMeta? meta})> _previewNotifier =
      ValueNotifier<({VodItem? item, MediaMeta? meta})>(
    (item: null, meta: null),
  );
  Timer? _metaDebounceTimer;
  int _lastCategoriesLen = -1;
  int _lastSitesLen = -1;

  @override
  void initState() {
    super.initState();
    _ownsScrollController = widget.scrollController == null;
    _scrollController = widget.scrollController ?? ScrollController();
    _lastCategoriesLen = widget.sourceManager.homeData.categories.length;
    _lastSitesLen = widget.sourceManager.sites.length;
    widget.sourceManager.addListener(_onManagerChanged);
    _scrollController.addListener(_onScroll);
    _syncFilterRowNodes(_filterGroups);
    _syncSiteAndLoad();
  }

  @override
  void dispose() {
    _settleTimer?.cancel();
    _transientWindowTimer?.cancel();
    _metaDebounceTimer?.cancel();
    _previewNotifier.dispose();
    widget.sourceManager.removeListener(_onManagerChanged);
    _scrollController.removeListener(_onScroll);
    if (_ownsScrollController) {
      _scrollController.dispose();
    }
    _filterToggleNode.dispose();
    _filterResetNode.dispose();
    _filterApplyNode.dispose();
    _firstPosterNode.dispose();
    for (final n in _catNodes.values) {
      n.dispose();
    }
    _catNodes.clear();
    for (final list in _filterRowNodes.values) {
      for (final n in list) {
        n.dispose();
      }
    }
    _filterRowNodes.clear();
    super.dispose();
  }

  FocusNode _nodeForCategory(String typeId) {
    return _catNodes.putIfAbsent(
      typeId,
      () => FocusNode(debugLabel: 'BrowseCat_$typeId'),
    );
  }

  void _syncFilterRowNodes(List<BrowseFilterGroup> groups) {
    final activeKeys = groups.map((g) => g.key).toSet();
    final staleKeys =
        _filterRowNodes.keys.where((k) => !activeKeys.contains(k)).toList();
    for (final k in staleKeys) {
      for (final n in _filterRowNodes.remove(k) ?? const <FocusNode>[]) {
        n.dispose();
      }
    }
    for (final g in groups) {
      final list = _filterRowNodes.putIfAbsent(g.key, () => []);
      while (list.length < g.options.length) {
        final idx = list.length;
        list.add(FocusNode(debugLabel: 'BrowseFilter_${g.key}_$idx'));
      }
      while (list.length > g.options.length) {
        list.removeLast().dispose();
      }
    }
  }

  bool get _isDoubanSite =>
      DoubanDiscoveryEngine.isDoubanSiteKey(
        widget.sourceManager.activeSite?.key ?? '',
      );

  List<BrowseFilterGroup> _composeFilterGroups(
    List<BrowseFilterGroup> baseGroups,
  ) {
    final cleaned = baseGroups.where((g) => g.key != 'channel').toList();
    if (_isDoubanSite) {
      return [BrowseFilterSelection.doubanChannelGroup, ...cleaned];
    }
    final categories = widget.sourceManager.homeData.categories;
    if (categories.isEmpty) return cleaned;
    return [
      BrowseFilterGroup(
        key: 'channel',
        label: '频道',
        options: [
          for (final c in categories)
            BrowseFilterOption(label: c.typeName, value: c.typeId),
        ],
      ),
      ...cleaned,
    ];
  }

  String _selectedValueForGroup(String key) {
    if (key == 'channel' && !_isDoubanSite) {
      return _selectedTypeId;
    }
    return _filters.valueForKey(key);
  }

  bool get _isCurrentFilterCategory {
    final cat = widget.sourceManager.homeData.categories
        .where((c) => c.typeId == _selectedTypeId)
        .firstOrNull;
    return cat?.typeName.contains('筛选') ?? false;
  }

  /// Called by `KineoShell._handleBackAction` so pressing Android TV Back while
  /// the filter drawer is open closes the drawer and drops focus straight onto
  /// the 1st poster card instead of popping to Home or the side rail.
  bool handleBackPressed() {
    if (!mounted || !_filterOpen) return false;
    _closeFilterAndFocusPoster();
    return true;
  }

  void _closeFilterAndFocusPoster() {
    setState(() => _filterOpen = false);
    if (_items.isNotEmpty) {
      KineoFocusNavigationTracker.markDirectionalNavigation();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _items.isNotEmpty) {
          _firstPosterNode.requestFocus();
        }
      });
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          (_catNodes[_selectedTypeId] ?? _filterToggleNode).requestFocus();
        }
      });
    }
  }

  void _markCurrentCategorySettled() {
    _settleTimer?.cancel();
    _transientWindowTimer?.cancel();
    _recentTransientSwitch = false;
    if (_selectedTypeId.isNotEmpty) {
      _settledTypeId = _selectedTypeId;
    }
  }

  void _guardSettledCategoryBeforeFilter() {
    _settleTimer?.cancel();
    if (_settledTypeId.isNotEmpty &&
        _selectedTypeId != _settledTypeId &&
        _recentTransientSwitch) {
      _recentTransientSwitch = false;
      _transientWindowTimer?.cancel();
      _selectCategory(_settledTypeId, settledImmediately: true);
    } else {
      _markCurrentCategorySettled();
    }
  }

  void _openFilterDrawer({bool focusFirst = true, int focusRow = 0}) {
    _guardSettledCategoryBeforeFilter();
    setState(() => _filterOpen = true);
    if (focusFirst) {
      KineoFocusNavigationTracker.markDirectionalNavigation();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _filterOpen) {
          _focusFilterRow(focusRow);
        }
      });
    }
  }

  void _focusFilterRow(int rowIndex, {int preferredColumn = -1}) {
    if (_filterGroups.isEmpty) return;
    final clampedRow = rowIndex.clamp(0, _filterGroups.length - 1);
    final group = _filterGroups[clampedRow];
    final nodes = _filterRowNodes[group.key];
    if (nodes == null || nodes.isEmpty) return;

    final selectedVal = _selectedValueForGroup(group.key);
    final selectedIdx = group.options.indexWhere((o) => o.value == selectedVal);
    var targetIdx = selectedIdx >= 0 ? selectedIdx : 0;
    if (selectedIdx <= 0 && preferredColumn >= 0) {
      targetIdx = preferredColumn.clamp(0, nodes.length - 1);
    }
    targetIdx = targetIdx.clamp(0, nodes.length - 1);
    KineoFocusNavigationTracker.markDirectionalNavigation();
    nodes[targetIdx].requestFocus();
  }

  void _focusTopCategoryBar() {
    KineoFocusNavigationTracker.markDirectionalNavigation();
    final target = _catNodes[_selectedTypeId] ?? _filterToggleNode;
    target.requestFocus();
  }

  void _focusFirstPoster() {
    if (_items.isEmpty) return;
    KineoFocusNavigationTracker.markDirectionalNavigation();
    _firstPosterNode.requestFocus();
  }

  KeyEventResult _handleTopBarKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      if (node != _filterToggleNode) {
        _markCurrentCategorySettled();
      }
      KineoFocusNavigationTracker.markDirectionalNavigation();
      if (_filterOpen && _filterGroups.isNotEmpty) {
        _focusFilterRow(0);
        return KeyEventResult.handled;
      }
      if (_items.isNotEmpty) {
        _firstPosterNode.requestFocus();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _handleFilterPillKeyEvent(
    int rowIndex,
    int colIndex,
    KeyEvent event,
  ) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown) {
      KineoFocusNavigationTracker.markDirectionalNavigation();
      if (rowIndex + 1 < _filterGroups.length) {
        _focusFilterRow(rowIndex + 1, preferredColumn: colIndex);
      } else {
        _filterApplyNode.requestFocus();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      KineoFocusNavigationTracker.markDirectionalNavigation();
      if (rowIndex > 0) {
        _focusFilterRow(rowIndex - 1, preferredColumn: colIndex);
      } else {
        _focusTopCategoryBar();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.browserBack) {
      _closeFilterAndFocusPoster();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _handleActionBarKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowUp) {
      if (_filterGroups.isNotEmpty) {
        _focusFilterRow(_filterGroups.length - 1);
      } else {
        _focusTopCategoryBar();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      if (_items.isNotEmpty) {
        _focusFirstPoster();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft &&
        node == _filterApplyNode &&
        !_filters.isEmpty) {
      KineoFocusNavigationTracker.markDirectionalNavigation();
      _filterResetNode.requestFocus();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight && node == _filterResetNode) {
      KineoFocusNavigationTracker.markDirectionalNavigation();
      _filterApplyNode.requestFocus();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.browserBack) {
      _closeFilterAndFocusPoster();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _onManagerChanged() {
    if (!mounted) return;
    final activeKey = widget.sourceManager.activeSite?.key ?? '';
    final catLen = widget.sourceManager.homeData.categories.length;
    final sitesLen = widget.sourceManager.sites.length;
    if (activeKey != _lastSiteKey) {
      _lastCategoriesLen = catLen;
      _lastSitesLen = sitesLen;
      _syncSiteAndLoad();
    } else if (_selectedTypeId.isEmpty && catLen > 0) {
      _lastCategoriesLen = catLen;
      _lastSitesLen = sitesLen;
      _syncSiteAndLoad();
    } else if (catLen != _lastCategoriesLen || sitesLen != _lastSitesLen) {
      _lastCategoriesLen = catLen;
      _lastSitesLen = sitesLen;
      setState(() {});
    }
  }

  void _syncSiteAndLoad() {
    _lastSiteKey = widget.sourceManager.activeSite?.key ?? '';
    _metaDebounceTimer?.cancel();
    _previewItem = null;
    _previewCategoryId = '';
    _previewMeta = null;
    _lastMetaKey = '';
    _previewNotifier.value = (item: null, meta: null);
    _settleTimer?.cancel();
    _transientWindowTimer?.cancel();
    _recentTransientSwitch = false;
    final categories = widget.sourceManager.homeData.categories;
    if (categories.isNotEmpty) {
      _settledTypeId = categories.first.typeId;
      _selectCategory(categories.first.typeId, settledImmediately: true);
    } else {
      _requestSeq++;
      final composed = _composeFilterGroups(BrowseFilterSelection.defaultGroups);
      setState(() {
        _selectedTypeId = '';
        _settledTypeId = '';
        _isLoading = false;
        _hasMore = false;
        _filterGroups = composed;
        _syncFilterRowNodes(composed);
        _items
          ..clear()
          ..addAll(widget.sourceManager.homeData.items);
        if (_items.isNotEmpty) _updatePreview(_items.first, immediateMeta: true);
      });
    }
  }

  Future<void> _selectCategory(
    String typeId, {
    bool settledImmediately = false,
  }) async {
    _requestSeq++;
    _settleTimer?.cancel();
    _transientWindowTimer?.cancel();
    final matchedCat = widget.sourceManager.homeData.categories
        .where((c) => c.typeId == typeId)
        .firstOrNull;
    final openByDefault = matchedCat?.typeName.contains('筛选') ?? false;
    if (settledImmediately || _settledTypeId.isEmpty) {
      _settledTypeId = typeId;
      _recentTransientSwitch = false;
    } else {
      _recentTransientSwitch = true;
      _settleTimer = Timer(const Duration(milliseconds: 900), () {
        if (!mounted ||
            _selectedTypeId != typeId ||
            _filterToggleNode.hasFocus) {
          return;
        }
        _settledTypeId = typeId;
      });
      _transientWindowTimer = Timer(const Duration(milliseconds: 1200), () {
        if (mounted) _recentTransientSwitch = false;
      });
    }
    final initialGroups = _composeFilterGroups(BrowseFilterSelection.defaultGroups);
    setState(() {
      _selectedTypeId = typeId;
      _page = 1;
      _isLoading = false;
      _hasMore = true;
      _filters = const BrowseFilterSelection();
      _filterOpen = openByDefault;
      _filterGroups = initialGroups;
      _syncFilterRowNodes(initialGroups);
      _items.clear();
    });
    if (matchedCat != null) {
      _loadFiltersForCategory(matchedCat);
    }
    await _loadNextPage();
  }

  Future<void> _loadFiltersForCategory(
    VodCategory category, {
    bool preserveCompatibleFilters = false,
  }) async {
    final seq = ++_filterSeq;
    try {
      final groups = await widget.sourceManager.loadCategoryFilters(category);
      if (!mounted || seq != _filterSeq || _selectedTypeId != category.typeId) {
        return;
      }
      final nextGroups = _composeFilterGroups(
        groups.isNotEmpty ? groups : BrowseFilterSelection.defaultGroups,
      );
      var nextFilters = _filters;
      if (preserveCompatibleFilters && !_filters.isEmpty) {
        for (final key in const ['by', 'class', 'area', 'year']) {
          final currentVal = nextFilters.valueForKey(key);
          if (currentVal.isEmpty) continue;
          final group = nextGroups.where((g) => g.key == key).firstOrNull;
          final compatible =
              group?.options.any((o) => o.value == currentVal) ?? false;
          if (!compatible) {
            nextFilters = nextFilters.withKeyValue(key, '');
          }
        }
      }
      setState(() {
        _filters = nextFilters;
        _filterGroups = nextGroups;
        _syncFilterRowNodes(nextGroups);
      });
    } catch (_) {}
  }

  Future<void> _switchChannelFromFilterDrawer(String typeId) async {
    final matchedCat = widget.sourceManager.homeData.categories
        .where((c) => c.typeId == typeId)
        .firstOrNull;
    if (matchedCat == null) return;
    _settleTimer?.cancel();
    _transientWindowTimer?.cancel();
    _recentTransientSwitch = false;
    _requestSeq++;
    setState(() {
      _selectedTypeId = typeId;
      _settledTypeId = typeId;
      _page = 1;
      _isLoading = false;
      _hasMore = true;
    });
    await _loadFiltersForCategory(matchedCat, preserveCompatibleFilters: true);
    if (!mounted || _selectedTypeId != typeId) return;
    await _loadNextPage(replaceExisting: true);
  }

  void _applyFilterValue(String key, String value) {
    if (key == 'channel' && !_isDoubanSite) {
      if (value == _selectedTypeId) {
        _closeFilterAndFocusPoster();
        return;
      }
      _switchChannelFromFilterDrawer(value);
      return;
    }
    final current = _filters.valueForKey(key);
    // Re-activating an already selected non-empty option confirms filters,
    // collapses the drawer, and moves focus straight to the first poster!
    if (value.isNotEmpty && current == value) {
      _closeFilterAndFocusPoster();
      return;
    }
    final nextFilters = _filters.withKeyValue(key, value);
    _requestSeq++;
    setState(() {
      _filters = nextFilters;
      _page = 1;
      _isLoading = false;
      _hasMore = true;
    });
    _loadNextPage(replaceExisting: true);
  }

  void _resetFilters() {
    if (_filters.isEmpty) return;
    _requestSeq++;
    setState(() {
      _filters = const BrowseFilterSelection();
      _page = 1;
      _isLoading = false;
      _hasMore = true;
    });
    _loadNextPage(replaceExisting: true);
  }

  Future<void> _loadNextPage({bool replaceExisting = false}) async {
    if ((_isLoading && !replaceExisting) || !_hasMore || _selectedTypeId.isEmpty) {
      return;
    }
    final seq = _requestSeq;
    setState(() => _isLoading = true);
    try {
      final fetched = await widget.sourceManager.loadCategory(
        _selectedTypeId,
        page: _page,
        filters: _filters.isEmpty ? null : _filters,
      );
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        if (replaceExisting) {
          _items.clear();
        }
        if (fetched.isEmpty) {
          _hasMore = false;
        } else {
          final existing = _items.map((e) => e.id).toSet();
          for (final item in fetched) {
            if (existing.add(item.id)) {
              _items.add(item);
            }
          }
          _page++;
          if (_items.isNotEmpty &&
              (replaceExisting ||
                  _previewItem == null ||
                  _previewCategoryId != _selectedTypeId)) {
            _previewCategoryId = _selectedTypeId;
            _updatePreview(_items.first, immediateMeta: true);
          }
        }
      });
    } catch (_) {
      if (mounted && seq == _requestSeq) setState(() => _hasMore = false);
    } finally {
      if (mounted && seq == _requestSeq) setState(() => _isLoading = false);
    }
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 420) {
      _loadNextPage();
    }
  }

  void _updatePreview(VodItem item, {bool immediateMeta = false}) {
    final sameItem = _previewItem?.vodKey == item.vodKey;
    _previewItem = item;
    final key = '${item.title}|${item.year}';
    if (key != _lastMetaKey) {
      _lastMetaKey = key;
      _previewMeta = null;
      _previewNotifier.value = (item: item, meta: null);
      _metaDebounceTimer?.cancel();
      void runFetch() {
        widget.sourceManager.mediaMetaService
            .fetchMeta(item.title, rawYear: item.year)
            .then((meta) {
          if (!mounted || _lastMetaKey != key) return;
          _previewMeta = meta;
          _previewNotifier.value = (item: _previewItem, meta: meta);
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
      _previewNotifier.value = (item: item, meta: _previewMeta);
    }
  }

  String _buildFilterSummary() {
    final catName = widget.sourceManager.homeData.categories
            .where((c) => c.typeId == _selectedTypeId)
            .map((c) => c.typeName)
            .firstOrNull ??
        '片库';
    if (_filters.isEmpty) {
      return '当前范围：$catName · 条件：全部（再次确认已选项或按「完成筛选」去选片）';
    }
    final labels = <String>[];
    for (final g in _filterGroups) {
      if (g.key == 'channel' && !_isDoubanSite) continue;
      final val = _filters.valueForKey(g.key);
      if (val.isEmpty) continue;
      final opt = g.options.where((o) => o.value == val).firstOrNull;
      labels.add(opt?.label ?? val);
    }
    return '当前范围：$catName · 已选 ${_filters.activeCount} 项：${labels.join(' · ')}';
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final isWide = KineoBreakpoints.isWide(context);
    final viewPadding = MediaQuery.paddingOf(context);
    final topInset = viewPadding.top;
    final rightInset = viewPadding.right;
    final bottomInset = viewPadding.bottom;
    final leftPad = isWide ? 32.0 : 16.0;
    final rightPad = (isWide ? 32.0 : 16.0) + rightInset;
    final categories = widget.sourceManager.homeData.categories;
    final hasPreviewCandidate =
        (_previewItem ?? (_items.isNotEmpty ? _items.first : null)) != null;

    // Tighten hero backdrop height when the filter drawer is open so at least
    // an entire row of live-updated posters remains visible simultaneously!
    final heroHeight =
        (_filterOpen ? (isWide ? 116.0 : 100.0) : (isWide ? 245.0 : 210.0)) +
            topInset;

    return CustomScrollView(
      key: const PageStorageKey('kineo_browse_scroll'),
      controller: _scrollController,
      slivers: [
        SliverToBoxAdapter(
          key: const ValueKey('browse_hero_backdrop'),
          child: ValueListenableBuilder<({VodItem? item, MediaMeta? meta})>(
            valueListenable: _previewNotifier,
            builder: (_, state, _) {
              final preview =
                  state.item ?? (_items.isNotEmpty ? _items.first : null);
              final previewMeta = state.meta;
              if (preview == null) return const SizedBox.shrink();
              return CinemaBackdrop(
                title: preview.title,
                posterUrl: preview.posterUrl,
                meta: previewMeta,
                height: heroHeight,
                compact: true,
                overlay: Padding(
                  padding: EdgeInsets.fromLTRB(
                    leftPad,
                    (_filterOpen ? 10 : 18) + topInset,
                    rightPad,
                    _filterOpen ? 12 : 18,
                  ),
                  child: Align(
                    alignment: Alignment.bottomLeft,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: isWide ? 540 : double.infinity,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            TitleCleaner.cleanTitle(preview.title),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: p.textPrimary,
                              fontSize: isWide ? (_filterOpen ? 20 : 24) : 18,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          if (!_filterOpen) ...[
                            const SizedBox(height: 6),
                            Text(
                              (previewMeta?.overview.isNotEmpty == true)
                                  ? previewMeta!.overview
                                  : (TitleCleaner.cleanRemarks(preview.remarks)
                                          .isNotEmpty
                                      ? TitleCleaner.cleanRemarks(
                                          preview.remarks,
                                        )
                                      : preview.siteName),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: p.textSecondary,
                                fontSize: 13,
                                height: 1.45,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),

        // Category pills (280ms debounced focus-to-switch on TV D-Pad) + Filter toggle
        if (categories.isNotEmpty)
          SliverToBoxAdapter(
            key: const ValueKey('browse_category_strip'),
            child: Padding(
              padding: EdgeInsets.only(top: !hasPreviewCandidate ? topInset : 0),
              child: SizedBox(
                height: 56,
                child: Row(
                  children: [
                    Expanded(
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        addAutomaticKeepAlives: false,
                        padding: EdgeInsets.fromLTRB(leftPad, 9, 10, 9),
                        itemCount: categories.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 10),
                        itemBuilder: (_, idx) {
                          final cat = categories[idx];
                          final selected = cat.typeId == _selectedTypeId;
                          return KineoFocusPill(
                            key: ValueKey('browse_cat_${cat.typeId}'),
                            focusNode: _nodeForCategory(cat.typeId),
                            label: cat.typeName,
                            selected: selected,
                            autoSelectOnFocus: true,
                            autoSelectDelay: const Duration(milliseconds: 280),
                            onKeyEvent: _handleTopBarKeyEvent,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 15,
                              vertical: 8,
                            ),
                            onSelect: () {
                              if (cat.typeId == _selectedTypeId) {
                                _markCurrentCategorySettled();
                                if (_filterOpen) {
                                  _focusFilterRow(0);
                                } else {
                                  _openFilterDrawer(focusFirst: true);
                                }
                              } else {
                                _selectCategory(cat.typeId);
                              }
                            },
                          );
                        },
                      ),
                    ),
                    Padding(
                      padding: EdgeInsets.only(right: rightPad),
                      child: KineoFocusPill(
                        key: const ValueKey('browse_filter_toggle'),
                        focusNode: _filterToggleNode,
                        label: _filters.isEmpty
                            ? '筛选'
                            : '筛选 · ${_filters.activeCount}',
                        selected: _filterOpen || !_filters.isEmpty,
                        autoSelectOnFocus: false,
                        onFocusChange: (focused) {
                          if (focused) {
                            _guardSettledCategoryBeforeFilter();
                          }
                        },
                        onKeyEvent: _handleTopBarKeyEvent,
                        leading: Icon(
                          _filterOpen
                              ? Icons.filter_alt_rounded
                              : Icons.tune_rounded,
                          size: 15,
                          color: (_filterOpen || !_filters.isEmpty)
                              ? Colors.white
                              : p.textSecondary,
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 13,
                          vertical: 8,
                        ),
                        onSelect: () {
                          _guardSettledCategoryBeforeFilter();
                          if (_filterOpen) {
                            setState(() => _filterOpen = false);
                          } else {
                            _openFilterDrawer(focusFirst: true);
                          }
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

        // Multi-dimensional collapsible filter drawer (频道 / 排序 / 类型 / 地区 / 年份)
        // Uses non-lazy SingleChildScrollView + Row so every FocusNode stays
        // mounted and 2D DPAD transitions never jump over or trap focus!
        if (categories.isNotEmpty && _filterOpen)
          SliverToBoxAdapter(
            key: const ValueKey('browse_filter_drawer'),
            child: Container(
              margin: EdgeInsets.fromLTRB(leftPad, 2, rightPad, 6),
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
              decoration: BoxDecoration(
                color: p.surface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: p.hairline),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var r = 0; r < _filterGroups.length; r++) ...[
                    Builder(
                      builder: (_) {
                        final group = _filterGroups[r];
                        final rowNodes = _filterRowNodes[group.key] ?? const [];
                        return SizedBox(
                          height: 38,
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              SizedBox(
                                width: 44,
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    group.label,
                                    style: TextStyle(
                                      color: p.textSecondary,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                              Expanded(
                                child: SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  padding:
                                      const EdgeInsets.fromLTRB(4, 3, 8, 3),
                                  child: Row(
                                    children: [
                                      for (var i = 0;
                                          i < group.options.length;
                                          i++) ...[
                                        if (i > 0) const SizedBox(width: 8),
                                        KineoFocusPill(
                                          key: ValueKey(
                                            'browse_filter_${group.key}_${group.options[i].value}',
                                          ),
                                          focusNode: i < rowNodes.length
                                              ? rowNodes[i]
                                              : null,
                                          label: group.options[i].label,
                                          selected:
                                              _selectedValueForGroup(group.key) ==
                                                  group.options[i].value,
                                          showSelectedCheck: true,
                                          autoSelectOnFocus: false,
                                          fontSize: 12.5,
                                          borderRadius: 10,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 4,
                                          ),
                                          onKeyEvent: (_, event) =>
                                              _handleFilterPillKeyEvent(
                                            r,
                                            i,
                                            event,
                                          ),
                                          onSelect: () => _applyFilterValue(
                                            group.key,
                                            group.options[i].value,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                    if (r + 1 < _filterGroups.length) const SizedBox(height: 1),
                  ],
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _buildFilterSummary(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: p.textSecondary,
                            fontSize: 11.5,
                          ),
                        ),
                      ),
                      if (_isLoading) ...[
                        const SizedBox(width: 8),
                        SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: p.red,
                          ),
                        ),
                      ],
                      if (!_filters.isEmpty) ...[
                        const SizedBox(width: 10),
                        KineoFocusPill(
                          key: const ValueKey('browse_filter_reset'),
                          focusNode: _filterResetNode,
                          label: '重置筛选',
                          selected: false,
                          autoSelectOnFocus: false,
                          fontSize: 12,
                          borderRadius: 10,
                          onKeyEvent: _handleActionBarKeyEvent,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 5,
                          ),
                          onSelect: _resetFilters,
                        ),
                      ],
                      const SizedBox(width: 8),
                      KineoFocusPill(
                        key: const ValueKey('browse_filter_apply'),
                        focusNode: _filterApplyNode,
                        label: '完成筛选 · 去选片',
                        selected: true,
                        autoSelectOnFocus: false,
                        fontSize: 12,
                        borderRadius: 10,
                        onKeyEvent: _handleActionBarKeyEvent,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 13,
                          vertical: 5,
                        ),
                        onSelect: _closeFilterAndFocusPoster,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),

        if (_items.isEmpty && !_isLoading)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Text(
                '暂无匹配影片，可点「重置筛选」或切换分类试试',
                style: TextStyle(color: p.textSecondary),
              ),
            ),
          )
        else
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              leftPad,
              8,
              rightPad,
              32 + bottomInset,
            ),
            sliver: SliverLayoutBuilder(
              builder: (_, constraints) {
                final columns = PosterCard.gridColumnCount(
                  constraints.crossAxisExtent,
                  isWide: isWide,
                );
                return SliverGrid(
                  gridDelegate: PosterCard.gridDelegate(
                    isWide: isWide,
                    childAspectRatio: 0.56,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (_, idx) {
                      final item = _items[idx];
                      final card = PosterCard(
                        focusNode: idx == 0 ? _firstPosterNode : null,
                        title: item.title,
                        posterUrl: item.posterUrl,
                        remarks: item.remarks,
                        score: item.score,
                        playSources: item.playSources,
                        isPanSource:
                            widget.sourceManager.isPanSiteKey(item.siteKey),
                        onHighlight: () => _updatePreview(item),
                        onTap: () => widget.onOpenDetail(item),
                      );
                      if (idx < columns) {
                        return Focus(
                          canRequestFocus: false,
                          skipTraversal: true,
                          onKeyEvent: (_, event) {
                            if (event is KeyDownEvent &&
                                event.logicalKey == LogicalKeyboardKey.arrowUp) {
                              KineoFocusNavigationTracker
                                  .markDirectionalNavigation();
                              if (_filterOpen) {
                                _filterApplyNode.requestFocus();
                                return KeyEventResult.handled;
                              }
                              if (_isCurrentFilterCategory || !_filters.isEmpty) {
                                _openFilterDrawer(
                                  focusFirst: true,
                                  focusRow: _filterGroups.isNotEmpty
                                      ? _filterGroups.length - 1
                                      : 0,
                                );
                                return KeyEventResult.handled;
                              }
                            }
                            return KeyEventResult.ignored;
                          },
                          child: card,
                        );
                      }
                      return card;
                    },
                    childCount: _items.length,
                    addAutomaticKeepAlives: false,
                  ),
                );
              },
            ),
          ),

        if (_isLoading)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: CircularProgressIndicator(color: p.red),
              ),
            ),
          ),
      ],
    );
  }
}
