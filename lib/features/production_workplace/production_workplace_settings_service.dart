import 'production_workplace_repository.dart';

/// Persistence boundary for the settings screen. Related values are loaded
/// together and saved atomically so a process interruption cannot leave a
/// partially updated set of defaults.
class ProductionWorkplaceSettingsService {
  ProductionWorkplaceSettingsService({
    ProductionWorkplaceRepository? repository,
  }) : _repository = repository ?? ProductionWorkplaceRepository();

  final ProductionWorkplaceRepository _repository;

  Future<Map<String, String>> loadSettings(Iterable<String> keys) =>
      _repository.loadSettings(keys);

  Future<void> saveSettings(Map<String, String> values) =>
      _repository.saveSettings(values);
}
