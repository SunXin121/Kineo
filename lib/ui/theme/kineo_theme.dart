import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/storage/storage_service.dart';

/// Legacy Obsidian Cinema constant palette (retained for backwards
/// compatibility and media-overlaid badges that always sit on dark imagery).
abstract final class KineoColors {
  static const Color canvas = Color(0xFF0A0B0E);
  static const Color surface = Color(0xFF14171F);
  static const Color surfaceElevated = Color(0xFF1C202B);
  static const Color surfaceGlass = Color(0xCC14171F);
  static const Color hairline = Color(0x17FFFFFF); // rgba(255,255,255,0.09)
  static const Color hairlineStrong = Color(0x33FFFFFF);
  static const Color red = Color(0xFFE50914);
  static const Color redHover = Color(0xFFFF1F2C);
  static const Color gold = Color(0xFFF5C518);
  static const Color textPrimary = Color(0xFFF5F6FA);
  static const Color textSecondary = Color(0xFFA0A6B5);
  static const Color textMuted = Color(0xFF6B7280);
  static const Color success = Color(0xFF22C55E);
  static const Color warning = Color(0xFFF59E0B);
}

/// Semantic Kineo theme tokens supporting Obsidian Dark and Daylight Gallery
/// Light cinema aesthetics.
@immutable
class KineoPalette extends ThemeExtension<KineoPalette> {
  const KineoPalette({
    required this.brightness,
    required this.canvas,
    required this.surface,
    required this.surfaceElevated,
    required this.surfaceHover,
    required this.surfaceGlass,
    required this.bottomBarGlass,
    required this.pinnedBarBg,
    required this.hairline,
    required this.hairlineStrong,
    required this.red,
    required this.redHover,
    required this.gold,
    required this.goldOnMedia,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.textEmphasis,
    required this.focusBorder,
    required this.focusGlow,
    required this.hoverFill,
    required this.focusFill,
    required this.shadowColor,
    required this.heroTagBg,
    required this.heroOutlinedBg,
    required this.floatingGlassBg,
    required this.floatingGlassHoverBg,
    required this.placeholderStart,
    required this.placeholderEnd,
    required this.backdropFallbackMid,
    required this.secondarySelectedBg,
    required this.secondarySelectedFg,
    required this.secondarySelectedBorder,
    required this.success,
    required this.warning,
  });

  final Brightness brightness;
  final Color canvas;
  final Color surface;
  final Color surfaceElevated;
  final Color surfaceHover;
  final Color surfaceGlass;
  final Color bottomBarGlass;
  final Color pinnedBarBg;
  final Color hairline;
  final Color hairlineStrong;
  final Color red;
  final Color redHover;
  final Color gold;
  final Color goldOnMedia;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color textEmphasis;
  final Color focusBorder;
  final Color focusGlow;
  final Color hoverFill;
  final Color focusFill;
  final Color shadowColor;
  final Color heroTagBg;
  final Color heroOutlinedBg;
  final Color floatingGlassBg;
  final Color floatingGlassHoverBg;
  final Color placeholderStart;
  final Color placeholderEnd;
  final Color backdropFallbackMid;
  final Color secondarySelectedBg;
  final Color secondarySelectedFg;
  final Color secondarySelectedBorder;
  final Color success;
  final Color warning;

  bool get isDark => brightness == Brightness.dark;

  static const KineoPalette dark = KineoPalette(
    brightness: Brightness.dark,
    canvas: KineoColors.canvas,
    surface: KineoColors.surface,
    surfaceElevated: KineoColors.surfaceElevated,
    surfaceHover: Color(0xFF252B3A),
    surfaceGlass: KineoColors.surfaceGlass,
    bottomBarGlass: Color(0xE00E1017),
    pinnedBarBg: Color(0xF20A0B0E),
    hairline: KineoColors.hairline,
    hairlineStrong: KineoColors.hairlineStrong,
    red: KineoColors.red,
    redHover: KineoColors.redHover,
    gold: KineoColors.gold,
    goldOnMedia: KineoColors.gold,
    textPrimary: KineoColors.textPrimary,
    textSecondary: KineoColors.textSecondary,
    textMuted: KineoColors.textMuted,
    textEmphasis: Colors.white,
    focusBorder: Color(0xF5FFFFFF),
    focusGlow: Color(0x38FFFFFF),
    hoverFill: Color(0x14FFFFFF),
    focusFill: Color(0x1FFFFFFF),
    shadowColor: Color(0x8C000000),
    heroTagBg: Color(0x991C202B),
    heroOutlinedBg: Color(0x8814171F),
    floatingGlassBg: Color(0xB814171F),
    floatingGlassHoverBg: Color(0xDD222736),
    placeholderStart: Color(0xFF1A1E29),
    placeholderEnd: Color(0xFF11131A),
    backdropFallbackMid: Color(0xFF141824),
    secondarySelectedBg: KineoColors.surfaceElevated,
    secondarySelectedFg: Colors.white,
    secondarySelectedBorder: KineoColors.hairlineStrong,
    success: KineoColors.success,
    warning: KineoColors.warning,
  );

  static const KineoPalette light = KineoPalette(
    brightness: Brightness.light,
    canvas: Color(0xFFF4F5F8),
    surface: Color(0xFFFFFFFF),
    surfaceElevated: Color(0xFFEBEEF4),
    surfaceHover: Color(0xFFE0E5EE),
    surfaceGlass: Color(0xE8FFFFFF),
    bottomBarGlass: Color(0xEBFFFFFF),
    pinnedBarBg: Color(0xF2F4F5F8),
    hairline: Color(0x1A0F172A),
    hairlineStrong: Color(0x330F172A),
    red: Color(0xFFD90914),
    redHover: Color(0xFFF01622),
    gold: Color(0xFFB87F00),
    goldOnMedia: KineoColors.gold,
    textPrimary: Color(0xFF12151C),
    textSecondary: Color(0xFF525B6D),
    textMuted: Color(0xFF7A8396),
    textEmphasis: Color(0xFF090B10),
    focusBorder: Color(0xFF141824),
    focusGlow: Color(0x26141824),
    hoverFill: Color(0x0D0F172A),
    focusFill: Color(0x140F172A),
    shadowColor: Color(0x1F0F172A),
    heroTagBg: Color(0xE0FFFFFF),
    heroOutlinedBg: Color(0xD9FFFFFF),
    floatingGlassBg: Color(0xDEFFFFFF),
    floatingGlassHoverBg: Color(0xF5FFFFFF),
    placeholderStart: Color(0xFFE6EAF2),
    placeholderEnd: Color(0xFFD9DFE9),
    backdropFallbackMid: Color(0xFFE6EAF3),
    secondarySelectedBg: Color(0xFF1E2433),
    secondarySelectedFg: Colors.white,
    secondarySelectedBorder: Color(0xFF1E2433),
    success: Color(0xFF16A34A),
    warning: Color(0xFFD97706),
  );

  static KineoPalette of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<KineoPalette>() ??
        (theme.brightness == Brightness.light ? light : dark);
  }

  static KineoPalette forBrightness(Brightness brightness) =>
      brightness == Brightness.light ? light : dark;

  @override
  KineoPalette copyWith({
    Brightness? brightness,
    Color? canvas,
    Color? surface,
    Color? surfaceElevated,
    Color? surfaceHover,
    Color? surfaceGlass,
    Color? bottomBarGlass,
    Color? pinnedBarBg,
    Color? hairline,
    Color? hairlineStrong,
    Color? red,
    Color? redHover,
    Color? gold,
    Color? goldOnMedia,
    Color? textPrimary,
    Color? textSecondary,
    Color? textMuted,
    Color? textEmphasis,
    Color? focusBorder,
    Color? focusGlow,
    Color? hoverFill,
    Color? focusFill,
    Color? shadowColor,
    Color? heroTagBg,
    Color? heroOutlinedBg,
    Color? floatingGlassBg,
    Color? floatingGlassHoverBg,
    Color? placeholderStart,
    Color? placeholderEnd,
    Color? backdropFallbackMid,
    Color? secondarySelectedBg,
    Color? secondarySelectedFg,
    Color? secondarySelectedBorder,
    Color? success,
    Color? warning,
  }) {
    return KineoPalette(
      brightness: brightness ?? this.brightness,
      canvas: canvas ?? this.canvas,
      surface: surface ?? this.surface,
      surfaceElevated: surfaceElevated ?? this.surfaceElevated,
      surfaceHover: surfaceHover ?? this.surfaceHover,
      surfaceGlass: surfaceGlass ?? this.surfaceGlass,
      bottomBarGlass: bottomBarGlass ?? this.bottomBarGlass,
      pinnedBarBg: pinnedBarBg ?? this.pinnedBarBg,
      hairline: hairline ?? this.hairline,
      hairlineStrong: hairlineStrong ?? this.hairlineStrong,
      red: red ?? this.red,
      redHover: redHover ?? this.redHover,
      gold: gold ?? this.gold,
      goldOnMedia: goldOnMedia ?? this.goldOnMedia,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textMuted: textMuted ?? this.textMuted,
      textEmphasis: textEmphasis ?? this.textEmphasis,
      focusBorder: focusBorder ?? this.focusBorder,
      focusGlow: focusGlow ?? this.focusGlow,
      hoverFill: hoverFill ?? this.hoverFill,
      focusFill: focusFill ?? this.focusFill,
      shadowColor: shadowColor ?? this.shadowColor,
      heroTagBg: heroTagBg ?? this.heroTagBg,
      heroOutlinedBg: heroOutlinedBg ?? this.heroOutlinedBg,
      floatingGlassBg: floatingGlassBg ?? this.floatingGlassBg,
      floatingGlassHoverBg: floatingGlassHoverBg ?? this.floatingGlassHoverBg,
      placeholderStart: placeholderStart ?? this.placeholderStart,
      placeholderEnd: placeholderEnd ?? this.placeholderEnd,
      backdropFallbackMid: backdropFallbackMid ?? this.backdropFallbackMid,
      secondarySelectedBg: secondarySelectedBg ?? this.secondarySelectedBg,
      secondarySelectedFg: secondarySelectedFg ?? this.secondarySelectedFg,
      secondarySelectedBorder:
          secondarySelectedBorder ?? this.secondarySelectedBorder,
      success: success ?? this.success,
      warning: warning ?? this.warning,
    );
  }

  @override
  KineoPalette lerp(covariant ThemeExtension<KineoPalette>? other, double t) {
    if (other is! KineoPalette) return this;
    return KineoPalette(
      brightness: t < 0.5 ? brightness : other.brightness,
      canvas: Color.lerp(canvas, other.canvas, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceElevated: Color.lerp(surfaceElevated, other.surfaceElevated, t)!,
      surfaceHover: Color.lerp(surfaceHover, other.surfaceHover, t)!,
      surfaceGlass: Color.lerp(surfaceGlass, other.surfaceGlass, t)!,
      bottomBarGlass: Color.lerp(bottomBarGlass, other.bottomBarGlass, t)!,
      pinnedBarBg: Color.lerp(pinnedBarBg, other.pinnedBarBg, t)!,
      hairline: Color.lerp(hairline, other.hairline, t)!,
      hairlineStrong: Color.lerp(hairlineStrong, other.hairlineStrong, t)!,
      red: Color.lerp(red, other.red, t)!,
      redHover: Color.lerp(redHover, other.redHover, t)!,
      gold: Color.lerp(gold, other.gold, t)!,
      goldOnMedia: Color.lerp(goldOnMedia, other.goldOnMedia, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textMuted: Color.lerp(textMuted, other.textMuted, t)!,
      textEmphasis: Color.lerp(textEmphasis, other.textEmphasis, t)!,
      focusBorder: Color.lerp(focusBorder, other.focusBorder, t)!,
      focusGlow: Color.lerp(focusGlow, other.focusGlow, t)!,
      hoverFill: Color.lerp(hoverFill, other.hoverFill, t)!,
      focusFill: Color.lerp(focusFill, other.focusFill, t)!,
      shadowColor: Color.lerp(shadowColor, other.shadowColor, t)!,
      heroTagBg: Color.lerp(heroTagBg, other.heroTagBg, t)!,
      heroOutlinedBg: Color.lerp(heroOutlinedBg, other.heroOutlinedBg, t)!,
      floatingGlassBg: Color.lerp(floatingGlassBg, other.floatingGlassBg, t)!,
      floatingGlassHoverBg:
          Color.lerp(floatingGlassHoverBg, other.floatingGlassHoverBg, t)!,
      placeholderStart:
          Color.lerp(placeholderStart, other.placeholderStart, t)!,
      placeholderEnd: Color.lerp(placeholderEnd, other.placeholderEnd, t)!,
      backdropFallbackMid:
          Color.lerp(backdropFallbackMid, other.backdropFallbackMid, t)!,
      secondarySelectedBg:
          Color.lerp(secondarySelectedBg, other.secondarySelectedBg, t)!,
      secondarySelectedFg:
          Color.lerp(secondarySelectedFg, other.secondarySelectedFg, t)!,
      secondarySelectedBorder: Color.lerp(
        secondarySelectedBorder,
        other.secondarySelectedBorder,
        t,
      )!,
      success: Color.lerp(success, other.success, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
    );
  }
}

extension KineoThemeContext on BuildContext {
  KineoPalette get kineo => KineoPalette.of(this);
}

extension KineoThemeModeX on KineoThemeMode {
  ThemeMode toFlutterThemeMode() => switch (this) {
        KineoThemeMode.dark => ThemeMode.dark,
        KineoThemeMode.light => ThemeMode.light,
        KineoThemeMode.system => ThemeMode.system,
      };

  Brightness resolveBrightness(Brightness platformBrightness) => switch (this) {
        KineoThemeMode.dark => Brightness.dark,
        KineoThemeMode.light => Brightness.light,
        KineoThemeMode.system => platformBrightness,
      };
}

abstract final class KineoBreakpoints {
  static const double wide = 840;

  static bool isWide(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= wide;
}

abstract final class KineoTheme {
  static final ThemeData _darkTheme = build(brightness: Brightness.dark);
  static final ThemeData _lightTheme = build(brightness: Brightness.light);

  static ThemeData dark() => _darkTheme;

  static ThemeData light() => _lightTheme;

  static SystemUiOverlayStyle systemOverlayStyleFor(Brightness brightness) {
    final palette = KineoPalette.forBrightness(brightness);
    final isDark = palette.isDark;
    return SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
      systemNavigationBarColor: palette.canvas,
      systemNavigationBarIconBrightness:
          isDark ? Brightness.light : Brightness.dark,
    );
  }

  static ThemeData build({Brightness brightness = Brightness.dark}) {
    final isDark = brightness == Brightness.dark;
    final p = KineoPalette.forBrightness(brightness);

    final colorScheme = isDark
        ? ColorScheme.dark(
            primary: p.red,
            onPrimary: Colors.white,
            secondary: p.gold,
            onSecondary: p.canvas,
            secondaryContainer: p.surfaceElevated,
            onSecondaryContainer: p.textPrimary,
            surface: p.surface,
            onSurface: p.textPrimary,
            surfaceContainerHighest: p.surfaceElevated,
            outline: p.hairline,
            error: const Color(0xFFEF4444),
            onError: Colors.white,
          )
        : ColorScheme.light(
            primary: p.red,
            onPrimary: Colors.white,
            secondary: p.gold,
            onSecondary: Colors.white,
            secondaryContainer: const Color(0xFFE7ECF4),
            onSecondaryContainer: p.textPrimary,
            surface: p.surface,
            onSurface: p.textPrimary,
            surfaceContainerHighest: p.surfaceElevated,
            outline: p.hairline,
            error: const Color(0xFFDC2626),
            onError: Colors.white,
          );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: colorScheme,
      extensions: [p],
      scaffoldBackgroundColor: p.canvas,
      canvasColor: p.canvas,
      cardColor: p.surface,
      dividerColor: p.hairline,
      splashColor: p.hoverFill,
      highlightColor: p.hoverFill,
      focusColor: p.focusFill,
      hoverColor: p.hoverFill,
      pageTransitionsTheme: PageTransitionsTheme(
        builders: <TargetPlatform, PageTransitionsBuilder>{
          TargetPlatform.android: const KineoPageTransitionsBuilder(),
          TargetPlatform.fuchsia: const KineoPageTransitionsBuilder(),
          TargetPlatform.iOS:
              ?const PageTransitionsTheme().builders[TargetPlatform.iOS],
          TargetPlatform.linux: const KineoPageTransitionsBuilder(),
          TargetPlatform.macOS: const KineoPageTransitionsBuilder(),
          TargetPlatform.windows: const KineoPageTransitionsBuilder(),
        },
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        foregroundColor: p.textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: p.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: p.hairline),
        ),
        titleTextStyle: TextStyle(
          color: p.textPrimary,
          fontSize: 18,
          fontWeight: FontWeight.w700,
        ),
        contentTextStyle: TextStyle(
          color: p.textSecondary,
          fontSize: 14,
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: p.surface,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: isDark ? p.surfaceElevated : const Color(0xFF1E2433),
        contentTextStyle: const TextStyle(
          color: Color(0xFFF5F6FA),
          fontSize: 13.5,
        ),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: isDark ? p.hairline : Colors.transparent),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: p.surfaceElevated,
        hintStyle: TextStyle(color: p.textMuted, fontSize: 14),
        labelStyle: TextStyle(
          color: p.textSecondary,
          fontSize: 13,
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 12,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: p.hairline),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: p.hairline),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(
            color: p.focusBorder,
            width: 1.8,
          ),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: p.red,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          textStyle: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ).copyWith(
          side: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.focused)) {
              return BorderSide(color: p.focusBorder, width: 2.0);
            }
            return BorderSide.none;
          }),
          overlayColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.focused)) {
              return Colors.white.withValues(alpha: 0.16);
            }
            return null;
          }),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: p.textPrimary,
          side: BorderSide(color: p.hairlineStrong),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          textStyle: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ).copyWith(
          side: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.focused)) {
              return BorderSide(color: p.focusBorder, width: 2.0);
            }
            return BorderSide(color: p.hairlineStrong);
          }),
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.focused)) {
              return p.focusFill;
            }
            return null;
          }),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: p.textPrimary,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ).copyWith(
          side: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.focused)) {
              return BorderSide(color: p.focusBorder, width: 1.8);
            }
            return BorderSide.none;
          }),
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.focused)) {
              return p.focusFill;
            }
            return null;
          }),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: ButtonStyle(
          foregroundColor: WidgetStateProperty.all(p.textPrimary),
          shape: WidgetStateProperty.all(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
          side: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.focused)) {
              return BorderSide(color: p.focusBorder, width: 1.8);
            }
            return BorderSide.none;
          }),
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.focused)) {
              return p.focusFill;
            }
            return null;
          }),
        ),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return Colors.white;
          return isDark ? p.textSecondary : Colors.white;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return p.red;
          return isDark ? p.surfaceElevated : const Color(0xFFCBD2DF);
        }),
        trackOutlineColor: WidgetStateProperty.all(
          isDark ? p.hairline : Colors.transparent,
        ),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: p.red,
        inactiveTrackColor: isDark
            ? Colors.white.withValues(alpha: 0.22)
            : const Color(0x330F172A),
        thumbColor: p.red,
        overlayColor: p.red.withValues(alpha: 0.24),
        trackHeight: 3.2,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
      ),
      scrollbarTheme: ScrollbarThemeData(
        thumbColor: WidgetStateProperty.all(
          isDark
              ? Colors.white.withValues(alpha: 0.18)
              : const Color(0x330F172A),
        ),
        radius: const Radius.circular(6),
        thickness: WidgetStateProperty.all(5),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: p.surfaceElevated,
        selectedColor: p.red,
        side: BorderSide(color: p.hairline),
        labelStyle: TextStyle(color: p.textPrimary, fontSize: 12.5),
        secondaryLabelStyle: const TextStyle(
          color: Colors.white,
          fontSize: 12.5,
        ),
        checkmarkColor: Colors.white,
      ),
      textTheme: TextTheme(
        headlineMedium: TextStyle(
          color: p.textPrimary,
          fontSize: 28,
          fontWeight: FontWeight.w800,
          letterSpacing: -0.3,
        ),
        headlineSmall: TextStyle(
          color: p.textPrimary,
          fontSize: 22,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.2,
        ),
        titleLarge: TextStyle(
          color: p.textPrimary,
          fontSize: 18,
          fontWeight: FontWeight.w700,
        ),
        titleMedium: TextStyle(
          color: p.textPrimary,
          fontSize: 15,
          fontWeight: FontWeight.w600,
        ),
        bodyMedium: TextStyle(
          color: p.textSecondary,
          fontSize: 14,
          height: 1.5,
        ),
        bodySmall: TextStyle(
          color: p.textSecondary,
          fontSize: 12,
        ),
      ),
    );
  }
}

/// Fluid, zero-snapshot cinema page transition used across desktop, TV, and
/// Android routes. Eliminates `ZoomPageTransitionsBuilder` full-window GPU
/// snapshot stalls, frozen mid-route frames, and surface scrim flashes.
class KineoPageTransitionsBuilder extends PageTransitionsBuilder {
  const KineoPageTransitionsBuilder();

  @override
  Duration get transitionDuration => const Duration(milliseconds: 260);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 200);

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return _KineoPageTransition(
      animation: animation,
      secondaryAnimation: secondaryAnimation,
      child: child,
    );
  }
}

class _KineoPageTransition extends StatefulWidget {
  const _KineoPageTransition({
    required this.animation,
    required this.secondaryAnimation,
    required this.child,
  });

  final Animation<double> animation;
  final Animation<double> secondaryAnimation;
  final Widget child;

  @override
  State<_KineoPageTransition> createState() => _KineoPageTransitionState();
}

class _KineoPageTransitionState extends State<_KineoPageTransition> {
  static const Cubic _fluidOutCurve = Cubic(0.22, 1.0, 0.36, 1.0);
  static final Animatable<Offset> _enterSlideTween = Tween<Offset>(
    begin: const Offset(0.0, 0.024),
    end: Offset.zero,
  );
  static final Animatable<double> _enterScaleTween = Tween<double>(
    begin: 0.988,
    end: 1.0,
  );
  static final Animatable<double> _exitScaleTween = Tween<double>(
    begin: 1.0,
    end: 0.986,
  );

  late CurvedAnimation _enterFade;
  late CurvedAnimation _enterMotion;
  late CurvedAnimation _exitMotion;
  late Animation<Offset> _enterSlide;
  late Animation<double> _enterScale;
  late Animation<double> _exitScale;

  @override
  void initState() {
    super.initState();
    _initAnimations();
  }

  void _initAnimations() {
    _enterFade = CurvedAnimation(
      parent: widget.animation,
      curve: const Interval(0.0, 0.72, curve: Curves.easeOutCubic),
      reverseCurve: const Interval(0.15, 1.0, curve: Curves.easeInCubic),
    );
    _enterMotion = CurvedAnimation(
      parent: widget.animation,
      curve: _fluidOutCurve,
      reverseCurve: Curves.easeInCubic,
    );
    _exitMotion = CurvedAnimation(
      parent: widget.secondaryAnimation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    _enterSlide = _enterSlideTween.animate(_enterMotion);
    _enterScale = _enterScaleTween.animate(_enterMotion);
    _exitScale = _exitScaleTween.animate(_exitMotion);
  }

  void _disposeAnimations() {
    _enterFade.dispose();
    _enterMotion.dispose();
    _exitMotion.dispose();
  }

  @override
  void didUpdateWidget(covariant _KineoPageTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation ||
        oldWidget.secondaryAnimation != widget.secondaryAnimation) {
      _disposeAnimations();
      _initAnimations();
    }
  }

  @override
  void dispose() {
    _disposeAnimations();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ScaleTransition(
      scale: _exitScale,
      child: FadeTransition(
        opacity: _enterFade,
        child: SlideTransition(
          position: _enterSlide,
          child: ScaleTransition(
            scale: _enterScale,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// Kineo prism emblem + wordmark.
class KineoBrandMark extends StatelessWidget {
  const KineoBrandMark({
    super.key,
    this.logoSize = 30,
    this.showWordmark = true,
    this.fontSize = 18,
  });

  final double logoSize;
  final bool showWordmark;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final p = context.kineo;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final iconCacheSize = (logoSize * dpr).round().clamp(48, 160);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(logoSize * 0.24),
            boxShadow: p.isDark
                ? const []
                : [
                    BoxShadow(
                      color: p.shadowColor,
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(logoSize * 0.24),
            child: Image.asset(
              'assets/logo/kineo_icon.png',
              width: logoSize,
              height: logoSize,
              cacheWidth: iconCacheSize,
              fit: BoxFit.cover,
              filterQuality: FilterQuality.medium,
            ),
          ),
        ),
        if (showWordmark) ...[
          const SizedBox(width: 10),
          Text(
            'Kineo',
            style: TextStyle(
              fontSize: fontSize,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.4,
              color: p.textPrimary,
            ),
          ),
        ],
      ],
    );
  }
}

String formatPlaybackTime(int milliseconds) {
  if (milliseconds <= 0) return '00:00';
  final totalSeconds = milliseconds ~/ 1000;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  if (hours > 0) {
    return '$hours:${two(minutes)}:${two(seconds)}';
  }
  return '${two(minutes)}:${two(seconds)}';
}

String formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var val = bytes.toDouble();
  var idx = 0;
  while (val >= 1024 && idx < units.length - 1) {
    val /= 1024;
    idx++;
  }
  return '${val.toStringAsFixed(val >= 100 ? 0 : 1)} ${units[idx]}';
}
