import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/kineo_theme.dart';

enum _GestureDragMode {
  none,
  horizontalSeek,
  brightness,
  volume,
  liveChannelSwipe,
  pinchZoom,
}

enum _HudKind {
  none,
  brightness,
  volume,
  seek,
  liveSwipe,
}

/// Full Tencent-Video-grade player gesture, lock-screen, pinch-to-zoom, and
/// mouse-wheel interaction layer.
///
/// Supports:
/// - Single tap: toggles OSD (or flashes the unlock button when [isLocked]).
/// - Optional tap interception ([onInterceptTap]) so tapping an active danmaku
///   comment never steals normal OSD taps on empty video area.
/// - Double tap: left 30% `-10s`, right 30% `+10s`, center play/pause (mobile)
///   or fullscreen toggle (desktop).
/// - Long-press hold: temporary 2x/3x speed boost with animated top-center
///   glowing pill (disabled when [isLocked] or [isLiveMode]).
/// - Horizontal drag: smooth relative seek preview with center time/delta/
///   chapter card.
/// - Left-half vertical drag: brightness adjustment (`0.0..1.0`) with HUD.
/// - Right-half vertical drag: volume adjustment (`0..maxVolume`) with HUD.
/// - Live mode vertical swipe: switches live channel via [onSwipeChannelDelta].
/// - Two-finger pinch-to-zoom (`0.5x..3.0x`) with floating reset badge.
/// - Desktop mouse wheel scroll: fine volume control with HUD.
/// - Left-edge screen lock button blocking all accidental gestures when locked.
class PlayerGestureLayer extends StatefulWidget {
  const PlayerGestureLayer({
    super.key,
    required this.isLocked,
    required this.isLiveMode,
    this.allowTimelineGestures,
    required this.isDesktop,
    required this.osdVisible,
    required this.currentPosition,
    required this.totalDuration,
    required this.currentBrightness,
    required this.currentVolume,
    this.maxVolume = 200.0,
    this.longPressSpeed = 2.0,
    this.currentZoom = 1.0,
    this.minZoom = 0.5,
    this.maxZoom = 3.0,
    this.showLockButton = false,
    this.enableMouseWheelVolume = true,
    this.volumeWheelStep = 5.0,
    this.seekStepSeconds = 10,
    this.onInterceptTap,
    this.onTapToggleOsd,
    this.onTogglePlayPause,
    this.onToggleFullscreen,
    this.onSeekRelative,
    this.onHorizontalSeekStart,
    this.onHorizontalSeekUpdate,
    this.onHorizontalSeekEnd,
    this.onLongPressSpeedStart,
    this.onLongPressSpeedEnd,
    this.onBrightnessChanged,
    this.onVolumeChanged,
    this.onSwipeChannelDelta,
    this.onZoomChanged,
    this.onToggleLock,
    this.chapterLabelBuilder,
    this.child,
  });

  final bool isLocked;
  final bool isLiveMode;

  /// Overrides whether horizontal seek, double-tap ±step seek, and long-press
  /// speed boost are enabled. Defaults to `!isLiveMode` so live EPG catch-up
  /// replay can opt in to timeline gestures while keeping live channel swipes.
  final bool? allowTimelineGestures;
  final bool isDesktop;
  final bool osdVisible;

  final Duration currentPosition;
  final Duration totalDuration;
  final double currentBrightness; // 0.0 .. 1.0
  final double currentVolume; // 0.0 .. maxVolume
  final double maxVolume;
  final double longPressSpeed;
  final double currentZoom;
  final double minZoom;
  final double maxZoom;
  final bool showLockButton;
  final bool enableMouseWheelVolume;
  final double volumeWheelStep;
  final int seekStepSeconds;

  /// Optional tap interceptor called before toggling the OSD. Return `true`
  /// when the tap was handled (for example, tapping a danmaku comment).
  final bool Function(Offset localPosition, Offset globalPosition)?
      onInterceptTap;
  final VoidCallback? onTapToggleOsd;
  final VoidCallback? onTogglePlayPause;
  final VoidCallback? onToggleFullscreen;
  final ValueChanged<int>? onSeekRelative;
  final VoidCallback? onHorizontalSeekStart;
  final ValueChanged<Duration>? onHorizontalSeekUpdate;
  final ValueChanged<Duration>? onHorizontalSeekEnd;
  final ValueChanged<double>? onLongPressSpeedStart;
  final VoidCallback? onLongPressSpeedEnd;
  final ValueChanged<double>? onBrightnessChanged;
  final ValueChanged<double>? onVolumeChanged;
  final ValueChanged<int>? onSwipeChannelDelta;
  final ValueChanged<double>? onZoomChanged;
  final VoidCallback? onToggleLock;
  final String? Function(Duration target)? chapterLabelBuilder;
  final Widget? child;

  @override
  State<PlayerGestureLayer> createState() => _PlayerGestureLayerState();
}

class _PlayerGestureLayerState extends State<PlayerGestureLayer>
    with SingleTickerProviderStateMixin {
  static const double _dragLockThreshold = 4.0;
  static const double _liveSwipeCommitPx = 56.0;

  late final AnimationController _speedPulseCtrl;

  _GestureDragMode _dragMode = _GestureDragMode.none;
  Offset _scaleStartFocal = Offset.zero;
  Offset _lastFocal = Offset.zero;
  double _accumDx = 0.0;
  double _accumDy = 0.0;

  // Horizontal seek preview state
  Duration _seekStartPos = Duration.zero;
  Duration _seekPreviewPos = Duration.zero;
  int _seekDeltaSec = 0;

  // Brightness / volume drag state
  double _activeBrightness = 0.5;
  double _activeVolume = 100.0;

  // Pinch-to-zoom state
  double _zoomStart = 1.0;
  double _liveZoom = 1.0;
  bool _isPinching = false;

  // Live channel vertical swipe state
  double _liveSwipeDy = 0.0;

  // Long-press speed boost state
  bool _isLongPressBoosting = false;

  // Transient HUD & lock button visibility
  _HudKind _hudKind = _HudKind.none;
  Timer? _hudHideTimer;

  bool _lockFlashVisible = false;
  Timer? _lockFlashTimer;

  // Double-tap left/right ripple hint
  int _doubleTapDeltaSec = 0;
  Timer? _doubleTapFeedbackTimer;

  @override
  void initState() {
    super.initState();
    _activeBrightness = widget.currentBrightness.clamp(0.0, 1.0);
    _activeVolume = widget.currentVolume.clamp(0.0, widget.maxVolume);
    _liveZoom = widget.currentZoom.clamp(widget.minZoom, widget.maxZoom);
    _speedPulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
  }

  @override
  void didUpdateWidget(covariant PlayerGestureLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_dragMode != _GestureDragMode.brightness) {
      _activeBrightness = widget.currentBrightness.clamp(0.0, 1.0);
    }
    if (_dragMode != _GestureDragMode.volume) {
      _activeVolume = widget.currentVolume.clamp(0.0, widget.maxVolume);
    }
    if (!_isPinching) {
      _liveZoom = widget.currentZoom.clamp(widget.minZoom, widget.maxZoom);
    }
    if (widget.isLocked && _isLongPressBoosting) {
      _finishLongPressBoost();
    }
    if (!oldWidget.isLocked && widget.isLocked) {
      _flashLockButton();
    }
  }

  @override
  void dispose() {
    if (_isLongPressBoosting) {
      _isLongPressBoosting = false;
      widget.onLongPressSpeedEnd?.call();
    }
    _hudHideTimer?.cancel();
    _lockFlashTimer?.cancel();
    _doubleTapFeedbackTimer?.cancel();
    _speedPulseCtrl.dispose();
    super.dispose();
  }

  void _flashLockButton() {
    _lockFlashTimer?.cancel();
    if (mounted) {
      setState(() => _lockFlashVisible = true);
    }
    _lockFlashTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) {
        setState(() => _lockFlashVisible = false);
      }
    });
  }

  void _scheduleHudHide([Duration delay = const Duration(milliseconds: 700)]) {
    _hudHideTimer?.cancel();
    _hudHideTimer = Timer(delay, () {
      if (mounted && _dragMode == _GestureDragMode.none) {
        setState(() => _hudKind = _HudKind.none);
      }
    });
  }

  void _showDoubleTapFeedback(int deltaSec) {
    _doubleTapFeedbackTimer?.cancel();
    setState(() => _doubleTapDeltaSec = deltaSec);
    _doubleTapFeedbackTimer = Timer(const Duration(milliseconds: 650), () {
      if (mounted) {
        setState(() => _doubleTapDeltaSec = 0);
      }
    });
  }

  void _handleTapUp(TapUpDetails details) {
    if (widget.isLocked) {
      _flashLockButton();
      return;
    }
    if (widget.onInterceptTap?.call(
          details.localPosition,
          details.globalPosition,
        ) ??
        false) {
      return;
    }
    widget.onTapToggleOsd?.call();
  }

  bool get _allowTimelineGestures =>
      widget.allowTimelineGestures ?? !widget.isLiveMode;

  void _handleDoubleTapDown(TapDownDetails details, double stageWidth) {
    if (widget.isLocked) {
      _flashLockButton();
      return;
    }
    final dx = details.localPosition.dx;
    if (_allowTimelineGestures && dx < stageWidth * 0.30) {
      final delta = -widget.seekStepSeconds.abs();
      widget.onSeekRelative?.call(delta);
      _showDoubleTapFeedback(delta);
    } else if (_allowTimelineGestures && dx > stageWidth * 0.70) {
      final delta = widget.seekStepSeconds.abs();
      widget.onSeekRelative?.call(delta);
      _showDoubleTapFeedback(delta);
    } else if (widget.isDesktop && !widget.isLiveMode) {
      widget.onToggleFullscreen?.call();
    } else {
      widget.onTogglePlayPause?.call();
    }
  }

  void _handleLongPressStart(LongPressStartDetails details) {
    if (widget.isLocked || !_allowTimelineGestures) {
      if (widget.isLocked) _flashLockButton();
      return;
    }
    if (_dragMode != _GestureDragMode.none) return;
    HapticFeedback.selectionClick();
    setState(() => _isLongPressBoosting = true);
    _speedPulseCtrl.repeat(reverse: true);
    widget.onLongPressSpeedStart?.call(widget.longPressSpeed);
  }

  void _finishLongPressBoost() {
    if (!_isLongPressBoosting) return;
    _speedPulseCtrl.stop();
    if (mounted) {
      setState(() => _isLongPressBoosting = false);
    } else {
      _isLongPressBoosting = false;
    }
    widget.onLongPressSpeedEnd?.call();
  }

  void _handleScaleStart(ScaleStartDetails details) {
    if (widget.isLocked) return;
    _hudHideTimer?.cancel();
    _scaleStartFocal = details.localFocalPoint;
    _lastFocal = details.localFocalPoint;
    _accumDx = 0.0;
    _accumDy = 0.0;
    _liveSwipeDy = 0.0;

    if (details.pointerCount >= 2 && widget.onZoomChanged != null) {
      _dragMode = _GestureDragMode.pinchZoom;
      _zoomStart = _liveZoom;
      setState(() => _isPinching = true);
    } else {
      _dragMode = _GestureDragMode.none;
    }
  }

  void _handleScaleUpdate(ScaleUpdateDetails details, Size stageSize) {
    if (widget.isLocked) return;
    final stageW = math.max(1.0, stageSize.width);
    final stageH = math.max(1.0, stageSize.height);

    // Upgrade seamlessly to pinch-to-zoom if a second finger lands.
    if (details.pointerCount >= 2 && widget.onZoomChanged != null) {
      if (_dragMode != _GestureDragMode.pinchZoom) {
        if (_dragMode == _GestureDragMode.horizontalSeek) {
          // Cancel pending seek preview when transitioning to pinch.
          _hudKind = _HudKind.none;
        }
        _dragMode = _GestureDragMode.pinchZoom;
        _zoomStart = _liveZoom;
      }
      final nextZoom = (_zoomStart * details.scale)
          .clamp(widget.minZoom, widget.maxZoom)
          .toDouble();
      if ((nextZoom - _liveZoom).abs() >= 0.005 || !_isPinching) {
        setState(() {
          _isPinching = true;
          _liveZoom = nextZoom;
        });
        widget.onZoomChanged?.call(nextZoom);
      }
      return;
    }

    if (_dragMode == _GestureDragMode.pinchZoom) return;

    final stepDelta = details.localFocalPoint - _lastFocal;
    _lastFocal = details.localFocalPoint;
    _accumDx += stepDelta.dx;
    _accumDy += stepDelta.dy;

    if (_dragMode == _GestureDragMode.none) {
      final absDx = _accumDx.abs();
      final absDy = _accumDy.abs();
      if (absDx < _dragLockThreshold && absDy < _dragLockThreshold) {
        return;
      }

      if (absDx > absDy * 1.15 &&
          _allowTimelineGestures &&
          widget.totalDuration.inMilliseconds > 0) {
        _dragMode = _GestureDragMode.horizontalSeek;
        _seekStartPos = widget.currentPosition;
        _seekPreviewPos = widget.currentPosition;
        _seekDeltaSec = 0;
        widget.onHorizontalSeekStart?.call();
      } else if (absDy >= absDx) {
        if (widget.isLiveMode && widget.onSwipeChannelDelta != null) {
          _dragMode = _GestureDragMode.liveChannelSwipe;
          _liveSwipeDy = _accumDy;
        } else if (_scaleStartFocal.dx < stageW * 0.5) {
          _dragMode = _GestureDragMode.brightness;
          _activeBrightness = widget.currentBrightness.clamp(0.0, 1.0);
        } else {
          _dragMode = _GestureDragMode.volume;
          _activeVolume = widget.currentVolume.clamp(0.0, widget.maxVolume);
        }
      } else {
        return;
      }
    }

    switch (_dragMode) {
      case _GestureDragMode.horizontalSeek:
        final totalMs = widget.totalDuration.inMilliseconds;
        if (totalMs <= 0) return;
        final totalSec = totalMs / 1000.0;
        final spanSec = (totalSec * 0.22).clamp(60.0, 180.0);
        final deltaSec = ((_accumDx / stageW) * spanSec).round();
        final targetMs = (_seekStartPos.inMilliseconds + deltaSec * 1000)
            .clamp(0, totalMs);
        final target = Duration(milliseconds: targetMs);
        final actualDeltaSec =
            ((targetMs - _seekStartPos.inMilliseconds) / 1000.0).round();
        setState(() {
          _seekPreviewPos = target;
          _seekDeltaSec = actualDeltaSec;
          _hudKind = _HudKind.seek;
        });
        widget.onHorizontalSeekUpdate?.call(target);
      case _GestureDragMode.brightness:
        final delta = -stepDelta.dy / math.max(120.0, stageH * 0.62);
        final next = (_activeBrightness + delta).clamp(0.0, 1.0).toDouble();
        setState(() {
          _activeBrightness = next;
          _hudKind = _HudKind.brightness;
        });
        widget.onBrightnessChanged?.call(next);
      case _GestureDragMode.volume:
        final delta = (-stepDelta.dy / math.max(120.0, stageH * 0.62)) * 100.0;
        final next =
            (_activeVolume + delta).clamp(0.0, widget.maxVolume).toDouble();
        setState(() {
          _activeVolume = next;
          _hudKind = _HudKind.volume;
        });
        widget.onVolumeChanged?.call(next);
      case _GestureDragMode.liveChannelSwipe:
        setState(() {
          _liveSwipeDy = _accumDy;
          _hudKind = _HudKind.liveSwipe;
        });
      case _GestureDragMode.none:
      case _GestureDragMode.pinchZoom:
        break;
    }
  }

  void _handleScaleEnd(ScaleEndDetails details) {
    final completedMode = _dragMode;
    _dragMode = _GestureDragMode.none;

    switch (completedMode) {
      case _GestureDragMode.horizontalSeek:
        final target = _seekPreviewPos;
        widget.onHorizontalSeekEnd?.call(target);
        setState(() => _hudKind = _HudKind.none);
      case _GestureDragMode.liveChannelSwipe:
        final dy = _liveSwipeDy;
        setState(() {
          _liveSwipeDy = 0.0;
          _hudKind = _HudKind.none;
        });
        if (dy <= -_liveSwipeCommitPx) {
          widget.onSwipeChannelDelta?.call(1);
        } else if (dy >= _liveSwipeCommitPx) {
          widget.onSwipeChannelDelta?.call(-1);
        }
      case _GestureDragMode.brightness:
      case _GestureDragMode.volume:
        _scheduleHudHide();
      case _GestureDragMode.pinchZoom:
        setState(() => _isPinching = false);
      case _GestureDragMode.none:
        break;
    }
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    if (widget.isLocked || !widget.enableMouseWheelVolume) return;
    if (widget.onVolumeChanged == null) return;
    final dy = event.scrollDelta.dy;
    if (dy.abs() < 0.01) return;

    final step = dy < 0 ? widget.volumeWheelStep : -widget.volumeWheelStep;
    final next =
        (_activeVolume + step).clamp(0.0, widget.maxVolume).toDouble();
    setState(() {
      _activeVolume = next;
      _hudKind = _HudKind.volume;
    });
    widget.onVolumeChanged?.call(next);
    _scheduleHudHide(const Duration(milliseconds: 900));
  }

  String _formatSignedDelta(int deltaSec) {
    final sign = deltaSec >= 0 ? '+' : '-';
    return '$sign${formatPlaybackTime(deltaSec.abs() * 1000)}';
  }

  @override
  Widget build(BuildContext context) {
    final showZoomBadge =
        !widget.isLocked && (_isPinching || (_liveZoom - 1.0).abs() > 0.02);
    final shouldShowLockBtn = widget.showLockButton &&
        (widget.isLocked ? _lockFlashVisible : widget.osdVisible);

    return LayoutBuilder(
      builder: (context, constraints) {
        final stageSize = constraints.biggest;
        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerSignal: _handlePointerSignal,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Primary gesture surface
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTapUp: _handleTapUp,
                  onDoubleTapDown: (d) =>
                      _handleDoubleTapDown(d, math.max(1.0, stageSize.width)),
                  onLongPressStart: _handleLongPressStart,
                  onLongPressEnd: (_) => _finishLongPressBoost(),
                  onLongPressCancel: _finishLongPressBoost,
                  onScaleStart: _handleScaleStart,
                  onScaleUpdate: (d) => _handleScaleUpdate(d, stageSize),
                  onScaleEnd: _handleScaleEnd,
                  child: widget.child ?? const SizedBox.expand(),
                ),
              ),

              // Top-center animated long-press speed boost pill
              if (_isLongPressBoosting)
                Positioned(
                  top: 22,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
                    child: Center(
                      child: _SpeedBoostPill(
                        key: const ValueKey('gesture_speed_boost_pill'),
                        speed: widget.longPressSpeed,
                        pulse: _speedPulseCtrl,
                      ),
                    ),
                  ),
                ),

              // Double-tap left/right seek badge
              if (_doubleTapDeltaSec != 0)
                Positioned(
                  left: _doubleTapDeltaSec < 0 ? 32 : null,
                  right: _doubleTapDeltaSec > 0 ? 32 : null,
                  top: 0,
                  bottom: 0,
                  child: IgnorePointer(
                    child: Center(
                      child: Container(
                        key: const ValueKey('gesture_double_tap_badge'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xD90A0B0E),
                          borderRadius: BorderRadius.circular(24),
                          border:
                              Border.all(color: KineoColors.hairlineStrong),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _doubleTapDeltaSec < 0
                                  ? Icons.fast_rewind_rounded
                                  : Icons.fast_forward_rounded,
                              color: Colors.white,
                              size: 20,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              '${_doubleTapDeltaSec > 0 ? '+' : ''}${_doubleTapDeltaSec}s',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),

              // Center HUD for seek / brightness / volume / live channel swipe
              if (_hudKind != _HudKind.none)
                IgnorePointer(
                  child: Center(
                    child: _buildCenterHud(),
                  ),
                ),

              // Floating pinch-to-zoom badge with tap-to-reset
              if (showZoomBadge)
                Positioned(
                  top: _isLongPressBoosting ? 64 : 22,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: GestureDetector(
                      key: const ValueKey('gesture_zoom_reset_badge'),
                      onTap: () {
                        setState(() => _liveZoom = 1.0);
                        widget.onZoomChanged?.call(1.0);
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xDC0E1017),
                          borderRadius: BorderRadius.circular(20),
                          border:
                              Border.all(color: KineoColors.hairlineStrong),
                          boxShadow: const [
                            BoxShadow(
                              color: Color(0x66000000),
                              blurRadius: 12,
                              offset: Offset(0, 4),
                            ),
                          ],
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.zoom_in_rounded,
                              size: 15,
                              color: KineoColors.gold,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              '${(_liveZoom * 100).round()}% · 点击重置',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),

              // Left-edge screen lock toggle button
              if (shouldShowLockBtn)
                Positioned(
                  left: 16,
                  top: 0,
                  bottom: 0,
                  child: Center(
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        key: const ValueKey('player_screen_lock_btn'),
                        onTap: () {
                          HapticFeedback.lightImpact();
                          widget.onToggleLock?.call();
                        },
                        borderRadius: BorderRadius.circular(22),
                        child: Container(
                          width: 42,
                          height: 42,
                          decoration: BoxDecoration(
                            color: widget.isLocked
                                ? KineoColors.red.withValues(alpha: 0.85)
                                : const Color(0xB80E1017),
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: widget.isLocked
                                  ? Colors.white.withValues(alpha: 0.55)
                                  : KineoColors.hairlineStrong,
                            ),
                          ),
                          child: Icon(
                            widget.isLocked
                                ? Icons.lock_rounded
                                : Icons.lock_open_rounded,
                            color: Colors.white,
                            size: 20,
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

  Widget _buildCenterHud() {
    return switch (_hudKind) {
      _HudKind.brightness => _GaugeHudCard(
          key: const ValueKey('gesture_brightness_hud'),
          icon: Icons.brightness_6_rounded,
          value: _activeBrightness,
          maxValue: 1.0,
          label: '${(_activeBrightness * 100).round()}%',
          accentColor: KineoColors.gold,
        ),
      _HudKind.volume => _GaugeHudCard(
          key: const ValueKey('gesture_volume_hud'),
          icon: _activeVolume <= 0.1
              ? Icons.volume_off_rounded
              : (_activeVolume < 50
                  ? Icons.volume_down_rounded
                  : Icons.volume_up_rounded),
          value: _activeVolume,
          maxValue: widget.maxVolume,
          boostThreshold: 100.0,
          label: '${_activeVolume.round()}%',
          accentColor: _activeVolume > 100.0 ? KineoColors.red : Colors.white,
        ),
      _HudKind.seek => _SeekPreviewCard(
          key: const ValueKey('gesture_seek_hud'),
          targetPosition: _seekPreviewPos,
          totalDuration: widget.totalDuration,
          deltaLabel: _formatSignedDelta(_seekDeltaSec),
          isForward: _seekDeltaSec >= 0,
          chapterLabel: widget.chapterLabelBuilder?.call(_seekPreviewPos),
        ),
      _HudKind.liveSwipe => _LiveSwipeHudCard(
          key: const ValueKey('gesture_live_swipe_hud'),
          dy: _liveSwipeDy,
          threshold: _liveSwipeCommitPx,
        ),
      _HudKind.none => const SizedBox.shrink(),
    };
  }
}

class _SpeedBoostPill extends StatelessWidget {
  const _SpeedBoostPill({
    super.key,
    required this.speed,
    required this.pulse,
  });

  final double speed;
  final Animation<double> pulse;

  @override
  Widget build(BuildContext context) {
    final speedStr =
        speed == speed.roundToDouble() ? '${speed.toStringAsFixed(1)}x' : '${speed}x';
    return AnimatedBuilder(
      animation: pulse,
      builder: (context, _) {
        final glow = 0.25 + pulse.value * 0.45;
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: BoxDecoration(
            color: const Color(0xE60A0B0E),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: KineoColors.red.withValues(alpha: 0.5 + pulse.value * 0.4),
              width: 1.2,
            ),
            boxShadow: [
              BoxShadow(
                color: KineoColors.red.withValues(alpha: glow),
                blurRadius: 16,
                spreadRadius: 1,
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '$speedStr 倍速快进中',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.2,
                ),
              ),
              const SizedBox(width: 6),
              Opacity(
                opacity: 0.45 + pulse.value * 0.55,
                child: const Text(
                  '»»',
                  style: TextStyle(
                    color: KineoColors.redHover,
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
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

class _GaugeHudCard extends StatelessWidget {
  const _GaugeHudCard({
    super.key,
    required this.icon,
    required this.value,
    required this.maxValue,
    required this.label,
    required this.accentColor,
    this.boostThreshold,
  });

  final IconData icon;
  final double value;
  final double maxValue;
  final String label;
  final Color accentColor;
  final double? boostThreshold;

  @override
  Widget build(BuildContext context) {
    final ratio = maxValue > 0 ? (value / maxValue).clamp(0.0, 1.0) : 0.0;
    final isBoosted = boostThreshold != null && value > boostThreshold!;
    return Container(
      width: 186,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xE00A0B0E),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isBoosted
              ? KineoColors.red.withValues(alpha: 0.65)
              : KineoColors.hairlineStrong,
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x88000000),
            blurRadius: 18,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: Row(
        children: [
          Icon(icon, color: accentColor, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: SizedBox(
                height: 5,
                child: Stack(
                  children: [
                    Container(color: Colors.white.withValues(alpha: 0.2)),
                    FractionallySizedBox(
                      widthFactor: ratio,
                      child: Container(
                        decoration: BoxDecoration(
                          color: accentColor,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(
            width: 38,
            child: Text(
              label,
              textAlign: TextAlign.right,
              style: TextStyle(
                color: isBoosted ? KineoColors.redHover : Colors.white,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SeekPreviewCard extends StatelessWidget {
  const _SeekPreviewCard({
    super.key,
    required this.targetPosition,
    required this.totalDuration,
    required this.deltaLabel,
    required this.isForward,
    this.chapterLabel,
  });

  final Duration targetPosition;
  final Duration totalDuration;
  final String deltaLabel;
  final bool isForward;
  final String? chapterLabel;

  @override
  Widget build(BuildContext context) {
    final ratio = totalDuration.inMilliseconds > 0
        ? (targetPosition.inMilliseconds / totalDuration.inMilliseconds)
            .clamp(0.0, 1.0)
        : 0.0;
    return Container(
      constraints: const BoxConstraints(minWidth: 196, maxWidth: 260),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
      decoration: BoxDecoration(
        color: const Color(0xE60A0B0E),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: KineoColors.hairlineStrong),
        boxShadow: const [
          BoxShadow(
            color: Color(0x99000000),
            blurRadius: 20,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isForward
                    ? Icons.fast_forward_rounded
                    : Icons.fast_rewind_rounded,
                size: 18,
                color: KineoColors.redHover,
              ),
              const SizedBox(width: 6),
              Text(
                formatPlaybackTime(targetPosition.inMilliseconds),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              Text(
                ' / ${formatPlaybackTime(totalDuration.inMilliseconds)}',
                style: const TextStyle(
                  color: KineoColors.textSecondary,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            deltaLabel,
            style: TextStyle(
              color: isForward ? KineoColors.gold : KineoColors.textSecondary,
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          if (chapterLabel != null && chapterLabel!.trim().isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              chapterLabel!.trim(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: KineoColors.textSecondary,
                fontSize: 11.5,
              ),
            ),
          ],
          const SizedBox(height: 9),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: SizedBox(
              height: 3.5,
              width: 156,
              child: Stack(
                children: [
                  Container(color: Colors.white.withValues(alpha: 0.2)),
                  FractionallySizedBox(
                    widthFactor: ratio,
                    child: Container(color: KineoColors.red),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LiveSwipeHudCard extends StatelessWidget {
  const _LiveSwipeHudCard({
    super.key,
    required this.dy,
    required this.threshold,
  });

  final double dy;
  final double threshold;

  @override
  Widget build(BuildContext context) {
    final isNext = dy < 0;
    final ready = dy.abs() >= threshold;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xE00A0B0E),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: ready ? KineoColors.red : KineoColors.hairlineStrong,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isNext
                ? Icons.keyboard_arrow_up_rounded
                : Icons.keyboard_arrow_down_rounded,
            color: ready ? KineoColors.redHover : Colors.white,
            size: 20,
          ),
          const SizedBox(width: 6),
          Text(
            ready
                ? (isNext ? '松手切换下一频道' : '松手切换上一频道')
                : (isNext ? '上滑切换下一频道' : '下滑切换上一频道'),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}
