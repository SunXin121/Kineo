import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/models/playback_models.dart';
import '../../core/models/vod_item.dart';
import '../../core/sources/source_manager.dart';
import '../theme/cupo_theme.dart';
import '../widgets/poster_card.dart';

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
  final FocusNode _inputFocus = FocusNode();

  StreamSubscription<SearchChunk>? _searchSub;
  final List<SearchChunk> _chunks = [];
  bool _isSearching = false;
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
    _searchSub?.cancel();
    _controller.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  void _startSearch(String rawKeyword) {
    final kw = rawKeyword.trim();
    if (kw.isEmpty) return;

    _searchSub?.cancel();
    widget.sourceManager.storage.addSearchHistory(kw);

    setState(() {
      _activeKeyword = kw;
      _isSearching = true;
      _selectedSiteFilter = '';
      _chunks.clear();
    });

    _searchSub = widget.sourceManager.searchStream(kw).listen(
      (chunk) {
        if (!mounted) return;
        if (chunk.completed) {
          setState(() => _isSearching = false);
          return;
        }
        if (chunk.items.isNotEmpty) {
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

    return Padding(
      padding: EdgeInsets.fromLTRB(isWide ? 32 : 16, 18, isWide ? 32 : 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Search Bar
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _controller,
                  focusNode: _inputFocus,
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
                              _controller.clear();
                              setState(() {});
                            },
                            icon: const Icon(
                              Icons.close_rounded,
                              size: 18,
                              color: CupoColors.textSecondary,
                            ),
                          )
                        : null,
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: 10),
              FilledButton(
                onPressed: () => _startSearch(_controller.text),
                child: const Text('搜索'),
              ),
            ],
          ),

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
                  InputChip(
                    label: Text(kw),
                    backgroundColor: CupoColors.surface,
                    side: const BorderSide(color: CupoColors.hairline),
                    labelStyle: const TextStyle(
                      color: CupoColors.textPrimary,
                      fontSize: 12.5,
                    ),
                    deleteIcon: const Icon(
                      Icons.close_rounded,
                      size: 14,
                      color: CupoColors.textMuted,
                    ),
                    onPressed: () {
                      _controller.text = kw;
                      _startSearch(kw);
                    },
                    onDeleted: () async {
                      await widget.sourceManager.storage
                          .removeSearchHistory(kw);
                      if (mounted) setState(() {});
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
                child: Row(
                  children: [
                    ChoiceChip(
                      label: Text('全部 ($_totalResultCount)'),
                      selected: _selectedSiteFilter.isEmpty,
                      selectedColor: CupoColors.red,
                      backgroundColor: CupoColors.surface,
                      side: BorderSide(
                        color: _selectedSiteFilter.isEmpty
                            ? CupoColors.red
                            : CupoColors.hairline,
                      ),
                      labelStyle: TextStyle(
                        color: _selectedSiteFilter.isEmpty
                            ? Colors.white
                            : CupoColors.textPrimary,
                        fontSize: 12.5,
                      ),
                      onSelected: (_) =>
                          setState(() => _selectedSiteFilter = ''),
                    ),
                    for (final chunk in _chunks) ...[
                      const SizedBox(width: 8),
                      ChoiceChip(
                        avatar: chunk.isPanSite
                            ? const Icon(
                                Icons.cloud_done_rounded,
                                size: 15,
                                color: CupoColors.gold,
                              )
                            : null,
                        label: Text('${chunk.siteName} (${chunk.items.length})'),
                        selected: _selectedSiteFilter == chunk.siteKey,
                        selectedColor: CupoColors.red,
                        backgroundColor: CupoColors.surface,
                        side: BorderSide(
                          color: _selectedSiteFilter == chunk.siteKey
                              ? CupoColors.red
                              : CupoColors.hairline,
                        ),
                        labelStyle: TextStyle(
                          color: _selectedSiteFilter == chunk.siteKey
                              ? Colors.white
                              : CupoColors.textPrimary,
                          fontSize: 12.5,
                        ),
                        onSelected: (_) => setState(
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
