/// Resolves MoySklad entity IDs consistently across settings selectors.
class ProductionSettingsEntityIdentity {
  const ProductionSettingsEntityIdentity._();

  static String organizationId(Map<String, dynamic> organization) =>
      _idOf(organization);

  static String entityId(Map<String, dynamic> entity) => _idOf(entity);

  static String storeId(Map<String, dynamic> store) => _idOf(store);

  static String _idOf(Map<String, dynamic> entity) {
    final id = entity['id']?.toString().trim() ?? '';
    if (id.isNotEmpty) return id;
    final meta = entity['meta'];
    if (meta is Map) {
      final href = meta['href']?.toString() ?? '';
      final parts = href.split('/').where((part) => part.isNotEmpty).toList();
      if (parts.isNotEmpty) return parts.last;
    }
    return '';
  }
}
