import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/metadata/media_meta_service.dart';
import '../../core/models/media_meta.dart';
import '../../core/models/vod_item.dart';
import '../../core/utils/poster_url_sanitizer.dart';
import '../../core/utils/title_cleaner.dart';
import '../theme/kineo_theme.dart';
import 'poster_card.dart';

/// MoonTV-Desktop style Row 3 scraped metadata showcase below the embedded
/// player: 2:3 cover poster on the left + big title, favorite heart, quick
/// source-switch icon, 5-star visual rating, key info pills with technical
/// hover tooltip, cast & crew, active episode quality tags, and synopsis.
class PlayerMediaShowcase extends StatefulWidget {
  const PlayerMediaShowcase({
    super.key,
    required this.vod,
    this.meta,
    this.isScrapingMeta = false,
    this.currentEpisode,
    this.totalEpisodes = 1,
    this.sourceLabel = '',
    this.qualityLabel = '',
    this.techStatsTooltip = '',
    required this.isFavorite,
    required this.onToggleFavorite,
    required this.onJumpToSources,
  });

  final VodItem vod;
  final MediaMeta? meta;
  final bool isScrapingMeta;
  final PlayEpisode? currentEpisode;
  final int totalEpisodes;
  final String sourceLabel;
  final String qualityLabel;
  final String techStatsTooltip;
  final bool isFavorite;
  final VoidCallback onToggleFavorite;
  final VoidCallback onJumpToSources;

  @override
  State<PlayerMediaShowcase> createState() => _PlayerMediaShowcaseState();
}

class _PlayerMediaShowcaseState extends State<PlayerMediaShowcase> {
  static final RegExp _dvTokenRegExp = RegExp(
    r'(?:^|[\s._\-\[\(])DV(?:$|[\s._\-\]\)])',
  );
  static final RegExp _genreSplitRegExp = RegExp(r'[,/\s·]+');

  bool _synopsisExpanded = false;

  static List<String> _extractQualityTags(String raw) {
    if (raw.trim().isEmpty) return const [];
    final upper = raw.toUpperCase();
    final tags = <String>[];
    void add(String t) {
      if (!tags.contains(t)) tags.add(t);
    }

    if (upper.contains('4K') || upper.contains('2160P')) {
      add('4K');
    } else if (upper.contains('1080P')) {
      add('1080P');
    } else if (upper.contains('720P')) {
      add('720P');
    }

    if (raw.contains('杜比视界') ||
        upper.contains('DOLBY VISION') ||
        _dvTokenRegExp.hasMatch(upper)) {
      add('杜比视界');
    }
    if (upper.contains('HDR10+')) {
      add('HDR10+');
    } else if (upper.contains('HDR')) {
      add('HDR');
    }
    if (raw.contains('原盘') ||
        upper.contains('REMUX') ||
        upper.contains('BDMV')) {
      add('原盘');
    } else if (raw.contains('蓝光') || upper.contains('BLURAY')) {
      add('蓝光');
    }
    if (upper.contains('60FPS') || raw.contains('高帧率') || raw.contains('高码')) {
      add('高码');
    }
    if (raw.contains('特效字幕')) {
      add('特效字幕');
    } else if (raw.contains('国粤双语') || raw.contains('双语')) {
      add('双语');
    } else if (raw.contains('中字') || raw.contains('内嵌字幕')) {
      add('中字');
    }
    return tags;
  }

  static String _formatVoteCount(int count) {
    if (count >= 10000) {
      return '${(count / 10000).toStringAsFixed(1)}万人评价';
    }
    return '$count人评价';
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final meta = widget.meta;
    final cleanTitle = TitleCleaner.cleanTitle(widget.vod.title);
    final displayTitle =
        cleanTitle.isNotEmpty ? cleanTitle : widget.vod.title.trim();

    final vodPoster = PosterUrlSanitizer.sanitize(widget.vod.posterUrl);
    final metaPoster = PosterUrlSanitizer.sanitize(meta?.posterUrl ?? '');
    final posterUrl = metaPoster.isNotEmpty ? metaPoster : vodPoster;

    final rating = (meta != null && meta.hasValidRating)
        ? meta.rating
        : (TitleCleaner.extractScore(widget.vod.score) ?? 0.0);
    final voteCount = meta?.voteCount ?? 0;

    final year =
        (meta != null && meta.year.isNotEmpty) ? meta.year : widget.vod.year;
    final area =
        (meta != null && meta.area.isNotEmpty) ? meta.area : widget.vod.area;
    final runtime = meta?.runtimeMinutes ?? 0;
    final director = TitleCleaner.cleanPeopleList(
      (meta != null && meta.director.isNotEmpty)
          ? meta.director
          : widget.vod.director,
    );
    final actor = TitleCleaner.cleanPeopleList(
      (meta != null && meta.actor.isNotEmpty) ? meta.actor : widget.vod.actor,
    );

    final metaOverview = meta?.overview.trim() ?? '';
    final vodOverview = widget.vod.content.trim();
    final overview = metaOverview.length >= vodOverview.length
        ? metaOverview
        : vodOverview;

    final genres = <String>[
      if (meta != null) ...meta.genres,
      if ((meta == null || meta.genres.isEmpty) &&
          widget.vod.typeName.isNotEmpty)
        for (final g in widget.vod.typeName.split(_genreSplitRegExp))
          if (g.trim().isNotEmpty) g.trim(),
    ].take(5).toList();

    final mediaLabel = switch (meta?.mediaType) {
      'movie' => '电影',
      'tv' => '剧集',
      _ => widget.totalEpisodes > 1 ? '剧集' : '影视',
    };

    final scrapeSourceLabel = switch (meta?.source) {
      MediaMeta.sourceTmdb => 'TMDB 刮削',
      MediaMeta.sourceDouban => '豆瓣刮削',
      _ => '',
    };

    final epRawName = widget.currentEpisode == null
        ? ''
        : (widget.currentEpisode!.panFileName.isNotEmpty
            ? widget.currentEpisode!.panFileName
            : widget.currentEpisode!.name);
    final epQualityTags = _extractQualityTags(epRawName);

    return LayoutBuilder(
      builder: (ctx, constraints) {
        final wide = constraints.maxWidth >= 680;

        final infoColumn = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Title + Favorite + Quick Switch Source + 5-Star Rating
            Wrap(
              spacing: 10,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  displayTitle,
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: wide ? 24 : 20,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.2,
                  ),
                ),
                IconButton(
                  key: const ValueKey('player_showcase_favorite_btn'),
                  onPressed: widget.onToggleFavorite,
                  visualDensity: VisualDensity.compact,
                  tooltip: widget.isFavorite ? '取消收藏' : '加入收藏',
                  icon: Icon(
                    widget.isFavorite
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    size: 22,
                    color: widget.isFavorite ? p.red : p.textSecondary,
                  ),
                ),
                IconButton(
                  key: const ValueKey('player_showcase_sources_btn'),
                  onPressed: widget.onJumpToSources,
                  visualDensity: VisualDensity.compact,
                  tooltip: '搜索更多备用源 / 换源',
                  icon: Icon(
                    Icons.cloud_sync_rounded,
                    size: 22,
                    color: p.textSecondary,
                  ),
                ),
                if (rating > 0.05) _buildFiveStarRating(p, rating, voteCount),
              ],
            ),
            const SizedBox(height: 10),

            // Key Info Row
            Wrap(
              spacing: 8,
              runSpacing: 7,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  mediaLabel,
                  style: TextStyle(
                    color: p.red,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (year.isNotEmpty)
                  Text(
                    year,
                    style: TextStyle(
                      color: p.textSecondary,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                if (area.isNotEmpty)
                  Text(
                    area,
                    style: TextStyle(
                      color: p.textSecondary,
                      fontSize: 13,
                    ),
                  ),
                if (runtime > 0)
                  Text(
                    '$runtime 分钟',
                    style: TextStyle(
                      color: p.textSecondary,
                      fontSize: 13,
                    ),
                  ),
                if (widget.totalEpisodes > 1)
                  Text(
                    '共 ${widget.totalEpisodes} 集',
                    style: TextStyle(
                      color: p.textSecondary,
                      fontSize: 13,
                    ),
                  ),
                if (widget.sourceLabel.isNotEmpty ||
                    widget.qualityLabel.isNotEmpty)
                  Tooltip(
                    message: widget.techStatsTooltip.isNotEmpty
                        ? widget.techStatsTooltip
                        : '内嵌原生硬件加速播放',
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2.5,
                      ),
                      decoration: BoxDecoration(
                        color: p.red.withValues(alpha: p.isDark ? 0.14 : 0.08),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: p.red.withValues(alpha: 0.45),
                        ),
                      ),
                      child: Text(
                        [
                          if (widget.sourceLabel.isNotEmpty) widget.sourceLabel,
                          if (widget.qualityLabel.isNotEmpty)
                            widget.qualityLabel,
                        ].join(' · '),
                        style: TextStyle(
                          color: p.isDark ? Colors.white : p.red,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                for (final g in genres)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2.5,
                    ),
                    decoration: BoxDecoration(
                      color: p.surfaceElevated,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: p.hairline),
                    ),
                    child: Text(
                      g,
                      style: TextStyle(
                        color: p.textSecondary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                if (scrapeSourceLabel.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: p.gold.withValues(alpha: p.isDark ? 0.16 : 0.12),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: p.gold.withValues(alpha: 0.35)),
                    ),
                    child: Text(
                      scrapeSourceLabel,
                      style: TextStyle(
                        color: p.gold,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  )
                else if (widget.isScrapingMeta)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 11,
                        height: 11,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.8,
                          color: p.red,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Text(
                        '刮削信息中...',
                        style: TextStyle(
                          color: p.textMuted,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
              ],
            ),

            // Active Episode Filename & Quality Tags
            if (epRawName.isNotEmpty) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 5,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Icon(
                    Icons.movie_filter_outlined,
                    size: 14,
                    color: p.textMuted,
                  ),
                  Text(
                    epRawName,
                    style: TextStyle(
                      color: p.textMuted,
                      fontSize: 12,
                      fontFamily: 'monospace',
                    ),
                  ),
                  for (final tag in epQualityTags)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: p.success.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(5),
                        border: Border.all(
                          color: p.success.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Text(
                        tag,
                        style: TextStyle(
                          color: p.success,
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                ],
              ),
            ],

            // Director & Cast
            if (director.isNotEmpty || actor.isNotEmpty) ...[
              const SizedBox(height: 10),
              if (director.isNotEmpty)
                Text(
                  '导演：$director',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: p.textSecondary, fontSize: 12.5),
                ),
              if (actor.isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(
                  '主演：$actor',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: p.textSecondary, fontSize: 12.5),
                ),
              ],
            ],

            // Synopsis / Overview
            if (overview.isNotEmpty) ...[
              const SizedBox(height: 12),
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () =>
                    setState(() => _synopsisExpanded = !_synopsisExpanded),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      overview,
                      maxLines: _synopsisExpanded ? 30 : 4,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: p.textSecondary,
                        fontSize: 13.5,
                        height: 1.65,
                      ),
                    ),
                    if (overview.length > 140) ...[
                      const SizedBox(height: 4),
                      Text(
                        _synopsisExpanded ? '收起简介' : '展开完整简介',
                        style: TextStyle(
                          color: p.red,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
        );

        final posterWidget = _buildPosterCard(
          ctx,
          p,
          posterUrl: posterUrl,
          width: wide ? 156 : 92,
        );

        return Container(
          padding: EdgeInsets.all(wide ? 20 : 14),
          decoration: BoxDecoration(
            color: p.surface.withValues(alpha: p.isDark ? 0.85 : 0.96),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: p.hairline),
            boxShadow: p.isDark
                ? const []
                : [
                    BoxShadow(
                      color: p.shadowColor.withValues(alpha: 0.06),
                      blurRadius: 14,
                      offset: const Offset(0, 4),
                    ),
                  ],
          ),
          child: wide
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    posterWidget,
                    const SizedBox(width: 22),
                    Expanded(child: infoColumn),
                  ],
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    posterWidget,
                    const SizedBox(width: 14),
                    Expanded(child: infoColumn),
                  ],
                ),
        );
      },
    );
  }

  Widget _buildFiveStarRating(KineoPalette p, double score, int voteCount) {
    final starValue = score / 2.0;
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 6,
      runSpacing: 2,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 1; i <= 5; i++)
              Icon(
                i <= starValue.floor()
                    ? Icons.star_rounded
                    : (i <= starValue.ceil() && (starValue % 1) >= 0.25)
                        ? Icons.star_half_rounded
                        : Icons.star_border_rounded,
                size: 17,
                color: i <= starValue.ceil() ? p.gold : p.textMuted,
              ),
            const SizedBox(width: 5),
            Text(
              score.toStringAsFixed(1),
              style: TextStyle(
                color: p.gold,
                fontSize: 15,
                fontWeight: FontWeight.w800,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        if (voteCount > 0)
          Text(
            '(${_formatVoteCount(voteCount)})',
            style: TextStyle(
              color: p.textMuted,
              fontSize: 12,
            ),
          ),
      ],
    );
  }

  Widget _buildPosterCard(
    BuildContext context,
    KineoPalette p, {
    required String posterUrl,
    required double width,
  }) {
    final displayUrl = PosterCard.resolveDisplayPosterUrl(posterUrl);
    final cacheWidth = PosterCard.resolveMemCacheWidth(
      logicalWidth: width,
      devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
    );
    return SizedBox(
      width: width,
      child: AspectRatio(
        aspectRatio: 2 / 3,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            color: p.surfaceElevated,
            border: Border.all(color: p.hairlineStrong),
            boxShadow: [
              BoxShadow(
                color: p.shadowColor.withValues(alpha: p.isDark ? 0.4 : 0.14),
                blurRadius: 14,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(11),
            child: displayUrl.isNotEmpty
                ? CachedNetworkImage(
                    imageUrl: displayUrl,
                    httpHeaders: MediaMetaService.imageHeadersFor(displayUrl),
                    memCacheWidth: cacheWidth,
                    fit: BoxFit.cover,
                    filterQuality: FilterQuality.medium,
                    placeholder: (_, _) => _posterFallback(p),
                    errorWidget: (_, _, _) => _posterFallback(p),
                  )
                : _posterFallback(p),
          ),
        ),
      ),
    );
  }

  Widget _posterFallback(KineoPalette p) {
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [p.placeholderStart, p.placeholderEnd],
        ),
      ),
      child: Center(
        child: Icon(
          Icons.movie_creation_outlined,
          size: 32,
          color: p.textMuted,
        ),
      ),
    );
  }
}
