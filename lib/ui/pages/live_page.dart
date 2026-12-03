import 'package:material_ui/material_ui.dart';

import '../../core/models/live_models.dart';
import '../../core/models/site_config.dart';
import '../../core/sources/source_manager.dart';
import '../theme/cupo_theme.dart';
import 'player_page.dart';

/// Live TV Page: source selector, group bar, multi-line channel grid, and
/// direct entry into `PlayerPage.live` with in-player channel/line switching.
class LivePage extends StatefulWidget {
  const LivePage({
    super.key,
    required this.sourceManager,
    required this.onGoSettings,
  });

  final SourceManager sourceManager;
  final VoidCallback onGoSettings;

  @override
  State<LivePage> createState() => _LivePageState();
}

class _LivePageState extends State<LivePage> {
  int _selectedSourceIndex = 0;
  int _selectedGroupIndex = 0;
  int _requestSeq = 0;
  bool _isLoading = false;
  String _error = '';
  List<LiveGroup> _groups = const [];
  String _loadedUrl = '';

  @override
  void initState() {
    super.initState();
    widget.sourceManager.addListener(_onManagerChanged);
    _syncAndLoad();
  }

  @override
  void dispose() {
    widget.sourceManager.removeListener(_onManagerChanged);
    super.dispose();
  }

  void _onManagerChanged() {
    if (!mounted) return;
    _syncAndLoad();
  }

  void _syncAndLoad() {
    final sources = widget.sourceManager.liveSources;
    if (sources.isEmpty) {
      setState(() {
        _groups = const [];
        _loadedUrl = '';
      });
      return;
    }
    final safeIdx = _selectedSourceIndex.clamp(0, sources.length - 1);
    final source = sources[safeIdx];
    if (source.url != _loadedUrl) {
      _loadSource(safeIdx, source);
    }
  }

  Future<void> _loadSource(int index, LiveSourceConfig source) async {
    final seq = ++_requestSeq;
    setState(() {
      _selectedSourceIndex = index;
      _selectedGroupIndex = 0;
      _loadedUrl = source.url;
      _isLoading = true;
      _error = '';
    });

    try {
      final groups = await widget.sourceManager.loadLivePlaylist(source);
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        _groups = groups;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        _groups = const [];
        _isLoading = false;
        _error = '加载直播源「${source.name}」失败：$e';
      });
    }
  }

  void _openLivePlayer(int groupIndex, int channelIndex) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerPage.live(
          sourceManager: widget.sourceManager,
          liveGroups: _groups,
          initialLiveGroupIndex: groupIndex,
          initialLiveChannelIndex: channelIndex,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isWide = CupoBreakpoints.isWide(context);
    final sources = widget.sourceManager.liveSources;

    if (sources.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.live_tv_rounded,
                size: 48,
                color: CupoColors.textMuted,
              ),
              const SizedBox(height: 12),
              const Text(
                '暂未配置直播源',
                style: TextStyle(
                  color: CupoColors.textPrimary,
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                '支持导入 #EXTM3U 或 TVBox #genre# TXT 直播订阅，自动聚合多备用线路。',
                textAlign: TextAlign.center,
                style: TextStyle(color: CupoColors.textSecondary, fontSize: 13.5),
              ),
              const SizedBox(height: 18),
              FilledButton.icon(
                onPressed: widget.onGoSettings,
                icon: const Icon(Icons.add_rounded),
                label: const Text('前往设置添加直播源'),
              ),
            ],
          ),
        ),
      );
    }

    final safeGroupIdx = _groups.isEmpty
        ? 0
        : _selectedGroupIndex.clamp(0, _groups.length - 1);
    final currentGroup = _groups.isNotEmpty ? _groups[safeGroupIdx] : null;

    return Padding(
      padding: EdgeInsets.fromLTRB(isWide ? 32 : 16, 18, isWide ? 32 : 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Live source selector
          Row(
            children: [
              const Text(
                '直播频道',
                style: TextStyle(
                  color: CupoColors.textPrimary,
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (var i = 0; i < sources.length; i++) ...[
                        if (i > 0) const SizedBox(width: 8),
                        ChoiceChip(
                          label: Text(sources[i].name),
                          selected: i == _selectedSourceIndex,
                          selectedColor: CupoColors.red,
                          backgroundColor: CupoColors.surface,
                          side: BorderSide(
                            color: i == _selectedSourceIndex
                                ? CupoColors.red
                                : CupoColors.hairline,
                          ),
                          labelStyle: TextStyle(
                            color: i == _selectedSourceIndex
                                ? Colors.white
                                : CupoColors.textPrimary,
                            fontSize: 12.5,
                          ),
                          onSelected: (_) => _loadSource(i, sources[i]),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              IconButton(
                onPressed: () {
                  final safeIdx =
                      _selectedSourceIndex.clamp(0, sources.length - 1);
                  _loadSource(safeIdx, sources[safeIdx]);
                },
                icon: const Icon(Icons.refresh_rounded, size: 20),
                tooltip: '刷新直播列表',
              ),
            ],
          ),

          if (_groups.isNotEmpty) ...[
            const SizedBox(height: 12),
            SizedBox(
              height: 40,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _groups.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (_, idx) {
                  final g = _groups[idx];
                  final selected = idx == safeGroupIdx;
                  return InkWell(
                    onTap: () => setState(() => _selectedGroupIndex = idx),
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: selected
                            ? CupoColors.surfaceElevated
                            : CupoColors.surface,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: selected
                              ? CupoColors.hairlineStrong
                              : CupoColors.hairline,
                        ),
                      ),
                      child: Text(
                        '${g.name} (${g.channels.length})',
                        style: TextStyle(
                          color: selected
                              ? Colors.white
                              : CupoColors.textSecondary,
                          fontSize: 12.5,
                          fontWeight:
                              selected ? FontWeight.w700 : FontWeight.w500,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],

          const SizedBox(height: 16),

          Expanded(
            child: _isLoading
                ? const Center(
                    child: CircularProgressIndicator(color: CupoColors.red),
                  )
                : _error.isNotEmpty
                    ? Center(
                        child: Text(
                          _error,
                          style: const TextStyle(color: CupoColors.textSecondary),
                        ),
                      )
                    : currentGroup == null
                        ? const Center(
                            child: Text(
                              '当前直播源未解析到有效频道',
                              style: TextStyle(color: CupoColors.textSecondary),
                            ),
                          )
                        : GridView.builder(
                            padding: const EdgeInsets.only(bottom: 32),
                            gridDelegate:
                                SliverGridDelegateWithMaxCrossAxisExtent(
                              maxCrossAxisExtent: isWide ? 240 : 185,
                              mainAxisSpacing: 12,
                              crossAxisSpacing: 12,
                              childAspectRatio: 2.35,
                            ),
                            itemCount: currentGroup.channels.length,
                            itemBuilder: (_, idx) {
                              final ch = currentGroup.channels[idx];
                              return InkWell(
                                borderRadius: BorderRadius.circular(14),
                                onTap: () => _openLivePlayer(safeGroupIdx, idx),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 12,
                                  ),
                                  decoration: BoxDecoration(
                                    color: CupoColors.surface,
                                    borderRadius: BorderRadius.circular(14),
                                    border:
                                        Border.all(color: CupoColors.hairline),
                                  ),
                                  child: Row(
                                    children: [
                                      Container(
                                        width: 36,
                                        height: 36,
                                        decoration: BoxDecoration(
                                          color: CupoColors.red
                                              .withValues(alpha: 0.16),
                                          borderRadius:
                                              BorderRadius.circular(10),
                                        ),
                                        child: const Icon(
                                          Icons.live_tv_rounded,
                                          color: CupoColors.red,
                                          size: 19,
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              ch.name,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                color: CupoColors.textPrimary,
                                                fontSize: 13.5,
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                            const SizedBox(height: 3),
                                            Text(
                                              ch.urls.length > 1
                                                  ? '${ch.urls.length} 条备用线路'
                                                  : '高清直播流',
                                              style: const TextStyle(
                                                color: CupoColors.textSecondary,
                                                fontSize: 11.5,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
          ),
        ],
      ),
    );
  }
}
