import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../features/moysklad/moysklad_api_client.dart';
import 'production_entry_page.dart';
import 'production_card_defaults.dart';
import 'production_workplace_repository.dart';
import 'production_templates_page.dart';
import 'production_template_editor_page.dart';

/// Direct tech-card picker for processing. Processing starts from a real
/// MoySklad processing plan; it does not require creating a local list first.
class ProductionProcessingPage extends StatefulWidget {
  const ProductionProcessingPage({super.key});

  @override
  State<ProductionProcessingPage> createState() =>
      _ProductionProcessingPageState();
}

class _ProductionProcessingPageState extends State<ProductionProcessingPage> {
  static const _favoritesKey = 'production_workplace_favorite_processing_plan_ids';
  static const _favoriteCacheKey = 'production_workplace_favorite_processing_plan_cache';
  static const _defaultsKey = 'production_workplace_plan_defaults';

  final MoySkladApiClient _api = MoySkladApiClient();
  final ProductionWorkplaceRepository _repository =
      ProductionWorkplaceRepository();
  final TextEditingController _searchController = TextEditingController();

  List<Map<String, dynamic>> _plans = [];
  List<Map<String, dynamic>> _searchResults = [];
  Map<String, Map<String, dynamic>> _favoritePlanCache = {};
  List<Map<String, dynamic>> _stores = [];
  List<Map<String, dynamic>> _organizations = [];
  List<Map<String, dynamic>> _templates = [];
  Set<String> _favoriteIds = {};
  Map<String, Map<String, dynamic>> _planDefaults = {};
  String _defaultOrganizationId = '';
  String _defaultOrganizationName = '';
  String _defaultProductsStoreId = '';
  String _defaultProductsStoreName = '';
  String _defaultMaterialsStoreId = '';
  String _defaultMaterialsStoreName = '';
  String _search = '';
  Timer? _searchDebounce;
  int _searchRequest = 0;
  bool _searching = false;
  bool _loading = true;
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
        if (mounted) setState(() { _searchResults = []; _searching = false; });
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
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  String _remoteId(Map<String, dynamic> row) {
    final id = row['id']?.toString() ?? '';
    if (id.isNotEmpty) return id;
    final meta = row['meta'];
    final href = meta is Map ? meta['href']?.toString() ?? '' : '';
    final parts = href.split('/').where((part) => part.isNotEmpty).toList();
    return parts.isEmpty ? '' : parts.last;
  }

  Map<String, dynamic>? _assortment(Map<String, dynamic> row) {
    final value = row['assortment'];
    if (value is Map) return Map<String, dynamic>.from(value);
    if (row['meta'] is Map) return row;
    return null;
  }

  Map<String, dynamic> _mapPlanLine(
    Map<String, dynamic> row, {
    required String fallbackName,
  }) {
    final assortment = _assortment(row);
    final meta = assortment?['meta'];
    final href = meta is Map ? meta['href']?.toString() ?? '' : '';
    final id = (assortment?['id']?.toString() ?? '').isNotEmpty
        ? assortment!['id'].toString()
        : (href.isEmpty
            ? ''
            : href.split('/').where((part) => part.isNotEmpty).last);
    final uom = assortment?['uom'] ?? row['uom'];
    return {
      'productId': id,
      'productName': assortment?['name']?.toString() ??
          row['name']?.toString() ??
          fallbackName,
      'productMeta': meta is Map ? Map<String, dynamic>.from(meta) : null,
      'unit': uom is Map ? uom['name']?.toString() ?? 'шт' : 'шт',
      'planQuantity': row['quantity'] is num
          ? (row['quantity'] as num).toDouble()
          : 1.0,
    };
  }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      final values = await Future.wait([
        _repository.getTemplates(templateType: 'processing'),
        _repository.loadSetting('production_workplace_default_organization_id'),
        _repository.loadSetting('production_workplace_default_organization_name'),
        _repository.loadSetting('production_workplace_default_products_store_id'),
        _repository.loadSetting('production_workplace_default_products_store_name'),
        _repository.loadSetting('production_workplace_default_materials_store_id'),
        _repository.loadSetting('production_workplace_default_materials_store_name'),
        _repository.loadSetting(_favoritesKey),
        _repository.loadSetting(_favoriteCacheKey),
      ]);
      _templates = values[0] as List<Map<String, dynamic>>;
      _defaultOrganizationId = (values[1] as String? ?? '').trim();
      _defaultOrganizationName = (values[2] as String? ?? '').trim();
      _defaultProductsStoreId = (values[3] as String? ?? '').trim();
      _defaultProductsStoreName = (values[4] as String? ?? '').trim();
      _defaultMaterialsStoreId = (values[5] as String? ?? '').trim();
      _defaultMaterialsStoreName = (values[6] as String? ?? '').trim();
      _planDefaults = await ProductionCardDefaults.load(_repository, _defaultsKey);
      final decoded = jsonDecode(values[7] as String? ?? '[]');
      _favoriteIds = decoded is List
          ? decoded.map((value) => value.toString()).toSet()
          : <String>{};
      _favoritePlanCache = {};
      try {
        final cache = jsonDecode(values[8] as String? ?? '{}');
        if (cache is Map) {
          for (final entry in cache.entries) {
            if (entry.value is Map) {
              _favoritePlanCache[entry.key.toString()] =
                  Map<String, dynamic>.from(entry.value as Map);
            }
          }
        }
      } catch (_) {}
      _plans = _favoriteIds
          .map((id) => _favoritePlanCache[id])
          .whereType<Map<String, dynamic>>()
          .toList();
    } catch (error) {
      _error = error.toString();
    } finally {
      if (mounted) setState(() => _loading = false);
    }
    if (_error == null && await _api.isConfigured) {
      _refreshFavorites();
    }
  }

  Future<void> _refreshFavorites() async {
    if (_favoriteIds.isEmpty) return;
    final ids = _favoriteIds.toList();
    for (final id in ids) {
      if (!_favoriteIds.contains(id)) continue;
      try {
        final plan = await _api.getProcessingPlan(id, cacheFirst: true);
        if (plan['archived'] != true) _favoritePlanCache[id] = plan;
      } catch (_) {}
    }
    _plans = _favoriteIds
        .map((id) => _favoritePlanCache[id])
        .whereType<Map<String, dynamic>>()
        .toList();
    await _repository.saveSetting(_favoriteCacheKey, jsonEncode(_favoritePlanCache));
    if (mounted) setState(() {});
  }

  Future<void> _runSearch(String query, int request) async {
    setState(() => _searching = true);
    try {
      final rows = await _api.getProcessingPlans(search: query, cacheFirst: true);
      if (!mounted ||
          request != _searchRequest ||
          query != _searchController.text.trim()) {
        return;
      }
      setState(() {
        _searchResults = rows.where((row) => row['archived'] != true).toList();
        _searching = false;
      });
    } catch (error) {
      if (!mounted || request != _searchRequest) return;
      final needle = query.toLowerCase();
      final cachedPlans = _favoritePlanCache.values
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
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(cachedPlans.isEmpty
              ? 'МойСклад недоступен. В сохранённых техкартах совпадений нет.'
              : 'МойСклад недоступен. Показаны сохранённые техкарты.'),
        ),
      );
    }
  }

  Future<void> _ensureStoresAndOrganizations() async {
    try {
      final values = await Future.wait<List<Map<String, dynamic>>>([
        if (_stores.isEmpty) _api.getStores() else Future.value(_stores),
        if (_organizations.isEmpty)
          _api.getOrganizations()
        else
          Future.value(_organizations),
      ]);
      _stores = values[0]
          .where((row) => row['archived'] != true)
          .toList();
      _organizations = values[1]
          .where((row) => row['archived'] != true)
          .toList();
    } catch (_) {
      // Keep the local favorites usable if MoySklad is temporarily unavailable.
    }
  }

  List<Map<String, dynamic>> get _filteredPlans =>
      _search.isEmpty ? _plans : _searchResults;

  Future<void> _toggleFavorite(Map<String, dynamic> plan) async {
    final id = _remoteId(plan);
    if (id.isEmpty) return;
    setState(() {
      if (!_favoriteIds.add(id)) _favoriteIds.remove(id);
    });
    if (_favoriteIds.contains(id)) {
      _favoritePlanCache[id] = plan;
    } else {
      _favoritePlanCache.remove(id);
    }
    _plans = _favoriteIds
        .map((favoriteId) => _favoritePlanCache[favoriteId])
        .whereType<Map<String, dynamic>>()
        .toList();
    await Future.wait([
      _repository.saveSetting(_favoritesKey, jsonEncode(_favoriteIds.toList())),
      _repository.saveSetting(_favoriteCacheKey, jsonEncode(_favoritePlanCache)),
    ]);
    if (mounted) setState(() {});
  }

  Future<void> _createSavedList() async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => const ProductionTemplateEditorPage(
          templateType: 'processing',
        ),
      ),
    );
    if (saved == true && mounted) await _load();
  }

  Future<void> _startSavedList(Map<String, dynamic> template) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ProductionEntryPage(template: template),
      ),
    );
    if (mounted) await _load();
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

  Future<void> _editPlanDefaults(Map<String, dynamic> plan) async {
    await _ensureStoresAndOrganizations();
    if (!mounted) return;
    final id = _remoteId(plan);
    if (id.isEmpty) return;
    final defaults = _planDefaults[id] ?? <String, dynamic>{};
    String value(String key, String fallback) {
      final saved = defaults[key]?.toString().trim() ?? '';
      return saved.isNotEmpty ? saved : fallback;
    }
    final initial = <String, dynamic>{
      'organizationId': value('organizationId', _defaultOrganizationId),
      'organizationName': value('organizationName', _defaultOrganizationName),
      'productsStoreId': value('productsStoreId', _defaultProductsStoreId),
      'productsStoreName': value('productsStoreName', _defaultProductsStoreName),
      'materialsStoreId': value('materialsStoreId', _defaultMaterialsStoreId),
      'materialsStoreName': value('materialsStoreName', _defaultMaterialsStoreName),
    };
    if ((defaults['productsStoreId']?.toString().trim() ?? '').isEmpty) {
      initial['productsStoreId'] = '';
    }
    if ((defaults['materialsStoreId']?.toString().trim() ?? '').isEmpty) {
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
    if (mounted) setState(() {});
  }

  Future<void> _startPlan(Map<String, dynamic> plan) async {
    if (_openingPlanId != null) return;
    await _ensureStoresAndOrganizations();
    if (!mounted) return;
    final planId = _remoteId(plan);
    if (planId.isEmpty) return;
    if (_stores.isEmpty || _organizations.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('В МойСклад не найдена организация или склад. Нельзя создать техоперацию.'),
        ),
      );
      return;
    }

    setState(() => _openingPlanId = planId);
    try {
      final lines = await Future.wait([
        _api.getProcessingPlanProducts(planId, cacheFirst: true),
        _api.getProcessingPlanMaterials(planId, cacheFirst: true),
      ]);
      final outputs = lines[0]
          .map((row) => _mapPlanLine(row, fallbackName: 'Продукция'))
          .where((row) => (row['productId'] as String).isNotEmpty)
          .toList();
      final materials = lines[1]
          .map((row) => _mapPlanLine(row, fallbackName: 'Материал'))
          .where((row) => (row['productId'] as String).isNotEmpty)
          .toList();

      if (outputs.isEmpty) {
        throw const FormatException(
          'В техкарте нет выходных товаров. Проверь раздел «Продукция» в МойСклад.',
        );
      }
      if (materials.isEmpty) {
        throw const FormatException(
          'В техкарте нет материалов. Проверь раздел «Материалы» в МойСклад.',
        );
      }

      final firstMaterial = materials.first;
      final defaults = _planDefaults[planId] ?? const <String, dynamic>{};
      String value(String key, String fallback) {
        final saved = defaults[key]?.toString().trim() ?? '';
        return saved.isNotEmpty ? saved : fallback;
      }
      final storeId = value('productsStoreId', _defaultProductsStoreId);
      final storeName = value('productsStoreName', _defaultProductsStoreName);
      final organizationId = value('organizationId', _defaultOrganizationId);
      final organizationName = value('organizationName', _defaultOrganizationName);
      final materialsStoreId = value('materialsStoreId', _defaultMaterialsStoreId.isNotEmpty ? _defaultMaterialsStoreId : storeId);
      final materialsStoreName = value('materialsStoreName', _defaultMaterialsStoreName.isNotEmpty ? _defaultMaterialsStoreName : storeName);
      final firstOutput = outputs.first;
      final config = <String, dynamic>{
        'sourcePlanId': planId,
        'sourcePlanName': plan['name']?.toString() ?? 'Техкарта',
        'organizationId': organizationId,
        'organizationName': organizationName,
        'sourceProductId': firstMaterial['productId'],
        'sourceProductName': firstMaterial['productName'],
        'sourceProductMeta': firstMaterial['productMeta'],
        'sourceUnit': firstMaterial['unit'],
        'outputs': outputs,
        'materials': materials,
        'productsStoreId': storeId,
        'productsStoreName': storeName,
        'materialsStoreId': materialsStoreId,
        'materialsStoreName': materialsStoreName,
        'piecesPerWhole': 1.0,
        'entryUnit': firstOutput['unit'],
        'outputUnit': firstOutput['unit'],
        'needsMoySklad': true,
      };
      final transientTemplate = <String, dynamic>{
        'id': null,
        'template_type': 'processing',
        'name': plan['name']?.toString() ?? 'Переработка',
        'items': [
          <String, dynamic>{
            'item_type': 'processing',
            'moysklad_plan_id': planId,
            'moysklad_plan_name': plan['name']?.toString() ?? 'Техкарта',
            'item_name': plan['name']?.toString() ?? 'Переработка',
            'quantity_multiplier': 1.0,
            'default_quantity': 0.0,
            'source_unit': firstMaterial['unit'],
            'quantity_unit': firstOutput['unit'],
            'products_store_id': storeId,
            'products_store_name': storeName,
            'materials_store_id': materialsStoreId,
            'materials_store_name': materialsStoreName,
            'config_json': jsonEncode(config),
          },
        ],
      };
      if (!mounted) return;
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => ProductionEntryPage(template: transientTemplate),
        ),
      );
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

  @override
  Widget build(BuildContext context) {
    final plans = _filteredPlans;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Переработка'),
        actions: [
          IconButton(
            tooltip: 'Обновить техкарты',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _loading ? null : _createSavedList,
        icon: const Icon(Icons.playlist_add),
        label: const Text('Новый список'),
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
                        decoration: InputDecoration(
                          labelText: 'Какую техкарту добавить?',
                          prefixIcon: const Icon(Icons.search),
                          suffixIcon: _searching
                              ? const Padding(
                                  padding: EdgeInsets.all(12),
                                  child: SizedBox(width: 18, height: 18,
                                    child: CircularProgressIndicator(strokeWidth: 2)),
                                )
                              : null,
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Выбери техкарту — сразу откроется технологическая операция. Склады подставляются автоматически.',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    ),
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(4, 8, 4, 4),
                            child: Text(
                              _search.isEmpty ? 'Избранные техкарты' : 'Результаты поиска',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ),
                          if (plans.isEmpty)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(4, 4, 4, 12),
                              child: Text(
                                _search.isEmpty
                                    ? 'Избранных техкарт пока нет. Найди техкарту через поиск и нажми на звезду.'
                                    : 'Техкарты не найдены.',
                              ),
                            )
                          else
                            ...plans.map((plan) {
                              final id = _remoteId(plan);
                              final opening = _openingPlanId == id;
                              final favorite = _favoriteIds.contains(id);
                              return Card(
                                child: ListTile(
                                  leading: const CircleAvatar(
                                    child: Icon(Icons.sync_alt_outlined),
                                  ),
                                  title: Text(plan['name']?.toString() ?? 'Без названия'),
                                  subtitle: (plan['code']?.toString() ?? '').isEmpty
                                      ? null
                                      : Text('Код: ${plan['code']}'),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        tooltip: 'Настройки организации и складов',
                                        onPressed: () => _editPlanDefaults(plan),
                                        icon: const Icon(Icons.tune),
                                      ),
                                      IconButton(
                                        tooltip: favorite ? 'Убрать из избранного' : 'В избранное',
                                        onPressed: () => _toggleFavorite(plan),
                                        icon: Icon(
                                          favorite ? Icons.star : Icons.star_border,
                                          color: favorite ? Theme.of(context).colorScheme.primary : null,
                                        ),
                                      ),
                                      if (opening)
                                        const SizedBox(
                                          width: 22,
                                          height: 22,
                                          child: CircularProgressIndicator(strokeWidth: 2),
                                        )
                                      else
                                        const Icon(Icons.chevron_right),
                                    ],
                                  ),
                                  onTap: opening ? null : () => _startPlan(plan),
                                ),
                              );
                            }),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(4, 20, 4, 4),
                            child: Text(
                              'Сохранённые списки переработки',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ),
                          if (_templates.isEmpty)
                            const Padding(
                              padding: EdgeInsets.fromLTRB(4, 4, 4, 12),
                              child: Text('Сохранённых списков пока нет.'),
                            )
                          else
                            ..._templates.map((template) {
                              final items = template['items'] as List? ?? const [];
                              return Card(
                                child: ListTile(
                                  leading: const CircleAvatar(
                                    child: Icon(Icons.playlist_add_check),
                                  ),
                                  title: Text(template['name']?.toString() ?? ''),
                                  subtitle: Text('${items.length} техкарт'),
                                  trailing: PopupMenuButton<String>(
                                    tooltip: 'Действия со списком',
                                    onSelected: (value) {
                                      if (value == 'start') _startSavedList(template);
                                      if (value == 'delete') _deleteList(template);
                                    },
                                    itemBuilder: (_) => const [
                                      PopupMenuItem(
                                        value: 'start',
                                        child: Text('Заполнить обязательные поля'),
                                      ),
                                      PopupMenuItem(
                                        value: 'delete',
                                        child: Text('Удалить список'),
                                      ),
                                    ],
                                  ),
                                  onTap: () => _startSavedList(template),
                                ),
                              );
                            }),
                        ],
                      ),
                    ),
                  ],
                ),
    );
  }
}
