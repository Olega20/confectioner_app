import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';

import 'data/database_helper.dart';

enum AppStyle { graphite, clean, soft }

extension AppStyleDetails on AppStyle {
  String get title => switch (this) {
        AppStyle.graphite => 'Graphite',
        AppStyle.clean => 'Clean',
        AppStyle.soft => 'Soft',
      };

  String get subtitle => switch (this) {
        AppStyle.graphite => 'Тёмный, контрастный, компактный',
        AppStyle.clean => 'Светлый, строгий, минималистичный',
        AppStyle.soft => 'Тёплый, мягкий, с крупными карточками',
      };

  IconData get icon => switch (this) {
        AppStyle.graphite => Icons.dark_mode_rounded,
        AppStyle.clean => Icons.light_mode_rounded,
        AppStyle.soft => Icons.spa_rounded,
      };
}

class AppThemeController extends ChangeNotifier {
  AppStyle _style = AppStyle.clean;

  AppStyle get style => _style;

  Future<void> load() async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'app_settings',
      columns: ['setting_value'],
      where: 'setting_key = ?',
      whereArgs: ['app_style'],
      limit: 1,
    );
    if (rows.isEmpty) return;

    final saved = rows.first['setting_value']?.toString();
    _style = AppStyle.values.firstWhere(
      (style) => style.name == saved,
      orElse: () => AppStyle.clean,
    );
  }

  Future<void> setStyle(AppStyle style) async {
    if (_style == style) return;
    final db = await DatabaseHelper.instance.database;
    await db.insert(
      'app_settings',
      {'setting_key': 'app_style', 'setting_value': style.name},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    _style = style;
    notifyListeners();
  }
}

ThemeData buildAppTheme(AppStyle style) {
  final isDark = style == AppStyle.graphite;
  final seed = switch (style) {
    AppStyle.graphite => const Color(0xFF27C9B7),
    AppStyle.clean => const Color(0xFF3563E9),
    AppStyle.soft => const Color(0xFFE97845),
  };
  final background = switch (style) {
    AppStyle.graphite => const Color(0xFF101720),
    AppStyle.clean => const Color(0xFFF4F6FA),
    AppStyle.soft => const Color(0xFFF8F2E9),
  };
  final cardColor = switch (style) {
    AppStyle.graphite => const Color(0xFF1B2633),
    AppStyle.clean => Colors.white,
    AppStyle.soft => const Color(0xFFFFFCF7),
  };
  final radius = switch (style) {
    AppStyle.graphite => 13.0,
    AppStyle.clean => 18.0,
    AppStyle.soft => 26.0,
  };
  final colorScheme = ColorScheme.fromSeed(
    seedColor: seed,
    brightness: isDark ? Brightness.dark : Brightness.light,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: isDark ? Brightness.dark : Brightness.light,
    colorScheme: colorScheme,
    scaffoldBackgroundColor: background,
    appBarTheme: AppBarTheme(
      backgroundColor: background,
      foregroundColor: colorScheme.onSurface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        color: colorScheme.onSurface,
        fontSize: 22,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.4,
      ),
    ),
    cardTheme: CardThemeData(
      color: cardColor,
      elevation: style == AppStyle.soft ? 1 : 0,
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
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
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
        minimumSize: const Size(48, 52),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(style == AppStyle.soft ? 22 : radius * 0.8),
        ),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
      ),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius)),
    ),
    listTileTheme: ListTileThemeData(
      minVerticalPadding: style == AppStyle.soft ? 16 : 12,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
    ),
    dialogTheme: DialogThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius + 4)),
    ),
  );
}
