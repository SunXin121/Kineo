import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/models/playback_models.dart';
import '../../core/models/vod_item.dart';
import '../../core/sources/pinyin_suggest_service.dart';
import '../../core/sources/source_manager.dart';
import '../theme/cupo_theme.dart';
import '../widgets/poster_card.dart';
import '../widgets/tv_focusable.dart';

/// Single-shell multi-source live aggregate search page.
/// Streams results concurrently from `SourceManager.searchStream`, pins
/// cloud-drive / pan sites first in the site filter strip and result grid,
/// and preserves full search results when returning from `DetailPage`.
class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.sourceManager,
    required this.onOpenDetail,
    this.externalQuery,
    this.externalQueryNonce = 0,
  });

  final SourceManager sourceManager;
  final ValueChanged<VodItem> onOpenDetail;
  final String? externalQuery;
  final int externalQueryNonce;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _firstResultFocusNode =
      FocusNode(debugLabel: 'SearchFirstResult');

  StreamSubscription<SearchChunk>? _searchSub;
  Timer? _suggestDebounce;
  final List<SearchChunk> _chunks = [];
  List<String> _suggestions = const [];
  bool _isSearching = false;
  bool _isSuggesting = false;
  bool _pendingFocusFirstResult = false;
  int _suggestSeq = 0;
  String _lastSuggestQuery = '';
  String _activeKeyword = '';
  String _selectedSiteFilter = ''; // '' = all sites

  @override
  void initState() {
    super.initState();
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

  void _startSearch(
    String rawKeyword, {
    bool focusFirstResultOnArrive = false,
  }) {
    final kw = rawKeyword.trim();
    if (kw.isEmpty) return;

    _searchSub?.cancel();
    widget.sourceManager.storage.addSearchHistory(kw);

    final isInitials = PinyinSuggestService.isPinyinInitialQuery(kw);
    setState(() {
      _activeKeyword = kw;
      _isSearching = true;
      _selectedSiteFilter = '';
      _chunks.clear();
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

    _searchSub = widget.sourceManager.searchStream(kw).listen(
      (chunk) {
        if (!mounted) return;
        if (chunk.completed) {
          setState(() => _isSearching = false);
          return;
        }
        if (chunk.items.isNotEmpty) {
          final shouldFocusFirst = _pendingFocusFirstResult;
          if (shouldFocusFirst) {
            _pendingFocusFirstResult = false;
          }
          setState(() {
            _chunks.add(chunk);
            final sorted = SourceManager.sortSearchChunks(
              _chunks,
              panFirst: widget.sourceManager.hasCloudDriveBound,
            );
            _chunks
              ..clear()
              ..addAll(sorted);
          });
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
        if (mounted) setState(() => _isSearching = false);
      },
      onError: (_) {
        if (mounted) setState(() => _isSearching = false);
      },
    );
  }

  List<VodItem> get _filteredItems {
    final out = <VodItem>[];
    for (final chunk in _chunks) {
      if (_selectedSiteFilter.isNotEmpty &&
          chunk.siteKey != _selectedSiteFilter) {
        continue;
      }
      out.addAll(chunk.items);
    }
    return out;
  }

  int get _totalResultCount =>
      _chunks.fold<int>(0, (sum, c) => sum + c.items.length);

  @override
  Widget build(BuildContext context) {
    final isWide = CupoBreakpoints.isWide(context);
    final history = widget.sourceManager.storage.isInitialized
        ? widget.sourceManager.storage.getSearchHistory()
        : const <String>[];
    final results = _filteredItems;
    final columns = isWide
        ? (MediaQuery.sizeOf(context).width >= 1240 ? 6 : 5)
        : 3;

    final viewPadding = MediaQuery.paddingOf(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        isWide ? 32 : 16,
        18 + viewPadding.top,
        (isWide ? 32 : 16) + viewPadding.right,
        viewPadding.bottom,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Search Bar
          Row(
            children: [
              Expanded(
                child: CupoTvTextField(
                  controller: _controller,
                  textInputAction: TextInputAction.search,
                  onSubmitted: _startSearch,
                  style: const TextStyle(color: CupoColors.textPrimary),
                  decoration: InputDecoration(
                    hintText: widget.sourceManager.hasCloudDriveBound
                        ? '搜索片名、剧集、演员（已绑网盘，4K 源优先置顶）'
                        : '搜索片名、剧集、演员（免扫高清秒播源优先）',
                    prefixIcon: const Icon(
                      Icons.search_rounded,
                      color: CupoColors.textSecondary,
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
                            icon: const Icon(
                              Icons.close_rounded,
                              size: 18,
                              color: CupoColors.textSecondary,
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

          // Pinyin-initial live suggestions
          if (_isSuggesting || _suggestions.isNotEmpty) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                const Icon(
                  Icons.auto_awesome_rounded,
                  size: 14,
                  color: CupoColors.gold,
                ),
                const SizedBox(width: 6),
                Text(
                  _activeKeyword.isNotEmpty &&
                          PinyinSuggestService.isPinyinInitialQuery(
                            _activeKeyword,
                          )
                      ? '猜你想搜（点选中文片名直搜）'
                      : '拼音首字母联想',
                  style: const TextStyle(
                    color: CupoColors.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (_isSuggesting) ...[
                  const SizedBox(width: 8),
                  const SizedBox(
                    width: 11,
                    height: 11,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.6,
                      color: CupoColors.gold,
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
                    CupoFocusPill(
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
                      backgroundColor: CupoColors.surfaceElevated,
                      leading: const Icon(
                        Icons.movie_filter_rounded,
                        size: 13,
                        color: CupoColors.gold,
                      ),
                      onSelect: () => _selectSuggestion(title),
                    ),
                ],
              ),
            ],
          ],

          // Search history pills
          if (history.isNotEmpty) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                const Text(
                  '历史搜索',
                  style: TextStyle(
                    color: CupoColors.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                TextButton(
                  onPressed: () async {
                    await widget.sourceManager.storage.clearSearchHistory();
                    if (mounted) setState(() {});
                  },
                  child: const Text(
                    '清空',
                    style: TextStyle(
                      color: CupoColors.textMuted,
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
                  CupoFocusPill(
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
                      child: const Padding(
                        padding: EdgeInsets.all(2),
                        child: Icon(
                          Icons.close_rounded,
                          size: 14,
                          color: CupoColors.textMuted,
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

          // Status + Site filter chips (pan sites always pinned first)
          if (_activeKeyword.isNotEmpty) ...[
            const SizedBox(height: 14),
            Row(
              children: [
                if (_isSearching) ...[
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: CupoColors.red,
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                Text(
                  '已聚合 $_totalResultCount 条 · ${_chunks.length} 站',
                  style: const TextStyle(
                    color: CupoColors.textSecondary,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            if (_chunks.isNotEmpty) ...[
              const SizedBox(height: 10),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    CupoFocusPill(
                      key: const ValueKey('search_site_all'),
                      label: '全部 ($_totalResultCount)',
                      selected: _selectedSiteFilter.isEmpty,
                      autoSelectOnFocus: true,
                      fontSize: 12.5,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 7,
                      ),
                      onSelect: () => setState(() => _selectedSiteFilter = ''),
                    ),
                    for (final chunk in _chunks) ...[
                      const SizedBox(width: 10),
                      CupoFocusPill(
                        key: ValueKey('search_site_${chunk.siteKey}'),
                        leading: chunk.isPanSite
                            ? const Icon(
                                Icons.cloud_done_rounded,
                                size: 15,
                                color: CupoColors.gold,
                              )
                            : null,
                        label: '${chunk.siteName} (${chunk.items.length})',
                        selected: _selectedSiteFilter == chunk.siteKey,
                        autoSelectOnFocus: true,
                        fontSize: 12.5,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 7,
                        ),
                        onSelect: () => setState(
                          () => _selectedSiteFilter = chunk.siteKey,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],

          const SizedBox(height: 14),
          // Results grid
          Expanded(
            child: _activeKeyword.isEmpty
                ? const Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.manage_search_rounded,
                          size: 46,
                          color: CupoColors.textMuted,
                        ),
                        SizedBox(height: 10),
                        Text(
                          '输入关键词，全站实时并发搜索 4K 影片',
                          style: TextStyle(color: CupoColors.textSecondary),
                        ),
                      ],
                    ),
                  )
                : results.isEmpty && !_isSearching
                    ? const Center(
                        child: Text(
                          '未找到匹配影片，请尝试更简短的关键词或检查已启用的站源',
                          style: TextStyle(color: CupoColors.textSecondary),
                        ),
                      )
                    : GridView.builder(
                        padding: const EdgeInsets.only(bottom: 32),
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: columns,
                          mainAxisSpacing: 18,
                          crossAxisSpacing: isWide ? 16 : 12,
                          childAspectRatio: 0.56,
                        ),
                        itemCount: results.length,
                        itemBuilder: (_, idx) {
                          final item = results[idx];
                          return PosterCard(
                            focusNode: idx == 0 ? _firstResultFocusNode : null,
                            title: item.title,
                            posterUrl: item.posterUrl,
                            remarks: item.remarks,
                            score: item.score,
                            siteBadge: item.siteName,
                            onTap: () => widget.onOpenDetail(item),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }
}
