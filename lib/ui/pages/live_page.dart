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
  int _selectedSourceIndex = 0;
  int _selectedGroupIndex = 0;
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
  Map<String, LiveLineProbeResult> _probeResults = const {};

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

  void _syncAndLoad() {
    final sources = widget.sourceManager.liveSources;
    if (sources.isEmpty) {
      setState(() {
        _groups = const [];
        _loadedUrl = '';
        _playlistTvgUrl = '';
        _effectiveEpgUrl = '';
        _epgMap = const {};
        _probeResults = const {};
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
      }
    }
  }

  Future<void> _loadSource(int index, LiveSourceConfig source) async {
    final seq = ++_requestSeq;
    _probeSeq++;
    setState(() {
      _selectedSourceIndex = index;
      _selectedGroupIndex = 0;
      _loadedUrl = source.url;
      _playlistTvgUrl = '';
      _isLoading = true;
      _isProbing = false;
      _probedCount = 0;
      _probeTotal = 0;
      _probeResults = const {};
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
      setState(() {
        _groups = playlist.groups;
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
        final next = Map<String, LiveLineProbeResult>.from(_probeResults);
        next[key] = result;
        setState(() {
          _probeResults = next;
          _probedCount++;
        });
      },
    );

    if (mounted && seq == _probeSeq) {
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
              Text(
                _epgMap.isNotEmpty
                    ? '当前已加载 ${_epgMap.length} 个频道索引的节目单（本地缓存 6 小时）'
                    : '填写标准 XMLTV (.xml) 或 GZIP 压缩 (.xml.gz) EPG 订阅地址；若 M3U 头部自带 x-tvg-url 会自动识别。',
                style: TextStyle(
                  color: ctx.kineo.textSecondary,
                  fontSize: 12.5,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 12),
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
    return indexed.map((e) => e.ch).toList();
  }

  void _openLivePlayer(int groupIndex, LiveChannel selectedChannel) {
    final safeGroupIdx = groupIndex.clamp(0, _groups.length - 1);
    final group = _groups[safeGroupIdx];
    final ordered = _orderedChannelsFor(group);
    final chIdx = ordered.indexWhere((c) => c.name == selectedChannel.name);
    final groupsForPlayer = List<LiveGroup>.from(_groups);
    groupsForPlayer[safeGroupIdx] = group.copyWith(channels: ordered);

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
          initialLiveGroupIndex: safeGroupIdx,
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
              const SizedBox(height: 6),
              Text(
                '支持导入 #EXTM3U 或 TVBox #genre# TXT 直播订阅，支持 XMLTV/.gz 节目单与批量测速。',
                textAlign: TextAlign.center,
                style: TextStyle(color: p.textSecondary, fontSize: 13.5),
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
    final channels =
        currentGroup != null ? _orderedChannelsFor(currentGroup) : const <LiveChannel>[];
    final hasGroupProbes = currentGroup != null &&
        currentGroup.channels.any(
          (ch) => _probeResults.containsKey(_channelProbeKey(currentGroup.name, ch)),
        );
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
                      onPressed: () => _toggleBatchProbe(currentGroup),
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
                padding: const EdgeInsets.symmetric(vertical: 4),
                itemCount: _groups.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (_, idx) {
                  final g = _groups[idx];
                  final selected = idx == safeGroupIdx;
                  return KineoFocusPill(
                    key: ValueKey('live_group_${g.name}_$idx'),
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
                    onSelect: () => setState(() => _selectedGroupIndex = idx),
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
                        : GridView.builder(
                            padding: const EdgeInsets.only(bottom: 32),
                            gridDelegate:
                                SliverGridDelegateWithMaxCrossAxisExtent(
                              maxCrossAxisExtent: isWide ? 268 : 205,
                              mainAxisSpacing: 12,
                              crossAxisSpacing: 12,
                              childAspectRatio: 2.15,
                            ),
                            itemCount: channels.length,
                            itemBuilder: (_, idx) {
                              final ch = channels[idx];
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
                                onTap: () => _openLivePlayer(safeGroupIdx, ch),
                                builder: (_, focused, hovered) => AnimatedScale(
                                  scale: focused ? 1.03 : 1.0,
                                  duration: const Duration(milliseconds: 140),
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 150),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 13,
                                      vertical: 10,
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
                                        _buildChannelAvatar(p, ch),
                                        const SizedBox(width: 11),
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
                                                    const SizedBox(width: 6),
                                                    _buildProbeBadge(p, probe),
                                                  ],
                                                ],
                                              ),
                                              const SizedBox(height: 3),
                                              Text(
                                                curProg != null
                                                    ? '${curProg.startTimeShort} ${curProg.title}'
                                                    : (ch.urls.length > 1
                                                        ? '${ch.urls.length} 条备用线路'
                                                        : '高清直播流'),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  color: curProg != null
                                                      ? p.textPrimary
                                                          .withValues(alpha: 0.78)
                                                      : p.textSecondary,
                                                  fontSize: 11.5,
                                                ),
                                              ),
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

  Widget _buildChannelAvatar(KineoPalette p, LiveChannel ch) {
    final fallback = Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(
        color: p.red.withValues(alpha: p.isDark ? 0.16 : 0.10),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(Icons.live_tv_rounded, color: p.red, size: 19),
    );
    final logo = ch.logoUrl.trim();
    if (logo.isEmpty ||
        (!logo.startsWith('http://') && !logo.startsWith('https://'))) {
      return fallback;
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Container(
        width: 36,
        height: 36,
        color: p.surfaceElevated,
        padding: const EdgeInsets.all(4),
        child: CachedNetworkImage(
          imageUrl: logo,
          fit: BoxFit.contain,
          errorWidget: (_, _, _) => Icon(
            Icons.live_tv_rounded,
            color: p.red,
            size: 18,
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
