import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/kineo_theme.dart';

bool isTvActivateKey(LogicalKeyboardKey key) =>
    key == LogicalKeyboardKey.select ||
    key == LogicalKeyboardKey.enter ||
    key == LogicalKeyboardKey.numpadEnter ||
    key == LogicalKeyboardKey.space ||
    key == LogicalKeyboardKey.gameButtonA;

/// Tracks recent real directional-key / D-Pad navigation so focus changes from
/// window background->foreground switches, mouse exits, or Sliver recycling
/// never trigger `Scrollable.ensureVisible` or `autoSelectOnFocus` jumps.
abstract final class KineoFocusNavigationTracker {
  static const Duration activeWindow = Duration(milliseconds: 350);

  static bool _installed = false;
  static DateTime? _lastDirectionalAt;

  static bool _isDirectionalKey(LogicalKeyboardKey key) =>
      key == LogicalKeyboardKey.arrowUp ||
      key == LogicalKeyboardKey.arrowDown ||
      key == LogicalKeyboardKey.arrowLeft ||
      key == LogicalKeyboardKey.arrowRight ||
      key == LogicalKeyboardKey.tab ||
      key == LogicalKeyboardKey.pageUp ||
      key == LogicalKeyboardKey.pageDown;

  static void ensureInitialized() {
    if (_installed) return;
    _installed = true;
    HardwareKeyboard.instance.addHandler(_handleHardwareKey);
  }

  static bool _handleHardwareKey(KeyEvent event) {
    recordKeyEvent(event);
    return false;
  }

  static void recordKeyEvent(KeyEvent event) {
    if ((event is KeyDownEvent || event is KeyRepeatEvent) &&
        _isDirectionalKey(event.logicalKey)) {
      _lastDirectionalAt = DateTime.now();
    }
  }

  static void markDirectionalNavigation() {
    _lastDirectionalAt = DateTime.now();
  }

  static void reset() {
    _lastDirectionalAt = null;
  }

  static bool get isRecentDirectionalNavigation {
    final ts = _lastDirectionalAt;
    if (ts == null) return false;
    return DateTime.now().difference(ts) <= activeWindow;
  }

  /// Ensures [context] is visible inside enclosing vertical and/or horizontal
  /// scrollables without shoving already-visible horizontal items off to the
  /// left when moving right along category/filter strips.
  static void ensureTargetVisible(
    BuildContext context, {
    double verticalAlignment = 0.45,
    Duration duration = const Duration(milliseconds: 140),
  }) {
    final targetRo = context.findRenderObject();
    if (targetRo == null) return;

    final hScroll = Scrollable.maybeOf(context, axis: Axis.horizontal);
    if (hScroll != null && targetRo is RenderBox && targetRo.hasSize) {
      final vpRo = hScroll.context.findRenderObject();
      if (vpRo is RenderBox && vpRo.hasSize) {
        final topLeft = targetRo.localToGlobal(Offset.zero, ancestor: vpRo);
        final left = topLeft.dx;
        final right = left + targetRo.size.width;
        final vpWidth = vpRo.size.width;
        if (left < 8.0) {
          hScroll.position.ensureVisible(
            targetRo,
            alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
            duration: duration,
            curve: Curves.easeOutCubic,
          );
        } else if (right > vpWidth - 8.0) {
          hScroll.position.ensureVisible(
            targetRo,
            alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
            duration: duration,
            curve: Curves.easeOutCubic,
          );
        }
      }
    }

    final vScroll = Scrollable.maybeOf(context, axis: Axis.vertical);
    if (vScroll != null) {
      vScroll.position.ensureVisible(
        targetRo,
        alignment: verticalAlignment,
        duration: duration,
        curve: Curves.easeOutCubic,
      );
    }
  }
}

/// Unified TV/Desktop/Mobile focusable pill with crisp white D-Pad focus rim
/// and optional 120ms debounced focus-to-switch behavior (while keeping instant
/// tap/click/confirm responsiveness across mouse, touch, and TV remote).
class KineoFocusPill extends StatefulWidget {
  const KineoFocusPill({
    super.key,
    required this.label,
    required this.selected,
    required this.onSelect,
    this.autoSelectOnFocus = false,
    this.autoSelectDelay = const Duration(milliseconds: 120),
    this.showSelectedCheck = false,
    this.leading,
    this.trailing,
    this.focusNode,
    this.onFocusChange,
    this.onKeyEvent,
    this.padding = const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
    this.borderRadius = 12,
    this.fontSize = 13,
    this.selectedColor,
    this.backgroundColor,
  });

  final String label;
  final bool selected;
  final VoidCallback onSelect;
  final bool autoSelectOnFocus;
  final Duration autoSelectDelay;
  final bool showSelectedCheck;
  final Widget? leading;
  final Widget? trailing;
  final FocusNode? focusNode;
  final ValueChanged<bool>? onFocusChange;
  final KeyEventResult Function(FocusNode node, KeyEvent event)? onKeyEvent;
  final EdgeInsetsGeometry padding;
  final double borderRadius;
  final double fontSize;
  final Color? selectedColor;
  final Color? backgroundColor;

  @override
  State<KineoFocusPill> createState() => _KineoFocusPillState();
}

class _KineoFocusPillState extends State<KineoFocusPill> {
  Timer? _autoSelectTimer;
  bool _focused = false;
  bool _hovered = false;

  @override
  void initState() {
    super.initState();
    KineoFocusNavigationTracker.ensureInitialized();
  }

  @override
  void dispose() {
    _autoSelectTimer?.cancel();
    super.dispose();
  }

  void _activateNow() {
    _autoSelectTimer?.cancel();
    widget.onSelect();
  }

  void _handleFocusChange(bool focused) {
    if (_focused != focused) {
      setState(() => _focused = focused);
    }
    widget.onFocusChange?.call(focused);
    _autoSelectTimer?.cancel();
    if (!focused) return;

    // Only real keyboard/D-Pad navigation may auto-scroll or auto-select.
    // Window refocus, Sliver recycling, or mouse movement must preserve scroll.
    if (!KineoFocusNavigationTracker.isRecentDirectionalNavigation) {
      return;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_focused) return;
      KineoFocusNavigationTracker.ensureTargetVisible(
        context,
        verticalAlignment: 0.45,
        duration: const Duration(milliseconds: 140),
      );
    });

    if (widget.autoSelectOnFocus && !widget.selected) {
      _autoSelectTimer = Timer(widget.autoSelectDelay, () {
        if (!mounted || !_focused || widget.selected) return;
        widget.onSelect();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final effectiveSelectedColor = widget.selectedColor ?? p.red;
    final effectiveBgColor = widget.backgroundColor ?? p.surface;
    final hoverBgColor = p.isDark
        ? (effectiveBgColor == p.surfaceElevated
            ? p.surfaceHover
            : p.surfaceElevated)
        : p.surfaceHover;

    final bgColor = widget.selected
        ? effectiveSelectedColor
        : (_focused || _hovered ? hoverBgColor : effectiveBgColor);

    final borderColor = _focused
        ? p.focusBorder
        : (widget.selected
            ? (effectiveSelectedColor == p.secondarySelectedBg
                ? p.secondarySelectedBorder
                : effectiveSelectedColor)
            : (_hovered ? p.hairlineStrong : p.hairline));

    final selectedFg =
        ThemeData.estimateBrightnessForColor(effectiveSelectedColor) ==
                Brightness.dark
            ? Colors.white
            : p.textPrimary;
    final fgColor = widget.selected
        ? selectedFg
        : (_focused ? p.textEmphasis : p.textPrimary);

    return RepaintBoundary(
      child: Focus(
        focusNode: widget.focusNode,
        canRequestFocus: true,
        skipTraversal: false,
        onFocusChange: _handleFocusChange,
      onKeyEvent: (node, event) {
        KineoFocusNavigationTracker.recordKeyEvent(event);
        final customResult = widget.onKeyEvent?.call(node, event);
        if (customResult == KeyEventResult.handled) {
          return KeyEventResult.handled;
        }
        if (event is KeyDownEvent && isTvActivateKey(event.logicalKey)) {
          _activateNow();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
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
          onTap: _activateNow,
          child: AnimatedScale(
            scale: _focused ? 1.04 : 1.0,
            duration: const Duration(milliseconds: 140),
            curve: Curves.easeOutCubic,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              curve: Curves.easeOutCubic,
              padding: widget.padding,
              decoration: BoxDecoration(
                color: bgColor,
                borderRadius: BorderRadius.circular(widget.borderRadius),
                border: Border.all(
                  color: borderColor,
                  width: _focused ? (widget.selected ? 2.4 : 2.0) : 1.0,
                ),
                boxShadow: _focused
                    ? [
                        BoxShadow(
                          color: p.focusGlow,
                          blurRadius: 10,
                          spreadRadius: 0.5,
                        ),
                      ]
                    : const [],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.leading != null) ...[
                    widget.leading!,
                    const SizedBox(width: 6),
                  ] else if (widget.showSelectedCheck && widget.selected) ...[
                    Icon(
                      Icons.check_rounded,
                      size: 13,
                      color: selectedFg,
                    ),
                    const SizedBox(width: 4),
                  ],
                  Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: fgColor,
                      fontSize: widget.fontSize,
                      fontWeight: widget.selected || _focused
                          ? FontWeight.w700
                          : FontWeight.w600,
                    ),
                  ),
                  if (widget.trailing != null) ...[
                    const SizedBox(width: 6),
                    widget.trailing!,
                  ],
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

/// Single-FocusNode interactive container for TV D-Pad cards/tiles/buttons.
/// Avoids double focus stops (Focus + InkWell) and always activates on tap or
/// TV Select/Enter/GameButtonA.
class KineoFocusableBox extends StatefulWidget {
  const KineoFocusableBox({
    super.key,
    required this.onTap,
    required this.builder,
    this.focusNode,
    this.autofocus = false,
    this.canRequestFocus = true,
    this.skipTraversal = false,
    this.ensureVisibleOnFocus = true,
    this.onFocusChange,
    this.onLongPress,
  });

  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final Widget Function(BuildContext context, bool focused, bool hovered) builder;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool canRequestFocus;
  final bool skipTraversal;
  final bool ensureVisibleOnFocus;
  final ValueChanged<bool>? onFocusChange;

  @override
  State<KineoFocusableBox> createState() => _KineoFocusableBoxState();
}

class _KineoFocusableBoxState extends State<KineoFocusableBox> {
  bool _focused = false;
  bool _hovered = false;

  @override
  void initState() {
    super.initState();
    KineoFocusNavigationTracker.ensureInitialized();
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      canRequestFocus: widget.canRequestFocus,
      skipTraversal: widget.skipTraversal,
      onFocusChange: (focused) {
        if (_focused != focused) setState(() => _focused = focused);
        if (focused &&
            widget.ensureVisibleOnFocus &&
            KineoFocusNavigationTracker.isRecentDirectionalNavigation) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || !_focused) return;
            KineoFocusNavigationTracker.ensureTargetVisible(
              context,
              verticalAlignment: 0.35,
              duration: const Duration(milliseconds: 160),
            );
          });
        }
        widget.onFocusChange?.call(focused);
      },
      onKeyEvent: (_, event) {
        KineoFocusNavigationTracker.recordKeyEvent(event);
        if (event is KeyDownEvent &&
            widget.onTap != null &&
            isTvActivateKey(event.logicalKey)) {
          widget.onTap!();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: MouseRegion(
        cursor: widget.onTap != null
            ? SystemMouseCursors.click
            : MouseCursor.defer,
        onEnter: (_) {
          if (!_hovered) setState(() => _hovered = true);
        },
        onExit: (_) {
          if (_hovered) setState(() => _hovered = false);
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          onLongPress: widget.onLongPress,
          child: widget.builder(context, _focused, _hovered),
        ),
      ),
    );
  }
}

/// TV-friendly TextField wrapper: D-Pad traversal focuses the outer shell
/// without forcing Android TV's soft keyboard to pop up and trap arrow keys.
/// Pressing Select/Enter (or tapping/clicking on mobile/desktop) enters real
/// text editing; pressing Back/Escape or submitting exits editing cleanly.
class KineoTvTextField extends StatefulWidget {
  const KineoTvTextField({
    super.key,
    required this.controller,
    required this.decoration,
    this.onSubmitted,
    this.onChanged,
    this.textInputAction,
    this.style,
  });

  final TextEditingController controller;
  final InputDecoration decoration;
  final ValueChanged<String>? onSubmitted;
  final ValueChanged<String>? onChanged;
  final TextInputAction? textInputAction;
  final TextStyle? style;

  @override
  State<KineoTvTextField> createState() => _KineoTvTextFieldState();
}

class _KineoTvTextFieldState extends State<KineoTvTextField> {
  final FocusNode _outerFocus = FocusNode(debugLabel: 'KineoTvFieldOuter');
  final FocusNode _inputFocus = FocusNode(debugLabel: 'KineoTvFieldInput');
  bool _outerFocused = false;
  bool _editing = false;

  @override
  void initState() {
    super.initState();
    KineoFocusNavigationTracker.ensureInitialized();
    _inputFocus.addListener(_onInputFocusChanged);
  }

  @override
  void dispose() {
    _inputFocus.removeListener(_onInputFocusChanged);
    _inputFocus.dispose();
    _outerFocus.dispose();
    super.dispose();
  }

  void _onInputFocusChanged() {
    if (!_inputFocus.hasFocus && _editing && mounted) {
      setState(() => _editing = false);
    }
  }

  void _beginEditing() {
    if (!_editing) {
      setState(() => _editing = true);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _inputFocus.requestFocus();
    });
  }

  void _endEditing({bool restoreOuterFocus = true}) {
    if (_editing) {
      setState(() => _editing = false);
    }
    if (restoreOuterFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _outerFocus.requestFocus();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final highlighted = _outerFocused || _editing;
    return Focus(
      focusNode: _outerFocus,
      canRequestFocus: !_editing,
      skipTraversal: _editing,
      onFocusChange: (focused) {
        if (_outerFocused != focused) setState(() => _outerFocused = focused);
        if (focused && KineoFocusNavigationTracker.isRecentDirectionalNavigation) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || !_outerFocused) return;
            KineoFocusNavigationTracker.ensureTargetVisible(
              context,
              verticalAlignment: 0.35,
              duration: const Duration(milliseconds: 160),
            );
          });
        }
      },
      onKeyEvent: (_, event) {
        KineoFocusNavigationTracker.recordKeyEvent(event);
        if (event is KeyDownEvent &&
            !_editing &&
            isTvActivateKey(event.logicalKey)) {
          _beginEditing();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: _editing ? null : _beginEditing,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(13),
            border: Border.all(
              color: highlighted ? p.focusBorder : Colors.transparent,
              width: highlighted ? 1.8 : 0.0,
            ),
            boxShadow: highlighted
                ? [
                    BoxShadow(
                      color: p.focusGlow,
                      blurRadius: 10,
                    ),
                  ]
                : const [],
          ),
          child: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: (_, event) {
              if (_editing &&
                  event is KeyDownEvent &&
                  (event.logicalKey == LogicalKeyboardKey.escape ||
                      event.logicalKey == LogicalKeyboardKey.goBack)) {
                _endEditing(restoreOuterFocus: true);
                return KeyEventResult.handled;
              }
              return KeyEventResult.ignored;
            },
            child: IgnorePointer(
              ignoring: !_editing,
              child: TextField(
                controller: widget.controller,
                focusNode: _inputFocus,
                readOnly: !_editing,
                canRequestFocus: _editing,
                textInputAction: widget.textInputAction,
                style: widget.style ?? TextStyle(color: p.textPrimary),
                decoration: widget.decoration,
                onChanged: widget.onChanged,
                onSubmitted: (value) {
                  widget.onSubmitted?.call(value);
                  _endEditing(restoreOuterFocus: true);
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
