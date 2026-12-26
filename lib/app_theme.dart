import 'package:material_ui/material_ui.dart';
import 'package:sqflite/sqflite.dart';

import 'data/database_helper.dart';

class AppThemeController extends ChangeNotifier {
  bool? _darkMode;
  Color? _accentColor;

  bool? get darkMode => _darkMode;
  Color? get accentColor => _accentColor;

  Future<void> load() async {
    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'app_settings',
      columns: ['setting_key', 'setting_value'],
      where: 'setting_key IN (?, ?)',
      whereArgs: ['app_dark_mode', 'app_accent_color'],
    );
    final values = {
      for (final row in rows)
        row['setting_key']?.toString(): row['setting_value']?.toString(),
    };
    final savedDarkMode = values['app_dark_mode'];
    _darkMode = savedDarkMode == null ? null : savedDarkMode == 'true';
    final savedAccent = int.tryParse(values['app_accent_color'] ?? '');
    _accentColor = savedAccent == null ? null : Color(savedAccent);
  }

  Future<void> _save(String key, String value) async {
    final db = await DatabaseHelper.instance.database;
    await db.insert('app_settings', {
      'setting_key': key,
      'setting_value': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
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

ThemeData buildAppTheme({required bool darkMode, Color? accentColor}) {
  final brightness = darkMode ? Brightness.dark : Brightness.light;
  final colorScheme = ColorScheme.fromSeed(
    seedColor: accentColor ?? const Color(0xFF3563E9),
    brightness: brightness,
  );
  final background = darkMode
      ? const Color(0xFF101720)
      : const Color(0xFFF4F6FA);
  final surface = darkMode ? const Color(0xFF1B2633) : Colors.white;

  final baseTextTheme = ThemeData(brightness: brightness).textTheme.apply(
    bodyColor: colorScheme.onSurface,
    displayColor: colorScheme.onSurface,
  );
  final textTheme = baseTextTheme.copyWith(
    headlineSmall: baseTextTheme.headlineSmall?.copyWith(
      fontSize: 24,
      fontWeight: FontWeight.w700,
      letterSpacing: -0.4,
    ),
    titleLarge: baseTextTheme.titleLarge?.copyWith(
      fontSize: 20,
      fontWeight: FontWeight.w700,
      letterSpacing: -0.2,
    ),
    titleMedium: baseTextTheme.titleMedium?.copyWith(
      fontSize: 16,
      fontWeight: FontWeight.w600,
    ),
    bodyLarge: baseTextTheme.bodyLarge?.copyWith(
      fontSize: 16,
      fontWeight: FontWeight.w400,
    ),
    bodyMedium: baseTextTheme.bodyMedium?.copyWith(
      fontSize: 14,
      fontWeight: FontWeight.w400,
    ),
    labelLarge: baseTextTheme.labelLarge?.copyWith(
      fontSize: 14,
      fontWeight: FontWeight.w600,
    ),
  );

  return ThemeData(
    useMaterial3: true,
    fontFamily: 'Roboto',
    textTheme: textTheme,
    brightness: brightness,
    colorScheme: colorScheme,
    scaffoldBackgroundColor: background,
    appBarTheme: AppBarTheme(
      backgroundColor: background,
      foregroundColor: colorScheme.onSurface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      titleTextStyle: TextStyle(
        fontFamily: 'Roboto',
        color: colorScheme.onSurface,
        fontSize: 20,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.3,
      ),
    ),
    cardTheme: CardThemeData(
      color: surface,
      elevation: 0,
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: colorScheme.outlineVariant.withValues(
            alpha: darkMode ? 0.35 : 0.65,
          ),
        ),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: surface,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colorScheme.outlineVariant),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colorScheme.outlineVariant),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colorScheme.primary, width: 1.6),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(
          fontFamily: 'Roboto',
          fontSize: 14,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(
          fontFamily: 'Roboto',
          fontSize: 14,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        textStyle: const TextStyle(
          fontFamily: 'Roboto',
          fontSize: 14,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
    listTileTheme: const ListTileThemeData(
      minVerticalPadding: 8,
      contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 2),
    ),
    dialogTheme: DialogThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      backgroundColor: surface,
      titleTextStyle: textTheme.titleLarge?.copyWith(
        fontFamily: 'Roboto',
        color: colorScheme.onSurface,
      ),
    ),
  );
}
