import 'dart:math' as math;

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
    return math.max(0.0, total - placed).toDouble();
  }

  double _draftQuantityForProduct(String productId, {int? exceptLineId}) {
    var total = 0.0;
    for (final line in _placementLines) {
      if (line['status'] != 'draft' ||
          line['assortment_id'] != productId ||
          (exceptLineId != null && line['id'] == exceptLineId)) {
        continue;
      }
      total += _number(line['quantity']);
    }
    return total;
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

  List<Map<String, dynamic>> get _unplacedProducts {
    final query = _search.trim().toLowerCase();
    final ids = _stockByProduct.keys
        .where((id) => _unplacedQuantity(id) > 0.000001)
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
    }).where((item) {
      if (query.isEmpty) return true;
      return (item['name'] as String).toLowerCase().contains(query);
    }).toList();
  }

  String _zoneNameForSlot(Map<String, dynamic> slot) {
    final zone = slot['zone'];
    if (zone is Map && zone['name'] != null) return zone['name'].toString();
    var zoneHref = '';
    if (zone is Map) {
      final meta = zone['meta'];
      if (meta is Map) zoneHref = meta['href']?.toString() ?? '';
    }
    final zoneParts = zoneHref.split('/').where((part) => part.isNotEmpty).toList();
    final zoneId = zoneParts.isEmpty ? null : zoneParts.last;
    if (zoneId != null) {
      for (final row in _zones) {
        if (_idOf(row) == zoneId) return row['name']?.toString() ?? '';
      }
    }
    return '';
  }

  String _slotLabel(Map<String, dynamic> slot) {
    final zone = _zoneNameForSlot(slot);
    final name = slot['name']?.toString() ?? 'Ячейка без названия';
    return zone.isEmpty ? name : '$zone / $name';
  }

  Future<void> _addPlacementLine(Map<String, dynamic> product) async {
    final store = _selectedStore;
    final item = product['item'] as Map<String, dynamic>?;
    if (store == null || item == null || _slots.isEmpty) {
      _showMessage(_slots.isEmpty
          ? 'В выбранном складе пока нет ячеек. Создай ячейки в МойСклад и обнови список.'
          : 'Не удалось определить номенклатуру МойСклад для этой позиции.');
      return;
    }
    final productId = product['id'] as String;
    final remaining = _unplacedQuantity(productId) -
        _draftQuantityForProduct(productId);
    if (remaining <= 0.000001) {
      _showMessage('Для этого товара уже распределено всё неразмещённое количество.');
      return;
    }
    final href = _hrefOf(item);
    final type = _typeOf(item);
    if (href.isEmpty || type.isEmpty) {
      _showMessage('У товара нет корректной ссылки API. Не буду создавать для него размещение.');
      return;
    }
    final db = await DatabaseHelper.instance.database;
    await db.insert('moysklad_slot_placement_lines', {
      'store_id': _idOf(store),
      'store_name': store['name']?.toString() ?? '',
      'assortment_id': productId,
      'assortment_name': product['name'] as String,
      'assortment_href': href,
      'assortment_type': type,
      'slot_id': null,
      'slot_name': null,
      'slot_href': null,
      'baseline_slot_quantity': null,
      'quantity': remaining,
      'status': 'draft',
      'updated_at': DateTime.now().toIso8601String(),
    });
    await _loadStoreData(_idOf(store));
  }

  Future<void> _changeLineSlot(Map<String, Object?> line, String? slotId) async {
    if (slotId == null) return;
    final storeId = _selectedStoreId;
    if (storeId == null) return;
    Map<String, dynamic>? slot;
    for (final row in _slots) {
      if (_idOf(row) == slotId) {
        slot = row;
        break;
      }
    }
    if (slot == null) return;

    final productId = line['assortment_id']?.toString() ?? '';
    final baseline = _placedByProductAndSlot[productId]?[slotId] ?? 0;
    final db = await DatabaseHelper.instance.database;
    await db.update(
      'moysklad_slot_placement_lines',
      {
        'slot_id': slotId,
        'slot_name': slot['name']?.toString() ?? '',
        'slot_href': _hrefOf(slot).isNotEmpty
            ? _hrefOf(slot)
            : 'https://api.moysklad.ru/api/remap/1.2/entity/store/$storeId/slots/$slotId',
        'baseline_slot_quantity': baseline,
        'updated_at': DateTime.now().toIso8601String(),
      },
      where: 'id = ? AND status = ?',
      whereArgs: [line['id'], 'draft'],
    );
    await _loadStoreData(storeId);
  }

  Future<void> _editLineQuantity(Map<String, Object?> line) async {
    final controller = TextEditingController(text: _formatQuantity(_number(line['quantity'])));
    final result = await showDialog<double>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Количество для размещения'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(
            labelText: 'Количество',
            helperText: 'Не больше остатка, который ещё не размещён.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () {
              final parsed = double.tryParse(controller.text.trim().replaceAll(',', '.'));
              if (parsed == null || parsed <= 0) return;
              Navigator.pop(dialogContext, parsed);
            },
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (result == null || !mounted) return;

    final lineId = line['id'] as int;
    final productId = line['assortment_id']?.toString() ?? '';
    final otherDraftQty = _draftQuantityForProduct(productId, exceptLineId: lineId);
    if (otherDraftQty + result > _unplacedQuantity(productId) + 0.000001) {
      _showMessage('Сумма размещений превышает неразмещённый остаток этого товара.');
      return;
    }
    final db = await DatabaseHelper.instance.database;
    await db.update(
      'moysklad_slot_placement_lines',
      {'quantity': result, 'updated_at': DateTime.now().toIso8601String()},
      where: 'id = ? AND status = ?',
      whereArgs: [lineId, 'draft'],
    );
    if (_selectedStoreId != null) await _loadStoreData(_selectedStoreId!);
  }

  Future<void> _deleteLine(Map<String, Object?> line) async {
    final db = await DatabaseHelper.instance.database;
    await db.delete(
      'moysklad_slot_placement_lines',
      where: 'id = ? AND status = ?',
      whereArgs: [line['id'], 'draft'],
    );
    if (_selectedStoreId != null) await _loadStoreData(_selectedStoreId!);
  }

  String? _draftValidationError() {
    final discrepancyIds = _stockDiscrepancies;
    if (discrepancyIds.isNotEmpty) {
      final names = discrepancyIds.take(3).map((id) =>
          _assortmentById[id]?['name']?.toString() ?? id).join(', ');
      return 'Отчёты по складу и ячейкам расходятся для: $names. Обнови данные и проверь остатки в МойСклад; документ пока не создаётся.';
    }
    final drafts = _placementLines.where((line) => line['status'] == 'draft').toList();
    if (drafts.isEmpty) return 'Сначала добавь товары и назначь им ячейки.';
    if (_hasCreatedDocument) {
      return 'Сначала проверь и заверши уже созданный документ перемещения в МойСклад.';
    }
    final totals = <String, double>{};
    for (final line in drafts) {
      final productId = line['assortment_id']?.toString() ?? '';
      final slotId = line['slot_id']?.toString() ?? '';
      if (slotId.isEmpty || line['slot_href'] == null) {
        return 'У товара «${line['assortment_name']}» не выбрана ячейка.';
      }
      final quantity = _number(line['quantity']);
      if (quantity <= 0) return 'Количество размещения должно быть больше нуля.';
      totals[productId] = (totals[productId] ?? 0) + quantity;
    }
    for (final entry in totals.entries) {
      if (entry.value > _unplacedQuantity(entry.key) + 0.000001) {
        final name = _assortmentById[entry.key]?['name']?.toString() ?? entry.key;
        return 'Сумма размещений для «$name» превышает неразмещённый остаток.';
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
    final drafts = _placementLines.where((line) => line['status'] == 'draft').toList();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Создать черновик перемещения?'),
        content: Text(
          'Склад: ${store['name']}\n'
          'Строк размещения: ${drafts.length}\n\n'
          'Будет создан непроведённый документ в МойСклад. Для первичного размещения один склад указан как источник и получатель. Сначала проверь документ и ячейки в МойСклад; если API отклоняет документ или состав выглядит неожиданно, не проводи его. Остатки не изменятся, пока ты вручную не проверишь и не проведёшь документ.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Создать черновик'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final response = await _api.createDraftSlotPlacementMove(
        store: store,
        lines: drafts.map((line) => <String, dynamic>{
          'assortmentHref': line['assortment_href'],
          'assortmentType': line['assortment_type'],
          'quantity': _number(line['quantity']),
          'slotHref': line['slot_href'],
        }).toList(),
      );
      final movementId = _idOf(response);
      final movementName = response['name']?.toString() ?? 'LZakup — первичное размещение';
      final db = await DatabaseHelper.instance.database;
      await db.transaction((txn) async {
        for (final line in drafts) {
          await txn.update(
            'moysklad_slot_placement_lines',
            {
              'status': 'document_created',
              'movement_id': movementId,
              'movement_name': movementName,
              'updated_at': DateTime.now().toIso8601String(),
            },
            where: 'id = ? AND status = ?',
            whereArgs: [line['id'], 'draft'],
          );
        }
      });
      if (!mounted) return;
      _showMessage(
        'Черновик перемещения создан в МойСклад. Найди его в разделе «Перемещения», проверь и проведи вручную только после проверки.',
      );
      await _loadStoreData(_idOf(store));
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = error.toString());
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
      if (current + 0.000001 < (baseline[entry.key] ?? 0) + entry.value) {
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
    final status = line['status']?.toString() ?? 'draft';
    final editable = status == 'draft';
    final slotId = line['slot_id']?.toString();
    final quantity = _number(line['quantity']);
    final productName = line['assortment_name']?.toString() ?? 'Товар';
    final movementId = line['movement_id']?.toString();

    if (!editable) {
      final statusLabel = status == 'completed'
          ? 'Размещение подтверждено'
          : 'Черновик создан · документ ID: ${movementId ?? 'не определён'}';
      return Card(
        child: ListTile(
          leading: Icon(status == 'completed' ? Icons.check_circle : Icons.pending_actions),
          title: Text(productName),
          subtitle: Text(
            '${_formatQuantity(quantity)} · ${line['slot_name'] ?? 'ячейка не указана'}\n$statusLabel',
          ),
          isThreeLine: true,
        ),
      );
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(productName, style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              initialValue: slotId == null || slotId.isEmpty ? null : slotId,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Ячейка хранения',
                border: OutlineInputBorder(),
              ),
              items: _slots.map((slot) {
                final id = _idOf(slot);
                return DropdownMenuItem<String>(
                  value: id,
                  child: Text(_slotLabel(slot), overflow: TextOverflow.ellipsis),
                );
              }).toList(),
              onChanged: _saving ? null : (value) => _changeLineSlot(line, value),
            ),
            Row(
              children: [
                Expanded(
                  child: Text('Количество: ${_formatQuantity(quantity)}'),
                ),
                IconButton(
                  tooltip: 'Изменить количество',
                  onPressed: _saving ? null : () => _editLineQuantity(line),
                  icon: const Icon(Icons.edit_outlined),
                ),
                IconButton(
                  tooltip: 'Удалить строку размещения',
                  onPressed: _saving ? null : () => _deleteLine(line),
                  icon: const Icon(Icons.delete_outline),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final drafts = _placementLines.where((line) => line['status'] == 'draft').toList();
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
                                    'Выбери ячейку для неразмещённого остатка каждого товара. Если один товар хранится в нескольких местах, добавь для него несколько строк и укажи количество в каждой. Приложение создаёт только черновик перемещения; проведение выполняется вручную в МойСклад.',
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
                                      'Внимание: сумма по ячейкам больше остатка склада для ${_stockDiscrepancies.length} позиций. Размещение заблокировано до проверки отчётов МойСклад.',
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
                              if (drafts.isNotEmpty) ...[
                                const SizedBox(height: 8),
                                Text('Подготовленные назначения (${drafts.length})',
                                    style: Theme.of(context).textTheme.titleMedium),
                                for (final line in drafts) _buildPlacementLine(line),
                                const SizedBox(height: 8),
                                FilledButton.icon(
                                  onPressed: _saving || draftError != null
                                      ? null
                                      : _createDraftMovement,
                                  icon: const Icon(Icons.description_outlined),
                                  label: const Text('Создать непроведённое перемещение'),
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
                                Card(
                                  child: ListTile(
                                    title: Text(product['name'] as String),
                                    subtitle: Text(
                                      'Остаток склада: ${_formatQuantity(product['stock'] as double)} · '
                                      'В ячейках: ${_formatQuantity(product['placed'] as double)} · '
                                      'Без ячейки: ${_formatQuantity(product['unplaced'] as double)}',
                                    ),
                                    isThreeLine: true,
                                    trailing: IconButton(
                                      tooltip: 'Добавить назначение ячейки',
                                      onPressed: _saving || _slots.isEmpty || product['item'] == null
                                          ? null
                                          : () => _addPlacementLine(product),
                                      icon: const Icon(Icons.add_location_alt_outlined),
                                    ),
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
