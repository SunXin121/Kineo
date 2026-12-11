import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/player/player_utils.dart';
import '../../theme/kineo_theme.dart';

/// Translucent floating pill button shown in the bottom-left while playback
/// sits inside the configured intro window (`跳过片头 ->`), dismissible.
class SkipIntroFloatingButton extends StatelessWidget {
  const SkipIntroFloatingButton({
    super.key,
    required this.onSkip,
    this.onDismiss,
    this.label = '跳过片头',
    this.targetPosition,
  });

  final VoidCallback onSkip;
  final VoidCallback? onDismiss;
  final String label;
  final Duration? targetPosition;

  @override
  Widget build(BuildContext context) {
    final hint = targetPosition != null && targetPosition!.inMilliseconds > 0
        ? ' · ${formatPlaybackTime(targetPosition!.inMilliseconds)}'
        : '';
    return Material(
      color: Colors.transparent,
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xDF0E1118),
          borderRadius: BorderRadius.circular(24),
          border: Border.all(
            color: KineoColors.gold.withValues(alpha: 0.45),
          ),
          boxShadow: const [
            BoxShadow(
              color: Color(0x88000000),
              blurRadius: 14,
              offset: Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            InkWell(
              key: const ValueKey('skip_intro_btn'),
              onTap: onSkip,
              borderRadius: BorderRadius.horizontal(
                left: const Radius.circular(24),
                right: Radius.circular(onDismiss == null ? 24 : 4),
              ),
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  14,
                  9,
                  onDismiss == null ? 14 : 10,
                  9,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.skip_next_rounded,
                      size: 17,
                      color: KineoColors.gold,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '$label$hint',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(width: 4),
                    const Icon(
                      Icons.arrow_forward_rounded,
                      size: 14,
                      color: KineoColors.textSecondary,
                    ),
                  ],
                ),
              ),
            ),
            if (onDismiss != null) ...[
              Container(
                width: 1,
                height: 18,
                color: KineoColors.hairlineStrong,
              ),
              InkWell(
                key: const ValueKey('skip_intro_dismiss_btn'),
                onTap: onDismiss,
                borderRadius: const BorderRadius.horizontal(
                  right: Radius.circular(24),
                ),
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                  child: Icon(
                    Icons.close_rounded,
                    size: 15,
                    color: KineoColors.textSecondary,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Sleek bottom-right cinema countdown card shown during the outro window
/// before auto-advancing to the next episode.
class OutroCountdownCard extends StatelessWidget {
  const OutroCountdownCard({
    super.key,
    required this.secondsRemaining,
    required this.nextEpisodeLabel,
    required this.onPlayNextNow,
    required this.onCancel,
    this.totalCountdownSeconds = 5,
  });

  final int secondsRemaining;
  final String nextEpisodeLabel;
  final VoidCallback onPlayNextNow;
  final VoidCallback onCancel;
  final int totalCountdownSeconds;

  @override
  Widget build(BuildContext context) {
    final safeTotal = math.max(1, totalCountdownSeconds);
    final safeRem = secondsRemaining.clamp(0, safeTotal);
    final progress = (safeRem / safeTotal).clamp(0.0, 1.0);
    final suffix = nextEpisodeLabel.trim().isNotEmpty
        ? ' · ${nextEpisodeLabel.trim()}'
        : '';

    return Material(
      color: Colors.transparent,
      child: Container(
        key: const ValueKey('outro_countdown_card'),
        width: 288,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: const Color(0xEB0E1118),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: KineoColors.hairlineStrong),
          boxShadow: const [
            BoxShadow(
              color: Color(0xA6000000),
              blurRadius: 20,
              offset: Offset(0, 6),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Top countdown depletion bar
            SizedBox(
              height: 3,
              child: Stack(
                children: [
                  Container(color: Colors.white.withValues(alpha: 0.12)),
                  FractionallySizedBox(
                    widthFactor: progress,
                    child: Container(color: KineoColors.red),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: KineoColors.red.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Text(
                          '即将连播',
                          style: TextStyle(
                            color: KineoColors.redHover,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '$safeRem 秒后播放下一集$suffix',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 11),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      OutlinedButton(
                        key: const ValueKey('outro_cancel_btn'),
                        onPressed: onCancel,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: KineoColors.textSecondary,
                          side: const BorderSide(
                            color: KineoColors.hairlineStrong,
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 7,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: const Text(
                          '取消',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.icon(
                        key: const ValueKey('outro_play_now_btn'),
                        onPressed: onPlayNextNow,
                        icon: const Icon(Icons.play_arrow_rounded, size: 16),
                        label: const Text(
                          '立即播放',
                          style: TextStyle(fontSize: 12),
                        ),
                        style: FilledButton.styleFrom(
                          backgroundColor: KineoColors.red,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 7,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Centered end-of-episode overlay shown when playback completes with
/// auto-next disabled or on the final episode.
class PlaybackCompletedOverlay extends StatelessWidget {
  const PlaybackCompletedOverlay({
    super.key,
    required this.title,
    required this.onReplay,
    this.episodeLabel = '',
    this.nextEpisodeLabel = '',
    this.onPlayNext,
    this.onClose,
  });

  final String title;
  final String episodeLabel;
  final String nextEpisodeLabel;
  final VoidCallback onReplay;
  final VoidCallback? onPlayNext;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final epLine = episodeLabel.trim();
    final nextSuffix = nextEpisodeLabel.trim().isNotEmpty
        ? ' (${nextEpisodeLabel.trim()})'
        : '';

    return Container(
      key: const ValueKey('playback_completed_overlay'),
      color: const Color(0xC80A0B0E),
      alignment: Alignment.center,
      padding: const EdgeInsets.all(20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 22),
          decoration: BoxDecoration(
            color: const Color(0xF014171F),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: KineoColors.hairlineStrong),
            boxShadow: const [
              BoxShadow(
                color: Color(0xA6000000),
                blurRadius: 28,
                offset: Offset(0, 10),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: KineoColors.red.withValues(alpha: 0.18),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: KineoColors.red.withValues(alpha: 0.5),
                  ),
                ),
                child: const Icon(
                  Icons.check_rounded,
                  color: KineoColors.redHover,
                  size: 24,
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                '播放已结束',
                style: TextStyle(
                  color: KineoColors.textSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.4,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (epLine.isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(
                  epLine,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: KineoColors.textSecondary,
                    fontSize: 12.5,
                  ),
                ),
              ],
              const SizedBox(height: 18),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  if (onPlayNext != null)
                    FilledButton.icon(
                      key: const ValueKey('completed_next_btn'),
                      onPressed: onPlayNext,
                      icon: const Icon(Icons.skip_next_rounded, size: 18),
                      label: Text('播放下一集$nextSuffix'),
                      style: FilledButton.styleFrom(
                        backgroundColor: KineoColors.red,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                      ),
                    ),
                  OutlinedButton.icon(
                    key: const ValueKey('completed_replay_btn'),
                    onPressed: onReplay,
                    icon: const Icon(Icons.replay_rounded, size: 17),
                    label: const Text('重播本集'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: const BorderSide(
                        color: KineoColors.hairlineStrong,
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                    ),
                  ),
                  if (onClose != null)
                    TextButton(
                      key: const ValueKey('completed_close_btn'),
                      onPressed: onClose,
                      style: TextButton.styleFrom(
                        foregroundColor: KineoColors.textSecondary,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                      ),
                      child: const Text('关闭'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Translucent monospace telemetry HUD ("Stats for Nerds") showing live decode,
/// color, bitrate, buffer, and network throughput diagnostics from
/// [PlayerTechStats]. Supports toggling between top-left and top-right corners.
class StatsForNerdsOverlay extends StatefulWidget {
  const StatsForNerdsOverlay({
    super.key,
    required this.stats,
    this.initialAlignRight = false,
    this.onClose,
  });

  final PlayerTechStats stats;
  final bool initialAlignRight;
  final VoidCallback? onClose;

  @override
  State<StatsForNerdsOverlay> createState() => _StatsForNerdsOverlayState();
}

class _StatsForNerdsOverlayState extends State<StatsForNerdsOverlay> {
  late bool _alignRight;

  @override
  void initState() {
    super.initState();
    _alignRight = widget.initialAlignRight;
  }

  String _codecLine(PlayerTechStats s) {
    final v = s.videoCodec.trim().isNotEmpty ? s.videoCodec.trim() : '—';
    final a = s.audioCodec.trim().isNotEmpty ? s.audioCodec.trim() : '—';
    return '$v / $a';
  }

  String _bitrateLine(PlayerTechStats s) {
    if (s.videoBitrateBps <= 0 && s.audioBitrateBps <= 0) return '—';
    return 'V ${s.videoBitrateLabel} · A ${s.audioBitrateLabel}';
  }

  String _speedLine(PlayerTechStats s) {
    if (s.proxySpeedLabel.isNotEmpty) return s.proxySpeedLabel;
    return s.cacheSpeedLabel;
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.stats;
    return Align(
      alignment: _alignRight ? Alignment.topRight : Alignment.topLeft,
      child: Material(
        color: Colors.transparent,
        child: Container(
          key: const ValueKey('stats_for_nerds_panel'),
          width: 296,
          padding: const EdgeInsets.fromLTRB(12, 9, 10, 10),
          decoration: BoxDecoration(
            color: const Color(0xCF080A0E),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: KineoColors.hairlineStrong),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.analytics_outlined,
                    size: 14,
                    color: KineoColors.gold,
                  ),
                  const SizedBox(width: 6),
                  const Expanded(
                    child: Text(
                      '统计信息 (Stats for Nerds)',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (s.isHdr)
                    Container(
                      margin: const EdgeInsets.only(right: 4),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: KineoColors.gold.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(
                          color: KineoColors.gold.withValues(alpha: 0.6),
                          width: 0.8,
                        ),
                      ),
                      child: const Text(
                        'HDR',
                        style: TextStyle(
                          color: KineoColors.gold,
                          fontSize: 9.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  InkWell(
                    key: const ValueKey('stats_toggle_side_btn'),
                    onTap: () => setState(() => _alignRight = !_alignRight),
                    borderRadius: BorderRadius.circular(6),
                    child: Padding(
                      padding: const EdgeInsets.all(3),
                      child: Icon(
                        _alignRight
                            ? Icons.align_horizontal_left_rounded
                            : Icons.align_horizontal_right_rounded,
                        size: 14,
                        color: KineoColors.textSecondary,
                      ),
                    ),
                  ),
                  if (widget.onClose != null)
                    InkWell(
                      key: const ValueKey('stats_close_btn'),
                      onTap: widget.onClose,
                      borderRadius: BorderRadius.circular(6),
                      child: const Padding(
                        padding: EdgeInsets.all(3),
                        child: Icon(
                          Icons.close_rounded,
                          size: 14,
                          color: KineoColors.textSecondary,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              const Divider(height: 1, color: KineoColors.hairline),
              const SizedBox(height: 6),
              _StatRow(label: '分辨率', value: s.resolutionLabel),
              _StatRow(label: '编解码', value: _codecLine(s)),
              _StatRow(label: '码率', value: _bitrateLine(s)),
              _StatRow(
                label: '帧率/丢帧',
                value: '${s.fpsLabel} (drop: ${s.droppedFrames})',
              ),
              _StatRow(label: '硬解', value: s.hwdecLabel),
              _StatRow(label: '色彩/HDR', value: s.colorInfoLabel),
              _StatRow(label: '缓冲时长', value: s.cacheDurationLabel),
              _StatRow(label: '缓冲/代理', value: _speedLine(s)),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatRow extends StatelessWidget {
  const _StatRow({
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1.8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 64,
            child: Text(
              label,
              style: const TextStyle(
                color: KineoColors.textSecondary,
                fontSize: 10.5,
                fontFamily: 'monospace',
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: KineoColors.textPrimary,
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
                fontFamily: 'monospace',
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Compact translucent status pill for mobile immersive top bar displaying
/// live wall-clock (`HH:mm`) alongside battery icon & percentage.
class MobileStatusBarPill extends StatefulWidget {
  const MobileStatusBarPill({
    super.key,
    this.batteryLevel,
    this.isCharging = false,
    this.batteryInfoLoader,
    this.clockBuilder,
    this.autoRefresh = true,
  });

  final int? batteryLevel;
  final bool isCharging;
  final Future<({int level, bool isCharging})> Function()? batteryInfoLoader;
  final DateTime Function()? clockBuilder;
  final bool autoRefresh;

  @override
  State<MobileStatusBarPill> createState() => _MobileStatusBarPillState();
}

class _MobileStatusBarPillState extends State<MobileStatusBarPill> {
  late DateTime _now;
  int? _loadedLevel;
  bool _loadedCharging = false;
  Timer? _clockTimer;
  Timer? _batteryTimer;

  @override
  void initState() {
    super.initState();
    _now = (widget.clockBuilder ?? DateTime.now)();
    if (widget.batteryInfoLoader != null) {
      unawaited(_refreshBattery());
    }
    if (widget.autoRefresh) {
      _clockTimer = Timer.periodic(const Duration(seconds: 15), (_) {
        if (!mounted) return;
        setState(() => _now = (widget.clockBuilder ?? DateTime.now)());
      });
      if (widget.batteryInfoLoader != null) {
        _batteryTimer = Timer.periodic(const Duration(seconds: 45), (_) {
          unawaited(_refreshBattery());
        });
      }
    }
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    _batteryTimer?.cancel();
    super.dispose();
  }

  Future<void> _refreshBattery() async {
    final loader = widget.batteryInfoLoader;
    if (loader == null) return;
    try {
      final info = await loader();
      if (!mounted) return;
      setState(() {
        _loadedLevel = info.level >= 0 ? info.level.clamp(0, 100) : null;
        _loadedCharging = info.isCharging;
      });
    } catch (_) {
      // Ignore platform query errors gracefully.
    }
  }

  IconData _batteryIcon(int level, bool charging) {
    if (charging) return Icons.battery_charging_full_rounded;
    if (level >= 90) return Icons.battery_full_rounded;
    if (level >= 70) return Icons.battery_6_bar_rounded;
    if (level >= 50) return Icons.battery_4_bar_rounded;
    if (level >= 25) return Icons.battery_2_bar_rounded;
    if (level >= 15) return Icons.battery_1_bar_rounded;
    return Icons.battery_alert_rounded;
  }

  @override
  Widget build(BuildContext context) {
    final level = widget.batteryLevel ?? _loadedLevel;
    final charging = widget.batteryLevel != null
        ? widget.isCharging
        : _loadedCharging;
    final timeStr =
        '${_now.hour.toString().padLeft(2, '0')}:${_now.minute.toString().padLeft(2, '0')}';

    final Color batteryColor;
    if (charging) {
      batteryColor = KineoColors.success;
    } else if (level != null && level <= 15) {
      batteryColor = KineoColors.redHover;
    } else {
      batteryColor = Colors.white.withValues(alpha: 0.9);
    }

    return Container(
      key: const ValueKey('mobile_status_bar_pill'),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0x990A0B0E),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: KineoColors.hairline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            timeStr,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          if (level != null && level >= 0) ...[
            const SizedBox(width: 6),
            Icon(_batteryIcon(level, charging), size: 14, color: batteryColor),
            const SizedBox(width: 2),
            Text(
              '$level%',
              style: TextStyle(
                color: batteryColor,
                fontSize: 11,
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Non-intrusive overlay card warning the user they are playing over cellular
/// mobile data (`当前使用移动网络，是否继续播放？`).
class CellularWarningOverlay extends StatelessWidget {
  const CellularWarningOverlay({
    super.key,
    required this.onContinue,
    required this.onDontRemindAgain,
    this.onCancel,
    this.detailText,
  });

  final VoidCallback onContinue;
  final VoidCallback onDontRemindAgain;
  final VoidCallback? onCancel;
  final String? detailText;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('cellular_warning_overlay'),
      color: const Color(0xBA0A0B0E),
      alignment: Alignment.center,
      padding: const EdgeInsets.all(20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
          decoration: BoxDecoration(
            color: const Color(0xF214171F),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: KineoColors.hairlineStrong),
            boxShadow: const [
              BoxShadow(
                color: Color(0x99000000),
                blurRadius: 24,
                offset: Offset(0, 8),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: KineoColors.warning.withValues(alpha: 0.16),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.signal_cellular_alt_rounded,
                  color: KineoColors.warning,
                  size: 22,
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                '当前使用移动网络，是否继续播放？',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (detailText != null && detailText!.trim().isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  detailText!.trim(),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: KineoColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  OutlinedButton(
                    key: const ValueKey('cellular_dont_remind_btn'),
                    onPressed: onDontRemindAgain,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: KineoColors.textSecondary,
                      side: const BorderSide(color: KineoColors.hairlineStrong),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 9,
                      ),
                    ),
                    child: const Text('不再提醒', style: TextStyle(fontSize: 12.5)),
                  ),
                  const SizedBox(width: 10),
                  FilledButton(
                    key: const ValueKey('cellular_continue_btn'),
                    onPressed: onContinue,
                    style: FilledButton.styleFrom(
                      backgroundColor: KineoColors.red,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 9,
                      ),
                    ),
                    child: const Text('继续播放', style: TextStyle(fontSize: 12.5)),
                  ),
                ],
              ),
              if (onCancel != null) ...[
                const SizedBox(height: 6),
                TextButton(
                  key: const ValueKey('cellular_cancel_btn'),
                  onPressed: onCancel,
                  style: TextButton.styleFrom(
                    foregroundColor: KineoColors.textMuted,
                    visualDensity: VisualDensity.compact,
                  ),
                  child: const Text('暂不播放', style: TextStyle(fontSize: 12)),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Pinned draggable bottom-right mini video container displayed when the user
/// scrolls past the embedded player stage on VOD pages.
class InPageMiniPlayerOverlay extends StatefulWidget {
  const InPageMiniPlayerOverlay({
    super.key,
    required this.videoChild,
    required this.isPlaying,
    required this.onTogglePlayPause,
    required this.onExpand,
    required this.onClose,
    this.title = '',
    this.progress = 0.0,
    this.width = 304.0,
    this.initialMargin = const EdgeInsets.only(right: 20, bottom: 20),
  });

  final Widget videoChild;
  final bool isPlaying;
  final VoidCallback onTogglePlayPause;
  final VoidCallback onExpand;
  final VoidCallback onClose;
  final String title;
  final double progress; // 0.0..1.0
  final double width;
  final EdgeInsets initialMargin;

  @override
  State<InPageMiniPlayerOverlay> createState() =>
      _InPageMiniPlayerOverlayState();
}

class _InPageMiniPlayerOverlayState extends State<InPageMiniPlayerOverlay> {
  // Offset relative to initial bottom-right anchor (negative = up/left).
  Offset _dragOffset = Offset.zero;
  bool _controlsVisible = true;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewportW = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        final viewportH = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : MediaQuery.sizeOf(context).height;

        final cardW = widget.width
            .clamp(196.0, math.max(196.0, viewportW - 24))
            .toDouble();
        final cardH = cardW * 9.0 / 16.0;

        final baseLeft =
            math.max(12.0, viewportW - cardW - widget.initialMargin.right);
        final baseTop =
            math.max(12.0, viewportH - cardH - widget.initialMargin.bottom);

        final maxLeft = math.max(12.0, viewportW - cardW - 12.0);
        final maxTop = math.max(12.0, viewportH - cardH - 12.0);

        final left =
            (baseLeft + _dragOffset.dx).clamp(12.0, maxLeft).toDouble();
        final top = (baseTop + _dragOffset.dy).clamp(12.0, maxTop).toDouble();

        return Stack(
          children: [
            Positioned(
              left: left,
              top: top,
              width: cardW,
              height: cardH,
              child: GestureDetector(
                key: const ValueKey('in_page_mini_player'),
                onTap: () =>
                    setState(() => _controlsVisible = !_controlsVisible),
                onPanUpdate: (details) {
                  setState(() {
                    final nextLeft =
                        (baseLeft + _dragOffset.dx + details.delta.dx)
                            .clamp(12.0, maxLeft);
                    final nextTop =
                        (baseTop + _dragOffset.dy + details.delta.dy)
                            .clamp(12.0, maxTop);
                    _dragOffset = Offset(nextLeft - baseLeft, nextTop - baseTop);
                  });
                },
                child: Material(
                  color: Colors.black,
                  elevation: 12,
                  shadowColor: Colors.black87,
                  borderRadius: BorderRadius.circular(14),
                  clipBehavior: Clip.antiAlias,
                  child: Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: KineoColors.hairlineStrong,
                        width: 1.0,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        widget.videoChild,

                        // Subtle controls chrome
                        if (_controlsVisible) ...[
                          // Top gradient & title/expand/close bar
                          Positioned(
                            top: 0,
                            left: 0,
                            right: 0,
                            child: Container(
                              padding: const EdgeInsets.fromLTRB(10, 6, 6, 12),
                              decoration: const BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    Color(0xCC000000),
                                    Color(0x00000000),
                                  ],
                                ),
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      widget.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  _MiniIconButton(
                                    key: const ValueKey(
                                      'mini_player_expand_btn',
                                    ),
                                    icon: Icons.open_in_full_rounded,
                                    tooltip: '返回顶部',
                                    onTap: widget.onExpand,
                                  ),
                                  const SizedBox(width: 2),
                                  _MiniIconButton(
                                    key: const ValueKey(
                                      'mini_player_close_btn',
                                    ),
                                    icon: Icons.close_rounded,
                                    tooltip: '关闭小窗',
                                    onTap: widget.onClose,
                                  ),
                                ],
                              ),
                            ),
                          ),

                          // Center play/pause circle button
                          Center(
                            child: InkWell(
                              key: const ValueKey('mini_player_play_pause_btn'),
                              onTap: widget.onTogglePlayPause,
                              borderRadius: BorderRadius.circular(22),
                              child: Container(
                                width: 40,
                                height: 40,
                                decoration: BoxDecoration(
                                  color: const Color(0xB30A0B0E),
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.35),
                                  ),
                                ),
                                child: Icon(
                                  widget.isPlaying
                                      ? Icons.pause_rounded
                                      : Icons.play_arrow_rounded,
                                  color: Colors.white,
                                  size: 24,
                                ),
                              ),
                            ),
                          ),
                        ],

                        // Bottom crimson hairline playback progress bar
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          height: 3,
                          child: Stack(
                            children: [
                              Container(
                                color: Colors.white.withValues(alpha: 0.2),
                              ),
                              FractionallySizedBox(
                                widthFactor: widget.progress.clamp(0.0, 1.0),
                                child: Container(color: KineoColors.red),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _MiniIconButton extends StatelessWidget {
  const _MiniIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: const Color(0x73000000),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(icon, size: 15, color: Colors.white),
        ),
      ),
    );
  }
}
