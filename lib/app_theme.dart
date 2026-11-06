import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';

import 'data/database_helper.dart';

enum AppArchitecture { operational, cards, dashboard, expressive }

enum AppStyle {
  graphite,
  clean,
  soft,
  ocean,
  forest,
  sunset,
  lavender,
  midnight,
  mono,
  compact,
}

extension AppStyleDetails on AppStyle {
  AppArchitecture get architecture => switch (this) {
        AppStyle.graphite || AppStyle.compact || AppStyle.mono => AppArchitecture.operational,
        AppStyle.clean || AppStyle.soft || AppStyle.lavender => AppArchitecture.cards,
        AppStyle.ocean || AppStyle.forest => AppArchitecture.dashboard,
        AppStyle.sunset || AppStyle.midnight => AppArchitecture.expressive,
      };

  String get architectureTitle => switch (architecture) {
        AppArchitecture.operational => 'Рабочая',
        AppArchitecture.cards => 'Карточная',
        AppArchitecture.dashboard => 'Панель управления',
        AppArchitecture.expressive => 'Визуальная',
      };

  String get title => switch (this) {
        AppStyle.graphite => 'Graphite',
        AppStyle.clean => 'Clean',
        AppStyle.soft => 'Soft',
        AppStyle.ocean => 'Ocean',
        AppStyle.forest => 'Forest',
        AppStyle.sunset => 'Sunset',
        AppStyle.lavender => 'Lavender',
        AppStyle.midnight => 'Midnight',
        AppStyle.mono => 'Mono',
        AppStyle.compact => 'Compact',
      };

  String get subtitle => switch (this) {
        AppStyle.graphite => 'Тёмный, контрастный, компактный',
        AppStyle.clean => 'Светлый, строгий, минималистичный',
        AppStyle.soft => 'Тёплый, мягкий, с крупными карточками',
        AppStyle.ocean => 'Морская палитра и прохладные оттенки',
        AppStyle.forest => 'Спокойные природные зелёные тона',
        AppStyle.sunset => 'Тёплые коралловые и песочные цвета',
        AppStyle.lavender => 'Нежные сиреневые акценты',
        AppStyle.midnight => 'Глубокий тёмный фон и яркий акцент',
        AppStyle.mono => 'Чёрно-белый деловой минимализм',
        AppStyle.compact => 'Больше места для данных и ввода',
      };

  IconData get icon => switch (this) {
        AppStyle.graphite => Icons.dark_mode_rounded,
        AppStyle.clean => Icons.light_mode_rounded,
        AppStyle.soft => Icons.spa_rounded,
        AppStyle.ocean => Icons.water_rounded,
        AppStyle.forest => Icons.forest_rounded,
        AppStyle.sunset => Icons.wb_twilight_rounded,
        AppStyle.lavender => Icons.local_florist_rounded,
        AppStyle.midnight => Icons.nightlight_round,
        AppStyle.mono => Icons.contrast_rounded,
        AppStyle.compact => Icons.view_compact_alt_rounded,
      };
}

class AppThemeController extends ChangeNotifier {
  AppStyle _style = AppStyle.clean;
  bool? _darkMode;
  Color? _accentColor;

  AppStyle get style => _style;
  bool? get darkMode => _darkMode;
  Color? get accentColor => _accentColor;

  Future<void> load() async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query('app_settings');
    final values = {
      for (final row in rows)
        row['setting_key']?.toString(): row['setting_value']?.toString(),
    };
    final savedStyle = values['app_style'];
    _style = AppStyle.values.firstWhere(
      (style) => style.name == savedStyle,
      orElse: () => AppStyle.clean,
    );
    final savedDarkMode = values['app_dark_mode'];
    _darkMode = savedDarkMode == null ? null : savedDarkMode == 'true';
    final savedAccent = int.tryParse(values['app_accent_color'] ?? '');
    _accentColor = savedAccent == null ? null : Color(savedAccent);
  }

  Future<void> _save(String key, String value) async {
    final db = await DatabaseHelper.instance.database;
    await db.insert(
      'app_settings',
      {'setting_key': key, 'setting_value': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> setStyle(AppStyle style) async {
    if (_style == style) return;
    await _save('app_style', style.name);
    _style = style;
    notifyListeners();
  }

  Future<void> setDarkMode(bool enabled) async {
    if (_darkMode == enabled) return;
    await _save('app_dark_mode', enabled.toString());
    _darkMode = enabled;
    notifyListeners();
  }

  Future<void> setAccentColor(Color color) async {
    final value = color.toARGB32();
    if (_accentColor?.toARGB32() == value) return;
    await _save('app_accent_color', value.toString());
    _accentColor = color;
    notifyListeners();
  }

  Future<void> resetAccentColor() async {
    if (_accentColor == null) return;
    await _save('app_accent_color', '');
    _accentColor = null;
    notifyListeners();
  }
}

class AppLayoutTheme extends ThemeExtension<AppLayoutTheme> {
  const AppLayoutTheme({required this.architecture});

  final AppArchitecture architecture;

  @override
  AppLayoutTheme copyWith({AppArchitecture? architecture}) =>
      AppLayoutTheme(architecture: architecture ?? this.architecture);

  @override
  AppLayoutTheme lerp(ThemeExtension<AppLayoutTheme>? other, double t) {
    if (other is! AppLayoutTheme) return this;
    return t < 0.5 ? this : other;
  }
}

ThemeData buildAppTheme(AppStyle style, {bool? darkMode, Color? accentColor}) {
  final architecture = style.architecture;
  final isDark = darkMode ?? (style == AppStyle.graphite || style == AppStyle.midnight);
  final isCompact = architecture == AppArchitecture.operational;
  final isSpacious = architecture == AppArchitecture.cards;
  final isDashboard = architecture == AppArchitecture.dashboard;
  final isExpressive = architecture == AppArchitecture.expressive;
  final seed = switch (style) {
    AppStyle.graphite => const Color(0xFF27C9B7),
    AppStyle.clean => const Color(0xFF3563E9),
    AppStyle.soft => const Color(0xFFE97845),
    AppStyle.ocean => const Color(0xFF087EAB),
    AppStyle.forest => const Color(0xFF397653),
    AppStyle.sunset => const Color(0xFFD85F45),
    AppStyle.lavender => const Color(0xFF8B69C6),
    AppStyle.midnight => const Color(0xFF8DA7FF),
    AppStyle.mono => const Color(0xFF424750),
    AppStyle.compact => const Color(0xFF168477),
  };
  final styleBackground = switch (style) {
    AppStyle.graphite => const Color(0xFF101720),
    AppStyle.clean => const Color(0xFFF4F6FA),
    AppStyle.soft => const Color(0xFFF8F2E9),
    AppStyle.ocean => const Color(0xFFEAF4F8),
    AppStyle.forest => const Color(0xFFEEF4EC),
    AppStyle.sunset => const Color(0xFFFFF1E9),
    AppStyle.lavender => const Color(0xFFF4F0FA),
    AppStyle.midnight => const Color(0xFF0D1020),
    AppStyle.mono => const Color(0xFFF1F2F3),
    AppStyle.compact => const Color(0xFFF5F8F7),
  };
  final styleCardColor = switch (style) {
    AppStyle.graphite => const Color(0xFF1B2633),
    AppStyle.clean => Colors.white,
    AppStyle.soft => const Color(0xFFFFFCF7),
    AppStyle.ocean => const Color(0xFFF9FDFF),
    AppStyle.forest => const Color(0xFFFCFFFA),
    AppStyle.sunset => const Color(0xFFFFFBF8),
    AppStyle.lavender => const Color(0xFFFFFCFF),
    AppStyle.midnight => const Color(0xFF191E32),
    AppStyle.mono => Colors.white,
    AppStyle.compact => Colors.white,
  };
  final styleIsDark = style == AppStyle.graphite || style == AppStyle.midnight;
  final background = isDark
      ? (styleIsDark ? styleBackground : const Color(0xFF101720))
      : (styleIsDark ? const Color(0xFFF4F6FA) : styleBackground);
  final cardColor = isDark
      ? (styleIsDark ? styleCardColor : const Color(0xFF1B2633))
      : (styleIsDark ? Colors.white : styleCardColor);
  final radius = switch (style) {
    AppStyle.graphite => 13.0,
    AppStyle.clean => 18.0,
    AppStyle.soft => 26.0,
    AppStyle.ocean => 20.0,
    AppStyle.forest => 16.0,
    AppStyle.sunset => 24.0,
    AppStyle.lavender => 22.0,
    AppStyle.midnight => 15.0,
    AppStyle.mono => 8.0,
    AppStyle.compact => 10.0,
  };
  final colorScheme = ColorScheme.fromSeed(
    seedColor: accentColor ?? seed,
    brightness: isDark ? Brightness.dark : Brightness.light,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: isDark ? Brightness.dark : Brightness.light,
    colorScheme: colorScheme,
    extensions: <ThemeExtension<dynamic>>[
      AppLayoutTheme(architecture: architecture),
    ],
    scaffoldBackgroundColor: background,
    appBarTheme: AppBarTheme(
      backgroundColor: background,
      foregroundColor: colorScheme.onSurface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: style == AppStyle.soft || style == AppStyle.sunset,
      titleTextStyle: TextStyle(
        color: colorScheme.onSurface,
        fontSize: isCompact ? 19 : (isExpressive ? 24 : 22),
        fontWeight: FontWeight.w800,
        letterSpacing: -0.4,
      ),
    ),
    cardTheme: CardThemeData(
      color: cardColor,
      elevation: isSpacious || isExpressive ? 2 : (isDashboard ? 1 : 0),
      shadowColor: seed.withValues(alpha: 0.08),
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
        side: BorderSide(
          color: colorScheme.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.65),
        ),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: cardColor,
      isDense: isCompact,
      contentPadding: EdgeInsets.symmetric(
        horizontal: isCompact ? 10 : (isSpacious ? 17 : 14),
        vertical: isCompact ? 7 : (isSpacious ? 14 : 10),
      ),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(radius * 0.75),
        borderSide: BorderSide(color: colorScheme.outlineVariant),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(radius * 0.75),
        borderSide: BorderSide(color: colorScheme.outlineVariant),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(radius * 0.75),
        borderSide: BorderSide(color: colorScheme.primary, width: 1.6),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: Size(44, isCompact ? 36 : (isSpacious ? 50 : (isExpressive ? 48 : 44))),
        padding: EdgeInsets.symmetric(horizontal: isCompact ? 10 : (isSpacious ? 20 : 16), vertical: isCompact ? 6 : 8),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(isCompact ? 7 : (isExpressive ? radius : (isSpacious ? radius * 1.1 : radius * 0.8))),
        ),
        textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: Size(40, isCompact ? 34 : (isSpacious ? 48 : 42)),
        padding: EdgeInsets.symmetric(horizontal: isCompact ? 9 : 14, vertical: isCompact ? 5 : 8),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(isCompact ? 7 : radius * 0.8)),
        textStyle: TextStyle(fontSize: isCompact ? 12 : 13, fontWeight: FontWeight.w700),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: Size(40, isCompact ? 32 : 40),
        padding: EdgeInsets.symmetric(horizontal: isCompact ? 8 : 12, vertical: isCompact ? 4 : 8),
      ),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(isExpressive ? radius + 3 : radius)),
    ),
    listTileTheme: ListTileThemeData(
      dense: isCompact,
      minVerticalPadding: isCompact ? 4 : (isSpacious ? 16 : (isDashboard ? 9 : 11)),
      contentPadding: EdgeInsets.symmetric(horizontal: isCompact ? 9 : (isSpacious ? 18 : 16), vertical: isCompact ? 0 : (isSpacious ? 5 : 2)),
      visualDensity: isCompact ? VisualDensity.compact : (isSpacious ? VisualDensity.comfortable : VisualDensity.standard),
    ),
    dialogTheme: DialogThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius + 4)),
    ),
  );
}
