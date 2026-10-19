
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../data/database_helper.dart';
import 'supplier_import_export_service.dart';

class SuppliersPage extends StatefulWidget {
  const SuppliersPage({super.key});

  @override
  State<SuppliersPage> createState() => _SuppliersPageState();
}

class _SuppliersPageState extends State<SuppliersPage> {
  List<Map<String, Object?>> _suppliers = [];
  bool _loading = true;
  final Set<int> _selectedIds = {};

  @override
  void initState() {
    super.initState();
    _loadSuppliers();
  }

  Future<void> _loadSuppliers() async {
    final db = await DatabaseHelper.instance.database;

    final rows = await db.query(
      'suppliers',
      orderBy: 'name COLLATE NOCASE',
    );

    if (!mounted) return;

    setState(() {
      _suppliers = rows;
      _loading = false;
    });
  }

  static const _messageChannels = ['Поделиться', 'SMS', 'WhatsApp', 'Telegram'];

  static const _paymentMethods = [
    'Наличный расчёт',
    'Безналичный расчёт',
  ];

  Future<void> _editSupplier({
    Map<String, Object?>? supplier,
  }) async {
    final formKey = GlobalKey<FormState>();

    String enteredName =
        supplier == null ? '' : supplier['name'] as String;
    String enteredPhone = supplier?['phone']?.toString() ?? '';
    String enteredTemplate = supplier?['message_template']?.toString() ?? 'Здравствуйте! {items}';
    String selectedChannel = _messageChannels.contains(supplier?['preferred_channel'])
        ? supplier!['preferred_channel'] as String
        : _messageChannels.first;
    String selectedPaymentMethod =
        _paymentMethods.contains(supplier?['payment_method'])
            ? supplier!['payment_method'] as String
            : _paymentMethods.first;
    final selectedDeliveryDays = <int>{
      for (final part in (supplier?['delivery_days']?.toString() ?? '').split(','))
        if (int.tryParse(part.trim()) case final int day when day >= 1 && day <= 7) day,
    };
    const weekdayNames = ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'];

    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: Text(
              supplier == null
                  ? 'Добавить поставщика'
                  : 'Редактировать поставщика',
            ),
            content: Form(
              key: formKey,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextFormField(
                      initialValue: enteredName,
                      autofocus: true,
                      maxLength: 120,
                      decoration: const InputDecoration(
                        labelText: 'Название поставщика',
                        border: OutlineInputBorder(),
                      ),
                      validator: (value) {
                        if (value == null || value.trim().isEmpty) {
                          return 'Введите название поставщика';
                        }
                        return null;
                      },
                      onSaved: (value) {
                        enteredName = value?.trim() ?? '';
                      },
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      initialValue: enteredPhone,
                      keyboardType: TextInputType.phone,
                      decoration: const InputDecoration(
                        labelText: 'Телефон поставщика',
                        hintText: '+371...',
                        prefixIcon: Icon(Icons.phone_outlined),
                        border: OutlineInputBorder(),
                      ),
                      onSaved: (value) => enteredPhone = value?.trim() ?? '',
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      initialValue: selectedChannel,
                      decoration: const InputDecoration(
                        labelText: 'Способ отправки по умолчанию',
                        border: OutlineInputBorder(),
                      ),
                      items: _messageChannels.map((channel) => DropdownMenuItem(
                        value: channel,
                        child: Text(channel),
                      )).toList(),
                      onChanged: (value) {
                        if (value != null) setDialogState(() => selectedChannel = value);
                      },
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      initialValue: enteredTemplate,
                      minLines: 2,
                      maxLines: 4,
                      decoration: const InputDecoration(
                        labelText: 'Шаблон заявки',
                        helperText: 'Доступны {supplier}, {items}, {date}.',
                        border: OutlineInputBorder(),
                      ),
                      onSaved: (value) => enteredTemplate =
                          (value == null || value.trim().isEmpty) ? 'Здравствуйте! {items}' : value.trim(),
                    ),
                    const SizedBox(height: 12),
                    Align(alignment: Alignment.centerLeft, child: Text('Дни доставки (если не заданы — на следующий день после закупки)', style: Theme.of(context).textTheme.bodyMedium)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 4,
                      children: [
                        for (var day = 1; day <= 7; day++)
                          FilterChip(
                            label: Text(weekdayNames[day - 1]),
                            selected: selectedDeliveryDays.contains(day),
                            onSelected: (selected) => setDialogState(() {
                              if (selected) { selectedDeliveryDays.add(day); } else { selectedDeliveryDays.remove(day); }
                            }),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      initialValue: selectedPaymentMethod,
                      decoration: const InputDecoration(
                        labelText: 'Способ оплаты',
                        border: OutlineInputBorder(),
                      ),
                      items: _paymentMethods
                          .map(
                            (method) => DropdownMenuItem(
                              value: method,
                              child: Text(method),
                            ),
                          )
                          .toList(),
                      onChanged: (value) {
                        if (value == null) return;
                        setDialogState(
                          () => selectedPaymentMethod = value,
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Отмена'),
              ),
              FilledButton(
                onPressed: () {
                  if (formKey.currentState!.validate()) {
                    formKey.currentState!.save();
                    Navigator.pop(dialogContext, {
                      'name': enteredName,
                      'payment_method': selectedPaymentMethod,
                      'delivery_days': (selectedDeliveryDays.toList()..sort()).join(','),
                      'phone': enteredPhone,
                      'preferred_channel': selectedChannel,
                      'message_template': enteredTemplate,
                    });
                  }
                },
                child: const Text('Сохранить'),
              ),
            ],
          ),
        );
      },
    );

    if (result == null || result['name']!.isEmpty || !mounted) return;

    final name = result['name']!;
    final paymentMethod = result['payment_method']!;
    final deliveryDays = result['delivery_days'] ?? '';
    final db = await DatabaseHelper.instance.database;

    try {
      if (supplier == null) {
        await db.insert('suppliers', {
          'name': name,
          'payment_method': paymentMethod,
          'delivery_days': deliveryDays,
          'phone': result['phone'] ?? '',
          'preferred_channel': result['preferred_channel'] ?? 'Поделиться',
          'message_template': result['message_template'] ?? 'Здравствуйте! {items}',
        });
      } else {
        await db.update(
          'suppliers',
          {
            'name': name,
            'payment_method': paymentMethod,
            'delivery_days': deliveryDays,
            'phone': result['phone'] ?? '',
            'preferred_channel': result['preferred_channel'] ?? 'Поделиться',
            'message_template': result['message_template'] ?? '{items}',
          },
          where: 'id = ?',
          whereArgs: [supplier['id']],
        );
      }

      await _loadSuppliers();
    } catch (_) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Не удалось сохранить поставщика. '
            'Возможно, такое имя уже существует.',
          ),
        ),
      );
    }
  }

  Future<void> _deleteSupplier(
    Map<String, Object?> supplier,
  ) async {
    final db = await DatabaseHelper.instance.database;
    if (!mounted) return;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Удалить поставщика?'),
          content: Text(
            'Поставщик «${supplier['name']}» будет удалён.',
          ),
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
        );
      },
    );

    if (confirm != true || !mounted) return;

    try {
      final id = supplier['id'] as int;
      await db.transaction((txn) async {
        await txn.delete('product_warehouse_suppliers', where: 'supplier_id = ?', whereArgs: [id]);
        await txn.delete('product_suppliers', where: 'supplier_id = ?', whereArgs: [id]);
        await txn.delete('suppliers', where: 'id = ?', whereArgs: [id]);
      });

      await _loadSuppliers();
    } catch (_) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Не удалось удалить поставщика.'),
        ),
      );
    }
  }

  Future<void> _deleteSelected() async {
    if (_selectedIds.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить выбранных поставщиков?'),
        content: Text('Будет удалено поставщиков: ${_selectedIds.length}. Их связи с товарами будут удалены, сохранённые названия в строках закупок останутся.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Нет')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Да, удалить')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final ids = _selectedIds.toList();
    final db = await DatabaseHelper.instance.database;
    await db.transaction((txn) async {
      for (final id in ids) {
        await txn.delete('product_warehouse_suppliers', where: 'supplier_id = ?', whereArgs: [id]);
        await txn.delete('product_suppliers', where: 'supplier_id = ?', whereArgs: [id]);
        await txn.delete('suppliers', where: 'id = ?', whereArgs: [id]);
      }
    });
    if (!mounted) return;
    setState(() => _selectedIds.clear());
    await _loadSuppliers();
  }

  Future<void> _exportSuppliers() async {
    try {
      final db = await DatabaseHelper.instance.database;
      final bytes = await SupplierImportExportService().exportExcel(db);
      final savedPath = await FilePicker.platform.saveFile(
        dialogTitle: 'Сохранить список поставщиков',
        fileName: 'Поставщики.xlsx',
        type: FileType.custom,
        allowedExtensions: ['xlsx'],
        bytes: Uint8List.fromList(bytes),
      );
      if (savedPath == null || !mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Файл поставщиков сохранён: $savedPath')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось экспортировать поставщиков: $e')),
      );
    }
  }

  Future<void> _importSuppliers() async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['xlsx'],
        withData: true,
      );
      if (picked == null || picked.files.isEmpty || !mounted) return;
      final db = await DatabaseHelper.instance.database;
      final count = await SupplierImportExportService().importExcel(db, picked.files.single);
      await _loadSuppliers();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Импортировано поставщиков: $count. Существующие записи обновлены по ID или названию.')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось импортировать поставщиков: $e')),
      );
    }
  }

  void _toggleSelected(int id) {
    setState(() { if (!_selectedIds.add(id)) _selectedIds.remove(id); });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_selectedIds.isEmpty ? 'Список поставщиков' : 'Выбрано: ${_selectedIds.length}'),
        actions: [
          if (_selectedIds.isEmpty) ...[
            IconButton(tooltip: 'Импорт поставщиков из Excel', icon: const Icon(Icons.file_upload_outlined), onPressed: _importSuppliers),
            IconButton(tooltip: 'Экспорт поставщиков в Excel', icon: const Icon(Icons.file_download_outlined), onPressed: _exportSuppliers),
          ],
          if (_selectedIds.isNotEmpty) ...[
            IconButton(tooltip: 'Выбрать всех', icon: const Icon(Icons.select_all), onPressed: () => setState(() => _selectedIds.addAll(_suppliers.map((s) => s['id'] as int)))),
            IconButton(tooltip: 'Удалить выбранных', icon: const Icon(Icons.delete_outline), onPressed: _deleteSelected),
            IconButton(tooltip: 'Снять выделение', icon: const Icon(Icons.close), onPressed: () => setState(_selectedIds.clear)),
          ],
        ],
      ),
      body: _loading
          ? const Center(
              child: CircularProgressIndicator(),
            )
          : _suppliers.isEmpty
              ? const Center(
                  child: Text(
                    'Поставщиков пока нет.\n'
                    'Нажмите +, чтобы добавить поставщика.',
                    textAlign: TextAlign.center,
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(12),
                  itemCount: _suppliers.length,
                  separatorBuilder: (_, index) =>
                      const SizedBox(height: 6),
                  itemBuilder: (context, index) {
                    final supplier = _suppliers[index];
                    final id = supplier['id'] as int;
                    final selected = _selectedIds.contains(id);

                    return Card(
                      child: ListTile(
                        leading: _selectedIds.isNotEmpty
                            ? Checkbox(value: selected, onChanged: (_) => _toggleSelected(id))
                            : const Icon(Icons.local_shipping_outlined),
                        title: Text(
                          supplier['name'] as String,
                        ),
                        subtitle: Text(
                          supplier['payment_method']?.toString() ??
                              'Наличный расчёт',
                        ),
                        onLongPress: () => _toggleSelected(id),
                        onTap: _selectedIds.isNotEmpty
                            ? () => _toggleSelected(id)
                            : () => _editSupplier(supplier: supplier),
                        trailing: IconButton(
                          tooltip: 'Удалить поставщика',
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () => _deleteSupplier(supplier),
                        ),
                      ),
                    );
                  },
                ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _editSupplier(),
        tooltip: 'Добавить поставщика',
        child: const Icon(Icons.add),
      ),
    );
  }
}
