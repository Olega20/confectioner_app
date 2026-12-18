import 'dart:async';
import 'dart:convert';

import '../../features/moysklad/moysklad_api_client.dart';
import 'production_workplace_repository.dart';

/// Refreshes the names of locally saved favorite tech cards after the first
/// frame. The UI never waits for this task and keeps its last local snapshot
/// when MoySklad is unavailable.
class ProductionFavoriteCatalogRefresh {
  ProductionFavoriteCatalogRefresh({
    ProductionWorkplaceRepository? repository,
    MoySkladApiClient? api,
  }) : _repository = repository ?? ProductionWorkplaceRepository(),
       _api = api ?? MoySkladApiClient();

  static const _favoritesKey = 'production_workplace_favorite_plan_ids';
  static const _favoriteCacheKey = 'production_workplace_favorite_plan_cache';

  final ProductionWorkplaceRepository _repository;
  final MoySkladApiClient _api;

  Future<void> run() async {
    try {
      if (!await _api.isConfigured) return;
      final values = await Future.wait<String?>([
        _repository.loadSetting(_favoritesKey),
        _repository.loadSetting(_favoriteCacheKey),
      ]);
      final decodedIds = jsonDecode(values[0] ?? '[]');
      if (decodedIds is! List || decodedIds.isEmpty) return;
      final ids = decodedIds.map((value) => value.toString()).toSet();
      Map<String, dynamic> cache = {};
      try {
        final decodedCache = jsonDecode(values[1] ?? '{}');
        if (decodedCache is Map) {
          cache = Map<String, dynamic>.from(decodedCache);
        }
      } catch (_) {
        cache = {};
      }

      final profile = await _repository.loadProfile();
      final employeeKey = _repository.employeeProfileKey(profile);
      final rawConfigs =
          await _repository.loadEmployeeTechCardConfigs(employeeKey);
      final configs = Map<String, dynamic>.from(rawConfigs);
      var changed = false;

      for (final id in ids) {
        try {
          // No cacheFirst: this request must reach MoySklad to discover a
          // renamed tech card. The API client stores the fresh response.
          final plan = await _api.getProcessingPlan(id);
          final name = plan['name']?.toString().trim() ?? '';
          if (name.isEmpty) continue;
          final previous = cache[id] is Map
              ? Map<String, dynamic>.from(cache[id] as Map)
              : <String, dynamic>{};
          final oldPlan = previous['plan'] is Map
              ? Map<String, dynamic>.from(previous['plan'] as Map)
              : <String, dynamic>{};
          if (oldPlan['name'] != name) {
            cache[id] = {...previous, 'plan': {...oldPlan, ...plan}};
            changed = true;
          } else if (oldPlan.isEmpty) {
            cache[id] = {...previous, 'plan': plan};
            changed = true;
          }

          final oldConfig = configs[id];
          if (oldConfig is Map &&
              oldConfig['techCardName']?.toString() != name) {
            configs[id] = {
              ...Map<String, dynamic>.from(oldConfig),
              'techCardName': name,
            };
            changed = true;
          }
        } catch (_) {
          // Offline, deleted or temporarily unavailable: keep local snapshot.
        }
      }

      if (changed) {
        await _repository.saveSetting(_favoriteCacheKey, jsonEncode(cache));
        await _repository.saveEmployeeTechCardConfigs(employeeKey, configs);
      }
    } catch (_) {
      // Startup refresh is best-effort and must never block application use.
    }
  }
}
