import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/cloud/pan_resolver.dart';
import '../../core/models/vod_item.dart';
import '../../core/pansou/pancheck_service.dart';
import '../../core/pansou/pansou_models.dart';
import '../../core/pansou/pansou_relevance.dart';
import '../../core/sources/source_manager.dart';
import '../theme/kineo_theme.dart';
import 'tv_focusable.dart';

/// Complete PanSou + PanCheck cloud-resource search panel ported from
/// `moontv-desktop/src/components/PansouPanel.tsx`.
///
/// Supports full-page mode (SearchPage / DetailPage) and [compact] mode
/// (inside PlayerPage source switcher).
class PansouPanel extends StatefulWidget {
  const PansouPanel({
    super.key,
    required this.sourceManager,
    required this.keyword,
    required this.onPlayVod,
    this.autoSearch = true,
    this.compact = false,
    this.posterUrl = '',
    this.year = '',
    this.onOpenSettings,
    this.onOpenCloudSettings,
  });

  final SourceManager sourceManager;
  final String keyword;
  final ValueChanged<VodItem> onPlayVod;
  final bool autoSearch;
  final bool compact;
  final String posterUrl;
  final String year;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onOpenCloudSettings;

  @override
  State<PansouPanel> createState() => _PansouPanelState();
}

class _PansouPanelState extends State<PansouPanel> {
  int _searchSeq = 0;
  String _lastAutoSearchKey = '';
  bool _searching = false;
  bool _hasSearched = false;
  String _errorMessage = '';
  Set<String> _selectedFilterClouds = {};
  bool _hasCustomCloudFilter = false;
  Set<String> _searchedClouds = const {};
  String _qualityFilter = '全部';

  Map<String, List<PansouLink>> _rawByCloud = const {};
  int _filteredIrrelevantCount = 0;

  // Built-in PanCheck state
  StreamSubscription<PancheckBatchProgress>? _checkSub;
  PancheckCancellationToken? _cancelToken;
  bool _checking = false;
  int _checkTotal = 0;
  int _checkCompleted = 0;
  Map<String, PancheckLinkResult> _checkResults = const {};

  // Per-card loading states
  String? _playingUrl;
  String? _transferringUrl;
  static const int _pageStep = 30;
  int _displayLimit = _pageStep;
  String _lastManagerSig = '';

  PansouSettings get _settings => widget.sourceManager.storage.isInitialized
      ? widget.sourceManager.storage.getPansouSettings()
      : PansouSettings.defaults;

  @override
  void initState() {
    super.initState();
    _lastManagerSig = _computeManagerSig();
    widget.sourceManager.addListener(_onManagerChanged);
    _maybeAutoSearch();
  }

  @override
  void didUpdateWidget(covariant PansouPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.keyword != widget.keyword) {
      _qualityFilter = '全部';
      _displayLimit = _pageStep;
      _searchedClouds = const {};
      _maybeAutoSearch();
    }
  }

  @override
  void dispose() {
    widget.sourceManager.removeListener(_onManagerChanged);
    _cancelActiveCheck();
    super.dispose();
  }

  String _computeManagerSig() {
    final cfg = _settings;
    final clouds = widget.sourceManager.configuredPanCloudCodes.toList()..sort();
    return '${cfg.enabled}|${cfg.apiUrl}|${cfg.autoCheck}|${cfg.prioritizeConfigured}|${clouds.join(',')}';
  }

  void _onManagerChanged() {
    if (!mounted) return;
    final nextSig = _computeManagerSig();
    if (nextSig != _lastManagerSig) {
      _lastManagerSig = nextSig;
      setState(() {});
      _maybeAutoSearch();
    }
  }

  void _cancelActiveCheck() {
    _cancelToken?.cancel();
    _cancelToken = null;
    _checkSub?.cancel();
    _checkSub = null;
  }

  Set<String> _defaultFilterClouds() {
    final configured = widget.sourceManager.configuredPanCloudCodes;
    if (configured.isNotEmpty) {
      return Set<String>.from(configured);
    }
    return Set<String>.from(PansouCloudCatalog.supportedCloudCodes);
  }

  Set<String> get _activeFilterClouds {
    if (_hasCustomCloudFilter && _selectedFilterClouds.isNotEmpty) {
      return _selectedFilterClouds;
    }
    return _defaultFilterClouds();
  }

  List<String> _orderedCatalogClouds(Set<String> codes) {
    final configured = widget.sourceManager.configuredPanCloudCodes;
    final list = PansouCloudCatalog.selectableClouds
        .map((c) => c.code)
        .where(codes.contains)
        .toList();
    if (_settings.prioritizeConfigured) {
      list.sort((a, b) {
        final ca = configured.contains(a) ? 0 : 1;
        final cb = configured.contains(b) ? 0 : 1;
        return ca.compareTo(cb);
      });
    }
    return list;
  }

  void _toggleCloudFilter(String code) {
    final next = Set<String>.from(_activeFilterClouds);
    if (next.contains(code)) {
      if (next.length <= 1) {
        final defaults = _defaultFilterClouds();
        if (defaults.length > 1 || !defaults.contains(code)) {
          next
            ..clear()
            ..addAll(defaults);
        } else {
          return;
        }
      } else {
        next.remove(code);
      }
    } else {
      next.add(code);
    }

    setState(() {
      _hasCustomCloudFilter = true;
      _selectedFilterClouds = next;
    });

    final kw = widget.keyword.trim();
    if (_hasSearched && kw.isNotEmpty) {
      final needsFetch = next.any((c) => !_searchedClouds.contains(c));
      if (needsFetch) {
        unawaited(_runSearch(forceRefresh: false));
      }
    }
  }

  void _selectAllCloudsFilter() {
    final all = Set<String>.from(PansouCloudCatalog.supportedCloudCodes);
    setState(() {
      _hasCustomCloudFilter = true;
      _selectedFilterClouds = all;
    });
    final kw = widget.keyword.trim();
    if (_hasSearched && kw.isNotEmpty) {
      final needsFetch = all.any((c) => !_searchedClouds.contains(c));
      if (needsFetch) {
        unawaited(_runSearch(forceRefresh: false));
      }
    }
  }

  void _maybeAutoSearch() {
    if (!widget.autoSearch) return;
    final cfg = _settings;
    final kw = widget.keyword.trim();
    if (!cfg.isConfigured || kw.isEmpty) {
      return;
    }
    final activeSorted = _activeFilterClouds.toList()..sort();
    final sig = '${kw.toLowerCase()}|${activeSorted.join(',')}|${cfg.apiUrl.trim()}';
    if (sig == _lastAutoSearchKey) return;
    _lastAutoSearchKey = sig;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_runSearch(forceRefresh: false));
      }
    });
  }

  List<String> _orderedCloudKeys(Map<String, List<PansouLink>> byCloud) {
    final cfg = _settings;
    final configured = widget.sourceManager.configuredPanCloudCodes;
    final keys = byCloud.keys.where((k) => (byCloud[k]?.isNotEmpty ?? false)).toList();
    keys.sort((a, b) {
      if (cfg.prioritizeConfigured) {
        final ca = configured.contains(a) ? 0 : 1;
        final cb = configured.contains(b) ? 0 : 1;
        if (ca != cb) return ca.compareTo(cb);
      }
      final pa = PansouCloudCatalog.isNativelyPlayable(a) ? 0 : 1;
      final pb = PansouCloudCatalog.isNativelyPlayable(b) ? 0 : 1;
      if (pa != pb) return pa.compareTo(pb);
      return (byCloud[b]?.length ?? 0).compareTo(byCloud[a]?.length ?? 0);
    });
    return keys;
  }

  Future<void> _runSearch({required bool forceRefresh}) async {
    final kw = widget.keyword.trim();
    if (kw.isEmpty) return;

    final targetClouds = _orderedCatalogClouds(_activeFilterClouds);
    _cancelActiveCheck();
    final seq = ++_searchSeq;
    setState(() {
      _searching = true;
      _hasSearched = true;
      _displayLimit = _pageStep;
      _errorMessage = '';
      _rawByCloud = const {};
      _searchedClouds = targetClouds.toSet();
      _filteredIrrelevantCount = 0;
      _checkResults = const {};
      _checking = false;
      _checkTotal = 0;
      _checkCompleted = 0;
    });

    try {
      final res = await widget.sourceManager.pansouService.search(
        kw,
        cloudTypes: targetClouds,
        refresh: forceRefresh,
      );
      if (!mounted || seq != _searchSeq) return;

      final rel = PansouRelevance.filterAndSortByRelevance(
        kw,
        res.mergedByType,
      );
      final orderedClouds = _orderedCloudKeys(rel.filteredByType);

      setState(() {
        _searching = false;
        _rawByCloud = rel.filteredByType;
        _filteredIrrelevantCount = rel.filteredIrrelevantCount;
      });

      if (_settings.autoCheck && orderedClouds.isNotEmpty) {
        _startPancheck(
          seq: seq,
          byCloud: rel.filteredByType,
          orderedClouds: orderedClouds,
          force: forceRefresh,
        );
      }
    } catch (e) {
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _searching = false;
        _errorMessage = e.toString().replaceFirst('PansouException: ', '');
      });
    }
  }

  void _startPancheck({
    required int seq,
    required Map<String, List<PansouLink>> byCloud,
    required List<String> orderedClouds,
    required bool force,
  }) {
    final batch = PancheckService.buildBatchInputs(
      byCloud,
      orderedCloudKeys: orderedClouds,
    );
    if (batch.isEmpty) return;

    final token = PancheckCancellationToken();
    _cancelToken = token;
    setState(() {
      _checking = true;
      _checkTotal = batch.length;
      _checkCompleted = 0;
      _checkResults = const {};
    });

    _checkSub = widget.sourceManager.pancheckService
        .checkBatch(batch, force: force, cancelToken: token)
        .listen(
      (progress) {
        if (!mounted || seq != _searchSeq) return;
        setState(() {
          _checkTotal = progress.total;
          _checkCompleted = progress.completed;
          _checkResults = progress.resultsByUrl;
          _checking = !progress.done;
        });
      },
      onError: (_) {
        if (mounted && seq == _searchSeq) {
          setState(() => _checking = false);
        }
      },
      onDone: () {
        if (mounted && seq == _searchSeq) {
          setState(() {
            _checking = false;
          });
        }
      },
    );
  }

  List<PansouLink> _visibleLinksForCloud(String cloud) {
    final raw = _rawByCloud[cloud];
    if (raw == null || raw.isEmpty) return const [];
    final autoCheck = _settings.autoCheck;
    final seen = <String>{};
    final out = <PansouLink>[];
    for (final link in raw) {
      final url = link.url.trim();
      if (url.isEmpty || !seen.add(url)) continue;
      if (autoCheck && PansouCloudCatalog.isCheckableCloud(cloud)) {
        final st = _checkResults[url];
        if (st == null || !st.isHealthy) continue;
      }
      out.add(link);
    }
    return out;
  }

  Map<String, List<PansouLink>> get _healthyByCloud {
    final activeSet = _activeFilterClouds;
    final out = <String, List<PansouLink>>{};
    for (final cloud in _orderedCloudKeys(_rawByCloud)) {
      if (!activeSet.contains(cloud)) continue;
      final list = _visibleLinksForCloud(cloud);
      if (list.isNotEmpty) {
        out[cloud] = list;
      }
    }
    return out;
  }

  int _healthyCountForCloud(String cloud) => _visibleLinksForCloud(cloud).length;

  int get _unhealthyFilteredCount {
    if (!_settings.autoCheck) return 0;
    var count = 0;
    for (final st in _checkResults.values) {
      if (!st.isHealthy) count++;
    }
    return count;
  }

  Future<void> _handlePlayLink(String cloud, PansouLink link) async {
    if (_playingUrl != null) return;
    final provider = PansouCloudCatalog.toPlayableProvider(cloud, url: link.url);
    if (provider == null) {
      _toast('暂不支持在应用内直接播放 ${PansouCloudCatalog.labelFor(cloud)}，可点击复制链接');
      return;
    }

    // Check credentials before expanding so user gets immediate guidance
    final storage = widget.sourceManager.storage;
    final hasCookie = switch (provider) {
      PanProvider.quark => storage.quarkCookie.trim().isNotEmpty,
      PanProvider.uc => storage.ucCookie.trim().isNotEmpty,
      PanProvider.baidu => storage.baiduCookie.trim().isNotEmpty,
    };
    if (!hasCookie) {
      _toast('请先前往「设置 → 网盘绑定」登录${provider.displayName}后再播放');
      widget.onOpenCloudSettings?.call();
      return;
    }

    setState(() => _playingUrl = link.url);
    try {
      final vod = await widget.sourceManager.buildPlayableVodFromPanLink(
        shareUrl: link.url,
        passcode: link.password,
        title: widget.keyword.trim().isNotEmpty ? widget.keyword.trim() : link.note,
        posterUrl: widget.posterUrl,
        year: widget.year,
        cloudCode: cloud,
      );
      if (!mounted) return;
      widget.onPlayVod(vod);
    } catch (e) {
      if (mounted) {
        _toast(
          PanResolver.formatErrorMessage(e, providerName: provider.displayName),
        );
      }
    } finally {
      if (mounted) setState(() => _playingUrl = null);
    }
  }

  Future<void> _handleTransferQuark(PansouLink link) async {
    if (_transferringUrl != null) return;
    final cookie = widget.sourceManager.storage.quarkCookie.trim();
    if (cookie.isEmpty) {
      _toast('请先在「设置 → 网盘绑定」扫码登录夸克网盘后再转存');
      widget.onOpenCloudSettings?.call();
      return;
    }
    setState(() => _transferringUrl = link.url);
    try {
      final res = await widget.sourceManager.panResolver.quark.transferShare(
        shareUrl: link.url,
        passcode: link.password,
        cookie: cookie,
      );
      if (!mounted) return;
      if (res.savedCount > 0) {
        _toast('已转存 ${res.savedCount} 项到 ${res.targetPath}');
      } else {
        _toast('文件已存在于 ${res.targetPath}');
      }
    } catch (e) {
      if (mounted) {
        _toast(PanResolver.formatErrorMessage(e, providerName: '夸克网盘'));
      }
    } finally {
      if (mounted) setState(() => _transferringUrl = null);
    }
  }

  Future<void> _copyLink(PansouLink link) async {
    final text = link.password.isNotEmpty
        ? '${link.url} 提取码: ${link.password}'
        : link.url;
    await Clipboard.setData(ClipboardData(text: text));
    _toast(link.password.isNotEmpty ? '已复制分享链接与提取码' : '已复制分享链接');
  }

  void _showImageLightbox(List<String> images, int initialIndex) {
    final lightboxCacheWidth =
        (720 * MediaQuery.devicePixelRatioOf(context)).round().clamp(720, 1600);
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.black87,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720, maxHeight: 560),
          child: Stack(
            children: [
              PageView.builder(
                controller: PageController(initialPage: initialIndex),
                itemCount: images.length,
                itemBuilder: (_, idx) => InteractiveViewer(
                  child: Center(
                    child: CachedNetworkImage(
                      imageUrl: images[idx],
                      memCacheWidth: lightboxCacheWidth,
                      maxWidthDiskCache: 1600,
                      fit: BoxFit.contain,
                      errorWidget: (_, _, _) => const Icon(
                        Icons.broken_image_outlined,
                        color: Colors.white54,
                        size: 40,
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                top: 8,
                right: 8,
                child: IconButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  icon: const Icon(Icons.close_rounded, color: Colors.white),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _toast(String text) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(SnackBar(content: Text(text)));
  }

  static String _formatPancheckBadge(PancheckLinkResult st) {
    final epCnt = st.episodeCount ?? 0;
    final verCnt = st.versionCount ?? 1;
    if (st.contentStatus == PancheckContentStatus.unchecked) {
      return st.reason.isNotEmpty ? '有效 (${st.reason})' : '有效';
    }
    if (epCnt > 1 || (epCnt == 1 && (st.episodeRange ?? '').isNotEmpty)) {
      final plus = st.truncated ? '+' : '';
      final ver = verCnt > 1 ? ' · $verCnt画质' : '';
      return '有效 · $epCnt$plus集$ver';
    }
    if (epCnt == 1 && verCnt > 1) {
      return '有效 · 1部 · $verCnt画质';
    }
    return '有效';
  }

  static String _formatPancheckTooltip(PancheckLinkResult st) {
    final parts = <String>[];
    if ((st.episodeRange ?? '').isNotEmpty) {
      parts.add('分集：${st.episodeRange}');
    }
    if ((st.videoFileCount ?? 0) > 0) {
      parts.add('视频文件 ${st.videoFileCount} 个');
    }
    if (st.truncated) {
      parts.add('目录较深，已按上限采样校验');
    }
    if (st.fromCache) {
      parts.add('来自 15 分钟测活缓存');
    }
    return parts.isEmpty ? '链接有效且完整' : parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final cfg = _settings;

    // Guarded empty state: PanSou not configured
    if (!cfg.isConfigured) {
      return _buildGuardedCard(
        p: p,
        icon: Icons.cloud_off_rounded,
        title: !cfg.enabled ? 'PanSou 盘搜已关闭' : '未配置 PanSou API',
        ctaLabel: '前往设置',
        onCta: widget.onOpenSettings,
      );
    }

    final activeFilterClouds = _activeFilterClouds;
    final healthyByCloud = _healthyByCloud;
    final visibleEntries = <({String cloud, PansouLink link})>[];
    for (final entry in healthyByCloud.entries) {
      for (final link in entry.value) {
        if (PansouRelevance.matchesQualityFilter(link, _qualityFilter)) {
          visibleEntries.add((cloud: entry.key, link: link));
        }
      }
    }
    final totalRemaining = healthyByCloud.values.fold<int>(
      0,
      (sum, list) => sum + list.length,
    );
    final totalFilteredOut = _filteredIrrelevantCount + _unhealthyFilteredCount;
    final configuredClouds = widget.sourceManager.configuredPanCloudCodes;
    final allCloudsSelected =
        activeFilterClouds.length == PansouCloudCatalog.selectableClouds.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // Header Toolbar
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.cloud_done_rounded, size: 17, color: p.gold),
                const SizedBox(width: 6),
                Text(
                  '网盘资源',
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: widget.compact ? 14 : 15.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
            if (totalRemaining > 0)
              _InfoPill(
                text: '共 $totalRemaining 条',
                color: p.textPrimary,
                bg: p.surfaceElevated,
              ),
            if (_checking)
              _InfoPill(
                text: '测活 $_checkCompleted/$_checkTotal',
                color: p.gold,
                bg: p.gold.withValues(alpha: 0.14),
                showSpinner: true,
              ),
            if (totalFilteredOut > 0)
              Tooltip(
                message:
                    '已过滤无关 $_filteredIrrelevantCount 条 · 失效/缺集/限流 $_unhealthyFilteredCount 条',
                child: _InfoPill(
                  text: '已过滤 $totalFilteredOut 条',
                  color: p.textSecondary,
                  bg: p.surfaceElevated,
                ),
              ),
            OutlinedButton.icon(
              onPressed: (_searching || widget.keyword.trim().isEmpty)
                  ? null
                  : () => _runSearch(forceRefresh: true),
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                minimumSize: const Size(0, 32),
              ),
              icon: Icon(
                _hasSearched ? Icons.refresh_rounded : Icons.search_rounded,
                size: 15,
              ),
              label: Text(
                _hasSearched ? '刷新' : '搜索',
                style: const TextStyle(fontSize: 12),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),

        // Always-available Cloud Drive Filter bar (defaults to all configured drives)
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(
            children: [
              KineoFocusPill(
                key: const ValueKey('pansou_filter_all'),
                label: '全部',
                selected: allCloudsSelected,
                fontSize: 12,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                onSelect: _selectAllCloudsFilter,
              ),
              for (final cloud in PansouCloudCatalog.selectableClouds) ...[
                const SizedBox(width: 6),
                Builder(
                  builder: (_) {
                    final code = cloud.code;
                    final selected = activeFilterClouds.contains(code);
                    final starred = configuredClouds.contains(code) ? '★' : '';
                    final shortName = cloud.label.replaceAll('网盘', '');
                    final count = _healthyCountForCloud(code);
                    final showCount = _hasSearched &&
                        !_searching &&
                        _searchedClouds.contains(code);
                    final countSuffix = showCount ? '($count)' : '';
                    return KineoFocusPill(
                      key: ValueKey('pansou_filter_$code'),
                      label: '$starred$shortName$countSuffix',
                      selected: selected,
                      showSelectedCheck: true,
                      fontSize: 12,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      onSelect: () => _toggleCloudFilter(code),
                    );
                  },
                ),
              ],
            ],
          ),
        ),

        // Quality filter bar
        if (totalRemaining > 0) ...[
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              children: [
                for (var i = 0; i < PansouRelevance.qualityFilters.length; i++) ...[
                  if (i > 0) const SizedBox(width: 6),
                  Builder(
                    builder: (_) {
                      final q = PansouRelevance.qualityFilters[i];
                      return KineoFocusPill(
                        label: q,
                        selected: _qualityFilter == q,
                        fontSize: 11.5,
                        borderRadius: 8,
                        selectedColor: p.secondarySelectedBg,
                        backgroundColor: p.surfaceElevated,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        onSelect: () => setState(() {
                          _qualityFilter = q;
                          _displayLimit = _pageStep;
                        }),
                      );
                    },
                  ),
                ],
              ],
            ),
          ),
        ],
        const SizedBox(height: 12),

        // Feedback / Result states
        if (_searching)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 28),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.2,
                    color: p.red,
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  '正在搜索「${widget.keyword.trim()}」...',
                  style: TextStyle(color: p.textSecondary, fontSize: 13),
                ),
              ],
            ),
          )
        else if (_errorMessage.isNotEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: p.red.withValues(alpha: p.isDark ? 0.14 : 0.08),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: p.red.withValues(alpha: 0.4)),
            ),
            child: Row(
              children: [
                Icon(Icons.error_outline_rounded, color: p.red, size: 18),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _errorMessage,
                    style: TextStyle(color: p.textPrimary, fontSize: 13),
                  ),
                ),
              ],
            ),
          )
        else if (_checking && totalRemaining == 0)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 28),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.2,
                    color: p.gold,
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  '正在测活 ($_checkCompleted/$_checkTotal)...',
                  style: TextStyle(color: p.textSecondary, fontSize: 13),
                ),
              ],
            ),
          )
        else if (widget.keyword.trim().isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Center(
              child: Text(
                '输入关键词搜索网盘资源',
                style: TextStyle(color: p.textSecondary, fontSize: 13),
              ),
            ),
          )
        else if (!_hasSearched)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 20),
            child: Center(
              child: FilledButton.icon(
                onPressed: () => _runSearch(forceRefresh: false),
                icon: const Icon(Icons.search_rounded, size: 18),
                label: Text('搜索「${widget.keyword.trim()}」'),
              ),
            ),
          )
        else if (totalRemaining == 0)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: p.hairline),
            ),
            child: Text(
              '未找到有效网盘资源',
              style: TextStyle(color: p.textSecondary, fontSize: 13),
            ),
          )
        else if (visibleEntries.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: p.hairline),
            ),
            child: Text(
              '当前筛选下暂无匹配项',
              style: TextStyle(color: p.textSecondary, fontSize: 13),
            ),
          )
        else ...[
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            addAutomaticKeepAlives: false,
            itemCount: visibleEntries.length.clamp(0, _displayLimit),
            separatorBuilder: (_, _) => const SizedBox(height: 10),
            itemBuilder: (_, idx) => _buildLinkCard(
              context: context,
              p: p,
              cloud: visibleEntries[idx].cloud,
              link: visibleEntries[idx].link,
              configuredClouds: configuredClouds,
            ),
          ),
          if (visibleEntries.length > _displayLimit) ...[
            const SizedBox(height: 10),
            Center(
              child: OutlinedButton.icon(
                onPressed: () =>
                    setState(() => _displayLimit += _pageStep),
                icon: const Icon(Icons.expand_more_rounded, size: 17),
                label: Text(
                  '展开更多网盘资源（剩余 ${visibleEntries.length - _displayLimit} 条）',
                  style: const TextStyle(fontSize: 12.5),
                ),
              ),
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildGuardedCard({
    required KineoPalette p,
    required IconData icon,
    required String title,
    required String ctaLabel,
    VoidCallback? onCta,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: p.hairlineStrong),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 32, color: p.textMuted),
          const SizedBox(height: 10),
          Text(
            title,
            style: TextStyle(
              color: p.textPrimary,
              fontSize: 14.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          if (onCta != null) ...[
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: onCta,
              icon: const Icon(Icons.settings_rounded, size: 17),
              label: Text(ctaLabel),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildLinkCard({
    required BuildContext context,
    required KineoPalette p,
    required String cloud,
    required PansouLink link,
    required Set<String> configuredClouds,
  }) {
    final accent = Color(PansouCloudCatalog.accentHexFor(cloud));
    final cloudLabel = PansouCloudCatalog.labelFor(cloud);
    final playable = PansouCloudCatalog.isNativelyPlayable(cloud);
    final isConfigured = configuredClouds.contains(cloud);
    final check = _checkResults[link.url.trim()];
    final tags = PansouRelevance.extractNoteTags('${link.note} ${link.source}');
    final isPlayingThis = _playingUrl == link.url;
    final isTransferringThis = _transferringUrl == link.url;
    final dateStr = link.datetime.length >= 10
        ? link.datetime.substring(0, 10)
        : link.datetime;

    return Container(
      padding: EdgeInsets.all(widget.compact ? 11 : 13),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Top badges row
          Wrap(
            spacing: 6,
            runSpacing: 5,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: accent.withValues(alpha: 0.4)),
                ),
                child: Text(
                  cloudLabel,
                  style: TextStyle(
                    color: accent,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              for (final tag in tags)
                _buildQualityTag(p, tag),
              if (check != null && check.isHealthy)
                Tooltip(
                  message: _formatPancheckTooltip(check),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2.5,
                    ),
                    decoration: BoxDecoration(
                      color: p.success.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: p.success.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.check_circle_outline_rounded,
                          size: 12,
                          color: p.success,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          _formatPancheckBadge(check),
                          style: TextStyle(
                            color: p.success,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),

          // Note / title
          Text(
            link.note.isNotEmpty ? link.note : link.url,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: p.textPrimary,
              fontSize: widget.compact ? 13 : 13.8,
              fontWeight: FontWeight.w600,
              height: 1.35,
            ),
          ),

          // Optional images strip
          if (link.images.isNotEmpty) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                for (var i = 0; i < link.images.length.clamp(0, 4); i++)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: InkWell(
                      onTap: () => _showImageLightbox(link.images, i),
                      borderRadius: BorderRadius.circular(6),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: CachedNetworkImage(
                          imageUrl: link.images[i],
                          width: 46,
                          height: 46,
                          memCacheWidth:
                              (46 * MediaQuery.devicePixelRatioOf(context))
                                  .round()
                                  .clamp(64, 160),
                          maxWidthDiskCache: 320,
                          fit: BoxFit.cover,
                          errorWidget: (_, _, _) => Container(
                            width: 46,
                            height: 46,
                            color: p.surfaceElevated,
                            child: Icon(
                              Icons.image_not_supported_outlined,
                              size: 16,
                              color: p.textMuted,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (link.images.length > 4)
                  InkWell(
                    onTap: () => _showImageLightbox(link.images, 4),
                    borderRadius: BorderRadius.circular(6),
                    child: Container(
                      width: 46,
                      height: 46,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: p.surfaceElevated,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: p.hairline),
                      ),
                      child: Text(
                        '+${link.images.length - 4}',
                        style: TextStyle(
                          color: p.textSecondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],

          const SizedBox(height: 8),

          // Bottom metadata + actions row
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (link.password.isNotEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: p.surfaceElevated,
                          borderRadius: BorderRadius.circular(5),
                          border: Border.all(color: p.hairline),
                        ),
                        child: Text(
                          '码: ${link.password}',
                          style: TextStyle(
                            color: p.textPrimary,
                            fontSize: 11,
                            fontFamily: 'monospace',
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    if (link.source.isNotEmpty)
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 160),
                        child: Text(
                          link.source,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: p.textMuted, fontSize: 11.5),
                        ),
                      ),
                    if (dateStr.isNotEmpty)
                      Text(
                        dateStr,
                        style: TextStyle(color: p.textMuted, fontSize: 11.5),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Wrap(
                spacing: 6,
                children: [
                  if (playable)
                    Tooltip(
                      message: isConfigured
                          ? '直接展开网盘分集并播放'
                          : '尚未配置 $cloudLabel 凭证，点击前往设置或尝试播放',
                      child: isConfigured
                          ? FilledButton.icon(
                              onPressed: isPlayingThis
                                  ? null
                                  : () => _handlePlayLink(cloud, link),
                              style: FilledButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 11,
                                  vertical: 6,
                                ),
                                minimumSize: const Size(0, 32),
                              ),
                              icon: isPlayingThis
                                  ? const SizedBox(
                                      width: 13,
                                      height: 13,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white,
                                      ),
                                    )
                                  : const Icon(Icons.play_arrow_rounded, size: 16),
                              label: const Text('播放', style: TextStyle(fontSize: 12)),
                            )
                          : OutlinedButton.icon(
                              onPressed: isPlayingThis
                                  ? null
                                  : () => _handlePlayLink(cloud, link),
                              style: OutlinedButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                                minimumSize: const Size(0, 32),
                              ),
                              icon: const Icon(Icons.play_arrow_rounded, size: 15),
                              label: const Text('播放', style: TextStyle(fontSize: 12)),
                            ),
                    ),
                  if (cloud == 'quark')
                    OutlinedButton.icon(
                      onPressed: isTransferringThis
                          ? null
                          : () => _handleTransferQuark(link),
                      style: OutlinedButton.styleFrom(
                        padding: EdgeInsets.symmetric(
                          horizontal: widget.compact ? 8 : 10,
                          vertical: 6,
                        ),
                        minimumSize: const Size(0, 32),
                      ),
                      icon: isTransferringThis
                          ? SizedBox(
                              width: 13,
                              height: 13,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.8,
                                color: p.textSecondary,
                              ),
                            )
                          : const Icon(Icons.save_alt_rounded, size: 15),
                      label: widget.compact
                          ? const SizedBox.shrink()
                          : const Text('转存', style: TextStyle(fontSize: 12)),
                    ),
                  IconButton(
                    onPressed: () => _copyLink(link),
                    icon: Icon(
                      Icons.copy_rounded,
                      size: 16,
                      color: p.textSecondary,
                    ),
                    tooltip: '复制链接',
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 32,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildQualityTag(KineoPalette p, String tag) {
    final Color color;
    if (tag == '4K' || tag == 'Remux') {
      color = p.success;
    } else if (tag == '杜比视界' || tag == 'HDR' || tag == 'HDR10+') {
      color = p.gold;
    } else {
      color = p.textSecondary;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        tag,
        style: TextStyle(
          color: color,
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _InfoPill extends StatelessWidget {
  const _InfoPill({
    required this.text,
    required this.color,
    required this.bg,
    this.showSpinner = false,
  });

  final String text;
  final Color color;
  final Color bg;
  final bool showSpinner;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showSpinner) ...[
            SizedBox(
              width: 11,
              height: 11,
              child: CircularProgressIndicator(
                strokeWidth: 1.8,
                color: color,
              ),
            ),
            const SizedBox(width: 6),
          ],
          Text(
            text,
            style: TextStyle(
              color: color,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}
