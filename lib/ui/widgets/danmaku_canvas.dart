import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/danmaku/danmaku_models.dart';
import '../theme/kineo_theme.dart';

class PlacedDanmaku {
  const PlacedDanmaku({
    required this.index,
    required this.item,
    required this.start,
    required this.end,
    required this.y,
    required this.xStart,
    required this.pxPerSec,
    required this.isFixed,
    required this.estWidth,
  });

  final int index;
  final DanmakuRenderItem item;
  final double start;
  final double end;
  final double y;
  final double xStart;
  final double pxPerSec;
  final bool isFixed;
  final double estWidth;
}

class DanmakuLayoutResult {
  const DanmakuLayoutResult({
    required this.placed,
    required this.prefixMaxEnd,
    required this.scaledFont,
    required this.lineHeight,
  });

  static const DanmakuLayoutResult empty = DanmakuLayoutResult(
    placed: [],
    prefixMaxEnd: [],
    scaledFont: 20,
    lineHeight: 26,
  );

  final List<PlacedDanmaku> placed;
  final List<double> prefixMaxEnd;
  final double scaledFont;
  final double lineHeight;
}

/// Pure layout & collision-avoidance engine ported 1:1 from
/// `moontv-desktop/src/components/DanmakuCanvas.tsx`.
abstract final class DanmakuLayoutEngine {
  static const double fixedDurationSec = 4.2;

  /// Zero-allocation UTF-16 code-unit width estimator matching `moontv-desktop`
  /// character width weights to full precision.
  static double estimateTextWidth(String text, double fontSize) {
    final len = text.length;
    if (len == 0) return fontSize;
    var cjkCount = 0;
    var upperCount = 0;
    var asciiCount = 0;
    var astralCount = 0;
    for (var i = 0; i < len; i++) {
      final cu = text.codeUnitAt(i);
      if (cu < 0x80) {
        if (cu >= 0x41 && cu <= 0x5A) {
          upperCount++;
        } else {
          asciiCount++;
        }
      } else if (cu >= 0xD800 && cu <= 0xDBFF && i + 1 < len) {
        final low = text.codeUnitAt(i + 1);
        if (low >= 0xDC00 && low <= 0xDFFF) {
          astralCount++;
          i++;
        } else {
          cjkCount++;
        }
      } else {
        cjkCount++;
      }
    }
    final units = cjkCount * 1.03 +
        asciiCount * 0.54 +
        upperCount * 0.64 +
        astralCount * 1.15;
    final w = units * fontSize;
    return w > fontSize ? w : fontSize;
  }

  static DanmakuLayoutResult layout({
    required List<DanmakuRenderItem> items,
    required double width,
    required double height,
    required DanmakuSettings settings,
    bool protectSubtitleBottom = false,
  }) {
    final itemCount = items.length;
    if (width < 40 || height < 40 || itemCount == 0 || !settings.enabled) {
      return DanmakuLayoutResult.empty;
    }

    final blockTop = settings.blockTop;
    final blockBottom = settings.blockBottom;
    final blockScroll = settings.blockScroll;
    if (blockTop && blockBottom && blockScroll) {
      return DanmakuLayoutResult.empty;
    }

    final baseFont = settings.fontSize.clamp(18.0, 96.0);
    final scaledFont =
        math.max(13.0, ((baseFont * (height / 1080.0)) * 2.0).round() / 2.0);
    final lineHeight = (scaledFont * 1.28).roundToDouble();
    final topMargin = math.max(10.0, (height * 0.02).roundToDouble());
    final baseBottomMargin = math.max(24.0, (height * 0.05).roundToDouble());
    // Reserve the bottom ~16% subtitle band when subtitle protection is on.
    final bottomMargin = protectSubtitleBottom
        ? math.max(baseBottomMargin, (height * 0.16).roundToDouble())
        : baseBottomMargin;
    final fullH = math.max(lineHeight * 2, height - topMargin - bottomMargin);
    final usableH = fullH * settings.displayArea.clamp(0.15, 1.0);
    final maxAllowedRows = math.max(1, (fullH / lineHeight).floor());
    final scrollRows = math.min(
      maxAllowedRows,
      math.max(2, (usableH / lineHeight).floor()),
    );
    final blockH = scrollRows * lineHeight;

    final posMode = settings.displayPosition.trim().toLowerCase();
    final double scrollStartY;
    if (posMode == 'middle' || posMode == 'center') {
      scrollStartY =
          topMargin + math.max(0.0, ((fullH - blockH) / 2).roundToDouble());
    } else if (posMode == 'bottom') {
      scrollStartY = math.max(
        topMargin,
        (height - bottomMargin - blockH).roundToDouble(),
      );
    } else {
      scrollStartY = topMargin;
    }

    final fixedBudgetH = protectSubtitleBottom
        ? math.min(height * 0.42, fullH * 0.5)
        : height * 0.42;
    final fixedRows = math.max(2, (fixedBudgetH / lineHeight).floor());
    final scrollTrackFreeAt = Float64List(scrollRows);
    for (var r = 0; r < scrollRows; r++) {
      scrollTrackFreeAt[r] = double.negativeInfinity;
    }
    final topTrackFreeAt = Float64List(fixedRows);
    final bottomTrackFreeAt = Float64List(fixedRows);
    for (var r = 0; r < fixedRows; r++) {
      topTrackFreeAt[r] = double.negativeInfinity;
      bottomTrackFreeAt[r] = double.negativeInfinity;
    }

    var minScrollFreeAt = double.negativeInfinity;
    var minTopFreeAt = double.negativeInfinity;
    var minBottomFreeAt = double.negativeInfinity;

    final durationSec = settings.durationSec.clamp(4.0, 24.0);
    final refSpan = width + scaledFont * 6.0;
    final pxPerSec = refSpan / durationSec;
    final invPxPerSec = 1.0 / pxPerSec;
    final gapPx = scaledFont * 1.15;
    final safePadPx = scaledFont * 2.0;
    final shift = settings.timeShiftSec;
    final blockColor = settings.blockColor;
    final halfLineH = lineHeight * 0.5;
    final fixedCenterX = width * 0.5;
    final scrollStartX = width + 4.0;
    final bottomBaseY = height - bottomMargin - halfLineH;
    final topBaseY = topMargin + halfLineH;
    final scrollBaseY = scrollStartY + halfLineH;

    // Guarantee chronological ordering even if a caller passes unsorted items,
    // with zero allocation when items are already sorted (O(N) check).
    var isSorted = true;
    var prevT = items[0].t;
    for (var i = 1; i < itemCount; i++) {
      final curT = items[i].t;
      if (curT < prevT) {
        isSorted = false;
        break;
      }
      prevT = curT;
    }

    Int32List? sortedOrder;
    if (!isSorted) {
      final order = List<int>.generate(itemCount, (i) => i, growable: false);
      order.sort((a, b) => items[a].t.compareTo(items[b].t));
      sortedOrder = Int32List.fromList(order);
    }

    final placed = <PlacedDanmaku>[];
    for (var k = 0; k < itemCount; k++) {
      final origIndex = sortedOrder != null ? sortedOrder[k] : k;
      final it = items[origIndex];
      final start = it.t + shift;
      if (!start.isFinite || start < 0.0) continue;

      final mode = it.m;
      if (blockColor && (it.c & 0xFFFFFF) != 0xFFFFFF) continue;

      if (mode == 5) {
        if (blockTop || start < minTopFreeAt) continue;
        var row = -1;
        var minFree = double.infinity;
        for (var r = 0; r < fixedRows; r++) {
          final freeAt = topTrackFreeAt[r];
          if (start >= freeAt) {
            row = r;
            break;
          }
          if (freeAt < minFree) minFree = freeAt;
        }
        if (row < 0) {
          minTopFreeAt = minFree;
          continue;
        }
        final estW = estimateTextWidth(it.s, scaledFont);
        final end = start + fixedDurationSec;
        topTrackFreeAt[row] = end;
        placed.add(
          PlacedDanmaku(
            index: origIndex,
            item: it,
            start: start,
            end: end,
            y: topBaseY + row * lineHeight,
            xStart: fixedCenterX,
            pxPerSec: 0,
            isFixed: true,
            estWidth: estW,
          ),
        );
      } else if (mode == 4) {
        if (blockBottom || start < minBottomFreeAt) continue;
        var row = -1;
        var minFree = double.infinity;
        for (var r = 0; r < fixedRows; r++) {
          final freeAt = bottomTrackFreeAt[r];
          if (start >= freeAt) {
            row = r;
            break;
          }
          if (freeAt < minFree) minFree = freeAt;
        }
        if (row < 0) {
          minBottomFreeAt = minFree;
          continue;
        }
        final estW = estimateTextWidth(it.s, scaledFont);
        final end = start + fixedDurationSec;
        bottomTrackFreeAt[row] = end;
        placed.add(
          PlacedDanmaku(
            index: origIndex,
            item: it,
            start: start,
            end: end,
            y: bottomBaseY - row * lineHeight,
            xStart: fixedCenterX,
            pxPerSec: 0,
            isFixed: true,
            estWidth: estW,
          ),
        );
      } else {
        if (blockScroll || start < minScrollFreeAt) continue;
        var row = -1;
        var minFree = double.infinity;
        for (var r = 0; r < scrollRows; r++) {
          final freeAt = scrollTrackFreeAt[r];
          if (start >= freeAt) {
            row = r;
            break;
          }
          if (freeAt < minFree) minFree = freeAt;
        }
        if (row < 0) {
          minScrollFreeAt = minFree;
          continue;
        }
        final estW = estimateTextWidth(it.s, scaledFont);
        final tailEnterDur = (estW + gapPx) * invPxPerSec;
        scrollTrackFreeAt[row] = start + tailEnterDur;
        final safeW = estW * 1.2 + safePadPx;
        final end = start + (width + safeW) * invPxPerSec;
        placed.add(
          PlacedDanmaku(
            index: origIndex,
            item: it,
            start: start,
            end: end,
            y: scrollBaseY + row * lineHeight,
            xStart: scrollStartX,
            pxPerSec: pxPerSec,
            isFixed: false,
            estWidth: estW,
          ),
        );
      }
    }

    final placedCount = placed.length;
    if (placedCount == 0) {
      return DanmakuLayoutResult(
        placed: const [],
        prefixMaxEnd: const [],
        scaledFont: scaledFont,
        lineHeight: lineHeight,
      );
    }

    final prefixMaxEnd = Float64List(placedCount);
    var runningMax = 0.0;
    for (var i = 0; i < placedCount; i++) {
      final end = placed[i].end;
      if (end > runningMax) {
        runningMax = end;
      }
      prefixMaxEnd[i] = runningMax;
    }

    return DanmakuLayoutResult(
      placed: placed,
      prefixMaxEnd: prefixMaxEnd,
      scaledFont: scaledFont,
      lineHeight: lineHeight,
    );
  }

  /// Binary search returning the count of placed items with `start <= t`.
  static int upperBoundStart(List<PlacedDanmaku> placed, double t) {
    var lo = 0;
    var hi = placed.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (placed[mid].start <= t) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  /// O(log N) check returning whether at least one placed danmaku is active at [t].
  static bool hasActiveAt(DanmakuLayoutResult layout, double t) {
    final placed = layout.placed;
    if (placed.isEmpty) return false;
    final upper = upperBoundStart(placed, t);
    return upper > 0 && layout.prefixMaxEnd[upper - 1] >= t;
  }

  /// Auto-contrast outline color per BT.601 luma (< 34 -> white, else black).
  static Color strokeColorForRgb(int rgb) {
    final r = (rgb >> 16) & 0xFF;
    final g = (rgb >> 8) & 0xFF;
    final b = rgb & 0xFF;
    return (299 * r + 587 * g + 114 * b) < 34000 ? Colors.white : Colors.black;
  }

  /// Hit-tests active danmaku items at playback timestamp [t] against
  /// [localPosition] inside a canvas of width [viewWidth].
  ///
  /// Checks visually topmost comments first (fixed comments rendered above
  /// scrolling comments, and later-painted comments above earlier ones).
  static ({PlacedDanmaku placed, Rect rect})? hitTest({
    required DanmakuLayoutResult layout,
    required double t,
    required Offset localPosition,
    required double viewWidth,
    double hitPadding = 6.0,
    double Function(PlacedDanmaku p)? resolveWidth,
    double Function(PlacedDanmaku p)? resolveHeight,
  }) {
    final placed = layout.placed;
    if (placed.isEmpty || viewWidth < 40) return null;
    final upper = upperBoundStart(placed, t);
    if (upper <= 0 || layout.prefixMaxEnd[upper - 1] < t) return null;

    final fixedActive = <PlacedDanmaku>[];
    final scrollActive = <PlacedDanmaku>[];
    final prefixMaxEnd = layout.prefixMaxEnd;

    for (var i = upper - 1; i >= 0; i--) {
      if (prefixMaxEnd[i] < t) break;
      final p = placed[i];
      if (t >= p.start && t <= p.end) {
        if (p.isFixed) {
          fixedActive.add(p);
        } else {
          scrollActive.add(p);
        }
      }
    }

    // Painter iterates reversed (`length - 1` down to `0`), so index 0 is
    // drawn last and sits visually on top.
    for (var i = 0; i < fixedActive.length; i++) {
      final p = fixedActive[i];
      final w = resolveWidth?.call(p) ?? p.estWidth;
      final h = resolveHeight?.call(p) ?? layout.lineHeight;
      final maxLeft = math.max(4.0, viewWidth - w - 4.0);
      final x = (p.xStart - w * 0.5).clamp(4.0, maxLeft).toDouble();
      final topY = p.y - h * 0.5;
      final rect = Rect.fromLTWH(x, topY, w, h);
      if (rect.inflate(hitPadding).contains(localPosition)) {
        return (placed: p, rect: rect);
      }
    }

    for (var i = 0; i < scrollActive.length; i++) {
      final p = scrollActive[i];
      final w = resolveWidth?.call(p) ?? p.estWidth;
      final h = resolveHeight?.call(p) ?? layout.lineHeight;
      final x = p.xStart - (t - p.start) * p.pxPerSec;
      if (x + w < -12.0 || x > viewWidth + 12.0) continue;
      final topY = p.y - h * 0.5;
      final rect = Rect.fromLTWH(x, topY, w, h);
      if (rect.inflate(hitPadding).contains(localPosition)) {
        return (placed: p, rect: rect);
      }
    }

    return null;
  }
}

/// Optional controller allowing external layers (such as `PlayerGestureLayer`)
/// to query active danmaku hit-testing at any local point on [DanmakuCanvas].
class DanmakuCanvasController {
  DanmakuRenderItem? Function(Offset localPosition)? _hitTester;

  /// Returns the topmost visible [DanmakuRenderItem] under [localPosition]
  /// (in the [DanmakuCanvas]'s local coordinate space), or `null` if none.
  DanmakuRenderItem? hitTest(Offset localPosition) =>
      _hitTester?.call(localPosition);
}

class _CachedTextPainters {
  _CachedTextPainters({
    required this.fill,
    required this.stroke,
    required this.width,
    required this.height,
  });

  final TextPainter fill;
  final TextPainter? stroke;
  final double width;
  final double height;

  void dispose() {
    fill.dispose();
    stroke?.dispose();
  }
}

/// High-performance 60/120fps Flutter `CustomPainter` + `Ticker` danmaku renderer
/// ported from `moontv-desktop/src/components/DanmakuCanvas.tsx`.
///
/// Power & memory guarantees:
/// - **0 Hz idle ticker**: Render ticker completely stops when paused, hidden,
///   disabled, stalled/buffering, or when zero danmaku are active on screen and
///   none are arriving in the upcoming lookahead window.
/// - **O(1) advancing cursor / O(log N) binary search**: Zero full-list scans.
/// - **Strictly bounded LRU native paragraph cache**: Deduplicated by
///   `(text, rgb)` with deterministic `TextPainter.dispose()` on eviction,
///   style change, hide, and widget disposal.
class DanmakuCanvas extends StatefulWidget {
  const DanmakuCanvas({
    super.key,
    required this.items,
    required this.settings,
    required this.positionSec,
    required this.isPlaying,
    required this.speed,
    required this.visible,
    this.positionListenable,
    this.seekPreviewSec,
    this.episodeKey = '',
    this.protectSubtitleBottom = false,
    this.controller,
    this.onTapDanmaku,
  });

  final List<DanmakuRenderItem> items;
  final DanmakuSettings settings;
  final double positionSec;
  final ValueListenable<Duration>? positionListenable;
  final bool isPlaying;
  final double speed;
  final bool visible;
  final double? seekPreviewSec;
  final String episodeKey;

  /// Reserves the bottom ~16% of the canvas so scrolling and bottom-fixed
  /// danmaku never occlude subtitles.
  final bool protectSubtitleBottom;

  /// Optional controller exposing `hitTest(localPosition)` to parent gesture
  /// layers.
  final DanmakuCanvasController? controller;

  /// Optional tap callback for inspecting or blocking a single danmaku comment.
  ///
  /// When set, the canvas only intercepts pointer events that land directly on
  /// an active danmaku item; taps on empty video area pass straight through so
  /// normal OSD/gesture controls remain unaffected.
  final void Function(DanmakuRenderItem item, Offset globalPos)? onTapDanmaku;

  @override
  State<DanmakuCanvas> createState() => _DanmakuCanvasState();
}

class _DanmakuCanvasState extends State<DanmakuCanvas>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final ValueNotifier<double> _clockNotifier = ValueNotifier<double>(0.0);

  // Monotonic high-precision clock state
  double _anchorVideoSec = 0.0;
  int _anchorMicros = 0;
  int _lastProgressMicros = 0;
  double _lastReportedPos = -1.0;
  double _lastDrawnSec = 0.0;
  double _currentSpeed = 1.0;
  bool _isStalled = false;
  bool _canvasHasPaintedItems = false;

  // Cached layout & O(1) advancing cursor
  DanmakuLayoutResult _layout = DanmakuLayoutResult.empty;
  Size _layoutSize = Size.zero;
  List<DanmakuRenderItem>? _layoutItems;
  DanmakuSettings? _layoutSettings;
  bool _layoutProtectSubtitleBottom = false;
  int _upperCursor = 0;
  double _lastCursorTime = -1.0;
  DanmakuRenderItem? _pendingTapItem;

  // Reusable per-frame scratch buffers (0 heap allocations per frame)
  final List<PlacedDanmaku> _scrollScratch = <PlacedDanmaku>[];
  final List<PlacedDanmaku> _fixedScratch = <PlacedDanmaku>[];

  // Bounded LRU TextPainter cache keyed by (text, rgb24)
  final LinkedHashMap<(String, int), _CachedTextPainters> _painterCache =
      LinkedHashMap<(String, int), _CachedTextPainters>();
  double _cachedOutlineWidth = -1;
  double _cachedFontSize = -1;
  int _cachedAlpha = -1;
  bool _cachedBold = true;
  String _cachedFontName = '';
  TextStyle? _whiteFillStyle;
  TextStyle? _darkStrokeStyle;
  TextStyle? _lightStrokeStyle;

  static const int _maxPainterCache = 256;
  static const int _stallThresholdMicros = 900000;

  double get _effectivePositionSec {
    final listenable = widget.positionListenable;
    if (listenable != null) {
      return listenable.value.inMicroseconds / 1000000.0;
    }
    return widget.positionSec;
  }

  bool get _hasValidLayout =>
      identical(_layoutItems, widget.items) &&
      _layoutSize.width >= 40 &&
      _layoutSize.height >= 40;

  double get _wakeLookaheadSec =>
      math.max(0.65, 1.05 * _currentSpeed.abs().clamp(0.25, 4.0));

  @override
  void initState() {
    super.initState();
    _currentSpeed = widget.speed;
    _resetClock(_effectivePositionSec);
    widget.positionListenable?.addListener(_handlePositionListenable);
    widget.controller?._hitTester = _hitTestLocalPosition;
    _ticker = createTicker(_onTick);
    _syncTickerState();
  }

  DanmakuRenderItem? _hitTestLocalPosition(Offset localPosition) {
    if (!widget.visible || !widget.settings.enabled || !_hasValidLayout) {
      return null;
    }
    final t = widget.seekPreviewSec ?? _clockNotifier.value;
    final hit = DanmakuLayoutEngine.hitTest(
      layout: _layout,
      t: t,
      localPosition: localPosition,
      viewWidth: _layoutSize.width,
      resolveWidth: (p) {
        final cached = _painterCache[(p.item.s, p.item.c & 0xFFFFFF)];
        return cached?.width ?? p.estWidth;
      },
      resolveHeight: (p) {
        final cached = _painterCache[(p.item.s, p.item.c & 0xFFFFFF)];
        return cached?.height ?? _layout.lineHeight;
      },
    );
    return hit?.placed.item;
  }

  void _clearPainterCache() {
    if (_painterCache.isNotEmpty) {
      for (final entry in _painterCache.values) {
        entry.dispose();
      }
      _painterCache.clear();
    }
    _whiteFillStyle = null;
    _darkStrokeStyle = null;
    _lightStrokeStyle = null;
  }

  void _resetCursor() {
    _upperCursor = 0;
    _lastCursorTime = -1.0;
  }

  int _resolveUpperBound(DanmakuLayoutResult layout, double t) {
    final placed = layout.placed;
    final len = placed.length;
    if (len == 0) return 0;

    if (t >= _lastCursorTime && _lastCursorTime >= 0.0 && _upperCursor <= len) {
      var idx = _upperCursor;
      var steps = 0;
      while (idx < len && placed[idx].start <= t && steps < 8) {
        idx++;
        steps++;
      }
      if (idx == len || placed[idx].start > t) {
        _upperCursor = idx;
        _lastCursorTime = t;
        return idx;
      }
      var lo = idx;
      var hi = len;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        if (placed[mid].start <= t) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
      _upperCursor = lo;
      _lastCursorTime = t;
      return lo;
    }

    final found = DanmakuLayoutEngine.upperBoundStart(placed, t);
    _upperCursor = found;
    _lastCursorTime = t;
    return found;
  }

  /// Checks active/incoming state at [t]. When layout is already available,
  /// uses exact O(1)/O(log N) track bounds; before initial layout, performs a
  /// conservative O(log N)/bounded check on `widget.items` so empty windows
  /// never spin up the ticker even before frame 1.
  ({bool hasActive, bool hasIncoming}) _queryWindowState(double t) {
    final lookahead = _wakeLookaheadSec;
    if (_hasValidLayout) {
      final placed = _layout.placed;
      if (placed.isEmpty) {
        return (hasActive: false, hasIncoming: false);
      }
      final upper = _resolveUpperBound(_layout, t);
      final hasActive = upper > 0 && _layout.prefixMaxEnd[upper - 1] >= t;
      final hasIncoming =
          upper < placed.length && (placed[upper].start - t) <= lookahead;
      return (hasActive: hasActive, hasIncoming: hasIncoming);
    }

    final items = widget.items;
    final n = items.length;
    if (n == 0) return (hasActive: false, hasIncoming: false);

    final shift = widget.settings.timeShiftSec;
    final maxSpan = math.max(
      DanmakuLayoutEngine.fixedDurationSec,
      widget.settings.durationSec.clamp(4.0, 24.0) * 3.5,
    );
    final minRawT = t - shift - maxSpan;
    final maxRawT = t - shift + lookahead;

    // Fast binary search if items are sorted (standard from DanmakuService).
    if (n == 1 || items.first.t <= items.last.t) {
      var lo = 0;
      var hi = n;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        if (items[mid].t < minRawT) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
      if (lo < n && items[lo].t <= maxRawT) {
        final start = items[lo].t + shift;
        return (hasActive: start <= t, hasIncoming: start > t);
      }
      // Verify monotonicity wasn't violated on tiny unsorted inputs (< 64).
      if (n >= 64) {
        return (hasActive: false, hasIncoming: false);
      }
    }

    for (var i = 0; i < n; i++) {
      final rawT = items[i].t;
      if (rawT >= minRawT && rawT <= maxRawT) {
        final start = rawT + shift;
        return (hasActive: start <= t, hasIncoming: start > t);
      }
    }
    return (hasActive: false, hasIncoming: false);
  }

  void _notifyClockIfNeeded(double t, {bool forceIfActive = true}) {
    if ((_clockNotifier.value - t).abs() < 0.0001) return;
    if (!forceIfActive) {
      _clockNotifier.value = t;
      return;
    }
    final win = _queryWindowState(t);
    if (win.hasActive || _canvasHasPaintedItems) {
      _clockNotifier.value = t;
    }
  }

  void _handlePositionListenable() {
    if (!mounted) return;
    final listenable = widget.positionListenable;
    if (listenable == null) return;
    final sec = listenable.value.inMicroseconds / 1000000.0;
    _syncReportedPosition(sec, DateTime.now().microsecondsSinceEpoch);
  }

  void _syncReportedPosition(double reportedSec, int nowMicros) {
    if ((reportedSec - _lastReportedPos).abs() < 0.0005) return;
    _lastReportedPos = reportedSec;
    _lastProgressMicros = nowMicros;
    _isStalled = false;

    if (!widget.isPlaying) {
      _anchorVideoSec = reportedSec;
      _anchorMicros = nowMicros;
      _lastDrawnSec = reportedSec;
      _notifyClockIfNeeded(reportedSec);
    } else {
      final predicted = _sampleClock(nowMicros);
      final err = reportedSec - predicted;
      if (err.abs() > 0.42) {
        _anchorVideoSec = reportedSec;
        _anchorMicros = nowMicros;
        _lastDrawnSec = reportedSec;
        _notifyClockIfNeeded(reportedSec);
      } else if (err.abs() > 0.04) {
        var nudged = predicted + err * 0.18;
        if (err < 0 && nudged < _lastDrawnSec) {
          nudged = _lastDrawnSec;
        }
        _anchorVideoSec = nudged;
        _anchorMicros = nowMicros;
      }
      _syncTickerState(nowMicros: nowMicros);
    }
  }

  @override
  void didUpdateWidget(covariant DanmakuCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.positionListenable != widget.positionListenable) {
      oldWidget.positionListenable?.removeListener(_handlePositionListenable);
      widget.positionListenable?.addListener(_handlePositionListenable);
    }
    if (oldWidget.controller != widget.controller) {
      if (oldWidget.controller?._hitTester == _hitTestLocalPosition) {
        oldWidget.controller?._hitTester = null;
      }
      widget.controller?._hitTester = _hitTestLocalPosition;
    }

    if (!widget.visible || !widget.settings.enabled || widget.items.isEmpty) {
      if (_ticker.isActive) _ticker.stop();
      _clearPainterCache();
      _canvasHasPaintedItems = false;
      return;
    }

    final nowMicros = DateTime.now().microsecondsSinceEpoch;
    final currentPosSec = _effectivePositionSec;

    if (oldWidget.episodeKey != widget.episodeKey ||
        !identical(oldWidget.items, widget.items)) {
      _clearPainterCache();
      _layoutItems = null;
      _resetCursor();
      _resetClock(currentPosSec, nowMicros: nowMicros);
    }

    if ((oldWidget.speed - widget.speed).abs() > 0.001) {
      final current = _sampleClock(nowMicros);
      _anchorVideoSec = current;
      _anchorMicros = nowMicros;
      _currentSpeed = widget.speed;
    }

    if (oldWidget.isPlaying != widget.isPlaying) {
      if (!widget.isPlaying) {
        final cur = _sampleClock(nowMicros);
        final drift = (currentPosSec - cur).abs();
        _anchorVideoSec =
            drift > 0.45 ? currentPosSec : math.max(_lastDrawnSec, cur);
        _anchorMicros = nowMicros;
        _notifyClockIfNeeded(_anchorVideoSec);
      } else {
        final drift = (currentPosSec - _anchorVideoSec).abs();
        if (drift > 0.4) {
          _anchorVideoSec = currentPosSec;
        }
        _anchorMicros = nowMicros;
        _lastProgressMicros = nowMicros;
        _isStalled = false;
      }
    }

    _syncReportedPosition(currentPosSec, nowMicros);

    if (widget.seekPreviewSec != null) {
      _notifyClockIfNeeded(widget.seekPreviewSec!);
    } else if (oldWidget.seekPreviewSec != null) {
      _notifyClockIfNeeded(_sampleClock(nowMicros));
    }

    _syncTickerState(nowMicros: nowMicros);
  }

  void _resetClock(double sec, {int? nowMicros}) {
    final now = nowMicros ?? DateTime.now().microsecondsSinceEpoch;
    _anchorVideoSec = sec;
    _anchorMicros = now;
    _lastProgressMicros = now;
    _lastReportedPos = sec;
    _lastDrawnSec = sec;
    _isStalled = false;
    _clockNotifier.value = sec;
  }

  double _sampleClock(int nowMicros) {
    if (!widget.isPlaying) return _anchorVideoSec;
    final dtSec = (nowMicros - _anchorMicros) / 1000000.0;
    return math.max(0.0, _anchorVideoSec + dtSec * _currentSpeed);
  }

  void _syncTickerState({int? nowMicros}) {
    final basicEligible = widget.visible &&
        widget.settings.enabled &&
        widget.items.isNotEmpty &&
        widget.isPlaying &&
        widget.seekPreviewSec == null &&
        !_isStalled;

    var shouldTick = false;
    if (basicEligible) {
      final now = nowMicros ?? DateTime.now().microsecondsSinceEpoch;
      final t = _sampleClock(now);
      final win = _queryWindowState(t);
      if (win.hasActive || win.hasIncoming) {
        shouldTick = true;
      } else if (_canvasHasPaintedItems) {
        // Clear the exiting frame once without keeping the ticker spinning.
        _clockNotifier.value = t;
      }
    }

    if (shouldTick && !_ticker.isActive) {
      _ticker.start();
    } else if (!shouldTick && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _onTick(Duration elapsed) {
    if (!mounted) return;
    final nowMicros = DateTime.now().microsecondsSinceEpoch;
    // Stop ticker completely (0 Hz) if player stalls / buffers > 900ms;
    // _syncReportedPosition automatically wakes it when progress resumes.
    if (nowMicros - _lastProgressMicros > _stallThresholdMicros) {
      _isStalled = true;
      if (_ticker.isActive) _ticker.stop();
      return;
    }

    final t = _sampleClock(nowMicros);
    final win = _queryWindowState(t);

    if (win.hasActive) {
      if (t >= _lastDrawnSec) {
        _lastDrawnSec = t;
        _clockNotifier.value = t;
      }
      return;
    }

    // Zero active danmaku at current timestamp:
    if (_canvasHasPaintedItems) {
      _lastDrawnSec = t;
      _clockNotifier.value = t;
    }
    if (!win.hasIncoming && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _ensureLayout(Size size) {
    final s = widget.settings;
    final prev = _layoutSettings;
    final settingsChanged = prev == null ||
        prev.enabled != s.enabled ||
        prev.fontSize != s.fontSize ||
        prev.durationSec != s.durationSec ||
        prev.displayArea != s.displayArea ||
        prev.displayPosition != s.displayPosition ||
        prev.timeShiftSec != s.timeShiftSec ||
        prev.blockTop != s.blockTop ||
        prev.blockBottom != s.blockBottom ||
        prev.blockScroll != s.blockScroll ||
        prev.blockColor != s.blockColor;

    if (!settingsChanged &&
        _layoutProtectSubtitleBottom == widget.protectSubtitleBottom &&
        identical(_layoutItems, widget.items) &&
        (_layoutSize.width - size.width).abs() < 1.0 &&
        (_layoutSize.height - size.height).abs() < 1.0) {
      return;
    }

    _layoutSize = size;
    _layoutItems = widget.items;
    _layoutSettings = s;
    _layoutProtectSubtitleBottom = widget.protectSubtitleBottom;
    _resetCursor();
    _layout = DanmakuLayoutEngine.layout(
      items: widget.items,
      width: size.width,
      height: size.height,
      settings: s,
      protectSubtitleBottom: widget.protectSubtitleBottom,
    );

    if (_ticker.isActive) {
      final now = DateTime.now().microsecondsSinceEpoch;
      final win = _queryWindowState(_sampleClock(now));
      if (!win.hasActive && !win.hasIncoming && !_canvasHasPaintedItems) {
        _ticker.stop();
      }
    }
  }

  void _syncCachedStyleTemplates(
    double scaledFont,
    double outlineWidth,
    int alpha,
  ) {
    final fontName = widget.settings.fontName.trim();
    final bold = widget.settings.bold;
    if ((_cachedFontSize - scaledFont).abs() <= 0.05 &&
        (_cachedOutlineWidth - outlineWidth).abs() <= 0.05 &&
        _cachedAlpha == alpha &&
        _cachedBold == bold &&
        _cachedFontName == fontName &&
        _whiteFillStyle != null) {
      return;
    }

    _clearPainterCache();
    _cachedFontSize = scaledFont;
    _cachedOutlineWidth = outlineWidth;
    _cachedAlpha = alpha;
    _cachedBold = bold;
    _cachedFontName = fontName;

    final weight = bold ? FontWeight.w700 : FontWeight.w500;
    final family = fontName.isNotEmpty ? fontName : null;

    _whiteFillStyle = TextStyle(
      color: Color(((alpha & 0xFF) << 24) | 0xFFFFFF),
      fontSize: scaledFont,
      fontWeight: weight,
      fontFamily: family,
      height: 1.0,
    );

    if (outlineWidth > 0.2) {
      final strokeWidth = outlineWidth * 2.0;
      final darkPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round
        ..color = Colors.black.withAlpha(alpha);
      final lightPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round
        ..color = Colors.white.withAlpha(alpha);

      _darkStrokeStyle = TextStyle(
        foreground: darkPaint,
        fontSize: scaledFont,
        fontWeight: weight,
        fontFamily: family,
        height: 1.0,
      );
      _lightStrokeStyle = TextStyle(
        foreground: lightPaint,
        fontSize: scaledFont,
        fontWeight: weight,
        fontFamily: family,
        height: 1.0,
      );
    }
  }

  _CachedTextPainters _getOrBuildPainter(
    PlacedDanmaku p,
    double scaledFont,
    double outlineWidth,
    int alpha,
  ) {
    _syncCachedStyleTemplates(scaledFont, outlineWidth, alpha);

    final rgb = p.item.c & 0xFFFFFF;
    final key = (p.item.s, rgb);
    final existing = _painterCache.remove(key);
    if (existing != null) {
      // Promote to MRU in LinkedHashMap.
      _painterCache[key] = existing;
      return existing;
    }

    while (_painterCache.length >= _maxPainterCache) {
      final lruKey = _painterCache.keys.first;
      _painterCache.remove(lruKey)?.dispose();
    }

    final TextStyle fillStyle;
    if (rgb == 0xFFFFFF) {
      fillStyle = _whiteFillStyle!;
    } else {
      final weight = _cachedBold ? FontWeight.w700 : FontWeight.w500;
      final family = _cachedFontName.isNotEmpty ? _cachedFontName : null;
      fillStyle = TextStyle(
        color: Color(((alpha & 0xFF) << 24) | rgb),
        fontSize: scaledFont,
        fontWeight: weight,
        fontFamily: family,
        height: 1.0,
      );
    }

    final fill = TextPainter(
      text: TextSpan(text: p.item.s, style: fillStyle),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();

    TextPainter? stroke;
    if (outlineWidth > 0.2) {
      final isLightOutline =
          DanmakuLayoutEngine.strokeColorForRgb(rgb) == Colors.white;
      final strokeStyle =
          isLightOutline ? _lightStrokeStyle! : _darkStrokeStyle!;
      stroke = TextPainter(
        text: TextSpan(text: p.item.s, style: strokeStyle),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();
    }

    final entry = _CachedTextPainters(
      fill: fill,
      stroke: stroke,
      width: fill.width,
      height: fill.height,
    );
    _painterCache[key] = entry;
    return entry;
  }

  @override
  void dispose() {
    widget.positionListenable?.removeListener(_handlePositionListenable);
    if (widget.controller?._hitTester == _hitTestLocalPosition) {
      widget.controller?._hitTester = null;
    }
    _ticker.dispose();
    _clockNotifier.dispose();
    _clearPainterCache();
    _scrollScratch.clear();
    _fixedScratch.clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.visible || !widget.settings.enabled || widget.items.isEmpty) {
      return const SizedBox.shrink();
    }
    final opacity = widget.settings.opacity.clamp(0.05, 1.0);
    final alpha = (opacity * 255).round().clamp(13, 255);
    final staticTime = !widget.isPlaying || widget.seekPreviewSec != null
        ? (widget.seekPreviewSec ?? _clockNotifier.value)
        : -1.0;

    final canvasContent = LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        _ensureLayout(size);
        return RepaintBoundary(
          child: CustomPaint(
            size: size,
            painter: _DanmakuPainter(
              repaint: _clockNotifier,
              getTimeSec: () =>
                  widget.seekPreviewSec ?? _clockNotifier.value,
              resolveUpperBound: _resolveUpperBound,
              layout: _layout,
              outlineSetting: widget.settings.outline,
              alpha: alpha,
              isPlaying: widget.isPlaying && widget.seekPreviewSec == null,
              staticTimeSec: staticTime,
              scrollScratch: _scrollScratch,
              fixedScratch: _fixedScratch,
              getPainter: _getOrBuildPainter,
              onFramePainted: (hasActiveItems) {
                _canvasHasPaintedItems = hasActiveItems;
              },
            ),
          ),
        );
      },
    );

    if (widget.onTapDanmaku == null) {
      return IgnorePointer(child: canvasContent);
    }

    return _ConditionalDanmakuHitTest(
      shouldAbsorbAt: (localPosition) {
        final hit = _hitTestLocalPosition(localPosition);
        _pendingTapItem = hit;
        return hit != null;
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (details) {
          final item =
              _hitTestLocalPosition(details.localPosition) ?? _pendingTapItem;
          _pendingTapItem = null;
          if (item != null) {
            widget.onTapDanmaku?.call(item, details.globalPosition);
          }
        },
        onTapCancel: () => _pendingTapItem = null,
        child: canvasContent,
      ),
    );
  }
}

class _ConditionalDanmakuHitTest extends SingleChildRenderObjectWidget {
  const _ConditionalDanmakuHitTest({
    required this.shouldAbsorbAt,
    required super.child,
  });

  final bool Function(Offset localPosition) shouldAbsorbAt;

  @override
  RenderObject createRenderObject(BuildContext context) {
    return _RenderConditionalDanmakuHitTest(shouldAbsorbAt: shouldAbsorbAt);
  }

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderConditionalDanmakuHitTest renderObject,
  ) {
    renderObject.shouldAbsorbAt = shouldAbsorbAt;
  }
}

class _RenderConditionalDanmakuHitTest extends RenderProxyBox {
  _RenderConditionalDanmakuHitTest({
    required this.shouldAbsorbAt,
  });

  bool Function(Offset localPosition) shouldAbsorbAt;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!size.contains(position)) return false;
    if (!shouldAbsorbAt(position)) return false;
    return super.hitTest(result, position: position);
  }
}

class _DanmakuPainter extends CustomPainter {
  _DanmakuPainter({
    required Listenable repaint,
    required this.getTimeSec,
    required this.resolveUpperBound,
    required this.layout,
    required this.outlineSetting,
    required this.alpha,
    required this.isPlaying,
    required this.staticTimeSec,
    required this.scrollScratch,
    required this.fixedScratch,
    required this.getPainter,
    required this.onFramePainted,
  }) : super(repaint: repaint);

  final double Function() getTimeSec;
  final int Function(DanmakuLayoutResult layout, double t) resolveUpperBound;
  final DanmakuLayoutResult layout;
  final double outlineSetting;
  final int alpha;
  final bool isPlaying;
  final double staticTimeSec;
  final List<PlacedDanmaku> scrollScratch;
  final List<PlacedDanmaku> fixedScratch;
  final _CachedTextPainters Function(
    PlacedDanmaku p,
    double scaledFont,
    double outlineWidth,
    int alpha,
  ) getPainter;
  final void Function(bool hasActiveItems) onFramePainted;

  @override
  void paint(Canvas canvas, Size size) {
    final placed = layout.placed;
    if (placed.isEmpty || size.width < 40 || size.height < 40) {
      onFramePainted(false);
      return;
    }

    final t = getTimeSec();
    final upper = resolveUpperBound(layout, t);
    if (upper <= 0 || layout.prefixMaxEnd[upper - 1] < t) {
      onFramePainted(false);
      return;
    }

    final rawOutline = outlineSetting.clamp(0.0, 5.0);
    final outlineWidth = rawOutline > 0
        ? math.max(0.75, rawOutline * (size.height / 1080.0))
        : 0.0;

    final scrollActive = scrollScratch..clear();
    final fixedActive = fixedScratch..clear();
    final prefixMaxEnd = layout.prefixMaxEnd;

    for (var i = upper - 1; i >= 0; i--) {
      if (prefixMaxEnd[i] < t) break;
      final p = placed[i];
      if (t >= p.start && t <= p.end) {
        if (p.isFixed) {
          fixedActive.add(p);
        } else {
          scrollActive.add(p);
        }
      }
    }

    if (scrollActive.isEmpty && fixedActive.isEmpty) {
      onFramePainted(false);
      return;
    }

    var drewAny = false;
    canvas.save();
    canvas.clipRect(Offset.zero & size);

    final scaledFont = layout.scaledFont;
    final viewW = size.width;

    // Layer 1: Scrolling comments (chronological order)
    for (var i = scrollActive.length - 1; i >= 0; i--) {
      final p = scrollActive[i];
      final cached = getPainter(p, scaledFont, outlineWidth, alpha);
      final x = p.xStart - (t - p.start) * p.pxPerSec;
      if (x + cached.width < -12.0 || x > viewW + 12.0) continue;
      final topY = p.y - cached.height * 0.5;
      final offset = Offset(x, topY);
      cached.stroke?.paint(canvas, offset);
      cached.fill.paint(canvas, offset);
      drewAny = true;
    }

    // Layer 2: Fixed top/bottom comments on top
    for (var i = fixedActive.length - 1; i >= 0; i--) {
      final p = fixedActive[i];
      final cached = getPainter(p, scaledFont, outlineWidth, alpha);
      final maxLeft = math.max(4.0, viewW - cached.width - 4.0);
      final x = (p.xStart - cached.width * 0.5).clamp(4.0, maxLeft).toDouble();
      final topY = p.y - cached.height * 0.5;
      final offset = Offset(x, topY);
      cached.stroke?.paint(canvas, offset);
      cached.fill.paint(canvas, offset);
      drewAny = true;
    }

    canvas.restore();
    scrollActive.clear();
    fixedActive.clear();
    onFramePainted(drewAny);
  }

  @override
  bool shouldRepaint(covariant _DanmakuPainter oldDelegate) {
    if (!identical(oldDelegate.layout, layout) ||
        oldDelegate.outlineSetting != outlineSetting ||
        oldDelegate.alpha != alpha) {
      return true;
    }
    if (!isPlaying && !oldDelegate.isPlaying) {
      return (oldDelegate.staticTimeSec - staticTimeSec).abs() > 0.0001;
    }
    return false;
  }
}

/// Compact dark-glass quick-action popover shown when a user taps a single
/// danmaku comment to copy it, block the exact comment, or add a keyword rule.
class DanmakuQuickActionPopover extends StatefulWidget {
  const DanmakuQuickActionPopover({
    super.key,
    required this.item,
    this.onCopy,
    this.onBlockExact,
    this.onBlockKeyword,
    this.onDismiss,
  });

  final DanmakuRenderItem item;
  final ValueChanged<String>? onCopy;
  final ValueChanged<String>? onBlockExact;
  final ValueChanged<String>? onBlockKeyword;
  final VoidCallback? onDismiss;

  /// Displays [DanmakuQuickActionPopover] anchored near [globalPosition],
  /// clamped cleanly within the viewport.
  static Future<void> show(
    BuildContext context, {
    required DanmakuRenderItem item,
    required Offset globalPosition,
    ValueChanged<String>? onCopy,
    ValueChanged<String>? onBlockExact,
    ValueChanged<String>? onBlockKeyword,
  }) {
    return showDialog<void>(
      context: context,
      barrierColor: Colors.black26,
      builder: (dialogCtx) {
        final size = MediaQuery.sizeOf(dialogCtx);
        const cardWidth = 284.0;
        final left = (globalPosition.dx - cardWidth * 0.5)
            .clamp(12.0, math.max(12.0, size.width - cardWidth - 12.0))
            .toDouble();
        final top = (globalPosition.dy + 14.0)
            .clamp(16.0, math.max(16.0, size.height - 210.0))
            .toDouble();
        return Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () => Navigator.of(dialogCtx).pop(),
              ),
            ),
            Positioned(
              left: left,
              top: top,
              width: cardWidth,
              child: Material(
                color: Colors.transparent,
                child: DanmakuQuickActionPopover(
                  item: item,
                  onCopy: (text) {
                    onCopy?.call(text);
                    Navigator.of(dialogCtx).pop();
                  },
                  onBlockExact: (text) {
                    onBlockExact?.call(text);
                    Navigator.of(dialogCtx).pop();
                  },
                  onBlockKeyword: (kw) {
                    onBlockKeyword?.call(kw);
                    Navigator.of(dialogCtx).pop();
                  },
                  onDismiss: () => Navigator.of(dialogCtx).pop(),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  @override
  State<DanmakuQuickActionPopover> createState() =>
      _DanmakuQuickActionPopoverState();
}

class _DanmakuQuickActionPopoverState extends State<DanmakuQuickActionPopover> {
  bool _editingKeyword = false;
  late final TextEditingController _keywordCtrl;

  @override
  void initState() {
    super.initState();
    _keywordCtrl = TextEditingController(text: widget.item.s);
  }

  @override
  void dispose() {
    _keywordCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final commentColor = Color(0xFF000000 | (widget.item.c & 0xFFFFFF));
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xEB10131A),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: KineoColors.hairlineStrong),
        boxShadow: const [
          BoxShadow(
            color: Color(0x99000000),
            blurRadius: 20,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: commentColor,
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white54, width: 0.7),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  widget.item.s,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                  ),
                ),
              ),
              if (widget.onDismiss != null)
                InkWell(
                  onTap: widget.onDismiss,
                  borderRadius: BorderRadius.circular(8),
                  child: const Padding(
                    padding: EdgeInsets.all(4),
                    child: Icon(
                      Icons.close_rounded,
                      size: 16,
                      color: KineoColors.textSecondary,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          if (!_editingKeyword)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _PopoverActionChip(
                  key: const ValueKey('danmaku_popover_copy'),
                  icon: Icons.copy_rounded,
                  label: '复制',
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: widget.item.s));
                    widget.onCopy?.call(widget.item.s);
                  },
                ),
                _PopoverActionChip(
                  key: const ValueKey('danmaku_popover_block_exact'),
                  icon: Icons.block_rounded,
                  label: '精准屏蔽',
                  accent: true,
                  onTap: () => widget.onBlockExact?.call(widget.item.s),
                ),
                _PopoverActionChip(
                  key: const ValueKey('danmaku_popover_block_keyword'),
                  icon: Icons.filter_alt_outlined,
                  label: '关键词屏蔽',
                  onTap: () => setState(() => _editingKeyword = true),
                ),
              ],
            )
          else ...[
            TextField(
              key: const ValueKey('danmaku_popover_keyword_input'),
              controller: _keywordCtrl,
              autofocus: true,
              style: const TextStyle(color: Colors.white, fontSize: 12.5),
              decoration: InputDecoration(
                isDense: true,
                hintText: '输入要屏蔽的关键词',
                hintStyle: const TextStyle(
                  color: KineoColors.textMuted,
                  fontSize: 12,
                ),
                filled: true,
                fillColor: KineoColors.surfaceElevated,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: const BorderSide(color: KineoColors.hairline),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: const BorderSide(color: KineoColors.hairline),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: const BorderSide(color: KineoColors.red),
                ),
              ),
              onSubmitted: _submitKeyword,
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => setState(() => _editingKeyword = false),
                  style: TextButton.styleFrom(
                    foregroundColor: KineoColors.textSecondary,
                    visualDensity: VisualDensity.compact,
                  ),
                  child: const Text('返回', style: TextStyle(fontSize: 12)),
                ),
                const SizedBox(width: 6),
                FilledButton(
                  key: const ValueKey('danmaku_popover_confirm_keyword'),
                  onPressed: () => _submitKeyword(_keywordCtrl.text),
                  style: FilledButton.styleFrom(
                    backgroundColor: KineoColors.red,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('确认屏蔽', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  void _submitKeyword(String raw) {
    final kw = raw.trim();
    if (kw.isEmpty) return;
    widget.onBlockKeyword?.call(kw);
  }
}

class _PopoverActionChip extends StatelessWidget {
  const _PopoverActionChip({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.accent = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: accent
              ? KineoColors.red.withValues(alpha: 0.2)
              : KineoColors.surfaceElevated,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: accent
                ? KineoColors.red.withValues(alpha: 0.65)
                : KineoColors.hairlineStrong,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 13.5,
              color: accent ? KineoColors.redHover : KineoColors.textPrimary,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                color: accent ? Colors.white : KineoColors.textPrimary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
