import 'dart:ui';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/metadata/media_meta_service.dart';
import '../../core/models/media_meta.dart';
import '../theme/kineo_theme.dart';
import 'poster_card.dart';

/// 1:1 Flutter replica of Kineo's signature top-right 16:9 cinema stage
/// with 3-direction 100% cloud-mist canvas feathering and anti-stretch dual
/// mode (Mode A: high-res 16:9 landscape still; Mode B: blurred ambient canvas
/// + crisp original-aspect 2:3 poster card).
class CinemaBackdrop extends StatelessWidget {
  const CinemaBackdrop({
    super.key,
    required this.title,
    this.posterUrl = '',
    this.meta,
    this.height = 380,
    this.compact = false,
    this.overlay,
  });

  final String title;
  final String posterUrl;
  final MediaMeta? meta;
  final double height;
  final bool compact;
  final Widget? overlay;

  // Exact 8-stop left-edge S-curve feather alpha curve.
  static const List<int> _leftFeatherAlphas = [
    0xFF,
    0xF7,
    0xD9,
    0x99,
    0x47,
    0x14,
    0x00,
    0x00,
  ];
  static const List<double> _leftFeatherStops = [
    0.00,
    0.08,
    0.18,
    0.30,
    0.42,
    0.54,
    0.66,
    1.00,
  ];

  // Exact 8-stop bottom-edge feather alpha curve.
  static const List<int> _bottomFeatherAlphas = [
    0x38,
    0x00,
    0x00,
    0x2E,
    0x80,
    0xCC,
    0xF2,
    0xFF,
  ];
  static const List<double> _bottomFeatherStops = [
    0.00,
    0.12,
    0.46,
    0.60,
    0.73,
    0.85,
    0.94,
    1.00,
  ];

  // Exact 4-stop bottom-left diagonal corner feather alpha curve.
  static const List<int> _cornerFeatherAlphas = [0xF2, 0x9E, 0x33, 0x00];
  static const List<double> _cornerFeatherStops = [0.00, 0.30, 0.60, 1.00];

  static const List<int> _mobileDarkAlphas = [
    0x99,
    0x26,
    0x22,
    0x99,
    0xE6,
    0xFF,
  ];
  static const List<int> _mobileLightAlphas = [
    0x78,
    0x1A,
    0x26,
    0xBA,
    0xF0,
    0xFF,
  ];
  static const List<double> _mobileStops = [0.0, 0.16, 0.42, 0.70, 0.88, 1.0];

  static List<Color> _featherColors(Color base, List<int> alphas) => [
        for (final a in alphas) base.withAlpha(a),
      ];

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isWide = screenWidth >= KineoBreakpoints.wide;
    final backdropUrl = meta?.backdropUrl.trim() ?? '';
    final effectivePoster =
        posterUrl.trim().isNotEmpty ? posterUrl.trim() : (meta?.posterUrl ?? '');
    final hasLandscapeStill = backdropUrl.isNotEmpty;

    final stageKey = ValueKey(
      hasLandscapeStill ? 'A:$backdropUrl' : 'B:$effectivePoster:$title',
    );

    return RepaintBoundary(
      child: Container(
        color: p.canvas,
        height: height,
        width: double.infinity,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (isWide)
              _buildWideStage(
                palette: p,
                stageKey: stageKey,
                hasLandscapeStill: hasLandscapeStill,
                backdropUrl: backdropUrl,
                posterUrl: effectivePoster,
                screenWidth: screenWidth,
              )
            else
              _buildMobileStage(
                palette: p,
                stageKey: stageKey,
                hasLandscapeStill: hasLandscapeStill,
                backdropUrl: backdropUrl,
                posterUrl: effectivePoster,
                screenWidth: screenWidth,
              ),
            if (overlay != null)
              Positioned.fill(
                child: overlay!,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildWideStage({
    required KineoPalette palette,
    required Key stageKey,
    required bool hasLandscapeStill,
    required String backdropUrl,
    required String posterUrl,
    required double screenWidth,
  }) {
    final stageWidth = (screenWidth * (compact ? 0.56 : 0.64)).clamp(460.0, 920.0);
    final canvas = palette.canvas;

    return Align(
      alignment: Alignment.topRight,
      child: SizedBox(
        width: stageWidth,
        height: height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 300),
              switchInCurve: Curves.easeOut,
              switchOutCurve: Curves.easeIn,
              transitionBuilder: (child, animation) => FadeTransition(
                key: ObjectKey(animation),
                opacity: animation,
                child: child,
              ),
              layoutBuilder: (currentChild, previousChildren) => Stack(
                fit: StackFit.expand,
                children: [
                  ...previousChildren,
                  ?currentChild,
                ],
              ),
              child: hasLandscapeStill
                  ? _ModeALandscapeStill(
                      key: stageKey,
                      url: backdropUrl,
                      logicalWidth: stageWidth,
                    )
                  : _ModeBVerticalPosterStage(
                      key: stageKey,
                      posterUrl: posterUrl,
                      compact: compact,
                      isWide: true,
                    ),
            ),
            // Layer 1: Left-edge 8-stop S-curve feather -> 100% canvas at x=0
            IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                    colors: _featherColors(canvas, _leftFeatherAlphas),
                    stops: _leftFeatherStops,
                  ),
                ),
              ),
            ),
            // Layer 2: Bottom-edge 8-stop feather -> 100% canvas at y=h
            IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: _featherColors(canvas, _bottomFeatherAlphas),
                    stops: _bottomFeatherStops,
                  ),
                ),
              ),
            ),
            // Layer 3: Bottom-left diagonal corner feather melting the lower-left right angle
            IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomLeft,
                    end: const Alignment(0.16, -0.30),
                    colors: _featherColors(canvas, _cornerFeatherAlphas),
                    stops: _cornerFeatherStops,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMobileStage({
    required KineoPalette palette,
    required Key stageKey,
    required bool hasLandscapeStill,
    required String backdropUrl,
    required String posterUrl,
    required double screenWidth,
  }) {
    final alphas = palette.isDark ? _mobileDarkAlphas : _mobileLightAlphas;

    return Stack(
      fit: StackFit.expand,
      children: [
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 300),
          switchInCurve: Curves.easeOut,
          switchOutCurve: Curves.easeIn,
          transitionBuilder: (child, animation) => FadeTransition(
            key: ObjectKey(animation),
            opacity: animation,
            child: child,
          ),
          layoutBuilder: (currentChild, previousChildren) => Stack(
            fit: StackFit.expand,
            children: [
              ...previousChildren,
              ?currentChild,
            ],
          ),
          child: hasLandscapeStill
              ? _ModeALandscapeStill(
                  key: stageKey,
                  url: backdropUrl,
                  logicalWidth: screenWidth,
                )
              : _ModeBVerticalPosterStage(
                  key: stageKey,
                  posterUrl: posterUrl,
                  compact: compact,
                  isWide: false,
                ),
        ),
        // Top mist + smooth bottom fade into canvas
        IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: _featherColors(palette.canvas, alphas),
                stops: _mobileStops,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _ModeALandscapeStill extends StatelessWidget {
  const _ModeALandscapeStill({
    super.key,
    required this.url,
    required this.logicalWidth,
  });

  final String url;
  final double logicalWidth;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final cacheWidth = (logicalWidth * dpr).round().clamp(640, 1440);
    return SizedBox.expand(
      child: CachedNetworkImage(
        imageUrl: url,
        httpHeaders: MediaMetaService.imageHeadersFor(url),
        memCacheWidth: cacheWidth,
        width: double.infinity,
        height: double.infinity,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.medium,
        alignment: const Alignment(0, -0.15),
        fadeInDuration: const Duration(milliseconds: 220),
        placeholder: (_, _) => const _AmbientFallbackGradient(),
        errorWidget: (_, _, _) => const _AmbientFallbackGradient(),
      ),
    );
  }
}

class _ModeBVerticalPosterStage extends StatelessWidget {
  const _ModeBVerticalPosterStage({
    super.key,
    required this.posterUrl,
    required this.compact,
    required this.isWide,
  });

  final String posterUrl;
  final bool compact;
  final bool isWide;

  @override
  Widget build(BuildContext context) {
    if (posterUrl.isEmpty) {
      return const _AmbientFallbackGradient();
    }

    final p = context.kineo;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final displayPosterUrl = PosterCard.resolveDisplayPosterUrl(posterUrl);
    final headers = MediaMetaService.imageHeadersFor(displayPosterUrl);
    final posterHeight = compact ? 156.0 : (isWide ? 228.0 : 186.0);
    final posterWidth = posterHeight * 2 / 3;
    final foregroundCacheWidth = PosterCard.resolveMemCacheWidth(
      logicalWidth: posterWidth,
      devicePixelRatio: dpr,
    );

    return Stack(
      fit: StackFit.expand,
      children: [
        // Blurred soft ambient glow derived from a tiny 96px downsampled decode
        // (~55 KB vs 24 MB!) cached in a static RepaintBoundary without an
        // expensive Opacity saveLayer.
        RepaintBoundary(
          child: ClipRect(
            child: ImageFiltered(
              imageFilter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
              child: CachedNetworkImage(
                imageUrl: displayPosterUrl,
                httpHeaders: headers,
                memCacheWidth: 96,
                fit: BoxFit.cover,
                color: Colors.white.withValues(alpha: p.isDark ? 0.42 : 0.24),
                colorBlendMode: BlendMode.modulate,
                placeholder: (_, _) => const _AmbientFallbackGradient(),
                errorWidget: (_, _, _) => const _AmbientFallbackGradient(),
              ),
            ),
          ),
        ),
        // Crisp original-aspect 2:3 vertical poster card (never stretched)
        Align(
          alignment: isWide ? Alignment.centerRight : Alignment.topRight,
          child: Padding(
            padding: EdgeInsets.only(
              right: isWide ? 48 : 20,
              top: isWide ? 0 : 18,
              bottom: isWide ? 24 : 0,
            ),
            child: Container(
              width: posterWidth,
              height: posterHeight,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: p.hairlineStrong),
                boxShadow: [
                  BoxShadow(
                    color: p.shadowColor,
                    blurRadius: p.isDark ? 28 : 22,
                    offset: const Offset(0, 10),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(13),
                child: CachedNetworkImage(
                  imageUrl: displayPosterUrl,
                  httpHeaders: headers,
                  memCacheWidth: foregroundCacheWidth,
                  fit: BoxFit.cover,
                  filterQuality: FilterQuality.medium,
                  placeholder: (_, _) => Container(color: p.surface),
                  errorWidget: (_, _, _) => Container(
                    color: p.surface,
                    alignment: Alignment.center,
                    child: Icon(
                      Icons.movie_outlined,
                      color: p.textMuted,
                      size: 32,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _AmbientFallbackGradient extends StatelessWidget {
  const _AmbientFallbackGradient();

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: RadialGradient(
          center: const Alignment(0.55, -0.35),
          radius: 1.1,
          colors: [
            p.red.withValues(alpha: p.isDark ? 0.16 : 0.08),
            p.backdropFallbackMid,
            p.canvas,
          ],
          stops: const [0.0, 0.45, 1.0],
        ),
      ),
    );
  }
}
