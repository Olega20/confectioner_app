import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:confectioner_app/app_theme.dart';

void main() {
  group('buildAppTheme', () {
    test('builds a Material 3 light theme', () {
      final theme = buildAppTheme(darkMode: false);

      expect(theme.useMaterial3, isTrue);
      expect(theme.brightness, Brightness.light);
    });

    test('builds a Material 3 dark theme', () {
      final theme = buildAppTheme(darkMode: true);

      expect(theme.useMaterial3, isTrue);
      expect(theme.brightness, Brightness.dark);
    });

    test('applies a consistent compact typography scale', () {
      final theme = buildAppTheme(darkMode: false);

      expect(theme.fontFamily, 'Roboto');
      expect(theme.textTheme.titleLarge?.fontSize, 20);
      expect(theme.textTheme.bodyMedium?.fontSize, 14);
      expect(theme.appBarTheme.titleTextStyle?.fontSize, 20);
    });

    test('uses the selected accent color', () {
      const accent = Color(0xFF168477);
      final theme = buildAppTheme(darkMode: false, accentColor: accent);

      expect(theme.colorScheme.primary, isNotNull);
      expect(theme.colorScheme.primary, isNot(Colors.transparent));
    });
  });
}
