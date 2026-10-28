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
        orderBy: 'status, assortment_name COLLATE NOCASE, id',
      );

      if (!mounted) return;
      if (_selectionStoreId != storeId) {
        _selectedZoneByProduct.clear();
        _selectedSlotByProduct.clear();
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

  bool get _hasCreatedDocument =>
      _placementLines.any((line) => line['status'] == 'document_created');

  List<String> get _stockDiscrepancies {
    final ids = <String>{..._stockByProduct.keys, ..._placedByProduct.keys};
    return ids.where((id) {
      final total = _stockByProduct[id] ?? 0;
      final placed = _placedByProduct[id] ?? 0;
      return placed > total + 0.000001;
    }).toList();
  }

  List<Map<String, dynamic>> get _allUnplacedProducts {
    final ids = <String>{..._stockByProduct.keys, ..._placedByProduct.keys}
        .where((id) => _unplacedQuantity(id).abs() > 0.000001)
        .toList()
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
    return _allUnplacedProducts.where((item) {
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
    if (_hasCreatedDocument) {
      return 'Сначала проверь и заверши уже созданный документ перемещения в МойСклад.';
    }
    final selectedProducts = _allUnplacedProducts
        .where((product) => _selectedSlotByProduct[product['id'] as String] != null)
        .toList();
    if (selectedProducts.isEmpty) {
      return 'Сначала выбери зону и ячейку хотя бы для одного товара.';
    }
    for (final product in selectedProducts) {
      final productId = product['id'] as String;
      final zoneId = _selectedZoneByProduct[productId];
      final slotId = _selectedSlotByProduct[productId];
      if (zoneId == null || slotId == null) {
        return 'Для товара «${product['name']}» выбери сначала зону, затем ячейку.';
      }
      if (!_slotsForZone(zoneId).any((slot) => _idOf(slot) == slotId)) {
        return 'Ячейка товара «${product['name']}» не относится к выбранной зоне. Выбери её заново.';
      }
      final item = product['item'] as Map<String, dynamic>?;
      if (item == null || _hrefOf(item).isEmpty || _typeOf(item).isEmpty) {
        return 'Не удалось определить номенклатуру МойСклад для товара «${product['name']}».';
      }
      final unplaced = _unplacedQuantity(productId);
      if (unplaced.abs() <= 0.000001) {
        return 'Для товара «${product['name']}» нет неразмещённого остатка для перемещения.';
      }
      if (unplaced < -0.000001) {
        final currentSlotQuantity =
            _placedByProductAndSlot[productId]?[slotId] ?? 0;
        if (currentSlotQuantity - unplaced.abs() >= -0.000001) {
          return 'Для товара «${product['name']}» выбери ячейку, в которой текущий остаток меньше ${_formatQuantity(unplaced.abs())}. После корректирующего перемещения остаток в выбранной ячейке должен стать отрицательным.';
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

    final selectedProducts = _allUnplacedProducts
        .where((product) => _selectedSlotByProduct[product['id'] as String] != null)
        .toList();
    final positiveProducts = selectedProducts
        .where((product) => _number(product['unplaced']) > 0.000001)
        .toList();
    final negativeProducts = selectedProducts
        .where((product) => _number(product['unplaced']) < -0.000001)
        .toList();

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Создать черновики перемещения?'),
        content: Text(
          'Склад: ${store['name']}\n'
          'Положительных остатков: ${positiveProducts.length}\n'
          'Отрицательных остатков: ${negativeProducts.length}\n\n'
          '${positiveProducts.isNotEmpty ? 'Первый документ: склад без ячейки → выбранные ячейки.' : ''}'
          '${positiveProducts.isNotEmpty && negativeProducts.isNotEmpty ? '\n' : ''}'
          '${negativeProducts.isNotEmpty ? 'Корректирующий документ: выбранные ячейки → склад без ячейки, количество равно модулю отрицательного остатка. Это обнулит остаток без ячейки и перенесёт расхождение в выбранные ячейки.' : ''}\n\n'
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

      Future<void> saveCreatedLines({
        required Map<String, dynamic> response,
        required List<Map<String, dynamic>> products,
        required Map<String, Map<String, dynamic>> slotsByProduct,
        required bool correction,
      }) async {
        final movementId = _idOf(response);
        final movementName = response['name']?.toString() ??
            (correction
                ? 'LZakup — корректировка отрицательных остатков'
                : 'LZakup — первичное размещение');
        await db.transaction((txn) async {
          for (final product in products) {
            final productId = product['id'] as String;
            final item = product['item'] as Map<String, dynamic>;
            final slot = slotsByProduct[productId]!;
            final slotId = _idOf(slot);
            final quantity = _number(product['unplaced']);
            await txn.insert('moysklad_slot_placement_lines', {
              'store_id': storeId,
              'store_name': store['name']?.toString() ?? '',
              'assortment_id': productId,
              'assortment_name': product['name'] as String,
              'assortment_href': _hrefOf(item),
              'assortment_type': _typeOf(item),
              'slot_id': slotId,
              'slot_name': slot['name']?.toString() ?? '',
              'slot_href': _hrefOf(slot).isNotEmpty
                  ? _hrefOf(slot)
                  : 'https://api.moysklad.ru/api/remap/1.2/entity/store/$storeId/slots/$slotId',
              'baseline_slot_quantity': _placedByProductAndSlot[productId]?[slotId] ?? 0,
              // Signed quantity records the expected change in the selected slot.
              'quantity': correction ? -quantity.abs() : quantity,
              'status': 'document_created',
              'movement_id': movementId,
              'movement_name': movementName,
              'updated_at': DateTime.now().toIso8601String(),
            });
          }
        });
      }

      Map<String, Map<String, dynamic>> slotsFor(List<Map<String, dynamic>> products) {
        final result = <String, Map<String, dynamic>>{};
        for (final product in products) {
          final productId = product['id'] as String;
          final slotId = _selectedSlotByProduct[productId]!;
          result[productId] = _slots.firstWhere((row) => _idOf(row) == slotId);
        }
        return result;
      }

      if (positiveProducts.isNotEmpty) {
        final selectedSlots = slotsFor(positiveProducts);
        final lines = <Map<String, dynamic>>[];
        for (final product in positiveProducts) {
          final productId = product['id'] as String;
          final item = product['item'] as Map<String, dynamic>;
          final slot = selectedSlots[productId]!;
          final slotId = _idOf(slot);
          lines.add({
            'assortmentHref': _hrefOf(item),
            'assortmentType': _typeOf(item),
            'quantity': _number(product['unplaced']),
            'slotHref': _hrefOf(slot).isNotEmpty
                ? _hrefOf(slot)
                : 'https://api.moysklad.ru/api/remap/1.2/entity/store/$storeId/slots/$slotId',
          });
        }
        final response = await _api.createDraftSlotPlacementMove(
          store: store,
          lines: lines,
          nameSuffix: 'первичное размещение',
        );
        await saveCreatedLines(
          response: response,
          products: positiveProducts,
          slotsByProduct: selectedSlots,
          correction: false,
        );
      }

      if (negativeProducts.isNotEmpty) {
        final selectedSlots = slotsFor(negativeProducts);
        final lines = <Map<String, dynamic>>[];
        for (final product in negativeProducts) {
          final productId = product['id'] as String;
          final item = product['item'] as Map<String, dynamic>;
          final slot = selectedSlots[productId]!;
          final slotId = _idOf(slot);
          lines.add({
            'assortmentHref': _hrefOf(item),
            'assortmentType': _typeOf(item),
            'quantity': _number(product['unplaced']).abs(),
            'sourceSlotHref': _hrefOf(slot).isNotEmpty
                ? _hrefOf(slot)
                : 'https://api.moysklad.ru/api/remap/1.2/entity/store/$storeId/slots/$slotId',
          });
        }
        final response = await _api.createDraftSlotPlacementMove(
          store: store,
          lines: lines,
          nameSuffix: 'корректировка отрицательных остатков',
        );
        await saveCreatedLines(
          response: response,
          products: negativeProducts,
          slotsByProduct: selectedSlots,
          correction: true,
        );
      }

      if (!mounted) return;
      _showMessage(
        positiveProducts.isNotEmpty && negativeProducts.isNotEmpty
            ? 'Созданы два непроведённых черновика: размещение положительных остатков и корректировка отрицательных. Проверь оба документа и проводи вручную.'
            : negativeProducts.isNotEmpty
                ? 'Создан черновик корректировки отрицательных остатков. Проверь документ и проводи вручную.'
                : 'Создан черновик размещения. Проверь документ и проводи вручную.',
      );
      await _loadStoreData(storeId);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = error.toString());
      // If the first document was created before a later request failed, reload
      // its saved lines so it remains visible and can still be checked.
      await _loadStoreData(storeId);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _verifyCreatedMovement() async {
    final created = _placementLines
        .where((line) => line['status'] == 'document_created')
        .toList();
    if (created.isEmpty) {
      _showMessage('Нет созданного документа для проверки.');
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
    for (final line in freshCreated) {
      final productId = line['assortment_id']?.toString() ?? '';
      final slotId = line['slot_id']?.toString() ?? '';
      final key = '$productId|$slotId';
      expected[key] = (expected[key] ?? 0) + _number(line['quantity']);
      baseline[key] = _number(line['baseline_slot_quantity']);
    }

    var allFound = expected.isNotEmpty;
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
      final db = await DatabaseHelper.instance.database;
      await db.update(
        'moysklad_slot_placement_lines',
        {'status': 'completed', 'updated_at': DateTime.now().toIso8601String()},
        where: 'store_id = ? AND status = ?',
        whereArgs: [storeId, 'document_created'],
      );
      await _loadStoreData(storeId);
      _showMessage('Размещение подтверждено отчётом остатков по ячейкам.');
    } else {
      _showMessage(
        'В отчёте пока не видно всех ожидаемых количеств. Проверь, проведён ли документ в МойСклад, и повтори проверку.',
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
        : 'Черновик создан · документ ID: ${movementId ?? 'не определён'}';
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
            const SizedBox(height: 10),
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
              onChanged: _saving || _zones.isEmpty
                  ? null
                  : (value) => _selectZoneForProduct(productId, value),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              key: ValueKey('slot-${productId}-${selectedZoneId ?? 'none'}'),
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
              onChanged: _saving || availableSlots.isEmpty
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
                                    'Для каждого товара выбери зону и ячейку. Положительные остатки попадут в документ размещения (склад без ячейки → ячейка). Для отрицательного остатка создаётся отдельный корректирующий документ (выбранная ячейка → склад без ячейки), чтобы обнулить остаток без ячейки и перенести минус в выбранную ячейку. Все документы останутся черновиками; проведение — вручную в МойСклад.',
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
                                Text('Ожидают проверки в МойСклад (${created.length})',
                                    style: Theme.of(context).textTheme.titleMedium),
                                for (final line in created) _buildPlacementLine(line),
                                const SizedBox(height: 8),
                                OutlinedButton.icon(
                                  onPressed: _saving ? null : _verifyCreatedMovement,
                                  icon: const Icon(Icons.fact_check_outlined),
                                  label: const Text('Проверить после проведения'),
                                ),
                                const Text(
                                  'Сначала открой «МойСклад → Перемещения», найди черновик по названию «LZakup — первичное размещение», проверь строки и только затем проведи его.',
                                ),
                              ],
                              if (completed.isNotEmpty) ...[
                                const SizedBox(height: 16),
                                ExpansionTile(
                                  title: Text('Подтверждённые размещения (${completed.length})'),
                                  children: completed.map(_buildPlacementLine).toList(),
                                ),
                              ],
                              const SizedBox(height: 16),
                              Text('Остатки без ячейки (${products.length})',
                                  style: Theme.of(context).textTheme.titleMedium),
                              if (products.isEmpty)
                                const Padding(
                                  padding: EdgeInsets.all(20),
                                  child: Text(
                                    'Неразмещённых остатков не найдено. Если это неожиданно, обнови данные и проверь отчёт остатков в МойСклад.',
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                              for (final product in products)
                                _buildUnplacedProductCard(product),
                              const SizedBox(height: 16),
                              FilledButton.icon(
                                onPressed: _saving || draftError != null
                                    ? null
                                    : _createDraftMovement,
                                icon: const Icon(Icons.description_outlined),
                                label: const Text('Создать черновики перемещения'),
                              ),
                              if (draftError != null)
                                Padding(
                                  padding: const EdgeInsets.only(top: 6),
                                  child: Text(
                                    draftError,
                                    style: TextStyle(color: Theme.of(context).colorScheme.error),
                                  ),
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
