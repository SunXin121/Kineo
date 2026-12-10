import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/danmaku/danmaku_models.dart';
import '../theme/kineo_theme.dart';

/// Smooth quadratic-Bezier danmaku density heatmap rendered directly above
/// the player progress slider, ported from `moontv-desktop/src/components/CustomHeatmap.tsx`.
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

  static String _intensityLabel(double val) {
    if (val >= 0.8) return '高能';
    if (val >= 0.5) return '密集';
    if (val >= 0.2) return '适中';
    return '平稳';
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
        if (w <= 10) return const SizedBox.shrink();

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
                    setState(() {
                      _hoverRatio = (e.localPosition.dx / w).clamp(0.0, 1.0);
                    });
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
                    child: CustomPaint(
                      size: Size(w, widget.height),
                      painter: _HeatmapPainter(
                        buckets: buckets,
                        playedRatio: playedRatio,
                        hoverRatio: _hoverRatio,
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
    required this.buckets,
    required this.playedRatio,
    required this.hoverRatio,
  });

  final List<double> buckets;
  final double playedRatio;
  final double? hoverRatio;

  Path _buildCurvePath(Size size) {
    final n = buckets.length;
    final path = Path()..moveTo(0, size.height);
    if (n == 0) return path;

    final pts = <Offset>[];
    for (var i = 0; i < n; i++) {
      final x = n == 1 ? size.width / 2 : (i / (n - 1)) * size.width;
      final v = buckets[i].clamp(0.0, 1.0);
      final y = size.height - math.max(1.5, v * (size.height - 3.0));
      pts.add(Offset(x, y));
    }

    path.lineTo(pts.first.dx, pts.first.dy);
    for (var i = 0; i < pts.length - 1; i++) {
      final cur = pts[i];
      final next = pts[i + 1];
      final midX = (cur.dx + next.dx) / 2;
      final midY = (cur.dy + next.dy) / 2;
      path.quadraticBezierTo(cur.dx, cur.dy, midX, midY);
    }
    path.lineTo(pts.last.dx, pts.last.dy);
    path.lineTo(size.width, size.height);
    path.close();
    return path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final path = _buildCurvePath(size);
    final splitX = (playedRatio * size.width).clamp(0.0, size.width);

    // Remaining region (translucent white)
    canvas.save();
    canvas.clipRect(Rect.fromLTWH(splitX, 0, size.width - splitX, size.height));
    final remainPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Colors.white.withValues(alpha: 0.34),
          Colors.white.withValues(alpha: 0.06),
        ],
      ).createShader(Offset.zero & size);
    canvas.drawPath(path, remainPaint);
    canvas.restore();

    // Played region (Kineo crimson brand gradient)
    if (splitX > 0.5) {
      canvas.save();
      canvas.clipRect(Rect.fromLTWH(0, 0, splitX, size.height));
      final playedPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            KineoColors.red.withValues(alpha: 0.78),
            KineoColors.red.withValues(alpha: 0.14),
          ],
        ).createShader(Offset.zero & size);
      canvas.drawPath(path, playedPaint);
      canvas.restore();
    }

    // Hover indicator vertical hairline
    if (hoverRatio != null) {
      final hx = (hoverRatio! * size.width).clamp(0.0, size.width);
      final linePaint = Paint()
        ..color = Colors.white.withValues(alpha: 0.65)
        ..strokeWidth = 1.0;
      canvas.drawLine(Offset(hx, 0), Offset(hx, size.height), linePaint);
    }
  }

  @override
  bool shouldRepaint(covariant _HeatmapPainter oldDelegate) {
    return !identical(oldDelegate.buckets, buckets) ||
        (oldDelegate.playedRatio - playedRatio).abs() > 0.002 ||
        oldDelegate.hoverRatio != hoverRatio;
  }
}
