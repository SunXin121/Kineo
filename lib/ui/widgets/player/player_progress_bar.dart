import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../../core/danmaku/danmaku_models.dart';
import '../../../core/models/playback_models.dart';
import '../../../core/player/player_utils.dart';
import '../../theme/kineo_theme.dart';
import '../danmaku_heatmap.dart';

/// Custom Tencent-Video-grade cinema progress bar with buffered track,
/// intro/outro markers, MKV chapter ticks, AB-Loop highlight span, integrated
/// [DanmakuHeatmap], and hover/drag floating preview bubble.
///
/// Supports either plain [position]/[bufferedPosition] values or zero-jank
/// [positionListenable]/[bufferedListenable] streams via `Listenable.merge`.
class PlayerProgressBar extends StatefulWidget {
  const PlayerProgressBar({
    super.key,
    required this.duration,
    required this.onSeekEnd,
    this.position = Duration.zero,
    this.bufferedPosition = Duration.zero,
    this.positionListenable,
    this.bufferedListenable,
    this.onSeekStart,
    this.onSeekUpdate,
    this.skipConfig,
    this.introMarker,
    this.outroMarker,
    this.chapters = const [],
    this.abLoopStart,
    this.abLoopEnd,
    this.heatmapData,
    this.showHeatmap = true,
    this.showTimeLabels = true,
    this.compact = false,
    this.previewBuilder,
  });

  final Duration duration;
  final Duration position;
  final Duration bufferedPosition;
  final ValueListenable<Duration>? positionListenable;
  final ValueListenable<Duration>? bufferedListenable;

  final ValueChanged<Duration>? onSeekStart;
  final ValueChanged<Duration>? onSeekUpdate;
  final ValueChanged<Duration> onSeekEnd;

  /// Optional intro/outro configuration; automatically derives intro and outro
  /// track markers when active.
  final SkipIntroOutroConfig? skipConfig;

  /// Explicit intro end position override (takes precedence over [skipConfig]).
  final Duration? introMarker;

  /// Explicit outro start position override (takes precedence over [skipConfig]).
  final Duration? outroMarker;

  /// Chapter markers rendered as crisp tick notches along the track.
  final List<PlayerChapter> chapters;

  /// AB-Loop start (A) and end (B) positions.
  final Duration? abLoopStart;
  final Duration? abLoopEnd;

  /// Optional danmaku density heatmap rendered seamlessly above the track.
  final DanmakuHeatmapData? heatmapData;
  final bool showHeatmap;

  final bool showTimeLabels;
  final bool compact;

  /// Optional custom preview widget (e.g. thumbnail preview) embedded inside
  /// the hover/drag floating bubble.
  final Widget Function(BuildContext context, Duration target)? previewBuilder;

  @override
  State<PlayerProgressBar> createState() => _PlayerProgressBarState();
}

class _PlayerProgressBarState extends State<PlayerProgressBar> {
  bool _isDragging = false;
  bool _isHovering = false;
  double _dragRatio = 0.0;
  Duration _dragStartPosition = Duration.zero;
  double? _hoverRatio;

  Duration get _effectivePosition =>
      widget.positionListenable?.value ?? widget.position;

  Duration get _effectiveBuffered =>
      widget.bufferedListenable?.value ?? widget.bufferedPosition;

  double get _totalMs => math.max(0, widget.duration.inMilliseconds).toDouble();

  Duration _ratioToDuration(double ratio) {
    if (_totalMs <= 0) return Duration.zero;
    return Duration(milliseconds: (ratio.clamp(0.0, 1.0) * _totalMs).round());
  }

  double _durationToRatio(Duration d) {
    if (_totalMs <= 0) return 0.0;
    return (d.inMilliseconds / _totalMs).clamp(0.0, 1.0);
  }

  double? _resolveIntroRatio() {
    if (_totalMs <= 0) return null;
    final explicit = widget.introMarker;
    if (explicit != null && explicit.inMilliseconds > 0) {
      return _durationToRatio(explicit);
    }
    final cfg = widget.skipConfig;
    if (cfg != null && cfg.enabled && cfg.hasIntro) {
      return (cfg.introMs / _totalMs).clamp(0.0, 1.0);
    }
    return null;
  }

  double? _resolveOutroRatio() {
    if (_totalMs <= 0) return null;
    final explicit = widget.outroMarker;
    if (explicit != null && explicit.inMilliseconds > 0) {
      return _durationToRatio(explicit);
    }
    final cfg = widget.skipConfig;
    if (cfg != null && cfg.enabled && cfg.hasOutro) {
      final triggerMs = cfg.outroTriggerMs(widget.duration.inMilliseconds);
      if (triggerMs != null) {
        return (triggerMs / _totalMs).clamp(0.0, 1.0);
      }
    }
    return null;
  }

  String? _chapterTitleFor(Duration target) {
    if (widget.chapters.isEmpty) return null;
    PlayerChapter? match;
    for (final c in widget.chapters) {
      if (c.start <= target) {
        if (match == null || c.start >= match.start) {
          match = c;
        }
      }
    }
    return match?.title;
  }

  String _formatSignedDelta(Duration target, Duration anchor) {
    final diffMs = target.inMilliseconds - anchor.inMilliseconds;
    final sign = diffMs >= 0 ? '+' : '-';
    return '$sign${formatPlaybackTime(diffMs.abs())}';
  }

  void _beginDrag(double localDx, double trackWidth) {
    if (_totalMs <= 0 || trackWidth <= 0) return;
    final ratio = (localDx / trackWidth).clamp(0.0, 1.0);
    final target = _ratioToDuration(ratio);
    setState(() {
      _isDragging = true;
      _dragRatio = ratio;
      _dragStartPosition = _effectivePosition;
    });
    widget.onSeekStart?.call(target);
  }

  void _updateDrag(double localDx, double trackWidth) {
    if (!_isDragging || _totalMs <= 0 || trackWidth <= 0) return;
    final ratio = (localDx / trackWidth).clamp(0.0, 1.0);
    final target = _ratioToDuration(ratio);
    if ((ratio - _dragRatio).abs() * trackWidth >= 0.4) {
      setState(() => _dragRatio = ratio);
    }
    widget.onSeekUpdate?.call(target);
  }

  void _endDrag() {
    if (!_isDragging) return;
    final target = _ratioToDuration(_dragRatio);
    setState(() => _isDragging = false);
    widget.onSeekEnd(target);
  }

  void _tapSeek(double localDx, double trackWidth) {
    if (_totalMs <= 0 || trackWidth <= 0) return;
    final ratio = (localDx / trackWidth).clamp(0.0, 1.0);
    final target = _ratioToDuration(ratio);
    widget.onSeekStart?.call(target);
    widget.onSeekEnd(target);
  }

  @override
  Widget build(BuildContext context) {
    final listenables = <Listenable>[
      if (widget.positionListenable != null) widget.positionListenable!,
      if (widget.bufferedListenable != null) widget.bufferedListenable!,
    ];

    if (listenables.isEmpty) {
      return _buildBody(context);
    }

    return AnimatedBuilder(
      animation: Listenable.merge(listenables),
      builder: (context, _) => _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    final pos = _isDragging
        ? _ratioToDuration(_dragRatio)
        : _effectivePosition;
    final buffered = _effectiveBuffered;

    final playedRatio = _isDragging ? _dragRatio : _durationToRatio(pos);
    final bufferedRatio = _durationToRatio(buffered);
    final introRatio = _resolveIntroRatio();
    final outroRatio = _resolveOutroRatio();
    final abARatio = widget.abLoopStart != null
        ? _durationToRatio(widget.abLoopStart!)
        : null;
    final abBRatio = widget.abLoopEnd != null
        ? _durationToRatio(widget.abLoopEnd!)
        : null;
    final chapterRatios = _totalMs > 0 && widget.chapters.isNotEmpty
        ? widget.chapters
            .map((c) => _durationToRatio(c.start))
            .where((r) => r > 0.002 && r < 0.998)
            .toList(growable: false)
        : const <double>[];

    final hasHeatmap = widget.showHeatmap &&
        widget.heatmapData != null &&
        widget.heatmapData!.maxCount > 0;

    final timeFontSize = widget.compact ? 10.5 : 11.5;
    final labelWidth = widget.showTimeLabels
        ? (widget.duration.inHours > 0
            ? (widget.compact ? 48.0 : 54.0)
            : (widget.compact ? 38.0 : 44.0))
        : 0.0;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (hasHeatmap)
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: widget.showTimeLabels ? labelWidth + 8.0 : 0.0,
            ),
            child: DanmakuHeatmap(
              data: widget.heatmapData!,
              positionSec: pos.inMilliseconds / 1000.0,
              durationSec: _totalMs / 1000.0,
              height: widget.compact ? 22.0 : 28.0,
              onSeek: (sec) {
                final target = Duration(milliseconds: (sec * 1000).round());
                widget.onSeekStart?.call(target);
                widget.onSeekEnd(target);
              },
            ),
          ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            if (widget.showTimeLabels) ...[
              SizedBox(
                width: labelWidth,
                child: Text(
                  formatPlaybackTime(pos.inMilliseconds),
                  key: const ValueKey('progress_current_time'),
                  textAlign: TextAlign.left,
                  style: TextStyle(
                    color: KineoColors.textPrimary,
                    fontSize: timeFontSize,
                    fontWeight: FontWeight.w500,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final trackW = math.max(1.0, constraints.maxWidth);
                  final activeRatio = _isDragging
                      ? _dragRatio
                      : (_isHovering ? _hoverRatio : null);
                  final previewTarget =
                      activeRatio != null ? _ratioToDuration(activeRatio) : null;
                  final previewChapter = previewTarget != null
                      ? _chapterTitleFor(previewTarget)
                      : null;
                  final previewDelta = (_isDragging && previewTarget != null)
                      ? _formatSignedDelta(previewTarget, _dragStartPosition)
                      : null;

                  return SizedBox(
                    height: widget.compact ? 28.0 : 32.0,
                    child: Stack(
                      clipBehavior: Clip.none,
                      alignment: Alignment.center,
                      children: [
                        // Floating hover / drag preview bubble
                        if (activeRatio != null &&
                            previewTarget != null &&
                            _totalMs > 0)
                          _buildPreviewBubble(
                            context: context,
                            ratio: activeRatio,
                            trackWidth: trackW,
                            target: previewTarget,
                            deltaText: previewDelta,
                            chapterTitle: previewChapter,
                          ),
                        // Interactive track hit area
                        MouseRegion(
                          cursor: SystemMouseCursors.click,
                          onEnter: (_) => setState(() => _isHovering = true),
                          onHover: (event) {
                            final r =
                                (event.localPosition.dx / trackW).clamp(0.0, 1.0);
                            if (_hoverRatio == null ||
                                (r - _hoverRatio!).abs() * trackW >= 0.5) {
                              setState(() {
                                _isHovering = true;
                                _hoverRatio = r;
                              });
                            }
                          },
                          onExit: (_) {
                            setState(() {
                              _isHovering = false;
                              _hoverRatio = null;
                            });
                          },
                          child: GestureDetector(
                            key: const ValueKey('player_progress_track'),
                            behavior: HitTestBehavior.opaque,
                            onTapUp: (d) => _tapSeek(d.localPosition.dx, trackW),
                            onHorizontalDragStart: (d) =>
                                _beginDrag(d.localPosition.dx, trackW),
                            onHorizontalDragUpdate: (d) =>
                                _updateDrag(d.localPosition.dx, trackW),
                            onHorizontalDragEnd: (_) => _endDrag(),
                            onHorizontalDragCancel: () {
                              if (_isDragging) {
                                setState(() => _isDragging = false);
                              }
                            },
                            child: RepaintBoundary(
                              child: CustomPaint(
                                size: Size(trackW, widget.compact ? 28.0 : 32.0),
                                painter: _CinemaProgressPainter(
                                  playedRatio: playedRatio,
                                  bufferedRatio: bufferedRatio,
                                  hoverRatio: _isHovering ? _hoverRatio : null,
                                  isExpanded: _isDragging || _isHovering,
                                  introRatio: introRatio,
                                  outroRatio: outroRatio,
                                  chapterRatios: chapterRatios,
                                  abARatio: abARatio,
                                  abBRatio: abBRatio,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
            if (widget.showTimeLabels) ...[
              const SizedBox(width: 8),
              SizedBox(
                width: labelWidth,
                child: Text(
                  formatPlaybackTime(widget.duration.inMilliseconds),
                  key: const ValueKey('progress_total_time'),
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    color: KineoColors.textSecondary,
                    fontSize: timeFontSize,
                    fontWeight: FontWeight.w500,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }

  Widget _buildPreviewBubble({
    required BuildContext context,
    required double ratio,
    required double trackWidth,
    required Duration target,
    required String? deltaText,
    required String? chapterTitle,
  }) {
    final customPreview = widget.previewBuilder?.call(context, target);
    final bubbleEstWidth = customPreview != null
        ? 164.0
        : (chapterTitle != null && chapterTitle.isNotEmpty ? 156.0 : 108.0);
    final left = (ratio * trackWidth - bubbleEstWidth * 0.5)
        .clamp(0.0, math.max(0.0, trackWidth - bubbleEstWidth))
        .toDouble();

    return Positioned(
      left: left,
      bottom: widget.compact ? 30.0 : 36.0,
      child: IgnorePointer(
        child: Container(
          key: const ValueKey('progress_preview_bubble'),
          constraints: BoxConstraints(
            minWidth: 72,
            maxWidth: math.max(168.0, bubbleEstWidth + 24.0),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: const Color(0xEB0A0B0E),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: KineoColors.hairlineStrong),
            boxShadow: const [
              BoxShadow(
                color: Color(0x99000000),
                blurRadius: 14,
                offset: Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (customPreview != null) ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: customPreview,
                ),
                const SizedBox(height: 5),
              ],
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    formatPlaybackTime(target.inMilliseconds),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                  if (deltaText != null) ...[
                    const SizedBox(width: 6),
                    Text(
                      deltaText,
                      style: const TextStyle(
                        color: KineoColors.gold,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ],
              ),
              if (chapterTitle != null && chapterTitle.trim().isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  chapterTitle.trim(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: KineoColors.textSecondary,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _CinemaProgressPainter extends CustomPainter {
  const _CinemaProgressPainter({
    required this.playedRatio,
    required this.bufferedRatio,
    required this.hoverRatio,
    required this.isExpanded,
    required this.introRatio,
    required this.outroRatio,
    required this.chapterRatios,
    required this.abARatio,
    required this.abBRatio,
  });

  final double playedRatio;
  final double bufferedRatio;
  final double? hoverRatio;
  final bool isExpanded;
  final double? introRatio;
  final double? outroRatio;
  final List<double> chapterRatios;
  final double? abARatio;
  final double? abBRatio;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final cy = size.height * 0.5;
    final trackH = isExpanded ? 5.6 : 3.6;
    final radius = Radius.circular(trackH * 0.5);
    final trackTop = cy - trackH * 0.5;

    // 1. Base background rail
    final baseRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(0, trackTop, w, trackH),
      radius,
    );
    canvas.drawRRect(
      baseRect,
      Paint()..color = Colors.white.withValues(alpha: 0.22),
    );

    // 2. Buffered progress track (rendered clearly behind played crimson track)
    final clampedBuf = bufferedRatio.clamp(0.0, 1.0);
    if (clampedBuf > 0.001) {
      final bufRect = RRect.fromRectAndRadius(
        Rect.fromLTWH(0, trackTop, w * clampedBuf, trackH),
        radius,
      );
      canvas.drawRRect(
        bufRect,
        Paint()..color = Colors.white.withValues(alpha: 0.44),
      );
    }

    // 3. Hover ghost preview fill (desktop)
    if (hoverRatio != null) {
      final hr = hoverRatio!.clamp(0.0, 1.0);
      if (hr > playedRatio) {
        final hoverRect = RRect.fromRectAndRadius(
          Rect.fromLTWH(w * playedRatio, trackTop, w * (hr - playedRatio), trackH),
          radius,
        );
        canvas.drawRRect(
          hoverRect,
          Paint()..color = Colors.white.withValues(alpha: 0.26),
        );
      }
    }

    // 4. Subtle intro & outro gold/amber highlight spans
    if (introRatio != null && introRatio! > 0.002) {
      final ix = w * introRatio!.clamp(0.0, 1.0);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(0, trackTop, ix, trackH),
          radius,
        ),
        Paint()..color = KineoColors.gold.withValues(alpha: 0.30),
      );
    }
    if (outroRatio != null && outroRatio! < 0.998) {
      final ox = w * outroRatio!.clamp(0.0, 1.0);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(ox, trackTop, w - ox, trackH),
          radius,
        ),
        Paint()..color = KineoColors.warning.withValues(alpha: 0.30),
      );
    }

    // 5. Played Kineo crimson track
    final clampedPlayed = playedRatio.clamp(0.0, 1.0);
    final playedX = w * clampedPlayed;
    if (playedX > 0.5) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(0, trackTop, playedX, trackH),
          radius,
        ),
        Paint()
          ..shader = const LinearGradient(
            colors: [KineoColors.red, KineoColors.redHover],
          ).createShader(Rect.fromLTWH(0, trackTop, math.max(1.0, playedX), trackH)),
      );
    }

    // 6. AB-Loop active highlight span + A/B endcaps
    if (abARatio != null && abBRatio != null) {
      final leftR = math.min(abARatio!, abBRatio!).clamp(0.0, 1.0);
      final rightR = math.max(abARatio!, abBRatio!).clamp(0.0, 1.0);
      if (rightR > leftR) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(
              w * leftR,
              trackTop - 0.5,
              w * (rightR - leftR),
              trackH + 1.0,
            ),
            radius,
          ),
          Paint()..color = KineoColors.gold.withValues(alpha: 0.72),
        );
      }
    }

    // 7. MKV Chapter tick notches
    if (chapterRatios.isNotEmpty) {
      final tickPaint = Paint()
        ..color = Colors.black.withValues(alpha: 0.72)
        ..strokeWidth = 1.6;
      for (final r in chapterRatios) {
        final cx = w * r;
        canvas.drawLine(
          Offset(cx, trackTop - 0.5),
          Offset(cx, trackTop + trackH + 0.5),
          tickPaint,
        );
      }
    }

    // 8. Intro & Outro crisp gold marker ticks
    if (introRatio != null && introRatio! > 0.002 && introRatio! < 0.998) {
      final ix = w * introRatio!;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(ix, cy), width: 3.0, height: trackH + 4.5),
          const Radius.circular(1.5),
        ),
        Paint()..color = KineoColors.gold,
      );
    }
    if (outroRatio != null && outroRatio! > 0.002 && outroRatio! < 0.998) {
      final ox = w * outroRatio!;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(ox, cy), width: 3.0, height: trackH + 4.5),
          const Radius.circular(1.5),
        ),
        Paint()..color = KineoColors.warning,
      );
    }

    // 9. AB-Loop A & B marker pins
    if (abARatio != null) {
      _drawAbPin(canvas, w * abARatio!.clamp(0.0, 1.0), cy, trackH, 'A');
    }
    if (abBRatio != null) {
      _drawAbPin(canvas, w * abBRatio!.clamp(0.0, 1.0), cy, trackH, 'B');
    }

    // 10. Playhead thumb with subtle outer halo
    final thumbRadius = isExpanded ? 7.2 : 5.2;
    final thumbX = playedX
        .clamp(thumbRadius, math.max(thumbRadius, w - thumbRadius))
        .toDouble();
    if (isExpanded) {
      canvas.drawCircle(
        Offset(thumbX, cy),
        thumbRadius + 4.0,
        Paint()..color = KineoColors.red.withValues(alpha: 0.28),
      );
    }
    canvas.drawCircle(
      Offset(thumbX, cy),
      thumbRadius,
      Paint()..color = Colors.white,
    );
    canvas.drawCircle(
      Offset(thumbX, cy),
      thumbRadius - 2.0,
      Paint()..color = KineoColors.red,
    );
  }

  void _drawAbPin(
    Canvas canvas,
    double x,
    double cy,
    double trackH,
    String label,
  ) {
    final pinPaint = Paint()..color = KineoColors.gold;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset(x, cy), width: 3.2, height: trackH + 6.0),
        const Radius.circular(1.6),
      ),
      pinPaint,
    );
    final tp = TextPainter(
      text: TextSpan(
        text: label,
        style: const TextStyle(
          color: KineoColors.gold,
          fontSize: 9,
          fontWeight: FontWeight.w800,
          height: 1.0,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(x - tp.width * 0.5, cy - trackH * 0.5 - 12.0));
    tp.dispose();
  }

  @override
  bool shouldRepaint(covariant _CinemaProgressPainter oldDelegate) {
    return oldDelegate.playedRatio != playedRatio ||
        oldDelegate.bufferedRatio != bufferedRatio ||
        oldDelegate.hoverRatio != hoverRatio ||
        oldDelegate.isExpanded != isExpanded ||
        oldDelegate.introRatio != introRatio ||
        oldDelegate.outroRatio != outroRatio ||
        oldDelegate.abARatio != abARatio ||
        oldDelegate.abBRatio != abBRatio ||
        oldDelegate.chapterRatios.length != chapterRatios.length;
  }
}
