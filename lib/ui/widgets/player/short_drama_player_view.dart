import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/danmaku/danmaku_models.dart';
import '../../../core/metadata/media_meta_service.dart';
import '../../../core/models/playback_models.dart';
import '../../../core/models/vod_item.dart';
import '../../../core/player/player_utils.dart';
import '../../theme/kineo_theme.dart';
import 'player_progress_bar.dart';

enum _ShortDramaDragAxis { none, vertical, horizontal }

/// Dedicated Short Drama (竖屏短剧) player experience matching mainstream
/// vertical short-drama apps (红果短剧 / 抖音短剧 / 河马剧场):
///
/// - **Mobile / Narrow (`width < 840`)**: Full-screen edge-to-edge 9:16
///   vertical immersive stage with tactile vertical swipe episode switching,
///   tap-to-pause, long-press 2x speed, horizontal seek scrub, right-edge
///   floating action rail (`追剧` / `选集` / `倍速` / `弹幕` / `换源` / `清屏`),
///   bottom-left drama metadata + iconic `合集/选集` capsule, and ultra-slim
///   bottom progress bar.
/// - **Desktop / Wide (`width >= 840`)**: Centered 9:16 vertical theater frame
///   over an atmospheric blurred poster backdrop, flanked by circular prev/next
///   episode arrows + quick action column + mouse-wheel episode switching, and
///   a collapsible right short-drama dock (`剧集信息` + `选集` | `换源` | `弹幕`).
/// - **Seamless Layout Switch**: One-tap button to switch to Standard Landscape
///   Mode without interrupting the underlying native `Video` surface.
class ShortDramaPlayerView extends StatefulWidget {
  const ShortDramaPlayerView({
    super.key,
    required this.vod,
    required this.displayTitle,
    required this.episodeIndex,
    required this.totalEpisodes,
    required this.currentEpisodeLabel,
    required this.prevEpisodeLabel,
    required this.nextEpisodeLabel,
    required this.sourceLabel,
    required this.qualityLabel,
    required this.canSwitchQuality,
    required this.posterUrl,
    required this.synopsis,
    required this.remarks,
    required this.videoMediaLayer,
    required this.rightPanel,
    required this.isPlaying,
    required this.isBuffering,
    required this.isResolving,
    required this.resolvingHint,
    required this.bufferingStatusLabel,
    required this.errorMessage,
    required this.isFavorite,
    required this.speed,
    required this.longPressSpeed,
    required this.aspectMode,
    required this.danmakuVisible,
    required this.danmakuLoaded,
    required this.danmakuMatching,
    required this.danmakuToast,
    required this.isCleanMode,
    required this.isLocked,
    required this.isImmersive,
    required this.isTheaterFullscreen,
    required this.isDesktopFullscreen,
    required this.isRightPanelCollapsed,
    required this.isDesktop,
    required this.routeTransitionSettled,
    required this.hadEntranceAnimation,
    required this.duration,
    required this.positionListenable,
    required this.bufferedListenable,
    required this.volumeListenable,
    required this.telemetryListenable,
    required this.topTelemetryLabelBuilder,
    required this.hudHintListenable,
    required this.hideMouseCursor,
    required this.onBack,
    required this.onTogglePlayPause,
    required this.onPrevEpisode,
    required this.onNextEpisode,
    required this.onToggleFavorite,
    required this.onOpenEpisodesSheet,
    required this.onOpenSourcesSheet,
    required this.onToggleDanmaku,
    required this.onOpenDanmakuSettings,
    required this.onOpenSpeedSheet,
    required this.onOpenQualitySheet,
    required this.onOpenMoreSheet,
    required this.onToggleCleanMode,
    required this.onToggleAspectFill,
    required this.onSwitchToLandscapeLayout,
    required this.onToggleTheaterFullscreen,
    required this.onToggleFullscreen,
    required this.onToggleRightPanel,
    required this.onToggleMute,
    required this.onSeekStart,
    required this.onSeekUpdate,
    required this.onSeekEnd,
    required this.onLongPressSpeedStart,
    required this.onLongPressSpeedEnd,
    required this.errorOverlayBuilder,
    this.videoAspectRatioHint,
    this.danmakuOverlay,
    this.skipConfig,
    this.chapters = const [],
    this.abLoopStart,
    this.abLoopEnd,
    this.heatmapData,
    this.showHeatmap = false,
    this.skipIntroOverlay,
    this.outroCountdownOverlay,
    this.statsOverlay,
    this.playbackCompletedOverlay,
    this.cellularWarningOverlay,
    this.onInterceptTap,
    this.onHoverVideoStage,
    this.onExitVideoStage,
    this.onShowSynopsisSheet,
    this.queueIndex = 0,
    this.queueLength = 1,
    this.prevShortDramaTitle = '',
    this.nextShortDramaTitle = '',
    this.nextShortDramaPosterUrl = '',
    this.nextShortDramaRemarks = '',
    this.nextDramaCountdownSec,
    this.onPrevShortDrama,
    this.onNextShortDrama,
    this.onOpenRecommendsSheet,
    this.onReplayEpisode,
    this.onCancelNextDramaCountdown,
  });

  final VodItem vod;
  final String displayTitle;
  final int episodeIndex;
  final int totalEpisodes;
  final String currentEpisodeLabel;
  final String prevEpisodeLabel;
  final String nextEpisodeLabel;
  final String sourceLabel;
  final String qualityLabel;
  final bool canSwitchQuality;
  final String posterUrl;
  final String synopsis;
  final String remarks;

  final Widget videoMediaLayer;
  final Widget? danmakuOverlay;
  final Widget rightPanel;

  final bool isPlaying;
  final bool isBuffering;
  final bool isResolving;
  final String resolvingHint;
  final String bufferingStatusLabel;
  final String errorMessage;

  final bool isFavorite;
  final double speed;
  final double longPressSpeed;
  final String aspectMode;
  final bool danmakuVisible;
  final bool danmakuLoaded;
  final bool danmakuMatching;
  final String danmakuToast;

  final bool isCleanMode;
  final bool isLocked;
  final bool isImmersive;
  final bool isTheaterFullscreen;
  final bool isDesktopFullscreen;
  final bool isRightPanelCollapsed;
  final bool isDesktop;
  final bool routeTransitionSettled;
  final bool hadEntranceAnimation;
  final double? videoAspectRatioHint;

  final Duration duration;
  final ValueListenable<Duration> positionListenable;
  final ValueListenable<Duration> bufferedListenable;
  final ValueListenable<double> volumeListenable;
  final ValueListenable<int> telemetryListenable;
  final String Function() topTelemetryLabelBuilder;
  final ValueListenable<String> hudHintListenable;
  final bool hideMouseCursor;

  final SkipIntroOutroConfig? skipConfig;
  final List<PlayerChapter> chapters;
  final Duration? abLoopStart;
  final Duration? abLoopEnd;
  final DanmakuHeatmapData? heatmapData;
  final bool showHeatmap;

  final Widget? skipIntroOverlay;
  final Widget? outroCountdownOverlay;
  final Widget? statsOverlay;
  final Widget? playbackCompletedOverlay;
  final Widget? cellularWarningOverlay;
  final Widget Function(BuildContext context, bool compact) errorOverlayBuilder;

  final VoidCallback onBack;
  final VoidCallback onTogglePlayPause;
  final VoidCallback? onPrevEpisode;
  final VoidCallback? onNextEpisode;
  final VoidCallback onToggleFavorite;
  final VoidCallback onOpenEpisodesSheet;
  final VoidCallback onOpenSourcesSheet;
  final VoidCallback onToggleDanmaku;
  final VoidCallback onOpenDanmakuSettings;
  final VoidCallback onOpenSpeedSheet;
  final VoidCallback onOpenQualitySheet;
  final VoidCallback onOpenMoreSheet;
  final VoidCallback onToggleCleanMode;
  final VoidCallback onToggleAspectFill;
  final VoidCallback onSwitchToLandscapeLayout;
  final VoidCallback onToggleTheaterFullscreen;
  final VoidCallback onToggleFullscreen;
  final VoidCallback onToggleRightPanel;
  final VoidCallback onToggleMute;
  final ValueChanged<Duration> onSeekStart;
  final ValueChanged<Duration> onSeekUpdate;
  final ValueChanged<Duration> onSeekEnd;
  final ValueChanged<double> onLongPressSpeedStart;
  final VoidCallback onLongPressSpeedEnd;
  final bool Function(Offset localPosition, Offset globalPosition)?
      onInterceptTap;
  final PointerHoverEventListener? onHoverVideoStage;
  final PointerExitEventListener? onExitVideoStage;
  final VoidCallback? onShowSynopsisSheet;

  // Continuous short-drama binge queue state & actions
  final int queueIndex;
  final int queueLength;
  final String prevShortDramaTitle;
  final String nextShortDramaTitle;
  final String nextShortDramaPosterUrl;
  final String nextShortDramaRemarks;
  final int? nextDramaCountdownSec;
  final VoidCallback? onPrevShortDrama;
  final VoidCallback? onNextShortDrama;
  final VoidCallback? onOpenRecommendsSheet;
  final VoidCallback? onReplayEpisode;
  final VoidCallback? onCancelNextDramaCountdown;

  @override
  State<ShortDramaPlayerView> createState() => _ShortDramaPlayerViewState();
}

class _ShortDramaPlayerViewState extends State<ShortDramaPlayerView>
    with TickerProviderStateMixin {
  static const double _dragLockThreshold = 10.0;
  static const double _verticalCommitPx = 64.0;
  static const double _verticalCommitVelocity = 520.0;
  static const double _wheelSwitchThreshold = 85.0;
  static const Duration _wheelSwitchCooldown = Duration(milliseconds: 420);

  late final AnimationController _speedPulseCtrl;
  late final AnimationController _episodeSlideCtrl;
  int _episodeSlideDirection = 0; // +1 = slide up from bottom, -1 = from top

  _ShortDramaDragAxis _dragAxis = _ShortDramaDragAxis.none;
  double _accumDx = 0.0;
  double _accumDy = 0.0;
  double _verticalVisualOffset = 0.0;
  double _rawVerticalDragDy = 0.0;

  // Horizontal scrub state
  Duration _seekStartPos = Duration.zero;
  Duration _seekPreviewPos = Duration.zero;
  int _seekDeltaSec = 0;
  bool _isHorizontalScrubbing = false;

  // Long-press speed boost
  bool _isLongPressBoosting = false;

  // Desktop wheel accumulator
  double _wheelAccumDy = 0.0;
  int _lastWheelSwitchMs = 0;

  // Dismissible landscape video hint
  bool _landscapeHintDismissed = false;

  // Edge feedback toast when trying to swipe past first/last episode
  String _edgeSwipeHint = '';
  Timer? _edgeSwipeHintTimer;

  bool get _hasPrev => widget.onPrevEpisode != null;
  bool get _hasNext => widget.onNextEpisode != null;
  bool get _hasPrevDrama => widget.onPrevShortDrama != null;
  bool get _hasNextDrama => widget.onNextShortDrama != null;
  bool get _canGoUpAction => _hasPrev || _hasPrevDrama;
  bool get _canGoDownAction => _hasNext || _hasNextDrama;

  bool get _isLandscapeVideoDetected =>
      widget.videoAspectRatioHint != null &&
      widget.videoAspectRatioHint! > 1.15;

  double get _portraitCardAspectRatio {
    final hint = widget.videoAspectRatioHint;
    if (hint != null && hint > 0.35 && hint < 0.85) {
      return hint.clamp(9 / 19.5, 3 / 4);
    }
    return 9 / 16;
  }

  String get _episodeProgressTag {
    if (widget.totalEpisodes <= 1) {
      final ep = widget.currentEpisodeLabel.trim();
      return ep.isNotEmpty ? ep : '全 1 集';
    }
    return '第 ${widget.episodeIndex + 1} / ${widget.totalEpisodes} 集';
  }

  String get _shortEpisodeCounter => widget.totalEpisodes > 1
      ? '${widget.totalEpisodes}集'
      : '选集';

  String get _speedBadgeLabel =>
      (widget.speed - 1.0).abs() < 0.01 ? '倍速' : '${widget.speed}x';

  @override
  void initState() {
    super.initState();
    _speedPulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 850),
    );
    _episodeSlideCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 240),
      value: 1.0,
    );
  }

  @override
  void didUpdateWidget(covariant ShortDramaPlayerView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.vod.vodKey != widget.vod.vodKey) {
      _landscapeHintDismissed = false;
      _episodeSlideDirection = widget.queueIndex >= oldWidget.queueIndex ? 1 : -1;
      _episodeSlideCtrl.forward(from: 0.0);
    } else if (oldWidget.episodeIndex != widget.episodeIndex) {
      _episodeSlideDirection =
          widget.episodeIndex > oldWidget.episodeIndex ? 1 : -1;
      _episodeSlideCtrl.forward(from: 0.0);
    }
    if (widget.isLocked && _isLongPressBoosting) {
      _finishLongPressBoost();
    }
  }

  @override
  void dispose() {
    if (_isLongPressBoosting) {
      _isLongPressBoosting = false;
      widget.onLongPressSpeedEnd();
    }
    _edgeSwipeHintTimer?.cancel();
    _speedPulseCtrl.dispose();
    _episodeSlideCtrl.dispose();
    super.dispose();
  }

  void _showEdgeSwipeHint(String text) {
    _edgeSwipeHintTimer?.cancel();
    if (!mounted) return;
    setState(() => _edgeSwipeHint = text);
    _edgeSwipeHintTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _edgeSwipeHint = '');
    });
  }

  double _dampenVerticalDrag(double dy) {
    final sign = dy >= 0 ? 1.0 : -1.0;
    final mag = dy.abs();
    // Smooth logarithmic rubber-band resistance capped at ~78px.
    final damped = 78.0 * (1.0 - math.exp(-mag / 180.0));
    return sign * damped;
  }

  void _handleTapUp(TapUpDetails details) {
    if (widget.isLocked) return;
    if (widget.onInterceptTap?.call(
          details.localPosition,
          details.globalPosition,
        ) ??
        false) {
      return;
    }
    if (widget.isCleanMode) {
      widget.onToggleCleanMode();
      return;
    }
    widget.onTogglePlayPause();
  }

  void _handleLongPressStart(LongPressStartDetails details) {
    if (widget.isLocked) return;
    if (_dragAxis != _ShortDramaDragAxis.none) return;
    HapticFeedback.selectionClick();
    setState(() => _isLongPressBoosting = true);
    _speedPulseCtrl.repeat(reverse: true);
    widget.onLongPressSpeedStart(widget.longPressSpeed);
  }

  void _finishLongPressBoost() {
    if (!_isLongPressBoosting) return;
    _speedPulseCtrl.stop();
    if (mounted) {
      setState(() => _isLongPressBoosting = false);
    } else {
      _isLongPressBoosting = false;
    }
    widget.onLongPressSpeedEnd();
  }

  void _handlePanStart(DragStartDetails details) {
    if (widget.isLocked) return;
    _dragAxis = _ShortDramaDragAxis.none;
    _accumDx = 0.0;
    _accumDy = 0.0;
    _rawVerticalDragDy = 0.0;
  }

  void _handlePanUpdate(DragUpdateDetails details, Size stageSize) {
    if (widget.isLocked || _isLongPressBoosting) return;
    _accumDx += details.delta.dx;
    _accumDy += details.delta.dy;

    if (_dragAxis == _ShortDramaDragAxis.none) {
      final absDx = _accumDx.abs();
      final absDy = _accumDy.abs();
      if (absDx < _dragLockThreshold && absDy < _dragLockThreshold) {
        return;
      }
      if (absDx > absDy * 1.15 && widget.duration.inMilliseconds > 0) {
        _dragAxis = _ShortDramaDragAxis.horizontal;
        _seekStartPos = widget.positionListenable.value;
        _seekPreviewPos = _seekStartPos;
        _seekDeltaSec = 0;
        setState(() => _isHorizontalScrubbing = true);
        widget.onSeekStart(_seekStartPos);
      } else {
        _dragAxis = _ShortDramaDragAxis.vertical;
      }
    }

    if (_dragAxis == _ShortDramaDragAxis.vertical) {
      setState(() {
        _rawVerticalDragDy = _accumDy;
        _verticalVisualOffset = _dampenVerticalDrag(_accumDy);
      });
    } else if (_dragAxis == _ShortDramaDragAxis.horizontal) {
      final totalMs = widget.duration.inMilliseconds;
      if (totalMs <= 0) return;
      final stageW = math.max(180.0, stageSize.width);
      final totalSec = totalMs / 1000.0;
      final spanSec = (totalSec * 0.35).clamp(25.0, 120.0);
      final deltaSec = ((_accumDx / stageW) * spanSec).round();
      final targetMs =
          (_seekStartPos.inMilliseconds + deltaSec * 1000).clamp(0, totalMs);
      final target = Duration(milliseconds: targetMs);
      final actualDeltaSec =
          ((targetMs - _seekStartPos.inMilliseconds) / 1000.0).round();
      setState(() {
        _seekPreviewPos = target;
        _seekDeltaSec = actualDeltaSec;
      });
      widget.onSeekUpdate(target);
    }
  }

  void _handlePanEnd(DragEndDetails details) {
    final completedAxis = _dragAxis;
    _dragAxis = _ShortDramaDragAxis.none;

    if (completedAxis == _ShortDramaDragAxis.horizontal) {
      final target = _seekPreviewPos;
      setState(() => _isHorizontalScrubbing = false);
      widget.onSeekEnd(target);
      return;
    }

    if (completedAxis == _ShortDramaDragAxis.vertical) {
      final dy = _rawVerticalDragDy;
      final vy = details.velocity.pixelsPerSecond.dy;
      setState(() {
        _rawVerticalDragDy = 0.0;
        _verticalVisualOffset = 0.0;
      });
      final triggerNext =
          dy <= -_verticalCommitPx || (dy < -24 && vy <= -_verticalCommitVelocity);
      final triggerPrev =
          dy >= _verticalCommitPx || (dy > 24 && vy >= _verticalCommitVelocity);

      if (triggerNext) {
        if (_hasNext) {
          HapticFeedback.selectionClick();
          widget.onNextEpisode?.call();
        } else if (_hasNextDrama) {
          HapticFeedback.mediumImpact();
          widget.onNextShortDrama?.call();
        } else {
          _showEdgeSwipeHint('已经是最后一集');
        }
      } else if (triggerPrev) {
        if (_hasPrev) {
          HapticFeedback.selectionClick();
          widget.onPrevEpisode?.call();
        } else if (_hasPrevDrama) {
          HapticFeedback.mediumImpact();
          widget.onPrevShortDrama?.call();
        } else {
          _showEdgeSwipeHint('已经是第 1 集');
        }
      }
    }
  }

  void _handlePanCancel() {
    if (_dragAxis == _ShortDramaDragAxis.horizontal && _isHorizontalScrubbing) {
      setState(() => _isHorizontalScrubbing = false);
      widget.onSeekEnd(_seekStartPos);
    }
    _dragAxis = _ShortDramaDragAxis.none;
    if (_verticalVisualOffset != 0.0 || _rawVerticalDragDy != 0.0) {
      setState(() {
        _rawVerticalDragDy = 0.0;
        _verticalVisualOffset = 0.0;
      });
    }
  }

  void _handleWheelSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || widget.isLocked) return;
    final dy = event.scrollDelta.dy;
    if (dy.abs() < 0.5) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (nowMs - _lastWheelSwitchMs < _wheelSwitchCooldown.inMilliseconds) {
      _wheelAccumDy = 0.0;
      return;
    }
    if ((_wheelAccumDy > 0 && dy < 0) || (_wheelAccumDy < 0 && dy > 0)) {
      _wheelAccumDy = 0.0;
    }
    _wheelAccumDy += dy;
    if (_wheelAccumDy.abs() < _wheelSwitchThreshold) return;
    final goNext = _wheelAccumDy > 0;
    _wheelAccumDy = 0.0;
    _lastWheelSwitchMs = nowMs;
    if (goNext) {
      if (_hasNext) {
        widget.onNextEpisode?.call();
      } else if (_hasNextDrama) {
        widget.onNextShortDrama?.call();
      } else {
        _showEdgeSwipeHint('已经是最后一集');
      }
    } else {
      if (_hasPrev) {
        widget.onPrevEpisode?.call();
      } else if (_hasPrevDrama) {
        widget.onPrevShortDrama?.call();
      } else {
        _showEdgeSwipeHint('已经是第 1 集');
      }
    }
  }

  String _formatSignedDelta(int deltaSec) {
    final sign = deltaSec >= 0 ? '+' : '-';
    return '$sign${formatPlaybackTime(deltaSec.abs() * 1000)}';
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    return LayoutBuilder(
      builder: (context, viewport) {
        final isWide = viewport.maxWidth >= 840;
        if (isWide) {
          return _buildDesktopTheaterLayout(context, p, viewport);
        }
        return _buildMobileFullScreenLayout(context, p, viewport);
      },
    );
  }

  // ===========================================================================
  // Desktop / Wide Vertical Theater Layout (9:16 Stage + Floating Nav + Dock)
  // ===========================================================================

  Widget _buildDesktopTheaterLayout(
    BuildContext context,
    KineoPalette p,
    BoxConstraints viewport,
  ) {
    final showTopHeader = !widget.isImmersive;
    final showRightDock = !widget.isImmersive && !widget.isRightPanelCollapsed;
    final dockWidth = (viewport.maxWidth * 0.29).clamp(300.0, 392.0);
    final stageBg = widget.isImmersive ? const Color(0xFF07080B) : p.canvas;

    return ColoredBox(
      key: const ValueKey('short_drama_desktop_page'),
      color: stageBg,
      child: Stack(
        children: [
          // Atmospheric blurred poster backdrop behind the 9:16 vertical stage
          if (widget.posterUrl.isNotEmpty && widget.routeTransitionSettled)
            Positioned.fill(
              child: _AmbientPosterBackdrop(
                posterUrl: widget.posterUrl,
                baseColor: stageBg,
                isDark: widget.isImmersive || p.isDark,
                hadEntranceAnimation: widget.hadEntranceAnimation,
              ),
            ),

          SafeArea(
            child: Column(
              children: [
                if (showTopHeader)
                  _buildDesktopTopBar(p, maxWidth: viewport.maxWidth),
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      widget.isImmersive ? 16 : 20,
                      showTopHeader ? 4 : 12,
                      widget.isImmersive ? 16 : 20,
                      widget.isImmersive ? 14 : 16,
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Left / Center: Centered 9:16 vertical stage + side controls
                        Expanded(
                          child: LayoutBuilder(
                            builder: (ctx, stageBox) {
                              final targetAspect = _portraitCardAspectRatio;
                              final showExternalRail = stageBox.maxWidth >= 420;
                              final sideRailReserve =
                                  showExternalRail ? 84.0 : 12.0;
                              final maxCardH = math.max(
                                240.0,
                                stageBox.maxHeight - 8,
                              );
                              final maxCardW = math.max(
                                180.0,
                                stageBox.maxWidth - sideRailReserve,
                              );
                              final cardW = math.min(
                                maxCardW,
                                maxCardH * targetAspect,
                              );
                              final cardH = cardW / targetAspect;

                              return Center(
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  children: [
                                    SizedBox(
                                      key: const ValueKey(
                                        'short_drama_portrait_stage',
                                      ),
                                      width: cardW,
                                      height: cardH,
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          color: Colors.black,
                                          borderRadius:
                                              BorderRadius.circular(18),
                                          border: Border.all(
                                            color: widget.isImmersive
                                                ? Colors.white
                                                    .withValues(alpha: 0.14)
                                                : p.hairlineStrong,
                                          ),
                                          boxShadow: [
                                            BoxShadow(
                                              color: Colors.black.withValues(
                                                alpha: p.isDark ? 0.58 : 0.24,
                                              ),
                                              blurRadius: 32,
                                              offset: const Offset(0, 14),
                                            ),
                                          ],
                                        ),
                                        child: ClipRRect(
                                          borderRadius:
                                              BorderRadius.circular(17),
                                          child: _buildVideoStageStack(
                                            context,
                                            isMobileFullScreen: false,
                                            embedActionRailInside:
                                                !showExternalRail,
                                            stageSize: Size(cardW, cardH),
                                          ),
                                        ),
                                      ),
                                    ),
                                    if (showExternalRail) ...[
                                      const SizedBox(width: 14),
                                      _buildDesktopExternalControls(
                                        p,
                                        availableHeight: cardH,
                                      ),
                                    ],
                                  ],
                                ),
                              );
                            },
                          ),
                        ),

                        // Right Collapsible Short Drama Dock (Header + 3-Tab Panel)
                        if (showRightDock) ...[
                          const SizedBox(width: 16),
                          SizedBox(
                            key: const ValueKey('short_drama_right_dock'),
                            width: dockWidth,
                            child: Container(
                              decoration: BoxDecoration(
                                color: p.surface.withValues(
                                  alpha: p.isDark ? 0.92 : 0.96,
                                ),
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(color: p.hairlineStrong),
                                boxShadow: p.isDark
                                    ? const []
                                    : [
                                        BoxShadow(
                                          color: p.shadowColor
                                              .withValues(alpha: 0.08),
                                          blurRadius: 18,
                                          offset: const Offset(0, 6),
                                        ),
                                      ],
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(15),
                                child: Column(
                                  children: [
                                    ShortDramaHeaderCard(
                                      title: widget.displayTitle,
                                      posterUrl: widget.posterUrl,
                                      episodeTag: _episodeProgressTag,
                                      sourceLabel: widget.sourceLabel,
                                      remarks: widget.remarks,
                                      synopsis: widget.synopsis,
                                      isFavorite: widget.isFavorite,
                                      onToggleFavorite: widget.onToggleFavorite,
                                    ),
                                    Divider(
                                      height: 1,
                                      thickness: 1,
                                      color: p.hairline,
                                    ),
                                    Expanded(
                                      child: RepaintBoundary(
                                        child: widget.rightPanel,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Fullscreen floating Back/Exit button in top-left
          if (widget.isImmersive && !widget.isCleanMode)
            Positioned(
              top: 16,
              left: 16,
              child: SafeArea(
                child: _FrostedPillButton(
                  key: const ValueKey('short_drama_exit_immersive_btn'),
                  icon: Icons.arrow_back_ios_new_rounded,
                  label: '退出全屏',
                  onTap: widget.onBack,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildDesktopTopBar(KineoPalette p, {required double maxWidth}) {
    final showSourceInHeader = maxWidth >= 1020;
    final compactChips = maxWidth < 960;
    return Padding(
      key: const ValueKey('short_drama_desktop_header'),
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 8),
      child: Row(
        children: [
          InkWell(
            key: const ValueKey('short_drama_back_btn'),
            borderRadius: BorderRadius.circular(20),
            onTap: widget.onBack,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
              decoration: BoxDecoration(
                color: p.surface,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: p.hairlineStrong),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.arrow_back_ios_new_rounded,
                    size: 14,
                    color: p.textPrimary,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    '返回',
                    style: TextStyle(
                      color: p.textPrimary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: p.red.withValues(alpha: p.isDark ? 0.22 : 0.12),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: p.red.withValues(alpha: 0.42)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.bolt_rounded, size: 13, color: p.red),
                const SizedBox(width: 2),
                Text(
                  '短剧',
                  style: TextStyle(
                    color: p.isDark ? Colors.white : p.red,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Row(
              children: [
                Flexible(
                  flex: 2,
                  child: Text(
                    widget.displayTitle,
                    key: const ValueKey('short_drama_header_title'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: p.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  key: const ValueKey('short_drama_episode_badge'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2.5,
                  ),
                  decoration: BoxDecoration(
                    color: p.surfaceElevated,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: p.hairline),
                  ),
                  child: Text(
                    _episodeProgressTag,
                    style: TextStyle(
                      color: p.textSecondary,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                if (showSourceInHeader && widget.sourceLabel.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      widget.sourceLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: p.textMuted,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 10),
          if (_hasNextDrama) ...[
            _DesktopHeaderActionChip(
              key: const ValueKey('short_drama_next_drama_btn'),
              icon: Icons.skip_next_rounded,
              label: compactChips ? '下一部' : '连刷下一部',
              tooltip: widget.nextShortDramaTitle.isNotEmpty
                  ? '连刷下一部 (Shift+↓) · ${widget.nextShortDramaTitle}'
                  : '连刷下一部推荐短剧 (Shift+↓)',
              highlighted: true,
              onTap: widget.onNextShortDrama!,
            ),
            const SizedBox(width: 8),
          ],
          _DesktopHeaderActionChip(
            key: const ValueKey('short_drama_switch_landscape_btn'),
            icon: Icons.stay_current_landscape_rounded,
            label: compactChips ? '横屏' : '横屏模式',
            tooltip: '切换为标准横屏影院布局',
            onTap: widget.onSwitchToLandscapeLayout,
          ),
          const SizedBox(width: 8),
          _DesktopHeaderActionChip(
            key: const ValueKey('short_drama_theater_btn'),
            icon: Icons.fit_screen_rounded,
            label: '沉浸',
            tooltip: '影院全屏 (W)',
            onTap: widget.onToggleTheaterFullscreen,
          ),
          const SizedBox(width: 8),
          _DesktopHeaderActionChip(
            key: const ValueKey('short_drama_toggle_dock_btn'),
            icon: widget.isRightPanelCollapsed
                ? Icons.view_sidebar_outlined
                : Icons.chevron_right_rounded,
            label: widget.isRightPanelCollapsed ? '选集' : '收起',
            tooltip: widget.isRightPanelCollapsed ? '展开选集与换源面板' : '收起右侧面板',
            highlighted: !widget.isRightPanelCollapsed,
            onTap: widget.onToggleRightPanel,
          ),
        ],
      ),
    );
  }

  Widget _buildDesktopExternalControls(
    KineoPalette p, {
    required double availableHeight,
  }) {
    final compact = availableHeight < 520;
    final btnSize = compact ? 38.0 : 44.0;
    final gap = compact ? 8.0 : 12.0;
    final darkGlass = widget.isImmersive || p.isDark;

    return SizedBox(
      width: 60,
      height: availableHeight,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          // Circular Up / Down Episode Switcher Capsule (Douyin Web style)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
            decoration: BoxDecoration(
              color: darkGlass
                  ? const Color(0xB8161922)
                  : p.surface.withValues(alpha: 0.94),
              borderRadius: BorderRadius.circular(28),
              border: Border.all(
                color: darkGlass
                    ? Colors.white.withValues(alpha: 0.14)
                    : p.hairlineStrong,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: darkGlass ? 0.35 : 0.10),
                  blurRadius: 16,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Tooltip(
                  message: _hasPrev
                      ? '上一集 (↑) · ${widget.prevEpisodeLabel}'
                      : (_hasPrevDrama
                          ? '返回上一部 (↑) · ${widget.prevShortDramaTitle}'
                          : '已经是第 1 集'),
                  child: InkWell(
                    key: const ValueKey('short_drama_prev_ep_btn'),
                    onTap: _hasPrev
                        ? widget.onPrevEpisode
                        : (_hasPrevDrama ? widget.onPrevShortDrama : null),
                    borderRadius: BorderRadius.circular(22),
                    child: SizedBox(
                      width: btnSize,
                      height: btnSize,
                      child: Icon(
                        Icons.keyboard_arrow_up_rounded,
                        size: compact ? 24 : 28,
                        color: _canGoUpAction
                            ? (!_hasPrev && _hasPrevDrama
                                ? KineoColors.gold
                                : (darkGlass ? Colors.white : p.textPrimary))
                            : (darkGlass
                                ? Colors.white24
                                : p.textMuted.withValues(alpha: 0.45)),
                      ),
                    ),
                  ),
                ),
                Container(
                  width: 22,
                  height: 1,
                  color: darkGlass
                      ? Colors.white.withValues(alpha: 0.12)
                      : p.hairline,
                ),
                Tooltip(
                  message: _hasNext
                      ? '下一集 (↓) · ${widget.nextEpisodeLabel}'
                      : (_hasNextDrama
                          ? '连刷下一部 (↓) · ${widget.nextShortDramaTitle}'
                          : '已经是最后一集'),
                  child: InkWell(
                    key: const ValueKey('short_drama_next_ep_btn'),
                    onTap: _hasNext
                        ? widget.onNextEpisode
                        : (_hasNextDrama ? widget.onNextShortDrama : null),
                    borderRadius: BorderRadius.circular(22),
                    child: SizedBox(
                      width: btnSize,
                      height: btnSize,
                      child: Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: compact ? 24 : 28,
                        color: _canGoDownAction
                            ? (!_hasNext && _hasNextDrama
                                ? KineoColors.red
                                : (darkGlass ? Colors.white : p.textPrimary))
                            : (darkGlass
                                ? Colors.white24
                                : p.textMuted.withValues(alpha: 0.45)),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),

          SizedBox(height: compact ? 12 : 20),

          // Quick action stack
          Flexible(
            child: SingleChildScrollView(
              physics: const ClampingScrollPhysics(),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _SideCircleAction(
                    key: const ValueKey('short_drama_favorite_btn'),
                    icon: widget.isFavorite
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    label: widget.isFavorite ? '已追' : '追剧',
                    activeColor: KineoColors.red,
                    active: widget.isFavorite,
                    size: btnSize,
                    darkGlass: darkGlass,
                    onTap: widget.onToggleFavorite,
                  ),
                  if (_hasNextDrama &&
                      (widget.isImmersive || widget.isRightPanelCollapsed)) ...[
                    SizedBox(height: gap),
                    _SideCircleAction(
                      key: const ValueKey('short_drama_side_next_drama_btn'),
                      icon: Icons.skip_next_rounded,
                      label: '下一部',
                      active: true,
                      activeColor: KineoColors.red,
                      size: btnSize,
                      darkGlass: darkGlass,
                      onTap: widget.onNextShortDrama!,
                      onLongPress: widget.onOpenRecommendsSheet,
                    ),
                  ],
                  if (widget.isImmersive || widget.isRightPanelCollapsed) ...[
                    SizedBox(height: gap),
                    _SideCircleAction(
                      key: const ValueKey('short_drama_episodes_btn'),
                      icon: Icons.playlist_play_rounded,
                      label: _shortEpisodeCounter,
                      size: btnSize,
                      darkGlass: darkGlass,
                      onTap: widget.isImmersive
                          ? widget.onOpenEpisodesSheet
                          : widget.onToggleRightPanel,
                    ),
                  ],
                  SizedBox(height: gap),
                  _SideCircleAction(
                    key: const ValueKey('short_drama_speed_btn'),
                    icon: Icons.speed_rounded,
                    label: _speedBadgeLabel,
                    active: (widget.speed - 1.0).abs() > 0.01,
                    activeColor: KineoColors.gold,
                    size: btnSize,
                    darkGlass: darkGlass,
                    onTap: widget.onOpenSpeedSheet,
                  ),
                  SizedBox(height: gap),
                  _SideCircleAction(
                    key: const ValueKey('short_drama_danmaku_btn'),
                    icon: widget.danmakuVisible && widget.danmakuLoaded
                        ? Icons.subtitles_rounded
                        : Icons.subtitles_off_outlined,
                    label: '弹幕',
                    active: widget.danmakuVisible && widget.danmakuLoaded,
                    activeColor: KineoColors.red,
                    size: btnSize,
                    darkGlass: darkGlass,
                    onTap: widget.onToggleDanmaku,
                    onLongPress: widget.onOpenDanmakuSettings,
                  ),
                  SizedBox(height: gap),
                  _SideCircleAction(
                    key: const ValueKey('short_drama_fit_btn'),
                    icon: widget.aspectMode == 'cover'
                        ? Icons.fit_screen_rounded
                        : Icons.crop_free_rounded,
                    label: widget.aspectMode == 'cover' ? '适应' : '铺满',
                    active: widget.aspectMode == 'cover',
                    activeColor: KineoColors.gold,
                    size: btnSize,
                    darkGlass: darkGlass,
                    onTap: widget.onToggleAspectFill,
                  ),
                  SizedBox(height: gap),
                  _SideCircleAction(
                    key: const ValueKey('short_drama_clean_btn'),
                    icon: widget.isCleanMode
                        ? Icons.visibility_rounded
                        : Icons.visibility_off_outlined,
                    label: widget.isCleanMode ? '显屏' : '清屏',
                    active: widget.isCleanMode,
                    activeColor: KineoColors.gold,
                    size: btnSize,
                    darkGlass: darkGlass,
                    onTap: widget.onToggleCleanMode,
                  ),
                  SizedBox(height: gap),
                  _SideCircleAction(
                    key: const ValueKey('short_drama_more_btn'),
                    icon: Icons.more_horiz_rounded,
                    label: '更多',
                    size: btnSize,
                    darkGlass: darkGlass,
                    onTap: widget.onOpenMoreSheet,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ===========================================================================
  // Mobile / Narrow Full-Screen Vertical Feed Layout (红果短剧 / 抖音短剧风格)
  // ===========================================================================

  Widget _buildMobileFullScreenLayout(
    BuildContext context,
    KineoPalette p,
    BoxConstraints viewport,
  ) {
    return ColoredBox(
      key: const ValueKey('short_drama_mobile_page'),
      color: Colors.black,
      child: _buildVideoStageStack(
        context,
        isMobileFullScreen: true,
        embedActionRailInside: true,
        stageSize: Size(viewport.maxWidth, viewport.maxHeight),
      ),
    );
  }

  // ===========================================================================
  // Shared Vertical Video Stage Stack (Video + Gestures + Overlays)
  // ===========================================================================

  Widget _buildVideoStageStack(
    BuildContext context, {
    required bool isMobileFullScreen,
    required bool embedActionRailInside,
    required Size stageSize,
  }) {
    final hasNextDramaCountdown =
        widget.nextDramaCountdownSec != null && _hasNextDrama;
    final showChrome = !widget.isCleanMode &&
        !widget.isLocked &&
        widget.errorMessage.isEmpty &&
        widget.cellularWarningOverlay == null &&
        widget.playbackCompletedOverlay == null &&
        !hasNextDramaCountdown;
    final showPausedPlayIcon = !widget.isPlaying &&
        !widget.isResolving &&
        !widget.isBuffering &&
        widget.errorMessage.isEmpty &&
        widget.cellularWarningOverlay == null &&
        widget.playbackCompletedOverlay == null &&
        !hasNextDramaCountdown &&
        !_isHorizontalScrubbing;

    final compactHeight = stageSize.height < 640;

    return MouseRegion(
      key: const ValueKey('short_drama_stage_mouse_region'),
      cursor: widget.hideMouseCursor
          ? SystemMouseCursors.none
          : MouseCursor.defer,
      onHover: widget.onHoverVideoStage,
      onExit: widget.onExitVideoStage,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerSignal: widget.isDesktop ? _handleWheelSignal : null,
        child: ClipRect(
          child: ColoredBox(
            color: Colors.black,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // 1. Subtle blurred backdrop behind video for minor aspect mismatch
                if (isMobileFullScreen &&
                    widget.posterUrl.isNotEmpty &&
                    widget.routeTransitionSettled)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: Opacity(
                        opacity: 0.22,
                        child: ImageFiltered(
                          imageFilter: ImageFilter.blur(sigmaX: 26, sigmaY: 26),
                          child: CachedNetworkImage(
                            imageUrl: widget.posterUrl,
                            httpHeaders: MediaMetaService.imageHeadersFor(
                              widget.posterUrl,
                            ),
                            memCacheWidth: 96,
                            maxWidthDiskCache: 320,
                            fit: BoxFit.cover,
                            errorWidget: (_, _, _) => const SizedBox.shrink(),
                          ),
                        ),
                      ),
                    ),
                  ),

                // 2. Native Video Surface with vertical drag offset & episode slide transition
                AnimatedBuilder(
                  animation: _episodeSlideCtrl,
                  builder: (_, child) {
                    final slideT = Curves.easeOutCubic.transform(
                      _episodeSlideCtrl.value,
                    );
                    final enterOffset = _episodeSlideDirection == 0
                        ? 0.0
                        : _episodeSlideDirection * 36.0 * (1.0 - slideT);
                    final totalY = _verticalVisualOffset + enterOffset;
                    if (totalY.abs() < 0.2) return child!;
                    return Transform.translate(
                      offset: Offset(0, totalY),
                      child: child,
                    );
                  },
                  child: widget.videoMediaLayer,
                ),

                // 3. Danmaku overlay
                if (widget.danmakuOverlay != null)
                  Positioned.fill(child: widget.danmakuOverlay!),

                // 4. Primary Vertical-Swipe / Horizontal-Seek / Long-Press / Tap Gesture Layer
                Positioned.fill(
                  child: GestureDetector(
                    key: const ValueKey('short_drama_gesture_surface'),
                    behavior: HitTestBehavior.translucent,
                    onTapUp: _handleTapUp,
                    onLongPressStart: _handleLongPressStart,
                    onLongPressEnd: (_) => _finishLongPressBoost(),
                    onLongPressCancel: _finishLongPressBoost,
                    onPanStart: _handlePanStart,
                    onPanUpdate: (d) => _handlePanUpdate(d, stageSize),
                    onPanEnd: _handlePanEnd,
                    onPanCancel: _handlePanCancel,
                    child: const SizedBox.expand(),
                  ),
                ),

                // 5. Center translucent Play glyph when paused
                if (showPausedPlayIcon)
                  IgnorePointer(
                    child: Center(
                      child: Container(
                        key: const ValueKey('short_drama_paused_indicator'),
                        width: isMobileFullScreen ? 68 : 60,
                        height: isMobileFullScreen ? 68 : 60,
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.42),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.26),
                            width: 1.5,
                          ),
                        ),
                        child: Icon(
                          Icons.play_arrow_rounded,
                          color: Colors.white.withValues(alpha: 0.94),
                          size: isMobileFullScreen ? 42 : 36,
                        ),
                      ),
                    ),
                  ),

                // 6. Buffering / Resolving indicator
                if (widget.isResolving ||
                    (widget.isBuffering && widget.errorMessage.isEmpty))
                  IgnorePointer(
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 11,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xCC0A0B0E),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: KineoColors.hairline),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.2,
                                color: KineoColors.red,
                              ),
                            ),
                            const SizedBox(width: 10),
                            ValueListenableBuilder<int>(
                              valueListenable: widget.telemetryListenable,
                              builder: (_, _, _) => Text(
                                widget.isResolving
                                    ? widget.resolvingHint
                                    : widget.bufferingStatusLabel,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                // 7. Long-press 2x speed boost glowing top pill
                if (_isLongPressBoosting)
                  Positioned(
                    top: isMobileFullScreen ? 64 : 18,
                    left: 0,
                    right: 0,
                    child: IgnorePointer(
                      child: SafeArea(
                        bottom: false,
                        child: Center(
                          child: AnimatedBuilder(
                            animation: _speedPulseCtrl,
                            builder: (_, _) => Container(
                              key: const ValueKey(
                                'short_drama_speed_boost_pill',
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xE014171F),
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(
                                  color: KineoColors.red.withValues(
                                    alpha: 0.55 + _speedPulseCtrl.value * 0.45,
                                  ),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.fast_forward_rounded,
                                    color: KineoColors.red,
                                    size: 16,
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    '${widget.longPressSpeed}x 倍速播放中',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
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

                // 8. Vertical swipe episode switch preview banner
                if (_rawVerticalDragDy.abs() > 14)
                  _buildVerticalSwipeIndicator(isMobileFullScreen),

                // 9. Horizontal seek scrub preview HUD
                if (_isHorizontalScrubbing)
                  IgnorePointer(
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xDF0A0B0E),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: KineoColors.hairlineStrong),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '${formatPlaybackTime(_seekPreviewPos.inMilliseconds)} / ${formatPlaybackTime(widget.duration.inMilliseconds)}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              _formatSignedDelta(_seekDeltaSec),
                              style: const TextStyle(
                                color: KineoColors.red,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                // 10. Center transient HUD hint / Edge swipe feedback
                ValueListenableBuilder<String>(
                  valueListenable: widget.hudHintListenable,
                  builder: (_, hint, _) {
                    final effective =
                        _edgeSwipeHint.isNotEmpty ? _edgeSwipeHint : hint;
                    if (effective.isEmpty || _isHorizontalScrubbing) {
                      return const SizedBox.shrink();
                    }
                    return IgnorePointer(
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 9,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xD90A0B0E),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: KineoColors.hairlineStrong,
                            ),
                          ),
                          child: Text(
                            effective,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),

                // 11. Top Floating Chrome (Mobile full header OR Desktop mini badges)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
                    ignoring: !showChrome,
                    child: AnimatedOpacity(
                      opacity: showChrome ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 200),
                      child: isMobileFullScreen
                          ? _buildMobileTopBar()
                          : _buildDesktopOnVideoTopBar(),
                    ),
                  ),
                ),

                // 12. Landscape video detection hint pill (offers 1-tap switch)
                if (showChrome &&
                    _isLandscapeVideoDetected &&
                    !_landscapeHintDismissed)
                  Positioned(
                    top: isMobileFullScreen ? 58 : 44,
                    left: 12,
                    right: 12,
                    child: SafeArea(
                      bottom: false,
                      child: Center(
                        child: Container(
                          key: const ValueKey('short_drama_landscape_hint'),
                          padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
                          decoration: BoxDecoration(
                            color: const Color(0xCC14171F),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: KineoColors.gold.withValues(alpha: 0.45),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.stay_current_landscape_rounded,
                                size: 15,
                                color: KineoColors.gold,
                              ),
                              const SizedBox(width: 6),
                              const Flexible(
                                child: Text(
                                  '检测到横屏画面',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              InkWell(
                                onTap: widget.onSwitchToLandscapeLayout,
                                borderRadius: BorderRadius.circular(12),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: KineoColors.red,
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: const Text(
                                    '切换横屏',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 2),
                              InkWell(
                                onTap: () => setState(
                                  () => _landscapeHintDismissed = true,
                                ),
                                borderRadius: BorderRadius.circular(12),
                                child: const Padding(
                                  padding: EdgeInsets.all(3),
                                  child: Icon(
                                    Icons.close_rounded,
                                    size: 14,
                                    color: Colors.white70,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),

                // 13. Danmaku status brief toast
                if (showChrome &&
                    (widget.danmakuMatching || widget.danmakuToast.isNotEmpty))
                  Positioned(
                    top: isMobileFullScreen ? 62 : 42,
                    left: 12,
                    child: IgnorePointer(
                      child: SafeArea(
                        bottom: false,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xC00A0B0E),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: KineoColors.hairline),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (widget.danmakuMatching) ...[
                                const SizedBox(
                                  width: 11,
                                  height: 11,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 1.8,
                                    color: KineoColors.red,
                                  ),
                                ),
                                const SizedBox(width: 6),
                              ],
                              Text(
                                widget.danmakuMatching
                                    ? '加载弹幕中...'
                                    : widget.danmakuToast,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),

                // 14. Embedded Right Floating Action Rail (Mobile & Narrow Desktop Split)
                if (embedActionRailInside)
                  Positioned(
                    right: 10,
                    bottom: isMobileFullScreen
                        ? (compactHeight ? 116 : 132)
                        : 76,
                    child: IgnorePointer(
                      ignoring: !showChrome,
                      child: AnimatedOpacity(
                        opacity: showChrome ? 1.0 : 0.0,
                        duration: const Duration(milliseconds: 200),
                        child: SafeArea(
                          top: false,
                          left: false,
                          child: _buildEmbeddedActionRail(
                            compact: compactHeight || !isMobileFullScreen,
                          ),
                        ),
                      ),
                    ),
                  ),

                // 15. Bottom Overlay: Drama Info + Collection Bar + Slim Scrubber
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: IgnorePointer(
                    ignoring: !showChrome,
                    child: AnimatedOpacity(
                      opacity: showChrome ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 200),
                      child: isMobileFullScreen
                          ? _buildMobileBottomOverlay(
                              compactHeight: compactHeight,
                            )
                          : _buildDesktopOnVideoBottomOverlay(
                              stageWidth: stageSize.width,
                              reserveRightForRail: embedActionRailInside,
                            ),
                    ),
                  ),
                ),

                // 16. Clean Mode discreet exit button
                if (widget.isCleanMode && widget.errorMessage.isEmpty)
                  Positioned(
                    right: 14,
                    bottom: 20,
                    child: SafeArea(
                      top: false,
                      child: _FrostedPillButton(
                        key: const ValueKey('short_drama_exit_clean_btn'),
                        icon: Icons.visibility_rounded,
                        label: '退出清屏',
                        onTap: widget.onToggleCleanMode,
                      ),
                    ),
                  ),

                // 17. Skip Intro / Outro Countdown / Stats / Next-Drama Auto-Binge / Completed / Cellular / Error Overlays
                if (widget.skipIntroOverlay != null) widget.skipIntroOverlay!,
                if (widget.outroCountdownOverlay != null)
                  widget.outroCountdownOverlay!,
                if (widget.statsOverlay != null) widget.statsOverlay!,
                if (hasNextDramaCountdown)
                  Positioned.fill(
                    child: _buildNextDramaCountdownOverlay(),
                  ),
                if (widget.playbackCompletedOverlay != null &&
                    !hasNextDramaCountdown)
                  Positioned.fill(child: widget.playbackCompletedOverlay!),
                if (widget.cellularWarningOverlay != null)
                  Positioned.fill(child: widget.cellularWarningOverlay!),
                if (widget.errorMessage.isNotEmpty)
                  Positioned.fill(
                    child: widget.errorOverlayBuilder(
                      context,
                      stageSize.width < 360 || stageSize.height < 360,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildNextDramaCountdownOverlay() {
    final sec = widget.nextDramaCountdownSec ?? 0;
    final nextTitle = widget.nextShortDramaTitle.trim().isNotEmpty
        ? widget.nextShortDramaTitle.trim()
        : '下一部推荐短剧';
    return ColoredBox(
      color: const Color(0xC207080B),
      child: Center(
        child: Container(
          key: const ValueKey('short_drama_auto_next_card'),
          constraints: const BoxConstraints(maxWidth: 310),
          margin: const EdgeInsets.symmetric(horizontal: 18),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: const Color(0xF214171F),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: KineoColors.red.withValues(alpha: 0.45),
            ),
            boxShadow: const [
              BoxShadow(
                color: Color(0x99000000),
                blurRadius: 28,
                offset: Offset(0, 10),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 9,
                  vertical: 3,
                ),
                decoration: BoxDecoration(
                  color: KineoColors.red.withValues(alpha: 0.20),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '本剧已播完 · ${sec}s 后自动连刷',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: SizedBox(
                      width: 48,
                      height: 66,
                      child: widget.nextShortDramaPosterUrl.isNotEmpty
                          ? CachedNetworkImage(
                              imageUrl: widget.nextShortDramaPosterUrl,
                              httpHeaders: MediaMetaService.imageHeadersFor(
                                widget.nextShortDramaPosterUrl,
                              ),
                              memCacheWidth: 140,
                              fit: BoxFit.cover,
                              errorWidget: (_, _, _) => const ColoredBox(
                                color: Color(0xFF1F2430),
                                child: Icon(
                                  Icons.bolt_rounded,
                                  color: KineoColors.red,
                                  size: 22,
                                ),
                              ),
                            )
                          : const ColoredBox(
                              color: Color(0xFF1F2430),
                              child: Icon(
                                Icons.bolt_rounded,
                                color: KineoColors.red,
                                size: 22,
                              ),
                            ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text(
                          '下一部推荐短剧',
                          style: TextStyle(
                            color: KineoColors.gold,
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          nextTitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14.5,
                            fontWeight: FontWeight.w800,
                            height: 1.25,
                          ),
                        ),
                        if (widget.nextShortDramaRemarks.trim().isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            widget.nextShortDramaRemarks.trim(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Color(0xB8FFFFFF),
                              fontSize: 11.5,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  key: const ValueKey('short_drama_auto_next_now_btn'),
                  style: FilledButton.styleFrom(
                    backgroundColor: KineoColors.red,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 10),
                  ),
                  onPressed: widget.onNextShortDrama,
                  icon: const Icon(Icons.bolt_rounded, size: 18),
                  label: const Text(
                    '立即连刷下一部',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  if (widget.onReplayEpisode != null)
                    Expanded(
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          side: BorderSide(
                            color: Colors.white.withValues(alpha: 0.22),
                          ),
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: widget.onReplayEpisode,
                        child: const Text('重播本集'),
                      ),
                    ),
                  if (widget.onReplayEpisode != null &&
                      widget.onCancelNextDramaCountdown != null)
                    const SizedBox(width: 8),
                  if (widget.onCancelNextDramaCountdown != null)
                    Expanded(
                      child: TextButton(
                        style: TextButton.styleFrom(
                          foregroundColor: Colors.white70,
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: widget.onCancelNextDramaCountdown,
                        child: const Text('取消连刷'),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildVerticalSwipeIndicator(bool isMobileFullScreen) {
    final pullingUp = _rawVerticalDragDy < 0;
    final committed = _rawVerticalDragDy.abs() >= _verticalCommitPx;
    final String label;
    final IconData icon;
    if (pullingUp) {
      icon = Icons.keyboard_arrow_up_rounded;
      if (_hasNext) {
        if (committed) {
          final next = widget.nextEpisodeLabel.trim();
          label = next.isNotEmpty
              ? '松手播放 · $next'
              : '松手播放 · 第 ${widget.episodeIndex + 2} 集';
        } else {
          label = '上滑切换下一集';
        }
      } else if (_hasNextDrama) {
        final nextDrama = widget.nextShortDramaTitle.trim();
        label = committed
            ? (nextDrama.isNotEmpty ? '松手连刷下一部 · $nextDrama' : '松手连刷下一部推荐短剧')
            : (nextDrama.isNotEmpty ? '上滑连刷下一部 · $nextDrama' : '上滑连刷下一部推荐短剧');
      } else {
        label = '已经是最后一集';
      }
    } else {
      icon = Icons.keyboard_arrow_down_rounded;
      if (_hasPrev) {
        if (committed) {
          final prev = widget.prevEpisodeLabel.trim();
          label = prev.isNotEmpty
              ? '松手播放 · $prev'
              : '松手播放 · 第 ${widget.episodeIndex} 集';
        } else {
          label = '下滑切换上一集';
        }
      } else if (_hasPrevDrama) {
        final prevDrama = widget.prevShortDramaTitle.trim();
        label = committed
            ? (prevDrama.isNotEmpty ? '松手返回上一部 · $prevDrama' : '松手返回上一部短剧')
            : (prevDrama.isNotEmpty ? '下滑返回上一部 · $prevDrama' : '下滑返回上一部短剧');
      } else {
        label = '已经是第 1 集';
      }
    }

    final accent = committed &&
        ((pullingUp && _canGoDownAction) || (!pullingUp && _canGoUpAction));

    return Positioned(
      top: pullingUp ? null : (isMobileFullScreen ? 86 : 44),
      bottom: pullingUp ? (isMobileFullScreen ? 148 : 88) : null,
      left: 16,
      right: 16,
      child: IgnorePointer(
        child: Center(
          child: Container(
            key: const ValueKey('short_drama_swipe_indicator'),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            decoration: BoxDecoration(
              color: accent
                  ? KineoColors.red.withValues(alpha: 0.92)
                  : const Color(0xD90A0B0E),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: accent
                    ? Colors.white.withValues(alpha: 0.32)
                    : KineoColors.hairlineStrong,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, color: Colors.white, size: 18),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMobileTopBar() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xB8000000), Color(0x40000000), Color(0x00000000)],
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 10, 14),
          child: Row(
            children: [
              IconButton(
                key: const ValueKey('short_drama_back_btn'),
                onPressed: widget.onBack,
                icon: const Icon(
                  Icons.arrow_back_ios_new_rounded,
                  size: 20,
                  color: Colors.white,
                ),
                tooltip: '返回',
              ),
              Container(
                key: const ValueKey('short_drama_episode_badge'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 9,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.42),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.16),
                  ),
                ),
                child: Text(
                  _episodeProgressTag,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: ValueListenableBuilder<int>(
                  valueListenable: widget.telemetryListenable,
                  builder: (_, _, _) {
                    final label = widget.topTelemetryLabelBuilder();
                    if (label.isEmpty ||
                        !(widget.isBuffering || widget.isResolving)) {
                      return const SizedBox.shrink();
                    }
                    return Align(
                      alignment: Alignment.centerLeft,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: KineoColors.gold.withValues(alpha: 0.22),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: KineoColors.gold,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              if (widget.qualityLabel.isNotEmpty) ...[
                InkWell(
                  onTap:
                      widget.canSwitchQuality ? widget.onOpenQualitySheet : null,
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: widget.qualityLabel.contains('4K')
                          ? KineoColors.red.withValues(alpha: 0.88)
                          : Colors.black.withValues(alpha: 0.42),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.16),
                      ),
                    ),
                    child: Text(
                      widget.qualityLabel,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
              ],
              _TopIconBadgeButton(
                key: const ValueKey('short_drama_switch_landscape_btn'),
                icon: Icons.stay_current_landscape_rounded,
                tooltip: '切换横屏布局',
                onTap: widget.onSwitchToLandscapeLayout,
              ),
              const SizedBox(width: 6),
              _TopIconBadgeButton(
                key: const ValueKey('short_drama_more_btn'),
                icon: Icons.more_horiz_rounded,
                tooltip: '更多播放设置',
                onTap: widget.onOpenMoreSheet,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopOnVideoTopBar() {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 16),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x99000000), Color(0x00000000)],
        ),
      ),
      child: Row(
        children: [
          ValueListenableBuilder<int>(
            valueListenable: widget.telemetryListenable,
            builder: (_, _, _) {
              final label = widget.topTelemetryLabelBuilder();
              if (label.isEmpty ||
                  !(widget.isBuffering || widget.isResolving)) {
                return const SizedBox.shrink();
              }
              return Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.16),
                  ),
                ),
                child: Text(
                  label,
                  style: const TextStyle(
                    color: KineoColors.gold,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              );
            },
          ),
          const Spacer(),
          if (widget.qualityLabel.isNotEmpty)
            InkWell(
              onTap: widget.canSwitchQuality ? widget.onOpenQualitySheet : null,
              borderRadius: BorderRadius.circular(8),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: widget.qualityLabel.contains('4K')
                      ? KineoColors.red.withValues(alpha: 0.88)
                      : Colors.black.withValues(alpha: 0.48),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.18),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      widget.qualityLabel,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (widget.canSwitchQuality) ...[
                      const SizedBox(width: 2),
                      const Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 13,
                        color: Colors.white,
                      ),
                    ],
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildEmbeddedActionRail({required bool compact}) {
    final btnSize = compact ? 36.0 : 42.0;
    final gap = compact ? 8.0 : 12.0;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _OverlayRailButton(
          key: const ValueKey('short_drama_favorite_btn'),
          icon: widget.isFavorite
              ? Icons.favorite_rounded
              : Icons.favorite_border_rounded,
          label: widget.isFavorite ? '已追' : '追剧',
          active: widget.isFavorite,
          activeColor: const Color(0xFFFF2E4C),
          size: btnSize,
          onTap: widget.onToggleFavorite,
        ),
        SizedBox(height: gap),
        _OverlayRailButton(
          key: const ValueKey('short_drama_episodes_btn'),
          icon: Icons.playlist_play_rounded,
          label: _shortEpisodeCounter,
          size: btnSize,
          onTap: widget.onOpenEpisodesSheet,
        ),
        SizedBox(height: gap),
        _OverlayRailButton(
          key: const ValueKey('short_drama_speed_btn'),
          icon: Icons.speed_rounded,
          label: _speedBadgeLabel,
          active: (widget.speed - 1.0).abs() > 0.01,
          activeColor: KineoColors.gold,
          size: btnSize,
          onTap: widget.onOpenSpeedSheet,
        ),
        SizedBox(height: gap),
        _OverlayRailButton(
          key: const ValueKey('short_drama_danmaku_btn'),
          icon: widget.danmakuVisible && widget.danmakuLoaded
              ? Icons.subtitles_rounded
              : Icons.subtitles_off_outlined,
          label: '弹幕',
          active: widget.danmakuVisible && widget.danmakuLoaded,
          activeColor: KineoColors.red,
          size: btnSize,
          onTap: widget.onToggleDanmaku,
          onLongPress: widget.onOpenDanmakuSettings,
        ),
        SizedBox(height: gap),
        _OverlayRailButton(
          key: const ValueKey('short_drama_sources_btn'),
          icon: Icons.swap_horiz_rounded,
          label: '换源',
          size: btnSize,
          onTap: widget.onOpenSourcesSheet,
        ),
        SizedBox(height: gap),
        _OverlayRailButton(
          key: const ValueKey('short_drama_clean_btn'),
          icon: Icons.visibility_off_outlined,
          label: '清屏',
          size: btnSize,
          onTap: widget.onToggleCleanMode,
        ),
      ],
    );
  }

  Widget _buildMobileBottomOverlay({required bool compactHeight}) {
    final epSubtitle = _buildSubtitleLine();

    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [
            Color(0xE8000000),
            Color(0x99000000),
            Color(0x28000000),
            Color(0x00000000),
          ],
          stops: [0.0, 0.45, 0.78, 1.0],
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            14,
            24,
            14,
            compactHeight ? 6 : 10,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Bottom-left drama title & synopsis (leaves right margin for action rail)
              Padding(
                padding: const EdgeInsets.only(right: 68),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            widget.displayTitle,
                            key: const ValueKey('short_drama_mobile_title'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              shadows: [
                                Shadow(color: Colors.black87, blurRadius: 8),
                              ],
                            ),
                          ),
                        ),
                        if (widget.sourceLabel.isNotEmpty) ...[
                          const SizedBox(width: 7),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: KineoColors.red.withValues(alpha: 0.85),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              widget.sourceLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (!compactHeight && epSubtitle.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      GestureDetector(
                        onTap: widget.onShowSynopsisSheet ??
                            widget.onOpenEpisodesSheet,
                        child: Text(
                          epSubtitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.82),
                            fontSize: 12.5,
                            height: 1.35,
                            shadows: const [
                              Shadow(color: Colors.black87, blurRadius: 6),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),

              SizedBox(height: compactHeight ? 8 : 11),

              // Iconic Short-Drama Collection / Episode Picker Capsule Bar + 1-Tap Next Drama Pill
              Row(
                children: [
                  Expanded(
                    child: InkWell(
                      key: const ValueKey('short_drama_collection_bar'),
                      onTap: widget.onOpenEpisodesSheet,
                      borderRadius: BorderRadius.circular(11),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 8.5,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xB8181B24),
                          borderRadius: BorderRadius.circular(11),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.14),
                          ),
                        ),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: KineoColors.red,
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: const Text(
                                '合集',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                            const SizedBox(width: 7),
                            Expanded(
                              child: Text(
                                '${widget.displayTitle} · $_episodeProgressTag',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              '选集',
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.82),
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(width: 2),
                            Icon(
                              Icons.chevron_right_rounded,
                              size: 16,
                              color: Colors.white.withValues(alpha: 0.82),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (_hasNextDrama) ...[
                    const SizedBox(width: 8),
                    InkWell(
                      key: const ValueKey('short_drama_next_drama_btn'),
                      onTap: widget.onNextShortDrama,
                      onLongPress: widget.onOpenRecommendsSheet,
                      borderRadius: BorderRadius.circular(11),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8.5,
                        ),
                        decoration: BoxDecoration(
                          color: KineoColors.red.withValues(alpha: 0.88),
                          borderRadius: BorderRadius.circular(11),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.22),
                          ),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '下一部',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            SizedBox(width: 2),
                            Icon(
                              Icons.skip_next_rounded,
                              size: 16,
                              color: Colors.white,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),

              const SizedBox(height: 6),

              // Ultra-slim Bottom Progress Scrubber
              PlayerProgressBar(
                duration: widget.duration,
                positionListenable: widget.positionListenable,
                bufferedListenable: widget.bufferedListenable,
                skipConfig: widget.skipConfig,
                chapters: widget.chapters,
                abLoopStart: widget.abLoopStart,
                abLoopEnd: widget.abLoopEnd,
                heatmapData: widget.showHeatmap ? widget.heatmapData : null,
                showHeatmap: widget.showHeatmap,
                compact: true,
                onSeekStart: widget.onSeekStart,
                onSeekUpdate: widget.onSeekUpdate,
                onSeekEnd: widget.onSeekEnd,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopOnVideoBottomOverlay({
    required double stageWidth,
    required bool reserveRightForRail,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 22, 12, 8),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [
            Color(0xE0000000),
            Color(0x88000000),
            Color(0x00000000),
          ],
          stops: [0.0, 0.55, 1.0],
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.only(right: reserveRightForRail ? 56 : 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '${widget.displayTitle} · ${widget.currentEpisodeLabel.isNotEmpty ? widget.currentEpisodeLabel : _episodeProgressTag}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      shadows: [Shadow(color: Colors.black87, blurRadius: 6)],
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          PlayerProgressBar(
            duration: widget.duration,
            positionListenable: widget.positionListenable,
            bufferedListenable: widget.bufferedListenable,
            skipConfig: widget.skipConfig,
            chapters: widget.chapters,
            abLoopStart: widget.abLoopStart,
            abLoopEnd: widget.abLoopEnd,
            heatmapData: widget.showHeatmap ? widget.heatmapData : null,
            showHeatmap: widget.showHeatmap,
            compact: true,
            onSeekStart: widget.onSeekStart,
            onSeekUpdate: widget.onSeekUpdate,
            onSeekEnd: widget.onSeekEnd,
          ),
          Row(
            children: [
              IconButton(
                key: const ValueKey('short_drama_play_pause_btn'),
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                padding: const EdgeInsets.all(4),
                onPressed: widget.onTogglePlayPause,
                icon: Icon(
                  widget.isPlaying
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  color: Colors.white,
                  size: 22,
                ),
                tooltip: widget.isPlaying ? '暂停 (Space)' : '播放 (Space)',
              ),
              if (widget.isDesktop)
                ValueListenableBuilder<double>(
                  valueListenable: widget.volumeListenable,
                  builder: (_, vol, _) => IconButton(
                    visualDensity: VisualDensity.compact,
                    constraints:
                        const BoxConstraints(minWidth: 32, minHeight: 32),
                    padding: const EdgeInsets.all(4),
                    onPressed: widget.onToggleMute,
                    icon: Icon(
                      vol <= 0.5
                          ? Icons.volume_off_rounded
                          : Icons.volume_up_rounded,
                      color: Colors.white,
                      size: 18,
                    ),
                    tooltip: '静音 (M)',
                  ),
                ),
              const Spacer(),
              if (stageWidth >= 280)
                InkWell(
                  onTap: widget.onOpenSpeedSheet,
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: (widget.speed - 1.0).abs() > 0.01
                          ? KineoColors.red.withValues(alpha: 0.85)
                          : Colors.white.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      _speedBadgeLabel,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              const SizedBox(width: 4),
              IconButton(
                key: const ValueKey('short_drama_fullscreen_btn'),
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                padding: const EdgeInsets.all(4),
                onPressed: widget.onToggleFullscreen,
                icon: Icon(
                  (widget.isDesktopFullscreen || widget.isTheaterFullscreen)
                      ? Icons.fullscreen_exit_rounded
                      : Icons.fullscreen_rounded,
                  color: Colors.white,
                  size: 20,
                ),
                tooltip: (widget.isDesktopFullscreen ||
                        widget.isTheaterFullscreen)
                    ? '退出全屏 (F)'
                    : '全屏 (F)',
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _buildSubtitleLine() {
    final parts = <String>[];
    if (widget.currentEpisodeLabel.isNotEmpty) {
      parts.add(widget.currentEpisodeLabel);
    }
    if (widget.remarks.trim().isNotEmpty) {
      parts.add(widget.remarks.trim());
    }
    final cleanSynopsis = widget.synopsis
        .replaceAll(RegExp(r'<[^>]+>'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (cleanSynopsis.isNotEmpty) {
      parts.add(cleanSynopsis);
    }
    return parts.join(' · ');
  }
}

/// Reusable compact Short Drama header card displayed at the top of both the
/// Desktop Right Dock and the Mobile Slide-Up Episode/Source Drawer.
class ShortDramaHeaderCard extends StatefulWidget {
  const ShortDramaHeaderCard({
    super.key,
    required this.title,
    required this.posterUrl,
    required this.episodeTag,
    required this.sourceLabel,
    required this.remarks,
    required this.synopsis,
    required this.isFavorite,
    required this.onToggleFavorite,
  });

  final String title;
  final String posterUrl;
  final String episodeTag;
  final String sourceLabel;
  final String remarks;
  final String synopsis;
  final bool isFavorite;
  final VoidCallback onToggleFavorite;

  @override
  State<ShortDramaHeaderCard> createState() => _ShortDramaHeaderCardState();
}

class _ShortDramaHeaderCardState extends State<ShortDramaHeaderCard> {
  bool _expanded = false;

  String get _cleanSynopsis => widget.synopsis
      .replaceAll(RegExp(r'<[^>]+>'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final cleanSynopsis = _cleanSynopsis;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Mini vertical poster thumbnail
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  width: 46,
                  height: 64,
                  child: widget.posterUrl.isNotEmpty
                      ? CachedNetworkImage(
                          imageUrl: widget.posterUrl,
                          httpHeaders: MediaMetaService.imageHeadersFor(
                            widget.posterUrl,
                          ),
                          memCacheWidth: 140,
                          fit: BoxFit.cover,
                          placeholder: (_, _) => ColoredBox(
                            color: p.surfaceElevated,
                            child: Icon(
                              Icons.bolt_rounded,
                              color: p.red.withValues(alpha: 0.7),
                              size: 20,
                            ),
                          ),
                          errorWidget: (_, _, _) => ColoredBox(
                            color: p.surfaceElevated,
                            child: Icon(
                              Icons.bolt_rounded,
                              color: p.red.withValues(alpha: 0.7),
                              size: 20,
                            ),
                          ),
                        )
                      : ColoredBox(
                          color: p.surfaceElevated,
                          child: Icon(
                            Icons.bolt_rounded,
                            color: p.red.withValues(alpha: 0.8),
                            size: 22,
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      widget.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: p.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        height: 1.25,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: p.red.withValues(
                              alpha: p.isDark ? 0.20 : 0.10,
                            ),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            widget.episodeTag,
                            style: TextStyle(
                              color: p.isDark ? Colors.white : p.red,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (widget.remarks.trim().isNotEmpty)
                          Text(
                            widget.remarks.trim(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: p.textSecondary,
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              InkWell(
                onTap: widget.onToggleFavorite,
                borderRadius: BorderRadius.circular(16),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: widget.isFavorite
                        ? p.red.withValues(alpha: p.isDark ? 0.22 : 0.12)
                        : p.surfaceElevated,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: widget.isFavorite ? p.red : p.hairline,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        widget.isFavorite
                            ? Icons.favorite_rounded
                            : Icons.favorite_border_rounded,
                        size: 13.5,
                        color: widget.isFavorite ? p.red : p.textPrimary,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        widget.isFavorite ? '已追' : '追剧',
                        style: TextStyle(
                          color: widget.isFavorite
                              ? (p.isDark ? Colors.white : p.red)
                              : p.textPrimary,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (cleanSynopsis.isNotEmpty) ...[
            const SizedBox(height: 8),
            InkWell(
              onTap: () => setState(() => _expanded = !_expanded),
              borderRadius: BorderRadius.circular(6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Text(
                      cleanSynopsis,
                      maxLines: _expanded ? 6 : 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: p.textSecondary,
                        fontSize: 11.5,
                        height: 1.4,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    _expanded
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    size: 15,
                    color: p.textMuted,
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _AmbientPosterBackdrop extends StatelessWidget {
  const _AmbientPosterBackdrop({
    required this.posterUrl,
    required this.baseColor,
    required this.isDark,
    required this.hadEntranceAnimation,
  });

  final String posterUrl;
  final Color baseColor;
  final bool isDark;
  final bool hadEntranceAnimation;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(
          begin: hadEntranceAnimation ? 0.0 : 1.0,
          end: 1.0,
        ),
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
        builder: (_, opacity, child) => Opacity(opacity: opacity, child: child),
        child: RepaintBoundary(
          child: Stack(
            fit: StackFit.expand,
            children: [
              ImageFiltered(
                imageFilter: ImageFilter.blur(sigmaX: 44, sigmaY: 44),
                child: CachedNetworkImage(
                  imageUrl: posterUrl,
                  httpHeaders: MediaMetaService.imageHeadersFor(posterUrl),
                  memCacheWidth: 128,
                  maxWidthDiskCache: 512,
                  fit: BoxFit.cover,
                  color: Colors.white.withValues(alpha: isDark ? 0.24 : 0.14),
                  colorBlendMode: BlendMode.modulate,
                  errorWidget: (_, _, _) => const SizedBox.shrink(),
                ),
              ),
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(-0.15, 0.0),
                    radius: 1.15,
                    colors: [
                      baseColor.withValues(alpha: isDark ? 0.42 : 0.56),
                      baseColor.withValues(alpha: isDark ? 0.84 : 0.88),
                      baseColor,
                    ],
                    stops: const [0.0, 0.65, 1.0],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DesktopHeaderActionChip extends StatelessWidget {
  const _DesktopHeaderActionChip({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.tooltip = '',
    this.highlighted = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final String tooltip;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final chip = InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6.5),
        decoration: BoxDecoration(
          color: highlighted
              ? p.red.withValues(alpha: p.isDark ? 0.20 : 0.10)
              : p.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: highlighted ? p.red.withValues(alpha: 0.5) : p.hairlineStrong,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 15,
              color: highlighted ? p.red : p.textPrimary,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                color: highlighted
                    ? (p.isDark ? Colors.white : p.red)
                    : p.textPrimary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
    if (tooltip.isEmpty) return chip;
    return Tooltip(message: tooltip, child: chip);
  }
}

class _SideCircleAction extends StatelessWidget {
  const _SideCircleAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.onLongPress,
    this.active = false,
    this.activeColor = KineoColors.red,
    this.size = 44,
    this.darkGlass = true,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool active;
  final Color activeColor;
  final double size;
  final bool darkGlass;

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      borderRadius: BorderRadius.circular(size / 2 + 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              color: active
                  ? activeColor.withValues(alpha: darkGlass ? 0.22 : 0.14)
                  : (darkGlass
                      ? const Color(0xB8161922)
                      : p.surface.withValues(alpha: 0.94)),
              shape: BoxShape.circle,
              border: Border.all(
                color: active
                    ? activeColor.withValues(alpha: 0.65)
                    : (darkGlass
                        ? Colors.white.withValues(alpha: 0.14)
                        : p.hairlineStrong),
              ),
            ),
            child: Icon(
              icon,
              size: size * 0.48,
              color: active
                  ? activeColor
                  : (darkGlass ? Colors.white : p.textPrimary),
            ),
          ),
          const SizedBox(height: 3),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: active
                  ? activeColor
                  : (darkGlass ? Colors.white70 : p.textSecondary),
              fontSize: 10.5,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

class _OverlayRailButton extends StatelessWidget {
  const _OverlayRailButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.onLongPress,
    this.active = false,
    this.activeColor = KineoColors.red,
    this.size = 42,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool active;
  final Color activeColor;
  final double size;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      onLongPress: onLongPress,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              color: active
                  ? activeColor.withValues(alpha: 0.24)
                  : Colors.black.withValues(alpha: 0.38),
              shape: BoxShape.circle,
              border: Border.all(
                color: active
                    ? activeColor.withValues(alpha: 0.72)
                    : Colors.white.withValues(alpha: 0.18),
              ),
            ),
            child: Icon(
              icon,
              size: size * 0.52,
              color: active ? activeColor : Colors.white,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: active ? activeColor : Colors.white,
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              shadows: const [Shadow(color: Colors.black87, blurRadius: 6)],
            ),
          ),
        ],
      ),
    );
  }
}

class _TopIconBadgeButton extends StatelessWidget {
  const _TopIconBadgeButton({
    super.key,
    required this.icon,
    required this.onTap,
    required this.tooltip,
  });

  final IconData icon;
  final VoidCallback onTap;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.42),
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
          ),
          child: Icon(icon, size: 18, color: Colors.white),
        ),
      ),
    );
  }
}

class _FrostedPillButton extends StatelessWidget {
  const _FrostedPillButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: const Color(0xB80A0B0E),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: Colors.white),
            const SizedBox(width: 5),
            Text(
              label,
              style: const TextStyle(
                color: Colors.white,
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
