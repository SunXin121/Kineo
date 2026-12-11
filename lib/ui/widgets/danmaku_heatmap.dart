import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../core/danmaku/danmaku_models.dart';
import '../theme/kineo_theme.dart';

class _MemoizedHeatmapGeometry {
  _MemoizedHeatmapGeometry({
    required this.buckets,
    required this.size,
    required this.remainPicture,
    required this.playedPicture,
  });

  final List<double> buckets;
  final Size size;
  final ui.Picture remainPicture;
  final ui.Picture playedPicture;

  void dispose() {
    remainPicture.dispose();
    playedPicture.dispose();
  }

  static Path buildCurvePath(List<double> buckets, Size size) {
    final n = buckets.length;
    final h = size.height;
    final w = size.width;
    final path = Path()..moveTo(0, h);
    if (n == 0) return path;

    final usableH = h - 3.0;
    double pointX(int i) => n == 1 ? w * 0.5 : (i / (n - 1)) * w;
    double pointY(int i) {
      final v = buckets[i].clamp(0.0, 1.0);
      return h - math.max(1.5, v * usableH);
    }

    var curX = pointX(0);
    var curY = pointY(0);
    path.lineTo(curX, curY);

    for (var i = 0; i < n - 1; i++) {
      final nextX = pointX(i + 1);
      final nextY = pointY(i + 1);
      path.quadraticBezierTo(
        curX,
        curY,
        (curX + nextX) * 0.5,
        (curY + nextY) * 0.5,
      );
      curX = nextX;
      curY = nextY;
    }

    path
      ..lineTo(curX, curY)
      ..lineTo(w, h)
      ..close();
    return path;
  }

  static _MemoizedHeatmapGeometry bake(List<double> buckets, Size size) {
    final path = buildCurvePath(buckets, size);
    final rect = Offset.zero & size;

    final remainRecorder = ui.PictureRecorder();
    final remainCanvas = Canvas(remainRecorder, rect);
    final remainPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Colors.white.withValues(alpha: 0.34),
          Colors.white.withValues(alpha: 0.06),
        ],
      ).createShader(rect);
    remainCanvas.drawPath(path, remainPaint);
    final remainPicture = remainRecorder.endRecording();

    final playedRecorder = ui.PictureRecorder();
    final playedCanvas = Canvas(playedRecorder, rect);
    final playedPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          KineoColors.red.withValues(alpha: 0.78),
          KineoColors.red.withValues(alpha: 0.14),
        ],
      ).createShader(rect);
    playedCanvas.drawPath(path, playedPaint);
    final playedPicture = playedRecorder.endRecording();

    return _MemoizedHeatmapGeometry(
      buckets: buckets,
      size: size,
      remainPicture: remainPicture,
      playedPicture: playedPicture,
    );
  }
}

/// Smooth quadratic-Bezier danmaku density heatmap rendered directly above
/// the player progress slider, ported from `moontv-desktop/src/components/CustomHeatmap.tsx`.
///
/// Pre-bakes the Bezier curve and gradient shaders into memoized `ui.Picture`s
/// once per `(buckets, Size)` so playback position ticks only move a zero-allocation
/// clip playhead inside an isolated `RepaintBoundary`.
class DanmakuHeatmap extends StatefulWidget {
  const DanmakuHeatmap({
    super.key,
    required this.data,
    required this.positionSec,
    required this.durationSec,
    required this.onSeek,
    this.height = 28.0,
  });

  final DanmakuHeatmapData data;
  final double positionSec;
  final double durationSec;
  final ValueChanged<double> onSeek;
  final double height;

  @override
  State<DanmakuHeatmap> createState() => _DanmakuHeatmapState();
}

class _DanmakuHeatmapState extends State<DanmakuHeatmap> {
  double? _hoverRatio;
  _MemoizedHeatmapGeometry? _geometry;

  static String _intensityLabel(double val) {
    if (val >= 0.8) return '高能';
    if (val >= 0.5) return '密集';
    if (val >= 0.2) return '适中';
    return '平稳';
  }

  static bool _sameBuckets(List<double> a, List<double> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  _MemoizedHeatmapGeometry _ensureGeometry(List<double> buckets, Size size) {
    final existing = _geometry;
    if (existing != null &&
        (existing.size.width - size.width).abs() < 0.5 &&
        (existing.size.height - size.height).abs() < 0.5 &&
        _sameBuckets(existing.buckets, buckets)) {
      return existing;
    }
    existing?.dispose();
    final baked = _MemoizedHeatmapGeometry.bake(buckets, size);
    _geometry = baked;
    return baked;
  }

  @override
  void dispose() {
    _geometry?.dispose();
    _geometry = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final buckets = widget.data.buckets;
    if (buckets.isEmpty || widget.data.maxCount <= 0) {
      return const SizedBox.shrink();
    }

    final effectiveDur = widget.durationSec > 1.0
        ? widget.durationSec
        : widget.data.durationSec;
    final playedRatio = effectiveDur > 0
        ? (widget.positionSec / effectiveDur).clamp(0.0, 1.0)
        : 0.0;

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        if (w <= 10 || !w.isFinite) return const SizedBox.shrink();

        final paintSize = Size(w, widget.height);
        final geometry = _ensureGeometry(buckets, paintSize);

        String? tooltipText;
        double tooltipLeft = 0;
        if (_hoverRatio != null) {
          final ratio = _hoverRatio!.clamp(0.0, 1.0);
          final idx = (ratio * buckets.length)
              .floor()
              .clamp(0, buckets.length - 1);
          final sec = (ratio * effectiveDur).round();
          final count = idx < widget.data.rawCounts.length
              ? widget.data.rawCounts[idx]
              : 0;
          tooltipText =
              '${formatPlaybackTime(sec * 1000)} · ${_intensityLabel(buckets[idx])} ($count条)';
          tooltipLeft = (ratio * w - 70).clamp(0.0, math.max(0.0, w - 148));
        }

        return SizedBox(
          height: widget.height + 24,
          child: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.bottomCenter,
            children: [
              if (tooltipText != null)
                Positioned(
                  left: tooltipLeft,
                  bottom: widget.height + 4,
                  child: IgnorePointer(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xE60A0B0E),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: KineoColors.hairlineStrong),
                      ),
                      child: Text(
                        tooltipText,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: widget.height,
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  onHover: (e) {
                    final next = (e.localPosition.dx / w).clamp(0.0, 1.0);
                    if (_hoverRatio == null ||
                        ((next - _hoverRatio!).abs() * w >= 0.5)) {
                      setState(() => _hoverRatio = next);
                    }
                  },
                  onExit: (_) {
                    if (_hoverRatio != null) {
                      setState(() => _hoverRatio = null);
                    }
                  },
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapDown: (d) {
                      final ratio = (d.localPosition.dx / w).clamp(0.0, 1.0);
                      widget.onSeek(ratio * effectiveDur);
                    },
                    child: RepaintBoundary(
                      child: CustomPaint(
                        size: paintSize,
                        painter: _HeatmapPainter(
                          geometry: geometry,
                          playedRatio: playedRatio,
                          hoverRatio: _hoverRatio,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _HeatmapPainter extends CustomPainter {
  const _HeatmapPainter({
    required this.geometry,
    required this.playedRatio,
    required this.hoverRatio,
  });

  final _MemoizedHeatmapGeometry geometry;
  final double playedRatio;
  final double? hoverRatio;

  static final Paint _hoverLinePaint = Paint()
    ..color = Colors.white.withValues(alpha: 0.65)
    ..strokeWidth = 1.0;

  @override
  void paint(Canvas canvas, Size size) {
    final splitX = (playedRatio * size.width).clamp(0.0, size.width);

    // Remaining region (pre-baked translucent white curve Picture)
    if (splitX < size.width) {
      canvas.save();
      canvas.clipRect(
        Rect.fromLTWH(splitX, 0, size.width - splitX, size.height),
      );
      canvas.drawPicture(geometry.remainPicture);
      canvas.restore();
    }

    // Played region (pre-baked Kineo crimson brand gradient curve Picture)
    if (splitX > 0.5) {
      canvas.save();
      canvas.clipRect(Rect.fromLTWH(0, 0, splitX, size.height));
      canvas.drawPicture(geometry.playedPicture);
      canvas.restore();
    }

    // Hover indicator vertical hairline
    if (hoverRatio != null) {
      final hx = (hoverRatio! * size.width).clamp(0.0, size.width);
      canvas.drawLine(Offset(hx, 0), Offset(hx, size.height), _hoverLinePaint);
    }
  }

  @override
  bool shouldRepaint(covariant _HeatmapPainter oldDelegate) {
    if (!identical(oldDelegate.geometry, geometry) ||
        oldDelegate.hoverRatio != hoverRatio) {
      return true;
    }
    return (oldDelegate.playedRatio - playedRatio).abs() *
            geometry.size.width >=
        0.5;
  }
}
