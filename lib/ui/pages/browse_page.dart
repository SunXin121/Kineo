import 'package:material_ui/material_ui.dart';

import '../../core/models/media_meta.dart';
import '../../core/models/vod_item.dart';
import '../../core/sources/source_manager.dart';
import '../../core/utils/title_cleaner.dart';
import '../theme/cupo_theme.dart';
import '../widgets/cinema_backdrop.dart';
import '../widgets/poster_card.dart';
import '../widgets/tv_focusable.dart';

/// Browse Cinema Wall: compact `CinemaBackdrop` synced to hovered/focused card,
/// category pill strip, adaptive multi-column poster grid (3 cols mobile, 5-6
/// cols desktop/TV), and automatic infinite scroll pagination.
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
  State<BrowsePage> createState() => _BrowsePageState();
}

class _BrowsePageState extends State<BrowsePage> {
  late final ScrollController _scrollController;
  late final bool _ownsScrollController;

  String _selectedTypeId = '';
  String _lastSiteKey = '';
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

  @override
  void initState() {
    super.initState();
    _ownsScrollController = widget.scrollController == null;
    _scrollController = widget.scrollController ?? ScrollController();
    widget.sourceManager.addListener(_onManagerChanged);
    _scrollController.addListener(_onScroll);
    _syncSiteAndLoad();
  }

  @override
  void dispose() {
    widget.sourceManager.removeListener(_onManagerChanged);
    _scrollController.removeListener(_onScroll);
    if (_ownsScrollController) {
      _scrollController.dispose();
    }
    super.dispose();
  }

  void _onManagerChanged() {
    if (!mounted) return;
    final activeKey = widget.sourceManager.activeSite?.key ?? '';
    if (activeKey != _lastSiteKey) {
      _syncSiteAndLoad();
    } else if (_selectedTypeId.isEmpty &&
        widget.sourceManager.homeData.categories.isNotEmpty) {
      _syncSiteAndLoad();
    } else {
      setState(() {});
    }
  }

  void _syncSiteAndLoad() {
    _lastSiteKey = widget.sourceManager.activeSite?.key ?? '';
    _previewItem = null;
    _previewCategoryId = '';
    _previewMeta = null;
    _lastMetaKey = '';
    final categories = widget.sourceManager.homeData.categories;
    if (categories.isNotEmpty) {
      _selectCategory(categories.first.typeId);
    } else {
      _requestSeq++;
      setState(() {
        _selectedTypeId = '';
        _isLoading = false;
        _hasMore = false;
        _items
          ..clear()
          ..addAll(widget.sourceManager.homeData.items);
        if (_items.isNotEmpty) _updatePreview(_items.first, notify: false);
      });
    }
  }

  Future<void> _selectCategory(String typeId) async {
    _requestSeq++;
    final matchedCat = widget.sourceManager.homeData.categories
        .where((c) => c.typeId == typeId)
        .firstOrNull;
    final openByDefault = matchedCat?.typeName.contains('筛选') ?? false;
    setState(() {
      _selectedTypeId = typeId;
      _page = 1;
      _isLoading = false;
      _hasMore = true;
      _filters = const BrowseFilterSelection();
      _filterOpen = openByDefault;
      _items.clear();
      // Keep the existing _previewItem mounted while the new category loads so
      // the hero sliver never unmounts and the category pill FocusNode is never
      // dropped during D-Pad left/right browsing.
    });
    if (matchedCat != null) {
      _loadFiltersForCategory(matchedCat);
    }
    await _loadNextPage();
  }

  Future<void> _loadFiltersForCategory(VodCategory category) async {
    final seq = ++_filterSeq;
    try {
      final groups = await widget.sourceManager.loadCategoryFilters(category);
      if (!mounted || seq != _filterSeq || _selectedTypeId != category.typeId) {
        return;
      }
      setState(() {
        _filterGroups =
            groups.isNotEmpty ? groups : BrowseFilterSelection.defaultGroups;
      });
    } catch (_) {}
  }

  void _applyFilterValue(String key, String value) {
    final current = _filters.valueForKey(key);
    final nextValue = (current == value && value.isNotEmpty) ? '' : value;
    final nextFilters = _filters.withKeyValue(key, nextValue);
    _requestSeq++;
    setState(() {
      _filters = nextFilters;
      _page = 1;
      _isLoading = false;
      _hasMore = true;
      _items.clear();
    });
    _loadNextPage();
  }

  void _resetFilters() {
    if (_filters.isEmpty) return;
    _requestSeq++;
    setState(() {
      _filters = const BrowseFilterSelection();
      _page = 1;
      _isLoading = false;
      _hasMore = true;
      _items.clear();
    });
    _loadNextPage();
  }

  Future<void> _loadNextPage() async {
    if (_isLoading || !_hasMore || _selectedTypeId.isEmpty) return;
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
              (_previewItem == null ||
                  _previewCategoryId != _selectedTypeId)) {
            _previewCategoryId = _selectedTypeId;
            _updatePreview(_items.first, notify: false);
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

  void _updatePreview(VodItem item, {bool notify = true}) {
    _previewItem = item;
    final key = '${item.title}|${item.year}';
    if (key != _lastMetaKey) {
      _lastMetaKey = key;
      _previewMeta = null;
      widget.sourceManager.mediaMetaService
          .fetchMeta(item.title, rawYear: item.year)
          .then((meta) {
        if (!mounted || _lastMetaKey != key) return;
        setState(() => _previewMeta = meta);
      }).catchError((_) {});
    }
    if (notify && mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final isWide = CupoBreakpoints.isWide(context);
    final viewPadding = MediaQuery.paddingOf(context);
    final topInset = viewPadding.top;
    final rightInset = viewPadding.right;
    final bottomInset = viewPadding.bottom;
    final leftPad = isWide ? 32.0 : 16.0;
    final rightPad = (isWide ? 32.0 : 16.0) + rightInset;
    final categories = widget.sourceManager.homeData.categories;
    final preview = _previewItem ?? (_items.isNotEmpty ? _items.first : null);
    final columns = isWide
        ? (MediaQuery.sizeOf(context).width >= 1240 ? 6 : 5)
        : 3;

    return CustomScrollView(
      key: const PageStorageKey('cupo_browse_scroll'),
      controller: _scrollController,
      slivers: [
        SliverToBoxAdapter(
          key: const ValueKey('browse_hero_backdrop'),
          child: preview == null
              ? const SizedBox.shrink()
              : CinemaBackdrop(
                  title: preview.title,
                  posterUrl: preview.posterUrl,
                  meta: _previewMeta,
                  height: (isWide ? 245 : 210) + topInset,
                  compact: true,
                  overlay: Padding(
                    padding: EdgeInsets.fromLTRB(
                      leftPad,
                      18 + topInset,
                      rightPad,
                      18,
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
                                color: CupoColors.textPrimary,
                                fontSize: isWide ? 24 : 20,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              (_previewMeta?.overview.isNotEmpty == true)
                                  ? _previewMeta!.overview
                                  : (TitleCleaner.cleanRemarks(preview.remarks)
                                          .isNotEmpty
                                      ? TitleCleaner.cleanRemarks(
                                          preview.remarks,
                                        )
                                      : preview.siteName),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: CupoColors.textSecondary,
                                fontSize: 13,
                                height: 1.45,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
        ),

        // Category pills (120ms debounced focus-to-switch on TV D-Pad) + Filter toggle
        if (categories.isNotEmpty)
          SliverToBoxAdapter(
            key: const ValueKey('browse_category_strip'),
            child: Padding(
              padding: EdgeInsets.only(top: preview == null ? topInset : 0),
              child: SizedBox(
                height: 56,
                child: Row(
                  children: [
                    Expanded(
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        padding: EdgeInsets.fromLTRB(leftPad, 9, 10, 9),
                        itemCount: categories.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 10),
                        itemBuilder: (_, idx) {
                          final cat = categories[idx];
                          final selected = cat.typeId == _selectedTypeId;
                          return CupoFocusPill(
                            key: ValueKey('browse_cat_${cat.typeId}'),
                            label: cat.typeName,
                            selected: selected,
                            autoSelectOnFocus: true,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 15,
                              vertical: 8,
                            ),
                            onSelect: () => _selectCategory(cat.typeId),
                          );
                        },
                      ),
                    ),
                    Padding(
                      padding: EdgeInsets.only(right: rightPad),
                      child: CupoFocusPill(
                        key: const ValueKey('browse_filter_toggle'),
                        label: _filters.isEmpty
                            ? '筛选'
                            : '筛选 · ${_filters.activeCount}',
                        selected: _filterOpen || !_filters.isEmpty,
                        autoSelectOnFocus: false,
                        leading: Icon(
                          _filterOpen
                              ? Icons.filter_alt_rounded
                              : Icons.tune_rounded,
                          size: 15,
                          color: (_filterOpen || !_filters.isEmpty)
                              ? Colors.white
                              : CupoColors.textSecondary,
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 13,
                          vertical: 8,
                        ),
                        onSelect: () {
                          setState(() => _filterOpen = !_filterOpen);
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

        // Multi-dimensional collapsible filter drawer (排序 / 类型 / 地区 / 年份)
        if (categories.isNotEmpty && _filterOpen)
          SliverToBoxAdapter(
            key: const ValueKey('browse_filter_drawer'),
            child: Container(
              margin: EdgeInsets.fromLTRB(leftPad, 2, rightPad, 10),
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              decoration: BoxDecoration(
                color: CupoColors.surface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: CupoColors.hairline),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final group in _filterGroups) ...[
                    SizedBox(
                      height: 36,
                      child: Row(
                        children: [
                          SizedBox(
                            width: 44,
                            child: Text(
                              group.label,
                              style: const TextStyle(
                                color: CupoColors.textSecondary,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          Expanded(
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              itemCount: group.options.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(width: 8),
                              itemBuilder: (_, i) {
                                final opt = group.options[i];
                                final isSelected =
                                    _filters.valueForKey(group.key) ==
                                        opt.value;
                                return CupoFocusPill(
                                  key: ValueKey(
                                    'browse_filter_${group.key}_${opt.value}',
                                  ),
                                  label: opt.label,
                                  selected: isSelected,
                                  autoSelectOnFocus: false,
                                  fontSize: 12,
                                  borderRadius: 10,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 5,
                                  ),
                                  onSelect: () => _applyFilterValue(
                                    group.key,
                                    opt.value,
                                  ),
                                );
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (group != _filterGroups.last)
                      const SizedBox(height: 6),
                  ],
                  if (!_filters.isEmpty) ...[
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerRight,
                      child: CupoFocusPill(
                        key: const ValueKey('browse_filter_reset'),
                        label: '重置筛选',
                        selected: false,
                        autoSelectOnFocus: false,
                        fontSize: 11.5,
                        borderRadius: 9,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 4,
                        ),
                        onSelect: _resetFilters,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),

        if (_items.isEmpty && !_isLoading)
          const SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Text(
                '暂无分类影片，请先在设置中导入站源或切换分类',
                style: TextStyle(color: CupoColors.textSecondary),
              ),
            ),
          )
        else
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              leftPad,
              10,
              rightPad,
              32 + bottomInset,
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
                  final item = _items[idx];
                  return PosterCard(
                    title: item.title,
                    posterUrl: item.posterUrl,
                    remarks: item.remarks,
                    score: item.score,
                    onHighlight: () => _updatePreview(item),
                    onTap: () => widget.onOpenDetail(item),
                  );
                },
                childCount: _items.length,
              ),
            ),
          ),

        if (_isLoading)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: Center(
                child: CircularProgressIndicator(color: CupoColors.red),
              ),
            ),
          ),
      ],
    );
  }
}
