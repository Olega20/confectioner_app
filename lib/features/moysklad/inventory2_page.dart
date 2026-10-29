import 'package:flutter/material.dart';

import '../purchases/quantity_keyboard.dart';
import 'moysklad_api_client.dart';
import 'moysklad_settings_page.dart';

/// Inventory workflow with warehouse-specific zone and slot filters.
class Inventory2Page extends StatefulWidget {
  const Inventory2Page({super.key});

  @override
  State<Inventory2Page> createState() => _Inventory2PageState();
}

class _Inventory2PageState extends State<Inventory2Page> {
  final MoySkladApiClient _api = MoySkladApiClient();
  List<Map<String, dynamic>> _documents = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  String _idOf(Map row) {
    // For MoySklad entity references, meta.href identifies the referenced
    // entity. Prefer it over a possibly unrelated/stale top-level "id".
    final href = ((row['meta'] as Map?)?['href'])?.toString() ?? '';
    if (href.isNotEmpty) {
      final uri = Uri.tryParse(href);
      final parts = (uri?.path ?? href)
          .split('/')
          .where((part) => part.isNotEmpty)
          .toList();
      if (parts.isNotEmpty) return parts.last;
    }
    final id = row['id']?.toString();
    return id == null ? '' : id;
  }

  DateTime _moment(Map<String, dynamic> row) =>
      DateTime.tryParse(row['created']?.toString() ?? row['moment']?.toString() ?? '') ??
      DateTime.fromMillisecondsSinceEpoch(0);

  Future<void> _openSettings() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(builder: (_) => const MoySkladSettingsPage()),
    );
    if (mounted) await _refresh();
  }

  /// Resolves warehouse names for both the recent list and number search.
  /// If a list/search response omits the relation, fetch the individual
  /// inventory once to recover its warehouse reference.
  Future<void> _resolveStoreNames(
    List<Map<String, dynamic>> documents,
  ) async {
    try {
      final stores = await _api.getStores().timeout(
        const Duration(seconds: 45),
      );
      final storeNames = <String, String>{
        for (final store in stores)
          if (_idOf(store).isNotEmpty)
            _idOf(store): store['name']?.toString() ?? '',
      };

      for (final document in documents) {
        var store = document['store'];
        var storeMap = store is Map
            ? Map<String, dynamic>.from(store)
            : <String, dynamic>{};
        var storeId = storeMap.isEmpty ? '' : _idOf(storeMap);

        if (storeId.isEmpty && document['id']?.toString().isNotEmpty == true) {
          try {
            final fullDocument = await _api
                .getInventory(document['id'].toString())
                .timeout(const Duration(seconds: 30));
            final fullStore = fullDocument['store'];
            if (fullStore is Map) {
              storeMap = Map<String, dynamic>.from(fullStore);
              storeId = _idOf(storeMap);
              document['store'] = storeMap;
            }
          } catch (_) {
            // Keep the document visible if a single fallback request fails.
          }
        }

        // The expanded relation may contain a stale or inconsistent name.
        // The store directory is authoritative: resolve the display name by
        // the store ID every time, not only when the embedded name is empty.
        // This prevents showing another warehouse's name for the same relation.
        final canonicalName = storeId.isEmpty ? null : storeNames[storeId]?.trim();
        if (canonicalName != null && canonicalName.isNotEmpty) {
          document['store'] = {
            ...storeMap,
            'id': storeId,
            'name': canonicalName,
          };
        }
      }
    } catch (_) {
      // The list remains useful even if warehouse names cannot be resolved.
    }
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      if (!await _api.isConfigured) {
        if (!mounted) return;
        setState(() {
          _documents = [];
          _loading = false;
          _error = 'Сначала подключи МойСклад и сохрани токен в настройках.';
        });
        return;
      }
      final documents = await _api.getInventoriesForInventory2().timeout(
        const Duration(seconds: 90),
      );

      await _resolveStoreNames(documents);


      documents.sort((a, b) => _moment(b).compareTo(_moment(a)));
      if (documents.length > 20) {
        documents.removeRange(20, documents.length);
      }
      if (!mounted) return;
      setState(() {
        _documents = documents;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString();
        _loading = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: Theme.of(context).colorScheme.error,
          duration: const Duration(seconds: 10),
          content: Text('Инвентаризация: не удалось получить список из МойСклад: $error'),
        ),
      );
    }
  }

  Future<void> _searchInventoryByNumber() async {
    final number = await showDialog<String>(
      context: context,
      builder: (_) => const _InventoryNumberSearchDialog(),
    );
    final query = number?.trim() ?? '';
    if (query.isEmpty || !mounted) return;

    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final matches = await _api.searchInventoriesByNumber(query)
          .timeout(const Duration(seconds: 45));
      await _resolveStoreNames(matches);
      if (!mounted) return;
      setState(() {
        _documents = matches;
        _loading = false;
      });
      if (matches.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Инвентаризация № $query не найдена. Проверь номер и попробуй ещё раз.'),
            duration: const Duration(seconds: 6),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Найдено инвентаризаций: ${matches.length}'),
            duration: const Duration(seconds: 3),
          ),
        );
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Не удалось выполнить поиск инвентаризации № $query. $error';
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: Theme.of(context).colorScheme.error,
          duration: const Duration(seconds: 10),
          content: Text('Ошибка поиска инвентаризации № $query: $error'),
        ),
      );
    }
  }

  String _displayDate(Map<String, dynamic> row) {
    final value = row['created']?.toString() ?? row['moment']?.toString() ?? '';
    final date = DateTime.tryParse(value);
    if (date == null) return value.isEmpty ? 'Дата не указана' : value;
    final local = date.toLocal();
    String two(int number) => number.toString().padLeft(2, '0');
    return '${two(local.day)}.${two(local.month)}.${local.year} '
        '${two(local.hour)}:${two(local.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Инвентаризация'),
        actions: [
          IconButton(
            tooltip: 'Настройки МойСклад',
            onPressed: _openSettings,
            icon: const Icon(Icons.settings_outlined),
          ),
          IconButton(
            tooltip: 'Найти инвентаризацию по номеру',
            onPressed: _loading ? null : _searchInventoryByNumber,
            icon: const Icon(Icons.search_rounded),
          ),
          IconButton(
            tooltip: 'Обновить список',
            onPressed: _loading ? null : _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: Card(
                      color: Theme.of(context).colorScheme.errorContainer,
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Icon(Icons.error_outline_rounded, size: 32),
                            const SizedBox(height: 10),
                            const Text(
                              'Не удалось загрузить инвентаризации',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                            const SizedBox(height: 8),
                            SelectableText(_error!),
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 8,
                              children: [
                                FilledButton.icon(
                                  onPressed: _refresh,
                                  icon: const Icon(Icons.refresh),
                                  label: const Text('Повторить'),
                                ),
                                OutlinedButton.icon(
                                  onPressed: _openSettings,
                                  icon: const Icon(Icons.settings),
                                  label: const Text('Настройки'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                )
              : _documents.isEmpty
                  ? RefreshIndicator(
                      onRefresh: _refresh,
                      child: ListView(
                        children: const [
                          SizedBox(height: 180),
                          Center(child: Text('МойСклад не вернул ни одной инвентаризации.')),
                        ],
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: _refresh,
                      child: ListView.separated(
                        padding: const EdgeInsets.all(12),
                        itemCount: _documents.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 6),
                        itemBuilder: (context, index) {
                          final document = _documents[index];
                          final id = _idOf(document);
                          final name = document['name']?.toString().trim().isNotEmpty == true
                              ? document['name'].toString()
                              : 'Инвентаризация ${document['code'] ?? ''}';
                          final store = (document['store'] as Map?)?['name']?.toString()
                              ?? 'Склад не указан';
                          final state = document['applicable'] == true
                              ? 'Проведена'
                              : 'Черновик / не проведена';
                          return Card(
                            child: ListTile(
                              leading: const CircleAvatar(
                                child: Icon(Icons.fact_check_outlined),
                              ),
                              title: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
                              subtitle: Text('${_displayDate(document)} · $store\n$state'),
                              isThreeLine: true,
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: id.isEmpty
                                  ? null
                                  : () async {
                                      await Navigator.of(context).push<void>(
                                        MaterialPageRoute<void>(
                                          builder: (_) => _Inventory2EntryPage(
                                            api: _api,
                                            inventoryId: id,
                                            inventoryName: name,
                                            storeId: _idOf((document['store'] as Map?) ?? <String, dynamic>{}),
                                          ),
                                        ),
                                      );
                                      if (mounted) await _refresh();
                                    },
                            ),
                          );
                        },
                      ),
                    ),
    );
  }
}

class _InventoryNumberSearchDialog extends StatefulWidget {
  const _InventoryNumberSearchDialog();

  @override
  State<_InventoryNumberSearchDialog> createState() =>
      _InventoryNumberSearchDialogState();
}

class _InventoryNumberSearchDialogState
    extends State<_InventoryNumberSearchDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Поиск инвентаризации'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        textInputAction: TextInputAction.search,
        decoration: const InputDecoration(
          labelText: 'Номер инвентаризации',
          hintText: 'Например, 00141',
          border: OutlineInputBorder(),
        ),
        onSubmitted: (value) => Navigator.of(context).pop(value),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton.icon(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          icon: const Icon(Icons.search),
          label: const Text('Найти'),
        ),
      ],
    );
  }
}

class _Inventory2EntryPage extends StatefulWidget {
  const _Inventory2EntryPage({
    required this.api,
    required this.inventoryId,
    required this.inventoryName,
    required this.storeId,
  });

  final MoySkladApiClient api;
  final String inventoryId;
  final String inventoryName;
  final String storeId;

  @override
  State<_Inventory2EntryPage> createState() => _Inventory2EntryPageState();
}

class _Inventory2EntryPageState extends State<_Inventory2EntryPage> {
  final TextEditingController _quantity = TextEditingController();
  List<Map<String, dynamic>> _allPositions = [];
  List<Map<String, dynamic>> _visiblePositions = [];
  final Map<String, String> _values = {};
  final Map<String, String> _zoneNames = {};
  final Map<String, String> _slotNames = {};
  final Map<String, String> _slotZoneIds = {};
  String? _zoneId;
  String? _slotId;
  int _index = 0;
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _quantity.dispose();
    super.dispose();
  }

  String _idOf(Object? value) {
    if (value is! Map) return '';
    final id = value['id']?.toString();
    if (id != null && id.isNotEmpty) return id;
    final href = value['meta']?['href']?.toString() ?? '';
    final parts = href.split('/').where((part) => part.isNotEmpty).toList();
    return parts.isEmpty ? '' : parts.last;
  }

  String _relationId(Object? value) {
    if (value is! Map) return '';
    final href = value['meta'] is Map
        ? (value['meta'] as Map)['href']?.toString() ?? ''
        : '';
    if (href.isNotEmpty) {
      final uri = Uri.tryParse(href);
      final parts = (uri?.path ?? href)
          .split('/')
          .where((part) => part.isNotEmpty)
          .toList();
      if (parts.isNotEmpty) return parts.last;
    }
    return value['id']?.toString() ?? '';
  }

  String _nameOf(Object? value, {String fallback = ''}) {
    if (value is! Map) return fallback;
    final name = value['name']?.toString().trim() ?? '';
    return name.isEmpty ? fallback : name;
  }

  String _positionId(Map<String, dynamic> row) => _idOf(row);

  String _productName(Map<String, dynamic> row) =>
      _nameOf(row['assortment'], fallback: row['name']?.toString() ?? 'Номенклатура');

  String _unit(Map<String, dynamic> row) {
    final direct = row['uom'];
    final fromAssortment = (row['assortment'] as Map?)?['uom'];
    return _nameOf(direct, fallback: _nameOf(fromAssortment, fallback: 'Ед. изм. не указана'));
  }

  double? _parseQuantity(String value) {
    final parsed = double.tryParse(value.trim().replaceAll(',', '.'));
    if (parsed == null || !parsed.isFinite || parsed < 0) return null;
    return parsed;
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      // The opened inventory document is the only source of truth for
      // the warehouse. Never mix zone/slot catalogs from another warehouse.
      final inventory = await widget.api.getInventory(widget.inventoryId)
          .timeout(const Duration(seconds: 30));
      final resolvedStoreId = _idOf(inventory['store']);
      if (resolvedStoreId.isEmpty) {
        throw Exception(
          'У открытой инвентаризации не удалось определить склад. '
          'Обнови список и открой документ повторно.',
        );
      }

      final positions = await widget.api.getInventoryPositions(widget.inventoryId)
          .timeout(const Duration(seconds: 90));
      final zones = <String, String>{};
      final slots = <String, String>{};
      final slotZoneIds = <String, String>{};

      // The selected inventory's warehouse is the source of truth for zone
      // and slot selectors. Position-level references can be stale or contain
      // incomplete expansions, so they must not pollute another warehouse's
      // catalog when the catalog endpoints succeed.
      if (resolvedStoreId.isNotEmpty) {
        try {
          final catalogs = await Future.wait<List<Map<String, dynamic>>>([
            widget.api.getStoreZones(resolvedStoreId),
            widget.api.getStoreSlots(resolvedStoreId),
          ]).timeout(const Duration(seconds: 45));
          for (final zone in catalogs[0]) {
            final id = _idOf(zone);
            if (id.isNotEmpty) {
              zones[id] = _nameOf(zone, fallback: 'Зона без названия');
            }
          }
          for (final slot in catalogs[1]) {
            final id = _idOf(slot);
            if (id.isEmpty) continue;
            slots[id] = _nameOf(slot, fallback: 'Ячейка без названия');
            final zoneId = _idOf(slot['zone']);
            if (zoneId.isNotEmpty) slotZoneIds[id] = zoneId;
          }
        } catch (error) {
          throw Exception(
            'Не удалось загрузить зоны и ячейки склада выбранной инвентаризации: $error',
          );
        }
      }

      // Inventory positions do not always include a slot reference. In that
      // case, match the assortment against current stock-by-slot for THIS
      // inventory's warehouse. Assign a slot only when the product has stock
      // in exactly one distinct slot; assigning it arbitrarily when a product
      // exists in several slots would make zone/slot filters misleading.
      final positionsWithSlots = positions
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
      final positionsNeedingSlot = positionsWithSlots.any((row) {
        final slot = row['slot'];
        return slot is! Map || _relationId(slot).isEmpty;
      });
      if (positionsNeedingSlot) {
        final stockRows = await widget.api
            .getStockBySlotCurrent(resolvedStoreId)
            .timeout(const Duration(seconds: 60));
        final slotsByAssortment = <String, Set<String>>{};
        final slotDetailsById = <String, Map<String, dynamic>>{};
        for (final stock in stockRows) {
          final assortment = stock['assortment'];
          final assortmentId = _relationId(assortment);
          final slotValue = stock['slot'];
          var slotId = _relationId(slotValue);
          // Some report variants expose slotId directly instead of a relation.
          if (slotId.isEmpty) slotId = stock['slotId']?.toString() ?? '';
          if (assortmentId.isEmpty || slotId.isEmpty) continue;
          final quantity = double.tryParse(
                (stock['stock'] ?? stock['quantity'] ?? stock['currentStock'])
                    ?.toString()
                    .replaceAll(',', '.') ??
                '',
              ) ??
              0;
          if (quantity == 0) continue;
          slotsByAssortment.putIfAbsent(assortmentId, () => <String>{})
            .add(slotId);
          if (slotValue is Map) {
            slotDetailsById[slotId] = Map<String, dynamic>.from(slotValue);
          } else {
            slotDetailsById[slotId] = <String, dynamic>{'id': slotId};
          }
        }
        for (final row in positionsWithSlots) {
          final currentSlot = row['slot'];
          if (currentSlot is Map && _relationId(currentSlot).isNotEmpty) {
            continue;
          }
          final assortmentId = _relationId(row['assortment']);
          final matchingSlots = slotsByAssortment[assortmentId];
          if (matchingSlots == null || matchingSlots.length != 1) continue;
          final slotId = matchingSlots.single;
          final slot = Map<String, dynamic>.from(
            slotDetailsById[slotId] ?? <String, dynamic>{'id': slotId},
          );
          slot['id'] = slotId;
          // Enrich the slot with the selected warehouse's canonical catalog.
          slot['name'] ??= slots[slotId];
          final zoneId = slotZoneIds[slotId];
          if (zoneId != null) {
            slot['zone'] = <String, dynamic>{
              'id': zoneId,
              'name': zones[zoneId],
            };
          }
          row['slot'] = slot;
        }
      }

      // Keep the exact position order returned by the inventory document.
      // Only the zone and slot selector choices are alphabetically sorted.
      if (!mounted) return;
      setState(() {
        _allPositions = positionsWithSlots;
        _zoneNames
          ..clear()
          ..addAll(zones);
        _slotNames
          ..clear()
          ..addAll(slots);
        _slotZoneIds
          ..clear()
          ..addAll(slotZoneIds);
        _loading = false;
        _applyFilters();
        _loadCurrentValue();
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error.toString();
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: Theme.of(context).colorScheme.error,
          duration: const Duration(seconds: 10),
          content: Text('Не удалось загрузить позиции инвентаризации: $error'),
        ),
      );
    }
  }

  void _applyFilters() {
    _visiblePositions = _allPositions.where((row) {
      final slot = row['slot'];
      final slotId = _idOf(slot);
      final zone = slot is Map ? slot['zone'] : null;
      // Inventory rows often contain only a slot reference, without an
      // expanded zone. Resolve the zone from the selected warehouse's slot
      // catalog first, then fall back to the expanded position reference.
      final zoneId = _slotZoneIds[slotId] ?? _idOf(zone);
      if (_zoneId != null && zoneId != _zoneId) return false;
      if (_slotId != null && slotId != _slotId) return false;
      return true;
    }).toList();
    _index = _visiblePositions.isEmpty
        ? 0
        : _index.clamp(0, _visiblePositions.length - 1).toInt();
  }

  void _loadCurrentValue() {
    if (_visiblePositions.isEmpty) {
      _quantity.clear();
      return;
    }
    final id = _positionId(_visiblePositions[_index]);
    _quantity.text = _values[id] ?? '';
  }

  void _rememberCurrent() {
    if (_visiblePositions.isEmpty) return;
    final id = _positionId(_visiblePositions[_index]);
    _values[id] = _quantity.text.trim();
  }

  List<MapEntry<String, String>> get _sortedZones {
    final values = _zoneNames.entries.toList()
      ..sort((a, b) => a.value.toLowerCase().compareTo(b.value.toLowerCase()));
    return values;
  }

  List<MapEntry<String, String>> get _sortedSlots {
    final values = _slotNames.entries.where((entry) {
      if (_zoneId == null) return true;
      return _slotZoneIds[entry.key] == _zoneId;
    }).toList()
      ..sort((a, b) => a.value.toLowerCase().compareTo(b.value.toLowerCase()));
    return values;
  }

  Future<void> _changeZone(String? id) async {
    if (_busy) return;
    _rememberCurrent();
    setState(() {
      _zoneId = id;
      _slotId = null;
      _applyFilters();
      _loadCurrentValue();
    });
  }

  Future<void> _changeSlot(String? id) async {
    if (_busy) return;
    _rememberCurrent();
    setState(() {
      _slotId = id;
      _applyFilters();
      _loadCurrentValue();
    });
  }

  Future<void> _goTo(int next) async {
    if (_busy || next < 0 || next >= _visiblePositions.length) return;
    _rememberCurrent();
    final text = _quantity.text.trim();
    if (text.isNotEmpty && _parseQuantity(text) == null) {
      _message('Введи корректное количество или очисти поле, чтобы пропустить позицию.');
      return;
    }
    setState(() {
      _index = next;
      _loadCurrentValue();
    });
  }

  void _message(String text, {bool error = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: error ? Theme.of(context).colorScheme.error : null,
        content: Text(text),
      ),
    );
  }

  Future<Set<String>?> _reviewMissing(List<Map<String, dynamic>> missing) async {
    final selected = <String>{};
    return showDialog<Set<String>>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Проверить пропущенные позиции'),
          content: SizedBox(
            width: double.maxFinite,
            height: MediaQuery.of(context).size.height * 0.58,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Не заполнено: ${missing.length}. Галочка означает «записать 0». '
                  'Без галочки позиция будет удалена из этой инвентаризации в МойСклад.',
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: missing.isEmpty
                      ? const Center(child: Text('Пропущенных позиций нет.'))
                      : ListView.builder(
                          itemCount: missing.length,
                          itemBuilder: (context, index) {
                            final row = missing[index];
                            final id = _positionId(row);
                            return CheckboxListTile(
                              value: selected.contains(id),
                              controlAffinity: ListTileControlAffinity.leading,
                              title: Text(_productName(row)),
                              subtitle: Text(_unit(row)),
                              onChanged: (checked) => setDialogState(() {
                                if (checked == true) {
                                  selected.add(id);
                                } else {
                                  selected.remove(id);
                                }
                              }),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, Set<String>.from(selected)),
              child: const Text('Подтвердить'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _finish() async {
    if (_busy || _visiblePositions.isEmpty) return;
    _rememberCurrent();
    final invalid = _values.entries.where((entry) {
      return entry.value.isNotEmpty && _parseQuantity(entry.value) == null;
    }).toList();
    if (invalid.isNotEmpty) {
      _message('Есть некорректные количества. Исправь их перед завершением.', error: true);
      return;
    }

    final missing = _visiblePositions.where((row) {
      return (_values[_positionId(row)] ?? '').isEmpty;
    }).toList();
    final zeroIds = await _reviewMissing(missing);
    if (zeroIds == null || !mounted) return;

    setState(() {
      _busy = true;
      _error = null;
    });
    var updated = 0;
    var deleted = 0;
    final failures = <String>[];
    try {
      for (final row in _visiblePositions) {
        final id = _positionId(row);
        if (id.isEmpty) {
          failures.add('${_productName(row)}: нет ID позиции');
          continue;
        }
        final raw = _values[id] ?? '';
        final isMissing = raw.isEmpty;
        try {
          if (isMissing && !zeroIds.contains(id)) {
            await widget.api.deleteInventoryPosition(
              inventoryId: widget.inventoryId,
              positionId: id,
            ).timeout(const Duration(seconds: 35));
            deleted++;
          } else {
            final value = isMissing ? 0.0 : _parseQuantity(raw)!;
            await widget.api.updateInventoryPosition(
              inventoryId: widget.inventoryId,
              positionId: id,
              quantity: value,
            ).timeout(const Duration(seconds: 35));
            updated++;
          }
        } catch (error) {
          failures.add('${_productName(row)}: $error');
        }
      }
      if (!mounted) return;
      if (failures.isEmpty) {
        _message('Готово. Обновлено: $updated, удалено из документа: $deleted. '
            'Документ не проводился — проверь его в МойСклад.');
        Navigator.of(context).pop();
      } else {
        setState(() {
          _error = 'Часть операций не выполнена (${failures.length}):\n'
              '${failures.take(8).join('\n')}';
        });
        _message('Завершено с ошибками. Проверь красное сообщение и повтори после проверки МойСклад.', error: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final current = _visiblePositions.isEmpty ? null : _visiblePositions[_index];
    final zones = _sortedZones;
    final slots = _sortedSlots;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.inventoryName, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: 'Перезагрузить позиции',
            onPressed: _busy ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null && _allPositions.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.error_outline, color: colors.error, size: 40),
                        const SizedBox(height: 10),
                        SelectableText(_error!),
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
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
                      child: Row(
                        children: [
                          Expanded(
                            child: DropdownButtonFormField<String?>(
                              initialValue: _zoneId,
                              isExpanded: true,
                              decoration: const InputDecoration(
                                labelText: 'Выбрать зону',
                                border: OutlineInputBorder(),
                                contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                              ),
                              items: [
                                const DropdownMenuItem<String?>(
                                  value: null,
                                  child: Text('Все зоны'),
                                ),
                                for (final zone in zones)
                                  DropdownMenuItem<String?>(
                                    value: zone.key,
                                    child: Text(zone.value, overflow: TextOverflow.ellipsis),
                                  ),
                              ],
                              onChanged: _busy ? null : _changeZone,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: DropdownButtonFormField<String?>(
                              initialValue: _slotId,
                              isExpanded: true,
                              decoration: const InputDecoration(
                                labelText: 'Выбрать ячейку',
                                border: OutlineInputBorder(),
                                contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                              ),
                              items: [
                                const DropdownMenuItem<String?>(
                                  value: null,
                                  child: Text('Все ячейки'),
                                ),
                                for (final slot in slots)
                                  DropdownMenuItem<String?>(
                                    value: slot.key,
                                    child: Text(slot.value, overflow: TextOverflow.ellipsis),
                                  ),
                              ],
                              onChanged: _busy ? null : _changeSlot,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (_error != null)
                      Container(
                        width: double.infinity,
                        margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: colors.errorContainer,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: SelectableText(_error!),
                      ),
                    Expanded(
                      child: current == null
                          ? const Center(child: Text('В выбранной зоне или ячейке нет позиций.'))
                          : ListView(
                              padding: const EdgeInsets.all(12),
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        'Позиция ${_index + 1} из ${_visiblePositions.length}',
                                        style: Theme.of(context).textTheme.labelLarge,
                                      ),
                                    ),
                                    TextButton(
                                      onPressed: _busy || _index == 0 ? null : () => _goTo(_index - 1),
                                      child: const Text('Назад'),
                                    ),
                                    TextButton(
                                      onPressed: _busy || _index >= _visiblePositions.length - 1
                                          ? null
                                          : () => _goTo(_index + 1),
                                      child: const Text('Далее'),
                                    ),
                                  ],
                                ),
                                Card(
                                  child: Padding(
                                    padding: const EdgeInsets.all(16),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          _productName(current),
                                          style: Theme.of(context).textTheme.titleLarge?.copyWith(
                                                fontWeight: FontWeight.w800,
                                              ),
                                        ),
                                        const SizedBox(height: 8),
                                        Text('Единица: ${_unit(current)}'),
                                        Text('Зона: ${_nameOf((current['slot'] as Map?)?['zone'], fallback: 'Не указана')}'),
                                        Text('Ячейка: ${_nameOf(current['slot'], fallback: 'Не указана')}'),
                                        Text('По документу: ${current['quantity'] ?? current['calculatedQuantity'] ?? '—'}'),
                                        const SizedBox(height: 16),
                                        TextField(
                                          controller: _quantity,
                                          readOnly: true,
                                          showCursor: false,
                                          decoration: const InputDecoration(
                                            labelText: 'Фактическое количество',
                                            border: OutlineInputBorder(),
                                            suffixText: 'ввод с клавиатуры ниже',
                                          ),
                                        ),
                                        const SizedBox(height: 12),
                                        QuantityKeyboard(
                                          controller: _quantity,
                                          enabled: !_busy,
                                          onChanged: _rememberCurrent,
                                          height: 270,
                                        ),
                                        const SizedBox(height: 8),
                                        OutlinedButton.icon(
                                          onPressed: _busy ? null : () {
                                            _quantity.clear();
                                            _rememberCurrent();
                                          },
                                          icon: const Icon(Icons.skip_next_rounded),
                                          label: const Text('Пропустить позицию'),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                    ),
                    SafeArea(
                      top: false,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
                        child: SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            onPressed: _busy ? null : _finish,
                            icon: _busy
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(strokeWidth: 2),
                                  )
                                : const Icon(Icons.check_circle_outline),
                            label: Text(_busy ? 'Сохранение в МойСклад…' : 'Завершить и проверить пропуски'),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
    );
  }
}
