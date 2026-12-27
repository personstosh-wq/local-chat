import 'package:flutter/material.dart';

/// Shared colour-theme catalog (same list in Field Notes, News Scout and
/// Casebook). Each theme is a Material 3 seed colour plus a
/// light/dark/system choice; a few force a background (true black for OLED,
/// cream for the paper look).
class ColorTheme {
  final String key;
  final String label;
  final String blurb;
  final Color seed;
  final ThemeMode mode;
  final Color? darkBackground;
  final Color? lightBackground;
  final bool highContrast;

  /// For an e-ink screen (the Mudita Kompakt): two tones only, a line round everything that was a shade,
  /// no ripples, no shadows, and a new page simply appears.
  final bool eink;

  const ColorTheme({
    required this.key,
    required this.label,
    required this.blurb,
    required this.seed,
    this.mode = ThemeMode.system,
    this.darkBackground,
    this.lightBackground,
    this.highContrast = false,
    this.eink = false,
  });

  static const List<ColorTheme> shared = [
    ColorTheme(key: 'system_blue', label: 'System Blue', blurb: 'Follows the device light/dark setting', seed: Colors.blue),
    ColorTheme(key: 'daylight', label: 'Daylight', blurb: 'Always light, blue accents', seed: Colors.blue, mode: ThemeMode.light),
    ColorTheme(key: 'dark_blue', label: 'Dark Blue', blurb: 'Always dark, blue accents', seed: Colors.blue, mode: ThemeMode.dark),
    ColorTheme(key: 'midnight', label: 'Midnight OLED', blurb: 'True black background, indigo accents', seed: Colors.indigo, mode: ThemeMode.dark, darkBackground: Colors.black),
    ColorTheme(key: 'slate', label: 'Newsroom Slate', blurb: 'Dark blue-grey, low glare', seed: Colors.blueGrey, mode: ThemeMode.dark),
    ColorTheme(key: 'paper', label: 'Paper', blurb: 'Cream background, sepia accents', seed: Colors.brown, mode: ThemeMode.light, lightBackground: Color(0xFFF7F1E3)),
    ColorTheme(key: 'forest', label: 'Forest', blurb: 'Dark green', seed: Color(0xFF2E7D32), mode: ThemeMode.dark),
    ColorTheme(key: 'amber', label: 'Amber Night', blurb: 'Dark with warm amber accents', seed: Colors.amber, mode: ThemeMode.dark),
    ColorTheme(key: 'crimson', label: 'Crimson', blurb: 'Dark with deep red accents', seed: Color(0xFFB71C1C), mode: ThemeMode.dark),
    ColorTheme(key: 'lavender', label: 'Lavender', blurb: 'Light with purple accents', seed: Colors.deepPurple, mode: ThemeMode.light),
    ColorTheme(key: 'eink', label: 'E-ink', blurb: 'Black on white, no color, nothing moves', seed: Colors.black, mode: ThemeMode.light, eink: true),
    ColorTheme(key: 'eink_night', label: 'E-ink night', blurb: 'White on black, no color, nothing moves', seed: Colors.black, mode: ThemeMode.dark, eink: true),
    ColorTheme(key: 'high_contrast', label: 'High Contrast', blurb: 'Black background, yellow accents, white text', seed: Colors.yellow, mode: ThemeMode.dark, darkBackground: Colors.black, highContrast: true),
  ];

  static ColorTheme? find(String? key) {
    for (final t in shared) {
      if (t.key == key) return t;
    }
    return null;
  }

  ColorScheme lightScheme() {
    var s = ColorScheme.fromSeed(seedColor: seed, brightness: Brightness.light);
    if (lightBackground != null) {
      s = s.copyWith(surface: lightBackground, surfaceContainerLowest: lightBackground);
    }
    return s;
  }

  ColorScheme darkScheme() {
    var s = ColorScheme.fromSeed(seedColor: seed, brightness: Brightness.dark);
    if (darkBackground != null) {
      s = s.copyWith(surface: darkBackground, surfaceContainerLowest: darkBackground);
    }
    if (highContrast) {
      s = s.copyWith(
        primary: Colors.yellow,
        onPrimary: Colors.black,
        secondary: Colors.yellowAccent,
        onSecondary: Colors.black,
        tertiary: Colors.yellowAccent,
        onSurface: Colors.white,
        onSurfaceVariant: Colors.white,
        outline: Colors.white,
        outlineVariant: Colors.white70,
      );
    }
    return s;
  }

  ThemeData light() => eink ? einkTheme(Colors.black, Colors.white, Brightness.light) : _light();
  ThemeData dark() => eink ? einkTheme(Colors.white, Colors.black, Brightness.dark) : _dark();

  ThemeData _light() => ThemeData(
        useMaterial3: true,
        brightness: Brightness.light,
        colorScheme: lightScheme(),
        scaffoldBackgroundColor: lightBackground,
      );

  ThemeData _dark() => ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorScheme: darkScheme(),
        scaffoldBackgroundColor: darkBackground,
        dividerColor: highContrast ? Colors.white54 : null,
      );
}

/// E-ink: a new page simply appears. Slides and fades leave ghost trails.
class _NoTransitions extends PageTransitionsBuilder {
  const _NoTransitions();
  @override
  Widget buildTransitions<T>(PageRoute<T> route, BuildContext context, Animation<double> animation,
          Animation<double> secondaryAnimation, Widget child) =>
      child;
}

/// The whole app in two tones: [ink] on [paper]. Everything Material would shade is paper with an ink line,
/// everything it would tint is solid ink with paper writing.
ThemeData einkTheme(Color ink, Color paper, Brightness brightness) {
  const none = Colors.transparent;
  final scheme = ColorScheme(
    brightness: brightness,
    primary: ink,
    onPrimary: paper,
    primaryContainer: ink,
    onPrimaryContainer: paper,
    secondary: ink,
    onSecondary: paper,
    secondaryContainer: ink,
    onSecondaryContainer: paper,
    tertiary: ink,
    onTertiary: paper,
    tertiaryContainer: ink,
    onTertiaryContainer: paper,
    error: ink,
    onError: paper,
    errorContainer: paper,
    onErrorContainer: ink,
    surface: paper,
    onSurface: ink,
    onSurfaceVariant: ink,
    outline: ink,
    outlineVariant: ink,
    shadow: none,
    inverseSurface: ink,
    onInverseSurface: paper,
    inversePrimary: paper,
    surfaceTint: none,
    surfaceDim: paper,
    surfaceBright: paper,
    surfaceContainerLowest: paper,
    surfaceContainerLow: paper,
    surfaceContainer: paper,
    surfaceContainerHigh: paper,
    surfaceContainerHighest: paper,
  );
  final edge = BorderSide(color: ink, width: 1);
  final box = RoundedRectangleBorder(borderRadius: BorderRadius.circular(6), side: edge);
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: paper,
    canvasColor: paper,
    dividerColor: ink,
    splashFactory: NoSplash.splashFactory,
    splashColor: none,
    highlightColor: none,
    hoverColor: none,
    focusColor: none,
    pageTransitionsTheme: const PageTransitionsTheme(builders: {
      TargetPlatform.android: _NoTransitions(),
      TargetPlatform.windows: _NoTransitions(),
      TargetPlatform.linux: _NoTransitions(),
    }),
    appBarTheme: AppBarTheme(
      backgroundColor: paper,
      foregroundColor: ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: none,
      shape: Border(bottom: edge),
      iconTheme: IconThemeData(color: ink),
    ),
    cardTheme: CardTheme(color: paper, elevation: 0, shadowColor: none, surfaceTintColor: none, shape: box),
    dialogTheme: DialogTheme(
        backgroundColor: paper,
        elevation: 0,
        surfaceTintColor: none,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6), side: BorderSide(color: ink, width: 1.5))),
    popupMenuTheme: PopupMenuThemeData(color: paper, elevation: 0, surfaceTintColor: none, shape: box),
    bottomSheetTheme: BottomSheetThemeData(backgroundColor: paper, elevation: 0, surfaceTintColor: none, shape: box),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: paper,
      elevation: 0,
      surfaceTintColor: none,
      indicatorColor: ink,
      iconTheme: WidgetStateProperty.resolveWith(
          (states) => IconThemeData(color: states.contains(WidgetState.selected) ? paper : ink, size: 22)),
    ),
    snackBarTheme: SnackBarThemeData(backgroundColor: ink, contentTextStyle: TextStyle(color: paper), elevation: 0),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: ink, foregroundColor: paper, elevation: 0, focusElevation: 0, hoverElevation: 0, highlightElevation: 0),
    // What is chosen is solid ink with paper writing; what is not is paper with an ink line.
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? ink : paper),
        foregroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? paper : ink),
        iconColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? paper : ink),
        side: WidgetStatePropertyAll(edge),
      ),
    ),
    chipTheme: ChipThemeData(backgroundColor: paper, selectedColor: ink, checkmarkColor: paper, side: edge, elevation: 0, pressElevation: 0),
    dividerTheme: DividerThemeData(color: ink, thickness: 1),
    iconTheme: IconThemeData(color: ink),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: ink, linearTrackColor: paper, circularTrackColor: paper),
    textSelectionTheme: TextSelectionThemeData(cursorColor: ink, selectionColor: ink.withAlpha(70), selectionHandleColor: ink),
  );
}
