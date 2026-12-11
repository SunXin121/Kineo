import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/live_models.dart';
import '../../core/models/site_config.dart';
import '../../core/sources/epg_service.dart';
import '../../core/sources/source_manager.dart';
import '../theme/kineo_theme.dart';
import '../widgets/tv_focusable.dart';
import 'player_page.dart';

/// Live TV Page: source selector, group bar, XMLTV/.gz EPG program preview,
/// batch line speed probing with latency sorting, multi-line channel grid,
/// and direct entry into `PlayerPage.live`.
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
  static const String _favoritesGroupName = '收藏';

  int _selectedSourceIndex = 0;
  int _selectedGroupIndex = 0; // 0 = 收藏, 1..N = _groups[idx - 1]
  int _requestSeq = 0;
  int _epgSeq = 0;
  int _probeSeq = 0;
  bool _isLoading = false;
  bool _isLoadingEpg = false;
  bool _isProbing = false;
  int _probedCount = 0;
  int _probeTotal = 0;
  bool _sortByLatency = false;
  String _error = '';
  List<LiveGroup> _groups = const [];
  String _loadedUrl = '';
  String _playlistTvgUrl = '';
  String _effectiveEpgUrl = '';
  EpgProgramMap _epgMap = const {};
  final Map<String, LiveLineProbeResult> _probeResults = {};
  final Set<String> _probedGroupNames = {};
  int _probeVersion = 0;
  int _lastProbeUiRefreshMs = 0;
  LiveGroup? _cachedChannelsGroup;
  bool _cachedSortByLatency = false;
  int _cachedProbeVersion = -1;
  List<LiveChannel> _cachedOrderedChannels = const [];
  List<LiveGroup>? _cachedFavSourceGroups;
  List<String> _cachedFavIdsSnapshot = const [];
  LiveGroup _cachedFavGroup = const LiveGroup(name: _favoritesGroupName);

  @override
  void initState() {
    super.initState();
    widget.sourceManager.addListener(_onManagerChanged);
    _syncAndLoad();
  }

  @override
  void dispose() {
    _probeSeq++;
    widget.sourceManager.removeListener(_onManagerChanged);
    super.dispose();
  }

  void _onManagerChanged() {
    if (!mounted) return;
    _syncAndLoad();
  }

  List<String> _currentFavoriteIds() {
    final storage = widget.sourceManager.storage;
    if (!storage.isInitialized) return const [];
    return storage.getFavoriteLiveChannelIds();
  }

  bool _stringListsEqual(List<String> a, List<String> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  LiveGroup _buildFavoritesGroup(List<String> favIds) {
    if (favIds.isEmpty || _groups.isEmpty) {
      _cachedFavSourceGroups = _groups;
      _cachedFavIdsSnapshot = favIds;
      return _cachedFavGroup = const LiveGroup(name: _favoritesGroupName);
    }
    if (identical(_cachedFavSourceGroups, _groups) &&
        _stringListsEqual(_cachedFavIdsSnapshot, favIds)) {
      return _cachedFavGroup;
    }

    final favSet = favIds.toSet();
    final matchedById = <String, LiveChannel>{};
    for (final group in _groups) {
      for (final ch in group.channels) {
        final id = ch.favoriteId;
        if (favSet.contains(id) && !matchedById.containsKey(id)) {
          matchedById[id] = ch;
          if (matchedById.length == favSet.length) break;
        }
      }
      if (matchedById.length == favSet.length) break;
    }

    final ordered = <LiveChannel>[];
    for (final id in favIds) {
      final ch = matchedById[id];
      if (ch != null) ordered.add(ch);
    }
    _cachedFavSourceGroups = _groups;
    _cachedFavIdsSnapshot = favIds;
    return _cachedFavGroup = LiveGroup(
      name: _favoritesGroupName,
      channels: List<LiveChannel>.unmodifiable(ordered),
    );
  }

  Future<void> _toggleFavoriteChannel(LiveChannel ch) async {
    final id = ch.favoriteId;
    if (id.isEmpty) return;
    await widget.sourceManager.toggleFavoriteLiveChannel(id);
    if (mounted) {
      _cachedFavSourceGroups = null;
      _cachedChannelsGroup = null;
      setState(() {});
    }
  }

  void _syncAndLoad() {
    final sources = widget.sourceManager.liveSources;
    if (sources.isEmpty) {
      setState(() {
        _groups = const [];
        _loadedUrl = '';
        _playlistTvgUrl = '';
        _effectiveEpgUrl = '';
        _epgMap = const {};
        _probeResults.clear();
        _probedGroupNames.clear();
        _probeVersion++;
        _cachedChannelsGroup = null;
        _cachedFavSourceGroups = null;
      });
      return;
    }
    final safeIdx = _selectedSourceIndex.clamp(0, sources.length - 1);
    final source = sources[safeIdx];
    if (source.url != _loadedUrl) {
      _loadSource(safeIdx, source);
    } else {
      // Refresh EPG if global default EPG URL changed in Settings.
      final nextEpg = widget.sourceManager.resolveEffectiveEpgUrl(
        source: source,
        playlistTvgUrl: _playlistTvgUrl,
      );
      if (nextEpg != _effectiveEpgUrl) {
        unawaited(_loadEpgFeed(nextEpg));
      } else {
        setState(() {});
      }
    }
  }

  Future<void> _loadSource(int index, LiveSourceConfig source) async {
    final seq = ++_requestSeq;
    _probeSeq++;
    setState(() {
      _selectedSourceIndex = index;
      _selectedGroupIndex = 1;
      _loadedUrl = source.url;
      _playlistTvgUrl = '';
      _isLoading = true;
      _isProbing = false;
      _probedCount = 0;
      _probeTotal = 0;
      _probeResults.clear();
      _probedGroupNames.clear();
      _probeVersion++;
      _cachedChannelsGroup = null;
      _cachedFavSourceGroups = null;
      _sortByLatency = false;
      _error = '';
    });

    try {
      final playlist = await widget.sourceManager.loadLivePlaylistWithMeta(source);
      if (!mounted || seq != _requestSeq) return;
      final epgUrl = widget.sourceManager.resolveEffectiveEpgUrl(
        source: source,
        playlistTvgUrl: playlist.tvgUrl,
      );
      _groups = playlist.groups;
      _cachedFavSourceGroups = null;
      final favGroup = _buildFavoritesGroup(_currentFavoriteIds());
      setState(() {
        _groups = playlist.groups;
        _selectedGroupIndex =
            favGroup.channels.isNotEmpty ? 0 : (playlist.groups.isNotEmpty ? 1 : 0);
        _playlistTvgUrl = playlist.tvgUrl;
        _effectiveEpgUrl = epgUrl;
        _isLoading = false;
      });
      if (epgUrl.isNotEmpty) {
        unawaited(_loadEpgFeed(epgUrl));
      } else {
        setState(() => _epgMap = const {});
      }
    } catch (e) {
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        _groups = const [];
        _isLoading = false;
        _error = '加载直播源「${source.name}」失败：$e';
      });
    }
  }

  Future<void> _loadEpgFeed(String epgUrl, {bool forceRefresh = false}) async {
    final trimmed = epgUrl.trim();
    final seq = ++_epgSeq;
    if (trimmed.isEmpty) {
      setState(() {
        _effectiveEpgUrl = '';
        _epgMap = const {};
        _isLoadingEpg = false;
      });
      return;
    }
    setState(() {
      _effectiveEpgUrl = trimmed;
      _isLoadingEpg = true;
    });
    try {
      final map = await widget.sourceManager.epgService.loadFeed(
        trimmed,
        forceRefresh: forceRefresh,
      );
      if (!mounted || seq != _epgSeq) return;
      setState(() {
        _epgMap = map;
        _isLoadingEpg = false;
      });
    } catch (_) {
      if (!mounted || seq != _epgSeq) return;
      setState(() => _isLoadingEpg = false);
    }
  }

  String _channelProbeKey(String groupName, LiveChannel ch) =>
      '$groupName::${ch.name}';

  Future<void> _toggleBatchProbe(LiveGroup group) async {
    if (_isProbing) {
      _probeSeq++;
      setState(() => _isProbing = false);
      return;
    }
    if (group.channels.isEmpty) return;

    final seq = ++_probeSeq;
    _lastProbeUiRefreshMs = 0;
    setState(() {
      _isProbing = true;
      _probedCount = 0;
      _probeTotal = group.channels.length;
    });

    await widget.sourceManager.liveEngine.probeGroupChannels(
      group.channels,
      concurrency: 6,
      maxLinesPerChannel: 2,
      timeout: const Duration(seconds: 5),
      isCancelled: () => !mounted || seq != _probeSeq,
      onChannelProbed: (idx, result) {
        if (!mounted || seq != _probeSeq) return;
        final ch = group.channels[idx];
        final key = _channelProbeKey(group.name, ch);
        _probeResults[key] = result;
        _probedGroupNames.add(group.name);
        _probedCount++;
        _probeVersion++;
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        if (_probedCount == 1 ||
            _probedCount >= _probeTotal ||
            nowMs - _lastProbeUiRefreshMs >= 120) {
          _lastProbeUiRefreshMs = nowMs;
          setState(() {});
        }
      },
    );

    if (mounted && seq == _probeSeq) {
      _probeVersion++;
      setState(() => _isProbing = false);
    }
  }

  Future<void> _showEpgConfigDialog() async {
    final ctrl = TextEditingController(text: _effectiveEpgUrl);
    final action = await showDialog<({String action, String url})>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('XMLTV / .xml.gz 节目单 (EPG)'),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_epgMap.isNotEmpty) ...[
                Text(
                  '已加载 ${_epgMap.length} 个频道节目单',
                  style: TextStyle(
                    color: ctx.kineo.textSecondary,
                    fontSize: 12.5,
                  ),
                ),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: ctrl,
                decoration: const InputDecoration(
                  labelText: '默认 EPG 地址',
                  hintText: 'https://epg.example.com/e.xml.gz',
                ),
              ),
            ],
          ),
        ),
        actions: [
          if (_effectiveEpgUrl.isNotEmpty)
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(
                (action: 'refresh', url: ctrl.text.trim()),
              ),
              child: const Text('强制刷新'),
            ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(
              (action: 'save', url: ctrl.text.trim()),
            ),
            child: const Text('保存并加载'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (!mounted || action == null) return;
    if (action.action == 'save') {
      await widget.sourceManager.setDefaultEpgUrl(action.url);
      await _loadEpgFeed(action.url, forceRefresh: true);
    } else if (action.action == 'refresh') {
      await _loadEpgFeed(
        action.url.isNotEmpty ? action.url : _effectiveEpgUrl,
        forceRefresh: true,
      );
    }
  }

  List<LiveChannel> _orderedChannelsFor(LiveGroup group) {
    if (!_sortByLatency) return group.channels;
    if (identical(_cachedChannelsGroup, group) &&
        _cachedSortByLatency == _sortByLatency &&
        _cachedProbeVersion == _probeVersion) {
      return _cachedOrderedChannels;
    }
    final indexed = List<({int idx, LiveChannel ch})>.generate(
      group.channels.length,
      (i) => (idx: i, ch: group.channels[i]),
    );
    indexed.sort((a, b) {
      final pa = _probeResults[_channelProbeKey(group.name, a.ch)];
      final pb = _probeResults[_channelProbeKey(group.name, b.ch)];
      int rank(LiveLineProbeResult? r) {
        if (r == null) return 2;
        return r.ok ? 0 : 1;
      }

      final ra = rank(pa);
      final rb = rank(pb);
      if (ra != rb) return ra.compareTo(rb);
      if (pa != null && pb != null && pa.ok && pb.ok) {
        final cmp = pa.latencyMs.compareTo(pb.latencyMs);
        if (cmp != 0) return cmp;
      }
      return a.idx.compareTo(b.idx);
    });
    final sorted = indexed.map((e) => e.ch).toList(growable: false);
    _cachedChannelsGroup = group;
    _cachedSortByLatency = _sortByLatency;
    _cachedProbeVersion = _probeVersion;
    _cachedOrderedChannels = sorted;
    return sorted;
  }

  void _openLivePlayer(
    int displayGroupIndex,
    LiveGroup favGroup,
    LiveChannel selectedChannel,
  ) {
    final hasFavGroup = favGroup.channels.isNotEmpty;
    final groupsForPlayer = <LiveGroup>[
      if (hasFavGroup) favGroup,
      ..._groups,
    ];
    if (groupsForPlayer.isEmpty) return;

    final int targetPlayerGroupIdx;
    final LiveGroup group;
    if (displayGroupIndex == 0 && hasFavGroup) {
      targetPlayerGroupIdx = 0;
      group = favGroup;
    } else {
      final realIdx =
          (displayGroupIndex - 1).clamp(0, _groups.length - 1);
      group = _groups[realIdx];
      targetPlayerGroupIdx = hasFavGroup ? realIdx + 1 : realIdx;
    }

    final ordered = _orderedChannelsFor(group);
    final chIdx = ordered.indexWhere((c) => c.name == selectedChannel.name);
    groupsForPlayer[targetPlayerGroupIdx] = group.copyWith(channels: ordered);

    // If batch probe found a faster backup line for this channel, start on it!
    final probe = _probeResults[_channelProbeKey(group.name, selectedChannel)];
    var initialLine = 0;
    if (probe != null && probe.ok && probe.url.isNotEmpty) {
      final matchedIdx = selectedChannel.urls.indexOf(probe.url);
      if (matchedIdx >= 0) initialLine = matchedIdx;
    }

    Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerPage.live(
          sourceManager: widget.sourceManager,
          liveGroups: groupsForPlayer,
          initialLiveGroupIndex: targetPlayerGroupIdx,
          initialLiveChannelIndex: chIdx >= 0 ? chIdx : 0,
          initialLiveLineIndex: initialLine,
          liveEpgUrl: _effectiveEpgUrl,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final isWide = KineoBreakpoints.isWide(context);
    final sources = widget.sourceManager.liveSources;

    if (sources.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.live_tv_rounded,
                size: 48,
                color: p.textMuted,
              ),
              const SizedBox(height: 12),
              Text(
                '暂未配置直播源',
                style: TextStyle(
                  color: p.textPrimary,
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 16),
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

    final favIds = _currentFavoriteIds();
    final favIdSet = favIds.isEmpty ? const <String>{} : favIds.toSet();
    final favGroup = _buildFavoritesGroup(favIds);
    final totalTabs = _groups.isEmpty ? 0 : _groups.length + 1;
    final safeTabIdx =
        totalTabs == 0 ? 0 : _selectedGroupIndex.clamp(0, totalTabs - 1);
    final isFavoritesTab = totalTabs > 0 && safeTabIdx == 0;
    final currentGroup = totalTabs == 0
        ? null
        : (isFavoritesTab ? favGroup : _groups[safeTabIdx - 1]);
    final channels =
        currentGroup != null ? _orderedChannelsFor(currentGroup) : const <LiveChannel>[];
    final hasGroupProbes =
        currentGroup != null && _probedGroupNames.contains(currentGroup.name);
    final logoCacheSize =
        (36 * MediaQuery.devicePixelRatioOf(context)).round().clamp(48, 128);
    final now = DateTime.now();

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
          // Live source selector + EPG & batch probe controls (responsive for mobile)
          LayoutBuilder(
            builder: (_, headerConstraints) {
              final useSingleRow = headerConstraints.maxWidth >= 820;
              final compactBtnStyle = OutlinedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                minimumSize: const Size(0, 32),
              );

              final sourceStrip = SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    for (var i = 0; i < sources.length; i++) ...[
                      if (i > 0) const SizedBox(width: 8),
                      KineoFocusPill(
                        key: ValueKey('live_src_$i'),
                        label: sources[i].name,
                        selected: i == _selectedSourceIndex,
                        autoSelectOnFocus: false,
                        fontSize: 12.5,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 7,
                        ),
                        onSelect: () => _loadSource(i, sources[i]),
                      ),
                    ],
                  ],
                ),
              );

              final probeBtn = currentGroup == null
                  ? null
                  : OutlinedButton.icon(
                      key: const ValueKey('live_batch_probe_btn'),
                      style: useSingleRow ? null : compactBtnStyle,
                      onPressed: currentGroup.channels.isEmpty
                          ? null
                          : () => _toggleBatchProbe(currentGroup),
                      icon: _isProbing
                          ? SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: p.red,
                              ),
                            )
                          : const Icon(Icons.speed_rounded, size: 16),
                      label: Text(
                        _isProbing
                            ? '测速 $_probedCount/$_probeTotal'
                            : '批量测速',
                        style: const TextStyle(fontSize: 12),
                      ),
                    );

              final sortPill = (currentGroup != null && hasGroupProbes)
                  ? KineoFocusPill(
                      key: const ValueKey('live_sort_latency_pill'),
                      label: _sortByLatency ? '延迟排序中' : '按延迟排序',
                      selected: _sortByLatency,
                      fontSize: 12,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      onSelect: () =>
                          setState(() => _sortByLatency = !_sortByLatency),
                    )
                  : null;

              final epgBtn = OutlinedButton.icon(
                key: const ValueKey('live_epg_btn'),
                style: useSingleRow ? null : compactBtnStyle,
                onPressed: _showEpgConfigDialog,
                icon: _isLoadingEpg
                    ? SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: p.red,
                        ),
                      )
                    : Icon(
                        Icons.event_note_rounded,
                        size: 16,
                        color: _epgMap.isNotEmpty ? p.gold : null,
                      ),
                label: Text(
                  _epgMap.isNotEmpty ? 'EPG 已连' : 'EPG',
                  style: const TextStyle(fontSize: 12),
                ),
              );

              final refreshBtn = IconButton(
                onPressed: () {
                  final safeIdx =
                      _selectedSourceIndex.clamp(0, sources.length - 1);
                  _loadSource(safeIdx, sources[safeIdx]);
                },
                icon: const Icon(Icons.refresh_rounded, size: 20),
                tooltip: '刷新直播列表',
              );

              if (useSingleRow) {
                return Row(
                  children: [
                    Text(
                      '直播频道',
                      style: TextStyle(
                        color: p.textPrimary,
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(child: sourceStrip),
                    if (probeBtn != null) ...[
                      const SizedBox(width: 8),
                      probeBtn,
                    ],
                    if (sortPill != null) ...[
                      const SizedBox(width: 6),
                      sortPill,
                    ],
                    const SizedBox(width: 6),
                    epgBtn,
                    refreshBtn,
                  ],
                );
              }

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '直播频道',
                          style: TextStyle(
                            color: p.textPrimary,
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      refreshBtn,
                    ],
                  ),
                  const SizedBox(height: 6),
                  SizedBox(
                    width: double.infinity,
                    child: sourceStrip,
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      ?probeBtn,
                      ?sortPill,
                      epgBtn,
                    ],
                  ),
                ],
              );
            },
          ),

          if (_groups.isNotEmpty) ...[
            const SizedBox(height: 12),
            SizedBox(
              height: 46,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                addAutomaticKeepAlives: false,
                padding: const EdgeInsets.symmetric(vertical: 4),
                itemCount: totalTabs,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (_, tabIdx) {
                  final selected = tabIdx == safeTabIdx;
                  if (tabIdx == 0) {
                    return KineoFocusPill(
                      key: const ValueKey('live_group_favorites'),
                      label: '$_favoritesGroupName (${favGroup.channels.length})',
                      selected: selected,
                      autoSelectOnFocus: true,
                      fontSize: 12.5,
                      borderRadius: 10,
                      selectedColor: p.secondarySelectedBg,
                      leading: Icon(
                        favGroup.channels.isNotEmpty
                            ? Icons.star_rounded
                            : Icons.star_outline_rounded,
                        size: 14,
                        color: favGroup.channels.isNotEmpty
                            ? p.gold
                            : (selected
                                ? p.secondarySelectedFg
                                : p.textSecondary),
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      onSelect: () => setState(() => _selectedGroupIndex = 0),
                    );
                  }
                  final realIdx = tabIdx - 1;
                  final g = _groups[realIdx];
                  return KineoFocusPill(
                    key: ValueKey('live_group_${g.name}_$realIdx'),
                    label: '${g.name} (${g.channels.length})',
                    selected: selected,
                    autoSelectOnFocus: true,
                    fontSize: 12.5,
                    borderRadius: 10,
                    selectedColor: p.secondarySelectedBg,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    onSelect: () =>
                        setState(() => _selectedGroupIndex = tabIdx),
                  );
                },
              ),
            ),
          ],

          const SizedBox(height: 16),

          Expanded(
            child: _isLoading
                ? Center(
                    child: CircularProgressIndicator(color: p.red),
                  )
                : _error.isNotEmpty
                    ? Center(
                        child: Text(
                          _error,
                          style: TextStyle(color: p.textSecondary),
                        ),
                      )
                    : currentGroup == null
                        ? Center(
                            child: Text(
                              '当前直播源未解析到有效频道',
                              style: TextStyle(color: p.textSecondary),
                            ),
                          )
                        : channels.isEmpty && isFavoritesTab
                            ? Center(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.star_outline_rounded,
                                      size: 44,
                                      color: p.textMuted,
                                    ),
                                    const SizedBox(height: 10),
                                    Text(
                                      '暂无收藏频道',
                                      style: TextStyle(
                                        color: p.textPrimary,
                                        fontSize: 15,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    Text(
                                      '点击任意频道卡片右上角星标即可收藏并置顶',
                                      style: TextStyle(
                                        color: p.textSecondary,
                                        fontSize: 12.5,
                                      ),
                                    ),
                                  ],
                                ),
                              )
                        : GridView.builder(
                            padding: const EdgeInsets.only(bottom: 32),
                            addAutomaticKeepAlives: false,
                            gridDelegate:
                                SliverGridDelegateWithMaxCrossAxisExtent(
                              maxCrossAxisExtent: isWide ? 278 : 208,
                              mainAxisSpacing: 12,
                              crossAxisSpacing: 12,
                              childAspectRatio: isWide ? 2.15 : 2.02,
                            ),
                            itemCount: channels.length,
                            itemBuilder: (_, idx) {
                              final ch = channels[idx];
                              final channelNo = idx + 1;
                              final isFav = favIdSet.contains(ch.favoriteId);
                              final probe = _probeResults[
                                  _channelProbeKey(currentGroup.name, ch)];
                              final epg = _epgMap.isNotEmpty
                                  ? EpgService.queryChannelFromMap(
                                      _epgMap,
                                      channelName: ch.name,
                                      tvgId: ch.epgId,
                                      epgUrl: _effectiveEpgUrl,
                                      now: now,
                                    )
                                  : null;
                              final curProg = epg?.currentProgram;
                              return KineoFocusableBox(
                                onTap: () =>
                                    _openLivePlayer(safeTabIdx, favGroup, ch),
                                builder: (_, focused, hovered) => AnimatedScale(
                                  scale: focused ? 1.03 : 1.0,
                                  duration: const Duration(milliseconds: 140),
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 150),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 11,
                                      vertical: 8,
                                    ),
                                    decoration: BoxDecoration(
                                      color: focused || hovered
                                          ? p.surfaceElevated
                                          : p.surface,
                                      borderRadius: BorderRadius.circular(14),
                                      border: Border.all(
                                        color: focused
                                            ? p.focusBorder
                                            : (hovered
                                                ? p.hairlineStrong
                                                : p.hairline),
                                        width: focused ? 2.0 : 1.0,
                                      ),
                                      boxShadow: focused
                                          ? [
                                              BoxShadow(
                                                color: p.focusGlow,
                                                blurRadius: 12,
                                              ),
                                            ]
                                          : const [],
                                    ),
                                    child: Row(
                                      children: [
                                        Column(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          children: [
                                            _buildChannelAvatar(
                                              p,
                                              ch,
                                              logoCacheSize,
                                            ),
                                            const SizedBox(height: 3),
                                            _buildChannelNumberBadge(
                                              p,
                                              channelNo,
                                            ),
                                          ],
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Column(
                                            mainAxisAlignment:
                                                MainAxisAlignment.center,
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Row(
                                                children: [
                                                  Expanded(
                                                    child: Text(
                                                      ch.name,
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: TextStyle(
                                                        color: focused
                                                            ? p.textEmphasis
                                                            : p.textPrimary,
                                                        fontSize: 13.5,
                                                        fontWeight:
                                                            FontWeight.w700,
                                                      ),
                                                    ),
                                                  ),
                                                  if (probe != null) ...[
                                                    const SizedBox(width: 4),
                                                    _buildProbeBadge(p, probe),
                                                  ],
                                                  const SizedBox(width: 2),
                                                  _buildFavoriteStarButton(
                                                    p,
                                                    ch,
                                                    isFav: isFav,
                                                  ),
                                                ],
                                              ),
                                              if (curProg != null ||
                                                  ch.urls.length > 1 ||
                                                  ch.supportsCatchup) ...[
                                                const SizedBox(height: 3),
                                                Row(
                                                  children: [
                                                    if (ch.supportsCatchup) ...[
                                                      _buildCatchupBadge(p),
                                                      const SizedBox(width: 5),
                                                    ],
                                                    Expanded(
                                                      child: Text(
                                                        curProg != null
                                                            ? '${curProg.startTimeShort} ${curProg.title}'
                                                            : (ch.urls.length > 1
                                                                ? '${ch.urls.length} 条线路'
                                                                : '支持回看'),
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: TextStyle(
                                                          color: curProg != null
                                                              ? p.textPrimary
                                                                  .withValues(
                                                                    alpha: 0.78,
                                                                  )
                                                              : p.textSecondary,
                                                          fontSize: 11.5,
                                                        ),
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ],
                                              if (curProg != null) ...[
                                                const SizedBox(height: 4),
                                                ClipRRect(
                                                  borderRadius:
                                                      BorderRadius.circular(2),
                                                  child: LinearProgressIndicator(
                                                    value: curProg.progressAt(
                                                      now.millisecondsSinceEpoch ~/
                                                          1000,
                                                    ),
                                                    minHeight: 2.5,
                                                    backgroundColor: p.hairline,
                                                    valueColor:
                                                        AlwaysStoppedAnimation<
                                                            Color>(p.red),
                                                  ),
                                                ),
                                              ],
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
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

  Widget _buildChannelNumberBadge(KineoPalette p, int channelNo) {
    final label =
        channelNo < 100 ? channelNo.toString().padLeft(2, '0') : '$channelNo';
    return Container(
      key: ValueKey('live_channel_num_$channelNo'),
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: p.surfaceElevated,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: p.hairline),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: p.textSecondary,
          fontSize: 9.5,
          fontWeight: FontWeight.w700,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }

  Widget _buildCatchupBadge(KineoPalette p) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
      decoration: BoxDecoration(
        color: p.gold.withValues(alpha: p.isDark ? 0.16 : 0.14),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: p.gold.withValues(alpha: 0.45)),
      ),
      child: Text(
        '回看',
        style: TextStyle(
          color: p.gold,
          fontSize: 9.5,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  Widget _buildFavoriteStarButton(
    KineoPalette p,
    LiveChannel ch, {
    required bool isFav,
  }) {
    return Tooltip(
      message: isFav ? '取消收藏' : '收藏频道',
      child: GestureDetector(
        key: ValueKey('live_fav_btn_${ch.favoriteId}'),
        behavior: HitTestBehavior.opaque,
        onTap: () => unawaited(_toggleFavoriteChannel(ch)),
        child: Padding(
          padding: const EdgeInsets.all(3),
          child: Icon(
            isFav ? Icons.star_rounded : Icons.star_outline_rounded,
            size: 17,
            color: isFav ? p.gold : p.textMuted,
          ),
        ),
      ),
    );
  }

  Widget _buildChannelAvatar(
    KineoPalette p,
    LiveChannel ch,
    int logoCacheSize,
  ) {
    final fallback = Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        color: p.red.withValues(alpha: p.isDark ? 0.16 : 0.10),
        borderRadius: BorderRadius.circular(9),
      ),
      child: Icon(Icons.live_tv_rounded, color: p.red, size: 18),
    );
    final logo = ch.logoUrl.trim();
    if (logo.isEmpty ||
        (!logo.startsWith('http://') && !logo.startsWith('https://'))) {
      return fallback;
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(9),
      child: Container(
        width: 34,
        height: 34,
        color: p.surfaceElevated,
        padding: const EdgeInsets.all(3),
        child: CachedNetworkImage(
          imageUrl: logo,
          memCacheWidth: logoCacheSize,
          maxWidthDiskCache: 160,
          fit: BoxFit.contain,
          errorWidget: (_, _, _) => Icon(
            Icons.live_tv_rounded,
            color: p.red,
            size: 17,
          ),
        ),
      ),
    );
  }

  Widget _buildProbeBadge(KineoPalette p, LiveLineProbeResult probe) {
    final Color color;
    if (!probe.ok) {
      color = p.red;
    } else if (probe.latencyMs <= 300) {
      color = const Color(0xFF22C55E);
    } else if (probe.latencyMs <= 900) {
      color = p.gold;
    } else {
      color = const Color(0xFFF97316);
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: p.isDark ? 0.18 : 0.12),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Text(
        probe.formattedLatency,
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
