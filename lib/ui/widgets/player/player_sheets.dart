import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show ValueListenable, kIsWeb;
import 'package:material_ui/material_ui.dart';

import '../../../core/models/vod_item.dart';
import '../../../core/player/cast_service.dart';
import '../../../core/player/download_manager.dart';
import '../../../core/player/player_preferences.dart';
import '../../../core/player/player_utils.dart';
import '../../../core/player/subtitle_service.dart';
import '../../theme/kineo_theme.dart';

/// Platform-agnostic selectable track descriptor for audio and subtitle tracks
/// (compatible with `libmpv`, external subtitle files, and Apple Native EDR).
class PlayerTrackOption {
  const PlayerTrackOption({
    required this.id,
    required this.label,
    this.subtitle = '',
    this.isExternal = false,
  });

  final String id;
  final String label;
  final String subtitle;
  final bool isExternal;
}

/// Sleep timer presets supported by [SleepTimerLoopSheet].
enum SleepTimerMode {
  off('关闭', null),
  endOfEpisode('播完本集', null),
  minutes15('15 分钟', Duration(minutes: 15)),
  minutes30('30 分钟', Duration(minutes: 30)),
  minutes45('45 分钟', Duration(minutes: 45)),
  minutes60('60 分钟', Duration(minutes: 60));

  const SleepTimerMode(this.label, this.duration);

  final String label;
  final Duration? duration;
}

Widget _buildSheetHeader(
  BuildContext context, {
  required String title,
  IconData? icon,
  Widget? trailing,
}) {
  final p = context.kineo;
  return Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Center(
        child: Container(
          width: 38,
          height: 4,
          margin: const EdgeInsets.only(top: 10, bottom: 12),
          decoration: BoxDecoration(
            color: p.hairlineStrong,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 16, 12),
        child: Row(
          children: [
            if (icon != null) ...[
              Icon(icon, size: 19, color: p.red),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  color: p.textPrimary,
                  fontSize: 16.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            ?trailing,
          ],
        ),
      ),
      Divider(height: 1, color: p.hairline),
    ],
  );
}

Widget _sectionLabel(BuildContext context, String text, {Widget? trailing}) {
  final p = context.kineo;
  return Row(
    children: [
      Expanded(
        child: Text(
          text,
          style: TextStyle(
            color: p.textSecondary,
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.2,
          ),
        ),
      ),
      ?trailing,
    ],
  );
}

// =============================================================================
// 1. SubtitleAudioSheet
// =============================================================================

/// Tabbed cinema settings sheet for:
/// - **Subtitles**: primary & secondary dual subtitle selection, delay
///   (`-10s..+10s`, ±0.5s), visual style customizer with live preview, local
///   file import, custom HTTP(S) URL loader, and online subtitle search.
/// - **Audio**: track selection, delay (`-5s..+5s`, ±0.1s), volume boost
///   (`0%..300%`), audio effect presets, and S/PDIF passthrough toggle.
class SubtitleAudioSheet extends StatefulWidget {
  const SubtitleAudioSheet({
    super.key,
    this.initialTab = 0,
    this.audioTracks = const [],
    this.activeAudioTrackId,
    this.primarySubtitleTracks = const [],
    this.secondarySubtitleTracks,
    this.activePrimarySubtitleId,
    this.activeSecondarySubtitleId,
    this.audioDelaySec = 0.0,
    this.subtitleDelaySec = 0.0,
    this.currentVolume = 100.0,
    this.volumeBoostMax = 200.0,
    this.audioPreset = AudioEffectPreset.standard,
    this.audioPassthrough = false,
    this.subtitleStyle = SubtitleStyleConfig.defaults,
    this.initialSearchQuery = '',
    this.onSelectAudioTrack,
    this.onAudioDelayChanged,
    this.onVolumeChanged,
    this.onVolumeBoostMaxChanged,
    this.onAudioPresetChanged,
    this.onAudioPassthroughChanged,
    this.onSelectPrimarySubtitle,
    this.onSelectSecondarySubtitle,
    this.onSubtitleDelayChanged,
    this.onSubtitleStyleChanged,
    this.onImportLocalSubtitle,
    this.onLoadSubtitleUrl,
    this.onSearchOnlineSubtitles,
    this.onDownloadOnlineSubtitle,
  });

  /// `0` = Subtitle tab, `1` = Audio tab.
  final int initialTab;
  final List<PlayerTrackOption> audioTracks;
  final String? activeAudioTrackId;
  final List<PlayerTrackOption> primarySubtitleTracks;
  final List<PlayerTrackOption>? secondarySubtitleTracks;
  final String? activePrimarySubtitleId;
  final String? activeSecondarySubtitleId;

  final double audioDelaySec;
  final double subtitleDelaySec;
  final double currentVolume;
  final double volumeBoostMax;
  final AudioEffectPreset audioPreset;
  final bool audioPassthrough;
  final SubtitleStyleConfig subtitleStyle;
  final String initialSearchQuery;

  final ValueChanged<String>? onSelectAudioTrack;
  final ValueChanged<double>? onAudioDelayChanged;
  final ValueChanged<double>? onVolumeChanged;
  final ValueChanged<double>? onVolumeBoostMaxChanged;
  final ValueChanged<AudioEffectPreset>? onAudioPresetChanged;
  final ValueChanged<bool>? onAudioPassthroughChanged;

  /// Passes track ID, or `null` when user chooses "关闭".
  final ValueChanged<String?>? onSelectPrimarySubtitle;

  /// Passes secondary track ID for dual subtitles, or `null` to disable.
  final ValueChanged<String?>? onSelectSecondarySubtitle;
  final ValueChanged<double>? onSubtitleDelayChanged;
  final ValueChanged<SubtitleStyleConfig>? onSubtitleStyleChanged;

  final Future<void> Function()? onImportLocalSubtitle;
  final Future<void> Function(String url)? onLoadSubtitleUrl;
  final Future<List<OnlineSubtitleItem>> Function(String query)?
      onSearchOnlineSubtitles;
  final Future<void> Function(OnlineSubtitleItem item)? onDownloadOnlineSubtitle;

  @override
  State<SubtitleAudioSheet> createState() => _SubtitleAudioSheetState();
}

class _SubtitleAudioSheetState extends State<SubtitleAudioSheet> {
  late int _tabIndex;
  String? _activeAudioId;
  String? _activePrimarySubId;
  String? _activeSecondarySubId;
  late double _audioDelay;
  late double _subtitleDelay;
  late double _volume;
  late double _volumeBoostMax;
  late AudioEffectPreset _audioPreset;
  late bool _audioPassthrough;
  late SubtitleStyleConfig _subStyle;

  bool _showUrlInput = false;
  bool _loadingExternal = false;
  String _externalStatus = '';
  final TextEditingController _urlCtrl = TextEditingController();

  late final TextEditingController _searchCtrl;
  bool _searchingOnline = false;
  bool _hasSearchedOnline = false;
  String _onlineError = '';
  String? _downloadingOnlineId;
  List<OnlineSubtitleItem> _onlineResults = const [];

  @override
  void initState() {
    super.initState();
    _tabIndex = widget.initialTab.clamp(0, 1);
    _activeAudioId = widget.activeAudioTrackId;
    _activePrimarySubId = widget.activePrimarySubtitleId;
    _activeSecondarySubId = widget.activeSecondarySubtitleId;
    _audioDelay = widget.audioDelaySec.clamp(-5.0, 5.0);
    _subtitleDelay = widget.subtitleDelaySec.clamp(-10.0, 10.0);
    _volumeBoostMax = widget.volumeBoostMax.clamp(100.0, 300.0);
    _volume = widget.currentVolume.clamp(0.0, 300.0);
    _audioPreset = widget.audioPreset;
    _audioPassthrough = widget.audioPassthrough;
    _subStyle = widget.subtitleStyle;
    _searchCtrl = TextEditingController(text: widget.initialSearchQuery);
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _updateSubtitleStyle(SubtitleStyleConfig next) {
    setState(() => _subStyle = next);
    widget.onSubtitleStyleChanged?.call(next);
  }

  void _updateSubtitleDelay(double next) {
    final snapped = (next.clamp(-10.0, 10.0) * 10).round() / 10.0;
    setState(() => _subtitleDelay = snapped);
    widget.onSubtitleDelayChanged?.call(snapped);
  }

  void _updateAudioDelay(double next) {
    final snapped = (next.clamp(-5.0, 5.0) * 10).round() / 10.0;
    setState(() => _audioDelay = snapped);
    widget.onAudioDelayChanged?.call(snapped);
  }

  void _updateVolume(double next) {
    final clamped = next.clamp(0.0, 300.0).toDouble();
    setState(() {
      _volume = clamped;
      if (clamped > _volumeBoostMax) {
        _volumeBoostMax = clamped.clamp(100.0, 300.0).toDouble();
      }
    });
    if (clamped > widget.volumeBoostMax) {
      widget.onVolumeBoostMaxChanged?.call(_volumeBoostMax);
    }
    widget.onVolumeChanged?.call(clamped);
  }

  Future<void> _handleImportLocal() async {
    final cb = widget.onImportLocalSubtitle;
    if (cb == null || _loadingExternal) return;
    setState(() {
      _loadingExternal = true;
      _externalStatus = '';
    });
    try {
      await cb();
      if (mounted) {
        setState(() => _externalStatus = '已导入本地字幕');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _externalStatus = '导入失败：$e');
      }
    } finally {
      if (mounted) setState(() => _loadingExternal = false);
    }
  }

  Future<void> _handleLoadUrl() async {
    final cb = widget.onLoadSubtitleUrl;
    final url = _urlCtrl.text.trim();
    if (cb == null || url.isEmpty || _loadingExternal) return;
    setState(() {
      _loadingExternal = true;
      _externalStatus = '';
    });
    try {
      await cb(url);
      if (mounted) {
        setState(() {
          _externalStatus = '已加载远程字幕';
          _showUrlInput = false;
          _urlCtrl.clear();
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _externalStatus = '加载失败：$e');
      }
    } finally {
      if (mounted) setState(() => _loadingExternal = false);
    }
  }

  Future<void> _handleOnlineSearch() async {
    final cb = widget.onSearchOnlineSubtitles;
    final query = _searchCtrl.text.trim();
    if (cb == null || query.isEmpty || _searchingOnline) return;
    setState(() {
      _searchingOnline = true;
      _hasSearchedOnline = true;
      _onlineError = '';
    });
    try {
      final results = await cb(query);
      if (!mounted) return;
      setState(() => _onlineResults = results);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _onlineResults = const [];
        _onlineError = '搜索失败：$e';
      });
    } finally {
      if (mounted) setState(() => _searchingOnline = false);
    }
  }

  Future<void> _handleDownloadOnline(OnlineSubtitleItem item) async {
    final cb = widget.onDownloadOnlineSubtitle;
    if (cb == null || _downloadingOnlineId != null) return;
    setState(() {
      _downloadingOnlineId = item.id;
      _onlineError = '';
    });
    try {
      await cb(item);
      if (mounted) {
        setState(() => _externalStatus = '已加载在线字幕：${item.title}');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _onlineError = '下载失败：$e');
      }
    } finally {
      if (mounted) setState(() => _downloadingOnlineId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final maxH = MediaQuery.sizeOf(context).height * 0.84;

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildSheetHeader(
              context,
              title: '字幕与音轨',
              icon: Icons.subtitles_outlined,
              trailing: _SegmentedTabToggle(
                tabs: const ['字幕', '音轨'],
                selectedIndex: _tabIndex,
                onChanged: (idx) => setState(() => _tabIndex = idx),
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 22),
                child: _tabIndex == 0
                    ? _buildSubtitleTab(context, p)
                    : _buildAudioTab(context, p),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSubtitleTab(BuildContext context, KineoPalette p) {
    final primaryList = widget.primarySubtitleTracks;
    final secondaryList =
        widget.secondarySubtitleTracks ?? widget.primarySubtitleTracks;
    final previewColor = Color(_subStyle.colorValue);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Primary subtitle track
        _sectionLabel(context, '主字幕轨道'),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ChoiceChip(
              key: const ValueKey('sub_primary_off'),
              label: const Text('关闭'),
              selected:
                  _activePrimarySubId == null || _activePrimarySubId == 'no',
              selectedColor: p.red,
              backgroundColor: p.surfaceElevated,
              labelStyle: TextStyle(
                color:
                    (_activePrimarySubId == null || _activePrimarySubId == 'no')
                        ? Colors.white
                        : p.textPrimary,
                fontSize: 12.5,
              ),
              onSelected: (_) {
                setState(() => _activePrimarySubId = null);
                widget.onSelectPrimarySubtitle?.call(null);
              },
            ),
            for (final t in primaryList)
              ChoiceChip(
                key: ValueKey('sub_primary_${t.id}'),
                label: Text(
                  t.isExternal ? '${t.label} (外挂)' : t.label,
                ),
                selected: _activePrimarySubId == t.id,
                selectedColor: p.red,
                backgroundColor: p.surfaceElevated,
                labelStyle: TextStyle(
                  color: _activePrimarySubId == t.id
                      ? Colors.white
                      : p.textPrimary,
                  fontSize: 12.5,
                ),
                onSelected: (_) {
                  setState(() => _activePrimarySubId = t.id);
                  widget.onSelectPrimarySubtitle?.call(t.id);
                },
              ),
          ],
        ),

        // Secondary Dual Subtitle track
        if (secondaryList.isNotEmpty) ...[
          const SizedBox(height: 16),
          _sectionLabel(context, '双语副字幕（副轨）'),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ChoiceChip(
                key: const ValueKey('sub_secondary_off'),
                label: const Text('关闭'),
                selected: _activeSecondarySubId == null ||
                    _activeSecondarySubId == 'no',
                selectedColor: p.red,
                backgroundColor: p.surfaceElevated,
                labelStyle: TextStyle(
                  color: (_activeSecondarySubId == null ||
                          _activeSecondarySubId == 'no')
                      ? Colors.white
                      : p.textPrimary,
                  fontSize: 12.5,
                ),
                onSelected: (_) {
                  setState(() => _activeSecondarySubId = null);
                  widget.onSelectSecondarySubtitle?.call(null);
                },
              ),
              for (final t in secondaryList)
                ChoiceChip(
                  key: ValueKey('sub_secondary_${t.id}'),
                  label: Text(t.label),
                  selected: _activeSecondarySubId == t.id,
                  selectedColor: p.red,
                  backgroundColor: p.surfaceElevated,
                  labelStyle: TextStyle(
                    color: _activeSecondarySubId == t.id
                        ? Colors.white
                        : p.textPrimary,
                    fontSize: 12.5,
                  ),
                  onSelected: (_) {
                    setState(() => _activeSecondarySubId = t.id);
                    widget.onSelectSecondarySubtitle?.call(t.id);
                  },
                ),
            ],
          ),
        ],

        // Subtitle Delay (-10.0s ~ +10.0s, ±0.5s steps)
        const SizedBox(height: 18),
        _sectionLabel(
          context,
          '字幕延迟微调',
          trailing: Text(
            '${_subtitleDelay >= 0 ? '+' : ''}${_subtitleDelay.toStringAsFixed(1)}s',
            key: const ValueKey('sub_delay_value'),
            style: TextStyle(
              color: _subtitleDelay.abs() > 0.05 ? p.gold : p.textSecondary,
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            _StepButton(
              key: const ValueKey('sub_delay_minus'),
              label: '-0.5s',
              onTap: () => _updateSubtitleDelay(_subtitleDelay - 0.5),
            ),
            Expanded(
              child: Slider(
                value: _subtitleDelay.clamp(-10.0, 10.0),
                min: -10.0,
                max: 10.0,
                divisions: 40,
                onChanged: _updateSubtitleDelay,
              ),
            ),
            _StepButton(
              key: const ValueKey('sub_delay_plus'),
              label: '+0.5s',
              onTap: () => _updateSubtitleDelay(_subtitleDelay + 0.5),
            ),
            const SizedBox(width: 6),
            TextButton(
              onPressed: () => _updateSubtitleDelay(0.0),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              child: const Text('重置', style: TextStyle(fontSize: 12)),
            ),
          ],
        ),

        // Subtitle Style Customizer
        const SizedBox(height: 16),
        _sectionLabel(
          context,
          '字幕样式自定义',
          trailing: TextButton(
            key: const ValueKey('sub_style_reset_btn'),
            onPressed: () => _updateSubtitleStyle(SubtitleStyleConfig.defaults),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            child: const Text('恢复默认', style: TextStyle(fontSize: 12)),
          ),
        ),
        const SizedBox(height: 8),
        // Live cinema subtitle preview box
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          decoration: BoxDecoration(
            color: const Color(0xFF0A0B0E),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: p.hairline),
          ),
          alignment: Alignment.center,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: Colors.black
                  .withValues(alpha: _subStyle.backgroundOpacity.clamp(0.0, 1.0)),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              'Kineo 影院字幕预览 · Subtitle Preview',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: previewColor,
                fontSize: (_subStyle.fontSize * 0.55).clamp(11.0, 26.0),
                fontWeight: _subStyle.bold ? FontWeight.w700 : FontWeight.w500,
                shadows: _subStyle.outlineWidth > 0.1
                    ? [
                        Shadow(
                          color: Colors.black,
                          blurRadius: _subStyle.outlineWidth * 2.2,
                        ),
                      ]
                    : const [],
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        // Color swatches + bold toggle
        Row(
          children: [
            Text(
              '颜色',
              style: TextStyle(color: p.textSecondary, fontSize: 12),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Wrap(
                spacing: 10,
                children: [
                  for (final argb in SubtitleStyleConfig.presetColors)
                    GestureDetector(
                      key: ValueKey('sub_color_$argb'),
                      onTap: () =>
                          _updateSubtitleStyle(_subStyle.copyWith(colorValue: argb)),
                      child: Container(
                        width: 24,
                        height: 24,
                        decoration: BoxDecoration(
                          color: Color(argb),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: _subStyle.colorValue == argb
                                ? p.red
                                : Colors.white38,
                            width: _subStyle.colorValue == argb ? 2.5 : 1.0,
                          ),
                        ),
                        child: _subStyle.colorValue == argb
                            ? const Icon(
                                Icons.check_rounded,
                                size: 14,
                                color: Colors.black,
                              )
                            : null,
                      ),
                    ),
                ],
              ),
            ),
            FilterChip(
              key: const ValueKey('sub_style_bold_chip'),
              label: const Text('粗体', style: TextStyle(fontSize: 12)),
              selected: _subStyle.bold,
              selectedColor: p.red,
              onSelected: (v) =>
                  _updateSubtitleStyle(_subStyle.copyWith(bold: v)),
            ),
          ],
        ),
        _LabeledSliderRow(
          label: '字号',
          valueLabel: '${_subStyle.fontSize.round()}',
          value: _subStyle.fontSize.clamp(16.0, 48.0),
          min: 16.0,
          max: 48.0,
          divisions: 32,
          onChanged: (v) =>
              _updateSubtitleStyle(_subStyle.copyWith(fontSize: v)),
        ),
        _LabeledSliderRow(
          label: '背景透明',
          valueLabel: '${(_subStyle.backgroundOpacity * 100).round()}%',
          value: _subStyle.backgroundOpacity.clamp(0.0, 1.0),
          min: 0.0,
          max: 1.0,
          divisions: 20,
          onChanged: (v) =>
              _updateSubtitleStyle(_subStyle.copyWith(backgroundOpacity: v)),
        ),
        _LabeledSliderRow(
          label: '描边宽度',
          valueLabel: _subStyle.outlineWidth.toStringAsFixed(1),
          value: _subStyle.outlineWidth.clamp(0.0, 4.0),
          min: 0.0,
          max: 4.0,
          divisions: 16,
          onChanged: (v) =>
              _updateSubtitleStyle(_subStyle.copyWith(outlineWidth: v)),
        ),
        _LabeledSliderRow(
          label: '底部偏移',
          valueLabel: '${_subStyle.bottomPadding.round()}px',
          value: _subStyle.bottomPadding.clamp(0.0, 140.0),
          min: 0.0,
          max: 140.0,
          divisions: 28,
          onChanged: (v) =>
              _updateSubtitleStyle(_subStyle.copyWith(bottomPadding: v)),
        ),

        // External Local / URL Subtitle Actions
        const SizedBox(height: 16),
        _sectionLabel(context, '外挂与在线字幕'),
        const SizedBox(height: 10),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              key: const ValueKey('sub_import_local_btn'),
              onPressed:
                  widget.onImportLocalSubtitle != null && !_loadingExternal
                      ? _handleImportLocal
                      : null,
              icon: const Icon(Icons.folder_open_rounded, size: 17),
              label: const Text('导入本地字幕', style: TextStyle(fontSize: 12.5)),
            ),
            OutlinedButton.icon(
              key: const ValueKey('sub_toggle_url_btn'),
              onPressed: widget.onLoadSubtitleUrl != null
                  ? () => setState(() => _showUrlInput = !_showUrlInput)
                  : null,
              icon: const Icon(Icons.link_rounded, size: 17),
              label: const Text('加载字幕 URL', style: TextStyle(fontSize: 12.5)),
            ),
          ],
        ),
        if (_showUrlInput) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('sub_url_input'),
                  controller: _urlCtrl,
                  style: TextStyle(color: p.textPrimary, fontSize: 13),
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: 'https://example.com/movie.srt',
                  ),
                  onSubmitted: (_) => _handleLoadUrl(),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                key: const ValueKey('sub_load_url_submit'),
                onPressed: _loadingExternal ? null : _handleLoadUrl,
                child: const Text('加载', style: TextStyle(fontSize: 12.5)),
              ),
            ],
          ),
        ],
        if (_externalStatus.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            _externalStatus,
            style: TextStyle(
              color: _externalStatus.contains('失败') ? p.redHover : p.success,
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],

        // Online Subtitle Search UI
        if (widget.onSearchOnlineSubtitles != null) ...[
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('sub_online_search_input'),
                  controller: _searchCtrl,
                  style: TextStyle(color: p.textPrimary, fontSize: 13),
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: '搜索在线字幕（片名 / 英文名）',
                    prefixIcon: Icon(Icons.search_rounded, size: 18),
                  ),
                  onSubmitted: (_) => _handleOnlineSearch(),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                key: const ValueKey('sub_online_search_btn'),
                onPressed: _searchingOnline ? null : _handleOnlineSearch,
                child: _searchingOnline
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Text('搜索', style: TextStyle(fontSize: 12.5)),
              ),
            ],
          ),
          if (_onlineError.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              _onlineError,
              style: TextStyle(color: p.redHover, fontSize: 12),
            ),
          ],
          if (_hasSearchedOnline &&
              !_searchingOnline &&
              _onlineResults.isEmpty &&
              _onlineError.isEmpty) ...[
            const SizedBox(height: 10),
            Text(
              '未找到匹配的在线字幕，可尝试更换英文片名或关键词',
              style: TextStyle(color: p.textMuted, fontSize: 12),
            ),
          ],
          if (_onlineResults.isNotEmpty) ...[
            const SizedBox(height: 10),
            Material(
              color: p.surfaceElevated,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: p.hairline),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  for (var i = 0; i < _onlineResults.length; i++) ...[
                    if (i > 0) Divider(height: 1, color: p.hairline),
                    _buildOnlineSubtitleTile(p, _onlineResults[i]),
                  ],
                ],
              ),
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildOnlineSubtitleTile(KineoPalette p, OnlineSubtitleItem item) {
    final busy = _downloadingOnlineId == item.id;
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      title: Text(
        item.title.isNotEmpty ? item.title : item.fileName,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: p.textPrimary,
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
        ),
      ),
      subtitle: Text(
        item.displayLabel,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: p.textMuted, fontSize: 11),
      ),
      trailing: FilledButton(
        key: ValueKey('sub_online_download_${item.id}'),
        onPressed: widget.onDownloadOnlineSubtitle != null && !busy
            ? () => _handleDownloadOnline(item)
            : null,
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          minimumSize: Size.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        child: busy
            ? const SizedBox(
                width: 13,
                height: 13,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.white,
                ),
              )
            : const Text('载入', style: TextStyle(fontSize: 11.5)),
      ),
    );
  }

  Widget _buildAudioTab(BuildContext context, KineoPalette p) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionLabel(context, '音轨选择'),
        const SizedBox(height: 8),
        if (widget.audioTracks.isEmpty)
          Text(
            '当前片源仅包含默认音轨',
            style: TextStyle(color: p.textMuted, fontSize: 12.5),
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final track in widget.audioTracks)
                ChoiceChip(
                  key: ValueKey('audio_track_${track.id}'),
                  label: Text(track.label),
                  selected: _activeAudioId == track.id,
                  selectedColor: p.red,
                  backgroundColor: p.surfaceElevated,
                  labelStyle: TextStyle(
                    color: _activeAudioId == track.id
                        ? Colors.white
                        : p.textPrimary,
                    fontSize: 12.5,
                  ),
                  onSelected: (_) {
                    setState(() => _activeAudioId = track.id);
                    widget.onSelectAudioTrack?.call(track.id);
                  },
                ),
            ],
          ),

        // Audio Delay (-5.0s ~ +5.0s, ±0.1s steps)
        const SizedBox(height: 18),
        _sectionLabel(
          context,
          '音频延迟同步',
          trailing: Text(
            '${_audioDelay >= 0 ? '+' : ''}${_audioDelay.toStringAsFixed(1)}s',
            key: const ValueKey('audio_delay_value'),
            style: TextStyle(
              color: _audioDelay.abs() > 0.05 ? p.gold : p.textSecondary,
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            _StepButton(
              key: const ValueKey('audio_delay_minus'),
              label: '-0.1s',
              onTap: () => _updateAudioDelay(_audioDelay - 0.1),
            ),
            Expanded(
              child: Slider(
                value: _audioDelay.clamp(-5.0, 5.0),
                min: -5.0,
                max: 5.0,
                divisions: 100,
                onChanged: _updateAudioDelay,
              ),
            ),
            _StepButton(
              key: const ValueKey('audio_delay_plus'),
              label: '+0.1s',
              onTap: () => _updateAudioDelay(_audioDelay + 0.1),
            ),
            const SizedBox(width: 6),
            TextButton(
              onPressed: () => _updateAudioDelay(0.0),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              child: const Text('重置', style: TextStyle(fontSize: 12)),
            ),
          ],
        ),

        // Volume Boost (0% ~ 300%)
        const SizedBox(height: 16),
        _sectionLabel(
          context,
          '音量增益（最高 300%）',
          trailing: Text(
            '${_volume.round()}%',
            key: const ValueKey('audio_volume_boost_value'),
            style: TextStyle(
              color: _volume > 100.0 ? p.redHover : p.textPrimary,
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        Slider(
          key: const ValueKey('audio_volume_boost_slider'),
          value: _volume.clamp(0.0, 300.0),
          min: 0.0,
          max: 300.0,
          divisions: 60,
          onChanged: _updateVolume,
        ),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final presetVol in const [100.0, 150.0, 200.0, 300.0])
              ChoiceChip(
                label: Text('${presetVol.round()}%'),
                selected: (_volume - presetVol).abs() < 2.0,
                selectedColor: p.red,
                backgroundColor: p.surfaceElevated,
                labelStyle: TextStyle(
                  color: (_volume - presetVol).abs() < 2.0
                      ? Colors.white
                      : p.textPrimary,
                  fontSize: 11.5,
                ),
                onSelected: (_) => _updateVolume(presetVol),
              ),
          ],
        ),

        // Audio Presets
        const SizedBox(height: 18),
        _sectionLabel(context, '音效预设'),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final preset in AudioEffectPreset.values)
              ChoiceChip(
                key: ValueKey('audio_preset_${preset.storageKey}'),
                label: Text(preset.label),
                selected: _audioPreset == preset,
                selectedColor: p.red,
                backgroundColor: p.surfaceElevated,
                labelStyle: TextStyle(
                  color:
                      _audioPreset == preset ? Colors.white : p.textPrimary,
                  fontSize: 12.5,
                ),
                onSelected: (_) {
                  setState(() => _audioPreset = preset);
                  widget.onAudioPresetChanged?.call(preset);
                },
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          _audioPreset.description,
          style: TextStyle(color: p.textMuted, fontSize: 11.5),
        ),

        // Audio Passthrough Toggle
        const SizedBox(height: 14),
        Material(
          color: p.surfaceElevated,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: p.hairline),
          ),
          clipBehavior: Clip.antiAlias,
          child: SwitchListTile(
            key: const ValueKey('audio_passthrough_switch'),
            dense: true,
            title: Text(
              '音频源码透传 (S/PDIF / HDMI)',
              style: TextStyle(
                color: p.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            subtitle: Text(
              '直通 AC3 / EAC3 / DTS / TrueHD 给外接功放（启用后将绕过软件音效）',
              style: TextStyle(color: p.textMuted, fontSize: 11.5),
            ),
            value: _audioPassthrough,
            onChanged: (v) {
              setState(() => _audioPassthrough = v);
              widget.onAudioPassthroughChanged?.call(v);
            },
          ),
        ),
      ],
    );
  }
}

// =============================================================================
// 2. VideoAdjustSheet
// =============================================================================

/// Video geometry & picture tuning sheet: extended aspect ratios, 90° rotation,
/// horizontal mirror, brightness/contrast/saturation/gamma sliders, eye-care
/// warm tint, CAS sharpen filter, and one-tap reset.
class VideoAdjustSheet extends StatefulWidget {
  const VideoAdjustSheet({
    super.key,
    required this.aspectRatioMode,
    required this.rotationDegrees,
    required this.mirrorHorizontal,
    required this.videoColor,
    required this.onAspectRatioChanged,
    required this.onRotationChanged,
    required this.onMirrorHorizontalChanged,
    required this.onVideoColorChanged,
    this.onReset,
  });

  final String aspectRatioMode;
  final int rotationDegrees;
  final bool mirrorHorizontal;
  final VideoColorConfig videoColor;

  final ValueChanged<String> onAspectRatioChanged;
  final ValueChanged<int> onRotationChanged;
  final ValueChanged<bool> onMirrorHorizontalChanged;
  final ValueChanged<VideoColorConfig> onVideoColorChanged;
  final VoidCallback? onReset;

  @override
  State<VideoAdjustSheet> createState() => _VideoAdjustSheetState();
}

class _VideoAdjustSheetState extends State<VideoAdjustSheet> {
  late String _aspectMode;
  late int _rotation;
  late bool _mirror;
  late VideoColorConfig _color;

  @override
  void initState() {
    super.initState();
    _aspectMode = widget.aspectRatioMode;
    _rotation = PlayerPreferences.normalizeRotation(widget.rotationDegrees);
    _mirror = widget.mirrorHorizontal;
    _color = widget.videoColor;
  }

  void _updateColor(VideoColorConfig next) {
    setState(() => _color = next);
    widget.onVideoColorChanged(next);
  }

  void _handleReset() {
    setState(() {
      _aspectMode = 'fit';
      _rotation = 0;
      _mirror = false;
      _color = VideoColorConfig.defaults;
    });
    widget.onAspectRatioChanged('fit');
    widget.onRotationChanged(0);
    widget.onMirrorHorizontalChanged(false);
    widget.onVideoColorChanged(VideoColorConfig.defaults);
    widget.onReset?.call();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final maxH = MediaQuery.sizeOf(context).height * 0.84;

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildSheetHeader(
              context,
              title: '画面与色彩调节',
              icon: Icons.tune_rounded,
              trailing: TextButton.icon(
                key: const ValueKey('video_adjust_reset_btn'),
                onPressed: _handleReset,
                icon: const Icon(Icons.restart_alt_rounded, size: 17),
                label: const Text('重置', style: TextStyle(fontSize: 12.5)),
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 22),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Extended aspect ratios
                    _sectionLabel(context, '画面比例'),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final opt in PlayerPreferences.aspectRatioOptions)
                          ChoiceChip(
                            key: ValueKey('aspect_mode_${opt.id}'),
                            label: Text(opt.label),
                            selected: _aspectMode == opt.id,
                            selectedColor: p.red,
                            backgroundColor: p.surfaceElevated,
                            labelStyle: TextStyle(
                              color: _aspectMode == opt.id
                                  ? Colors.white
                                  : p.textPrimary,
                              fontSize: 12.5,
                            ),
                            onSelected: (_) {
                              setState(() => _aspectMode = opt.id);
                              widget.onAspectRatioChanged(opt.id);
                            },
                          ),
                      ],
                    ),

                    // Rotation + Mirror
                    const SizedBox(height: 18),
                    _sectionLabel(context, '画面变换'),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            key: const ValueKey('video_rotate_90_btn'),
                            onPressed: () {
                              final next = (_rotation + 90) % 360;
                              setState(() => _rotation = next);
                              widget.onRotationChanged(next);
                            },
                            icon: const Icon(
                              Icons.rotate_90_degrees_cw_rounded,
                              size: 18,
                            ),
                            label: Text('旋转 90° ($_rotation°)'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: FilterChip(
                            key: const ValueKey('video_mirror_toggle'),
                            selected: _mirror,
                            selectedColor: p.red,
                            backgroundColor: p.surfaceElevated,
                            showCheckmark: false,
                            avatar: Icon(
                              Icons.flip_rounded,
                              size: 17,
                              color: _mirror ? Colors.white : p.textPrimary,
                            ),
                            label: Text(
                              _mirror ? '水平镜像：开' : '水平镜像：关',
                              style: TextStyle(
                                color: _mirror ? Colors.white : p.textPrimary,
                                fontSize: 12.5,
                              ),
                            ),
                            onSelected: (v) {
                              setState(() => _mirror = v);
                              widget.onMirrorHorizontalChanged(v);
                            },
                          ),
                        ),
                      ],
                    ),

                    // Color equalizer sliders
                    const SizedBox(height: 18),
                    _sectionLabel(context, '色彩均衡 (-100 ~ +100)'),
                    const SizedBox(height: 6),
                    _LabeledSliderRow(
                      sliderKey: const ValueKey('video_color_brightness'),
                      label: '亮度',
                      valueLabel: '${_color.brightness}',
                      value: _color.brightness.toDouble(),
                      min: -100,
                      max: 100,
                      divisions: 200,
                      onChanged: (v) =>
                          _updateColor(_color.copyWith(brightness: v.round())),
                    ),
                    _LabeledSliderRow(
                      sliderKey: const ValueKey('video_color_contrast'),
                      label: '对比度',
                      valueLabel: '${_color.contrast}',
                      value: _color.contrast.toDouble(),
                      min: -100,
                      max: 100,
                      divisions: 200,
                      onChanged: (v) =>
                          _updateColor(_color.copyWith(contrast: v.round())),
                    ),
                    _LabeledSliderRow(
                      sliderKey: const ValueKey('video_color_saturation'),
                      label: '饱和度',
                      valueLabel: '${_color.saturation}',
                      value: _color.saturation.toDouble(),
                      min: -100,
                      max: 100,
                      divisions: 200,
                      onChanged: (v) =>
                          _updateColor(_color.copyWith(saturation: v.round())),
                    ),
                    _LabeledSliderRow(
                      sliderKey: const ValueKey('video_color_gamma'),
                      label: '伽马',
                      valueLabel: '${_color.gamma}',
                      value: _color.gamma.toDouble(),
                      min: -100,
                      max: 100,
                      divisions: 200,
                      onChanged: (v) =>
                          _updateColor(_color.copyWith(gamma: v.round())),
                    ),

                    // Eye-care & Sharpen filter toggles
                    const SizedBox(height: 12),
                    Material(
                      color: p.surfaceElevated,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: BorderSide(color: p.hairline),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        children: [
                          SwitchListTile(
                            key: const ValueKey('video_eyecare_switch'),
                            dense: true,
                            title: Text(
                              '护眼暖色模式',
                              style: TextStyle(
                                color: p.textPrimary,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Text(
                              '降低蓝光峰值，适合夜间长时间观影',
                              style: TextStyle(color: p.textMuted, fontSize: 11.5),
                            ),
                            value: _color.eyeCare,
                            onChanged: (v) =>
                                _updateColor(_color.copyWith(eyeCare: v)),
                          ),
                          Divider(height: 1, color: p.hairline),
                          SwitchListTile(
                            key: const ValueKey('video_sharpen_switch'),
                            dense: true,
                            title: Text(
                              '画面锐化增强 (CAS)',
                              style: TextStyle(
                                color: p.textPrimary,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Text(
                              '轻度提升细节边缘清晰度，改善低码率片源观感',
                              style: TextStyle(color: p.textMuted, fontSize: 11.5),
                            ),
                            value: _color.sharpen,
                            onChanged: (v) =>
                                _updateColor(_color.copyWith(sharpen: v)),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// =============================================================================
// 3. SleepTimerLoopSheet
// =============================================================================

/// Playback speed, long-press boost speed, sleep timer, loop policy, and
/// AB-Loop control sheet.
class SleepTimerLoopSheet extends StatefulWidget {
  const SleepTimerLoopSheet({
    super.key,
    required this.currentSpeed,
    required this.longPressSpeed,
    required this.sleepTimerMode,
    required this.loopMode,
    required this.onSpeedChanged,
    required this.onLongPressSpeedChanged,
    required this.onSleepTimerChanged,
    required this.onLoopModeChanged,
    this.sleepTimerRemaining,
    this.abLoopStart,
    this.abLoopEnd,
    this.onSetAbLoopA,
    this.onSetAbLoopB,
    this.onClearAbLoop,
  });

  final double currentSpeed;
  final double longPressSpeed;
  final SleepTimerMode sleepTimerMode;
  final Duration? sleepTimerRemaining;
  final PlayerLoopMode loopMode;
  final Duration? abLoopStart;
  final Duration? abLoopEnd;

  final ValueChanged<double> onSpeedChanged;
  final ValueChanged<double> onLongPressSpeedChanged;
  final ValueChanged<SleepTimerMode> onSleepTimerChanged;
  final ValueChanged<PlayerLoopMode> onLoopModeChanged;
  final VoidCallback? onSetAbLoopA;
  final VoidCallback? onSetAbLoopB;
  final VoidCallback? onClearAbLoop;

  @override
  State<SleepTimerLoopSheet> createState() => _SleepTimerLoopSheetState();
}

class _SleepTimerLoopSheetState extends State<SleepTimerLoopSheet> {
  late double _speed;
  late double _longPressSpeed;
  late SleepTimerMode _sleepMode;
  late PlayerLoopMode _loopMode;

  @override
  void initState() {
    super.initState();
    _speed = widget.currentSpeed;
    _longPressSpeed = widget.longPressSpeed;
    _sleepMode = widget.sleepTimerMode;
    _loopMode = widget.loopMode;
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final maxH = MediaQuery.sizeOf(context).height * 0.84;
    final rem = widget.sleepTimerRemaining;
    final sleepBadge = _sleepMode == SleepTimerMode.endOfEpisode
        ? '播完本集自动暂停'
        : (rem != null && rem.inSeconds > 0
            ? '剩余 ${formatPlaybackTime(rem.inMilliseconds)}'
            : null);

    final hasAb = widget.abLoopStart != null || widget.abLoopEnd != null;

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildSheetHeader(
              context,
              title: '倍速 · 定时 · 循环',
              icon: Icons.timer_outlined,
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 22),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Extended speed grid (0.5x ~ 3.0x)
                    _sectionLabel(
                      context,
                      '播放倍速',
                      trailing: Text(
                        '${_speed}x',
                        style: TextStyle(
                          color: p.redHover,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final rate in PlayerPreferences.speedOptions)
                          ChoiceChip(
                            key: ValueKey('speed_option_$rate'),
                            label: Text('${rate}x'),
                            selected: (_speed - rate).abs() < 0.01,
                            selectedColor: p.red,
                            backgroundColor: p.surfaceElevated,
                            labelStyle: TextStyle(
                              color: (_speed - rate).abs() < 0.01
                                  ? Colors.white
                                  : p.textPrimary,
                              fontSize: 12.5,
                              fontWeight: (_speed - rate).abs() < 0.01
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                            onSelected: (_) {
                              setState(() => _speed = rate);
                              widget.onSpeedChanged(rate);
                            },
                          ),
                      ],
                    ),

                    // Long-press speed picker
                    const SizedBox(height: 16),
                    _sectionLabel(context, '长按屏幕快进倍速'),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final rate
                            in PlayerPreferences.longPressSpeedOptions)
                          ChoiceChip(
                            key: ValueKey('long_press_speed_$rate'),
                            label: Text('${rate.toStringAsFixed(0)}x 倍速'),
                            selected: (_longPressSpeed - rate).abs() < 0.05,
                            selectedColor: p.red,
                            backgroundColor: p.surfaceElevated,
                            labelStyle: TextStyle(
                              color: (_longPressSpeed - rate).abs() < 0.05
                                  ? Colors.white
                                  : p.textPrimary,
                              fontSize: 12.5,
                            ),
                            onSelected: (_) {
                              setState(() => _longPressSpeed = rate);
                              widget.onLongPressSpeedChanged(rate);
                            },
                          ),
                      ],
                    ),

                    // Sleep timer
                    const SizedBox(height: 18),
                    _sectionLabel(
                      context,
                      '定时关闭',
                      trailing: sleepBadge != null
                          ? Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: p.gold.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                sleepBadge,
                                style: TextStyle(
                                  color: p.gold,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            )
                          : null,
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final mode in SleepTimerMode.values)
                          ChoiceChip(
                            key: ValueKey('sleep_timer_${mode.name}'),
                            label: Text(mode.label),
                            selected: _sleepMode == mode,
                            selectedColor: p.red,
                            backgroundColor: p.surfaceElevated,
                            labelStyle: TextStyle(
                              color: _sleepMode == mode
                                  ? Colors.white
                                  : p.textPrimary,
                              fontSize: 12.5,
                            ),
                            onSelected: (_) {
                              setState(() => _sleepMode = mode);
                              widget.onSleepTimerChanged(mode);
                            },
                          ),
                      ],
                    ),

                    // Loop Mode
                    const SizedBox(height: 18),
                    _sectionLabel(context, '播完模式'),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final mode in PlayerLoopMode.values)
                          ChoiceChip(
                            key: ValueKey('loop_mode_${mode.storageKey}'),
                            label: Text(mode.label),
                            selected: _loopMode == mode,
                            selectedColor: p.red,
                            backgroundColor: p.surfaceElevated,
                            labelStyle: TextStyle(
                              color: _loopMode == mode
                                  ? Colors.white
                                  : p.textPrimary,
                              fontSize: 12.5,
                            ),
                            onSelected: (_) {
                              setState(() => _loopMode = mode);
                              widget.onLoopModeChanged(mode);
                            },
                          ),
                      ],
                    ),

                    // AB-Loop controls
                    const SizedBox(height: 18),
                    _sectionLabel(
                      context,
                      'AB 片段循环',
                      trailing: Text(
                        'A: ${widget.abLoopStart != null ? formatPlaybackTime(widget.abLoopStart!.inMilliseconds) : '未设'}'
                        '  ·  '
                        'B: ${widget.abLoopEnd != null ? formatPlaybackTime(widget.abLoopEnd!.inMilliseconds) : '未设'}',
                        style: TextStyle(
                          color: hasAb ? p.gold : p.textMuted,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            key: const ValueKey('ab_loop_set_a'),
                            onPressed: widget.onSetAbLoopA,
                            child: const Text('设 A 点', style: TextStyle(fontSize: 12.5)),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton(
                            key: const ValueKey('ab_loop_set_b'),
                            onPressed: widget.onSetAbLoopB,
                            child: const Text('设 B 点', style: TextStyle(fontSize: 12.5)),
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton(
                          key: const ValueKey('ab_loop_clear'),
                          onPressed: hasAb ? widget.onClearAbLoop : null,
                          child: const Text('清除', style: TextStyle(fontSize: 12.5)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// =============================================================================
// 4. CastDeviceSheet
// =============================================================================

/// LAN DLNA device discovery sheet with active casting remote control bar
/// (play/pause, seek, volume, stop) and Apple AirPlay trigger button.
class CastDeviceSheet extends StatefulWidget {
  const CastDeviceSheet({
    super.key,
    this.castService,
    this.initialDevices = const [],
    this.activeDevice,
    this.isCastingPlaying = false,
    this.castPosition = Duration.zero,
    this.castDuration = Duration.zero,
    this.autoDiscover = true,
    this.showAirPlayButton,
    this.onDiscoverDevices,
    this.onSelectDevice,
    this.onRemotePlay,
    this.onRemotePause,
    this.onRemoteSeek,
    this.onRemoteStop,
    this.onRemoteVolumeDelta,
    this.onOpenAirPlay,
  });

  final CastService? castService;
  final List<DlnaDevice> initialDevices;
  final DlnaDevice? activeDevice;
  final bool isCastingPlaying;
  final Duration castPosition;
  final Duration castDuration;
  final bool autoDiscover;

  /// Defaults to `true` on iOS/macOS, `false` elsewhere; overridable in tests.
  final bool? showAirPlayButton;

  final Future<List<DlnaDevice>> Function()? onDiscoverDevices;
  final Future<void> Function(DlnaDevice device)? onSelectDevice;
  final Future<void> Function()? onRemotePlay;
  final Future<void> Function()? onRemotePause;
  final Future<void> Function(Duration position)? onRemoteSeek;
  final Future<void> Function()? onRemoteStop;
  final Future<void> Function(int delta)? onRemoteVolumeDelta;
  final VoidCallback? onOpenAirPlay;

  @override
  State<CastDeviceSheet> createState() => _CastDeviceSheetState();
}

class _CastDeviceSheetState extends State<CastDeviceSheet> {
  late List<DlnaDevice> _devices;
  DlnaDevice? _activeDevice;
  late bool _isPlaying;
  late Duration _position;
  bool _scanning = false;
  bool _connecting = false;
  String _statusMessage = '';

  bool get _shouldShowAirPlay {
    if (widget.showAirPlayButton != null) return widget.showAirPlayButton!;
    if (kIsWeb) return false;
    return Platform.isIOS || Platform.isMacOS;
  }

  @override
  void initState() {
    super.initState();
    _devices = List<DlnaDevice>.of(widget.initialDevices);
    _activeDevice = widget.activeDevice;
    _isPlaying = widget.isCastingPlaying;
    _position = widget.castPosition;
    if (widget.autoDiscover && _devices.isEmpty) {
      unawaited(_scan());
    }
  }

  Future<void> _scan() async {
    if (_scanning) return;
    setState(() {
      _scanning = true;
      _statusMessage = '';
    });
    try {
      final List<DlnaDevice> found;
      if (widget.onDiscoverDevices != null) {
        found = await widget.onDiscoverDevices!();
      } else if (widget.castService != null) {
        found = await widget.castService!.discoverDevices();
      } else {
        found = const [];
      }
      if (!mounted) return;
      setState(() => _devices = found);
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusMessage = '扫描设备失败：$e');
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _connect(DlnaDevice device) async {
    if (_connecting) return;
    setState(() {
      _connecting = true;
      _statusMessage = '正在连接 ${device.friendlyName}...';
    });
    try {
      await widget.onSelectDevice?.call(device);
      if (!mounted) return;
      setState(() {
        _activeDevice = device;
        _isPlaying = true;
        _statusMessage = '';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusMessage = '投屏失败：$e');
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  Future<void> _togglePlayPause() async {
    try {
      if (_isPlaying) {
        await widget.onRemotePause?.call();
        if (mounted) setState(() => _isPlaying = false);
      } else {
        await widget.onRemotePlay?.call();
        if (mounted) setState(() => _isPlaying = true);
      }
    } catch (e) {
      if (mounted) setState(() => _statusMessage = '控制失败：$e');
    }
  }

  Future<void> _seekBy(int deltaSec) async {
    final totalMs = widget.castDuration.inMilliseconds;
    final nextMs = (_position.inMilliseconds + deltaSec * 1000)
        .clamp(0, totalMs > 0 ? totalMs : 1 << 30);
    final target = Duration(milliseconds: nextMs);
    setState(() => _position = target);
    try {
      await widget.onRemoteSeek?.call(target);
    } catch (e) {
      if (mounted) setState(() => _statusMessage = '跳转失败：$e');
    }
  }

  Future<void> _stopCast() async {
    try {
      await widget.onRemoteStop?.call();
      if (mounted) {
        setState(() {
          _activeDevice = null;
          _isPlaying = false;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _statusMessage = '停止失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final maxH = MediaQuery.sizeOf(context).height * 0.82;

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildSheetHeader(
              context,
              title: '投屏播放 (DLNA / AirPlay)',
              icon: Icons.cast_rounded,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_shouldShowAirPlay && widget.onOpenAirPlay != null)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: OutlinedButton.icon(
                        key: const ValueKey('cast_airplay_btn'),
                        onPressed: widget.onOpenAirPlay,
                        icon: const Icon(Icons.airplay_rounded, size: 15),
                        label: const Text(
                          'AirPlay',
                          style: TextStyle(fontSize: 12),
                        ),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                      ),
                    ),
                  IconButton(
                    key: const ValueKey('cast_rescan_btn'),
                    onPressed: _scanning ? null : _scan,
                    tooltip: '重新扫描局域网设备',
                    icon: _scanning
                        ? SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: p.red,
                            ),
                          )
                        : const Icon(Icons.refresh_rounded, size: 20),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 22),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Active casting remote control card
                    if (_activeDevice != null) ...[
                      _buildActiveRemoteCard(context, p, _activeDevice!),
                      const SizedBox(height: 16),
                    ],
                    if (_statusMessage.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Text(
                          _statusMessage,
                          style: TextStyle(
                            color: _statusMessage.contains('失败')
                                ? p.redHover
                                : p.textSecondary,
                            fontSize: 12.5,
                          ),
                        ),
                      ),
                    ],
                    _sectionLabel(
                      context,
                      _scanning
                          ? '正在搜索同一 Wi-Fi 下的电视 / 盒子...'
                          : '可用 DLNA 设备 (${_devices.length})',
                    ),
                    const SizedBox(height: 10),
                    if (_devices.isEmpty && !_scanning)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          color: p.surfaceElevated,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: p.hairline),
                        ),
                        child: Column(
                          children: [
                            Icon(
                              Icons.tv_off_rounded,
                              size: 32,
                              color: p.textMuted,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              '暂未发现局域网投屏设备',
                              style: TextStyle(
                                color: p.textPrimary,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '请确认电视或投屏软件与本机连接至同一局域网并开启 DLNA',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: p.textMuted,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      )
                    else
                      Column(
                        children: [
                          for (final device in _devices)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: _buildDeviceCard(p, device),
                            ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDeviceCard(KineoPalette p, DlnaDevice device) {
    final isSelected = _activeDevice == device;
    return Material(
      color: isSelected
          ? p.red.withValues(alpha: 0.14)
          : p.surfaceElevated,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        key: ValueKey('cast_device_${device.udn}'),
        onTap: _connecting ? null : () => _connect(device),
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isSelected ? p.red : p.hairline,
            ),
          ),
          child: Row(
            children: [
              Icon(
                Icons.tv_rounded,
                size: 22,
                color: isSelected ? p.redHover : p.textSecondary,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      device.friendlyName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: p.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (device.subtitle.isNotEmpty)
                      Text(
                        device.subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: p.textMuted,
                          fontSize: 11.5,
                        ),
                      ),
                  ],
                ),
              ),
              if (isSelected)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: p.red,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Text(
                    '投屏中',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                )
              else
                Icon(
                  Icons.chevron_right_rounded,
                  color: p.textMuted,
                  size: 20,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildActiveRemoteCard(
    BuildContext context,
    KineoPalette p,
    DlnaDevice device,
  ) {
    final totalMs = widget.castDuration.inMilliseconds;
    final posMs = _position.inMilliseconds.clamp(0, totalMs > 0 ? totalMs : 1);
    return Container(
      key: const ValueKey('cast_remote_control_bar'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: p.surfaceElevated,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: p.red.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.cast_connected_rounded, size: 18, color: p.redHover),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '正在投屏：${device.friendlyName}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              TextButton.icon(
                key: const ValueKey('cast_remote_stop_btn'),
                onPressed: _stopCast,
                icon: Icon(Icons.stop_circle_outlined, size: 16, color: p.red),
                label: Text(
                  '退出投屏',
                  style: TextStyle(color: p.redHover, fontSize: 12),
                ),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
              ),
            ],
          ),
          if (totalMs > 0) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                Text(
                  formatPlaybackTime(posMs),
                  style: TextStyle(
                    color: p.textSecondary,
                    fontSize: 11,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                Expanded(
                  child: Slider(
                    value: posMs.toDouble(),
                    max: totalMs.toDouble(),
                    onChanged: (v) =>
                        setState(() => _position = Duration(milliseconds: v.round())),
                    onChangeEnd: (v) => widget.onRemoteSeek
                        ?.call(Duration(milliseconds: v.round())),
                  ),
                ),
                Text(
                  formatPlaybackTime(totalMs),
                  style: TextStyle(
                    color: p.textMuted,
                    fontSize: 11,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (widget.onRemoteVolumeDelta != null &&
                  device.renderingControlUrl.isNotEmpty)
                IconButton(
                  onPressed: () => widget.onRemoteVolumeDelta?.call(-10),
                  tooltip: '音量 -',
                  icon: const Icon(Icons.volume_down_rounded),
                ),
              IconButton(
                key: const ValueKey('cast_remote_rewind_btn'),
                onPressed: () => _seekBy(-15),
                tooltip: '快退 15 秒',
                icon: const Icon(Icons.replay_10_rounded),
              ),
              const SizedBox(width: 8),
              FilledButton(
                key: const ValueKey('cast_remote_play_pause_btn'),
                onPressed: _togglePlayPause,
                style: FilledButton.styleFrom(
                  shape: const CircleBorder(),
                  padding: const EdgeInsets.all(12),
                ),
                child: Icon(
                  _isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  size: 24,
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                key: const ValueKey('cast_remote_forward_btn'),
                onPressed: () => _seekBy(15),
                tooltip: '快进 15 秒',
                icon: const Icon(Icons.forward_10_rounded),
              ),
              if (widget.onRemoteVolumeDelta != null &&
                  device.renderingControlUrl.isNotEmpty)
                IconButton(
                  onPressed: () => widget.onRemoteVolumeDelta?.call(10),
                  tooltip: '音量 +',
                  icon: const Icon(Icons.volume_up_rounded),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

// =============================================================================
// 5. ChaptersSheet
// =============================================================================

/// MKV / MP4 chapter list modal with timestamps and instant jump callback.
class ChaptersSheet extends StatelessWidget {
  const ChaptersSheet({
    super.key,
    required this.chapters,
    required this.currentPosition,
    required this.onSelectChapter,
    this.closeOnSelect = true,
  });

  final List<PlayerChapter> chapters;
  final Duration currentPosition;
  final ValueChanged<PlayerChapter> onSelectChapter;
  final bool closeOnSelect;

  int _activeChapterIndex() {
    var active = -1;
    for (var i = 0; i < chapters.length; i++) {
      if (chapters[i].start <= currentPosition) {
        active = i;
      }
    }
    return active;
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final maxH = MediaQuery.sizeOf(context).height * 0.72;
    final activeIdx = _activeChapterIndex();

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildSheetHeader(
              context,
              title: '章节列表 (${chapters.length})',
              icon: Icons.bookmarks_outlined,
            ),
            if (chapters.isEmpty)
              Padding(
                padding: const EdgeInsets.all(28),
                child: Text(
                  '当前视频未包含章节信息',
                  style: TextStyle(color: p.textMuted, fontSize: 13.5),
                ),
              )
            else
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
                  itemCount: chapters.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (ctx, i) {
                    final ch = chapters[i];
                    final isActive = i == activeIdx;
                    return Material(
                      color: isActive
                          ? p.red.withValues(alpha: 0.16)
                          : p.surfaceElevated,
                      borderRadius: BorderRadius.circular(11),
                      child: InkWell(
                        key: ValueKey('chapter_item_${ch.index}'),
                        borderRadius: BorderRadius.circular(11),
                        onTap: () {
                          onSelectChapter(ch);
                          if (closeOnSelect && Navigator.of(ctx).canPop()) {
                            Navigator.of(ctx).pop();
                          }
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 11,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(11),
                            border: Border.all(
                              color: isActive ? p.red : p.hairline,
                            ),
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 28,
                                height: 28,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: isActive
                                      ? p.red
                                      : p.surface.withValues(alpha: 0.7),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  '${i + 1}',
                                  style: TextStyle(
                                    color: isActive
                                        ? Colors.white
                                        : p.textSecondary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  ch.title.isNotEmpty
                                      ? ch.title
                                      : '第 ${i + 1} 章',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color:
                                        isActive ? Colors.white : p.textPrimary,
                                    fontSize: 13.5,
                                    fontWeight: isActive
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                ch.formattedStart,
                                style: TextStyle(
                                  color:
                                      isActive ? p.gold : p.textSecondary,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// =============================================================================
// 6. OfflineDownloadSheet
// =============================================================================

/// Offline episode download / batch-cache sheet + reactive active download
/// queue viewer integrated with [DownloadManager].
class OfflineDownloadSheet extends StatefulWidget {
  const OfflineDownloadSheet({
    super.key,
    required this.vodKey,
    required this.title,
    required this.episodes,
    required this.currentEpisodeIndex,
    this.downloadManager,
    this.tasksListenable,
    this.onDownloadEpisodeIndices,
    this.onPauseTask,
    this.onResumeTask,
    this.onDeleteTask,
    this.onPlayOfflineTask,
  });

  final String vodKey;
  final String title;
  final List<PlayEpisode> episodes;
  final int currentEpisodeIndex;
  final DownloadManager? downloadManager;
  final ValueListenable<List<DownloadTask>>? tasksListenable;

  /// Invoked with selected episode indices when user starts downloading the
  /// current episode or a batch selection.
  final Future<void> Function(List<int> episodeIndices)?
      onDownloadEpisodeIndices;
  final Future<void> Function(String taskId)? onPauseTask;
  final Future<void> Function(String taskId)? onResumeTask;
  final Future<void> Function(String taskId)? onDeleteTask;
  final ValueChanged<DownloadTask>? onPlayOfflineTask;

  @override
  State<OfflineDownloadSheet> createState() => _OfflineDownloadSheetState();
}

class _OfflineDownloadSheetState extends State<OfflineDownloadSheet> {
  int _tabIndex = 0; // 0 = 选集缓存, 1 = 下载进度
  final Set<int> _selectedIndices = <int>{};
  bool _enqueueing = false;
  String _feedback = '';

  ValueListenable<List<DownloadTask>>? get _effectiveListenable =>
      widget.tasksListenable ?? widget.downloadManager?.tasksListenable;

  Future<void> _submitDownload(List<int> indices) async {
    final cb = widget.onDownloadEpisodeIndices;
    if (cb == null || indices.isEmpty || _enqueueing) return;
    setState(() {
      _enqueueing = true;
      _feedback = '';
    });
    try {
      await cb(indices);
      if (!mounted) return;
      setState(() {
        _selectedIndices.clear();
        _feedback = '已加入离线缓存队列 (${indices.length} 集)';
        _tabIndex = 1;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _feedback = '创建下载失败：$e');
    } finally {
      if (mounted) setState(() => _enqueueing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final listenable = _effectiveListenable;
    if (listenable == null) {
      return _buildSheet(context, const <DownloadTask>[]);
    }
    return ValueListenableBuilder<List<DownloadTask>>(
      valueListenable: listenable,
      builder: (ctx, tasks, _) => _buildSheet(ctx, tasks),
    );
  }

  Widget _buildSheet(BuildContext context, List<DownloadTask> allTasks) {
    final p = context.kineo;
    final maxH = MediaQuery.sizeOf(context).height * 0.84;

    final taskByEpisode = <int, DownloadTask>{};
    for (final t in allTasks) {
      if (t.vodKey == widget.vodKey) {
        taskByEpisode[t.episodeIndex] = t;
      }
    }
    final activeCount =
        allTasks.where((t) => t.isDownloading || t.isQueued).length;

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildSheetHeader(
              context,
              title: '离线缓存',
              icon: Icons.download_for_offline_outlined,
              trailing: _SegmentedTabToggle(
                tabs: [
                  '选集缓存',
                  activeCount > 0 ? '下载中 ($activeCount)' : '缓存任务 (${allTasks.length})',
                ],
                selectedIndex: _tabIndex,
                onChanged: (idx) => setState(() => _tabIndex = idx),
              ),
            ),
            if (_feedback.isNotEmpty)
              Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                color: _feedback.contains('失败')
                    ? p.red.withValues(alpha: 0.14)
                    : p.success.withValues(alpha: 0.12),
                child: Text(
                  _feedback,
                  style: TextStyle(
                    color: _feedback.contains('失败') ? p.redHover : p.success,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            Flexible(
              child: _tabIndex == 0
                  ? _buildSelectEpisodesTab(context, p, taskByEpisode)
                  : _buildTaskListTab(context, p, allTasks),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSelectEpisodesTab(
    BuildContext context,
    KineoPalette p,
    Map<int, DownloadTask> taskByEpisode,
  ) {
    final eps = widget.episodes;
    final safeCurrent = eps.isEmpty
        ? -1
        : widget.currentEpisodeIndex.clamp(0, eps.length - 1);
    final currentTask = safeCurrent >= 0 ? taskByEpisode[safeCurrent] : null;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (safeCurrent >= 0) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: p.surfaceElevated,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: p.hairline),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '当前正在观看',
                                style: TextStyle(
                                  color: p.textMuted,
                                  fontSize: 11,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${widget.title} · ${eps[safeCurrent].name}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: p.textPrimary,
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 10),
                        FilledButton.icon(
                          key: const ValueKey('offline_download_current_btn'),
                          onPressed: (_enqueueing ||
                                  (currentTask != null &&
                                      (currentTask.isCompleted ||
                                          currentTask.isActive)))
                              ? null
                              : () => _submitDownload([safeCurrent]),
                          icon: Icon(
                            currentTask?.isCompleted == true
                                ? Icons.check_circle_outline_rounded
                                : Icons.download_rounded,
                            size: 16,
                          ),
                          label: Text(
                            currentTask?.isCompleted == true
                                ? '已缓存'
                                : (currentTask?.isActive == true
                                    ? '下载中'
                                    : '缓存本集'),
                            style: const TextStyle(fontSize: 12),
                          ),
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            minimumSize: Size.zero,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                _sectionLabel(
                  context,
                  '批量选择分集 (共 ${eps.length} 集)',
                  trailing: TextButton(
                    key: const ValueKey('offline_select_all_btn'),
                    onPressed: eps.isEmpty
                        ? null
                        : () {
                            setState(() {
                              final eligible = <int>[
                                for (var i = 0; i < eps.length; i++)
                                  if (taskByEpisode[i]?.isCompleted != true &&
                                      taskByEpisode[i]?.isActive != true)
                                    i,
                              ];
                              if (_selectedIndices.length == eligible.length) {
                                _selectedIndices.clear();
                              } else {
                                _selectedIndices
                                  ..clear()
                                  ..addAll(eligible);
                              }
                            });
                          },
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    child: Text(
                      _selectedIndices.isNotEmpty ? '清空选择' : '全选未缓存',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (var i = 0; i < eps.length; i++)
                      _buildEpisodeDownloadChip(
                        p,
                        index: i,
                        episode: eps[i],
                        task: taskByEpisode[i],
                        isCurrent: i == safeCurrent,
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (_selectedIndices.isNotEmpty)
          Container(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 14),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: p.hairline)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '已选 ${_selectedIndices.length} 集',
                    style: TextStyle(
                      color: p.textPrimary,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                FilledButton.icon(
                  key: const ValueKey('offline_batch_download_btn'),
                  onPressed: _enqueueing
                      ? null
                      : () {
                          final sorted = _selectedIndices.toList()..sort();
                          _submitDownload(sorted);
                        },
                  icon: const Icon(Icons.download_rounded, size: 17),
                  label: Text('开始缓存 (${_selectedIndices.length})'),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildEpisodeDownloadChip(
    KineoPalette p, {
    required int index,
    required PlayEpisode episode,
    required DownloadTask? task,
    required bool isCurrent,
  }) {
    final completed = task?.isCompleted == true;
    final active = task?.isActive == true;
    final selected = _selectedIndices.contains(index);
    final disabled = completed || active;

    return FilterChip(
      key: ValueKey('offline_ep_chip_$index'),
      selected: selected || completed,
      selectedColor: completed ? p.success.withValues(alpha: 0.22) : p.red,
      backgroundColor: p.surfaceElevated,
      showCheckmark: false,
      avatar: completed
          ? Icon(Icons.check_circle_rounded, size: 15, color: p.success)
          : (active
              ? SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.8,
                    color: p.gold,
                  ),
                )
              : null),
      label: Text(
        isCurrent ? '${episode.name} · 在看' : episode.name,
        style: TextStyle(
          color: completed
              ? p.success
              : (selected ? Colors.white : p.textPrimary),
          fontSize: 12,
        ),
      ),
      onSelected: disabled
          ? null
          : (v) {
              setState(() {
                if (v) {
                  _selectedIndices.add(index);
                } else {
                  _selectedIndices.remove(index);
                }
              });
            },
    );
  }

  Widget _buildTaskListTab(
    BuildContext context,
    KineoPalette p,
    List<DownloadTask> tasks,
  ) {
    if (tasks.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_done_outlined, size: 32, color: p.textMuted),
            const SizedBox(height: 8),
            Text(
              '暂无离线缓存任务',
              style: TextStyle(color: p.textSecondary, fontSize: 13.5),
            ),
          ],
        ),
      );
    }

    return ListView.separated(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
      itemCount: tasks.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (ctx, i) {
        final task = tasks[i];
        return Container(
          key: ValueKey('offline_task_${task.id}'),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: p.surfaceElevated,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: p.hairline),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${task.title} · ${task.episodeName}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: p.textPrimary,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    task.status.label,
                    style: TextStyle(
                      color: task.isCompleted
                          ? p.success
                          : (task.isFailed ? p.redHover : p.gold),
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: task.isCompleted ? 1.0 : task.progress.clamp(0.0, 1.0),
                  minHeight: 4,
                  backgroundColor: Colors.white.withValues(alpha: 0.12),
                  valueColor: AlwaysStoppedAnimation<Color>(
                    task.isCompleted ? p.success : p.red,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      [
                        '${(task.progress * 100).round()}%',
                        if (task.formattedSize.isNotEmpty) task.formattedSize,
                        if (task.formattedSpeed.isNotEmpty) task.formattedSpeed,
                        if (task.isFailed && task.error.isNotEmpty) task.error,
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: p.textMuted,
                        fontSize: 11.5,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  if (task.isCompleted && widget.onPlayOfflineTask != null)
                    TextButton(
                      key: ValueKey('offline_play_${task.id}'),
                      onPressed: () => widget.onPlayOfflineTask?.call(task),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                      child: const Text('离线播放', style: TextStyle(fontSize: 12)),
                    ),
                  if (task.isDownloading || task.isQueued)
                    IconButton(
                      key: ValueKey('offline_pause_${task.id}'),
                      visualDensity: VisualDensity.compact,
                      tooltip: '暂停',
                      onPressed: () {
                        if (widget.onPauseTask != null) {
                          unawaited(widget.onPauseTask!(task.id));
                        } else {
                          unawaited(widget.downloadManager?.pause(task.id));
                        }
                      },
                      icon: const Icon(Icons.pause_rounded, size: 18),
                    )
                  else if (task.isPaused || task.isFailed)
                    IconButton(
                      key: ValueKey('offline_resume_${task.id}'),
                      visualDensity: VisualDensity.compact,
                      tooltip: '继续',
                      onPressed: () {
                        if (widget.onResumeTask != null) {
                          unawaited(widget.onResumeTask!(task.id));
                        } else {
                          unawaited(widget.downloadManager?.resume(task.id));
                        }
                      },
                      icon: const Icon(Icons.play_arrow_rounded, size: 18),
                    ),
                  IconButton(
                    key: ValueKey('offline_delete_${task.id}'),
                    visualDensity: VisualDensity.compact,
                    tooltip: '删除',
                    onPressed: () {
                      if (widget.onDeleteTask != null) {
                        unawaited(widget.onDeleteTask!(task.id));
                      } else {
                        unawaited(widget.downloadManager?.delete(task.id));
                      }
                    },
                    icon: Icon(
                      Icons.delete_outline_rounded,
                      size: 18,
                      color: p.textSecondary,
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

// =============================================================================
// Shared Private Controls
// =============================================================================

class _SegmentedTabToggle extends StatelessWidget {
  const _SegmentedTabToggle({
    required this.tabs,
    required this.selectedIndex,
    required this.onChanged,
  });

  final List<String> tabs;
  final int selectedIndex;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: p.surfaceElevated,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.hairline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < tabs.length; i++)
            GestureDetector(
              key: ValueKey('sheet_tab_$i'),
              onTap: () => onChanged(i),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                decoration: BoxDecoration(
                  color: i == selectedIndex ? p.red : Colors.transparent,
                  borderRadius: BorderRadius.circular(7),
                ),
                child: Text(
                  tabs[i],
                  style: TextStyle(
                    color: i == selectedIndex ? Colors.white : p.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _StepButton extends StatelessWidget {
  const _StepButton({
    super.key,
    required this.label,
    required this.onTap,
  });

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: p.surfaceElevated,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: p.hairlineStrong),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: p.textPrimary,
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}

class _LabeledSliderRow extends StatelessWidget {
  const _LabeledSliderRow({
    this.sliderKey,
    required this.label,
    required this.valueLabel,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.divisions,
  });

  final Key? sliderKey;
  final String label;
  final String valueLabel;
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    return Row(
      children: [
        SizedBox(
          width: 56,
          child: Text(
            label,
            style: TextStyle(color: p.textSecondary, fontSize: 12),
          ),
        ),
        Expanded(
          child: Slider(
            key: sliderKey,
            value: value.clamp(min, max),
            min: min,
            max: max,
            divisions: divisions,
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: 44,
          child: Text(
            valueLabel,
            textAlign: TextAlign.right,
            style: TextStyle(
              color: p.textPrimary,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}
