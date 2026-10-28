import '../../utils/smart_search.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/database_helper.dart';
import 'moysklad_api_client.dart';
import 'moysklad_settings_page.dart';

/// Первичное размещение существующих складских остатков по ячейкам МойСклад.
///
/// Раздел читает остатки и ячейки, сохраняет план локально и создаёт только
/// непроведённый документ перемещения. Проведение остаётся ручным в МойСклад.
class SlotPlacementPage extends StatefulWidget {
  const SlotPlacementPage({super.key});

  @override
  State<SlotPlacementPage> createState() => _SlotPlacementPageState();
}

class _SlotPlacementPageState extends State<SlotPlacementPage> {
  final MoySkladApiClient _api = MoySkladApiClient();
  final TextEditingController _searchController = TextEditingController();

  bool _loading = true;
  bool _configured = false;
  bool _saving = false;
  String? _error;
  String? _selectedStoreId;
  String _search = '';

  List<Map<String, dynamic>> _stores = [];
  List<Map<String, dynamic>> _zones = [];
  List<Map<String, dynamic>> _slots = [];
  List<Map<String, Object?>> _placementLines = [];
  String? _selectionStoreId;
  final Map<String, String> _selectedZoneByProduct = {};
  final Map<String, String> _selectedSlotByProduct = {};
  final Map<String, bool> _zeroOutByProduct = {};

  final Map<String, Map<String, dynamic>> _assortmentById = {};
  final Map<String, double> _stockByProduct = {};
  final Map<String, double> _placedByProduct = {};
  final Map<String, Map<String, double>> _placedByProductAndSlot = {};

  @override
  void initState() {
    super.initState();
    _loadStores();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  String _idOf(Map row) {
    final id = row['id']?.toString();
    if (id != null && id.isNotEmpty) return id;
    final href = ((row['meta'] as Map?)?['href'])?.toString() ?? '';
    final parts = href.split('/').where((part) => part.isNotEmpty).toList();
    return parts.isEmpty ? '' : parts.last;
  }

  String _hrefOf(Map row) =>
      ((row['meta'] as Map?)?['href'])?.toString() ?? '';

  String _typeOf(Map row) {
    final metaType = ((row['meta'] as Map?)?['type'])?.toString();
    if (metaType != null && metaType.isNotEmpty) return metaType;
    final href = _hrefOf(row);
    final parts = href.split('/').where((part) => part.isNotEmpty).toList();
    final entityIndex = parts.indexOf('entity');
    if (entityIndex >= 0 && entityIndex + 1 < parts.length) {
      return parts[entityIndex + 1];
    }
    return '';
  }

  double _number(Object? value) =>
      value is num ? value.toDouble() : double.tryParse(value?.toString() ?? '') ?? 0;

  String _formatQuantity(double value) {
    if ((value - value.roundToDouble()).abs() < 0.000001) {
      return value.toStringAsFixed(0);
    }
    return value
        .toStringAsFixed(3)
        .replaceAll(RegExp(r'0+$'), '')
        .replaceAll(RegExp(r'\.$'), '');
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(builder: (_) => const MoySkladSettingsPage()),
    );
    if (mounted) await _loadStores();
  }

  Future<void> _openApiLog() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(builder: (_) => const _MoySkladApiLogPage()),
    );
  }

  Future<void> _loadStores() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final configured = await _api.isConfigured;
      if (!configured) {
        if (!mounted) return;
        setState(() {
          _configured = false;
          _stores = [];
          _selectedStoreId = null;
          _loading = false;
        });
        return;
      }

      final stores = await _api.getStores();
      if (!mounted) return;
      String? selected = _selectedStoreId;
      if (selected == null || !stores.any((store) => _idOf(store) == selected)) {
        selected = stores.isEmpty ? null : _idOf(stores.first);
      }
      setState(() {
        _configured = true;
        _stores = stores;
        _selectedStoreId = selected;
        _loading = false;
      });
      if (selected != null && selected.isNotEmpty) {
        await _loadStoreData(selected);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString();
        _loading = false;
      });
    }
  }

  Future<void> _loadStoreData(String storeId) async {
    setState(() {
      _selectedStoreId = storeId;
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait<dynamic>([
        _api.getStoreZones(storeId),
        _api.getStoreSlots(storeId),
        _api.getStockByStoreCurrent(storeId),
        _api.getStockBySlotCurrent(storeId),
        _api.getAssortmentCatalog(),
      ]);
      final zones = (results[0] as List).cast<Map<String, dynamic>>();
      final slots = (results[1] as List).cast<Map<String, dynamic>>();
      final stockRows = (results[2] as List).cast<Map<String, dynamic>>();
      final slotStockRows = (results[3] as List).cast<Map<String, dynamic>>();
      final assortment = (results[4] as List).cast<Map<String, dynamic>>();

      final assortmentById = <String, Map<String, dynamic>>{};
      for (final item in assortment) {
        final id = _idOf(item);
        if (id.isNotEmpty) assortmentById[id] = item;
      }

      final stockByProduct = <String, double>{};
      for (final row in stockRows) {
        final id = row['assortmentId']?.toString() ?? '';
        if (id.isEmpty) continue;
        stockByProduct[id] = (stockByProduct[id] ?? 0) + _number(row['stock']);
      }

      final placedByProduct = <String, double>{};
      final placedByProductAndSlot = <String, Map<String, double>>{};
      for (final row in slotStockRows) {
        final productId = row['assortmentId']?.toString() ?? '';
        final slotId = row['slotId']?.toString() ?? '';
        if (productId.isEmpty || slotId.isEmpty || slotId == 'null') continue;
        final quantity = _number(row['stock']);
        placedByProduct[productId] = (placedByProduct[productId] ?? 0) + quantity;
        final bySlot = placedByProductAndSlot.putIfAbsent(productId, () => {});
        bySlot[slotId] = (bySlot[slotId] ?? 0) + quantity;
      }

      final db = await DatabaseHelper.instance.database;
      final lines = await db.query(
        'moysklad_slot_placement_lines',
        where: 'store_id = ?',
        whereArgs: [storeId],
        orderBy: 'id ASC',
      );

      if (!mounted) return;
      if (_selectionStoreId != storeId) {
        _selectedZoneByProduct.clear();
        _selectedSlotByProduct.clear();
        _zeroOutByProduct.clear();
        _selectionStoreId = storeId;
      }
      setState(() {
        _zones = zones;
        _slots = slots;
        _assortmentById
          ..clear()
          ..addAll(assortmentById);
        _stockByProduct
          ..clear()
          ..addAll(stockByProduct);
        _placedByProduct
          ..clear()
          ..addAll(placedByProduct);
        _placedByProductAndSlot
          ..clear()
          ..addAll(placedByProductAndSlot);
        _placementLines = lines;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString();
        _loading = false;
      });
    }
  }

  Map<String, dynamic>? get _selectedStore {
    final id = _selectedStoreId;
    if (id == null) return null;
    for (final store in _stores) {
      if (_idOf(store) == id) return store;
    }
    return null;
  }

  double _unplacedQuantity(String productId) {
    final total = _stockByProduct[productId] ?? 0;
    final placed = _placedByProduct[productId] ?? 0;
    // Keep negative unplaced balances: they must be moved from the selected
    // slot back to the warehouse without a slot to zero that balance.
    return total - placed;
  }

  List<String> get _stockDiscrepancies {
    final ids = <String>{..._stockByProduct.keys, ..._placedByProduct.keys};
    return ids.where((id) {
      final total = _stockByProduct[id] ?? 0;
      final placed = _placedByProduct[id] ?? 0;
      return placed > total + 0.000001;
    }).toList();
  }

  List<Map<String, dynamic>> get _allUnplacedProducts {
    final ids = <String>{..._stockByProduct.keys, ..._placedByProduct.keys,
      ..._placedByProductAndSlot.keys}
        .where((id) {
          final stock = _stockByProduct[id] ?? 0;
          final placed = _placedByProduct[id] ?? 0;
          final unplaced = _unplacedQuantity(id);
          final slotBalances = _placedByProductAndSlot[id]?.values ?? const <double>[];
          return stock.abs() > 0.000001 ||
              placed.abs() > 0.000001 ||
              unplaced.abs() > 0.000001 ||
              slotBalances.any((value) => value.abs() > 0.000001);
        }).toList()
      ..sort((a, b) {
        final aName = (_assortmentById[a]?['name']?.toString() ?? a).toLowerCase();
        final bName = (_assortmentById[b]?['name']?.toString() ?? b).toLowerCase();
        return aName.compareTo(bName);
      });

    return ids.map((id) {
      final item = _assortmentById[id];
      return <String, dynamic>{
        'id': id,
        'name': item?['name']?.toString() ?? 'Номенклатура $id',
        'item': item,
        'stock': _stockByProduct[id] ?? 0,
        'placed': _placedByProduct[id] ?? 0,
        'unplaced': _unplacedQuantity(id),
      };
    }).toList();
  }

  List<Map<String, dynamic>> get _unplacedProducts {
    final query = _search.trim().toLowerCase();
    // Apply the latest local decision per product, so returning a line makes
    // the product available even if older history rows remain in the database.
    final latestStatusByProduct = <String, String>{};
    for (final line in _placementLines) {
      final id = line['assortment_id']?.toString() ?? '';
      if (id.isNotEmpty) latestStatusByProduct[id] = line['status']?.toString() ?? '';
    }
    final syncedProductIds = latestStatusByProduct.entries
        .where((entry) => entry.value == 'document_created' || entry.value == 'completed')
        .map((entry) => entry.key)
        .toSet();
    return _allUnplacedProducts.where((item) {
      if (syncedProductIds.contains(item['id'])) return false;
      return matchesSmartSearch(query, [item['name']]);
    }).toList();
  }

  String? _zoneIdForSlot(Map<String, dynamic> slot) {
    final zone = slot['zone'];
    if (zone is Map) {
      final id = zone['id']?.toString();
      if (id != null && id.isNotEmpty) return id;
      final meta = zone['meta'];
      final href = meta is Map ? meta['href']?.toString() ?? '' : '';
      final parts = href.split('/').where((part) => part.isNotEmpty).toList();
      if (parts.isNotEmpty) return parts.last;
    }
    return null;
  }

  List<Map<String, dynamic>> _slotsForZone(String zoneId) =>
      _slots.where((slot) => _zoneIdForSlot(slot) == zoneId).toList();

  Future<void> _selectZoneForProduct(String productId, String? zoneId) async {
    if (zoneId == null) return;
    setState(() {
      _selectedZoneByProduct[productId] = zoneId;
      final selectedSlotId = _selectedSlotByProduct[productId];
      if (selectedSlotId != null &&
          !_slotsForZone(zoneId).any((slot) => _idOf(slot) == selectedSlotId)) {
        _selectedSlotByProduct.remove(productId);
      }
    });
  }

  Future<void> _selectSlotForProduct(String productId, String? slotId) async {
    if (slotId == null) return;
    setState(() => _selectedSlotByProduct[productId] = slotId);
  }

  String? _draftValidationError() {
    final zeroOutProducts = _allUnplacedProducts
        .where((product) => _zeroOutByProduct[product['id'] as String] == true)
        .toList();
    final placementProducts = _allUnplacedProducts.where((product) {
      final id = product['id'] as String;
      return _zeroOutByProduct[id] != true &&
          _selectedSlotByProduct[id] != null &&
          _number(product['unplaced']).abs() > 0.000001;
    }).toList();
    if (zeroOutProducts.isEmpty && placementProducts.isEmpty) {
      return 'Выбери ячейку для размещения товара или отметь товар «Свести к 0».';
    }

    for (final product in [...zeroOutProducts, ...placementProducts]) {
      final item = product['item'] as Map<String, dynamic>?;
      if (item == null || _hrefOf(item).isEmpty || _typeOf(item).isEmpty) {
        return 'Не удалось определить номенклатуру МойСклад для товара «${product['name']}».';
      }
    }
    for (final product in placementProducts) {
      final productId = product['id'] as String;
      final zoneId = _selectedZoneByProduct[productId];
      final slotId = _selectedSlotByProduct[productId];
      if (zoneId == null || slotId == null) {
        return 'Для товара «${product['name']}» выбери сначала зону, затем ячейку.';
      }
      if (!_slotsForZone(zoneId).any((slot) => _idOf(slot) == slotId)) {
        return 'Ячейка товара «${product['name']}» не относится к выбранной зоне. Выбери её заново.';
      }
      final unplaced = _unplacedQuantity(productId);
      if (unplaced < -0.000001) {
        final currentSlotQuantity = _placedByProductAndSlot[productId]?[slotId] ?? 0;
        if (currentSlotQuantity - unplaced.abs() >= -0.000001) {
          return 'Для товара «${product['name']}» выбери ячейку, в которой текущий остаток меньше ${_formatQuantity(unplaced.abs())}.';
        }
      }
    }
    return null;
  }

  Future<void> _createDraftMovement() async {
    final validationError = _draftValidationError();
    if (validationError != null) {
      _showMessage(validationError);
      return;
    }
    final store = _selectedStore;
    if (store == null) return;

    final zeroOutProducts = _allUnplacedProducts
        .where((product) => _zeroOutByProduct[product['id'] as String] == true)
        .toList();
    final placementProducts = _allUnplacedProducts.where((product) {
      final id = product['id'] as String;
      return _zeroOutByProduct[id] != true &&
          _selectedSlotByProduct[id] != null &&
          _number(product['unplaced']).abs() > 0.000001;
    }).toList();

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Синхронизировать размещение?'),
        content: Text(
          'Склад: ${store['name']}\n'
          'Товаров для размещения: ${placementProducts.length}\n'
          'Товаров для обнуления: ${zeroOutProducts.length}\n\n'
          'Будут созданы только необходимые черновики: один документ перемещения, одно списание для положительных остатков и одно оприходование для отрицательных. В документах обнуления остатки будут разбиты по ячейкам и по остатку без ячейки.\n\n'
          'Все документы останутся непроведёнными. Проверь их в МойСклад и проводи вручную.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Создать черновики'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _saving = true;
      _error = null;
    });

    final storeId = _idOf(store);
    final db = await DatabaseHelper.instance.database;
    try {
      await db.delete(
        'moysklad_slot_placement_lines',
        where: 'store_id = ? AND status = ?',
        whereArgs: [storeId, 'draft'],
      );

      String slotHref(Map<String, dynamic> slot) {
        final href = _hrefOf(slot);
        if (href.isNotEmpty) return href;
        return 'https://api.moysklad.ru/api/remap/1.2/entity/store/$storeId/slots/${_idOf(slot)}';
      }

      Future<void> saveLine({
        required Map<String, dynamic> product,
        required Map<String, dynamic> response,
        required String? slotId,
        required String? slotName,
        required String? slotUrl,
        required double baseline,
        required double expectedChange,
        required String fallbackName,
      }) async {
        final item = product['item'] as Map<String, dynamic>;
        await db.insert('moysklad_slot_placement_lines', {
          'store_id': storeId,
          'store_name': store['name']?.toString() ?? '',
          'assortment_id': product['id'] as String,
          'assortment_name': product['name'] as String,
          'assortment_href': _hrefOf(item),
          'assortment_type': _typeOf(item),
          'slot_id': slotId,
          'slot_name': slotName,
          'slot_href': slotUrl,
          'baseline_slot_quantity': baseline,
          'quantity': expectedChange,
          'status': 'document_created',
          'movement_id': _idOf(response),
          'movement_name': response['name']?.toString() ?? fallbackName,
          'updated_at': DateTime.now().toIso8601String(),
        });
      }

      if (placementProducts.isNotEmpty) {
        final lines = <Map<String, dynamic>>[];
        final slotsByProduct = <String, Map<String, dynamic>>{};
        for (final product in placementProducts) {
          final productId = product['id'] as String;
          final item = product['item'] as Map<String, dynamic>;
          final slotId = _selectedSlotByProduct[productId]!;
          final slot = _slots.firstWhere((row) => _idOf(row) == slotId);
          slotsByProduct[productId] = slot;
          final unplaced = _number(product['unplaced']);
          lines.add({
            'assortmentHref': _hrefOf(item),
            'assortmentType': _typeOf(item),
            'quantity': unplaced.abs(),
            if (unplaced > 0) 'slotHref': slotHref(slot),
            if (unplaced < 0) 'sourceSlotHref': slotHref(slot),
          });
        }
        final response = await _api.createDraftSlotPlacementMove(
          store: store,
          lines: lines,
          nameSuffix: 'размещение по ячейкам',
        );
        for (final product in placementProducts) {
          final productId = product['id'] as String;
          final slot = slotsByProduct[productId]!;
          final quantity = _number(product['unplaced']);
          await saveLine(
            product: product,
            response: response,
            slotId: _idOf(slot),
            slotName: slot['name']?.toString() ?? '',
            slotUrl: slotHref(slot),
            baseline: _placedByProductAndSlot[productId]?[_idOf(slot)] ?? 0,
            expectedChange: quantity,
            fallbackName: 'LZakup — размещение по ячейкам',
          );
        }
      }

      final lossEntries = <Map<String, dynamic>>[];
      final enterEntries = <Map<String, dynamic>>[];
      for (final product in zeroOutProducts) {
        final productId = product['id'] as String;
        final item = product['item'] as Map<String, dynamic>;
        final slotBalances = _placedByProductAndSlot[productId] ?? const <String, double>{};
        for (final entry in slotBalances.entries) {
          final balance = entry.value;
          if (balance.abs() <= 0.000001) continue;
          final matchingSlots = _slots.where((row) => _idOf(row) == entry.key).toList();
          if (matchingSlots.isEmpty) {
            throw Exception('Не удалось найти ячейку для товара «${product['name']}». Обнови данные и повтори.');
          }
          final slot = matchingSlots.first;
          final row = {
            'product': product,
            'balance': balance,
            'slot': slot,
            'assortmentHref': _hrefOf(item),
            'assortmentType': _typeOf(item),
            'quantity': balance.abs(),
            'slotHref': slotHref(slot),
          };
          (balance > 0 ? lossEntries : enterEntries).add(row);
        }
        final unplaced = _unplacedQuantity(productId);
        if (unplaced.abs() > 0.000001) {
          final row = {
            'product': product,
            'balance': unplaced,
            'slot': null,
            'assortmentHref': _hrefOf(item),
            'assortmentType': _typeOf(item),
            'quantity': unplaced.abs(),
          };
          (unplaced > 0 ? lossEntries : enterEntries).add(row);
        }
      }

      Future<void> createZeroOutDocument(
        List<Map<String, dynamic>> entries, {
        required bool writeOff,
      }) async {
        if (entries.isEmpty) return;
        final response = await _api.createDraftSlotBalanceDocument(
          store: store,
          lines: entries.map((entry) => <String, dynamic>{
            'assortmentHref': entry['assortmentHref'],
            'assortmentType': entry['assortmentType'],
            'quantity': entry['quantity'],
            if (entry['slotHref'] != null) 'slotHref': entry['slotHref'],
          }).toList(),
          writeOff: writeOff,
        );
        for (final entry in entries) {
          final product = entry['product'] as Map<String, dynamic>;
          final slot = entry['slot'] as Map<String, dynamic>?;
          final balance = _number(entry['balance']);
          await saveLine(
            product: product,
            response: response,
            slotId: slot == null ? null : _idOf(slot),
            slotName: slot == null ? 'Без ячейки' : slot['name']?.toString() ?? '',
            slotUrl: slot == null ? null : slotHref(slot),
            baseline: balance,
            expectedChange: -balance,
            fallbackName: writeOff
                ? 'LZakup — обнуление — списание'
                : 'LZakup — обнуление — оприходование',
          );
        }
      }

      await createZeroOutDocument(lossEntries, writeOff: true);
      await createZeroOutDocument(enterEntries, writeOff: false);

      if (!mounted) return;
      final createdTypes = <String>[
        if (placementProducts.isNotEmpty) 'перемещение',
        if (lossEntries.isNotEmpty) 'списание',
        if (enterEntries.isNotEmpty) 'оприходование',
      ];
      final successMessage = createdTypes.isEmpty
          ? 'Нет изменений для синхронизации.'
          : 'Созданы черновики: ${createdTypes.join(', ')}. Проверь документы в МойСклад и проводи вручную.';
      await _loadStoreData(storeId);
      if (!mounted) return;
      _showMessage(successMessage);
    } catch (error) {
      if (!mounted) return;
      await _loadStoreData(storeId);
      if (!mounted) return;
      setState(() => _error = 'Ошибка синхронизации: ${error.toString()}');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _verifyCreatedMovement() async {
    final created = _placementLines
        .where((line) => line['status'] == 'document_created')
        .toList();
    if (created.isEmpty) {
      _showMessage('Нет созданных черновиков для проверки.');
      return;
    }
    final storeId = _selectedStoreId;
    if (storeId == null) return;
    await _loadStoreData(storeId);
    if (!mounted) return;

    final freshCreated = _placementLines
        .where((line) => line['status'] == 'document_created')
        .toList();
    final expected = <String, double>{};
    final baseline = <String, double>{};
    final zeroOutProductIds = <String>{};
    for (final line in freshCreated) {
      final productId = line['assortment_id']?.toString() ?? '';
      final movementName = line['movement_name']?.toString().toLowerCase() ?? '';
      if (movementName.contains('обнуление')) {
        zeroOutProductIds.add(productId);
        continue;
      }
      final slotId = line['slot_id']?.toString() ?? '';
      if (slotId.isEmpty) continue;
      final key = '$productId|$slotId';
      expected[key] = (expected[key] ?? 0) + _number(line['quantity']);
      baseline[key] = _number(line['baseline_slot_quantity']);
    }

    var allFound = expected.isNotEmpty || zeroOutProductIds.isNotEmpty;
    for (final entry in expected.entries) {
      final parts = entry.key.split('|');
      final productId = parts.first;
      final slotId = parts.length > 1 ? parts[1] : '';
      final current = _placedByProductAndSlot[productId]?[slotId] ?? 0;
      final expectedQuantity = (baseline[entry.key] ?? 0) + entry.value;
      if ((current - expectedQuantity).abs() > 0.000001) {
        allFound = false;
        break;
      }
    }
    if (allFound) {
      for (final productId in zeroOutProductIds) {
        if ((_stockByProduct[productId] ?? 0).abs() > 0.000001 ||
            (_placedByProduct[productId] ?? 0).abs() > 0.000001 ||
            (_placedByProductAndSlot[productId]?.values.any(
                  (value) => value.abs() > 0.000001,
                ) ??
                false)) {
          allFound = false;
          break;
        }
      }
    }

    if (allFound) {
      final db = await DatabaseHelper.instance.database;
      await db.update(
        'moysklad_slot_placement_lines',
        {'status': 'completed', 'updated_at': DateTime.now().toIso8601String()},
        where: 'store_id = ? AND status = ?',
        whereArgs: [storeId, 'document_created'],
      );
      await _loadStoreData(storeId);
      _showMessage('Проверка подтверждена отчётом остатков МойСклад.');
    } else {
      _showMessage(
        'Ожидаемые остатки пока не подтверждены. Проверь, что все черновики проведены в МойСклад, и повтори проверку.',
      );
    }
  }

  Future<void> _restoreCompletedProduct(String productId) async {
    final storeId = _selectedStoreId;
    if (storeId == null || _saving) return;
    final db = await DatabaseHelper.instance.database;
    final changed = await db.update(
      'moysklad_slot_placement_lines',
      {
        'status': 'returned',
        'updated_at': DateTime.now().toIso8601String(),
      },
      where: 'store_id = ? AND assortment_id = ? AND status IN (?, ?)',
      whereArgs: [storeId, productId, 'document_created', 'completed'],
    );
    await _loadStoreData(storeId);
    if (mounted) {
      _showMessage(
        changed > 0
            ? 'Товар возвращён в список доступных. Ожидание снято локально; документ в МойСклад не удалён и не изменён.'
            : 'Нет подтверждённых записей для возврата.',
      );
    }
  }

  Future<void> _restoreAllCompletedProducts() async {
    final storeId = _selectedStoreId;
    if (storeId == null || _saving) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Вернуть товары?'),
        content: const Text(
          'Все ожидающие подтверждения и уже подтверждённые товары этого склада снова появятся в списке доступных. Документы в МойСклад не удаляются и не изменяются.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Вернуть все'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final db = await DatabaseHelper.instance.database;
    final changed = await db.update(
      'moysklad_slot_placement_lines',
      {
        'status': 'returned',
        'updated_at': DateTime.now().toIso8601String(),
      },
      where: 'store_id = ? AND status IN (?, ?)',
      whereArgs: [storeId, 'document_created', 'completed'],
    );
    await _loadStoreData(storeId);
    if (mounted) {
      _showMessage(
        changed > 0
            ? 'Возвращено записей: $changed. Ожидание снято локально; документы в МойСклад не изменены.'
            : 'Нет подтверждённых товаров для возврата.',
      );
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Widget _buildPlacementLine(Map<String, Object?> line) {
    final status = line['status']?.toString() ?? 'document_created';
    final movementId = line['movement_id']?.toString();
    final statusLabel = status == 'completed'
        ? 'Размещение подтверждено'
        : 'Ожидает подтверждения · документ ID: ${movementId ?? 'не определён'}';
    return Card(
      child: ListTile(
        leading: Icon(
          status == 'completed' ? Icons.check_circle : Icons.pending_actions,
        ),
        title: Text(line['assortment_name']?.toString() ?? 'Товар'),
        subtitle: Text(
          '${_formatQuantity(_number(line['quantity']))} · ${line['slot_name'] ?? 'ячейка не указана'}\\n$statusLabel',
        ),
        isThreeLine: true,
        trailing: (status == 'completed' || status == 'document_created')
            ? IconButton(
                tooltip: 'Вернуть товар в доступные',
                onPressed: _saving
                    ? null
                    : () => _restoreCompletedProduct(
                          line['assortment_id']?.toString() ?? '',
                        ),
                icon: const Icon(Icons.undo),
              )
            : null,
      ),
    );
  }

  Widget _buildUnplacedProductCard(Map<String, dynamic> product) {
    final productId = product['id'] as String;
    final selectedZoneId = _selectedZoneByProduct[productId];
    final selectedSlotId = _selectedSlotByProduct[productId];
    final availableSlots = selectedZoneId == null
        ? <Map<String, dynamic>>[]
        : _slotsForZone(selectedZoneId);
    final zoneExists = selectedZoneId != null &&
        _zones.any((zone) => _idOf(zone) == selectedZoneId);
    final slotValue = availableSlots.any((slot) => _idOf(slot) == selectedSlotId)
        ? selectedSlotId
        : null;

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(product['name'] as String, style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 6),
            Text(
              'Остаток склада: ${_formatQuantity(product['stock'] as double)} · '
              'В ячейках: ${_formatQuantity(product['placed'] as double)} · '
              'Без ячейки: ${_formatQuantity(product['unplaced'] as double)}',
            ),
            const SizedBox(height: 8),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _zeroOutByProduct[productId] == true,
              title: const Text('Свести остаток к 0'),
              subtitle: const Text('Списание положительного и/или оприходование отрицательного остатка по складу и всем ячейкам'),
              controlAffinity: ListTileControlAffinity.leading,
              onChanged: _saving
                  ? null
                  : (value) => setState(() {
                        _zeroOutByProduct[productId] = value == true;
                      }),
            ),
            const SizedBox(height: 4),
            DropdownButtonFormField<String>(
              initialValue: zoneExists ? selectedZoneId : null,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: '1. Зона хранения',
                border: OutlineInputBorder(),
              ),
              items: _zones.map((zone) {
                final id = _idOf(zone);
                return DropdownMenuItem<String>(
                  value: id,
                  child: Text(zone['name']?.toString() ?? 'Зона без названия'),
                );
              }).toList(),
              onChanged: _saving || _zones.isEmpty || _zeroOutByProduct[productId] == true
                  ? null
                  : (value) => _selectZoneForProduct(productId, value),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              key: ValueKey('slot-$productId-${selectedZoneId ?? 'none'}'),
              initialValue: slotValue,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: '2. Ячейка хранения',
                border: OutlineInputBorder(),
              ),
              items: availableSlots.map((slot) {
                return DropdownMenuItem<String>(
                  value: _idOf(slot),
                  child: Text(slot['name']?.toString() ?? 'Ячейка без названия'),
                );
              }).toList(),
              onChanged: _saving || availableSlots.isEmpty || _zeroOutByProduct[productId] == true
                  ? null
                  : (value) => _selectSlotForProduct(productId, value),
            ),
            if (selectedZoneId != null && availableSlots.isEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text('В этой зоне нет доступных ячеек. Выбери другую зону.'),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final created = _placementLines.where((line) => line['status'] == 'document_created').toList();
    final completed = _placementLines.where((line) => line['status'] == 'completed').toList();
    final products = _unplacedProducts;
    final draftError = _draftValidationError();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Размещение по ячейкам'),
        actions: [
          IconButton(
            tooltip: 'Лог запросов МойСклад',
            onPressed: _openApiLog,
            icon: const Icon(Icons.article_outlined),
          ),
          IconButton(
            tooltip: 'Настройки МойСклад',
            onPressed: _openSettings,
            icon: const Icon(Icons.settings_outlined),
          ),
          IconButton(
            tooltip: 'Обновить данные',
            onPressed: _loading || _saving ? null : () {
              final storeId = _selectedStoreId;
              if (storeId == null) {
                _loadStores();
              } else {
                _loadStoreData(storeId);
              }
            },
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: !_configured && !_loading
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.cloud_off_outlined, size: 48),
                    const SizedBox(height: 12),
                    const Text('Сначала подключи МойСклад и сохрани токен в настройках.'),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: _openSettings,
                      icon: const Icon(Icons.settings_outlined),
                      label: const Text('Подключить МойСклад'),
                    ),
                  ],
                ),
              ),
            )
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: DropdownButtonFormField<String>(
                    initialValue: _selectedStoreId,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Склад МойСклад',
                      border: OutlineInputBorder(),
                    ),
                    items: _stores.map((store) {
                      return DropdownMenuItem<String>(
                        value: _idOf(store),
                        child: Text(store['name']?.toString() ?? 'Склад'),
                      );
                    }).toList(),
                    onChanged: _loading || _saving
                        ? null
                        : (value) {
                            if (value != null) _loadStoreData(value);
                          },
                  ),
                ),
                if (_selectedStoreId != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Ячеек: ${_slots.length} · Зон: ${_zones.length} · Неразмещённых товаров: ${products.length}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                        if (_saving) const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      ],
                    ),
                  ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    child: Material(
                      color: Theme.of(context).colorScheme.errorContainer,
                      borderRadius: BorderRadius.circular(8),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(child: SelectableText(_error!)),
                            IconButton(
                              tooltip: 'Копировать ошибку и ответ МойСклад',
                              onPressed: () async {
                                final messenger = ScaffoldMessenger.of(context);
                                await Clipboard.setData(
                                  ClipboardData(text: _error!),
                                );
                                if (!mounted) return;
                                messenger.showSnackBar(
                                  const SnackBar(
                                    content: Text('Ошибка и ответ МойСклад скопированы.'),
                                  ),
                                );
                              },
                              icon: const Icon(Icons.copy),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                Expanded(
                  child: _loading
                      ? const Center(child: CircularProgressIndicator())
                      : RefreshIndicator(
                          onRefresh: () async {
                            if (_selectedStoreId != null) {
                              await _loadStoreData(_selectedStoreId!);
                            }
                          },
                          child: ListView(
                            padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
                            children: [
                              const Card(
                                child: Padding(
                                  padding: EdgeInsets.all(12),
                                  child: Text(
                                    'Для размещения выбери зону и ячейку. Если товар не должен числиться на этом складе, отметь «Свести остаток к 0»: положительные остатки попадут в списание, отрицательные — в оприходование. Обнуление учитывает остаток без ячейки и остаток в каждой ячейке. Все документы останутся черновиками; проведение — вручную в МойСклад.',
                                  ),
                                ),
                              ),
                              TextField(
                                controller: _searchController,
                                decoration: InputDecoration(
                                  labelText: 'Поиск товаров',
                                  prefixIcon: const Icon(Icons.search),
                                  suffixIcon: _search.isEmpty
                                      ? null
                                      : IconButton(
                                          onPressed: () {
                                            _searchController.clear();
                                            setState(() => _search = '');
                                          },
                                          icon: const Icon(Icons.clear),
                                        ),
                                  border: const OutlineInputBorder(),
                                ),
                                onChanged: (value) => setState(() => _search = value),
                              ),
                              const SizedBox(height: 12),
                              if (_stockDiscrepancies.isNotEmpty)
                                Card(
                                  color: Theme.of(context).colorScheme.errorContainer,
                                  child: Padding(
                                    padding: const EdgeInsets.all(12),
                                    child: Text(
                                      'Внимание: сумма по ячейкам больше остатка склада для ${_stockDiscrepancies.length} позиций. Это расхождение можно проверить при инвентаризации; оно не блокирует размещение остальных остатков.',
                                    ),
                                  ),
                                ),
                              if (_slots.isEmpty)
                                const Card(
                                  child: Padding(
                                    padding: EdgeInsets.all(12),
                                    child: Text(
                                      'В этом складе нет ячеек. Сначала создай ячейки в МойСклад, затем обнови данные.',
                                    ),
                                  ),
                                ),
                              if (created.isNotEmpty) ...[
                                const SizedBox(height: 16),
                                Text('Синхронизированные товары — черновики созданы (${created.length})',
                                    style: Theme.of(context).textTheme.titleMedium),
                                for (final line in created) _buildPlacementLine(line),
                                const SizedBox(height: 8),
                                OutlinedButton.icon(
                                  onPressed: _saving ? null : _verifyCreatedMovement,
                                  icon: const Icon(Icons.fact_check_outlined),
                                  label: const Text('Проверить после проведения черновиков'),
                                ),
                                const Text(
                                  'Открой соответствующие разделы МойСклад, проверь созданные черновики перемещения, списания и оприходования и проводи только после проверки строк и количеств.',
                                ),
                              ],
                              if (created.isNotEmpty || completed.isNotEmpty) ...[
                                const SizedBox(height: 16),
                                ExpansionTile(
                                  title: Text('Синхронизированные — ожидают или подтверждены (${created.length + completed.length})'),
                                  children: [
                                    Align(
                                      alignment: Alignment.centerRight,
                                      child: Padding(
                                        padding: const EdgeInsets.only(right: 12),
                                        child: TextButton.icon(
                                          onPressed: _saving ? null : _restoreAllCompletedProducts,
                                          icon: const Icon(Icons.undo),
                                          label: const Text('Вернуть ожидающие и подтверждённые'),
                                        ),
                                      ),
                                    ),
                                    ...created.map(_buildPlacementLine),
                                    ...completed.map(_buildPlacementLine),
                                  ],
                                ),
                              ],
                              const SizedBox(height: 16),
                              Text('Товары для размещения или обнуления (${products.length})',
                                  style: Theme.of(context).textTheme.titleMedium),
                              if (products.isEmpty)
                                const Padding(
                                  padding: EdgeInsets.all(20),
                                  child: Text(
                                    'Ненулевых остатков для размещения или обнуления не найдено. Если это неожиданно, обнови данные и проверь отчёт остатков в МойСклад.',
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                              for (final product in products)
                                _buildUnplacedProductCard(product),
                               const SizedBox(height: 16),
                            ],
                          ),
                        ),
                ),
              ],
            ),
      bottomNavigationBar: _configured && _selectedStoreId != null
          ? SafeArea(
              child: Material(
                elevation: 8,
                color: Theme.of(context).colorScheme.surface,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (draftError != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              draftError,
                              style: TextStyle(color: Theme.of(context).colorScheme.error),
                            ),
                          ),
                        ),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: _saving || _loading || draftError != null
                              ? null
                              : _createDraftMovement,
                          icon: _saving
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.sync),
                          label: Text(_saving ? 'Синхронизация…' : 'Синхронизировать'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            )
          : null,
    );
  }
}

class _MoySkladApiLogPage extends StatefulWidget {
  const _MoySkladApiLogPage();

  @override
  State<_MoySkladApiLogPage> createState() => _MoySkladApiLogPageState();
}

class _MoySkladApiLogPageState extends State<_MoySkladApiLogPage> {
  List<Map<String, Object?>> _logs = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadLogs();
  }

  Future<void> _loadLogs() async {
    setState(() => _loading = true);
    try {
      final db = await DatabaseHelper.instance.database;
      final rows = await db.query(
        'moysklad_api_logs',
        orderBy: 'id DESC',
        limit: 500,
      );
      if (!mounted) return;
      setState(() {
        _logs = rows;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось прочитать лог: $error')),
      );
    }
  }

  String _formatLog(Map<String, Object?> row) {
    final out = StringBuffer()
      ..writeln(row['created_at'] ?? '')
      ..writeln('${row['method'] ?? ''} ${row['path'] ?? ''}')
      ..writeln('HTTP: ${row['status_code'] ?? 'ответ не получен'}');
    final request = row['request_body']?.toString() ?? '';
    final response = row['response_body']?.toString() ?? '';
    final error = row['error']?.toString() ?? '';
    if (request.isNotEmpty) out..writeln('ЗАПРОС:')..writeln(request);
    if (response.isNotEmpty) out..writeln('ОТВЕТ:')..writeln(response);
    if (error.isNotEmpty) out..writeln('ОШИБКА:')..writeln(error);
    return out.toString().trim();
  }

  String get _allLogsText => _logs.reversed
      .map(_formatLog)
      .join('\n\n--------------------\n\n');

  Future<void> _copyLogs() async {
    if (_logs.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: _allLogsText));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Лог скопирован в буфер обмена.')),
    );
  }

  Future<void> _clearLogs() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Очистить лог?'),
        content: const Text('Записи API МойСклад будут удалены с устройства.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Очистить'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final db = await DatabaseHelper.instance.database;
    await db.delete('moysklad_api_logs');
    await _loadLogs();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Лог МойСклад'),
        actions: [
          IconButton(
            tooltip: 'Копировать весь лог',
            onPressed: _logs.isEmpty ? null : _copyLogs,
            icon: const Icon(Icons.copy_all_outlined),
          ),
          IconButton(
            tooltip: 'Очистить лог',
            onPressed: _logs.isEmpty ? null : _clearLogs,
            icon: const Icon(Icons.delete_outline),
          ),
          IconButton(
            tooltip: 'Обновить лог',
            onPressed: _loadLogs,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _logs.isEmpty
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'Записей пока нет. Вернись в «Размещение по ячейкам» и повтори действие, которое нужно проверить.',
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.all(12),
                  itemCount: _logs.length,
                  itemBuilder: (context, index) {
                    final row = _logs[index];
                    final status = row['status_code']?.toString() ?? 'нет ответа';
                    final error = row['error']?.toString();
                    final statusCode = row['status_code'];
                    final hasHttpError = statusCode is int &&
                        (statusCode < 200 || statusCode >= 300);
                    return Card(
                      child: ExpansionTile(
                        leading: Icon(
                          error != null || hasHttpError
                              ? Icons.error_outline
                              : Icons.receipt_long_outlined,
                        ),
                        title: Text('${row['method']} ${row['path']}'),
                        subtitle: Text(
                          '${row['created_at']} · HTTP $status${error == null ? '' : ' · ошибка'}',
                        ),
                        children: [
                          Padding(
                            padding: const EdgeInsets.all(12),
                            child: SelectableText(_formatLog(row)),
                          ),
                          Align(
                            alignment: Alignment.centerRight,
                            child: TextButton.icon(
                              onPressed: () async {
                                final messenger = ScaffoldMessenger.of(context);
                                await Clipboard.setData(
                                  ClipboardData(text: _formatLog(row)),
                                );
                                if (!mounted) return;
                                messenger.showSnackBar(
                                  const SnackBar(content: Text('Запись скопирована.')),
                                );
                              },
                              icon: const Icon(Icons.copy),
                              label: const Text('Копировать запись'),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
    );
  }
}
