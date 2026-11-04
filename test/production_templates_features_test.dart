import 'package:flutter_test/flutter_test.dart';
import 'package:confectioner_app/features/production_workplace/production_templates_page.dart';

void main() {
  group('ProductionTemplateFeatures.supportsPersonalTechCards', () {
    test('allows standalone tech cards in production and processing', () {
      expect(
        ProductionTemplateFeatures.supportsPersonalTechCards('production'),
        isTrue,
      );
      expect(
        ProductionTemplateFeatures.supportsPersonalTechCards('processing'),
        isTrue,
      );
    });

    test('does not show standalone tech cards for write-off lists', () {
      expect(
        ProductionTemplateFeatures.supportsPersonalTechCards('writeoff'),
        isFalse,
      );
    });
  });
}
