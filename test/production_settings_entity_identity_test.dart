import 'package:flutter_test/flutter_test.dart';
import 'package:confectioner_app/features/production_workplace/production_settings_entity_identity.dart';

void main() {
  test('prefers explicit entity ID', () {
    expect(
      ProductionSettingsEntityIdentity.organizationId({
        'id': 'organization-1',
        'meta': {'href': 'https://example.test/entity/organization/fallback'},
      }),
      'organization-1',
    );
  });

  test('falls back to the final meta href segment', () {
    expect(
      ProductionSettingsEntityIdentity.storeId({
        'meta': {'href': 'https://api.moysklad.ru/api/remap/1.2/entity/store/store-7'},
      }),
      'store-7',
    );
  });

  test('returns an empty ID when no identifier exists', () {
    expect(ProductionSettingsEntityIdentity.entityId({'name': 'Без ID'}), '');
  });
}
