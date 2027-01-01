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
    required this.android,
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

  final bool android;

  final bool isDark;

  /// Card shadow of the reference design: hairline-free cards floating on a
  /// soft shadow (CFW `box-shadow`, CMFA elevated Material cards).
  List<BoxShadow> get surfaceShadows => isDark
      ? const [
          BoxShadow(
            color: Color(0x40000000),
            blurRadius: 6,
            offset: Offset(0, 2),
          ),
        ]
      : const [
          BoxShadow(
            color: Color(0x14000000),
            blurRadius: 4,
            offset: Offset(0, 1),
          ),
        ];

  double get surfaceRadius => android ? 8.0 : 10.0;

  static const cfwLight = CmTokens(
    bgCanvas: Color(0xFFFFFFFF),
    bgSurface: Color(0xFFFFFFFF),
    bgSurfaceHigh: Color(0xFFF0F0F0),
    bgRail: Color(0xFFF5F5F5),
    inkPrimary: Color(0xFF000000),
    inkMuted: Color(0x8A000000),
    inkOnAccent: Color(0xFFFFFFFF),
    accentSignal: Color(0xFF41B883),
    accentContainer: Color(0xFFE6F5EE),
    onAccentContainer: Color(0xFF1D7A55),
    fieldBg: Color(0xFFF5F5F5),
    onFieldBg: Color(0xFF303030),
    secondary: Color(0xFFE6E6E6),
    secondaryVariant: Color(0xFFF0F0F0),
    error: Color(0xFFD33928),
    errorContainer: Color(0xFFFBEEEC),
    caution: Color(0xFFC77700),
    border: Color(0xFFDCDCDC),
    divider: Color(0xFFE8E8E8),
    android: false,
    isDark: false,
  );

  // The original CFW dark theme tints surfaces slate instead of going neutral.
  static const cfwDark = CmTokens(
    bgCanvas: Color(0xFF2C2A38),
    bgSurface: Color(0xFF383645),
    bgSurfaceHigh: Color(0xFF444152),
    bgRail: Color(0xFF42424E),
    inkPrimary: Color(0xFFFFFFFF),
    inkMuted: Color(0x99FFFFFF),
    inkOnAccent: Color(0xFFFFFFFF),
    accentSignal: Color(0xFF41B883),
    accentContainer: Color(0xFF2E4A3E),
    onAccentContainer: Color(0xFF7FE3B4),
    fieldBg: Color(0xFF444152),
    onFieldBg: Color(0xFFD9D9D9),
    secondary: Color(0xFF504E5C),
    secondaryVariant: Color(0xFF444152),
    error: Color(0xFFF55D5D),
    errorContainer: Color(0xFF3E2530),
    caution: Color(0xFFE8A849),
    border: Color(0xFF554F4F),
    divider: Color(0xFF4A4656),
    android: false,
    isDark: true,
  );

  // Clash Meta for Android: navy accent on #FAFAFA, blue on #121212.
  static const cmfaLight = CmTokens(
    bgCanvas: Color(0xFFFAFAFA),
    bgSurface: Color(0xFFFFFFFF),
    bgSurfaceHigh: Color(0xFFF0F0F0),
    bgRail: Color(0xFFFAFAFA),
    inkPrimary: Color(0xFF000000),
    inkMuted: Color(0x8A000000),
    inkOnAccent: Color(0xFFFFFFFF),
    accentSignal: Color(0xFF1E4376),
    accentContainer: Color(0xFFE3EAF5),
    onAccentContainer: Color(0xFF1E4376),
    fieldBg: Color(0xFFF0F0F0),
    onFieldBg: Color(0xFF303030),
    secondary: Color(0xFFE0E0E0),
    secondaryVariant: Color(0xFFF0F0F0),
    error: Color(0xFFB00020),
    errorContainer: Color(0xFFFCE8E6),
    caution: Color(0xFFC77700),
    border: Color(0xFFE0E0E0),
    divider: Color(0xFFE8E8E8),
    android: true,
    isDark: false,
  );

  static const cmfaDark = CmTokens(
    bgCanvas: Color(0xFF121212),
    bgSurface: Color(0xFF202020),
    bgSurfaceHigh: Color(0xFF2A2A2A),
    bgRail: Color(0xFF121212),
    inkPrimary: Color(0xFFF2F2F2),
    inkMuted: Color(0x99FFFFFF),
    inkOnAccent: Color(0xFFFFFFFF),
    accentSignal: Color(0xFF1976D2),
    accentContainer: Color(0xFF1E3A5C),
    onAccentContainer: Color(0xFF64A5E8),
    fieldBg: Color(0xFF2A2A2A),
    onFieldBg: Color(0xFFD9D9D9),
    secondary: Color(0xFF3A3A3A),
    secondaryVariant: Color(0xFF2A2A2A),
    error: Color(0xFFCF6679),
    errorContainer: Color(0xFF3A1216),
    caution: Color(0xFFE8A849),
    border: Color(0xFF3A3A3A),
    divider: Color(0xFF2E2E2E),
    android: true,
    isDark: true,
  );

  /// Light/dark tokens for the platform skin: desktop renders the original
  /// Clash for Windows look, Android renders the Clash Meta for Android look.
  static CmTokens forSkin({required bool android, required bool dark}) =>
      android ? (dark ? cmfaDark : cmfaLight) : (dark ? cfwDark : cfwLight);

  static CmTokens of(BuildContext context) =>
      Theme.of(context).extension<CmTokens>() ??
      (Theme.of(context).brightness == Brightness.dark ? cfwDark : cfwLight);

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
    bool? android,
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
    android: android ?? this.android,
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
      android: t < 0.5 ? android : other.android,
      isDark: t < 0.5 ? isDark : other.isDark,
    );
  }
}

class CmTheme {
  // Material 2 scales: modest card radii, small control radii — the original
  // CFW and CMFA both use this vocabulary.
  static const double panelRadius = 10.0;
  static const double controlRadius = 6.0;
  static const double chipRadius = 6.0;
  static const double iconRadius = 8.0;
  static const double segmentRadius = 6.0;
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
    required bool android,
    String customFontFamily = '',
    bool? isLinuxOverride,
    Color? dynamicAccent,
    Color? dynamicAccentContainer,
    Color? dynamicOnAccentContainer,
    Color? dynamicOnPrimary,
  }) {
    var tokens = CmTokens.forSkin(android: android, dark: dark);
    // Material You parity on Android: recolor the accent family from the
    // system dynamic palette; the surfaces keep the skin look.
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

    // The reference designs separate cards with a soft shadow instead of a
    // hairline border (CFW: `box-shadow` on white cards; CMFA: elevated
    // Material cards), so CmSurface follows the skin.
    final cardShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(android ? 8.0 : panelRadius),
    );

    // Both reference designs are Material 2 apps: flat controls, compact
    // desktop density, comfortable touch targets on phones.
    return ThemeData(
      useMaterial3: false,
      brightness: dark ? Brightness.dark : Brightness.light,
      visualDensity: android ? VisualDensity.standard : VisualDensity.compact,
      colorScheme: baseScheme,
      focusColor: tokens.accentSignal.withValues(alpha: 0.20),
      hoverColor: tokens.accentSignal.withValues(alpha: 0.08),
      highlightColor: tokens.accentSignal.withValues(alpha: 0.12),
      splashColor: tokens.accentSignal.withValues(alpha: 0.16),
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
        shape: cardShape,
      ),
      dialogTheme: DialogThemeData(
        elevation: 0,
        backgroundColor: tokens.bgSurface,
        surfaceTintColor: Colors.transparent,
        shape: cardShape,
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
