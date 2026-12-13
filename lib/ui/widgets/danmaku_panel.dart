import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/danmaku/danmaku_matcher.dart';
import '../../core/danmaku/danmaku_models.dart';
import '../../core/danmaku/danmaku_service.dart';
import '../theme/kineo_theme.dart';

/// In-player live Danmaku settings sheet hosting BOTH playback style controls
/// (font, speed, area, opacity, outline, time shift, quick block toggles) AND
/// built-in Danmaku engine configuration (enabled sources, presets, matching
/// preferences, max count, optional platform cookies, and local cache cleanup).
class DanmakuStyleSheet extends StatefulWidget {
  const DanmakuStyleSheet({
    super.key,
    required this.initialSettings,
    required this.renderedCount,
    required this.visible,
    required this.hasLoaded,
    required this.onSettingsChanged,
    required this.onToggleVisible,
    required this.onOpenMatchPanel,
    this.danmakuService,
    this.initialTab = 0,
  });

  final DanmakuSettings initialSettings;
  final DanmakuService? danmakuService;
  final int renderedCount;
  final bool visible;
  final bool hasLoaded;
  final int initialTab;
  final ValueChanged<DanmakuSettings> onSettingsChanged;
  final VoidCallback onToggleVisible;
  final VoidCallback onOpenMatchPanel;

  @override
  State<DanmakuStyleSheet> createState() => _DanmakuStyleSheetState();
}

class _DanmakuStyleSheetState extends State<DanmakuStyleSheet> {
  late DanmakuSettings _draft;
  late int _tab; // 0 = 样式, 1 = 源与偏好
  late final TextEditingController _fontController;

  @override
  void initState() {
    super.initState();
    _draft = widget.initialSettings;
    _tab = widget.initialTab.clamp(0, 1);
    _fontController = TextEditingController(text: _draft.fontName);
  }

  @override
  void dispose() {
    _fontController.dispose();
    super.dispose();
  }

  void _update(DanmakuSettings next) {
    setState(() => _draft = next);
    widget.onSettingsChanged(next);
  }

  static String _speedLabel(double durationSec) {
    if (durationSec <= 7.5) return '快';
    if (durationSec <= 10.5) return '较快';
    if (durationSec <= 13.5) return '适中';
    if (durationSec <= 16.5) return '较慢';
    return '慢';
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final invertedSpeed = (26.0 - _draft.durationSec).clamp(6.0, 20.0);

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header
              Row(
                children: [
                  Text(
                    '弹幕设置',
                    style: TextStyle(
                      color: p.textPrimary,
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: p.surfaceElevated,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '${widget.renderedCount} 条',
                      style: TextStyle(
                        color: p.textSecondary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const Spacer(),
                  if (_tab == 0)
                    TextButton(
                      onPressed: () {
                        final reset = _draft.resetPlaybackStyle();
                        _fontController.text = reset.fontName;
                        _update(reset);
                      },
                      child: const Text('重置'),
                    ),
                  const SizedBox(width: 4),
                  OutlinedButton(
                    onPressed: () {
                      Navigator.of(context).pop();
                      widget.onOpenMatchPanel();
                    },
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      minimumSize: const Size(0, 32),
                    ),
                    child: const Text('匹配/屏蔽', style: TextStyle(fontSize: 12)),
                  ),
                  const SizedBox(width: 6),
                  FilledButton(
                    onPressed: () {
                      widget.onToggleVisible();
                      Navigator.of(context).pop();
                    },
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      minimumSize: const Size(0, 32),
                    ),
                    child: Text(
                      !widget.hasLoaded
                          ? '载弹幕'
                          : (widget.visible ? '关闭弹幕' : '开启弹幕'),
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              // Sheet Sub-Tabs: 样式 | 源与偏好
              Row(
                children: [
                  _MiniChip(
                    key: const ValueKey('danmaku_sheet_tab_style'),
                    label: '显示样式',
                    selected: _tab == 0,
                    onTap: () => setState(() => _tab = 0),
                  ),
                  const SizedBox(width: 8),
                  _MiniChip(
                    key: const ValueKey('danmaku_sheet_tab_engine'),
                    label: '弹幕源与偏好 (${_draft.sourceOrder.length})',
                    selected: _tab == 1,
                    onTap: () => setState(() => _tab = 1),
                  ),
                ],
              ),
              const SizedBox(height: 14),

              if (_tab == 1)
                _DanmakuEngineConfigSection(
                  settings: _draft,
                  danmakuService: widget.danmakuService,
                  onChanged: _update,
                )
              else ...[
              // 1. Font Size
              _SliderHeader(
                label: '字体大小',
                valueText: '${_draft.fontSize.round()}px',
                presets: [
                  for (final preset in const [
                    ('小', 28.0),
                    ('中', 38.0),
                    ('大', 48.0),
                    ('特大', 58.0),
                  ])
                    _MiniChip(
                      label: preset.$1,
                      selected: (_draft.fontSize - preset.$2).abs() < 1,
                      onTap: () => _update(_draft.copyWith(fontSize: preset.$2)),
                    ),
                ],
              ),
              Slider(
                value: _draft.fontSize.clamp(22.0, 72.0),
                min: 22.0,
                max: 72.0,
                divisions: 25,
                onChanged: (v) => _update(
                  _draft.copyWith(fontSize: (v / 2).round() * 2.0),
                ),
              ),

              // 2. Speed (inverted slider: left = slow 20s, right = fast 6s)
              _SliderHeader(
                label: '弹幕速度',
                valueText:
                    '${_speedLabel(_draft.durationSec)} (${_draft.durationSec.toStringAsFixed(1)}s)',
                presets: [
                  for (final preset in const [
                    ('慢', 16.0),
                    ('适中', 12.0),
                    ('较快', 9.0),
                    ('快', 6.5),
                  ])
                    _MiniChip(
                      label: preset.$1,
                      selected: (_draft.durationSec - preset.$2).abs() < 0.3,
                      onTap: () =>
                          _update(_draft.copyWith(durationSec: preset.$2)),
                    ),
                ],
              ),
              Slider(
                value: invertedSpeed,
                min: 6.0,
                max: 20.0,
                divisions: 28,
                onChanged: (v) {
                  final dur = ((26.0 - v) * 2).round() / 2.0;
                  _update(_draft.copyWith(durationSec: dur.clamp(6.0, 20.0)));
                },
              ),

              // 3. Display Position
              Row(
                children: [
                  Text(
                    '显示位置',
                    style: TextStyle(
                      color: p.textSecondary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  for (final opt in const [
                    ('top', '上方'),
                    ('middle', '居中'),
                    ('bottom', '下方'),
                  ]) ...[
                    const SizedBox(width: 6),
                    _MiniChip(
                      label: opt.$2,
                      selected: _draft.displayPosition == opt.$1,
                      onTap: () =>
                          _update(_draft.copyWith(displayPosition: opt.$1)),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 12),

              // 4. Display Area
              _SliderHeader(
                label: '显示区域',
                valueText: '${(_draft.displayArea * 100).round()}%',
                presets: [
                  for (final preset in const [
                    ('1/4屏', 0.25),
                    ('半屏', 0.5),
                    ('3/4屏', 0.75),
                    ('全屏', 1.0),
                  ])
                    _MiniChip(
                      label: preset.$1,
                      selected: (_draft.displayArea - preset.$2).abs() < 0.03,
                      onTap: () =>
                          _update(_draft.copyWith(displayArea: preset.$2)),
                    ),
                ],
              ),
              Slider(
                value: _draft.displayArea.clamp(0.2, 1.0),
                min: 0.2,
                max: 1.0,
                divisions: 16,
                onChanged: (v) => _update(
                  _draft.copyWith(displayArea: (v * 20).round() / 20.0),
                ),
              ),

              // 5. Opacity
              _SliderHeader(
                label: '不透明度',
                valueText: '${(_draft.opacity * 100).round()}%',
              ),
              Slider(
                value: _draft.opacity.clamp(0.1, 1.0),
                min: 0.1,
                max: 1.0,
                divisions: 18,
                onChanged: (v) => _update(
                  _draft.copyWith(opacity: (v * 20).round() / 20.0),
                ),
              ),

              // 6. Outline + Bold
              _SliderHeader(
                label: '描边宽度',
                valueText: _draft.outline.toStringAsFixed(1),
                presets: [
                  _MiniChip(
                    label: '粗体',
                    selected: _draft.bold,
                    onTap: () => _update(_draft.copyWith(bold: !_draft.bold)),
                  ),
                ],
              ),
              Slider(
                value: _draft.outline.clamp(0.0, 4.0),
                min: 0.0,
                max: 4.0,
                divisions: 20,
                onChanged: (v) => _update(
                  _draft.copyWith(outline: (v * 5).round() / 5.0),
                ),
              ),

              // 7. Time Shift
              Row(
                children: [
                  Text(
                    '时间偏移',
                    style: TextStyle(
                      color: p.textSecondary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${_draft.timeShiftSec >= 0 ? '+' : ''}${_draft.timeShiftSec.toStringAsFixed(1)}s',
                    style: TextStyle(
                      color: p.red,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final delta in const [
                    -5.0,
                    -1.0,
                    -0.5,
                    0.0,
                    0.5,
                    1.0,
                    5.0,
                  ])
                    _MiniChip(
                      label: delta == 0
                          ? '归零'
                          : '${delta > 0 ? '+' : ''}${delta % 1 == 0 ? delta.toInt() : delta}s',
                      selected: delta == 0 && _draft.timeShiftSec.abs() < 0.05,
                      onTap: () {
                        final nextShift = delta == 0
                            ? 0.0
                            : ((_draft.timeShiftSec + delta) * 10).round() /
                                10.0;
                        _update(_draft.copyWith(timeShiftSec: nextShift));
                      },
                    ),
                ],
              ),
              const SizedBox(height: 14),

              // 8. Block & Display toggles
              Text(
                '屏蔽与显示',
                style: TextStyle(
                  color: p.textSecondary,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _MiniChip(
                    label: '屏蔽滚动',
                    selected: _draft.blockScroll,
                    onTap: () =>
                        _update(_draft.copyWith(blockScroll: !_draft.blockScroll)),
                  ),
                  _MiniChip(
                    label: '屏蔽顶部',
                    selected: _draft.blockTop,
                    onTap: () =>
                        _update(_draft.copyWith(blockTop: !_draft.blockTop)),
                  ),
                  _MiniChip(
                    label: '屏蔽底部',
                    selected: _draft.blockBottom,
                    onTap: () =>
                        _update(_draft.copyWith(blockBottom: !_draft.blockBottom)),
                  ),
                  _MiniChip(
                    label: '仅留白色',
                    selected: _draft.blockColor,
                    onTap: () =>
                        _update(_draft.copyWith(blockColor: !_draft.blockColor)),
                  ),
                  _MiniChip(
                    label: '繁转简',
                    selected: _draft.traditionalToSimplified,
                    onTap: () => _update(
                      _draft.copyWith(
                        traditionalToSimplified: !_draft.traditionalToSimplified,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),

              // 9. Font Name
              Row(
                children: [
                  Text(
                    '字体名称',
                    style: TextStyle(
                      color: p.textSecondary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _fontController,
                      style: TextStyle(color: p.textPrimary, fontSize: 13),
                      decoration: const InputDecoration(
                        isDense: true,
                        hintText: '留空使用系统字体（如 Noto Sans CJK SC）',
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                      ),
                      onSubmitted: (v) =>
                          _update(_draft.copyWith(fontName: v.trim())),
                    ),
                  ),
                ],
              ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Complete Danmaku search/match, local XML import, and filter rules drawer
/// ported from `moontv-desktop/src/components/DanmakuPanel.tsx`.
class DanmakuPanelSheet extends StatefulWidget {
  const DanmakuPanelSheet({
    super.key,
    required this.danmakuService,
    required this.mediaTitle,
    required this.fileName,
    required this.year,
    required this.episodeIndex,
    required this.episodeNumber,
    required this.seasonNumber,
    required this.totalFiles,
    required this.mediaKey,
    required this.durationSec,
    required this.loadedInfo,
    required this.isMatching,
    required this.visible,
    required this.statusNote,
    required this.onDanmakuLoaded,
    required this.onToggleVisible,
    required this.onFiltersUpdated,
    this.sourceDanmakuUrl = '',
    this.sourceDanmakuLabel = '',
    this.preferShortDramaSource = false,
    this.initialSubTab = 0,
  });

  final DanmakuService danmakuService;
  final String mediaTitle;
  final String fileName;
  final String year;
  final int episodeIndex;
  final int? episodeNumber;
  final int? seasonNumber;
  final int totalFiles;
  final String mediaKey;
  final double? durationSec;
  final String sourceDanmakuUrl;
  final String sourceDanmakuLabel;
  final bool preferShortDramaSource;
  final DanmakuLoadedInfo? loadedInfo;
  final bool isMatching;
  final bool visible;
  final String statusNote;
  final ValueChanged<DanmakuLoadResult> onDanmakuLoaded;
  final VoidCallback onToggleVisible;
  final Future<void> Function() onFiltersUpdated;
  final int initialSubTab;

  @override
  State<DanmakuPanelSheet> createState() => _DanmakuPanelSheetState();
}

class _DanmakuPanelSheetState extends State<DanmakuPanelSheet> {
  late int _subTab; // 0 = search/match, 1 = filters
  late final TextEditingController _searchCtrl;
  final TextEditingController _filterCtrl = TextEditingController();
  final TextEditingController _importFilterCtrl = TextEditingController();

  DanmakuLoadedInfo? _loadedInfo;
  bool _visible = true;
  bool _busy = false;
  String _note = '';
  bool _isErrorNote = false;

  List<DanmakuAnime> _animes = const [];
  DanmakuAnime? _selectedAnime;
  List<DanmakuEpisode> _episodes = const [];

  bool _newFilterIsRegex = false;
  bool _showImportBox = false;
  List<DanmakuFilterRule> _filters = const [];

  @override
  void initState() {
    super.initState();
    _subTab = widget.initialSubTab;
    _loadedInfo = widget.loadedInfo;
    _visible = widget.visible;
    _note = widget.statusNote;
    final cleaned = DanmakuMatcher.cleanMediaTitle(widget.mediaTitle);
    _searchCtrl = TextEditingController(
      text: cleaned.isNotEmpty ? cleaned : widget.mediaTitle,
    );
    _refreshFilters();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _filterCtrl.dispose();
    _importFilterCtrl.dispose();
    super.dispose();
  }

  void _refreshFilters() {
    if (!widget.danmakuService.storage.isInitialized) return;
    setState(() {
      _filters = widget.danmakuService.storage.getDanmakuFilters();
    });
  }

  Future<void> _searchAnimes() async {
    final kw = _searchCtrl.text.trim();
    if (kw.isEmpty) return;
    setState(() {
      _busy = true;
      _note = '';
      _isErrorNote = false;
      _selectedAnime = null;
      _episodes = const [];
    });
    try {
      final list = await widget.danmakuService.searchAnime(kw);
      if (!mounted) return;
      setState(() {
        _animes = list;
        _busy = false;
        if (list.isEmpty) {
          _note = '未搜索到相关番剧，请尝试更简短的关键词';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _note = DanmakuService.formatError(e);
        _isErrorNote = true;
      });
    }
  }

  Future<void> _runAutoMatch() async {
    setState(() {
      _busy = true;
      _note = '正在自动匹配弹幕...';
      _isErrorNote = false;
    });
    final outcome = await widget.danmakuService.autoMatchAndLoad(
      title: widget.mediaTitle,
      fileName: widget.fileName,
      year: widget.year,
      episodeIndex: widget.episodeIndex,
      episodeNumber: widget.episodeNumber,
      seasonNumber: widget.seasonNumber,
      totalFiles: widget.totalFiles,
      mediaKey: widget.mediaKey,
      durationHintSec: widget.durationSec,
      sourceDanmakuUrl: widget.sourceDanmakuUrl,
      sourceDanmakuLabel: widget.sourceDanmakuLabel,
      preferShortDramaSource: widget.preferShortDramaSource,
    );
    if (!mounted) return;
    if (outcome.kind == DanmakuAutoMatchKind.loaded && outcome.loaded != null) {
      final loaded = outcome.loaded!;
      setState(() {
        _busy = false;
        _loadedInfo = loaded.info;
        _visible = true;
        _animes = outcome.animes;
        _selectedAnime = outcome.selectedAnime;
        _episodes = outcome.episodes;
        _note = '已加载 ${loaded.info.renderedCount} 条弹幕';
        _isErrorNote = false;
      });
      widget.onDanmakuLoaded(loaded);
    } else if (outcome.kind == DanmakuAutoMatchKind.candidates) {
      setState(() {
        _busy = false;
        _animes = outcome.animes;
        _selectedAnime = outcome.selectedAnime;
        _episodes = outcome.episodes;
        _note = outcome.message;
        _isErrorNote = false;
      });
    } else {
      setState(() {
        _busy = false;
        _note = outcome.message.isNotEmpty ? outcome.message : '未自动匹配到弹幕';
        _isErrorNote = true;
      });
    }
  }

  Future<void> _selectAnime(DanmakuAnime anime) async {
    setState(() {
      _busy = true;
      _selectedAnime = anime;
      _episodes = const [];
      _note = '';
      _isErrorNote = false;
    });
    try {
      final resp = await widget.danmakuService.getEpisodes(anime.animeId);
      if (!mounted) return;
      setState(() {
        _episodes = resp.episodes;
        _busy = false;
        if (resp.episodes.isEmpty) {
          _note = '该条目下暂无分集弹幕';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _note = DanmakuService.formatError(e);
        _isErrorNote = true;
      });
    }
  }

  Future<void> _loadEpisode({
    required int episodeId,
    int? animeId,
    required String animeTitle,
    required String episodeTitle,
    bool forceRefresh = false,
  }) async {
    setState(() {
      _busy = true;
      _note = '正在加载弹幕...';
      _isErrorNote = false;
    });
    try {
      final res = await widget.danmakuService.loadEpisode(
        episodeId: episodeId,
        animeId: animeId,
        animeTitle: animeTitle,
        episodeTitle: episodeTitle,
        forceRefresh: forceRefresh,
        mediaKey: widget.mediaKey,
        durationHintSec: widget.durationSec,
      );
      if (!mounted) return;
      setState(() {
        _busy = false;
        _loadedInfo = res.info;
        _visible = true;
        _note = '已加载 ${res.info.renderedCount} 条弹幕';
        _isErrorNote = false;
      });
      widget.onDanmakuLoaded(res);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _note = DanmakuService.formatError(e);
        _isErrorNote = true;
      });
    }
  }

  Future<void> _showImportXmlDialog() async {
    final pathCtrl = TextEditingController();
    final rawCtrl = TextEditingController();
    final titleCtrl = TextEditingController();

    final submitted = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('导入本地 XML 弹幕'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: pathCtrl,
                  decoration: const InputDecoration(
                    labelText: '本地 XML 文件路径（可选）',
                    hintText: '/path/to/danmaku.xml',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: rawCtrl,
                  maxLines: 5,
                  decoration: const InputDecoration(
                    labelText: '或直接粘贴 XML 内容',
                    hintText: '<i><d p="12.5,1,25,16777215,...">弹幕内容</d></i>',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: titleCtrl,
                  decoration: const InputDecoration(
                    labelText: '标题备注（可选）',
                    hintText: '留空自动使用文件名',
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('导入并加载'),
          ),
        ],
      ),
    );

    if (submitted == true && mounted) {
      setState(() {
        _busy = true;
        _note = '正在解析 XML 弹幕...';
        _isErrorNote = false;
      });
      try {
        final res = await widget.danmakuService.importLocalXml(
          filePath: pathCtrl.text.trim().isNotEmpty ? pathCtrl.text.trim() : null,
          rawXml: rawCtrl.text.trim().isNotEmpty ? rawCtrl.text.trim() : null,
          title: titleCtrl.text.trim().isNotEmpty ? titleCtrl.text.trim() : null,
          durationHintSec: widget.durationSec,
        );
        if (!mounted) return;
        setState(() {
          _busy = false;
          _loadedInfo = res.info;
          _visible = true;
          _note = '已导入 ${res.info.renderedCount} 条本地 XML 弹幕';
          _isErrorNote = false;
        });
        widget.onDanmakuLoaded(res);
      } catch (e) {
        if (!mounted) return;
        setState(() {
          _busy = false;
          _note = DanmakuService.formatError(e);
          _isErrorNote = true;
        });
      }
    }

    pathCtrl.dispose();
    rawCtrl.dispose();
    titleCtrl.dispose();
  }

  Future<void> _addFilter() async {
    final pat = _filterCtrl.text.trim();
    if (pat.isEmpty) return;
    try {
      await widget.danmakuService.storage.addDanmakuFilter(
        pattern: pat,
        isRegex: _newFilterIsRegex,
      );
      _filterCtrl.clear();
      _refreshFilters();
      await widget.onFiltersUpdated();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _note = e.toString().replaceFirst('FormatException: ', '');
        _isErrorNote = true;
      });
    }
  }

  Future<void> _importFilters({required bool replace}) async {
    final parsed = DanmakuService.parseImportedFilterRules(
      _importFilterCtrl.text,
    );
    if (parsed.isEmpty) {
      setState(() {
        _note = '未识别到有效屏蔽规则';
        _isErrorNote = true;
      });
      return;
    }
    final count = await widget.danmakuService.storage.importDanmakuFilters(
      parsed,
      replace: replace,
    );
    _importFilterCtrl.clear();
    setState(() {
      _showImportBox = false;
      _note = '已${replace ? '覆盖' : '增量'}导入 $count 条屏蔽规则';
      _isErrorNote = false;
    });
    _refreshFilters();
    await widget.onFiltersUpdated();
  }

  Future<void> _exportFilters() async {
    final jsonStr = DanmakuService.exportFilterRulesJson(_filters);
    await Clipboard.setData(ClipboardData(text: jsonStr));
    if (!mounted) return;
    setState(() {
      _note = '已复制 ${_filters.length} 条屏蔽规则 JSON 到剪贴板';
      _isErrorNote = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final info = _loadedInfo;

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.7,
      maxChildSize: 0.9,
      builder: (_, scrollCtrl) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Status Banner
            Container(
              padding: const EdgeInsets.all(12),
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
                        Row(
                          children: [
                            if (_busy || widget.isMatching) ...[
                              SizedBox(
                                width: 13,
                                height: 13,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: p.red,
                                ),
                              ),
                              const SizedBox(width: 8),
                            ],
                            Expanded(
                              child: Text(
                                info != null
                                    ? '${DanmakuMatcher.stripDanmakuSource(info.animeTitle)} · ${DanmakuMatcher.stripDanmakuSource(info.episodeTitle)}'
                                    : (_busy || widget.isMatching
                                        ? '正在匹配弹幕...'
                                        : '尚未加载弹幕'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: p.textPrimary,
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        if (info != null)
                          Text(
                            '原始 ${info.totalCount} · 过滤后 ${info.filteredCount} · 有效 ${info.renderedCount}${info.fromCache ? ' · 缓存' : ''}',
                            style: TextStyle(
                              color: p.textSecondary,
                              fontSize: 11.5,
                            ),
                          )
                        else if (_note.isNotEmpty)
                          Text(
                            _note,
                            style: TextStyle(
                              color: _isErrorNote ? p.red : p.textSecondary,
                              fontSize: 11.5,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (info != null &&
                      widget.danmakuService.canForceRefreshEpisode(
                        info.episodeId,
                      ))
                    IconButton(
                      onPressed: _busy
                          ? null
                          : () => _loadEpisode(
                                episodeId: info.episodeId,
                                animeId: info.animeId,
                                animeTitle: info.animeTitle,
                                episodeTitle: info.episodeTitle,
                                forceRefresh: true,
                              ),
                      icon: Icon(
                        Icons.refresh_rounded,
                        size: 18,
                        color: p.textSecondary,
                      ),
                      tooltip: '强制刷新弹幕',
                    ),
                  _MiniChip(
                    label: info == null
                        ? '未加载'
                        : (_visible ? '显示中' : '已隐藏'),
                    selected: info != null && _visible,
                    onTap: () {
                      if (info == null) {
                        unawaited(_runAutoMatch());
                      } else {
                        setState(() => _visible = !_visible);
                        widget.onToggleVisible();
                      }
                    },
                  ),
                ],
              ),
            ),
            if (info != null && _note.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                _note,
                style: TextStyle(
                  color: _isErrorNote ? p.red : p.textSecondary,
                  fontSize: 12,
                ),
              ),
            ],
            const SizedBox(height: 12),

            // Sub-Tabs: 搜索匹配 | 屏蔽规则
            Row(
              children: [
                _MiniChip(
                  label: '搜索匹配',
                  selected: _subTab == 0,
                  onTap: () => setState(() => _subTab = 0),
                ),
                const SizedBox(width: 8),
                _MiniChip(
                  label: '屏蔽规则 (${_filters.length})',
                  selected: _subTab == 1,
                  onTap: () => setState(() => _subTab = 1),
                ),
              ],
            ),
            const SizedBox(height: 12),

            Expanded(
              child: _subTab == 0
                  ? _buildSearchTab(p, scrollCtrl)
                  : _buildFiltersTab(p, scrollCtrl),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSearchTab(KineoPalette p, ScrollController scrollCtrl) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _searchCtrl,
                style: TextStyle(color: p.textPrimary, fontSize: 13.5),
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: '输入剧名 / 番名搜索弹幕库',
                ),
                onSubmitted: (_) => _searchAnimes(),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: _busy ? null : _searchAnimes,
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              ),
              child: const Text('搜索'),
            ),
            const SizedBox(width: 6),
            OutlinedButton(
              onPressed: _busy ? null : _runAutoMatch,
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              ),
              child: const Text('自动'),
            ),
            const SizedBox(width: 6),
            OutlinedButton(
              onPressed: _busy ? null : _showImportXmlDialog,
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              ),
              child: const Text('XML'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_selectedAnime != null) ...[
          Row(
            children: [
              TextButton.icon(
                onPressed: () => setState(() {
                  _selectedAnime = null;
                  _episodes = const [];
                }),
                icon: const Icon(Icons.arrow_back_rounded, size: 16),
                label: const Text('返回搜索结果'),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  DanmakuMatcher.stripDanmakuSource(_selectedAnime!.animeTitle),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Expanded(
            child: RepaintBoundary(
              child: ListView.builder(
                controller: scrollCtrl,
                itemCount: _episodes.length,
                itemBuilder: (_, idx) {
                  final ep = _episodes[idx];
                  final isCurrent = _loadedInfo?.episodeId == ep.episodeId;
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: ListTile(
                      key: ValueKey<int>(ep.episodeId),
                      dense: true,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      tileColor: isCurrent
                          ? p.red.withValues(alpha: p.isDark ? 0.2 : 0.12)
                          : p.surfaceElevated,
                      title: Text(
                        DanmakuMatcher.stripDanmakuSource(ep.episodeTitle),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: isCurrent
                              ? (p.isDark ? Colors.white : p.red)
                              : p.textPrimary,
                          fontSize: 13,
                          fontWeight:
                              isCurrent ? FontWeight.w700 : FontWeight.w500,
                        ),
                      ),
                      trailing: isCurrent
                          ? Icon(Icons.check_rounded, color: p.red, size: 18)
                          : null,
                      onTap: _busy
                          ? null
                          : () => _loadEpisode(
                                episodeId: ep.episodeId,
                                animeId: _selectedAnime!.animeId,
                                animeTitle: _selectedAnime!.animeTitle,
                                episodeTitle: ep.episodeTitle,
                              ),
                    ),
                  );
                },
              ),
            ),
          ),
        ] else
          Expanded(
            child: _animes.isEmpty
                ? Center(
                    child: Text(
                      '输入剧名点击「搜索」，点击「自动」重新匹配，或导入本地 XML 弹幕',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: p.textMuted, fontSize: 13),
                    ),
                  )
                : RepaintBoundary(
                    child: ListView.builder(
                      controller: scrollCtrl,
                      itemCount: _animes.length,
                      itemBuilder: (_, idx) {
                        final anime = _animes[idx];
                        return Padding(
                          key: ValueKey<int>(anime.animeId),
                          padding: const EdgeInsets.only(bottom: 8),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: _busy ? null : () => _selectAnime(anime),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color: p.surfaceElevated,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: p.hairline),
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          DanmakuMatcher.stripDanmakuSource(
                                            anime.animeTitle,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: p.textPrimary,
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        const SizedBox(height: 3),
                                        Wrap(
                                          spacing: 8,
                                          children: [
                                            if (anime
                                                .typeDescription.isNotEmpty)
                                              Text(
                                                anime.typeDescription,
                                                style: TextStyle(
                                                  color: p.gold,
                                                  fontSize: 11.5,
                                                ),
                                              ),
                                            if (anime.episodeCount > 0)
                                              Text(
                                                '共 ${anime.episodeCount} 集',
                                                style: TextStyle(
                                                  color: p.textSecondary,
                                                  fontSize: 11.5,
                                                ),
                                              ),
                                            if (anime.source.isNotEmpty)
                                              Text(
                                                anime.source,
                                                style: TextStyle(
                                                  color: p.textMuted,
                                                  fontSize: 11.5,
                                                ),
                                              ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                  Icon(
                                    Icons.chevron_right_rounded,
                                    color: p.textMuted,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
          ),
      ],
    );
  }

  Widget _buildFiltersTab(KineoPalette p, ScrollController scrollCtrl) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _filterCtrl,
                style: TextStyle(color: p.textPrimary, fontSize: 13.5),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: _newFilterIsRegex ? '输入正则表达式（如 ^剧透.*）' : '输入屏蔽关键词',
                ),
                onSubmitted: (_) => _addFilter(),
              ),
            ),
            const SizedBox(width: 8),
            _MiniChip(
              label: '正则',
              selected: _newFilterIsRegex,
              onTap: () =>
                  setState(() => _newFilterIsRegex = !_newFilterIsRegex),
            ),
            const SizedBox(width: 6),
            FilledButton(
              onPressed: _addFilter,
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              ),
              child: const Text('添加'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            OutlinedButton.icon(
              onPressed: () =>
                  setState(() => _showImportBox = !_showImportBox),
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                minimumSize: const Size(0, 32),
              ),
              icon: const Icon(Icons.upload_rounded, size: 15),
              label: const Text('导入规则', style: TextStyle(fontSize: 12)),
            ),
            OutlinedButton.icon(
              onPressed: _filters.isEmpty ? null : _exportFilters,
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                minimumSize: const Size(0, 32),
              ),
              icon: const Icon(Icons.copy_rounded, size: 15),
              label: const Text('导出 JSON', style: TextStyle(fontSize: 12)),
            ),
            if (_filters.isNotEmpty)
              OutlinedButton.icon(
                onPressed: () async {
                  await widget.danmakuService.storage.clearDanmakuFilters();
                  _refreshFilters();
                  await widget.onFiltersUpdated();
                },
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  minimumSize: const Size(0, 32),
                ),
                icon: const Icon(Icons.delete_sweep_outlined, size: 15),
                label: const Text('清空全部', style: TextStyle(fontSize: 12)),
              ),
          ],
        ),
        if (_showImportBox) ...[
          const SizedBox(height: 8),
          TextField(
            controller: _importFilterCtrl,
            maxLines: 3,
            style: TextStyle(color: p.textPrimary, fontSize: 12.5),
            decoration: const InputDecoration(
              hintText: '粘贴 JSON 数组或每行一条规则（/正则/ 或 关键词，# 开头为注释）',
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              FilledButton(
                onPressed: () => _importFilters(replace: false),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  minimumSize: const Size(0, 32),
                ),
                child: const Text('增量导入', style: TextStyle(fontSize: 12)),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: () => _importFilters(replace: true),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  minimumSize: const Size(0, 32),
                ),
                child: const Text('覆盖导入', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ],
        const SizedBox(height: 10),
        Expanded(
          child: _filters.isEmpty
              ? Center(
                  child: Text(
                    '暂无弹幕屏蔽规则，添加关键词或正则表达式后将自动过滤对应弹幕',
                    style: TextStyle(color: p.textMuted, fontSize: 13),
                  ),
                )
              : RepaintBoundary(
                  child: ListView.builder(
                    controller: scrollCtrl,
                    itemCount: _filters.length,
                    itemBuilder: (_, idx) {
                      final rule = _filters[idx];
                      return Padding(
                        key: ValueKey<int>(rule.id),
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: p.surfaceElevated,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: p.hairline),
                          ),
                          child: Row(
                            children: [
                              Switch(
                                value: rule.enabled,
                                onChanged: (v) async {
                                  await widget.danmakuService.storage
                                      .toggleDanmakuFilter(rule.id, v);
                                  _refreshFilters();
                                  await widget.onFiltersUpdated();
                                },
                              ),
                              const SizedBox(width: 6),
                              if (rule.isRegex)
                                Container(
                                  margin: const EdgeInsets.only(right: 6),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: p.gold.withValues(alpha: 0.16),
                                    borderRadius: BorderRadius.circular(5),
                                  ),
                                  child: Text(
                                    '正则',
                                    style: TextStyle(
                                      color: p.gold,
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              Expanded(
                                child: Text(
                                  rule.pattern,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: rule.enabled
                                        ? p.textPrimary
                                        : p.textMuted,
                                    fontSize: 13,
                                    decoration: rule.enabled
                                        ? null
                                        : TextDecoration.lineThrough,
                                  ),
                                ),
                              ),
                              IconButton(
                                onPressed: () async {
                                  await widget.danmakuService.storage
                                      .deleteDanmakuFilter(rule.id);
                                  _refreshFilters();
                                  await widget.onFiltersUpdated();
                                },
                                icon: Icon(
                                  Icons.delete_outline_rounded,
                                  size: 18,
                                  color: p.textMuted,
                                ),
                                tooltip: '删除规则',
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }
}

/// Inline sidebar Danmaku panel for the embedded [PlayerPage] right-hand tab
/// (`匹配` | `样式` | `屏蔽`), eliminating the need for multiple separate
/// danmaku buttons inside the video player's bottom OSD bar.
class DanmakuEmbeddedPanel extends StatefulWidget {
  const DanmakuEmbeddedPanel({
    super.key,
    required this.danmakuService,
    required this.mediaTitle,
    required this.fileName,
    required this.year,
    required this.episodeIndex,
    required this.episodeNumber,
    required this.seasonNumber,
    required this.totalFiles,
    required this.mediaKey,
    required this.durationSec,
    required this.loadedInfo,
    required this.renderedCount,
    required this.isMatching,
    required this.visible,
    required this.statusNote,
    required this.settings,
    required this.onSettingsChanged,
    required this.onDanmakuLoaded,
    required this.onToggleVisible,
    required this.onFiltersUpdated,
    this.sourceDanmakuUrl = '',
    this.sourceDanmakuLabel = '',
    this.preferShortDramaSource = false,
  });

  final DanmakuService danmakuService;
  final String mediaTitle;
  final String fileName;
  final String year;
  final int episodeIndex;
  final int? episodeNumber;
  final int? seasonNumber;
  final int totalFiles;
  final String mediaKey;
  final double? durationSec;
  final String sourceDanmakuUrl;
  final String sourceDanmakuLabel;
  final bool preferShortDramaSource;
  final DanmakuLoadedInfo? loadedInfo;
  final int renderedCount;
  final bool isMatching;
  final bool visible;
  final String statusNote;
  final DanmakuSettings settings;
  final ValueChanged<DanmakuSettings> onSettingsChanged;
  final ValueChanged<DanmakuLoadResult> onDanmakuLoaded;
  final VoidCallback onToggleVisible;
  final Future<void> Function() onFiltersUpdated;

  @override
  State<DanmakuEmbeddedPanel> createState() => _DanmakuEmbeddedPanelState();
}

class _DanmakuEmbeddedPanelState extends State<DanmakuEmbeddedPanel> {
  int _subTab = 0; // 0 = 匹配, 1 = 样式, 2 = 源与偏好, 3 = 屏蔽
  late final TextEditingController _searchCtrl;
  late final TextEditingController _fontCtrl;
  final TextEditingController _filterCtrl = TextEditingController();
  final TextEditingController _importFilterCtrl = TextEditingController();

  bool _busy = false;
  String _note = '';
  bool _isErrorNote = false;

  List<DanmakuAnime> _animes = const [];
  DanmakuAnime? _selectedAnime;
  List<DanmakuEpisode> _episodes = const [];

  bool _newFilterIsRegex = false;
  bool _showImportBox = false;
  List<DanmakuFilterRule> _filters = const [];

  @override
  void initState() {
    super.initState();
    _note = widget.statusNote;
    final cleaned = DanmakuMatcher.cleanMediaTitle(widget.mediaTitle);
    _searchCtrl = TextEditingController(
      text: cleaned.isNotEmpty ? cleaned : widget.mediaTitle,
    );
    _fontCtrl = TextEditingController(text: widget.settings.fontName);
    _refreshFilters();
  }

  @override
  void didUpdateWidget(covariant DanmakuEmbeddedPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mediaTitle != widget.mediaTitle) {
      final cleaned = DanmakuMatcher.cleanMediaTitle(widget.mediaTitle);
      _searchCtrl.text = cleaned.isNotEmpty ? cleaned : widget.mediaTitle;
      _animes = const [];
      _selectedAnime = null;
      _episodes = const [];
    }
    if (oldWidget.statusNote != widget.statusNote && !_busy) {
      _note = widget.statusNote;
      _isErrorNote = false;
    }
    if (oldWidget.settings.fontName != widget.settings.fontName &&
        _fontCtrl.text != widget.settings.fontName) {
      _fontCtrl.text = widget.settings.fontName;
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _fontCtrl.dispose();
    _filterCtrl.dispose();
    _importFilterCtrl.dispose();
    super.dispose();
  }

  void _refreshFilters() {
    if (!widget.danmakuService.storage.isInitialized) return;
    setState(() {
      _filters = widget.danmakuService.storage.getDanmakuFilters();
    });
  }

  Future<void> _searchAnimes() async {
    final kw = _searchCtrl.text.trim();
    if (kw.isEmpty) return;
    setState(() {
      _busy = true;
      _note = '';
      _isErrorNote = false;
      _selectedAnime = null;
      _episodes = const [];
    });
    try {
      final list = await widget.danmakuService.searchAnime(
        kw,
        settingsOverride: widget.settings,
      );
      if (!mounted) return;
      setState(() {
        _animes = list;
        _busy = false;
        if (list.isEmpty) {
          _note = '未搜索到相关番剧，请尝试更简短的关键词';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _note = DanmakuService.formatError(e);
        _isErrorNote = true;
      });
    }
  }

  Future<void> _runAutoMatch() async {
    setState(() {
      _busy = true;
      _note = '正在自动匹配弹幕...';
      _isErrorNote = false;
    });
    final outcome = await widget.danmakuService.autoMatchAndLoad(
      title: widget.mediaTitle,
      fileName: widget.fileName,
      year: widget.year,
      episodeIndex: widget.episodeIndex,
      episodeNumber: widget.episodeNumber,
      seasonNumber: widget.seasonNumber,
      totalFiles: widget.totalFiles,
      mediaKey: widget.mediaKey,
      durationHintSec: widget.durationSec,
      sourceDanmakuUrl: widget.sourceDanmakuUrl,
      sourceDanmakuLabel: widget.sourceDanmakuLabel,
      preferShortDramaSource: widget.preferShortDramaSource,
      settingsOverride: widget.settings,
    );
    if (!mounted) return;
    if (outcome.kind == DanmakuAutoMatchKind.loaded && outcome.loaded != null) {
      final loaded = outcome.loaded!;
      setState(() {
        _busy = false;
        _animes = outcome.animes;
        _selectedAnime = outcome.selectedAnime;
        _episodes = outcome.episodes;
        _note = '已加载 ${loaded.info.renderedCount} 条弹幕';
        _isErrorNote = false;
      });
      widget.onDanmakuLoaded(loaded);
    } else if (outcome.kind == DanmakuAutoMatchKind.candidates) {
      setState(() {
        _busy = false;
        _animes = outcome.animes;
        _selectedAnime = outcome.selectedAnime;
        _episodes = outcome.episodes;
        _note = outcome.message;
        _isErrorNote = false;
      });
    } else {
      setState(() {
        _busy = false;
        _note = outcome.message.isNotEmpty ? outcome.message : '未自动匹配到弹幕';
        _isErrorNote = true;
      });
    }
  }

  Future<void> _selectAnime(DanmakuAnime anime) async {
    setState(() {
      _busy = true;
      _selectedAnime = anime;
      _episodes = const [];
      _note = '';
      _isErrorNote = false;
    });
    try {
      final resp = await widget.danmakuService.getEpisodes(anime.animeId);
      if (!mounted) return;
      setState(() {
        _episodes = resp.episodes;
        _busy = false;
        if (resp.episodes.isEmpty) {
          _note = '该条目下暂无分集弹幕';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _note = DanmakuService.formatError(e);
        _isErrorNote = true;
      });
    }
  }

  Future<void> _loadEpisode({
    required int episodeId,
    int? animeId,
    required String animeTitle,
    required String episodeTitle,
    bool forceRefresh = false,
  }) async {
    setState(() {
      _busy = true;
      _note = '正在加载弹幕...';
      _isErrorNote = false;
    });
    try {
      final res = await widget.danmakuService.loadEpisode(
        episodeId: episodeId,
        animeId: animeId,
        animeTitle: animeTitle,
        episodeTitle: episodeTitle,
        forceRefresh: forceRefresh,
        mediaKey: widget.mediaKey,
        durationHintSec: widget.durationSec,
        settingsOverride: widget.settings,
      );
      if (!mounted) return;
      setState(() {
        _busy = false;
        _note = '已加载 ${res.info.renderedCount} 条弹幕';
        _isErrorNote = false;
      });
      widget.onDanmakuLoaded(res);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _note = DanmakuService.formatError(e);
        _isErrorNote = true;
      });
    }
  }

  Future<void> _showImportXmlDialog() async {
    final pathCtrl = TextEditingController();
    final rawCtrl = TextEditingController();
    final titleCtrl = TextEditingController();

    final submitted = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('导入本地 XML 弹幕'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: pathCtrl,
                  decoration: const InputDecoration(
                    labelText: '本地 XML 文件路径（可选）',
                    hintText: '/path/to/danmaku.xml',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: rawCtrl,
                  maxLines: 5,
                  decoration: const InputDecoration(
                    labelText: '或直接粘贴 XML 内容',
                    hintText: '<i><d p="12.5,1,25,16777215,...">弹幕内容</d></i>',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: titleCtrl,
                  decoration: const InputDecoration(
                    labelText: '标题备注（可选）',
                    hintText: '留空自动使用文件名',
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('导入并加载'),
          ),
        ],
      ),
    );

    if (submitted == true && mounted) {
      setState(() {
        _busy = true;
        _note = '正在解析 XML 弹幕...';
        _isErrorNote = false;
      });
      try {
        final res = await widget.danmakuService.importLocalXml(
          filePath: pathCtrl.text.trim().isNotEmpty ? pathCtrl.text.trim() : null,
          rawXml: rawCtrl.text.trim().isNotEmpty ? rawCtrl.text.trim() : null,
          title: titleCtrl.text.trim().isNotEmpty ? titleCtrl.text.trim() : null,
          durationHintSec: widget.durationSec,
        );
        if (!mounted) return;
        setState(() {
          _busy = false;
          _note = '已导入 ${res.info.renderedCount} 条本地 XML 弹幕';
          _isErrorNote = false;
        });
        widget.onDanmakuLoaded(res);
      } catch (e) {
        if (!mounted) return;
        setState(() {
          _busy = false;
          _note = DanmakuService.formatError(e);
          _isErrorNote = true;
        });
      }
    }

    pathCtrl.dispose();
    rawCtrl.dispose();
    titleCtrl.dispose();
  }

  Future<void> _addFilter() async {
    final pat = _filterCtrl.text.trim();
    if (pat.isEmpty) return;
    try {
      await widget.danmakuService.storage.addDanmakuFilter(
        pattern: pat,
        isRegex: _newFilterIsRegex,
      );
      _filterCtrl.clear();
      _refreshFilters();
      await widget.onFiltersUpdated();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _note = e.toString().replaceFirst('FormatException: ', '');
        _isErrorNote = true;
      });
    }
  }

  Future<void> _importFilters({required bool replace}) async {
    final parsed = DanmakuService.parseImportedFilterRules(
      _importFilterCtrl.text,
    );
    if (parsed.isEmpty) {
      setState(() {
        _note = '未识别到有效屏蔽规则';
        _isErrorNote = true;
      });
      return;
    }
    final count = await widget.danmakuService.storage.importDanmakuFilters(
      parsed,
      replace: replace,
    );
    _importFilterCtrl.clear();
    setState(() {
      _showImportBox = false;
      _note = '已${replace ? '覆盖' : '增量'}导入 $count 条屏蔽规则';
      _isErrorNote = false;
    });
    _refreshFilters();
    await widget.onFiltersUpdated();
  }

  Future<void> _exportFilters() async {
    final jsonStr = DanmakuService.exportFilterRulesJson(_filters);
    await Clipboard.setData(ClipboardData(text: jsonStr));
    if (!mounted) return;
    setState(() {
      _note = '已复制 ${_filters.length} 条屏蔽规则 JSON 到剪贴板';
      _isErrorNote = false;
    });
  }

  static String _speedLabel(double durationSec) {
    if (durationSec <= 7.5) return '快';
    if (durationSec <= 10.5) return '较快';
    if (durationSec <= 13.5) return '适中';
    if (durationSec <= 16.5) return '较慢';
    return '慢';
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final info = widget.loadedInfo;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Compact Status Banner
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: p.surfaceElevated,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: p.hairline),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (_busy || widget.isMatching) ...[
                          SizedBox(
                            width: 12,
                            height: 12,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: p.red,
                            ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        Expanded(
                          child: Text(
                            info != null
                                ? '${DanmakuMatcher.stripDanmakuSource(info.animeTitle)} · ${DanmakuMatcher.stripDanmakuSource(info.episodeTitle)}'
                                : (_busy || widget.isMatching
                                    ? '正在匹配弹幕...'
                                    : '尚未加载弹幕'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: p.textPrimary,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    if (info != null)
                      Text(
                        '有效 ${widget.renderedCount} · 原始 ${info.totalCount}${info.fromCache ? ' · 缓存' : ''}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: p.textSecondary,
                          fontSize: 11,
                        ),
                      )
                    else if (_note.isNotEmpty)
                      Text(
                        _note,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: _isErrorNote ? p.red : p.textSecondary,
                          fontSize: 11,
                        ),
                      ),
                  ],
                ),
              ),
              if (info != null &&
                  widget.danmakuService.canForceRefreshEpisode(info.episodeId))
                IconButton(
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                  onPressed: _busy
                      ? null
                      : () => _loadEpisode(
                            episodeId: info.episodeId,
                            animeId: info.animeId,
                            animeTitle: info.animeTitle,
                            episodeTitle: info.episodeTitle,
                            forceRefresh: true,
                          ),
                  icon: Icon(
                    Icons.refresh_rounded,
                    size: 16,
                    color: p.textSecondary,
                  ),
                  tooltip: '强制刷新弹幕',
                ),
              const SizedBox(width: 4),
              _MiniChip(
                label: info == null
                    ? '匹配'
                    : (widget.visible ? '已开' : '已关'),
                selected: info != null && widget.visible,
                onTap: () {
                  if (info == null) {
                    unawaited(_runAutoMatch());
                  } else {
                    widget.onToggleVisible();
                  }
                },
              ),
            ],
          ),
        ),
        if (info != null && _note.isNotEmpty) ...[
          const SizedBox(height: 5),
          Text(
            _note,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: _isErrorNote ? p.red : p.textSecondary,
              fontSize: 11,
            ),
          ),
        ],
        const SizedBox(height: 8),

        // Sub-Tabs: 匹配 | 样式 | 设置 | 屏蔽
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            _MiniChip(
              key: const ValueKey('danmaku_subtab_match'),
              label: '匹配',
              selected: _subTab == 0,
              onTap: () => setState(() => _subTab = 0),
            ),
            _MiniChip(
              key: const ValueKey('danmaku_subtab_style'),
              label: '样式',
              selected: _subTab == 1,
              onTap: () => setState(() => _subTab = 1),
            ),
            _MiniChip(
              key: const ValueKey('danmaku_subtab_engine'),
              label: '源/设置',
              selected: _subTab == 2,
              onTap: () => setState(() => _subTab = 2),
            ),
            _MiniChip(
              key: const ValueKey('danmaku_subtab_filter'),
              label: _filters.isEmpty ? '屏蔽' : '屏蔽 (${_filters.length})',
              selected: _subTab == 3,
              onTap: () => setState(() => _subTab = 3),
            ),
          ],
        ),
        const SizedBox(height: 10),

        Expanded(
          child: switch (_subTab) {
            1 => _buildStyleSubTab(p),
            2 => SingleChildScrollView(
                padding: const EdgeInsets.only(bottom: 12),
                child: _DanmakuEngineConfigSection(
                  settings: widget.settings,
                  danmakuService: widget.danmakuService,
                  compact: true,
                  onChanged: widget.onSettingsChanged,
                ),
              ),
            3 => _buildFiltersSubTab(p),
            _ => _buildMatchSubTab(p),
          },
        ),
      ],
    );
  }

  Widget _buildMatchSubTab(KineoPalette p) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _searchCtrl,
                style: TextStyle(color: p.textPrimary, fontSize: 12.5),
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: '搜索弹幕库剧名...',
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                ),
                onSubmitted: (_) => _searchAnimes(),
              ),
            ),
            const SizedBox(width: 6),
            FilledButton(
              onPressed: _busy ? null : _searchAnimes,
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                minimumSize: const Size(0, 34),
              ),
              child: const Text('搜', style: TextStyle(fontSize: 12)),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _busy ? null : _runAutoMatch,
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  minimumSize: const Size(0, 30),
                ),
                icon: const Icon(Icons.auto_awesome_rounded, size: 13),
                label: const Text('自动匹配', style: TextStyle(fontSize: 11.5)),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _busy ? null : _showImportXmlDialog,
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  minimumSize: const Size(0, 30),
                ),
                icon: const Icon(Icons.upload_file_rounded, size: 13),
                label: const Text('导入 XML', style: TextStyle(fontSize: 11.5)),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (_selectedAnime != null) ...[
          Row(
            children: [
              InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: () => setState(() {
                  _selectedAnime = null;
                  _episodes = const [];
                }),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.arrow_back_rounded, size: 14, color: p.red),
                      const SizedBox(width: 2),
                      Text(
                        '返回',
                        style: TextStyle(
                          color: p.red,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  DanmakuMatcher.stripDanmakuSource(_selectedAnime!.animeTitle),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Expanded(
            child: RepaintBoundary(
              child: ListView.builder(
                itemCount: _episodes.length,
                itemBuilder: (_, idx) {
                  final ep = _episodes[idx];
                  final isCurrent = widget.loadedInfo?.episodeId == ep.episodeId;
                  return Padding(
                    key: ValueKey<int>(ep.episodeId),
                    padding: const EdgeInsets.only(bottom: 5),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: _busy
                          ? null
                          : () => _loadEpisode(
                                episodeId: ep.episodeId,
                                animeId: _selectedAnime!.animeId,
                                animeTitle: _selectedAnime!.animeTitle,
                                episodeTitle: ep.episodeTitle,
                              ),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: isCurrent
                              ? p.red.withValues(alpha: p.isDark ? 0.22 : 0.12)
                              : p.surfaceElevated,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: isCurrent ? p.red : p.hairline,
                          ),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                DanmakuMatcher.stripDanmakuSource(
                                  ep.episodeTitle,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: isCurrent
                                      ? (p.isDark ? Colors.white : p.red)
                                      : p.textPrimary,
                                  fontSize: 12,
                                  fontWeight: isCurrent
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                ),
                              ),
                            ),
                            if (isCurrent)
                              Icon(Icons.check_rounded, color: p.red, size: 15),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ] else
          Expanded(
            child: _animes.isEmpty
                ? Center(
                    child: Text(
                      '输入剧名搜索弹幕库，或点击「自动匹配」/「导入 XML」',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: p.textMuted,
                        fontSize: 12,
                        height: 1.5,
                      ),
                    ),
                  )
                : RepaintBoundary(
                    child: ListView.builder(
                      itemCount: _animes.length,
                      itemBuilder: (_, idx) {
                        final anime = _animes[idx];
                        return Padding(
                          key: ValueKey<int>(anime.animeId),
                          padding: const EdgeInsets.only(bottom: 6),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(8),
                            onTap: _busy ? null : () => _selectAnime(anime),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: p.surfaceElevated,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: p.hairline),
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          DanmakuMatcher.stripDanmakuSource(
                                            anime.animeTitle,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: p.textPrimary,
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Wrap(
                                          spacing: 6,
                                          children: [
                                            if (anime
                                                .typeDescription.isNotEmpty)
                                              Text(
                                                anime.typeDescription,
                                                style: TextStyle(
                                                  color: p.gold,
                                                  fontSize: 10.5,
                                                ),
                                              ),
                                            if (anime.episodeCount > 0)
                                              Text(
                                                '${anime.episodeCount}集',
                                                style: TextStyle(
                                                  color: p.textSecondary,
                                                  fontSize: 10.5,
                                                ),
                                              ),
                                            if (anime.source.isNotEmpty)
                                              Text(
                                                anime.source,
                                                style: TextStyle(
                                                  color: p.textMuted,
                                                  fontSize: 10.5,
                                                ),
                                              ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                  Icon(
                                    Icons.chevron_right_rounded,
                                    size: 17,
                                    color: p.textMuted,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
          ),
      ],
    );
  }

  Widget _buildStyleSubTab(KineoPalette p) {
    final s = widget.settings;
    final invertedSpeed = (26.0 - s.durationSec).clamp(6.0, 20.0);

    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                '显示样式与偏移',
                style: TextStyle(
                  color: p.textPrimary,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Spacer(),
              InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: () {
                  final reset = s.resetPlaybackStyle();
                  _fontCtrl.text = reset.fontName;
                  widget.onSettingsChanged(reset);
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: Text(
                    '重置默认',
                    style: TextStyle(
                      color: p.red,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),

          // Font size
          _SliderHeader(
            label: '字号',
            valueText: '${s.fontSize.round()}px',
            presets: [
              for (final preset in const [
                ('小', 28.0),
                ('中', 38.0),
                ('大', 48.0),
              ])
                _MiniChip(
                  label: preset.$1,
                  selected: (s.fontSize - preset.$2).abs() < 1,
                  onTap: () =>
                      widget.onSettingsChanged(s.copyWith(fontSize: preset.$2)),
                ),
            ],
          ),
          Slider(
            value: s.fontSize.clamp(22.0, 72.0),
            min: 22.0,
            max: 72.0,
            divisions: 25,
            onChanged: (v) => widget.onSettingsChanged(
              s.copyWith(fontSize: (v / 2).round() * 2.0),
            ),
          ),

          // Speed
          _SliderHeader(
            label: '速度',
            valueText: _speedLabel(s.durationSec),
            presets: [
              for (final preset in const [
                ('慢', 16.0),
                ('中', 12.0),
                ('快', 6.5),
              ])
                _MiniChip(
                  label: preset.$1,
                  selected: (s.durationSec - preset.$2).abs() < 0.3,
                  onTap: () => widget.onSettingsChanged(
                    s.copyWith(durationSec: preset.$2),
                  ),
                ),
            ],
          ),
          Slider(
            value: invertedSpeed,
            min: 6.0,
            max: 20.0,
            divisions: 28,
            onChanged: (v) {
              final dur = ((26.0 - v) * 2).round() / 2.0;
              widget.onSettingsChanged(
                s.copyWith(durationSec: dur.clamp(6.0, 20.0)),
              );
            },
          ),

          // Display Position
          Row(
            children: [
              Text(
                '位置',
                style: TextStyle(
                  color: p.textSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              for (final opt in const [
                ('top', '上方'),
                ('middle', '居中'),
                ('bottom', '下方'),
              ]) ...[
                const SizedBox(width: 5),
                _MiniChip(
                  label: opt.$2,
                  selected: s.displayPosition == opt.$1,
                  onTap: () => widget.onSettingsChanged(
                    s.copyWith(displayPosition: opt.$1),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),

          // Display Area
          _SliderHeader(
            label: '区域',
            valueText: '${(s.displayArea * 100).round()}%',
            presets: [
              for (final preset in const [
                ('1/4', 0.25),
                ('半屏', 0.5),
                ('全屏', 1.0),
              ])
                _MiniChip(
                  label: preset.$1,
                  selected: (s.displayArea - preset.$2).abs() < 0.03,
                  onTap: () => widget.onSettingsChanged(
                    s.copyWith(displayArea: preset.$2),
                  ),
                ),
            ],
          ),
          Slider(
            value: s.displayArea.clamp(0.2, 1.0),
            min: 0.2,
            max: 1.0,
            divisions: 16,
            onChanged: (v) => widget.onSettingsChanged(
              s.copyWith(displayArea: (v * 20).round() / 20.0),
            ),
          ),

          // Opacity
          _SliderHeader(
            label: '不透明度',
            valueText: '${(s.opacity * 100).round()}%',
          ),
          Slider(
            value: s.opacity.clamp(0.1, 1.0),
            min: 0.1,
            max: 1.0,
            divisions: 18,
            onChanged: (v) => widget.onSettingsChanged(
              s.copyWith(opacity: (v * 20).round() / 20.0),
            ),
          ),

          // Outline + Bold
          _SliderHeader(
            label: '描边',
            valueText: s.outline.toStringAsFixed(1),
            presets: [
              _MiniChip(
                label: '粗体',
                selected: s.bold,
                onTap: () =>
                    widget.onSettingsChanged(s.copyWith(bold: !s.bold)),
              ),
            ],
          ),
          Slider(
            value: s.outline.clamp(0.0, 4.0),
            min: 0.0,
            max: 4.0,
            divisions: 20,
            onChanged: (v) => widget.onSettingsChanged(
              s.copyWith(outline: (v * 5).round() / 5.0),
            ),
          ),

          // Time Shift
          Row(
            children: [
              Text(
                '时间偏移',
                style: TextStyle(
                  color: p.textSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${s.timeShiftSec >= 0 ? '+' : ''}${s.timeShiftSec.toStringAsFixed(1)}s',
                style: TextStyle(
                  color: p.red,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 5,
            runSpacing: 5,
            children: [
              for (final delta in const [-5.0, -1.0, -0.5, 0.0, 0.5, 1.0, 5.0])
                _MiniChip(
                  label: delta == 0
                      ? '0'
                      : '${delta > 0 ? '+' : ''}${delta % 1 == 0 ? delta.toInt() : delta}s',
                  selected: delta == 0 && s.timeShiftSec.abs() < 0.05,
                  onTap: () {
                    final nextShift = delta == 0
                        ? 0.0
                        : ((s.timeShiftSec + delta) * 10).round() / 10.0;
                    widget.onSettingsChanged(
                      s.copyWith(timeShiftSec: nextShift),
                    );
                  },
                ),
            ],
          ),
          const SizedBox(height: 10),

          // Type Filters
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              _MiniChip(
                label: '屏蔽滚动',
                selected: s.blockScroll,
                onTap: () => widget.onSettingsChanged(
                  s.copyWith(blockScroll: !s.blockScroll),
                ),
              ),
              _MiniChip(
                label: '屏蔽顶部',
                selected: s.blockTop,
                onTap: () => widget.onSettingsChanged(
                  s.copyWith(blockTop: !s.blockTop),
                ),
              ),
              _MiniChip(
                label: '屏蔽底部',
                selected: s.blockBottom,
                onTap: () => widget.onSettingsChanged(
                  s.copyWith(blockBottom: !s.blockBottom),
                ),
              ),
              _MiniChip(
                label: '仅留白色',
                selected: s.blockColor,
                onTap: () => widget.onSettingsChanged(
                  s.copyWith(blockColor: !s.blockColor),
                ),
              ),
              _MiniChip(
                label: '繁转简',
                selected: s.traditionalToSimplified,
                onTap: () => widget.onSettingsChanged(
                  s.copyWith(
                    traditionalToSimplified: !s.traditionalToSimplified,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),

          // Font Name
          TextField(
            controller: _fontCtrl,
            style: TextStyle(color: p.textPrimary, fontSize: 12),
            decoration: const InputDecoration(
              isDense: true,
              labelText: '自定义字体名称',
              hintText: '留空使用系统字体',
              contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            ),
            onSubmitted: (v) =>
                widget.onSettingsChanged(s.copyWith(fontName: v.trim())),
          ),
        ],
      ),
    );
  }

  Widget _buildFiltersSubTab(KineoPalette p) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _filterCtrl,
                style: TextStyle(color: p.textPrimary, fontSize: 12),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: _newFilterIsRegex ? '正则表达式...' : '屏蔽关键词...',
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                ),
                onSubmitted: (_) => _addFilter(),
              ),
            ),
            const SizedBox(width: 5),
            _MiniChip(
              label: '正则',
              selected: _newFilterIsRegex,
              onTap: () =>
                  setState(() => _newFilterIsRegex = !_newFilterIsRegex),
            ),
            const SizedBox(width: 5),
            FilledButton(
              onPressed: _addFilter,
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                minimumSize: const Size(0, 32),
              ),
              child: const Text('加', style: TextStyle(fontSize: 12)),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 5,
          children: [
            _MiniChip(
              label: '导入',
              selected: _showImportBox,
              onTap: () => setState(() => _showImportBox = !_showImportBox),
            ),
            if (_filters.isNotEmpty) ...[
              _MiniChip(
                label: '导出',
                selected: false,
                onTap: () => unawaited(_exportFilters()),
              ),
              _MiniChip(
                label: '清空',
                selected: false,
                onTap: () async {
                  await widget.danmakuService.storage.clearDanmakuFilters();
                  _refreshFilters();
                  await widget.onFiltersUpdated();
                },
              ),
            ],
          ],
        ),
        if (_showImportBox) ...[
          const SizedBox(height: 6),
          TextField(
            controller: _importFilterCtrl,
            maxLines: 3,
            style: TextStyle(color: p.textPrimary, fontSize: 11.5),
            decoration: const InputDecoration(
              isDense: true,
              hintText: '粘贴 JSON 数组或每行一条规则',
            ),
          ),
          const SizedBox(height: 5),
          Row(
            children: [
              FilledButton(
                onPressed: () => _importFilters(replace: false),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  minimumSize: const Size(0, 28),
                ),
                child: const Text('增量导入', style: TextStyle(fontSize: 11)),
              ),
              const SizedBox(width: 6),
              OutlinedButton(
                onPressed: () => _importFilters(replace: true),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  minimumSize: const Size(0, 28),
                ),
                child: const Text('覆盖导入', style: TextStyle(fontSize: 11)),
              ),
            ],
          ),
        ],
        const SizedBox(height: 8),
        Expanded(
          child: _filters.isEmpty
              ? Center(
                  child: Text(
                    '暂无弹幕屏蔽规则',
                    style: TextStyle(color: p.textMuted, fontSize: 12),
                  ),
                )
              : RepaintBoundary(
                  child: ListView.builder(
                    itemCount: _filters.length,
                    itemBuilder: (_, idx) {
                      final rule = _filters[idx];
                      return Padding(
                        key: ValueKey<int>(rule.id),
                        padding: const EdgeInsets.only(bottom: 5),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: p.surfaceElevated,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: p.hairline),
                          ),
                          child: Row(
                            children: [
                              Transform.scale(
                                scale: 0.78,
                                child: Switch(
                                  value: rule.enabled,
                                  materialTapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  onChanged: (v) async {
                                    await widget.danmakuService.storage
                                        .toggleDanmakuFilter(rule.id, v);
                                    _refreshFilters();
                                    await widget.onFiltersUpdated();
                                  },
                                ),
                              ),
                              if (rule.isRegex)
                                Container(
                                  margin: const EdgeInsets.only(right: 4),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: p.gold.withValues(alpha: 0.16),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    '正则',
                                    style: TextStyle(
                                      color: p.gold,
                                      fontSize: 9.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              Expanded(
                                child: Text(
                                  rule.pattern,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: rule.enabled
                                        ? p.textPrimary
                                        : p.textMuted,
                                    fontSize: 12,
                                    decoration: rule.enabled
                                        ? null
                                        : TextDecoration.lineThrough,
                                  ),
                                ),
                              ),
                              IconButton(
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(
                                  minWidth: 26,
                                  minHeight: 26,
                                ),
                                onPressed: () async {
                                  await widget.danmakuService.storage
                                      .deleteDanmakuFilter(rule.id);
                                  _refreshFilters();
                                  await widget.onFiltersUpdated();
                                },
                                icon: Icon(
                                  Icons.delete_outline_rounded,
                                  size: 16,
                                  color: p.textMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }
}

class _DanmakuEngineConfigSection extends StatefulWidget {
  const _DanmakuEngineConfigSection({
    required this.settings,
    required this.onChanged,
    this.danmakuService,
    this.compact = false,
  });

  final DanmakuSettings settings;
  final DanmakuService? danmakuService;
  final ValueChanged<DanmakuSettings> onChanged;
  final bool compact;

  @override
  State<_DanmakuEngineConfigSection> createState() =>
      _DanmakuEngineConfigSectionState();
}

class _DanmakuEngineConfigSectionState
    extends State<_DanmakuEngineConfigSection> {
  late final TextEditingController _biliCookieCtrl;
  late final TextEditingController _doubanCookieCtrl;
  late final TextEditingController _ddpUserCtrl;
  late final TextEditingController _ddpPassCtrl;

  bool _showCredentials = false;
  bool _clearingCache = false;
  String _cacheNotice = '';
  DanmakuCacheStats _cacheStats =
      const DanmakuCacheStats(count: 0, totalBytes: 0);

  @override
  void initState() {
    super.initState();
    _biliCookieCtrl = TextEditingController(text: widget.settings.bilibiliCookie);
    _doubanCookieCtrl = TextEditingController(text: widget.settings.doubanCookie);
    _ddpUserCtrl = TextEditingController(text: widget.settings.dandanplayAccount);
    _ddpPassCtrl =
        TextEditingController(text: widget.settings.dandanplayPassword);
    _showCredentials = widget.settings.hasCredentials;
    unawaited(_loadCacheStats());
  }

  @override
  void didUpdateWidget(covariant _DanmakuEngineConfigSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.settings.bilibiliCookie != widget.settings.bilibiliCookie &&
        _biliCookieCtrl.text != widget.settings.bilibiliCookie) {
      _biliCookieCtrl.text = widget.settings.bilibiliCookie;
    }
    if (oldWidget.settings.doubanCookie != widget.settings.doubanCookie &&
        _doubanCookieCtrl.text != widget.settings.doubanCookie) {
      _doubanCookieCtrl.text = widget.settings.doubanCookie;
    }
    if (oldWidget.settings.dandanplayAccount !=
            widget.settings.dandanplayAccount &&
        _ddpUserCtrl.text != widget.settings.dandanplayAccount) {
      _ddpUserCtrl.text = widget.settings.dandanplayAccount;
    }
    if (oldWidget.settings.dandanplayPassword !=
            widget.settings.dandanplayPassword &&
        _ddpPassCtrl.text != widget.settings.dandanplayPassword) {
      _ddpPassCtrl.text = widget.settings.dandanplayPassword;
    }
  }

  @override
  void dispose() {
    _biliCookieCtrl.dispose();
    _doubanCookieCtrl.dispose();
    _ddpUserCtrl.dispose();
    _ddpPassCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadCacheStats() async {
    final storage = widget.danmakuService?.storage;
    if (storage == null || !storage.isInitialized) return;
    final stats = await storage.getDanmakuCacheStats();
    if (!mounted) return;
    setState(() => _cacheStats = stats);
  }

  Future<void> _clearCache() async {
    final svc = widget.danmakuService;
    if (svc == null || _clearingCache) return;
    setState(() {
      _clearingCache = true;
      _cacheNotice = '';
    });
    try {
      final removed = svc.storage.isInitialized
          ? await svc.storage.clearDanmakuCache(expiredOnly: false)
          : 0;
      svc.clearMemoryCache();
      final stats = svc.storage.isInitialized
          ? await svc.storage.getDanmakuCacheStats()
          : const DanmakuCacheStats(count: 0, totalBytes: 0);
      if (!mounted) return;
      setState(() {
        _cacheStats = stats;
        _clearingCache = false;
        _cacheNotice = removed > 0 ? '已清空 $removed 集缓存' : '本地缓存已为空';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _clearingCache = false);
    }
  }

  void _toggleSource(String key) {
    final current = List<String>.from(widget.settings.sourceOrder);
    if (current.contains(key)) {
      if (current.length <= 1) return; // Always keep at least 1 active source
      current.remove(key);
    } else {
      current.add(key);
    }
    widget.onChanged(widget.settings.copyWith(sourceOrder: current));
  }

  void _applyPreset(List<String> preset) {
    widget.onChanged(widget.settings.copyWith(sourceOrder: List<String>.from(preset)));
  }

  void _saveCredentials() {
    widget.onChanged(
      widget.settings.copyWith(
        bilibiliCookie: _biliCookieCtrl.text.trim(),
        doubanCookie: _doubanCookieCtrl.text.trim(),
        dandanplayAccount: _ddpUserCtrl.text.trim(),
        dandanplayPassword: _ddpPassCtrl.text,
      ),
    );
    setState(() => _cacheNotice = '平台凭证已保存');
  }

  static const _presets = <({String label, List<String> keys})>[
    (
      label: '推荐综合',
      keys: defaultDanmakuSourceOrder,
    ),
    (
      label: '国内官源',
      keys: ['tencent', 'iqiyi', 'youku', 'imgo', 'bilibili'],
    ),
    (
      label: '短剧推荐',
      keys: ['hongguo', ...defaultDanmakuSourceOrder],
    ),
    (
      label: '动漫专享',
      keys: ['bilibili', 'dandan', 'bahamut', 'animeko', 'lanerc', '5dm'],
    ),
  ];

  static const _categories = <({String id, String title})>[
    (id: 'aggregator', title: '聚合发现'),
    (id: 'domestic', title: '国内官源'),
    (id: 'overseas', title: '海外 / 港台'),
    (id: 'anime', title: '动漫番剧'),
  ];

  static final List<String> _allSourceKeys = List<String>.unmodifiable(
    allBuiltInDanmakuSources.map((s) => s.key),
  );

  static final Map<String, List<BuiltInDanmakuSourceInfo>> _sourcesByCategory =
      {
        for (final cat in _categories)
          cat.id: List<BuiltInDanmakuSourceInfo>.unmodifiable(
            allBuiltInDanmakuSources.where((s) => s.category == cat.id),
          ),
      };

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final dm = widget.settings;
    final activeSet = dm.sourceOrder.toSet();
    final fontSize = widget.compact ? 12.0 : 12.5;

    Widget switchRow({
      required Key key,
      required String label,
      required bool value,
      required ValueChanged<bool> onToggle,
    }) {
      return InkWell(
        key: key,
        onTap: () => onToggle(!value),
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(color: p.textPrimary, fontSize: fontSize),
                ),
              ),
              SizedBox(
                height: 28,
                child: Switch(
                  value: value,
                  onChanged: onToggle,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 1. Core Danmaku Preferences (relocated from SettingsPage)
        Text(
          '弹幕偏好',
          style: TextStyle(
            color: p.textSecondary,
            fontSize: fontSize,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 4),
        switchRow(
          key: const ValueKey('danmaku_cfg_enabled'),
          label: '启用弹幕系统',
          value: dm.enabled,
          onToggle: (v) => widget.onChanged(dm.copyWith(enabled: v)),
        ),
        switchRow(
          key: const ValueKey('danmaku_cfg_automatch'),
          label: '自动匹配弹幕',
          value: dm.autoMatch,
          onToggle: (v) => widget.onChanged(dm.copyWith(autoMatch: v)),
        ),
        switchRow(
          key: const ValueKey('danmaku_cfg_autoload'),
          label: '开播时默认自动加载弹幕',
          value: dm.defaultAutoLoad,
          onToggle: (v) => widget.onChanged(dm.copyWith(defaultAutoLoad: v)),
        ),
        switchRow(
          key: const ValueKey('danmaku_cfg_heatmap'),
          label: '启用弹幕密度热力图',
          value: dm.heatmapEnabled,
          onToggle: (v) => widget.onChanged(dm.copyWith(heatmapEnabled: v)),
        ),
        switchRow(
          key: const ValueKey('danmaku_cfg_t2s'),
          label: '弹幕繁体转简体',
          value: dm.traditionalToSimplified,
          onToggle: (v) =>
              widget.onChanged(dm.copyWith(traditionalToSimplified: v)),
        ),
        switchRow(
          key: const ValueKey('danmaku_cfg_preload'),
          label: '后台预加载下一集弹幕',
          value: dm.preloadNext,
          onToggle: (v) => widget.onChanged(dm.copyWith(preloadNext: v)),
        ),
        const SizedBox(height: 10),

        // 2. Max Count Per Episode
        Row(
          children: [
            Text(
              '单集弹幕上限',
              style: TextStyle(
                color: p.textSecondary,
                fontSize: fontSize,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '${dm.maxCount} 条',
              style: TextStyle(
                color: p.textPrimary,
                fontSize: fontSize,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final cap in const [2000, 4000, 6000, 10000, 20000])
              _MiniChip(
                key: ValueKey('danmaku_cfg_cap_$cap'),
                label: '$cap',
                selected: dm.maxCount == cap,
                onTap: () => widget.onChanged(dm.copyWith(maxCount: cap)),
              ),
          ],
        ),
        const SizedBox(height: 14),

        // 3. Built-in Native Danmaku Sources (all 23 danmu_api sources + fallback)
        Row(
          children: [
            Text(
              '内置弹幕源',
              style: TextStyle(
                color: p.textSecondary,
                fontSize: fontSize,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '已启用 ${activeSet.length} / ${allBuiltInDanmakuSources.length}',
              style: TextStyle(
                color: p.red,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final preset in _presets)
              _MiniChip(
                label: preset.label,
                selected: dm.sourceOrder.length == preset.keys.length &&
                    preset.keys.every(activeSet.contains),
                onTap: () => _applyPreset(preset.keys),
              ),
            _MiniChip(
              key: const ValueKey('danmaku_cfg_preset_all'),
              label: '全部开启',
              selected: activeSet.length == allBuiltInDanmakuSources.length,
              onTap: () => _applyPreset(_allSourceKeys),
            ),
          ],
        ),
        const SizedBox(height: 10),
        for (final cat in _categories) ...[
          Text(
            cat.title,
            style: TextStyle(
              color: p.textMuted,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final src
                  in _sourcesByCategory[cat.id] ??
                      const <BuiltInDanmakuSourceInfo>[])
                _MiniChip(
                  key: ValueKey('danmaku_src_${src.key}'),
                  label: src.name,
                  selected: activeSet.contains(src.key),
                  onTap: () => _toggleSource(src.key),
                ),
            ],
          ),
          const SizedBox(height: 8),
        ],
        switchRow(
          key: const ValueKey('danmaku_cfg_fallback'),
          label: '第三方链接解析兜底 (danmu.icu)',
          value: dm.enableThirdPartyFallback,
          onToggle: (v) =>
              widget.onChanged(dm.copyWith(enableThirdPartyFallback: v)),
        ),
        const SizedBox(height: 10),

        // 4. Optional Platform Cookies / DanDanPlay Account (collapsible)
        InkWell(
          key: const ValueKey('danmaku_cfg_creds_toggle'),
          onTap: () => setState(() => _showCredentials = !_showCredentials),
          borderRadius: BorderRadius.circular(8),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: p.surfaceElevated,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: p.hairline),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.vpn_key_outlined,
                  size: 15,
                  color: dm.hasCredentials ? p.red : p.textSecondary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    dm.hasCredentials
                        ? '平台 Cookie / 账号（已配置）'
                        : '平台 Cookie / 账号（可选）',
                    style: TextStyle(
                      color: p.textPrimary,
                      fontSize: fontSize,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Icon(
                  _showCredentials
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                  size: 18,
                  color: p.textSecondary,
                ),
              ],
            ),
          ),
        ),
        if (_showCredentials) ...[
          const SizedBox(height: 8),
          TextField(
            controller: _biliCookieCtrl,
            style: TextStyle(color: p.textPrimary, fontSize: 12),
            decoration: const InputDecoration(
              isDense: true,
              labelText: 'B站 Cookie（可选）',
              hintText: 'SESSDATA=...（提升 B 站弹幕完整性）',
              contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            ),
          ),
          const SizedBox(height: 6),
          TextField(
            controller: _doubanCookieCtrl,
            style: TextStyle(color: p.textPrimary, fontSize: 12),
            decoration: const InputDecoration(
              isDense: true,
              labelText: '豆瓣 Cookie（可选）',
              hintText: 'bid=...（降低豆瓣搜索限流）',
              contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _ddpUserCtrl,
                  style: TextStyle(color: p.textPrimary, fontSize: 12),
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: '弹弹play 账号',
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: TextField(
                  controller: _ddpPassCtrl,
                  obscureText: true,
                  style: TextStyle(color: p.textPrimary, fontSize: 12),
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: '弹弹play 密码',
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: _saveCredentials,
              style: FilledButton.styleFrom(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                minimumSize: const Size(0, 30),
              ),
              child: const Text('保存凭证', style: TextStyle(fontSize: 12)),
            ),
          ),
        ],
        const SizedBox(height: 12),

        // 5. Local Cache Management (relocated from SettingsPage)
        if (widget.danmakuService != null) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: p.surfaceElevated,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: p.hairline),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '本地缓存：${_cacheStats.count} 集 (${formatBytes(_cacheStats.totalBytes)})',
                        style: TextStyle(
                          color: p.textPrimary,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (_cacheNotice.isNotEmpty)
                        Text(
                          _cacheNotice,
                          style: TextStyle(color: p.red, fontSize: 11),
                        ),
                    ],
                  ),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('danmaku_cfg_clear_cache'),
                  onPressed: _clearingCache ? null : _clearCache,
                  style: OutlinedButton.styleFrom(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    minimumSize: const Size(0, 30),
                  ),
                  icon: const Icon(Icons.cleaning_services_outlined, size: 14),
                  label: Text(
                    _clearingCache ? '清理中...' : '清空缓存',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _SliderHeader extends StatelessWidget {
  const _SliderHeader({
    required this.label,
    required this.valueText,
    this.presets = const [],
  });

  final String label;
  final String valueText;
  final List<Widget> presets;

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    return Row(
      children: [
        Text(
          label,
          style: TextStyle(
            color: p.textSecondary,
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(width: 8),
        Text(
          valueText,
          style: TextStyle(
            color: p.textPrimary,
            fontSize: 12,
            fontWeight: FontWeight.w700,
          ),
        ),
        const Spacer(),
        for (var i = 0; i < presets.length; i++) ...[
          if (i > 0) const SizedBox(width: 5),
          presets[i],
        ],
      ],
    );
  }
}

class _MiniChip extends StatelessWidget {
  const _MiniChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? p.red : p.surfaceElevated,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? p.red : p.hairline,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? Colors.white : p.textPrimary,
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}
