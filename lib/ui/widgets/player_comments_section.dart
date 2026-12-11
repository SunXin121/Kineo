import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/metadata/media_meta_service.dart';
import '../../core/models/media_meta.dart';
import '../theme/kineo_theme.dart';

/// Paginated Douban short reviews section displayed below the scraped metadata
/// showcase on [PlayerPage], matching `moontv-desktop/src/components/DoubanComments.tsx`.
class PlayerDoubanComments extends StatefulWidget {
  const PlayerDoubanComments({
    super.key,
    required this.metaService,
    required this.title,
    this.doubanId = '',
    this.year = '',
    this.mediaType = 'movie',
    this.waitForMeta = false,
    this.autoLoad = true,
  });

  final MediaMetaService metaService;
  final String title;
  final String doubanId;
  final String year;
  final String mediaType;
  final bool waitForMeta;
  final bool autoLoad;

  @override
  State<PlayerDoubanComments> createState() => _PlayerDoubanCommentsState();
}

class _PlayerDoubanCommentsState extends State<PlayerDoubanComments> {
  static const int _pageLimit = 10;

  String _sort = 'hot'; // 'hot' | 'time'
  bool _started = false;
  bool _loading = false;
  String _error = '';
  String _resolvedDoubanId = '';
  int _total = 0;
  bool _hasMore = false;
  List<DoubanComment> _comments = const [];
  int _requestSeq = 0;

  String get _identityKey =>
      '${widget.title.trim()}|${widget.doubanId.trim()}|${widget.mediaType}';

  @override
  void initState() {
    super.initState();
    _resolvedDoubanId = widget.doubanId.trim();
    if (widget.autoLoad && !widget.waitForMeta) {
      _started = true;
      unawaited(_fetchPage(0, _sort));
    }
  }

  @override
  void didUpdateWidget(covariant PlayerDoubanComments oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldTitle = oldWidget.title.trim();
    final newTitle = widget.title.trim();
    final oldId = oldWidget.doubanId.trim();
    final newId = widget.doubanId.trim();

    if (oldTitle != newTitle) {
      _requestSeq++;
      _resolvedDoubanId = newId;
      _comments = const [];
      _total = 0;
      _hasMore = false;
      _error = '';
      _loading = false;
      _started = widget.autoLoad && !widget.waitForMeta;
      if (_started) {
        unawaited(_fetchPage(0, _sort));
      }
      return;
    }

    if (newId.isNotEmpty && newId != _resolvedDoubanId) {
      _resolvedDoubanId = newId;
    }

    if (widget.autoLoad && !_started && !widget.waitForMeta) {
      _started = true;
      unawaited(_fetchPage(0, _sort));
    } else if (_started &&
        oldId.isEmpty &&
        newId.isNotEmpty &&
        _comments.isEmpty &&
        !_loading) {
      unawaited(_fetchPage(0, _sort, explicitId: newId));
    }
  }

  Future<void> _fetchPage(
    int startIndex,
    String targetSort, {
    String? explicitId,
  }) async {
    final cleanTitle = widget.title.trim();
    final idToUse = (explicitId ?? _resolvedDoubanId).trim();
    if (cleanTitle.isEmpty && idToUse.isEmpty) return;

    final seq = ++_requestSeq;
    setState(() {
      _loading = true;
      _error = '';
    });

    try {
      final page = await widget.metaService.fetchDoubanComments(
        doubanId: idToUse.isNotEmpty ? idToUse : null,
        title: cleanTitle,
        rawYear: widget.year,
        mediaType: widget.mediaType,
        start: startIndex,
        limit: _pageLimit,
        sort: targetSort,
      );
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        _loading = false;
        if (page.doubanId.isNotEmpty) {
          _resolvedDoubanId = page.doubanId;
        }
        _total = page.total;
        _hasMore = page.hasMore && page.comments.isNotEmpty;
        if (startIndex == 0) {
          _comments = page.comments;
        } else {
          final seen = {for (final c in _comments) c.id};
          final merged = List<DoubanComment>.from(_comments);
          for (final c in page.comments) {
            if (seen.add(c.id)) merged.add(c);
          }
          _comments = merged;
        }
      });
    } catch (e) {
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        _loading = false;
        _error = e.toString().replaceFirst('FormatException: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    if (widget.title.trim().isEmpty && widget.doubanId.trim().isEmpty) {
      return const SizedBox.shrink();
    }

    return Container(
      key: ValueKey('comments_$_identityKey'),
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
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: p.hairline)),
            ),
            child: Row(
              children: [
                Icon(Icons.forum_outlined, size: 18, color: p.red),
                const SizedBox(width: 8),
                Text(
                  '豆瓣短评',
                  style: TextStyle(
                    color: p.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (_total > 0) ...[
                  const SizedBox(width: 8),
                  Text(
                    '($_total 条)',
                    style: TextStyle(
                      color: p.textMuted,
                      fontSize: 12.5,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
                const Spacer(),
                if (_started)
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
                        _SortPill(
                          label: '热门',
                          selected: _sort == 'hot',
                          onTap: () {
                            if (_sort == 'hot') return;
                            setState(() => _sort = 'hot');
                            unawaited(_fetchPage(0, 'hot'));
                          },
                        ),
                        _SortPill(
                          label: '最新',
                          selected: _sort == 'time',
                          onTap: () {
                            if (_sort == 'time') return;
                            setState(() => _sort = 'time');
                            unawaited(_fetchPage(0, 'time'));
                          },
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),

          // Body
          Padding(
            padding: const EdgeInsets.all(18),
            child: _buildBody(p),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(KineoPalette p) {
    if (!_started) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: FilledButton.icon(
            onPressed: () {
              setState(() => _started = true);
              unawaited(_fetchPage(0, _sort));
            },
            icon: const Icon(Icons.forum_outlined, size: 16),
            label: const Text('查看豆瓣短评'),
          ),
        ),
      );
    }

    if (_loading && _comments.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2, color: p.red),
            ),
            const SizedBox(width: 10),
            Text(
              '正在加载豆瓣短评...',
              style: TextStyle(color: p.textSecondary, fontSize: 13),
            ),
          ],
        ),
      );
    }

    if (_error.isNotEmpty && _comments.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: p.surfaceElevated,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: p.hairline),
        ),
        child: Row(
          children: [
            Icon(Icons.info_outline_rounded, size: 18, color: p.textSecondary),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                _error,
                style: TextStyle(color: p.textSecondary, fontSize: 12.5),
              ),
            ),
            const SizedBox(width: 10),
            OutlinedButton(
              onPressed: () => unawaited(_fetchPage(0, _sort)),
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                minimumSize: const Size(0, 32),
              ),
              child: const Text('重试', style: TextStyle(fontSize: 12)),
            ),
          ],
        ),
      );
    }

    if (_comments.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 18),
        child: Center(
          child: Text(
            '暂无豆瓣短评',
            style: TextStyle(color: p.textMuted, fontSize: 13),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < _comments.length; i++) ...[
          if (i > 0) Divider(height: 22, color: p.hairline),
          _CommentTile(comment: _comments[i]),
        ],
        if (_error.isNotEmpty) ...[
          const SizedBox(height: 12),
          Center(
            child: Text(
              _error,
              style: TextStyle(color: p.red, fontSize: 12),
            ),
          ),
        ],
        if (_hasMore) ...[
          const SizedBox(height: 16),
          Center(
            child: OutlinedButton.icon(
              onPressed: _loading
                  ? null
                  : () => unawaited(_fetchPage(_comments.length, _sort)),
              icon: _loading
                  ? SizedBox(
                      width: 13,
                      height: 13,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: p.red,
                      ),
                    )
                  : const Icon(Icons.expand_more_rounded, size: 17),
              label: Text(
                _loading
                    ? '加载中...'
                    : '加载更多短评（已加载 ${_comments.length} 条）',
                style: const TextStyle(fontSize: 12.5),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _SortPill extends StatelessWidget {
  const _SortPill({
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
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 4),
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

class _CommentTile extends StatelessWidget {
  const _CommentTile({required this.comment});

  final DoubanComment comment;

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final avatarUrl = comment.userAvatar.trim();
    final avatarCacheSize =
        (34 * MediaQuery.devicePixelRatioOf(context)).round().clamp(48, 128);

    return RepaintBoundary(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipOval(
            child: Container(
              width: 34,
              height: 34,
              color: p.surfaceElevated,
              child: avatarUrl.isNotEmpty
                  ? CachedNetworkImage(
                      imageUrl: avatarUrl,
                      httpHeaders: MediaMetaService.imageHeadersFor(avatarUrl),
                      memCacheWidth: avatarCacheSize,
                      maxWidthDiskCache: 160,
                      fit: BoxFit.cover,
                      errorWidget: (_, _, _) => Icon(
                        Icons.person_rounded,
                        size: 18,
                        color: p.textMuted,
                      ),
                    )
                  : Icon(
                      Icons.person_rounded,
                      size: 18,
                      color: p.textMuted,
                    ),
            ),
          ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          comment.userName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: p.textPrimary,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (comment.rating != null && comment.rating! > 0)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (var s = 1; s <= 5; s++)
                                Icon(
                                  s <= comment.rating!
                                      ? Icons.star_rounded
                                      : Icons.star_border_rounded,
                                  size: 13,
                                  color: s <= comment.rating!
                                      ? p.gold
                                      : p.textMuted,
                                ),
                            ],
                          ),
                        if (comment.time.isNotEmpty)
                          Text(
                            comment.time,
                            style: TextStyle(
                              color: p.textMuted,
                              fontSize: 11,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.thumb_up_alt_outlined,
                        size: 13,
                        color: p.textMuted,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '${comment.votes}',
                        style: TextStyle(
                          color: p.textSecondary,
                          fontSize: 11.5,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 5),
              Text(
                comment.content,
                style: TextStyle(
                  color: p.textSecondary,
                  fontSize: 13,
                  height: 1.55,
                ),
              ),
            ],
          ),
        ),
      ],
    ),
    );
  }
}
