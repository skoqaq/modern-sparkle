import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

/// MIUIX design tokens.
///
/// Values are taken from the MIUIX edition of the Electron product
/// (`ClashElectron/miuix.css`, itself mapped from compose-miuix-ui Colors.kt) so all three
/// product lines share one visual language: neutral surfaces instead of tinted
/// slate, a single blue accent, hairline dividers, zero elevation, and the
/// variable-weight MiSans scale.
///
/// Field names are deliberately kept stable (`bgCanvas`, `bgSurface`, ...) so the
/// views do not have to be rewritten when the palette moves.
class CmTokens extends ThemeExtension<CmTokens> {
  const CmTokens({
    required this.bgCanvas,
    required this.bgSurface,
    required this.bgSurfaceHigh,
    required this.bgRail,
    required this.inkPrimary,
    required this.inkMuted,
    required this.inkOnAccent,
    required this.accentSignal,
    required this.accentContainer,
    required this.onAccentContainer,
    required this.fieldBg,
    required this.onFieldBg,
    required this.secondary,
    required this.secondaryVariant,
    required this.error,
    required this.errorContainer,
    required this.caution,
    required this.border,
    required this.divider,
    required this.isDark,
  });

  /// Page background (`--mi-surface`).
  final Color bgCanvas;

  /// Card / container background (`--mi-surface-container`).
  final Color bgSurface;

  /// Raised container background (`--mi-surface-container-high`).
  final Color bgSurfaceHigh;

  /// Navigation rail and menu background (`--mbgc`).
  final Color bgRail;

  /// Primary text (`--fgc`).
  final Color inkPrimary;

  /// Secondary text (`--mi-muted`, an alpha ink in MIUIX).
  final Color inkMuted;

  /// Text on the accent (`--mi-on-primary`).
  final Color inkOnAccent;

  /// The one accent colour (`--mi-primary`).
  final Color accentSignal;

  /// Selected / active background (`--mi-tertiary-container`).
  final Color accentContainer;

  /// Selected / active foreground (`--mi-on-tertiary-container`).
  final Color onAccentContainer;

  /// Hover and input field background (`--mi-field`).
  final Color fieldBg;

  /// Foreground on [fieldBg] (`--mi-on-secondary-variant`).
  final Color onFieldBg;

  /// Muted fill for switch tracks and secondary chips (`--mi-secondary`).
  final Color secondary;

  /// Control wells and segmented-control containers (`--mi-secondary-variant`).
  final Color secondaryVariant;

  final Color error;
  final Color errorContainer;
  final Color caution;

  /// Structural border (`--mi-outline`).
  final Color border;

  /// In-card separator (`--mi-divider`), lighter than [border] in light mode.
  final Color divider;

  final bool isDark;

  static const light = CmTokens(
    bgCanvas: Color(0xFFF7F7F7),
    bgSurface: Color(0xFFFFFFFF),
    bgSurfaceHigh: Color(0xFFE8E8E8),
    bgRail: Color(0xFFF0F0F0),
    inkPrimary: Color(0xFF000000),
    inkMuted: Color(0x99000000),
    inkOnAccent: Color(0xFFFFFFFF),
    accentSignal: Color(0xFF3482FF),
    accentContainer: Color(0xFFEAF2FF),
    onAccentContainer: Color(0xFF3482FF),
    fieldBg: Color(0xFFF0F0F0),
    onFieldBg: Color(0xFF303030),
    secondary: Color(0xFFE6E6E6),
    secondaryVariant: Color(0xFFF0F0F0),
    error: Color(0xFFE94634),
    errorContainer: Color(0xFFFDF6F4),
    caution: Color(0xFFC77700),
    border: Color(0xFFD9D9D9),
    divider: Color(0xFFE0E0E0),
    isDark: false,
  );

  static const dark = CmTokens(
    bgCanvas: Color(0xFF000000),
    bgSurface: Color(0xFF242424),
    bgSurfaceHigh: Color(0xFF2D2D2D),
    bgRail: Color(0xFF141414),
    inkPrimary: Color(0xFFF2F2F2),
    inkMuted: Color(0x80FFFFFF),
    inkOnAccent: Color(0xFFFFFFFF),
    accentSignal: Color(0xFF277AF7),
    accentContainer: Color(0xFF2B3B54),
    onAccentContainer: Color(0xFF4788FF),
    fieldBg: Color(0xFF2D2D2D),
    onFieldBg: Color(0xFFD9D9D9),
    secondary: Color(0xFF505050),
    secondaryVariant: Color(0xFF434343),
    error: Color(0xFFF12522),
    errorContainer: Color(0xFF2E0603),
    caution: Color(0xFFE8A849),
    border: Color(0xFF404040),
    divider: Color(0xFF393939),
    isDark: true,
  );

  static CmTokens of(BuildContext context) =>
      Theme.of(context).extension<CmTokens>() ??
      (Theme.of(context).brightness == Brightness.dark ? dark : light);

  @override
  CmTokens copyWith({
    Color? bgCanvas,
    Color? bgSurface,
    Color? bgSurfaceHigh,
    Color? bgRail,
    Color? inkPrimary,
    Color? inkMuted,
    Color? inkOnAccent,
    Color? accentSignal,
    Color? accentContainer,
    Color? onAccentContainer,
    Color? fieldBg,
    Color? onFieldBg,
    Color? secondary,
    Color? secondaryVariant,
    Color? error,
    Color? errorContainer,
    Color? caution,
    Color? border,
    Color? divider,
    bool? isDark,
  }) => CmTokens(
    bgCanvas: bgCanvas ?? this.bgCanvas,
    bgSurface: bgSurface ?? this.bgSurface,
    bgSurfaceHigh: bgSurfaceHigh ?? this.bgSurfaceHigh,
    bgRail: bgRail ?? this.bgRail,
    inkPrimary: inkPrimary ?? this.inkPrimary,
    inkMuted: inkMuted ?? this.inkMuted,
    inkOnAccent: inkOnAccent ?? this.inkOnAccent,
    accentSignal: accentSignal ?? this.accentSignal,
    accentContainer: accentContainer ?? this.accentContainer,
    onAccentContainer: onAccentContainer ?? this.onAccentContainer,
    fieldBg: fieldBg ?? this.fieldBg,
    onFieldBg: onFieldBg ?? this.onFieldBg,
    secondary: secondary ?? this.secondary,
    secondaryVariant: secondaryVariant ?? this.secondaryVariant,
    error: error ?? this.error,
    errorContainer: errorContainer ?? this.errorContainer,
    caution: caution ?? this.caution,
    border: border ?? this.border,
    divider: divider ?? this.divider,
    isDark: isDark ?? this.isDark,
  );

  @override
  CmTokens lerp(covariant ThemeExtension<CmTokens>? other, double t) {
    if (other is! CmTokens) return this;
    return CmTokens(
      bgCanvas: Color.lerp(bgCanvas, other.bgCanvas, t)!,
      bgSurface: Color.lerp(bgSurface, other.bgSurface, t)!,
      bgSurfaceHigh: Color.lerp(bgSurfaceHigh, other.bgSurfaceHigh, t)!,
      bgRail: Color.lerp(bgRail, other.bgRail, t)!,
      inkPrimary: Color.lerp(inkPrimary, other.inkPrimary, t)!,
      inkMuted: Color.lerp(inkMuted, other.inkMuted, t)!,
      inkOnAccent: Color.lerp(inkOnAccent, other.inkOnAccent, t)!,
      accentSignal: Color.lerp(accentSignal, other.accentSignal, t)!,
      accentContainer: Color.lerp(accentContainer, other.accentContainer, t)!,
      onAccentContainer: Color.lerp(
        onAccentContainer,
        other.onAccentContainer,
        t,
      )!,
      fieldBg: Color.lerp(fieldBg, other.fieldBg, t)!,
      onFieldBg: Color.lerp(onFieldBg, other.onFieldBg, t)!,
      secondary: Color.lerp(secondary, other.secondary, t)!,
      secondaryVariant: Color.lerp(
        secondaryVariant,
        other.secondaryVariant,
        t,
      )!,
      error: Color.lerp(error, other.error, t)!,
      errorContainer: Color.lerp(errorContainer, other.errorContainer, t)!,
      caution: Color.lerp(caution, other.caution, t)!,
      border: Color.lerp(border, other.border, t)!,
      divider: Color.lerp(divider, other.divider, t)!,
      isDark: t < 0.5 ? isDark : other.isDark,
    );
  }
}

class CmTheme {
  /// MIUIX raises every surface to 16px and every control to 12px.
  static const double panelRadius = 16.0;
  static const double controlRadius = 12.0;
  static const double chipRadius = 10.0;
  static const double iconRadius = 8.0;
  static const double segmentRadius = 11.0;
  static const double trackRadius = 14.0;
  static const double pillRadius = 999.0;

  static const double railWidth = 172.0;
  static const double titlebarHeight = 28.0;
  static const double pageHeaderHeight = 64.0;
  static const double mobileBreakpoint = 640.0;

  /// MIUIX control height (inputs, buttons, icon buttons).
  static const double controlHeight = 38.0;

  /// MIUIX menu item minimum height and the connection row height.
  static const double menuItemMinHeight = 34.0;
  static const double listRowHeight = 54.0;

  /// MIUIX uses `clamp(16px, 2.6vw, 32px)` for the content gutter.
  static double gutter(double viewportWidth) =>
      (viewportWidth * 0.026).clamp(16.0, 32.0);

  static List<String> fontFallback({bool? isLinuxOverride}) {
    final linux = isLinuxOverride ?? Platform.isLinux;
    return [
      'MiSans',
      'TwemojiMozilla',
      if (Platform.isWindows) 'Segoe UI Emoji',
      if (Platform.isAndroid) 'Noto Color Emoji',
      if (linux) 'Noto Color Emoji',
      if (Platform.isWindows) 'Segoe UI',
      if (!Platform.isWindows) 'Noto Sans CJK SC',
    ];
  }

  static TextStyle tabular(TextStyle base) =>
      base.copyWith(fontFeatures: const [ui.FontFeature.tabularFigures()]);

  static ThemeData build({
    required bool dark,
    String customFontFamily = '',
    bool? isLinuxOverride,
    Color? dynamicAccent,
    Color? dynamicAccentContainer,
    Color? dynamicOnAccentContainer,
    Color? dynamicOnPrimary,
  }) {
    var tokens = dark ? CmTokens.dark : CmTokens.light;
    // Material You parity: recolor the accent family from the system
    // dynamic palette; the neutral surfaces keep the MIUIX look.
    if (dynamicAccent != null) {
      tokens = tokens.copyWith(
        accentSignal: dynamicAccent,
        accentContainer: dynamicAccentContainer,
        onAccentContainer: dynamicOnAccentContainer,
        inkOnAccent: dynamicOnPrimary,
        secondary: dynamicAccent,
        secondaryVariant: dynamicAccentContainer,
      );
    }
    final family = customFontFamily.trim().isNotEmpty
        ? customFontFamily.trim()
        : 'MiSans';
    final fallback = fontFallback(isLinuxOverride: isLinuxOverride);

    final baseScheme = ColorScheme(
      brightness: dark ? Brightness.dark : Brightness.light,
      primary: tokens.accentSignal,
      onPrimary: tokens.inkOnAccent,
      secondary: tokens.accentContainer,
      onSecondary: tokens.onAccentContainer,
      tertiary: tokens.caution,
      onTertiary: Colors.white,
      error: tokens.error,
      onError: Colors.white,
      errorContainer: tokens.errorContainer,
      onErrorContainer: tokens.error,
      surface: tokens.bgSurface,
      onSurface: tokens.inkPrimary,
      surfaceContainerHighest: tokens.bgSurfaceHigh,
      onSurfaceVariant: tokens.inkMuted,
      outline: tokens.border,
      outlineVariant: tokens.divider,
    );

    // MIUIX sets `font-weight: 330` on the body and 540-600 on headings, which
    // only works because MiSans ships as a variable font.
    const wBody = TextStyle(fontVariations: [ui.FontVariation('wght', 330)]);
    const wMedium = TextStyle(fontVariations: [ui.FontVariation('wght', 500)]);
    const wTitle = TextStyle(fontVariations: [ui.FontVariation('wght', 540)]);
    const wSemi = TextStyle(fontVariations: [ui.FontVariation('wght', 560)]);

    final textTheme =
        TextTheme(
          headlineSmall: wSemi.copyWith(
            fontSize: 20,
            fontWeight: FontWeight.w600,
            letterSpacing: -0.4,
            color: tokens.inkPrimary,
          ),
          titleLarge: wSemi.copyWith(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: tokens.inkPrimary,
          ),
          titleMedium: wTitle.copyWith(
            fontSize: 15,
            fontWeight: FontWeight.w500,
            letterSpacing: -0.375,
            color: tokens.inkPrimary,
          ),
          titleSmall: wSemi.copyWith(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: tokens.inkPrimary,
          ),
          bodyLarge: wBody.copyWith(
            fontSize: 15,
            fontWeight: FontWeight.w400,
            color: tokens.inkPrimary,
          ),
          bodyMedium: wBody.copyWith(
            fontSize: 14,
            fontWeight: FontWeight.w400,
            color: tokens.inkPrimary,
          ),
          bodySmall: wBody.copyWith(
            fontSize: 12,
            fontWeight: FontWeight.w400,
            color: tokens.inkMuted,
          ),
          labelLarge: wSemi.copyWith(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: tokens.inkPrimary,
          ),
          labelMedium: wMedium.copyWith(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: tokens.inkMuted,
          ),
          labelSmall: wMedium.copyWith(
            fontSize: 11,
            fontWeight: FontWeight.w500,
            color: tokens.inkMuted,
          ),
        ).apply(
          fontFamily: family,
          fontFamilyFallback: fallback,
          bodyColor: tokens.inkPrimary,
          displayColor: tokens.inkPrimary,
        );

    // MIUIX flattens everything: `box-shadow: none` on buttons and segments, so
    // no component may introduce elevation.
    final panelShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(panelRadius),
      side: BorderSide(color: tokens.border),
    );

    return ThemeData(
      useMaterial3: true,
      brightness: dark ? Brightness.dark : Brightness.light,
      colorScheme: baseScheme,
      scaffoldBackgroundColor: tokens.bgCanvas,
      canvasColor: tokens.bgCanvas,
      cardColor: tokens.bgSurface,
      dividerColor: tokens.divider,
      fontFamily: family,
      fontFamilyFallback: fallback,
      textTheme: textTheme,
      cardTheme: CardThemeData(
        elevation: 0,
        color: tokens.bgSurface,
        margin: EdgeInsets.zero,
        shape: panelShape,
      ),
      dialogTheme: DialogThemeData(
        elevation: 0,
        backgroundColor: tokens.bgSurface,
        surfaceTintColor: Colors.transparent,
        shape: panelShape,
      ),
      snackBarTheme: SnackBarThemeData(
        elevation: 0,
        behavior: SnackBarBehavior.floating,
        backgroundColor: tokens.bgSurfaceHigh,
        contentTextStyle: textTheme.bodyMedium?.copyWith(
          color: tokens.inkPrimary,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(controlRadius),
        ),
      ),
      dividerTheme: DividerThemeData(
        color: tokens.divider,
        thickness: 1,
        space: 1,
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: tokens.bgSurfaceHigh,
          borderRadius: BorderRadius.circular(controlRadius),
          border: Border.all(color: tokens.border),
        ),
        textStyle: TextStyle(fontSize: 12, color: tokens.inkPrimary),
      ),
      extensions: [tokens],
    );
  }
}
