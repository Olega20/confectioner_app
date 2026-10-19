import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app_theme.dart';
import '../../data/database_helper.dart';
import 'purchase_start_page.dart';

class DeliveryCalendarPage extends StatefulWidget {
  const DeliveryCalendarPage({super.key, this.initialDate});

  final DateTime? initialDate;

  @override
  State<DeliveryCalendarPage> createState() => _DeliveryCalendarPageState();
}

class _DeliveryCalendarPageState extends State<DeliveryCalendarPage> {
  late DateTime _selectedDate;
  late DateTime _visibleMonth;
  List<Map<String, Object?>> _items = [];
  final Set<String> _sentRequestKeys = {};
  bool _loading = true;

  static const _weekdays = ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'];
  static const _months = [
    'Январь', 'Февраль', 'Март', 'Апрель', 'Май', 'Июнь',
    'Июль', 'Август', 'Сентябрь', 'Октябрь', 'Ноябрь', 'Декабрь',
  ];

  String _dateKey(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

  String _formatDate(DateTime date) =>
      '${date.day.toString().padLeft(2, '0')}.${date.month.toString().padLeft(2, '0')}.${date.year}';

  String _requestKey(String supplierName) =>
      '${_dateKey(_selectedDate)}|${supplierName.trim().toLowerCase()}';

  bool _isRequestSent(String supplierName) =>
      _sentRequestKeys.contains(_requestKey(supplierName));

  @override
  void initState() {
    super.initState();
    _selectedDate = widget.initialDate ?? DateTime.now();
    _visibleMonth = DateTime(_selectedDate.year, _selectedDate.month);
    _loadData();
  }

  Future<void> _addOperationForSelectedDate() async {
    final operationType = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Добавить операцию на ${_formatDate(_selectedDate)}'),
        content: const Text('Что нужно добавить?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Отмена')),
          OutlinedButton(onPressed: () => Navigator.pop(dialogContext, 'Заказ'), child: const Text('Заказ')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, 'Закупка'), child: const Text('Закупка')),
        ],
      ),
    );
    if (operationType == null || !mounted) return;
    await Navigator.of(context).push<void>(MaterialPageRoute<void>(
      builder: (_) => PurchaseStartPage(
        operationType: operationType,
        initialDeliveryDate: _selectedDate,
      ),
    ));
    if (mounted) await _loadData();
  }

  Future<void> _loadData() async {
    try {
      final db = await DatabaseHelper.instance.database;
      final rows = await db.rawQuery('''
        SELECT pi.*, p.operation_type
        FROM purchase_items pi
        INNER JOIN purchases p ON p.id = pi.purchase_id
        WHERE p.status = 'completed' AND pi.delivery_date IS NOT NULL
        ORDER BY pi.delivery_date, pi.supplier_name COLLATE NOCASE,
                 pi.warehouse_name COLLATE NOCASE, pi.item_order, pi.id
      ''');
      final sentRows = await db.query('supplier_request_status');
      final sentKeys = sentRows
          .map((row) =>
              '${row['delivery_date']}|${row['supplier_name'].toString().trim().toLowerCase()}')
          .toSet();
      if (!mounted) return;
      setState(() {
        _items = rows;
        _sentRequestKeys
          ..clear()
          ..addAll(sentKeys);
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось загрузить календарь: $e')),
      );
    }
  }

  List<Map<String, Object?>> get _selectedItems =>
      _items.where((item) => item['delivery_date'] == _dateKey(_selectedDate)).toList();

  Map<String, List<Map<String, Object?>>> _groupsForStatus(bool received) {
    final groups = <String, List<Map<String, Object?>>>{};
    for (final item in _selectedItems.where((item) => (item['is_received'] == 1) == received)) {
      final name = item['supplier_name']?.toString().trim() ?? '';
      groups.putIfAbsent(name.isEmpty ? 'Без поставщика' : name, () => []).add(item);
    }
    return groups;
  }

  Future<void> _changeItemSupplier(Map<String, Object?> item) async {
    if (item['is_received'] == 1) return;
    final db = await DatabaseHelper.instance.database;
    final suppliers = await db.query('suppliers', orderBy: 'name COLLATE NOCASE');
    if (!mounted) return;
    if (suppliers.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Сначала добавь поставщика в справочник.')),
      );
      return;
    }
    final searchController = TextEditingController();
    final selected = await showDialog<int>(
      context: context,
      builder: (dialogContext) {
        int? selectedId;
        String search = '';
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final filteredSuppliers = suppliers.where((supplier) {
              final name = supplier['name']?.toString() ?? '';
              return name.toLowerCase().contains(search.trim().toLowerCase());
            }).toList();
            return AlertDialog(
              title: const Text('Поменять поставщика'),
              content: SizedBox(
                width: 420,
                height: 360,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      controller: searchController,
                      autofocus: true,
                      decoration: const InputDecoration(
                        labelText: 'Поиск поставщика',
                        prefixIcon: Icon(Icons.search),
                      ),
                      onChanged: (value) => setDialogState(() => search = value),
                    ),
                    const SizedBox(height: 12),
                    Flexible(
                      child: filteredSuppliers.isEmpty
                          ? const Padding(
                              padding: EdgeInsets.all(16),
                              child: Text('Поставщики не найдены.'),
                            )
                          : ListView(
                              shrinkWrap: true,
                              children: [
                                for (final supplier in filteredSuppliers)
                                  ListTile(
                                    selected: selectedId == (supplier['id'] as int),
                                    leading: Icon(
                                      selectedId == supplier['id']
                                          ? Icons.radio_button_checked
                                          : Icons.radio_button_off,
                                    ),
                                    title: Text(supplier['name'].toString()),
                                    onTap: () {
                                      if (dialogContext.mounted) {
                                        setDialogState(
                                          () => selectedId = supplier['id'] as int,
                                        );
                                      }
                                    },
                                  ),
                              ],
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
                  onPressed: selectedId == null ? null : () => Navigator.pop(dialogContext, selectedId),
                  child: const Text('Сохранить'),
                ),
              ],
            );
          },
        );
      },
    );
    searchController.dispose();
    if (selected == null || !mounted) return;
    try {
      final supplier = suppliers.firstWhere((row) => row['id'] == selected);
      final newSupplierName = supplier['name'].toString();
      final oldSupplierName = item['supplier_name']?.toString() ?? '';
      final deliveryDate = item['delivery_date']?.toString();
      final purchaseId = item['purchase_id'];

      // Update the actual purchase line, not just the calendar's in-memory
      // grouping. Exports and supplier requests are generated from these rows.
      final changed = await db.transaction((txn) async {
        final count = await txn.update(
          'purchase_items',
          {'supplier_name': newSupplierName},
          where: 'id = ? AND is_received = 0',
          whereArgs: [item['id']],
        );
        if (count > 0 && purchaseId != null) {
          await txn.update(
            'purchases',
            {'updated_at': DateTime.now().toIso8601String()},
            where: 'id = ?',
            whereArgs: [purchaseId],
          );
          // A previously prepared/sent-request marker for the new supplier
          // must not suppress preparing the changed request for this date.
          if (deliveryDate != null) {
            await txn.delete(
              'supplier_request_status',
              where: 'delivery_date = ? AND lower(trim(supplier_name)) = lower(trim(?))',
              whereArgs: [deliveryDate, newSupplierName],
            );
          }
        }
        return count;
      });
      if (oldSupplierName.trim().toLowerCase() !=
          newSupplierName.trim().toLowerCase()) {
        _sentRequestKeys.remove(
          '${deliveryDate ?? _dateKey(_selectedDate)}|${newSupplierName.trim().toLowerCase()}',
        );
      }
      await _loadData();
      if (mounted && changed == 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Поставщик не изменён: позиция уже недоступна для изменения.')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось поменять поставщика: $e')),
        );
      }
    }
  }

  Future<void> _cancelItem(Map<String, Object?> item) async {
    if (item['is_received'] == 1) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Отменить товар?'),
        content: Text('«${item['product_name']}» будет удалён из этой доставки и завершённой закупки. Остальные товары останутся без изменений.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Нет')),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(backgroundColor: Theme.of(dialogContext).colorScheme.error),
            child: const Text('Отменить товар'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final db = await DatabaseHelper.instance.database;
    await db.delete('purchase_items', where: 'id = ? AND is_received = 0', whereArgs: [item['id']]);
    await _loadData();
  }

  Future<void> _setReceived(int id, bool received) async {
    final db = await DatabaseHelper.instance.database;
    await db.update('purchase_items', {'is_received': received ? 1 : 0},
        where: 'id = ?', whereArgs: [id]);
    await _loadData();
  }

  Future<void> _acceptSupplier(String supplier) async {
    final db = await DatabaseHelper.instance.database;
    final date = _dateKey(_selectedDate);
    if (supplier == 'Без поставщика') {
      await db.rawUpdate(
        "UPDATE purchase_items SET is_received = 1 WHERE delivery_date = ? AND (supplier_name IS NULL OR trim(supplier_name) = '')",
        [date],
      );
    } else {
      await db.update(
        'purchase_items',
        {'is_received': 1},
        where: 'delivery_date = ? AND supplier_name = ? COLLATE NOCASE',
        whereArgs: [date, supplier],
      );
    }
    await _loadData();
  }

  Future<void> _rescheduleSupplier(String supplier) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
      helpText: 'Новая дата поставки',
    );
    if (picked == null || !mounted) return;
    final db = await DatabaseHelper.instance.database;
    final oldDate = _dateKey(_selectedDate);
    final newDate = _dateKey(picked);
    if (supplier == 'Без поставщика') {
      await db.rawUpdate(
        "UPDATE purchase_items SET delivery_date = ? WHERE delivery_date = ? AND (supplier_name IS NULL OR trim(supplier_name) = '')",
        [newDate, oldDate],
      );
    } else {
      await db.update(
        'purchase_items',
        {'delivery_date': newDate},
        where: 'delivery_date = ? AND supplier_name = ? COLLATE NOCASE',
        whereArgs: [oldDate, supplier],
      );
    }
    if (!mounted) return;
    setState(() {
      _selectedDate = picked;
      _visibleMonth = DateTime(picked.year, picked.month);
    });
    await _loadData();
  }

  String _formatQuantity(Object? value) {
    final number = value is num ? value : num.tryParse(value?.toString() ?? '');
    if (number == null) return value?.toString() ?? '';
    return number == number.roundToDouble() ? number.toInt().toString() : number.toString();
  }

  Future<void> _sendSupplierRequest(String supplierName) async {
    final items = _selectedItems.where((item) =>
      item['is_received'] != 1 &&
      ((item['supplier_name']?.toString().trim().isEmpty ?? true)
          ? supplierName == 'Без поставщика'
          : item['supplier_name'].toString().trim().toLowerCase() == supplierName.toLowerCase()) &&
      ((item['quantity'] as num?) ?? 0) > 0
    ).toList();
    if (items.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Нет ожидающих товаров с количеством больше нуля.')));
      return;
    }
    final db = await DatabaseHelper.instance.database;
    final alreadySent = _isRequestSent(supplierName);
    final suppliers = await db.query('suppliers', where: 'name = ? COLLATE NOCASE', whereArgs: [supplierName], limit: 1);
    final supplier = suppliers.isEmpty ? <String, Object?>{} : suppliers.first;
    final phone = supplier['phone']?.toString().trim() ?? '';
    final channel = supplier['preferred_channel']?.toString() ?? 'Поделиться';
    final rawTemplate = supplier['message_template']?.toString() ?? '';
    final template = rawTemplate.trim().isEmpty ? 'Здравствуйте! {items}' : rawTemplate;

    // Группируем строки по складу, чтобы поставщик видел отдельное место доставки
    // для каждой группы. Заголовок склада показываем даже при одном складе.
    final itemsByWarehouse = <String, List<Map<String, Object?>>>{};
    for (final item in items) {
      final rawWarehouse = item['warehouse_name']?.toString().trim() ?? '';
      final warehouseName = rawWarehouse.isEmpty ? 'Склад не указан' : rawWarehouse;
      final warehouseKey = warehouseName.toLowerCase();
      itemsByWarehouse.putIfAbsent(warehouseKey, () => <Map<String, Object?>>[]);
      itemsByWarehouse[warehouseKey]!.add(item);
    }

    final warehouseBlocks = <String>[];
    for (final warehouseItems in itemsByWarehouse.values) {
      final rawWarehouse = warehouseItems.first['warehouse_name']?.toString().trim() ?? '';
      final warehouseName = rawWarehouse.isEmpty ? 'Склад не указан' : rawWarehouse;
      final productLines = warehouseItems.map((item) =>
        '${item['product_name']} ${_formatQuantity(item['quantity'])} ${item['unit'] ?? 'шт'}'
      ).join('\n');
      warehouseBlocks.add('"$warehouseName"\n\n$productLines');
    }
    final itemLines = 'Заявка на\n\n${warehouseBlocks.join('\n\n')}';
    final message = template.replaceAll('{supplier}', supplierName).replaceAll('{items}', itemLines).replaceAll('{date}', _formatDate(_selectedDate));
    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(alreadySent ? 'Заявка уже отмечена отправленной' : 'Отправить заявку: $supplierName?'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Способ: $channel${phone.isEmpty ? ' (номер не указан)' : ' • $phone'}'),
                const SizedBox(height: 12),
                SelectableText(message),
                const SizedBox(height: 8),
                if (alreadySent) ...[
                  const SizedBox(height: 8),
                  const Text('Эта заявка уже отмечена отправленной. Открыть сообщение ещё раз?'),
                ] else
                  const Text('Сообщение откроется в выбранном приложении. После отправки вернись сюда и отметь заявку отправленной.'),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Продолжить')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      Uri? target;
      if (phone.isNotEmpty && channel == 'SMS') {
        target = Uri(scheme: 'sms', path: phone, queryParameters: {'body': message});
      } else if (phone.isNotEmpty && channel == 'WhatsApp') {
        final digits = phone.replaceAll(RegExp(r'[^0-9]'), '');
        if (digits.isNotEmpty) target = Uri.https('wa.me', '/$digits', {'text': message});
      } else if (channel == 'Telegram') {
        final digits = phone.replaceAll(RegExp(r'[^0-9]'), '');
        target = digits.isNotEmpty
            ? Uri(scheme: 'tg', host: 'resolve', queryParameters: {
                'phone': digits,
                'text': message,
              })
            : Uri(scheme: 'tg', host: 'msg', queryParameters: {'text': message});
        final launched = await launchUrl(
          target,
          mode: LaunchMode.externalApplication,
        );
        if (!launched) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Не удалось открыть приложение Telegram. Проверь, что оно установлено.'),
            ),
          );
        }
        return;
      }
      if (target != null) {
        final launched = await launchUrl(target, mode: LaunchMode.externalApplication);
        if (launched) return;
      }
      await SharePlus.instance.share(ShareParams(title: 'Заявка — $supplierName', text: message));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Не удалось открыть способ отправки: $e')));
    }
  }

  Future<void> _markRequestSent(String supplierName) async {
    final alreadySent = _isRequestSent(supplierName);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(alreadySent ? 'Обновить отметку?' : 'Отметить заявку отправленной?'),
        content: Text(
          alreadySent
              ? 'Обновить дату и время отметки для заявки «$supplierName»?'
              : 'Подтверди, что ты сам нажал «Отправить» для заявки «$supplierName».',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Подтвердить'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final db = await DatabaseHelper.instance.database;
      final channelRows = await db.query(
        'suppliers',
        columns: ['preferred_channel'],
        where: 'name = ? COLLATE NOCASE',
        whereArgs: [supplierName],
        limit: 1,
      );
      final channel = channelRows.isEmpty
          ? 'Поделиться'
          : channelRows.first['preferred_channel']?.toString() ?? 'Поделиться';
      await db.insert(
        'supplier_request_status',
        {
          'delivery_date': _dateKey(_selectedDate),
          'supplier_name': supplierName,
          'channel': channel,
          'sent_at': DateTime.now().toIso8601String(),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await _loadData();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Заявка «$supplierName» отмечена отправленной.')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось сохранить отметку: $e')),
      );
    }
  }

  Future<void> _showRequestList() async {
    final groups = _groupsForStatus(false);
    final supplierNames = groups.keys.toList();
    if (supplierNames.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('На выбранную дату нет ожидающих заявок.')));
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Заявки поставщикам'),
        content: SizedBox(
          width: 420, height: 360,
          child: ListView(shrinkWrap: true, children: [
            for (final name in supplierNames)
              ListTile(
                title: Text(name),
                subtitle: Text('${groups[name]!.length} строк'),
                trailing: IconButton(
                  tooltip: 'Подготовить заявку',
                  icon: const Icon(Icons.send_outlined),
                  onPressed: () { Navigator.pop(dialogContext); _sendSupplierRequest(name); },
                ),
                onTap: () { Navigator.pop(dialogContext); _sendSupplierRequest(name); },
              ),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Закрыть'))],
      ),
    );
  }
  void _changeMonth(int delta) {
    setState(() {
      _visibleMonth = DateTime(_visibleMonth.year, _visibleMonth.month + delta);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final architecture = theme.extension<AppLayoutTheme>()?.architecture ?? AppArchitecture.cards;
    final compactLayout = architecture == AppArchitecture.operational;
    final spaciousLayout = architecture == AppArchitecture.cards;
    final expressiveLayout = architecture == AppArchitecture.expressive;
    final today = DateTime.now();
    final todayKey = _dateKey(today);
    final todayCount = _items.where((item) => item['delivery_date'] == todayKey && item['is_received'] != 1).length;
    final dateItems = _selectedItems;
    final firstWeekday = DateTime(_visibleMonth.year, _visibleMonth.month, 1).weekday - 1;
    final daysInMonth = DateTime(_visibleMonth.year, _visibleMonth.month + 1, 0).day;
    final dateCounts = <String, int>{};
    for (final item in _items) {
      final key = item['delivery_date']?.toString();
      if (key != null && item['is_received'] != 1) {
        dateCounts[key] = (dateCounts[key] ?? 0) + 1;
      }
    }
    final cellCount = ((firstWeekday + daysInMonth + 6) ~/ 7) * 7;

    return Scaffold(
      appBar: AppBar(title: const Text('Календарь поставок'), actions: [IconButton(tooltip: 'Добавить закупку или заказ на выбранную дату', icon: const Icon(Icons.add_shopping_cart), onPressed: _loading ? null : _addOperationForSelectedDate), IconButton(tooltip: 'Заявки поставщикам', icon: const Icon(Icons.send_outlined), onPressed: _loading ? null : _showRequestList)]),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
              children: [
                Card(
                  child: Padding(
                    padding: EdgeInsets.all(compactLayout ? 9 : (spaciousLayout ? 20 : 16)),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            IconButton(
                              visualDensity: compactLayout ? VisualDensity.compact : VisualDensity.standard,
                              onPressed: () => _changeMonth(-1),
                              icon: const Icon(Icons.chevron_left),
                            ),
                            Expanded(
                              child: Text(
                                '${_months[_visibleMonth.month - 1]} ${_visibleMonth.year}',
                                textAlign: TextAlign.center,
                                style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
                              ),
                            ),
                            IconButton(
                              visualDensity: compactLayout ? VisualDensity.compact : VisualDensity.standard,
                              onPressed: () => _changeMonth(1),
                              icon: const Icon(Icons.chevron_right),
                            ),
                          ],
                        ),
                        Row(
                          children: [
                            for (final day in _weekdays)
                              Expanded(child: Center(child: Text(day, style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)))),
                          ],
                        ),
                        SizedBox(height: compactLayout ? 4 : 8),
                        GridView.builder(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          itemCount: cellCount,
                          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 7,
                            mainAxisSpacing: compactLayout ? 2 : (spaciousLayout ? 6 : 4),
                            crossAxisSpacing: compactLayout ? 2 : (spaciousLayout ? 6 : 4),
                            mainAxisExtent: compactLayout ? 32 : (expressiveLayout ? 42 : 36),
                          ),
                          itemBuilder: (context, index) {
                            final dayNumber = index - firstWeekday + 1;
                            if (dayNumber < 1 || dayNumber > daysInMonth) return const SizedBox.shrink();
                            final date = DateTime(_visibleMonth.year, _visibleMonth.month, dayNumber);
                            final key = _dateKey(date);
                            final count = dateCounts[key] ?? 0;
                            final selected = _dateKey(_selectedDate) == key;
                            final isToday = _dateKey(today) == key;
                            final overdue = date.isBefore(DateTime(today.year, today.month, today.day)) && count > 0;
                            final color = overdue ? theme.colorScheme.error : theme.colorScheme.primary;
                            return InkWell(
                              borderRadius: BorderRadius.circular(compactLayout ? 7 : (expressiveLayout ? 18 : 12)),
                              onTap: () => setState(() => _selectedDate = date),
                              child: Container(
                                decoration: BoxDecoration(
                                  color: selected ? theme.colorScheme.primaryContainer : null,
                                  borderRadius: BorderRadius.circular(compactLayout ? 7 : (expressiveLayout ? 18 : 12)),
                                  border: Border.all(color: selected ? theme.colorScheme.primary : isToday ? theme.colorScheme.outline : Colors.transparent),
                                ),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Text('$dayNumber', style: TextStyle(fontWeight: selected || isToday ? FontWeight.w800 : FontWeight.w500, color: selected ? theme.colorScheme.onPrimaryContainer : null)),
                                    const SizedBox(height: 3),
                                    if (count > 0)
                                      Container(
                                        width: count > 9 ? 18 : 6,
                                        height: 6,
                                        alignment: Alignment.center,
                                        decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(8)),
                                        child: count > 9 ? Text('$count', style: const TextStyle(color: Colors.white, fontSize: 7)) : null,
                                      )
                                    else
                                      const SizedBox(height: 6),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Container(width: 8, height: 8, decoration: BoxDecoration(color: theme.colorScheme.primary, shape: BoxShape.circle)),
                            const SizedBox(width: 6),
                            const Text('Ожидаются'),
                            const SizedBox(width: 16),
                            Container(width: 8, height: 8, decoration: BoxDecoration(color: theme.colorScheme.error, shape: BoxShape.circle)),
                            const SizedBox(width: 6),
                            const Text('Просрочены'),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                SizedBox(height: compactLayout ? 6 : (spaciousLayout ? 16 : 12)),
                Card(
                  child: Padding(
                    padding: EdgeInsets.all(compactLayout ? 9 : (spaciousLayout ? 20 : 16)),
                    child: Row(
                      children: [
                        Icon(Icons.event_available_outlined, color: theme.colorScheme.primary, size: expressiveLayout ? 32 : 28),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(_formatDate(_selectedDate), style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                              Text(dateItems.isEmpty ? 'Поставок на эту дату нет' : 'Строк поставки: ${dateItems.length}'),
                            ],
                          ),
                        ),
                        if (_dateKey(_selectedDate) == todayKey)
                          Text('$todayCount', style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800, color: theme.colorScheme.primary)),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                for (final received in [false, true]) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
                    child: Row(
                      children: [
                        Icon(received ? Icons.check_circle_outline : Icons.pending_actions_outlined, color: received ? theme.colorScheme.primary : theme.colorScheme.onSurfaceVariant),
                        const SizedBox(width: 8),
                        Text(received ? 'Принято' : 'Ожидание', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
                      ],
                    ),
                  ),
                  Builder(builder: (context) {
                    final statusGroups = _groupsForStatus(received);
                    if (statusGroups.isEmpty) {
                      return Padding(
                        padding: const EdgeInsets.fromLTRB(8, 8, 8, 16),
                        child: Text(received ? 'Пока ничего не принято.' : 'Нет ожидающих поставок.', style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                      );
                    }
                    return Column(
                      children: [
                        for (final entry in statusGroups.entries)
                          Card(
                            child: ExpansionTile(
                              initiallyExpanded: true,
                              leading: Icon(received ? Icons.check_circle : Icons.local_shipping_outlined, color: received ? theme.colorScheme.primary : null),
                              title: Text(entry.key, style: const TextStyle(fontWeight: FontWeight.w700)),
                              subtitle: Text(
                                '${entry.value.length} строк'
                                '${!received && _isRequestSent(entry.key) ? ' • Заявка отправлена' : ''}',
                              ),
                              children: [
                                if (!received)
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                                    child: Wrap(
                                      spacing: 8,
                                      children: [
                                        OutlinedButton.icon(
                                          onPressed: () => _acceptSupplier(entry.key),
                                          icon: const Icon(Icons.done_all),
                                          label: const Text('Принять всё'),
                                        ),
                                        OutlinedButton.icon(
                                          onPressed: () => _rescheduleSupplier(entry.key),
                                          icon: const Icon(Icons.event),
                                          label: const Text('Изменить дату'),
                                        ),
                                        OutlinedButton.icon(
                                          onPressed: () => _sendSupplierRequest(entry.key),
                                          icon: const Icon(Icons.send_outlined),
                                          label: Text(_isRequestSent(entry.key)
                                              ? 'Отправить ещё раз'
                                              : 'Отправить заявку'),
                                        ),
                                        OutlinedButton.icon(
                                          onPressed: () => _markRequestSent(entry.key),
                                          icon: Icon(_isRequestSent(entry.key)
                                              ? Icons.update
                                              : Icons.mark_email_read_outlined),
                                          label: Text(_isRequestSent(entry.key)
                                              ? 'Обновить отметку'
                                              : 'Отметить отправленной'),
                                        ),
                                      ],
                                    ),
                                  ),
                                for (final item in entry.value)
                                  ListTile(
                                    leading: Checkbox(
                                      value: item['is_received'] == 1,
                                      onChanged: (value) => _setReceived(item['id'] as int, value ?? false),
                                    ),
                                    title: Text(item['product_name']?.toString() ?? ''),
                                    subtitle: Text([
                                      item['warehouse_name']?.toString() ?? '',
                                      if ((item['storage_location_name']?.toString() ?? '').isNotEmpty)
                                        'Место: ${item['storage_location_name']}',
                                      '${item['quantity'] ?? ''} ${item['unit'] ?? 'шт'}',
                                    ].where((value) => value.isNotEmpty).join(' • ')),
                                    trailing: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        IconButton(
                                          tooltip: received ? 'Отметить как ожидающий' : 'Принять строку',
                                          icon: Icon(received ? Icons.check_circle : Icons.check_circle_outline),
                                          onPressed: received ? () => _setReceived(item['id'] as int, false) : () => _setReceived(item['id'] as int, true),
                                        ),
                                        if (!received)
                                          PopupMenuButton<String>(
                                            tooltip: 'Действия с товаром',
                                            onSelected: (value) {
                                              if (value == 'supplier') _changeItemSupplier(item);
                                              if (value == 'cancel') _cancelItem(item);
                                            },
                                            itemBuilder: (context) => const [
                                              PopupMenuItem(value: 'supplier', child: ListTile(leading: Icon(Icons.swap_horiz), title: Text('Поменять поставщика'), contentPadding: EdgeInsets.zero)),
                                              PopupMenuItem(value: 'cancel', child: ListTile(leading: Icon(Icons.cancel_outlined), title: Text('Отменить товар'), contentPadding: EdgeInsets.zero)),
                                            ],
                                          ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                          ),
                      ],
                    );
                  }),
                ],
              ],
            ),
    );
  }
}
