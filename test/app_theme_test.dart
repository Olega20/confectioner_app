import 'package:flutter_test/flutter_test.dart';
import 'package:confectioner_app/app_theme.dart';

void main() {
  group('AppStyle', () {
    test('every style builds a Material 3 theme with matching architecture', () {
      for (final style in AppStyle.values) {
        final theme = buildAppTheme(style);
        final layout = theme.extensions.values.whereType<AppLayoutTheme>();

        expect(theme.useMaterial3, isTrue, reason: style.name);
        expect(layout, hasLength(1), reason: style.name);
        expect(
          layout.single.architecture,
          style.architecture,
          reason: 'Архитектура темы ${style.name} должна соответствовать стилю',
        );
      }
    });

    test('operational styles use compact architecture', () {
      expect(AppStyle.graphite.architecture, AppArchitecture.operational);
      expect(AppStyle.compact.architecture, AppArchitecture.operational);
      expect(AppStyle.mono.architecture, AppArchitecture.operational);
    });

    test('card styles use cards architecture', () {
      expect(AppStyle.clean.architecture, AppArchitecture.cards);
      expect(AppStyle.soft.architecture, AppArchitecture.cards);
      expect(AppStyle.lavender.architecture, AppArchitecture.cards);
    });

    test('dashboard styles use dashboard architecture', () {
      expect(AppStyle.ocean.architecture, AppArchitecture.dashboard);
      expect(AppStyle.forest.architecture, AppArchitecture.dashboard);
    });

    test('expressive styles use expressive architecture', () {
      expect(AppStyle.sunset.architecture, AppArchitecture.expressive);
      expect(AppStyle.midnight.architecture, AppArchitecture.expressive);
    });
  });
}
