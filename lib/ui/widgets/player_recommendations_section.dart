import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/metadata/media_meta_service.dart';
import '../../core/models/media_meta.dart';
import '../theme/kineo_theme.dart';
import 'poster_card.dart';

/// Multi-source smart related recommendations row (`融合` | `豆瓣` | `TMDB`)
/// displayed at the bottom of [PlayerPage], matching
/// `moontv-desktop/src/components/SmartRecommendations.tsx`.
class PlayerSmartRecommendations extends StatefulWidget {
  const PlayerSmartRecommendations({
    super.key,
    required this.metaService,
    required this.title,
    this.doubanId = '',
    this.tmdbId,
    this.mediaType = 'movie',
    this.year = '',
    this.waitForMeta = false,
    required this.onSelectRecommendation,
  });

  final MediaMetaService metaService;
  final String title;
  final String doubanId;
  final int? tmdbId;
  final String mediaType;
  final String year;
  final bool waitForMeta;
  final ValueChanged<SmartRecommendationItem> onSelectRecommendation;

  @override
  State<PlayerSmartRecommendations> createState() =>
      _PlayerSmartRecommendationsState();
}

class _PlayerSmartRecommendationsState
    extends State<PlayerSmartRecommendations> {
  final ScrollController _scrollCtrl = ScrollController();

  String _mode = 'mixed'; // 'mixed' | 'douban' | 'tmdb'
  bool _loading = false;
  bool _hasLoaded = false;
  List<SmartRecommendationItem> _items = const [];
  int _requestSeq = 0;

  @override
  void initState() {
    super.initState();
    if (!widget.waitForMeta) {
      unawaited(_load());
    }
  }

  @override
  void didUpdateWidget(covariant PlayerSmartRecommendations oldWidget) {
    super.didUpdateWidget(oldWidget);
    final identityChanged = oldWidget.title.trim() != widget.title.trim() ||
        oldWidget.doubanId.trim() != widget.doubanId.trim() ||
        oldWidget.tmdbId != widget.tmdbId;

    if (identityChanged && !widget.waitForMeta) {
      unawaited(_load());
    } else if (oldWidget.waitForMeta && !widget.waitForMeta && !_hasLoaded) {
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _scrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final cleanTitle = widget.title.trim();
    if (cleanTitle.isEmpty &&
        widget.doubanId.trim().isEmpty &&
        widget.tmdbId == null) {
      return;
    }

    final seq = ++_requestSeq;
    setState(() => _loading = true);
    try {
      final res = await widget.metaService.fetchSmartRecommendations(
        title: cleanTitle,
        doubanId: widget.doubanId.trim().isNotEmpty ? widget.doubanId : null,
        tmdbId: widget.tmdbId,
        mediaType: widget.mediaType,
        year: widget.year,
        mode: _mode,
      );
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        _loading = false;
        _hasLoaded = true;
        _items = res.items;
      });
    } catch (_) {
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        _loading = false;
        _hasLoaded = true;
        _items = const [];
      });
    }
  }

  void _scrollBy(double delta) {
    if (!_scrollCtrl.hasClients) return;
    final target = (_scrollCtrl.offset + delta).clamp(
      0.0,
      _scrollCtrl.position.maxScrollExtent,
    );
    unawaited(
      _scrollCtrl.animateTo(
        target,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final isWide = KineoBreakpoints.isWide(context);
    if (widget.title.trim().isEmpty &&
        widget.doubanId.trim().isEmpty &&
        widget.tmdbId == null) {
      return const SizedBox.shrink();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Header Row
        Row(
          children: [
            Container(
              width: 4,
              height: 18,
              decoration: BoxDecoration(
                color: p.red,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '相关推荐',
              style: TextStyle(
                color: p.textPrimary,
                fontSize: 17,
                fontWeight: FontWeight.w800,
              ),
            ),
            if (_loading) ...[
              const SizedBox(width: 10),
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: p.red,
                ),
              ),
            ],
            const Spacer(),
            if (isWide && _items.isNotEmpty) ...[
              IconButton(
                onPressed: () => _scrollBy(-460),
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  Icons.chevron_left_rounded,
                  size: 20,
                  color: p.textSecondary,
                ),
                tooltip: '向左滚动',
              ),
              IconButton(
                onPressed: () => _scrollBy(460),
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  Icons.chevron_right_rounded,
                  size: 20,
                  color: p.textSecondary,
                ),
                tooltip: '向右滚动',
              ),
              const SizedBox(width: 6),
            ],
            Container(
              padding: const EdgeInsets.all(2.5),
              decoration: BoxDecoration(
                color: p.surfaceElevated,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: p.hairline),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final opt in const [
                    ('mixed', '融合'),
                    ('douban', '豆瓣'),
                    ('tmdb', 'TMDB'),
                  ])
                    _ModeChip(
                      label: opt.$2,
                      selected: _mode == opt.$1,
                      onTap: () {
                        if (_mode == opt.$1) return;
                        setState(() => _mode = opt.$1);
                        unawaited(_load());
                      },
                    ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),

        if (!_loading && _items.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 26, horizontal: 16),
            decoration: BoxDecoration(
              color: p.surface.withValues(alpha: 0.65),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: p.hairline),
            ),
            child: Center(
              child: Text(
                _mode == 'tmdb' &&
                        widget.metaService.storage.isInitialized &&
                        widget.metaService.storage.tmdbToken.trim().isEmpty
                    ? '未配置 TMDB API Token，请前往「设置」配置或切换至「融合 / 豆瓣」'
                    : '当前模式暂无推荐结果，可切换「融合 / 豆瓣 / TMDB」试试',
                textAlign: TextAlign.center,
                style: TextStyle(color: p.textMuted, fontSize: 12.5),
              ),
            ),
          )
        else if (_items.isEmpty)
          SizedBox(
            height: 230,
            child: Center(
              child: CircularProgressIndicator(strokeWidth: 2.2, color: p.red),
            ),
          )
        else
          SizedBox(
            height: 264,
            child: ListView.separated(
              controller: _scrollCtrl,
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
              itemCount: _items.length,
              separatorBuilder: (_, _) => const SizedBox(width: 14),
              itemBuilder: (_, idx) {
                final rec = _items[idx];
                return PosterCard(
                  width: 142,
                  title: rec.title,
                  posterUrl: rec.posterUrl,
                  score: rec.rating > 0.05 ? rec.rating.toStringAsFixed(1) : '',
                  siteBadge: rec.source == 'tmdb' ? 'TMDB' : '豆瓣',
                  remarks: rec.year.isNotEmpty
                      ? rec.year
                      : (rec.mediaType == 'tv' ? '剧集' : '电影'),
                  onTap: () => widget.onSelectRecommendation(rec),
                );
              },
            ),
          ),
      ],
    );
  }
}

class _ModeChip extends StatelessWidget {
  const _ModeChip({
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
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: selected ? p.red : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? Colors.white : p.textSecondary,
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}
