import 'dart:async';
import 'dart:convert';
import '../../utils/smart_search.dart';

import 'package:material_ui/material_ui.dart';

import '../../features/moysklad/moysklad_api_client.dart';
import 'production_entry_page.dart';
import 'production_catalog_trailing_actions.dart';
import 'production_template_editor_page.dart';
import 'production_card_defaults.dart';
import 'production_personal_works_page.dart';
import 'production_workplace_repository.dart';

/// Production cards are the primary workflow. Named lists are optional saved
/// groups built from cards selected by a long press.
class ProductionFavoritesPage extends StatefulWidget {
  const ProductionFavoritesPage({super.key, this.api});

  final MoySkladApiClient? api;

  @override
  State<ProductionFavoritesPage> createState() => _ProductionFavoritesPageState();
}

class _ProductionFavoritesPageState extends State<ProductionFavoritesPage> {
  static const _favoritesKey = 'production_workplace_favorite_plan_ids';
  static const _favoriteCacheKey = 'production_workplace_favorite_plan_cache';
  static const _defaultsKey = 'production_workplace_plan_defaults';

  late final MoySkladApiClient _api = widget.api ?? MoySkladApiClient();
  final ProductionWorkplaceRepository _repository =
      ProductionWorkplaceRepository();
  final TextEditingController _searchController = TextEditingController();

  List<Map<String, dynamic>> _plans = [];
  List<Map<String, dynamic>> _searchResults = [];
  List<Map<String, dynamic>> _stores = [];
  List<Map<String, dynamic>> _organizations = [];
  List<Map<String, dynamic>> _templates = [];
  Set<String> _favoriteIds = {};
  Map<String, Map<String, dynamic>> _planDefaults = {};
  Map<String, List<String>> _favoriteStockLabels = {};
  Map<String, Map<String, dynamic>> _favoritePlanCache = {};
  Map<String, dynamic> _employeeTechCardConfigs = {};
  String _employeeKey = '';
  String _defaultOrganizationId = '';
  String _defaultOrganizationName = '';
  String _defaultProductsStoreId = '';
  String _defaultProductsStoreName = '';
  String _defaultMaterialsStoreId = '';
  String _defaultMaterialsStoreName = '';
  final Set<String> _selectedIds = {};
  String _search = '';
  bool _savedListsExpanded = false;
  bool _favoritesExpanded = false;
  bool _loading = true;
  bool _refreshingFavorites = false;
  bool _refreshAgain = false;
  Timer? _stockRetryTimer;
  int _stockRetryCount = 0;
  bool _searching = false;
  int _searchRequest = 0;
  Timer? _searchDebounce;
  String? _searchError;
  String? _syncMessage;
  String? _error;
  String? _openingPlanId;

  @override
  void initState() {
    super.initState();
    _searchController.addListener(() {
      final value = _searchController.text.trim();
      if (mounted) setState(() => _search = value);
      _searchDebounce?.cancel();
      final request = ++_searchRequest;
      if (value.length < 2) {
        if (mounted) {
          setState(() {
            _searchResults = [];
            _searching = false;
            _searchError = null;
          });
        }
        return;
      }
      _searchDebounce = Timer(const Duration(milliseconds: 450), () {
        _runSearch(value, request);
      });
    });
    _load();
  }

  @override
  void dispose() {
    _stockRetryTimer?.cancel();
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  String _id(Map<String, dynamic> row) {
    final id = row['id']?.toString() ?? '';
    if (id.isNotEmpty) return id;
    final meta = row['meta'];
    final href = meta is Map ? meta['href']?.toString() ?? '' : '';
    final parts = href.split('/').where((part) => part.isNotEmpty).toList();
    return parts.isEmpty ? '' : parts.last;
  }

  Future<void> _load() async {
    _stockRetryTimer?.cancel();
    _stockRetryCount = 0;
    setState(() {
      _loading = true;
      _error = null;
      _syncMessage = null;
    });
    try {
      final values = await Future.wait([
        _repository.getTemplates(templateType: 'production'),
        _repository.loadProfile(),
        _repository.loadSetting(_favoritesKey),
        _repository.loadSetting(_favoriteCacheKey),
        _repository.loadSetting('production_workplace_default_organization_id'),
        _repository.loadSetting('production_workplace_default_organization_name'),
        _repository.loadSetting('production_workplace_default_products_store_id'),
        _repository.loadSetting('production_workplace_default_products_store_name'),
        _repository.loadSetting('production_workplace_default_materials_store_id'),
        _repository.loadSetting('production_workplace_default_materials_store_name'),
      ]);
      _templates = values[0] as List<Map<String, dynamic>>;
      final profile = values[1] as Map<String, dynamic>;
      _employeeKey = _repository.employeeProfileKey(profile);
      _employeeTechCardConfigs =
          await _repository.loadEmployeeTechCardConfigs(_employeeKey);
      _defaultOrganizationId = (values[4] as String? ?? '').trim();
      _defaultOrganizationName = (values[5] as String? ?? '').trim();
      _defaultProductsStoreId = (values[6] as String? ?? '').trim();
      _defaultProductsStoreName = (values[7] as String? ?? '').trim();
      _defaultMaterialsStoreId = (values[8] as String? ?? '').trim();
      _defaultMaterialsStoreName = (values[9] as String? ?? '').trim();
      _planDefaults = await ProductionCardDefaults.load(_repository, _defaultsKey);

      final decodedFavorites = jsonDecode(values[2] as String? ?? '[]');
      _favoriteIds = decodedFavorites is List
          ? decodedFavorites.map((value) => value.toString()).toSet()
          : <String>{};
      _favoritePlanCache = {};
      try {
        final decodedCache = jsonDecode(values[3] as String? ?? '{}');
        if (decodedCache is Map) {
          for (final entry in decodedCache.entries) {
            if (entry.value is Map) {
              _favoritePlanCache[entry.key.toString()] =
                  Map<String, dynamic>.from(entry.value as Map);
            }
          }
        }
      } catch (_) {
        _favoritePlanCache = {};
      }

      _plans = _favoriteIds
          .map((id) => _favoritePlanCache[id]?['plan'])
          .whereType<Map>()
          .map((plan) => Map<String, dynamic>.from(plan))
          .toList();
      _favoriteStockLabels = {
        for (final id in _favoriteIds)
          if (_favoritePlanCache[id]?['stockLabelsVersion'] == 2 &&
              _favoritePlanCache[id]?['stockStoreId'] ==
                  _configFor({'id': id})['productsStoreId'] &&
              _favoritePlanCache[id]?['stockLabels'] is List)
            id: (_favoritePlanCache[id]!['stockLabels'] as List)
                .map((value) => value.toString())
                .toList(),
      };
      _selectedIds.removeWhere((id) =>
          !_plans.any((plan) => _id(plan) == id) &&
          !_searchResults.any((plan) => _id(plan) == id));
    } catch (error) {
      _error = error.toString();
    } finally {
      if (mounted) setState(() => _loading = false);
    }

    if (_error == null) {
      if (await _api.isConfigured) {
        _refreshFavorites();
      } else if (mounted) {
        setState(() => _syncMessage =
            'Нет подключения к МойСклад. Показаны сохранённые данные.');
      }
    }
  }

  Future<void> _saveFavoritePlanCache() async {
    await _repository.saveSetting(_favoriteCacheKey, jsonEncode(_favoritePlanCache));
  }

  Future<void> _refreshFavorites({bool refreshPlans = true}) async {
    if (_favoriteIds.isEmpty || !mounted) return;
    if (_refreshingFavorites) {
      _refreshAgain = true;
      return;
    }
    _stockRetryTimer?.cancel();
    _refreshingFavorites = true;
    var pending = false;
    final refreshedIds = <String>{};
    if (mounted) setState(() => _syncMessage = 'Обновляем избранные техкарты…');
    try {
      final ids = _favoriteIds.toList();
      for (final id in ids) {
        if (!refreshPlans) {
          refreshedIds.add(id);
          continue;
        }
        try {
          final plan = await _api.getProcessingPlan(id);
          if (plan['archived'] != true && _favoriteIds.contains(id)) {
            final previous = _favoritePlanCache[id] ?? <String, dynamic>{};
            _favoritePlanCache[id] = {
              ...previous,
              'plan': plan,
            };
          }
        } catch (_) {
          // Keep the last locally saved card if it was deleted or is unavailable.
        } finally {
          refreshedIds.add(id);
        }
      }
      if (!mounted) return;
      _plans = _favoriteIds
          .map((id) => _favoritePlanCache[id]?['plan'])
          .whereType<Map>()
          .map((plan) => Map<String, dynamic>.from(plan))
          .toList();
      await _saveFavoritePlanCache();
      pending = await _loadFavoriteStocks();
      if (mounted) {
        setState(() => _syncMessage = null);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _syncMessage =
            'Не удалось обновить избранное. Показаны сохранённые данные.');
      }
    } finally {
      _refreshingFavorites = false;
      if (mounted) {
        setState(() {});
      }
      final refreshAgain = _refreshAgain ||
          _favoriteIds.any((id) => !refreshedIds.contains(id));
      _refreshAgain = false;
      if (refreshAgain && mounted) {
        unawaited(_refreshFavorites());
      } else if (pending && mounted && _stockRetryCount < 3) {
        // Recalculation after a posted report can take several seconds.
        // Retry only reads, not production documents or their submission.
        final seconds = 2 << _stockRetryCount++;
        _stockRetryTimer = Timer(Duration(seconds: seconds), () {
          if (mounted) unawaited(_refreshFavorites(refreshPlans: false));
        });
      } else if (!pending) {
        _stockRetryCount = 0;
      }
    }
  }

  Future<void> _runSearch(String query, int request) async {
    if (query.length < 2) return;
    if (mounted) {
      setState(() {
        _searching = true;
        _searchError = null;
      });
    }
    try {
      final rows = await _api.getProcessingPlans(search: query, cacheFirst: true);
      if (!mounted || request != _searchRequest ||
          query != _searchController.text.trim()) {
        return;
      }
      setState(() {
        _searchResults = rows.where((row) => row['archived'] != true).toList();
        _searching = false;
      });
    } catch (error) {
      if (!mounted || request != _searchRequest) {
        return;
      }
      final needle = query.toLowerCase();
      final cachedPlans = _favoritePlanCache.values
          .map((entry) => entry['plan'])
          .whereType<Map>()
          .map((plan) => Map<String, dynamic>.from(plan))
          .where((plan) => [
                plan['name'],
                plan['code'],
                plan['article'],
                plan['description'],
              ].any((value) =>
                  value?.toString().toLowerCase().contains(needle) == true))
          .toList();
      setState(() {
        _searchResults = cachedPlans;
        _searching = false;
        _searchError = cachedPlans.isEmpty
            ? 'МойСклад недоступен. В сохранённых техкартах совпадений нет.'
            : 'МойСклад недоступен. Показаны совпадения из сохранённых техкарт.';
      });
    }
  }

  Future<void> _ensureStores() async {
    if (_stores.isNotEmpty) return;
    _stores = (await _api.getStores())
        .where((row) => row['archived'] != true)
        .toList()
      ..sort((a, b) => (a['name']?.toString() ?? '')
          .toLowerCase()
          .compareTo((b['name']?.toString() ?? '').toLowerCase()));
  }

  Future<void> _ensureStoresAndOrganizations() async {
    await _ensureStores();
    if (_organizations.isNotEmpty) return;
    _organizations = (await _api.getOrganizations())
        .where((row) => row['archived'] != true)
        .toList()
      ..sort((a, b) => (a['name']?.toString() ?? '')
          .toLowerCase()
          .compareTo((b['name']?.toString() ?? '').toLowerCase()));
  }

  String _formatStockQuantity(double value) {
    if ((value - value.roundToDouble()).abs() < 0.000001) {
      return value.round().toString();
    }
    var formatted = value.toStringAsFixed(3);
    while (formatted.contains('.') && formatted.endsWith('0')) {
      formatted = formatted.substring(0, formatted.length - 1);
    }
    if (formatted.endsWith('.')) {
      formatted = formatted.substring(0, formatted.length - 1);
    }
    return formatted;
  }

  Future<bool> _loadFavoriteStocks() async {
    final favorites = _plans
        .where((plan) => _favoriteIds.contains(_id(plan)))
        .toList();
    final outputsByPlan = <String, List<Map<String, dynamic>>>{};
    final storeByPlan = <String, String>{};
    final storeIds = <String>{};

    await Future.wait(favorites.map((plan) async {
      final planId = _id(plan);
      final config = _configFor(plan);
      final storeId = config['productsStoreId']?.toString().trim() ?? '';
      storeByPlan[planId] = storeId;
      if (storeId.isNotEmpty) storeIds.add(storeId);
      try {
        final rows = await _api.getProcessingPlanProducts(planId, cacheFirst: true);
        final outputs = <Map<String, dynamic>>[];
        for (final row in rows) {
          final rawAssortment = row['assortment'] ?? row['product'];
          final assortment = rawAssortment is Map
              ? Map<String, dynamic>.from(rawAssortment)
              : <String, dynamic>{};
          final productId = _id(assortment);
          if (productId.isEmpty) continue;
          final rawUom = assortment['uom'] ?? row['uom'];
          final uom = rawUom is Map
              ? Map<String, dynamic>.from(rawUom)
              : <String, dynamic>{};
          outputs.add({
            'id': productId,
            'name': assortment['name']?.toString() ??
                row['name']?.toString() ?? 'Готовая продукция',
            'unit': uom['name']?.toString().trim().isNotEmpty == true
                ? uom['name'].toString()
                : 'шт',
          });
        }
        outputsByPlan[planId] = outputs;
      } catch (_) {
        outputsByPlan[planId] = <Map<String, dynamic>>[];
      }
    }));

    final stockByStore = <String, Map<String, double?>>{};
    final failedStores = <String>{};
    await Future.wait(storeIds.map((storeId) async {
      try {
        final rows = await _api.getStockByStoreCurrent(storeId);
        final stockByProduct = <String, double?>{
          for (final row in rows)
            row['assortmentId'] as String: (row['stock'] as num?)?.toDouble(),
        };
        stockByStore[storeId] = stockByProduct;
      } catch (_) {
        failedStores.add(storeId);
      }
    }));

    var pending = false;
    final labels = <String, List<String>>{};
    for (final plan in favorites) {
      final planId = _id(plan);
      final outputs = outputsByPlan[planId] ?? <Map<String, dynamic>>[];
      final storeId = storeByPlan[planId] ?? '';
      if (!_favoriteIds.contains(planId)) continue;
      if (_configFor(plan)['productsStoreId'] != storeId) {
        _refreshAgain = true;
        continue;
      }
      if (outputs.isEmpty) {
        labels[planId] = ['Не удалось определить готовую продукцию'];
      } else if (storeId.isEmpty) {
        labels[planId] = ['Не выбран склад готовой продукции'];
      } else if (failedStores.contains(storeId)) {
        labels[planId] = ['Не удалось загрузить остаток из МойСклад'];
      } else {
        final stock = stockByStore[storeId] ?? <String, double?>{};
        labels[planId] = outputs.map((output) {
          final productId = output['id']?.toString() ?? '';
          final productName = output['name']?.toString() ?? 'Готовая продукция';
          final unit = output['unit']?.toString() ?? 'шт';
          // Only an explicit numeric zero is a confirmed balance.
          if (!stock.containsKey(productId)) {
            pending = true;
            return '$productName: нет данных об остатке';
          }
          // A null value means MoySklad is recalculating, not zero.
          if (stock[productId] == null) {
            pending = true;
            return '$productName: остаток пересчитывается';
          }
          final quantity = stock[productId]!;
          return '$productName: ${_formatStockQuantity(quantity)} $unit';
        }).toList();
      }
    }
    _favoriteStockLabels = labels;
    for (final entry in labels.entries) {
      final previous = _favoritePlanCache[entry.key] ?? <String, dynamic>{};
      _favoritePlanCache[entry.key] = {
        ...previous,
        'stockLabels': entry.value,
        'stockLabelsVersion': 2,
        'stockStoreId': storeByPlan[entry.key],
      };
    }
    await _saveFavoritePlanCache();
    return pending;
  }
  List<Map<String, dynamic>> _filter(Iterable<Map<String, dynamic>> source) {
    final query = _search.toLowerCase();
    return source.where((plan) {
      final name = plan['name']?.toString().toLowerCase() ?? '';
      final code = plan['code']?.toString().toLowerCase() ?? '';
      return matchesSmartSearch(query, [name, code]);
    }).toList();
  }

  Future<void> _toggleFavorite(Map<String, dynamic> plan) async {
    final id = _id(plan);
    if (id.isEmpty) return;
    setState(() {
      if (!_favoriteIds.add(id)) {
        _favoriteIds.remove(id);
        _favoritePlanCache.remove(id);
        _favoriteStockLabels.remove(id);
        _plans.removeWhere((row) => _id(row) == id);
      } else {
        _favoritePlanCache[id] = {
          ...?_favoritePlanCache[id],
          'plan': plan,
        };
        if (!_plans.any((row) => _id(row) == id)) _plans.add(plan);
      }
    });
    await _repository.saveSetting(_favoritesKey, jsonEncode(_favoriteIds.toList()));
    await _saveFavoritePlanCache();
    if (_favoriteIds.contains(id)) _refreshFavorites();
  }

  Map<String, dynamic> _configFor(Map<String, dynamic> plan) {
    final defaults = _planDefaults[_id(plan)] ?? const <String, dynamic>{};
    final rawEmployeeConfig = _employeeTechCardConfigs[_id(plan)];
    final employeeConfig = rawEmployeeConfig is Map
        ? Map<String, dynamic>.from(rawEmployeeConfig)
        : const <String, dynamic>{};
    String value(String key, String fallback) {
      final saved = defaults[key]?.toString().trim() ?? '';
      return saved.isNotEmpty ? saved : fallback;
    }

    return {
      'organizationId': value('organizationId', _defaultOrganizationId),
      'organizationName': value('organizationName', _defaultOrganizationName),
      'sourceMeta': plan['meta'],
      'productsStoreId': value('productsStoreId', _defaultProductsStoreId),
      'productsStoreName': value('productsStoreName', _defaultProductsStoreName),
      'materialsStoreId': value('materialsStoreId', _defaultMaterialsStoreId),
      'materialsStoreName': value('materialsStoreName', _defaultMaterialsStoreName),
      'piecesPerWhole': defaults['piecesPerWhole'] ??
          employeeConfig['piecesPerWhole'] ?? 1.0,
      'defaultQuantity': employeeConfig['defaultQuantity'] ?? 0.0,
      'entryUnit': employeeConfig['entryUnit'] ?? 'шт',
      'outputUnit': employeeConfig['outputUnit'] ?? 'шт',
      'needsMoySklad': employeeConfig['needsMoySklad'] ?? true,
    };
  }

  Future<void> _editPlanDefaults(Map<String, dynamic> plan) async {
    await _ensureStoresAndOrganizations();
    if (!mounted) return;
    final id = _id(plan);
    if (id.isEmpty) return;
    final initial = _configFor(plan);
    final savedDefaults = _planDefaults[id] ?? const <String, dynamic>{};
    if ((savedDefaults['productsStoreId']?.toString().trim() ?? '').isEmpty) {
      initial['productsStoreId'] = '';
    }
    if ((savedDefaults['materialsStoreId']?.toString().trim() ?? '').isEmpty) {
      initial['materialsStoreId'] = '';
    }
    final updated = await ProductionCardDefaults.edit(
      context: context,
      organizations: _organizations,
      stores: _stores,
      initial: initial,
      isWriteoff: false,
    );
    if (updated == null || !mounted) return;
    _planDefaults[id] = updated;
    await _repository.saveSetting(_defaultsKey, jsonEncode(_planDefaults));
    if (_favoriteIds.contains(id)) await _refreshFavorites();
    if (mounted) setState(() {});
  }

  Map<String, dynamic> _templateItem(Map<String, dynamic> plan) {
    final id = _id(plan);
    final config = _configFor(plan);
    return {
      'item_type': 'production',
      'moysklad_plan_id': id,
      'moysklad_plan_name': plan['name']?.toString() ?? 'Техкарта',
      'item_name': plan['name']?.toString() ?? 'Техкарта',
      'products_store_id': config['productsStoreId'],
      'products_store_name': config['productsStoreName'],
      'materials_store_id': config['materialsStoreId'],
      'materials_store_name': config['materialsStoreName'],
      'quantity_multiplier': config['piecesPerWhole'] ?? 1.0,
      'default_quantity': config['defaultQuantity'] ?? 0.0,
      'quantity_unit': 'шт',
      'source_unit': 'шт',
      'config': config,
    };
  }

  Future<void> _startPlan(Map<String, dynamic> plan) async {
    if (_openingPlanId != null) return;
    final planId = _id(plan);
    if (planId.isEmpty) return;

    // Prevent duplicate routes while stores or the production form are loading.
    setState(() => _openingPlanId = planId);
    try {
      await _ensureStores();
      if (!mounted) return;
      if (_stores.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('В МойСклад не найден склад для технологической операции.'),
          ),
        );
        return;
      }
      final item = _templateItem(plan);
      final template = <String, dynamic>{
        'template_type': 'production',
        'name': plan['name']?.toString() ?? 'Производство',
        'items': [
          {
            ...item,
            'config_json': jsonEncode(item['config']),
          },
        ],
      };
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => ProductionEntryPage(template: template),
        ),
      );
      if (mounted) await _load();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось открыть техкарту: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _openingPlanId = null);
    }
  }

  Future<void> _toggleSelected(Map<String, dynamic> plan) async {
    final id = _id(plan);
    if (id.isEmpty) return;
    final addedToFavorites = !_favoriteIds.contains(id);
    setState(() {
      if (addedToFavorites) {
        _favoriteIds.add(id);
        if (!_plans.any((row) => _id(row) == id)) _plans.add(plan);
        _favoritePlanCache[id] = {
          ...?_favoritePlanCache[id],
          'plan': plan,
        };
      }
      if (!_selectedIds.add(id)) _selectedIds.remove(id);
    });
    await _repository.saveSetting(_favoritesKey, jsonEncode(_favoriteIds.toList()));
    if (addedToFavorites) {
      await _saveFavoritePlanCache();
      _refreshFavorites();
    }
  }

  Future<void> _createList() async {
    final availablePlans = <String, Map<String, dynamic>>{
      for (final plan in [..._plans, ..._searchResults]) _id(plan): plan,
    };
    final selected = _selectedIds
        .map((id) => availablePlans[id])
        .whereType<Map<String, dynamic>>()
        .toList();
    if (selected.isEmpty) return;
    final controller = TextEditingController();
    String? errorText;
    var dialogSaving = false;
    try {
      final name = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: const Text('Создать список производства'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: controller,
                  autofocus: true,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Название списка',
                    hintText: 'Например, Заготовки на утро',
                  ),
                ),
                if (errorText != null) ...[
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      errorText!,
                      style: TextStyle(color: Theme.of(context).colorScheme.error),
                    ),
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: dialogSaving ? null : () => Navigator.pop(dialogContext),
                child: const Text('Отмена'),
              ),
              FilledButton(
                onPressed: dialogSaving
                    ? null
                    : () async {
                        final listName = controller.text.trim();
                        if (listName.isEmpty) {
                          setDialogState(() => errorText = 'Укажи название списка.');
                          return;
                        }
                        setDialogState(() {
                          errorText = null;
                          dialogSaving = true;
                        });
                        try {
                          await _repository.saveTemplate(
                            name: listName,
                            templateType: 'production',
                            items: selected.map(_templateItem).toList(),
                          );
                          if (dialogContext.mounted) {
                            Navigator.pop(dialogContext, listName);
                          }
                        } catch (error) {
                          if (dialogContext.mounted) {
                            setDialogState(() => errorText = 'Не удалось сохранить список: $error');
                          }
                        } finally {
                          if (dialogContext.mounted) {
                            setDialogState(() => dialogSaving = false);
                          }
                        }
                      },
                child: const Text('Создать'),
              ),
            ],
          ),
        ),
      );
      if (name == null || !mounted) return;
      setState(_selectedIds.clear);
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Список «$name» создан')),
        );
      }
    } finally {
      controller.dispose();
    }
  }

  Future<void> _startList(Map<String, dynamic> template) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ProductionEntryPage(template: template),
      ),
    );
    if (mounted) await _load();
  }


  Future<void> _editSavedList(Map<String, dynamic> template) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => ProductionTemplateEditorPage(
          templateType: 'production',
          template: template,
        ),
      ),
    );
    if (saved == true && mounted) await _load();
  }

  Future<void> _copySavedList(Map<String, dynamic> template) async {
    try {
      final items = (template['items'] as List? ?? const [])
          .whereType<Map>()
          .map((raw) {
        final item = Map<String, dynamic>.from(raw);
        Map<String, dynamic> config = {};
        try {
          final decoded = jsonDecode(item['config_json']?.toString() ?? '{}');
          if (decoded is Map) config = Map<String, dynamic>.from(decoded);
        } catch (_) {}
        return <String, dynamic>{...item, 'config': config};
      }).toList();
      await _repository.saveTemplate(
        name: '${template['name']?.toString() ?? 'Список'} (копия)',
        templateType: 'production',
        description: template['description']?.toString() ?? '',
        items: items,
      );
      if (mounted) {
        await _load();
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Копия списка создана.')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось скопировать список: $error')),
        );
      }
    }
  }

  Future<void> _deleteList(Map<String, dynamic> template) async {
    final id = template['id'];
    if (id is! int) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить список?'),
        content: Text('Список «${template['name']}» будет удалён. Записи календаря останутся.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await _repository.deleteTemplate(id);
      if (mounted) await _load();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось удалить список: $error')),
        );
      }
    }
  }

  Widget _planTile(Map<String, dynamic> plan) {
    final id = _id(plan);
    final favorite = _favoriteIds.contains(id);
    final selected = _selectedIds.contains(id);
    return Card(
      child: ListTile(
        leading: _openingPlanId == id
            ? const SizedBox(
                width: 40,
                height: 40,
                child: Center(
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              )
            : selected
                ? const CircleAvatar(child: Icon(Icons.check))
                : const CircleAvatar(child: Icon(Icons.receipt_long_outlined)),
        title: Text(plan['name']?.toString() ?? 'Без названия'),
        subtitle: (plan['code']?.toString() ?? '').isNotEmpty ||
                (_favoriteStockLabels[id]?.isNotEmpty ?? false)
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if ((plan['code']?.toString() ?? '').isNotEmpty)
                    Text('Код: ${plan['code']}'),
                  ...(_favoriteStockLabels[id] ?? const <String>[]).map(
                    (label) => Text(label),
                  ),
                ],
              )
            : null,
        trailing: ProductionCatalogTrailingActions(
          favorite: favorite,
          onConfigure: () => _editPlanDefaults(plan),
          onToggleFavorite: () => _toggleFavorite(plan),
        ),
        onLongPress: () => _toggleSelected(plan),
        onTap: _openingPlanId != null
            ? null
            : _selectedIds.isNotEmpty
                ? () => _toggleSelected(plan)
                : () => _startPlan(plan),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final favorites = _plans
        .where((plan) => _favoriteIds.contains(_id(plan)))
        .toList();
    final allPlans = _filter(_searchResults);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Списки производства'),
        actions: [
          IconButton(
            tooltip: 'Обновить техкарты',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_error!, textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        FilledButton.icon(
                          onPressed: _load,
                          icon: const Icon(Icons.refresh),
                          label: const Text('Повторить'),
                        ),
                      ],
                    ),
                  ),
                )
              : Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                      child: TextField(
                        controller: _searchController,
                        decoration: const InputDecoration(
                          labelText: 'Поиск техкарты или списка',
                          prefixIcon: Icon(Icons.search),
                        ),
                      ),
                    ),
                    if (_syncMessage != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text(_syncMessage!, style: Theme.of(context).textTheme.bodySmall),
                        ),
                      ),
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                        children: [
                          Card(
                            clipBehavior: Clip.antiAlias,
                            child: ExpansionTile(
                              leading: const Icon(Icons.playlist_add_check),
                              title: Text('Сохранённые списки (${_templates.length})'),
                              initiallyExpanded: _savedListsExpanded,
                              onExpansionChanged: (expanded) => setState(
                                () => _savedListsExpanded = expanded,
                              ),
                              children: [
                                if (_templates.isEmpty)
                                  const Padding(
                                    padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                                    child: Align(
                                      alignment: Alignment.centerLeft,
                                      child: Text(
                                        'Списков пока нет. Выдели техкарты долгим нажатием и создай список.',
                                      ),
                                    ),
                                  )
                                else
                                  ..._templates.map((template) {
                                    final items = template['items'] as List? ?? const [];
                                    return ListTile(
                                      leading: const Icon(Icons.playlist_add_check),
                                      title: Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              template['name']?.toString() ?? '',
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                          PopupMenuButton<String>(
                                            tooltip: 'Действия со списком',
                                            onSelected: (value) {
                                              if (value == 'start') _startList(template);
                                              if (value == 'edit') _editSavedList(template);
                                              if (value == 'copy') _copySavedList(template);
                                              if (value == 'delete') _deleteList(template);
                                            },
                                            itemBuilder: (_) => const [
                                              PopupMenuItem(
                                                value: 'start',
                                                child: Text('Заполнить обязательные поля'),
                                              ),
                                              PopupMenuItem(
                                                value: 'edit',
                                                child: Text('Редактировать список'),
                                              ),
                                              PopupMenuItem(
                                                value: 'copy',
                                                child: Text('Создать копию'),
                                              ),
                                              PopupMenuItem(
                                                value: 'delete',
                                                child: Text('Удалить список'),
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                      subtitle: Text('${items.length} техкарт'),
                                      onTap: () => _startList(template),
                                    );
                                  }),
                              ],
                            ),
                          ),
                          if (_search.isEmpty) ...[
                            const SizedBox(height: 8),
                            Card(
                              clipBehavior: Clip.antiAlias,
                              child: ExpansionTile(
                                leading: const Icon(Icons.star_outline),
                                title: Text('Избранные техкарты (${favorites.length})'),
                                initiallyExpanded: _favoritesExpanded,
                                onExpansionChanged: (expanded) => setState(
                                  () => _favoritesExpanded = expanded,
                                ),
                                children: [
                                  if (favorites.isEmpty)
                                    const Padding(
                                      padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                                      child: Align(
                                        alignment: Alignment.centerLeft,
                                        child: Text(
                                          'Избранных пока нет. Найди техкарту через поиск и нажми на звезду.',
                                        ),
                                      ),
                                    )
                                  else
                                    ...favorites.map(_planTile),
                                ],
                              ),
                            ),
                          ] else ...[
                            Padding(
                              padding: const EdgeInsets.fromLTRB(4, 8, 4, 4),
                              child: Text(
                                'Результаты поиска',
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                            ),
                            if (_search.length < 2)
                              const Padding(
                                padding: EdgeInsets.all(12),
                                child: Text('Введи минимум 2 символа для поиска в МойСклад.'),
                              )
                            else if (_searching)
                              const Padding(
                                padding: EdgeInsets.all(12),
                                child: Center(child: CircularProgressIndicator()),
                              )
                            else if (_searchError != null)
                              Padding(
                                padding: const EdgeInsets.all(12),
                                child: Text(_searchError!),
                              )
                            else if (allPlans.isEmpty)
                              const Padding(
                                padding: EdgeInsets.all(12),
                                child: Text('По запросу ничего не найдено.'),
                              )
                            else
                              ...allPlans.map(_planTile),
                          ],
                          const ProductionPersonalWorksSection(),
                        ],
                      ),
                    ),
                    if (_selectedIds.isNotEmpty)
                      SafeArea(
                        top: false,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                          child: Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: 8,
                            runSpacing: 4,
                            children: [
                              Text('Выбрано: ${_selectedIds.length}'),
                              TextButton(
                                onPressed: () => setState(_selectedIds.clear),
                                child: const Text('Сбросить'),
                              ),
                              FilledButton.icon(
                                onPressed: _createList,
                                icon: const Icon(Icons.playlist_add),
                                label: const Text('Создать список'),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
    );
  }
}
