import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/playback_models.dart';
import '../../core/models/vod_item.dart';
import '../../core/sources/douban_discovery_engine.dart';
import '../../core/sources/source_manager.dart';
import '../../core/utils/title_cleaner.dart';
import '../pages/browse_page.dart';
import '../pages/detail_page.dart';
import '../pages/home_page.dart';
import '../pages/library_page.dart';
import '../pages/live_page.dart';
import '../pages/player_page.dart';
import '../pages/search_page.dart';
import '../pages/settings_page.dart';
import '../theme/cupo_theme.dart';

class _NavDestination {
  const _NavDestination({
    required this.label,
    required this.icon,
    required this.activeIcon,
  });

  final String label;
  final IconData icon;
  final IconData activeIcon;
}

/// 5-platform adaptive single-shell host:
/// - Widescreen (`width >= 840`: macOS / Windows / Android TV): collapsible
///   frosted-glass left rail (`72px` ⇄ `204px`), B2 SVG logo, 6 Chinese tabs,
///   bottom quick site switcher, keyboard/TV D-pad traversal, and `Cmd/Ctrl+K`.
/// - Mobile (`width < 840`: iPhone / Android phone): slim cinema top bar with
///   quick site capsule + frosted bottom bar with `SafeArea`.
class CupoShell extends StatefulWidget {
  const CupoShell({
    super.key,
    required this.sourceManager,
  });

  final SourceManager sourceManager;

  @override
  State<CupoShell> createState() => _CupoShellState();
}

class _CupoShellState extends State<CupoShell> {
  static const List<_NavDestination> _destinations = [
    _NavDestination(
      label: '首页',
      icon: Icons.home_outlined,
      activeIcon: Icons.home_rounded,
    ),
    _NavDestination(
      label: '片库',
      icon: Icons.grid_view_outlined,
      activeIcon: Icons.grid_view_rounded,
    ),
    _NavDestination(
      label: '搜索',
      icon: Icons.search_rounded,
      activeIcon: Icons.search_rounded,
    ),
    _NavDestination(
      label: '片单',
      icon: Icons.bookmarks_outlined,
      activeIcon: Icons.bookmarks_rounded,
    ),
    _NavDestination(
      label: '直播',
      icon: Icons.live_tv_outlined,
      activeIcon: Icons.live_tv_rounded,
    ),
    _NavDestination(
      label: '设置',
      icon: Icons.settings_outlined,
      activeIcon: Icons.settings_rounded,
    ),
  ];

  int _selectedIndex = 0;
  bool _railHovered = false;
  bool _railFocused = false;
  bool _isOpeningPlayer = false;
  String? _pendingSearchQuery;
  int _searchQueryNonce = 0;

  bool get _railExpanded => _railHovered || _railFocused;

  @override
  void initState() {
    super.initState();
    widget.sourceManager.addListener(_onManagerChanged);
  }

  @override
  void dispose() {
    widget.sourceManager.removeListener(_onManagerChanged);
    super.dispose();
  }

  void _onManagerChanged() {
    if (mounted) setState(() {});
  }

  void _selectTab(int index) {
    if (_selectedIndex == index) return;
    setState(() => _selectedIndex = index);
  }

  void _searchTitle(String query) {
    setState(() {
      _pendingSearchQuery = query;
      _searchQueryNonce++;
      _selectedIndex = 2;
    });
  }

  Future<void> _handleDoubanDiscoveryTap(VodItem item) async {
    if (widget.sourceManager.sites.isEmpty) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('尚未导入播放站源'),
          content: Text(
            '「${TitleCleaner.cleanTitle(item.title)}」来自豆瓣热播发现榜单。'
            '请先前往设置导入订阅或添加任意播放站源，之后点击海报即可自动全站聚搜秒播。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('稍后再说'),
            ),
            FilledButton.icon(
              onPressed: () {
                Navigator.of(ctx).pop();
                _selectTab(5);
              },
              icon: const Icon(Icons.settings_rounded, size: 17),
              label: const Text('前往设置导入站源'),
            ),
          ],
        ),
      );
      return;
    }

    final cleanTitle = TitleCleaner.cleanTitle(item.title);
    _searchTitle(cleanTitle.isNotEmpty ? cleanTitle : item.title);
  }

  Future<void> _openDetail(VodItem item) async {
    if (DoubanDiscoveryEngine.isDoubanSiteKey(item.siteKey)) {
      await _handleDoubanDiscoveryTap(item);
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DetailPage(
          sourceManager: widget.sourceManager,
          initialItem: item,
          onSearchSameTitle: _searchTitle,
          onOpenCloudSettings: () => _selectTab(5),
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _playItemDirect(VodItem item) async {
    if (DoubanDiscoveryEngine.isDoubanSiteKey(item.siteKey)) {
      await _handleDoubanDiscoveryTap(item);
      return;
    }
    if (_isOpeningPlayer) return;
    _isOpeningPlayer = true;
    try {
      var target = item;
      if (target.playSources.isEmpty) {
        try {
          target = await widget.sourceManager.loadDetail(
            item,
            expandPanShares: true,
          );
        } catch (_) {
          // Fallback to detail page if fetch fails.
        }
      }
      if (!mounted) return;
      if (target.playSources.isEmpty) {
        await _openDetail(target);
        return;
      }

      final history = widget.sourceManager.storage
          .findWatchHistory(target.siteKey, target.id);
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PlayerPage.vod(
            sourceManager: widget.sourceManager,
            vod: target,
            initialRouteIndex: history?.routeIndex ?? 0,
            initialEpisodeIndex: history?.episodeIndex ?? 0,
            initialPositionMs: history?.positionMs ?? 0,
            onOpenCloudSettings: () => _selectTab(5),
          ),
        ),
      );
      if (mounted) setState(() {});
    } finally {
      _isOpeningPlayer = false;
    }
  }

  Future<void> _resumeHistory(WatchHistoryItem history) async {
    final stub = VodItem(
      id: history.vodId,
      siteKey: history.siteKey,
      siteName: history.siteName,
      title: history.title,
      posterUrl: history.posterUrl,
    );
    await _playItemDirect(stub);
  }

  Future<void> _showSiteSwitcherDialog() async {
    final sites = widget.sourceManager.allBrowsableSites;
    final activeKey = widget.sourceManager.activeSite?.key ?? '';

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('切换当前片源'),
        content: SizedBox(
          width: 380,
          height: (sites.length * 58.0).clamp(120.0, 420.0),
          child: ListView.separated(
            itemCount: sites.length,
            separatorBuilder: (_, _) => const SizedBox(height: 6),
            itemBuilder: (_, idx) {
              final s = sites[idx];
              final isCurrent = s.key == activeKey;
              final isDouban = DoubanDiscoveryEngine.isDoubanSiteKey(s.key);
              return ListTile(
                dense: true,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(
                    color: isCurrent ? CupoColors.red : CupoColors.hairline,
                  ),
                ),
                tileColor: isCurrent
                    ? CupoColors.red.withValues(alpha: 0.16)
                    : CupoColors.surfaceElevated,
                leading: Icon(
                  isDouban
                      ? Icons.local_fire_department_rounded
                      : (s.isPanSite
                          ? Icons.cloud_done_rounded
                          : Icons.dns_outlined),
                  color: isDouban
                      ? CupoColors.red
                      : (s.isPanSite
                          ? CupoColors.gold
                          : CupoColors.textSecondary),
                  size: 19,
                ),
                title: Text(
                  s.name,
                  style: TextStyle(
                    color: isCurrent ? Colors.white : CupoColors.textPrimary,
                    fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
                subtitle: Text(
                  isDouban ? '内置影院发现 · 点击聚搜播放' : s.type.name,
                  style: const TextStyle(
                    color: CupoColors.textMuted,
                    fontSize: 11,
                  ),
                ),
                trailing: isCurrent
                    ? const Icon(Icons.check_rounded, color: CupoColors.red)
                    : null,
                onTap: () {
                  Navigator.of(ctx).pop();
                  widget.sourceManager.setActiveSite(s.key);
                },
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              _selectTab(5);
            },
            child: const Text('管理站源'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isWide = CupoBreakpoints.isWide(context);
    final pages = <Widget>[
      HomePage(
        sourceManager: widget.sourceManager,
        onOpenDetail: _openDetail,
        onPlayItem: _playItemDirect,
        onResumeHistory: _resumeHistory,
        onGoSettings: () => _selectTab(5),
      ),
      BrowsePage(
        sourceManager: widget.sourceManager,
        onOpenDetail: _openDetail,
      ),
      SearchPage(
        sourceManager: widget.sourceManager,
        onOpenDetail: _openDetail,
        externalQuery: _pendingSearchQuery,
        externalQueryNonce: _searchQueryNonce,
      ),
      LibraryPage(
        sourceManager: widget.sourceManager,
        onResumeHistory: _resumeHistory,
        onOpenDetail: _openDetail,
      ),
      LivePage(
        sourceManager: widget.sourceManager,
        onGoSettings: () => _selectTab(5),
      ),
      SettingsPage(
        sourceManager: widget.sourceManager,
      ),
    ];

    final bodyContent = IndexedStack(
      index: _selectedIndex,
      children: pages,
    );

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyK, meta: true): () =>
            _selectTab(2),
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): () =>
            _selectTab(2),
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_selectedIndex != 0) _selectTab(0);
        },
      },
      child: FocusTraversalGroup(
        child: isWide
            ? _buildWideLayout(bodyContent)
            : _buildMobileLayout(bodyContent),
      ),
    );
  }

  Widget _buildWideLayout(Widget content) {
    final activeSiteName = widget.sourceManager.activeSite?.name ?? '未选站源';

    return Scaffold(
      backgroundColor: CupoColors.canvas,
      body: Stack(
        children: [
          // Content offset by collapsed rail width (72px) so rail hovers cleanly
          Positioned.fill(
            left: 72,
            child: FocusTraversalGroup(child: content),
          ),

          // Collapsible frosted-glass navigation rail (72px ⇄ 204px)
          Positioned(
            top: 0,
            bottom: 0,
            left: 0,
            child: FocusTraversalGroup(
              child: MouseRegion(
                onEnter: (_) => setState(() => _railHovered = true),
                onExit: (_) => setState(() => _railHovered = false),
                child: Focus(
                  canRequestFocus: false,
                  onFocusChange: (hasFocus) {
                    if (_railFocused != hasFocus) {
                      setState(() => _railFocused = hasFocus);
                    }
                  },
                  child: ClipRect(
                    child: BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeOutCubic,
                        width: _railExpanded ? 204 : 72,
                        decoration: BoxDecoration(
                          color: CupoColors.surfaceGlass,
                          border: const Border(
                            right: BorderSide(color: CupoColors.hairline),
                          ),
                          boxShadow: _railExpanded
                              ? [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.48),
                                    blurRadius: 28,
                                  ),
                                ]
                              : const [],
                        ),
                        child: SafeArea(
                          child: Column(
                            children: [
                              // Top Brand Mark
                              Padding(
                                padding:
                                    const EdgeInsets.fromLTRB(16, 20, 12, 22),
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: SingleChildScrollView(
                                    scrollDirection: Axis.horizontal,
                                    physics:
                                        const NeverScrollableScrollPhysics(),
                                    child: CupoBrandMark(
                                      logoSize: 34,
                                      showWordmark: _railExpanded,
                                      fontSize: 18,
                                    ),
                                  ),
                                ),
                              ),

                              // 6 Nav Destinations
                              Expanded(
                                child: ListView.separated(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                  ),
                                  itemCount: _destinations.length,
                                  separatorBuilder: (_, _) =>
                                      const SizedBox(height: 6),
                                  itemBuilder: (_, idx) {
                                    final dest = _destinations[idx];
                                    final selected = idx == _selectedIndex;
                                    return _RailNavTile(
                                      icon: selected
                                          ? dest.activeIcon
                                          : dest.icon,
                                      label: dest.label,
                                      selected: selected,
                                      expanded: _railExpanded,
                                      onTap: () => _selectTab(idx),
                                    );
                                  },
                                ),
                              ),

                              // Bottom quick site switcher
                              Padding(
                                padding:
                                    const EdgeInsets.fromLTRB(10, 8, 10, 14),
                                child: _RailNavTile(
                                  icon: Icons.swap_horiz_rounded,
                                  label: activeSiteName,
                                  selected: false,
                                  expanded: _railExpanded,
                                  accentIconColor: CupoColors.gold,
                                  onTap: _showSiteSwitcherDialog,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMobileLayout(Widget content) {
    final activeSiteName = widget.sourceManager.activeSite?.name ?? '导入站源';

    return Scaffold(
      backgroundColor: CupoColors.canvas,
      body: Column(
        children: [
          // Slim top cinema bar
          SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
              child: Row(
                children: [
                  const CupoBrandMark(logoSize: 28, fontSize: 17),
                  const Spacer(),
                  InkWell(
                    onTap: _showSiteSwitcherDialog,
                    borderRadius: BorderRadius.circular(20),
                    child: Container(
                      constraints: const BoxConstraints(maxWidth: 168),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: CupoColors.surface,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: CupoColors.hairline),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.swap_horiz_rounded,
                            size: 15,
                            color: CupoColors.gold,
                          ),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              activeSiteName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: CupoColors.textPrimary,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Expanded(child: content),
        ],
      ),
      bottomNavigationBar: ClipRect(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
          child: Container(
            decoration: const BoxDecoration(
              color: Color(0xE00E1017),
              border: Border(top: BorderSide(color: CupoColors.hairline)),
            ),
            child: SafeArea(
              top: false,
              child: SizedBox(
                height: 60,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: [
                    for (var i = 0; i < _destinations.length; i++)
                      _MobileBottomItem(
                        icon: i == _selectedIndex
                            ? _destinations[i].activeIcon
                            : _destinations[i].icon,
                        label: _destinations[i].label,
                        selected: i == _selectedIndex,
                        onTap: () => _selectTab(i),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RailNavTile extends StatefulWidget {
  const _RailNavTile({
    required this.icon,
    required this.label,
    required this.selected,
    required this.expanded,
    required this.onTap,
    this.accentIconColor,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final bool expanded;
  final VoidCallback onTap;
  final Color? accentIconColor;

  @override
  State<_RailNavTile> createState() => _RailNavTileState();
}

class _RailNavTileState extends State<_RailNavTile> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final showLabel = widget.expanded && constraints.maxWidth >= 110;
        return InkWell(
          onTap: widget.onTap,
          onFocusChange: (f) {
            if (_focused != f) setState(() => _focused = f);
          },
          borderRadius: BorderRadius.circular(12),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            height: 46,
            padding: EdgeInsets.symmetric(horizontal: showLabel ? 14 : 0),
            decoration: BoxDecoration(
              color: widget.selected
                  ? CupoColors.red.withValues(alpha: 0.18)
                  : (_focused
                      ? Colors.white.withValues(alpha: 0.08)
                      : Colors.transparent),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: _focused
                    ? Colors.white.withValues(alpha: 0.92)
                    : (widget.selected
                        ? CupoColors.red.withValues(alpha: 0.65)
                        : Colors.transparent),
                width: _focused ? 1.5 : 1.0,
              ),
            ),
            child: ClipRect(
              child: Row(
                mainAxisAlignment: showLabel
                    ? MainAxisAlignment.start
                    : MainAxisAlignment.center,
                children: [
                  Icon(
                    widget.icon,
                    size: 22,
                    color: widget.selected
                        ? CupoColors.red
                        : (widget.accentIconColor ?? CupoColors.textSecondary),
                  ),
                  if (showLabel) ...[
                    const SizedBox(width: 14),
                    Expanded(
                      child: Text(
                        widget.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: widget.selected
                              ? Colors.white
                              : CupoColors.textPrimary,
                          fontSize: 14,
                          fontWeight: widget.selected
                              ? FontWeight.w700
                              : FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _MobileBottomItem extends StatelessWidget {
  const _MobileBottomItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 22,
              color: selected ? CupoColors.red : CupoColors.textSecondary,
            ),
            const SizedBox(height: 3),
            Text(
              label,
              style: TextStyle(
                color: selected ? Colors.white : CupoColors.textSecondary,
                fontSize: 10.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
