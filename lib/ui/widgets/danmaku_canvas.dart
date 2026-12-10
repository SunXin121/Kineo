import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/danmaku/danmaku_models.dart';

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

  static double estimateTextWidth(String text, double fontSize) {
    var units = 0.0;
    for (final rune in text.runes) {
      if (rune > 0xFFFF) {
        units += 1.15;
      } else if (rune >= 0x41 && rune <= 0x5A) {
        units += 0.64;
      } else if (rune < 0x80) {
        units += 0.54;
      } else {
        units += 1.03;
      }
    }
    return math.max(fontSize, units * fontSize);
  }

  static DanmakuLayoutResult layout({
    required List<DanmakuRenderItem> items,
    required double width,
    required double height,
    required DanmakuSettings settings,
  }) {
    if (width < 40 || height < 40 || items.isEmpty) {
      return DanmakuLayoutResult.empty;
    }

    final baseFont = settings.fontSize.clamp(18.0, 96.0);
    final scaledFont =
        math.max(13.0, ((baseFont * (height / 1080.0)) * 2.0).round() / 2.0);
    final lineHeight = (scaledFont * 1.28).roundToDouble();
    final topMargin = math.max(10.0, (height * 0.02).roundToDouble());
    final bottomMargin = math.max(24.0, (height * 0.05).roundToDouble());
    final fullH = math.max(lineHeight * 2, height - topMargin - bottomMargin);
    final usableH = fullH * settings.displayArea.clamp(0.15, 1.0);
    final scrollRows = math.max(2, (usableH / lineHeight).floor());
    final blockH = scrollRows * lineHeight;

    final posMode = settings.displayPosition.trim().toLowerCase();
    final double scrollStartY;
    if (posMode == 'middle' || posMode == 'center') {
      scrollStartY = topMargin + math.max(0.0, ((fullH - blockH) / 2).roundToDouble());
    } else if (posMode == 'bottom') {
      scrollStartY = math.max(
        topMargin,
        (height - bottomMargin - blockH).roundToDouble(),
      );
    } else {
      scrollStartY = topMargin;
    }

    final fixedRows = math.max(2, ((height * 0.42) / lineHeight).floor());
    final scrollTrackFreeAt = List<double>.filled(scrollRows, double.negativeInfinity);
    final topTrackFreeAt = List<double>.filled(fixedRows, double.negativeInfinity);
    final bottomTrackFreeAt = List<double>.filled(fixedRows, double.negativeInfinity);

    final durationSec = settings.durationSec.clamp(4.0, 24.0);
    final refSpan = width + scaledFont * 6.0;
    final pxPerSec = refSpan / durationSec;
    final gapPx = scaledFont * 1.15;
    final shift = settings.timeShiftSec;

    final placed = <PlacedDanmaku>[];
    for (var i = 0; i < items.length; i++) {
      final it = items[i];
      final start = it.t + shift;
      if (!start.isFinite || start < 0) continue;

      final mode = it.m;
      if (mode == 4 && settings.blockBottom) continue;
      if (mode == 5 && settings.blockTop) continue;
      if (mode != 4 && mode != 5 && settings.blockScroll) continue;
      if (settings.blockColor && (it.c & 0xFFFFFF) != 0xFFFFFF) continue;

      final estW = estimateTextWidth(it.s, scaledFont);

      if (mode == 5) {
        var row = -1;
        for (var r = 0; r < fixedRows; r++) {
          if (start >= topTrackFreeAt[r]) {
            row = r;
            break;
          }
        }
        if (row < 0) continue;
        final end = start + fixedDurationSec;
        topTrackFreeAt[row] = end;
        placed.add(
          PlacedDanmaku(
            index: i,
            item: it,
            start: start,
            end: end,
            y: topMargin + row * lineHeight + lineHeight / 2,
            xStart: width / 2,
            pxPerSec: 0,
            isFixed: true,
            estWidth: estW,
          ),
        );
      } else if (mode == 4) {
        var row = -1;
        for (var r = 0; r < fixedRows; r++) {
          if (start >= bottomTrackFreeAt[r]) {
            row = r;
            break;
          }
        }
        if (row < 0) continue;
        final end = start + fixedDurationSec;
        bottomTrackFreeAt[row] = end;
        placed.add(
          PlacedDanmaku(
            index: i,
            item: it,
            start: start,
            end: end,
            y: height - bottomMargin - row * lineHeight - lineHeight / 2,
            xStart: width / 2,
            pxPerSec: 0,
            isFixed: true,
            estWidth: estW,
          ),
        );
      } else {
        var row = -1;
        for (var r = 0; r < scrollRows; r++) {
          if (start >= scrollTrackFreeAt[r]) {
            row = r;
            break;
          }
        }
        if (row < 0) continue;
        final tailEnterDur = (estW + gapPx) / pxPerSec;
        scrollTrackFreeAt[row] = start + tailEnterDur;
        final safeW = estW * 1.2 + scaledFont * 2.0;
        final end = start + (width + safeW) / pxPerSec;
        placed.add(
          PlacedDanmaku(
            index: i,
            item: it,
            start: start,
            end: end,
            y: scrollStartY + row * lineHeight + lineHeight / 2,
            xStart: width + 4.0,
            pxPerSec: pxPerSec,
            isFixed: false,
            estWidth: estW,
          ),
        );
      }
    }

    final prefixMaxEnd = List<double>.filled(placed.length, 0.0);
    var runningMax = 0.0;
    for (var i = 0; i < placed.length; i++) {
      if (placed[i].end > runningMax) {
        runningMax = placed[i].end;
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

  /// Auto-contrast outline color per BT.601 luma (< 34 -> white, else black).
  static Color strokeColorForRgb(int rgb) {
    final r = (rgb >> 16) & 0xFF;
    final g = (rgb >> 8) & 0xFF;
    final b = rgb & 0xFF;
    final luma = 0.299 * r + 0.587 * g + 0.114 * b;
    return luma < 34 ? Colors.white : Colors.black;
  }
}

class _CachedTextPainters {
  const _CachedTextPainters({
    required this.fill,
    required this.stroke,
    required this.width,
  });

  final TextPainter fill;
  final TextPainter? stroke;
  final double width;
}

/// High-performance 60fps Flutter `CustomPainter` + `Ticker` danmaku renderer
/// ported from `moontv-desktop/src/components/DanmakuCanvas.tsx`.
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

  // Cached layout & active TextPainter pool
  DanmakuLayoutResult _layout = DanmakuLayoutResult.empty;
  Size _layoutSize = Size.zero;
  List<DanmakuRenderItem>? _layoutItems;
  DanmakuSettings? _layoutSettings;
  final Map<int, _CachedTextPainters> _painterCache = {};
  double _cachedOutlineWidth = -1;
  double _cachedFontSize = -1;
  int _cachedAlpha = -1;
  bool _cachedBold = true;
  String _cachedFontName = '';

  static const int _maxPainterCache = 240;

  double get _effectivePositionSec {
    final listenable = widget.positionListenable;
    if (listenable != null) {
      return listenable.value.inMicroseconds / 1000000.0;
    }
    return widget.positionSec;
  }

  @override
  void initState() {
    super.initState();
    _currentSpeed = widget.speed;
    _resetClock(_effectivePositionSec);
    widget.positionListenable?.addListener(_handlePositionListenable);
    _ticker = createTicker(_onTick);
    _syncTickerState();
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
    if (!widget.isPlaying) {
      _anchorVideoSec = reportedSec;
      _anchorMicros = nowMicros;
      _lastDrawnSec = reportedSec;
      _clockNotifier.value = reportedSec;
    } else {
      final predicted = _sampleClock(nowMicros);
      final err = reportedSec - predicted;
      if (err.abs() > 0.42) {
        _anchorVideoSec = reportedSec;
        _anchorMicros = nowMicros;
        _lastDrawnSec = reportedSec;
        _clockNotifier.value = reportedSec;
      } else if (err.abs() > 0.04) {
        var nudged = predicted + err * 0.18;
        if (err < 0 && nudged < _lastDrawnSec) {
          nudged = _lastDrawnSec;
        }
        _anchorVideoSec = nudged;
        _anchorMicros = nowMicros;
      }
    }
  }

  @override
  void didUpdateWidget(covariant DanmakuCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.positionListenable != widget.positionListenable) {
      oldWidget.positionListenable?.removeListener(_handlePositionListenable);
      widget.positionListenable?.addListener(_handlePositionListenable);
    }

    final nowMicros = DateTime.now().microsecondsSinceEpoch;
    final currentPosSec = _effectivePositionSec;

    if (oldWidget.episodeKey != widget.episodeKey ||
        !identical(oldWidget.items, widget.items)) {
      _painterCache.clear();
      _layoutItems = null;
      _resetClock(currentPosSec);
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
        _clockNotifier.value = _anchorVideoSec;
      } else {
        final drift = (currentPosSec - _anchorVideoSec).abs();
        if (drift > 0.4) {
          _anchorVideoSec = currentPosSec;
        }
        _anchorMicros = nowMicros;
        _lastProgressMicros = nowMicros;
      }
    }

    _syncReportedPosition(currentPosSec, nowMicros);

    if (widget.seekPreviewSec != null) {
      _clockNotifier.value = widget.seekPreviewSec!;
    }

    _syncTickerState();
  }

  void _resetClock(double sec) {
    final nowMicros = DateTime.now().microsecondsSinceEpoch;
    _anchorVideoSec = sec;
    _anchorMicros = nowMicros;
    _lastProgressMicros = nowMicros;
    _lastReportedPos = sec;
    _lastDrawnSec = sec;
    _clockNotifier.value = sec;
  }

  double _sampleClock(int nowMicros) {
    if (!widget.isPlaying) return _anchorVideoSec;
    final dtSec = (nowMicros - _anchorMicros) / 1000000.0;
    return math.max(0.0, _anchorVideoSec + dtSec * _currentSpeed);
  }

  void _syncTickerState() {
    final shouldTick = widget.visible &&
        widget.items.isNotEmpty &&
        widget.isPlaying &&
        widget.seekPreviewSec == null;
    if (shouldTick && !_ticker.isActive) {
      _ticker.start();
    } else if (!shouldTick && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _onTick(Duration elapsed) {
    if (!mounted) return;
    final nowMicros = DateTime.now().microsecondsSinceEpoch;
    // Freeze clock if player stalls / buffers for > 900ms without advancing.
    if (nowMicros - _lastProgressMicros > 900000) {
      return;
    }
    final t = _sampleClock(nowMicros);
    if (t >= _lastDrawnSec) {
      _lastDrawnSec = t;
      _clockNotifier.value = t;
    }
  }

  void _ensureLayout(Size size) {
    final settingsChanged = _layoutSettings == null ||
        _layoutSettings!.fontSize != widget.settings.fontSize ||
        _layoutSettings!.durationSec != widget.settings.durationSec ||
        _layoutSettings!.displayArea != widget.settings.displayArea ||
        _layoutSettings!.displayPosition != widget.settings.displayPosition ||
        _layoutSettings!.timeShiftSec != widget.settings.timeShiftSec ||
        _layoutSettings!.blockTop != widget.settings.blockTop ||
        _layoutSettings!.blockBottom != widget.settings.blockBottom ||
        _layoutSettings!.blockScroll != widget.settings.blockScroll ||
        _layoutSettings!.blockColor != widget.settings.blockColor;

    if (!settingsChanged &&
        identical(_layoutItems, widget.items) &&
        (_layoutSize.width - size.width).abs() < 1.0 &&
        (_layoutSize.height - size.height).abs() < 1.0) {
      return;
    }

    _layoutSize = size;
    _layoutItems = widget.items;
    _layoutSettings = widget.settings;
    _layout = DanmakuLayoutEngine.layout(
      items: widget.items,
      width: size.width,
      height: size.height,
      settings: widget.settings,
    );
  }

  _CachedTextPainters _getOrBuildPainter(
    PlacedDanmaku p,
    double scaledFont,
    double outlineWidth,
    int alpha,
  ) {
    final fontName = widget.settings.fontName.trim();
    if ((_cachedFontSize - scaledFont).abs() > 0.05 ||
        (_cachedOutlineWidth - outlineWidth).abs() > 0.05 ||
        _cachedAlpha != alpha ||
        _cachedBold != widget.settings.bold ||
        _cachedFontName != fontName) {
      _painterCache.clear();
      _cachedFontSize = scaledFont;
      _cachedOutlineWidth = outlineWidth;
      _cachedAlpha = alpha;
      _cachedBold = widget.settings.bold;
      _cachedFontName = fontName;
    }

    final existing = _painterCache[p.index];
    if (existing != null) return existing;

    if (_painterCache.length >= _maxPainterCache) {
      final firstKey = _painterCache.keys.first;
      _painterCache.remove(firstKey);
    }

    final color = Color(((alpha & 0xFF) << 24) | (p.item.c & 0xFFFFFF));
    final weight = widget.settings.bold ? FontWeight.w700 : FontWeight.w500;
    final family = fontName.isNotEmpty ? fontName : null;

    final fill = TextPainter(
      text: TextSpan(
        text: p.item.s,
        style: TextStyle(
          color: color,
          fontSize: scaledFont,
          fontWeight: weight,
          fontFamily: family,
          height: 1.0,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();

    TextPainter? stroke;
    if (outlineWidth > 0.2) {
      final baseStroke = DanmakuLayoutEngine.strokeColorForRgb(p.item.c);
      final strokePaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = outlineWidth * 2.0
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round
        ..color = baseStroke.withAlpha(alpha);
      stroke = TextPainter(
        text: TextSpan(
          text: p.item.s,
          style: TextStyle(
            foreground: strokePaint,
            fontSize: scaledFont,
            fontWeight: weight,
            fontFamily: family,
            height: 1.0,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();
    }

    final entry = _CachedTextPainters(
      fill: fill,
      stroke: stroke,
      width: fill.width,
    );
    _painterCache[p.index] = entry;
    return entry;
  }

  @override
  void dispose() {
    widget.positionListenable?.removeListener(_handlePositionListenable);
    _ticker.dispose();
    _clockNotifier.dispose();
    _painterCache.clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.visible || widget.items.isEmpty) {
      return const SizedBox.shrink();
    }
    final opacity = widget.settings.opacity.clamp(0.05, 1.0);
    final alpha = (opacity * 255).round().clamp(13, 255);
    return IgnorePointer(
      child: LayoutBuilder(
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
                layout: _layout,
                outlineSetting: widget.settings.outline,
                alpha: alpha,
                getPainter: _getOrBuildPainter,
                pruneInactive: (activeIndices) {
                  if (_painterCache.length > activeIndices.length + 64) {
                    _painterCache.removeWhere(
                      (key, _) => !activeIndices.contains(key),
                    );
                  }
                },
              ),
            ),
          );
        },
      ),
    );
  }
}

class _DanmakuPainter extends CustomPainter {
  _DanmakuPainter({
    required Listenable repaint,
    required this.getTimeSec,
    required this.layout,
    required this.outlineSetting,
    required this.alpha,
    required this.getPainter,
    required this.pruneInactive,
  }) : super(repaint: repaint);

  final double Function() getTimeSec;
  final DanmakuLayoutResult layout;
  final double outlineSetting;
  final int alpha;
  final _CachedTextPainters Function(
    PlacedDanmaku p,
    double scaledFont,
    double outlineWidth,
    int alpha,
  ) getPainter;
  final void Function(Set<int> activeIndices) pruneInactive;

  @override
  void paint(Canvas canvas, Size size) {
    final placed = layout.placed;
    if (placed.isEmpty || size.width < 40 || size.height < 40) return;

    final t = getTimeSec();
    final upper = DanmakuLayoutEngine.upperBoundStart(placed, t);
    if (upper <= 0) return;

    final rawOutline = outlineSetting.clamp(0.0, 5.0);
    final outlineWidth = rawOutline > 0
        ? math.max(0.75, rawOutline * (size.height / 1080.0))
        : 0.0;

    final scrollActive = <PlacedDanmaku>[];
    final fixedActive = <PlacedDanmaku>[];
    final activeIndices = <int>{};

    for (var i = upper - 1; i >= 0; i--) {
      if (layout.prefixMaxEnd[i] < t) break;
      final p = placed[i];
      if (t >= p.start && t <= p.end) {
        if (p.isFixed) {
          fixedActive.add(p);
        } else {
          scrollActive.add(p);
        }
        activeIndices.add(p.index);
      }
    }

    if (scrollActive.isEmpty && fixedActive.isEmpty) return;

    canvas.save();
    canvas.clipRect(Offset.zero & size);

    // Layer 1: Scrolling comments (chronological order)
    for (var i = scrollActive.length - 1; i >= 0; i--) {
      final p = scrollActive[i];
      final cached = getPainter(p, layout.scaledFont, outlineWidth, alpha);
      final x = p.xStart - (t - p.start) * p.pxPerSec;
      if (x + cached.width < -12 || x > size.width + 12) continue;
      final topY = p.y - cached.fill.height / 2;
      cached.stroke?.paint(canvas, Offset(x, topY));
      cached.fill.paint(canvas, Offset(x, topY));
    }

    // Layer 2: Fixed top/bottom comments on top
    for (var i = fixedActive.length - 1; i >= 0; i--) {
      final p = fixedActive[i];
      final cached = getPainter(p, layout.scaledFont, outlineWidth, alpha);
      final double x = (p.xStart - cached.width / 2)
          .clamp(
            4.0,
            math.max(4.0, size.width - cached.width - 4.0),
          )
          .toDouble();
      final topY = p.y - cached.fill.height / 2;
      cached.stroke?.paint(canvas, Offset(x, topY));
      cached.fill.paint(canvas, Offset(x, topY));
    }

    canvas.restore();
    pruneInactive(activeIndices);
  }

  @override
  bool shouldRepaint(covariant _DanmakuPainter oldDelegate) {
    return !identical(oldDelegate.layout, layout) ||
        oldDelegate.outlineSetting != outlineSetting ||
        oldDelegate.alpha != alpha;
  }
}
