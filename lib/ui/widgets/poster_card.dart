import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/cloud/pan_resolver.dart';
import '../../core/metadata/media_meta_service.dart';
import '../../core/models/vod_item.dart';
import '../../core/utils/poster_url_sanitizer.dart';
import '../../core/utils/title_cleaner.dart';
import '../theme/kineo_theme.dart';
import 'tv_focusable.dart';

/// Standard 2:3 cinema poster card supporting mouse hover (macOS/Windows),
/// keyboard/D-pad focus (Android TV / desktop), and tap (iOS/Android).
/// Scales cleanly to 1.04x with a crisp white rim on hover/focus and triggers
/// [onHighlight] so the page's [CinemaBackdrop] previews the item live.
class PosterCard extends StatefulWidget {
  const PosterCard({
    super.key,
    required this.title,
    this.posterUrl = '',
    this.remarks = '',
    this.score = '',
    this.siteBadge = '',
    this.subtitle = '',
    this.progress,
    this.playSources = const [],
    this.isPanSource,
    this.onTap,
    this.onHighlight,
    this.onLongPress,
    this.onPosterInvalid,
    this.width,
    this.focusNode,
    @visibleForTesting this.debugImageProvider,
  });

  final String title;
  final String posterUrl;
  final String remarks;
  final String score;
  final String siteBadge;
  final String subtitle;
  final double? progress;
  final List<PlaySource> playSources;
  final bool? isPanSource;
  final VoidCallback? onTap;
  final VoidCallback? onHighlight;
  final VoidCallback? onLongPress;
  final ValueChanged<String>? onPosterInvalid;
  final double? width;
  final FocusNode? focusNode;
  final ImageProvider? debugImageProvider;

  /// Returns `true` when decoded image dimensions indicate a tracking pixel,
  /// 1x1 transparent lazy-load GIF, or proxy error stub (e.g. Baidu `gimg0`
  /// 4x8 transparent GIF returned with HTTP 200).
  static bool isSuspiciousTinyImage(int width, int height) =>
      width <= 16 || height <= 16;

  /// Computes a device-pixel-aware decoded bitmap width for a 2:3 poster card,
  /// preventing 2000x3000 source posters (24 MB RGBA each) from bloating RAM.
  static int resolveMemCacheWidth({
    double? logicalWidth,
    required double devicePixelRatio,
  }) {
    final baseWidth = (logicalWidth != null &&
            logicalWidth.isFinite &&
            logicalWidth > 0)
        ? logicalWidth
        : 185.0;
    final safeDpr = devicePixelRatio.isFinite && devicePixelRatio > 0
        ? devicePixelRatio
        : 1.0;
    return (baseWidth * safeDpr).round().clamp(200, 540);
  }

  /// Builds a concise corner badge distinguishing `直连` vs `网盘` (including
  /// concrete drive names like `网盘 · 夸克 / 百度` when [playSources] are known).
  static ({String text, bool isPan})? resolveSourceBadge({
    List<PlaySource> playSources = const [],
    bool? isPanSource,
  }) {
    final providers = <String>[];
    void addProvider(String label) {
      if (!providers.contains(label)) providers.add(label);
    }

    for (final src in playSources) {
      var foundOnSrc = false;
      for (final ep in src.episodes) {
        final p = ep.panProvider.isNotEmpty
            ? switch (ep.panProvider) {
                'quark' => PanProvider.quark,
                'uc' => PanProvider.uc,
                'baidu' => PanProvider.baidu,
                _ => PanResolver.detectProvider(ep.url),
              }
            : PanResolver.detectProvider(ep.url);
        if (p != null) {
          foundOnSrc = true;
          addProvider(switch (p) {
            PanProvider.quark => '夸克',
            PanProvider.uc => 'UC',
            PanProvider.baidu => '百度',
          });
        }
      }
      if (!foundOnSrc) {
        final lowerName = src.name.toLowerCase();
        if (lowerName.contains('夸克')) addProvider('夸克');
        if (lowerName.contains('uc')) addProvider('UC');
        if (lowerName.contains('百度')) addProvider('百度');
      }
    }

    if (providers.isNotEmpty) {
      return (text: '网盘 · ${providers.join(' / ')}', isPan: true);
    }
    if (playSources.isNotEmpty) {
      return (text: '直连', isPan: false);
    }
    if (isPanSource == true) {
      return (text: '网盘', isPan: true);
    }
    if (isPanSource == false) {
      return (text: '直连', isPan: false);
    }
    return null;
  }

  @override
  State<PosterCard> createState() => _PosterCardState();
}

class _PosterCardState extends State<PosterCard> {
  static const int _maxPosterDiskCacheWidth = 640;

  bool _hovered = false;
  bool _focused = false;
  bool _pressed = false;
  String? _reportedInvalidUrl;

  late String _displayTitle;
  late String _cleanRemark;
  double? _parsedScore;
  ({String text, bool isPan})? _sourceBadge;

  bool get _active => _hovered || _focused;

  @override
  void initState() {
    super.initState();
    _recomputeDerivedMetadata();
  }

  void _recomputeDerivedMetadata() {
    _displayTitle = TitleCleaner.cleanTitle(widget.title);
    _cleanRemark = TitleCleaner.cleanRemarks(widget.remarks);
    _parsedScore = TitleCleaner.extractScore(widget.score);
    _sourceBadge = PosterCard.resolveSourceBadge(
      playSources: widget.playSources,
      isPanSource: widget.isPanSource,
    );
  }

  void _notifyPosterInvalid(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty || _reportedInvalidUrl == trimmed) return;
    _reportedInvalidUrl = trimmed;
    final cb = widget.onPosterInvalid;
    if (cb == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      cb(trimmed);
    });
  }

  @override
  void didUpdateWidget(covariant PosterCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.posterUrl.trim() != widget.posterUrl.trim()) {
      _reportedInvalidUrl = null;
    }
    if (oldWidget.title != widget.title ||
        oldWidget.remarks != widget.remarks ||
        oldWidget.score != widget.score ||
        oldWidget.isPanSource != widget.isPanSource ||
        !identical(oldWidget.playSources, widget.playSources)) {
      _recomputeDerivedMetadata();
    }
  }

  void _setHovered(bool value) {
    if (_hovered == value) return;
    setState(() => _hovered = value);
    if (value) widget.onHighlight?.call();
  }

  void _setFocused(bool value) {
    if (_focused == value) return;
    setState(() => _focused = value);
    if (value) widget.onHighlight?.call();
  }

  void _setPressed(bool value) {
    if (_pressed == value) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final displayTitle = _displayTitle;
    final cleanRemark = _cleanRemark;
    final parsedScore = _parsedScore;
    final hasProgress = widget.progress != null && widget.progress! > 0;
    final sourceBadge = _sourceBadge;
    final cacheWidth = PosterCard.resolveMemCacheWidth(
      logicalWidth: widget.width,
      devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
    );

    return RepaintBoundary(
      child: Focus(
      focusNode: widget.focusNode,
      canRequestFocus: true,
      skipTraversal: false,
      onFocusChange: _setFocused,
      onKeyEvent: (_, event) {
        if (event is KeyDownEvent && isTvActivateKey(event.logicalKey)) {
          widget.onTap?.call();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => _setHovered(true),
        onExit: (_) => _setHovered(false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: widget.onTap == null ? null : (_) => _setPressed(true),
          onTapUp: widget.onTap == null ? null : (_) => _setPressed(false),
          onTapCancel: widget.onTap == null ? null : () => _setPressed(false),
          onTap: widget.onTap,
          onLongPress: widget.onLongPress,
          child: SizedBox(
            width: widget.width,
            child: AnimatedScale(
              scale: _pressed ? 0.97 : (_active ? 1.04 : 1.0),
              duration: Duration(milliseconds: _pressed ? 80 : 180),
              curve: Curves.easeOutCubic,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  AspectRatio(
                    aspectRatio: 2 / 3,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        color: p.surface,
                        border: Border.all(
                          color: _active ? p.focusBorder : p.hairline,
                          width: _active ? 1.8 : 0.9,
                        ),
                        boxShadow: _active
                            ? [
                                BoxShadow(
                                  color: p.shadowColor,
                                  blurRadius: 18,
                                  offset: const Offset(0, 8),
                                ),
                              ]
                            : p.isDark
                                ? const []
                                : [
                                    BoxShadow(
                                      color: p.shadowColor.withValues(
                                        alpha: 0.08,
                                      ),
                                      blurRadius: 8,
                                      offset: const Offset(0, 3),
                                    ),
                                  ],
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(11),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            _buildPosterImage(p, cacheWidth),
                            // Subtle bottom vignette for crisp badge readability
                            const IgnorePointer(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: [
                                      Color(0x00000000),
                                      Color(0x00000000),
                                      Color(0xBA0A0B0E),
                                    ],
                                    stops: [0.0, 0.62, 1.0],
                                  ),
                                ),
                              ),
                            ),
                            if (widget.siteBadge.isNotEmpty ||
                                parsedScore != null)
                              Positioned(
                                top: 7,
                                left: 7,
                                right: 7,
                                child: Row(
                                  children: [
                                    if (widget.siteBadge.isNotEmpty)
                                      Flexible(
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 3,
                                          ),
                                          decoration: BoxDecoration(
                                            color: const Color(0xCC0A0B0E),
                                            borderRadius:
                                                BorderRadius.circular(6),
                                            border: Border.all(
                                              color: KineoColors.hairlineStrong,
                                              width: 0.7,
                                            ),
                                          ),
                                          child: Text(
                                            widget.siteBadge,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              color: KineoColors.textPrimary,
                                              fontSize: 10,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                      ),
                                    if (widget.siteBadge.isNotEmpty &&
                                        parsedScore != null)
                                      const SizedBox(width: 4),
                                    if (widget.siteBadge.isEmpty)
                                      const Spacer(),
                                    if (parsedScore != null)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                          vertical: 2.5,
                                        ),
                                        decoration: BoxDecoration(
                                          color: const Color(0xD90A0B0E),
                                          borderRadius:
                                              BorderRadius.circular(6),
                                        ),
                                        child: Text(
                                          parsedScore.toStringAsFixed(1),
                                          style: const TextStyle(
                                            color: KineoColors.gold,
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            if (cleanRemark.isNotEmpty || sourceBadge != null)
                              Positioned(
                                left: 7,
                                right: 7,
                                bottom: hasProgress ? 9 : 7,
                                child: Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    if (cleanRemark.isNotEmpty)
                                      Flexible(
                                        flex: 2,
                                        child: Text(
                                          cleanRemark,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: KineoColors.textPrimary,
                                            fontSize: 10,
                                            fontWeight: FontWeight.w600,
                                            shadows: [
                                              Shadow(
                                                color: Colors.black,
                                                blurRadius: 4,
                                              ),
                                            ],
                                          ),
                                        ),
                                      )
                                    else
                                      const SizedBox.shrink(),
                                    if (cleanRemark.isNotEmpty &&
                                        sourceBadge != null)
                                      const SizedBox(width: 4),
                                    if (sourceBadge != null)
                                      Flexible(
                                        flex: 3,
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 4.5,
                                            vertical: 1.5,
                                          ),
                                          decoration: BoxDecoration(
                                            color: sourceBadge.isPan
                                                ? const Color(0xDE1B1409)
                                                : const Color(0xDE0B2019),
                                            borderRadius:
                                                BorderRadius.circular(5),
                                            border: Border.all(
                                              color: sourceBadge.isPan
                                                  ? KineoColors.gold
                                                      .withValues(alpha: 0.78)
                                                  : const Color(0xCC4ADE80),
                                              width: 0.75,
                                            ),
                                          ),
                                          child: Text(
                                            sourceBadge.text,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: sourceBadge.isPan
                                                  ? KineoColors.gold
                                                  : const Color(0xFF6EE7B7),
                                              fontSize: 9.0,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            if (hasProgress)
                              Positioned(
                                left: 0,
                                right: 0,
                                bottom: 0,
                                child: Container(
                                  height: 3.5,
                                  color: Colors.white.withValues(alpha: 0.2),
                                  alignment: Alignment.centerLeft,
                                  child: FractionallySizedBox(
                                    widthFactor: widget.progress!.clamp(0.02, 1.0),
                                    child: Container(color: p.red),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    displayTitle.isNotEmpty ? displayTitle : widget.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: _active
                          ? p.textEmphasis
                          : p.textPrimary.withValues(alpha: 0.94),
                      fontSize: 13,
                      fontWeight: _active ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                  if (widget.subtitle.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      widget.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: p.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    ),
    );
  }

  Widget _buildPosterImage(KineoPalette p, int cacheWidth) {
    final url = widget.posterUrl.trim();
    if (widget.debugImageProvider != null) {
      return _GuardedPosterImage(
        imageProvider: ResizeImage.resizeIfNeeded(
          cacheWidth,
          null,
          widget.debugImageProvider!,
        ),
        placeholder: _buildPlaceholder(p),
        onInvalidImage: () => _notifyPosterInvalid(
          url.isNotEmpty ? url : 'debug://poster',
        ),
      );
    }
    if (url.isEmpty || PosterUrlSanitizer.isPlaceholderUrl(url)) {
      return _buildPlaceholder(p);
    }
    return CachedNetworkImage(
      imageUrl: url,
      httpHeaders: MediaMetaService.imageHeadersFor(url),
      memCacheWidth: cacheWidth,
      maxWidthDiskCache: _maxPosterDiskCacheWidth,
      fit: BoxFit.cover,
      fadeInDuration: const Duration(milliseconds: 180),
      imageBuilder: (_, imageProvider) => _GuardedPosterImage(
        imageProvider: ResizeImage.resizeIfNeeded(
          cacheWidth,
          null,
          imageProvider,
        ),
        placeholder: _buildPlaceholder(p),
        onInvalidImage: () => _notifyPosterInvalid(url),
      ),
      placeholder: (_, _) => _buildPlaceholder(p),
      errorWidget: (_, _, _) {
        _notifyPosterInvalid(url);
        return _buildPlaceholder(p);
      },
    );
  }

  Widget _buildPlaceholder(KineoPalette p) {
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [p.placeholderStart, p.placeholderEnd],
        ),
      ),
      alignment: Alignment.center,
      padding: const EdgeInsets.all(10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.movie_creation_outlined,
            color: p.textMuted,
            size: 28,
          ),
          const SizedBox(height: 6),
          Text(
            _displayTitle.isNotEmpty ? _displayTitle : widget.title,
            maxLines: 2,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: p.textMuted,
              fontSize: 11,
            ),
          ),
        ],
      ),
    );
  }
}

/// Inspects the decoded `ui.Image` dimensions before painting so HTTP 200
/// 1x1 / 4x8 transparent lazy-load GIFs or proxy error stubs NEVER mask
/// [PosterCard]'s placeholder with a blank black box.
class _GuardedPosterImage extends StatefulWidget {
  const _GuardedPosterImage({
    required this.imageProvider,
    required this.placeholder,
    required this.onInvalidImage,
  });

  final ImageProvider imageProvider;
  final Widget placeholder;
  final VoidCallback onInvalidImage;

  @override
  State<_GuardedPosterImage> createState() => _GuardedPosterImageState();
}

class _GuardedPosterImageState extends State<_GuardedPosterImage> {
  ImageStream? _stream;
  ImageStreamListener? _listener;
  bool? _isValidImage;
  bool _notifiedInvalid = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolveProvider();
  }

  @override
  void didUpdateWidget(covariant _GuardedPosterImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageProvider != widget.imageProvider) {
      _isValidImage = null;
      _notifiedInvalid = false;
      _resolveProvider();
    }
  }

  @override
  void dispose() {
    _detachStream();
    super.dispose();
  }

  void _detachStream() {
    if (_stream != null && _listener != null) {
      _stream!.removeListener(_listener!);
    }
    _stream = null;
    _listener = null;
  }

  void _resolveProvider() {
    _detachStream();
    final stream = widget.imageProvider.resolve(
      createLocalImageConfiguration(context),
    );
    final listener = ImageStreamListener(
      (ImageInfo info, bool synchronousCall) {
        final tiny = PosterCard.isSuspiciousTinyImage(
          info.image.width,
          info.image.height,
        );
        final nextValid = !tiny;
        if (tiny && !_notifiedInvalid) {
          _notifiedInvalid = true;
          widget.onInvalidImage();
        }
        if (mounted && _isValidImage != nextValid) {
          if (synchronousCall) {
            _isValidImage = nextValid;
          } else {
            setState(() => _isValidImage = nextValid);
          }
        }
      },
      onError: (_, _) {
        if (!_notifiedInvalid) {
          _notifiedInvalid = true;
          widget.onInvalidImage();
        }
        if (mounted && _isValidImage != false) {
          setState(() => _isValidImage = false);
        }
      },
    );
    _stream = stream;
    _listener = listener;
    stream.addListener(listener);
  }

  @override
  Widget build(BuildContext context) {
    if (_isValidImage != true) {
      return widget.placeholder;
    }
    return Image(
      image: widget.imageProvider,
      fit: BoxFit.cover,
      width: double.infinity,
      height: double.infinity,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => widget.placeholder,
    );
  }
}
