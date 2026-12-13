import 'dart:async';
import 'dart:ui';

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/cloud/pan_resolver.dart';
import '../../core/history/play_record_matcher.dart';
import '../../core/models/playback_models.dart';
import '../../core/models/vod_item.dart';
import '../../core/sources/douban_discovery_engine.dart';
import '../../core/sources/source_manager.dart';
import '../../core/utils/title_cleaner.dart';
import '../pages/browse_page.dart';
import '../pages/detail_page.dart';
import '../pages/duanju_page.dart';
import '../pages/home_page.dart';
import '../pages/library_page.dart';
import '../pages/live_page.dart';
import '../pages/player_page.dart';
import '../pages/search_page.dart';
import '../pages/settings_page.dart';
import '../theme/kineo_theme.dart';
import '../widgets/tv_focusable.dart';

/// Ambient scope exposed by [KineoShell] so nested routes (such as
/// [PlayerPage]) can toggle immersive full-bleed fullscreen mode without
/// duplicating shell state.
class KineoShellScope extends InheritedWidget {
  const KineoShellScope({
    super.key,
    required this.setPlayerImmersive,
    this.isShellRouteCurrent,
    required super.child,
  });

  final ValueChanged<bool> setPlayerImmersive;
  final bool Function()? isShellRouteCurrent;

  static KineoShellScope? maybeOf(BuildContext context) {
    return context.getInheritedWidgetOfExactType<KineoShellScope>();
  }

  @override
  bool updateShouldNotify(KineoShellScope oldWidget) => false;
}

class _KineoShellTabsScope extends InheritedWidget {
  const _KineoShellTabsScope({
    required this.childBody,
    required super.child,
  });

  final Widget childBody;

  @override
  bool updateShouldNotify(_KineoShellTabsScope oldWidget) =>
      oldWidget.childBody != childBody;
}

class _ShellPageRouteObserver extends NavigatorObserver {
  _ShellPageRouteObserver({
    required this.onCoveredChanged,
    required this.onReturnToRoot,
  });

  final ValueChanged<bool> onCoveredChanged;
  final VoidCallback onReturnToRoot;
  int _pageDepth = 0;
  final Map<PageRoute<dynamic>, AnimationStatusListener> _routeListeners = {};

  int get pageDepth => _pageDepth;

  void dispose() {
    for (final entry in _routeListeners.entries) {
      entry.key.animation?.removeStatusListener(entry.value);
    }
    _routeListeners.clear();
  }

  void _detachRoute(Route<dynamic> route) {
    if (route is! PageRoute<dynamic>) return;
    final listener = _routeListeners.remove(route);
    if (listener != null) {
      route.animation?.removeStatusListener(listener);
    }
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null && route is PageRoute<dynamic>) {
      _pageDepth++;
      final anim = route.animation;
      if (anim == null || anim.isCompleted) {
        onCoveredChanged(true);
      } else {
        void listener(AnimationStatus status) {
          if (status == AnimationStatus.completed) {
            _detachRoute(route);
            if (_pageDepth > 0) {
              onCoveredChanged(true);
            }
          } else if (status == AnimationStatus.dismissed) {
            _detachRoute(route);
          }
        }

        _routeListeners[route] = listener;
        anim.addStatusListener(listener);
      }
    }
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null && route is PageRoute<dynamic>) {
      _detachRoute(route);
      if (_pageDepth > 0) {
        _pageDepth--;
      }
      if (_pageDepth == 0) {
        onCoveredChanged(false);
        onReturnToRoot();
      }
    }
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null && route is PageRoute<dynamic>) {
      _detachRoute(route);
      if (_pageDepth > 0) {
        _pageDepth--;
      }
      if (_pageDepth == 0) {
        onCoveredChanged(false);
        onReturnToRoot();
      }
    }
  }
}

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
/// - Widescreen (`width >= 840`: macOS / Windows / Android TV): strictly
///   isolated dual-`FocusScopeNode` architecture (`_railScopeNode` vs
///   `_contentScopeNode`), explicit D-Pad left-edge rail reveal, 120ms
///   debounced focus-to-switch navigation, mouse hover expansion, and 4-layer
///   Android TV / desktop back-button state machine.
/// - Mobile (`width < 840`: iPhone / Android phone): slim cinema top bar with
///   quick site capsule + frosted bottom bar with `SafeArea`.
class KineoShell extends StatefulWidget {
  const KineoShell({
    super.key,
    required this.sourceManager,
    @visibleForTesting this.debugDisableNativePlayer = false,
  });

  final SourceManager sourceManager;
  final bool debugDisableNativePlayer;

  @override
  State<KineoShell> createState() => _KineoShellState();
}

class _KineoShellState extends State<KineoShell> {
  static const int _homeTabIndex = 0;
  static const int _browseTabIndex = 1;
  static const int _duanjuTabIndex = 2;
  static const int _searchTabIndex = 3;
  static const int _libraryTabIndex = 4;
  static const int _liveTabIndex = 5;
  static const int _settingsTabIndex = 6;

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
      label: '短剧',
      icon: Icons.bolt_outlined,
      activeIcon: Icons.bolt_rounded,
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

  static const Duration _railAutoSwitchDelay = Duration(milliseconds: 120);

  final FocusScopeNode _railScopeNode =
      FocusScopeNode(debugLabel: 'KineoRailScope');
  final FocusScopeNode _contentScopeNode =
      FocusScopeNode(debugLabel: 'KineoContentScope');
  late final List<FocusNode> _railItemNodes = List<FocusNode>.generate(
    _destinations.length,
    (i) => FocusNode(debugLabel: 'KineoRailTab_$i'),
  );
  final FocusNode _themeToggleNode =
      FocusNode(debugLabel: 'KineoRailThemeToggle');
  final FocusNode _siteSwitchNode =
      FocusNode(debugLabel: 'KineoRailSiteSwitch');

  final GlobalKey<BrowsePageState> _browsePageKey =
      GlobalKey<BrowsePageState>();
  final GlobalKey<NavigatorState> _contentNavigatorKey =
      GlobalKey<NavigatorState>(debugLabel: 'KineoContentNavigator');
  final ValueNotifier<bool> _nestedCoveredNotifier = ValueNotifier<bool>(false);
  late final _ShellPageRouteObserver _contentRouteObserver =
      _ShellPageRouteObserver(
    onCoveredChanged: _setNestedCovered,
    onReturnToRoot: _handleReturnToRoot,
  );
  int get _nestedPageDepth => _contentRouteObserver.pageDepth;
  bool _isPlayerImmersive = false;
  int _selectedIndex = _homeTabIndex;
  final Set<int> _visitedTabs = <int>{_homeTabIndex};
  int? _searchReturnTab;
  bool _railHovered = false;
  bool _railFocused = false;
  bool _railCollapseBlurActive = false;
  Route<void>? _activePlayerRoute;
  ModalRoute<dynamic>? _shellModalRoute;
  String? _pendingSearchQuery;
  int _searchQueryNonce = 0;
  String _lastActiveSiteSig = '';

  Timer? _tabFocusTimer;
  Timer? _exitPromptTimer;
  FocusNode? _lastContentFocusNode;
  int _railOpenedFromTab = _homeTabIndex;
  bool _backHandledThisFrame = false;
  bool _exitArmed = false;
  bool _initialContentFocused = false;

  bool get _railExpanded => _railHovered || _railFocused;
  bool get _railBlurActive => _railExpanded || _railCollapseBlurActive;
  bool get _railFocusable => _railFocused || _railHovered;

  void _updateRailExpansion({bool? hovered, bool? focused}) {
    final wasExpanded = _railExpanded;
    if (hovered != null) _railHovered = hovered;
    if (focused != null) _railFocused = focused;
    final nowExpanded = _railExpanded;
    if (nowExpanded) {
      _railCollapseBlurActive = true;
    } else if (wasExpanded && !nowExpanded) {
      _railCollapseBlurActive = true;
    }
    _syncRailFocusLock();
  }

  List<FocusNode> get _railOrderNodes => [
        ..._railItemNodes,
        _themeToggleNode,
        _siteSwitchNode,
      ];

  @override
  void initState() {
    super.initState();
    KineoFocusNavigationTracker.ensureInitialized();
    _lastActiveSiteSig = _computeActiveSiteSig();
    _syncRailFocusLock();
    widget.sourceManager.addListener(_onManagerChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _focusContentFirst();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _shellModalRoute = ModalRoute.of(context);
  }

  String _computeActiveSiteSig() {
    final active = widget.sourceManager.activeSite;
    return '${active?.key ?? ''}|${active?.name ?? ''}';
  }

  void _syncRailFocusLock() {
    final enabled = _railFocusable;
    _railScopeNode.canRequestFocus = enabled;
    _railScopeNode.skipTraversal = !enabled;
    _railScopeNode.descendantsAreFocusable = enabled;
    _railScopeNode.descendantsAreTraversable = enabled;
    for (final n in _railOrderNodes) {
      n.canRequestFocus = enabled;
      n.skipTraversal = !enabled;
    }
  }

  @override
  void dispose() {
    _tabFocusTimer?.cancel();
    _exitPromptTimer?.cancel();
    _contentRouteObserver.dispose();
    _nestedCoveredNotifier.dispose();
    widget.sourceManager.removeListener(_onManagerChanged);
    for (final node in _railItemNodes) {
      node.dispose();
    }
    _themeToggleNode.dispose();
    _siteSwitchNode.dispose();
    _railScopeNode.dispose();
    _contentScopeNode.dispose();
    super.dispose();
  }

  void _setNestedCovered(bool covered) {
    if (!mounted || _nestedCoveredNotifier.value == covered) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _nestedCoveredNotifier.value != covered) {
          _nestedCoveredNotifier.value = covered;
        }
      });
    } else {
      _nestedCoveredNotifier.value = covered;
    }
  }

  void _handleReturnToRoot() {
    if (!mounted || !_isPlayerImmersive) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _nestedPageDepth > 0 || !_isPlayerImmersive) return;
      setState(() => _isPlayerImmersive = false);
    });
  }

  void _setPlayerImmersive(bool immersive) {
    if (!mounted) return;
    if (_isPlayerImmersive == immersive) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _isPlayerImmersive == immersive) return;
      setState(() {
        _isPlayerImmersive = immersive;
        if (immersive) {
          _railHovered = false;
          _railFocused = false;
          _railCollapseBlurActive = false;
          _syncRailFocusLock();
        }
      });
    });
  }

  void _popNestedPagesToRoot() {
    final nav = _contentNavigatorKey.currentState;
    if (nav != null && nav.canPop()) {
      nav.popUntil((route) => route.isFirst);
    }
    if (_isPlayerImmersive) {
      _isPlayerImmersive = false;
    }
  }

  void _onManagerChanged() {
    if (!mounted) return;
    final nextSig = _computeActiveSiteSig();
    if (nextSig != _lastActiveSiteSig) {
      _lastActiveSiteSig = nextSig;
      setState(() {});
    }
    // During cold boot, HomePage initially renders only a loading spinner while
    // loadHome() fetches Douban / site posters. Pull initial focus onto the
    // first content CTA only once on boot; never re-pull focus later while the
    // user is scrolled down browsing pages or inside a pushed detail/player page.
    if (!_railFocused && !_initialContentFocused && _nestedPageDepth == 0) {
      final primary = FocusManager.instance.primaryFocus;
      if (primary == null ||
          primary == _contentScopeNode ||
          !_isDescendantOf(primary, _contentScopeNode)) {
        _focusContentFirst();
      }
    }
  }

  bool _isDescendantOf(FocusNode? node, FocusNode ancestor) {
    var current = node;
    while (current != null) {
      if (current == ancestor) return true;
      current = current.parent;
    }
    return false;
  }

  EditableTextState? _focusedEditableTextState() {
    final primary = FocusManager.instance.primaryFocus;
    final ctx = primary?.context;
    if (ctx == null) return null;
    if (ctx is StatefulElement && ctx.state is EditableTextState) {
      return ctx.state as EditableTextState;
    }
    return ctx.findAncestorStateOfType<EditableTextState>();
  }

  bool _isTextInputFocused() => _focusedEditableTextState() != null;

  void _focusContentFirst({FocusNode? preferredNode}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _railFocused || _nestedPageDepth > 0) return;
      if (!KineoBreakpoints.isWide(context)) return;
      final route = ModalRoute.of(context);
      if (route != null && !route.isCurrent) return;

      if (preferredNode != null &&
          preferredNode.canRequestFocus &&
          !preferredNode.skipTraversal &&
          preferredNode.context != null &&
          _isDescendantOf(preferredNode, _contentScopeNode)) {
        preferredNode.requestFocus();
        return;
      }

      final candidates = _contentScopeNode.traversalDescendants.where(
        (node) =>
            node is! FocusScopeNode &&
            node.canRequestFocus &&
            !node.skipTraversal &&
            node.context != null &&
            node.rect.width > 0 &&
            node.rect.height > 0,
      );
      if (candidates.isNotEmpty) {
        final ordered = ReadingOrderTraversalPolicy()
            .sortDescendants(candidates, _contentScopeNode);
        if (ordered.isNotEmpty) {
          _initialContentFocused = true;
          ordered.first.requestFocus();
          return;
        }
      }
      _contentScopeNode.requestFocus();
    });
  }

  void _openRailFromRemote() {
    if (!mounted) return;
    _tabFocusTimer?.cancel();
    final primary = FocusManager.instance.primaryFocus;
    if (primary != null &&
        primary != _contentScopeNode &&
        _isDescendantOf(primary, _contentScopeNode)) {
      _lastContentFocusNode = primary;
    } else {
      _lastContentFocusNode = null;
    }
    _railOpenedFromTab = _selectedIndex;

    if (!_railFocused) {
      setState(() {
        _updateRailExpansion(focused: true);
      });
    } else {
      _syncRailFocusLock();
    }

    final targetIndex = _selectedIndex.clamp(0, _railItemNodes.length - 1);
    _railItemNodes[targetIndex].requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_railFocused) return;
      _syncRailFocusLock();
      if (!_railItemNodes[targetIndex].hasFocus) {
        _railItemNodes[targetIndex].requestFocus();
      }
    });
  }

  void _closeRailToContent({bool preferPreviousFocus = true}) {
    _tabFocusTimer?.cancel();
    final sameTab = _selectedIndex == _railOpenedFromTab;
    final restoreNode =
        preferPreviousFocus && sameTab ? _lastContentFocusNode : null;

    if (_railFocused) {
      setState(() {
        _updateRailExpansion(focused: false);
      });
    } else {
      _syncRailFocusLock();
    }
    if (_railScopeNode.hasFocus) {
      _railScopeNode.unfocus();
    }
    _focusContentFirst(preferredNode: restoreNode);
  }

  void _scheduleTabAutoSwitch(int index) {
    if (!_railFocused || _nestedPageDepth > 0) return;
    _tabFocusTimer?.cancel();
    if (index == _selectedIndex) return;
    _tabFocusTimer = Timer(_railAutoSwitchDelay, () {
      if (!mounted || !_railFocused || _nestedPageDepth > 0) return;
      if (_railItemNodes[index].hasFocus && _selectedIndex != index) {
        setState(() {
          _selectedIndex = index;
          if (index != _searchTabIndex) _searchReturnTab = null;
        });
      }
    });
  }

  void _selectTab(
    int index, {
    bool closeRail = false,
    bool focusContent = false,
  }) {
    _tabFocusTimer?.cancel();
    final hadNested = _nestedPageDepth > 0 ||
        (_contentNavigatorKey.currentState?.canPop() ?? false);
    if (hadNested) {
      _popNestedPagesToRoot();
    }
    final changed = _selectedIndex != index || hadNested;
    setState(() {
      _selectedIndex = index;
      _isPlayerImmersive = false;
      if (index != _searchTabIndex) _searchReturnTab = null;
      if (closeRail) {
        _updateRailExpansion(focused: false);
      }
    });
    if (closeRail && _railScopeNode.hasFocus) {
      _railScopeNode.unfocus();
    }
    if (focusContent || closeRail || (changed && !_railFocused)) {
      _focusContentFirst();
    }
  }

  void _searchTitle(String query, {int? returnTab}) {
    _tabFocusTimer?.cancel();
    _popNestedPagesToRoot();
    setState(() {
      _pendingSearchQuery = query;
      _searchQueryNonce++;
      _isPlayerImmersive = false;
      if (returnTab != null && returnTab != _searchTabIndex) {
        _searchReturnTab = returnTab;
      }
      _selectedIndex = _searchTabIndex;
      _updateRailExpansion(focused: false);
    });
    _focusContentFirst();
  }

  KeyEventResult _handleContentKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey != LogicalKeyboardKey.arrowLeft) {
      return KeyEventResult.ignored;
    }

    // Do not hijack left arrow while editing text inside a TextField unless
    // the field is empty and cursor is already at index 0.
    final editable = _focusedEditableTextState();
    if (editable != null) {
      final value = editable.textEditingValue;
      if (value.text.isNotEmpty) {
        return KeyEventResult.ignored;
      }
    }

    final primary = FocusManager.instance.primaryFocus;
    if (primary != null &&
        primary is! FocusScopeNode &&
        primary != _contentScopeNode &&
        _isDescendantOf(primary, _contentScopeNode)) {
      final moved = primary.focusInDirection(TraversalDirection.left);
      if (moved) {
        return KeyEventResult.handled;
      }
    }

    _openRailFromRemote();
    return KeyEventResult.handled;
  }

  KeyEventResult _handleRailKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;

    if (key == LogicalKeyboardKey.arrowRight) {
      _closeRailToContent();
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.arrowLeft) {
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowUp) {
      final ordered = _railOrderNodes;
      final primary = FocusManager.instance.primaryFocus;
      var currentIdx = ordered.indexWhere((n) => n == primary || n.hasFocus);
      if (currentIdx == -1) {
        currentIdx = _selectedIndex.clamp(0, _railItemNodes.length - 1);
      }
      final nextIdx = key == LogicalKeyboardKey.arrowDown
          ? (currentIdx + 1).clamp(0, ordered.length - 1)
          : (currentIdx - 1).clamp(0, ordered.length - 1);
      ordered[nextIdx].requestFocus();
      return KeyEventResult.handled;
    }

    if (isTvActivateKey(key)) {
      final primary = FocusManager.instance.primaryFocus;
      if (primary == _themeToggleNode || _themeToggleNode.hasFocus) {
        _tabFocusTimer?.cancel();
        _toggleThemeMode();
        return KeyEventResult.handled;
      }
      if (primary == _siteSwitchNode || _siteSwitchNode.hasFocus) {
        _tabFocusTimer?.cancel();
        if (_railFocused) {
          setState(() {
            _updateRailExpansion(focused: false);
          });
        }
        _showSiteSwitcherDialog();
        return KeyEventResult.handled;
      }
      final tabIdx =
          _railItemNodes.indexWhere((n) => n == primary || n.hasFocus);
      if (tabIdx != -1) {
        _selectTab(tabIdx, closeRail: true, focusContent: true);
        return KeyEventResult.handled;
      }
    }

    return KeyEventResult.ignored;
  }

  KeyEventResult _handleShellKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;

    // Desktop quick search shortcut: Cmd/Ctrl + K
    if (key == LogicalKeyboardKey.keyK &&
        (HardwareKeyboard.instance.isMetaPressed ||
            HardwareKeyboard.instance.isControlPressed)) {
      _selectTab(_searchTabIndex, closeRail: true, focusContent: true);
      return KeyEventResult.handled;
    }

    // On Android / Android TV, hardware KEYCODE_BACK (LogicalKeyboardKey.goBack)
    // natively dispatches Navigator.didPopRoute -> PopScope on key-up. Handling
    // goBack here on key-down would double-fire or collide with child route pops.
    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.browserBack) {
      final route = ModalRoute.of(context);
      if (route != null && !route.isCurrent) {
        return KeyEventResult.ignored;
      }
      if (_isTextInputFocused()) {
        return KeyEventResult.ignored;
      }
      if (_nestedPageDepth > 0 &&
          (_contentNavigatorKey.currentState?.canPop() ?? false)) {
        _contentNavigatorKey.currentState?.maybePop();
        return KeyEventResult.handled;
      }
      _handleBackAction();
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  void _handleBackAction() {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    if (_isTextInputFocused()) return;

    // Guard against same-frame duplicate dispatch (hardware key + popRoute).
    if (_backHandledThisFrame) return;
    _backHandledThisFrame = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _backHandledThisFrame = false;
    });

    // Layer 3: Expanded rail collapses cleanly back into content.
    if (_railFocused) {
      _closeRailToContent();
      return;
    }

    // Nested DetailPage / PlayerPage route inside shell handles Back first.
    if (_nestedPageDepth > 0 &&
        (_contentNavigatorKey.currentState?.canPop() ?? false)) {
      _contentNavigatorKey.currentState?.maybePop();
      return;
    }

    // Layer 1.5: In BrowsePage with filter drawer open, Back closes drawer & focuses poster #1.
    if (_selectedIndex == _browseTabIndex &&
        (_browsePageKey.currentState?.handleBackPressed() ?? false)) {
      return;
    }

    // Layer 2: Douban-triggered SearchPage returns to its origin tab (Home/Browse).
    if (_selectedIndex == _searchTabIndex && _searchReturnTab != null) {
      final targetTab = _searchReturnTab!;
      setState(() {
        _searchReturnTab = null;
        _selectedIndex = targetTab;
      });
      _focusContentFirst();
      return;
    }

    // Layer 4a: Non-Home primary tab returns to Home with rail collapsed.
    if (_selectedIndex != _homeTabIndex) {
      setState(() {
        _searchReturnTab = null;
        _selectedIndex = _homeTabIndex;
      });
      _focusContentFirst();
      return;
    }

    // Layer 4b: On Home with rail collapsed -> double-press within 2s to exit.
    if (_exitArmed) {
      _exitPromptTimer?.cancel();
      _exitArmed = false;
      SystemNavigator.pop();
      return;
    }
    _exitArmed = true;
    _exitPromptTimer?.cancel();
    _exitPromptTimer = Timer(const Duration(seconds: 2), () {
      _exitArmed = false;
    });
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      const SnackBar(
        content: Text('再按一次返回键退出 Kineo'),
        duration: Duration(seconds: 2),
      ),
    );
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
                _selectTab(_settingsTabIndex, closeRail: true, focusContent: true);
              },
              icon: const Icon(Icons.settings_rounded, size: 17),
              label: const Text('前往设置导入站源'),
            ),
          ],
        ),
      );
      if (mounted) _focusContentFirst();
      return;
    }

    final cleanTitle = TitleCleaner.cleanTitle(item.title);
    final originTab = _selectedIndex;
    _searchTitle(
      cleanTitle.isNotEmpty ? cleanTitle : item.title,
      returnTab: originTab,
    );
  }

  Future<void> _openDetail(VodItem item) async {
    if (DoubanDiscoveryEngine.isDoubanSiteKey(item.siteKey)) {
      await _handleDoubanDiscoveryTap(item);
      return;
    }
    final originTab = _selectedIndex;
    final nav = _contentNavigatorKey.currentState ?? Navigator.of(context);
    await nav.push(
      MaterialPageRoute<void>(
        builder: (_) => DetailPage(
          sourceManager: widget.sourceManager,
          initialItem: item,
          onSearchSameTitle: (q) => _searchTitle(q, returnTab: originTab),
          onOpenCloudSettings: () =>
              _selectTab(_settingsTabIndex, closeRail: true, focusContent: true),
        ),
      ),
    );
    if (mounted) {
      setState(() => _railFocused = false);
      _focusContentFirst();
    }
  }

  Future<void> _pushVodPlayer({
    required VodItem vod,
    int initialRouteIndex = 0,
    int initialEpisodeIndex = 0,
    int initialPositionMs = 0,
    WatchHistoryItem? resumeHistory,
    Future<VodItem> Function()? vodLoader,
    bool isShortDrama = false,
    List<VodItem> shortDramaQueue = const [],
    int initialShortDramaQueueIndex = 0,
  }) async {
    if (!mounted) return;
    // Only deduplicate rapid double-taps while a PlayerPage is already the
    // active top route; as soon as a pop starts `route.isCurrent` turns false
    // synchronously so the very next click always responds immediately.
    if (_activePlayerRoute != null && _activePlayerRoute!.isCurrent) {
      return;
    }
    final originTab = _selectedIndex;
    final nav = _contentNavigatorKey.currentState ?? Navigator.of(context);
    final route = MaterialPageRoute<void>(
      builder: (_) => PlayerPage.vod(
        sourceManager: widget.sourceManager,
        vod: vod,
        initialRouteIndex: initialRouteIndex,
        initialEpisodeIndex: initialEpisodeIndex,
        initialPositionMs: initialPositionMs,
        resumeHistory: resumeHistory,
        vodLoader: vodLoader,
        isShortDrama: isShortDrama,
        shortDramaQueue: shortDramaQueue,
        initialShortDramaQueueIndex: initialShortDramaQueueIndex,
        debugDisableNativePlayer: widget.debugDisableNativePlayer,
        onOpenCloudSettings: () =>
            _selectTab(_settingsTabIndex, closeRail: true, focusContent: true),
        onSearchTitle: (q) => _searchTitle(q, returnTab: originTab),
      ),
    );
    _activePlayerRoute = route;
    try {
      await nav.push(route);
    } finally {
      if (identical(_activePlayerRoute, route)) {
        _activePlayerRoute = null;
      }
    }
    if (mounted && _nestedPageDepth == 0) {
      if (_railFocused || _isPlayerImmersive) {
        setState(() {
          _railFocused = false;
          _isPlayerImmersive = false;
        });
      }
      _focusContentFirst();
    }
  }

  Future<void> _playItemDirect(
    VodItem item, {
    bool isShortDrama = false,
    List<VodItem> shortDramaQueue = const [],
    int initialShortDramaQueueIndex = 0,
  }) async {
    if (DoubanDiscoveryEngine.isDoubanSiteKey(item.siteKey)) {
      await _handleDoubanDiscoveryTap(item);
      return;
    }
    final storage = widget.sourceManager.storage;
    final history =
        storage.isInitialized ? storage.findWatchHistoryForVod(item) : null;
    final effectiveShortDrama = isShortDrama || (history?.isShortDrama ?? false);
    if (item.playSources.isNotEmpty) {
      final synced = history != null
          ? PlayRecordMatcher.resolveSyncedResume(history, item)
          : null;
      await _pushVodPlayer(
        vod: item,
        initialRouteIndex: synced?.routeIndex ?? 0,
        initialEpisodeIndex: synced?.episodeIndex ?? 0,
        initialPositionMs: synced?.positionMs ?? 0,
        resumeHistory: history,
        isShortDrama: effectiveShortDrama,
        shortDramaQueue: shortDramaQueue,
        initialShortDramaQueueIndex: initialShortDramaQueueIndex,
      );
      return;
    }

    await _pushVodPlayer(
      vod: item,
      initialRouteIndex: history?.routeIndex ?? 0,
      initialEpisodeIndex: history?.episodeIndex ?? 0,
      initialPositionMs: history?.positionMs ?? 0,
      resumeHistory: history,
      isShortDrama: effectiveShortDrama,
      shortDramaQueue: shortDramaQueue,
      initialShortDramaQueueIndex: initialShortDramaQueueIndex,
      vodLoader: () => widget.sourceManager.loadDetail(
        item,
        expandPanShares: true,
      ),
    );
  }

  Future<void> _playShortDramaQueue(
    List<VodItem> queue,
    int initialIndex,
  ) async {
    if (queue.isEmpty) return;
    final safeIdx = initialIndex.clamp(0, queue.length - 1);
    await _playItemDirect(
      queue[safeIdx],
      isShortDrama: true,
      shortDramaQueue: queue,
      initialShortDramaQueueIndex: safeIdx,
    );
  }

  Future<VodItem> _resolveVodForHistory(WatchHistoryItem history) async {
    // Direct cloud-drive / PanSou history record: reconstruct playable share VodItem
    if (history.shareUrl.isNotEmpty &&
        (history.siteKey == 'pansou' ||
            history.siteKey.startsWith('pansou:') ||
            PanResolver.isPanUrl(history.shareUrl))) {
      final provider = history.panProvider.isNotEmpty
          ? history.panProvider
          : (PanResolver.detectProvider(history.shareUrl)?.id ?? '');
      if (provider.isNotEmpty) {
        final shareEp = PlayEpisode(
          name: history.episodeName.isNotEmpty
              ? history.episodeName
              : history.title,
          url: history.shareUrl,
          passcode: history.passcode,
          panProvider: provider,
        );
        final baseRouteName =
            PanResolver.detectProvider(history.shareUrl)?.displayName ??
                (history.routeName.isNotEmpty ? history.routeName : '网盘资源');
        List<PlaySource> playSources = [
          PlaySource(
            name: history.routeName.isNotEmpty
                ? history.routeName
                : baseRouteName,
            episodes: [shareEp],
          ),
        ];
        try {
          final expanded = await widget.sourceManager.panResolver
              .expandShareEpisodes(shareEp);
          if (expanded.isNotEmpty) {
            final grouped = PanResolver.groupEpisodesByVersion(
              expanded,
              baseSourceName: baseRouteName,
            );
            if (grouped.isNotEmpty) {
              playSources = grouped;
            }
          }
        } catch (_) {
          // Keep unexpanded share link so PlayerPage surfaces clear error/auth prompt.
        }
        return VodItem(
          id: history.vodId,
          siteKey: history.siteKey,
          siteName: history.siteName,
          title: history.title,
          posterUrl: history.posterUrl,
          year: history.year,
          playSources: playSources,
        );
      }
    }

    final stub = VodItem(
      id: history.vodId,
      siteKey: history.siteKey,
      siteName: history.siteName,
      title: history.title,
      posterUrl: history.posterUrl,
      year: history.year,
    );
    return widget.sourceManager.loadDetail(
      stub,
      expandPanShares: true,
    );
  }

  Future<void> _resumeHistory(WatchHistoryItem history) async {
    final initialVod = VodItem(
      id: history.vodId,
      siteKey: history.siteKey,
      siteName: history.siteName,
      title: history.title,
      posterUrl: history.posterUrl,
      year: history.year,
    );
    await _pushVodPlayer(
      vod: initialVod,
      initialRouteIndex: history.routeIndex,
      initialEpisodeIndex: history.episodeIndex,
      initialPositionMs: history.positionMs,
      resumeHistory: history,
      isShortDrama: history.isShortDrama,
      vodLoader: () => _resolveVodForHistory(history),
    );
  }

  void _toggleThemeMode() {
    final isCurrentlyDark = context.kineo.isDark;
    unawaited(
      widget.sourceManager.toggleDarkLight(isCurrentlyDark: isCurrentlyDark),
    );
  }

  void _openBrowseTab() {
    _selectTab(_browseTabIndex, closeRail: true, focusContent: true);
  }

  void _openDuanjuTab() {
    _selectTab(_duanjuTabIndex, closeRail: true, focusContent: true);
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
              return KineoFocusableBox(
                autofocus: isCurrent,
                onTap: () {
                  Navigator.of(ctx).pop();
                  widget.sourceManager.setActiveSite(s.key);
                },
                builder: (tileCtx, focused, hovered) {
                  final p = tileCtx.kineo;
                  return Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: isCurrent
                          ? p.red.withValues(alpha: p.isDark ? 0.18 : 0.10)
                          : (focused || hovered
                              ? p.surfaceElevated
                              : p.surface),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: focused
                            ? p.focusBorder
                            : (isCurrent ? p.red : p.hairline),
                        width: focused ? 2.0 : 1.0,
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          isDouban
                              ? Icons.local_fire_department_rounded
                              : (s.isPanSite
                                  ? Icons.cloud_done_rounded
                                  : Icons.dns_outlined),
                          color: isDouban
                              ? p.red
                              : (s.isPanSite ? p.gold : p.textSecondary),
                          size: 19,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                s.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: isCurrent
                                      ? (p.isDark ? Colors.white : p.red)
                                      : (focused
                                          ? p.textEmphasis
                                          : p.textPrimary),
                                  fontSize: 13.5,
                                  fontWeight: isCurrent || focused
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                ),
                              ),
                              if (!isDouban)
                                Text(
                                  s.type.name,
                                  style: TextStyle(
                                    color: p.textMuted,
                                    fontSize: 11,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        if (isCurrent)
                          Icon(
                            Icons.check_rounded,
                            color: p.red,
                            size: 19,
                          ),
                      ],
                    ),
                  );
                },
              );
            },
          ),
        ),
        actions: [
          TextButton.icon(
            onPressed: () {
              Navigator.of(ctx).pop();
              _openDuanjuTab();
            },
            icon: const Icon(Icons.bolt_rounded, size: 16),
            label: const Text('短剧专区'),
          ),
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              _selectTab(_settingsTabIndex, closeRail: true, focusContent: true);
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
    if (mounted) {
      setState(() => _railFocused = false);
      _focusContentFirst();
    }
  }

  Widget _buildTabPage(int index) {
    return switch (index) {
      _homeTabIndex => HomePage(
          sourceManager: widget.sourceManager,
          onOpenDetail: _openDetail,
          onPlayItem: _playItemDirect,
          onResumeHistory: _resumeHistory,
          onGoSettings: () =>
              _selectTab(_settingsTabIndex, closeRail: true, focusContent: true),
          onOpenBrowse: _openBrowseTab,
          onOpenDuanju: _openDuanjuTab,
          onPlayShortDrama: (item) => _playItemDirect(item, isShortDrama: true),
          onPlayShortDramaQueue: _playShortDramaQueue,
        ),
      _browseTabIndex => BrowsePage(
          key: _browsePageKey,
          sourceManager: widget.sourceManager,
          onOpenDetail: _openDetail,
        ),
      _duanjuTabIndex => DuanjuPage(
          sourceManager: widget.sourceManager,
          onOpenDetail: _openDetail,
          onPlayShortDrama: (item) => _playItemDirect(item, isShortDrama: true),
          onPlayShortDramaQueue: _playShortDramaQueue,
          onGoSettings: () =>
              _selectTab(_settingsTabIndex, closeRail: true, focusContent: true),
        ),
      _searchTabIndex => SearchPage(
          sourceManager: widget.sourceManager,
          onOpenDetail: _openDetail,
          onPlayVod: _playItemDirect,
          onOpenSettings: () =>
              _selectTab(_settingsTabIndex, closeRail: true, focusContent: true),
          externalQuery: _pendingSearchQuery,
          externalQueryNonce: _searchQueryNonce,
        ),
      _libraryTabIndex => LibraryPage(
          sourceManager: widget.sourceManager,
          onResumeHistory: _resumeHistory,
          onOpenDetail: _openDetail,
        ),
      _liveTabIndex => LivePage(
          sourceManager: widget.sourceManager,
          onGoSettings: () =>
              _selectTab(_settingsTabIndex, closeRail: true, focusContent: true),
        ),
      _ => SettingsPage(
          sourceManager: widget.sourceManager,
        ),
    };
  }

  @override
  Widget build(BuildContext context) {
    _visitedTabs.add(_selectedIndex);
    final isWide = KineoBreakpoints.isWide(context);

    // Strictly isolate hidden IndexedStack tabs (and backgrounded tabs once a
    // nested DetailPage / PlayerPage route finishes covering them) without
    // rebuilding tab subtrees mid-transition.
    final pages = <Widget>[
      for (var i = 0; i < _destinations.length; i++)
        Builder(
          builder: (_) {
            final isTabSelected = i == _selectedIndex;
            final tabChild = Focus(
              canRequestFocus: false,
              skipTraversal: true,
              descendantsAreFocusable: isTabSelected,
              descendantsAreTraversable: isTabSelected,
              child: _visitedTabs.contains(i)
                  ? RepaintBoundary(child: _buildTabPage(i))
                  : const SizedBox.shrink(),
            );
            return ValueListenableBuilder<bool>(
              valueListenable: _nestedCoveredNotifier,
              child: tabChild,
              builder: (_, covered, child) {
                final isTabActive = isTabSelected && !covered;
                return TickerMode(
                  enabled: isTabActive,
                  child: ExcludeSemantics(
                    excluding: !isTabActive,
                    child: child!,
                  ),
                );
              },
            );
          },
        ),
    ];

    final bodyContent = IndexedStack(
      index: _selectedIndex,
      children: pages,
    );

    // On mobile, embed the top cinema bar & frosted bottom bar inside the root
    // `/` tab route so pushing DetailPage / PlayerPage covers the full viewport
    // smoothly with zero mid-transition Navigator resize or chrome pop-out.
    final rootRouteBody =
        isWide ? bodyContent : _buildMobileTabsScaffold(bodyContent);

    final nestedContent = _KineoShellTabsScope(
      childBody: rootRouteBody,
      child: Navigator(
        key: _contentNavigatorKey,
        observers: [_contentRouteObserver],
        onGenerateInitialRoutes: (_, _) => [
          MaterialPageRoute<void>(
            settings: const RouteSettings(name: '/'),
            builder: (ctx) => ctx
                .dependOnInheritedWidgetOfExactType<_KineoShellTabsScope>()!
                .childBody,
          ),
        ],
      ),
    );

    return KineoShellScope(
      setPlayerImmersive: _setPlayerImmersive,
      isShellRouteCurrent: () =>
          mounted && (_shellModalRoute?.isCurrent ?? true),
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          _handleBackAction();
        },
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: _handleShellKeyEvent,
          child: isWide
              ? _buildWideLayout(nestedContent)
              : _buildMobileLayout(nestedContent),
        ),
      ),
    );
  }

  Widget _buildWideLayout(Widget content) {
    final p = context.kineo;
    final activeSiteName = widget.sourceManager.activeSite?.name ?? '未选站源';
    final viewPadding = MediaQuery.paddingOf(context);
    final leftInset = viewPadding.left;
    final topInset = viewPadding.top;
    final bottomInset = viewPadding.bottom;
    const collapsedRailWidth = 72.0;
    const expandedRailWidth = 204.0;
    final showRail = !_isPlayerImmersive;

    return Scaffold(
      backgroundColor: p.canvas,
      body: Stack(
        children: [
          // Content offset by collapsed rail width + horizontal left SafeArea
          // so notched/foldable iOS landscape devices never crowd the rail.
          // Expands full-bleed (left: 0) when an embedded player enters
          // immersive theater/OS fullscreen.
          Positioned.fill(
            left: showRail ? (collapsedRailWidth + leftInset) : 0,
            child: MediaQuery.removePadding(
              context: context,
              removeLeft: showRail,
              child: FocusScope(
                node: _contentScopeNode,
                onKeyEvent: _handleContentKeyEvent,
                child: content,
              ),
            ),
          ),

          // Collapsible frosted-glass navigation rail (72px ⇄ 204px net icon/nav
          // area + leftInset) isolated in _railScopeNode and locked out of focus
          // traversal unless explicitly opened via left-edge D-Pad or hover.
          if (showRail)
            Positioned(
            top: 0,
            bottom: 0,
            left: 0,
            child: MouseRegion(
              onEnter: (_) => setState(() {
                _updateRailExpansion(hovered: true);
              }),
              onExit: (_) {
                setState(() {
                  _updateRailExpansion(hovered: false);
                });
                if (!_railFocused && _railScopeNode.hasFocus) {
                  _railScopeNode.unfocus();
                  if (KineoFocusNavigationTracker.isRecentDirectionalNavigation) {
                    _focusContentFirst();
                  }
                }
              },
              child: FocusScope(
                node: _railScopeNode,
                canRequestFocus: _railFocusable,
                skipTraversal: !_railFocusable,
                descendantsAreFocusable: _railFocusable,
                descendantsAreTraversable: _railFocusable,
                onKeyEvent: _handleRailKeyEvent,
                onFocusChange: (hasFocus) {
                  if (!hasFocus && _railFocused) {
                    _tabFocusTimer?.cancel();
                    setState(() {
                      _updateRailExpansion(focused: false);
                    });
                  }
                },
                child: RepaintBoundary(
                  child: ClipRect(
                    child: Stack(
                      children: [
                        // Only run GPU BackdropFilter blur when the rail is
                        // expanded/collapsing over content (> 72px); at rest
                        // (72px), content starts at 72px so behind the rail is
                        // solid p.canvas — skipping BackdropFilter saves a full
                        // GPU framebuffer readback + sigma-22 blur every frame!
                        if (_railBlurActive)
                          Positioned.fill(
                            child: BackdropFilter(
                              filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
                              child: const ColoredBox(
                                color: Colors.transparent,
                              ),
                            ),
                          ),
                        AnimatedContainer(
                          key: const ValueKey('kineo_wide_rail'),
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.easeOutCubic,
                          onEnd: () {
                            if (mounted &&
                                !_railExpanded &&
                                _railCollapseBlurActive) {
                              setState(() => _railCollapseBlurActive = false);
                            }
                          },
                          width: (_railExpanded
                                  ? expandedRailWidth
                                  : collapsedRailWidth) +
                              leftInset,
                          decoration: BoxDecoration(
                            color: _railBlurActive
                                ? p.surfaceGlass
                                : Color.alphaBlend(p.surfaceGlass, p.canvas),
                            border: Border(
                              right: BorderSide(color: p.hairline),
                            ),
                            boxShadow: _railExpanded
                                ? [
                                    BoxShadow(
                                      color: p.shadowColor,
                                      blurRadius: 28,
                                    ),
                                  ]
                                : const [],
                          ),
                      child: Padding(
                        padding: EdgeInsets.only(
                          left: leftInset,
                          top: topInset,
                          bottom: bottomInset,
                        ),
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
                                  child: KineoBrandMark(
                                    logoSize: 34,
                                    showWordmark: _railExpanded,
                                    fontSize: 18,
                                  ),
                                ),
                              ),
                            ),

                            // 7 Nav Destinations (focus-to-switch 120ms debounced)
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
                                    focusNode: _railItemNodes[idx],
                                    canRequestFocus: _railFocusable,
                                    skipTraversal: !_railFocusable,
                                    icon: selected
                                        ? dest.activeIcon
                                        : dest.icon,
                                    label: dest.label,
                                    selected: selected,
                                    expanded: _railExpanded,
                                    onFocusGained: () =>
                                        _scheduleTabAutoSwitch(idx),
                                    onTap: () => _selectTab(
                                      idx,
                                      closeRail: _railFocused,
                                      focusContent: _railFocused,
                                    ),
                                  );
                                },
                              ),
                            ),

                            // Bottom quick theme toggle + site switcher
                            Padding(
                              padding:
                                  const EdgeInsets.fromLTRB(10, 6, 10, 0),
                              child: _RailNavTile(
                                key: const ValueKey('rail_theme_toggle'),
                                focusNode: _themeToggleNode,
                                canRequestFocus: _railFocusable,
                                skipTraversal: !_railFocusable,
                                icon: p.isDark
                                    ? Icons.light_mode_outlined
                                    : Icons.dark_mode_outlined,
                                label: p.isDark ? '切换亮色' : '切换深色',
                                selected: false,
                                expanded: _railExpanded,
                                onFocusGained: () => _tabFocusTimer?.cancel(),
                                onTap: () {
                                  _tabFocusTimer?.cancel();
                                  _toggleThemeMode();
                                },
                              ),
                            ),
                            Padding(
                              padding:
                                  const EdgeInsets.fromLTRB(10, 6, 10, 14),
                              child: _RailNavTile(
                                focusNode: _siteSwitchNode,
                                canRequestFocus: _railFocusable,
                                skipTraversal: !_railFocusable,
                                icon: Icons.swap_horiz_rounded,
                                label: activeSiteName,
                                selected: false,
                                expanded: _railExpanded,
                                accentIconColor: p.gold,
                                onFocusGained: () => _tabFocusTimer?.cancel(),
                                onTap: () {
                                  _tabFocusTimer?.cancel();
                                  if (_railFocused) {
                                    setState(() {
                                      _updateRailExpansion(focused: false);
                                    });
                                  }
                                  _showSiteSwitcherDialog();
                                },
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
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMobileLayout(Widget content) {
    final p = context.kineo;
    return Scaffold(
      backgroundColor: p.canvas,
      body: content,
    );
  }

  Widget _buildMobileTabsScaffold(Widget bodyContent) {
    final p = context.kineo;
    final activeSiteName = widget.sourceManager.activeSite?.name ?? '导入站源';
    // Only Home and Browse keep the top cinema brand + site switcher bar;
    // Duanju / Search / Library / Live / Settings reclaim that vertical space.
    final showMobileTopBar =
        _selectedIndex == _homeTabIndex || _selectedIndex == _browseTabIndex;

    return Scaffold(
      backgroundColor: p.canvas,
      body: Column(
        children: [
          if (showMobileTopBar)
            SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
                child: Row(
                  children: [
                    const KineoBrandMark(logoSize: 28, fontSize: 17),
                    const Spacer(),
                    Tooltip(
                      message: p.isDark ? '切换亮色主题' : '切换深色主题',
                      child: InkWell(
                        key: const ValueKey('mobile_theme_toggle'),
                        onTap: _toggleThemeMode,
                        borderRadius: BorderRadius.circular(20),
                        child: Container(
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(
                            color: p.surface,
                            shape: BoxShape.circle,
                            border: Border.all(color: p.hairline),
                          ),
                          child: Icon(
                            p.isDark
                                ? Icons.light_mode_outlined
                                : Icons.dark_mode_outlined,
                            size: 16,
                            color: p.textSecondary,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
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
                          color: p.surface,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: p.hairline),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.swap_horiz_rounded,
                              size: 15,
                              color: p.gold,
                            ),
                            const SizedBox(width: 5),
                            Flexible(
                              child: Text(
                                activeSiteName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: p.textPrimary,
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
          Expanded(
            child: MediaQuery.removePadding(
              context: context,
              removeTop: showMobileTopBar,
              removeBottom: true,
              child: bodyContent,
            ),
          ),
        ],
      ),
      bottomNavigationBar: RepaintBoundary(
        child: Container(
          decoration: BoxDecoration(
            color: Color.alphaBlend(p.bottomBarGlass, p.canvas),
            border: Border(top: BorderSide(color: p.hairline)),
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
    );
  }
}

class _RailNavTile extends StatefulWidget {
  const _RailNavTile({
    super.key,
    required this.focusNode,
    required this.canRequestFocus,
    required this.skipTraversal,
    required this.icon,
    required this.label,
    required this.selected,
    required this.expanded,
    required this.onTap,
    this.onFocusGained,
    this.accentIconColor,
  });

  final FocusNode focusNode;
  final bool canRequestFocus;
  final bool skipTraversal;
  final IconData icon;
  final String label;
  final bool selected;
  final bool expanded;
  final VoidCallback onTap;
  final VoidCallback? onFocusGained;
  final Color? accentIconColor;

  @override
  State<_RailNavTile> createState() => _RailNavTileState();
}

class _RailNavTileState extends State<_RailNavTile> {
  bool _focused = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    return LayoutBuilder(
      builder: (context, constraints) {
        final showLabel = widget.expanded && constraints.maxWidth >= 110;
        return Focus(
          focusNode: widget.focusNode,
          canRequestFocus: widget.canRequestFocus,
          skipTraversal: widget.skipTraversal,
          onFocusChange: (f) {
            if (_focused != f) setState(() => _focused = f);
            if (f) widget.onFocusGained?.call();
          },
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) {
              if (!_hovered) setState(() => _hovered = true);
            },
            onExit: (_) {
              if (_hovered) setState(() => _hovered = false);
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onTap,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                height: 46,
                padding: EdgeInsets.symmetric(horizontal: showLabel ? 14 : 0),
                decoration: BoxDecoration(
                  color: widget.selected
                      ? p.red.withValues(alpha: p.isDark ? 0.22 : 0.12)
                      : (_focused || _hovered
                          ? p.hoverFill
                          : Colors.transparent),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: _focused
                        ? p.focusBorder
                        : (widget.selected
                            ? p.red.withValues(alpha: p.isDark ? 0.65 : 0.45)
                            : Colors.transparent),
                    width: _focused ? 2.0 : 1.0,
                  ),
                  boxShadow: _focused
                      ? [
                          BoxShadow(
                            color: p.focusGlow,
                            blurRadius: 10,
                          ),
                        ]
                      : const [],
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
                            ? p.red
                            : (_focused
                                ? p.textEmphasis
                                : (widget.accentIconColor ?? p.textSecondary)),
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
                                  ? (p.isDark ? Colors.white : p.red)
                                  : (_focused ? p.textEmphasis : p.textPrimary),
                              fontSize: 14,
                              fontWeight: widget.selected || _focused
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
    final p = context.kineo;
    return Expanded(
      child: InkWell(
        onTap: onTap,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 22,
              color: selected ? p.red : p.textSecondary,
            ),
            const SizedBox(height: 3),
            Text(
              label,
              style: TextStyle(
                color: selected
                    ? (p.isDark ? Colors.white : p.red)
                    : p.textSecondary,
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
