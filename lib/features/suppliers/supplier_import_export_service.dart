import 'dart:io';

import 'package:excel_plus/excel_plus.dart';
import 'package:file_picker/file_picker.dart';
import 'package:sqflite/sqflite.dart';

class SupplierImportExportService {
  static const headers = [
    'ID',
    'Поставщик',
    'Дни отгрузки',
    'Способ оплаты',
    'Телефон',
    'Способ связи',
    'Шаблон заявки',
  ];

  Future<List<int>> exportExcel(Database db) async {
    final excel = Excel.createExcel()..rename('Sheet1', 'Поставщики');
    final sheet = excel['Поставщики'];
    sheet.appendRow(headers.map((header) => TextCellValue(header)).toList());

    final suppliers = await db.query('suppliers', orderBy: 'name COLLATE NOCASE');
    for (final supplier in suppliers) {
      sheet.appendRow([
        TextCellValue(supplier['id']?.toString() ?? ''),
        TextCellValue(supplier['name']?.toString() ?? ''),
        TextCellValue(supplier['delivery_days']?.toString() ?? ''),
        TextCellValue(supplier['payment_method']?.toString() ?? ''),
        TextCellValue(supplier['phone']?.toString() ?? ''),
        TextCellValue(supplier['preferred_channel']?.toString() ?? 'Поделиться'),
        TextCellValue(supplier['message_template']?.toString() ?? 'Здравствуйте! {items}'),
      ]);
    }

    final bytes = excel.encode();
    if (bytes == null) {
      throw StateError('Не удалось сформировать Excel-файл поставщиков.');
    }
    return bytes;
  }

  Future<int> importExcel(Database db, PlatformFile file) async {
    final bytes = file.bytes ??
        (file.path != null ? await File(file.path!).readAsBytes() : null);
    if (bytes == null) {
      throw Exception('Не удалось прочитать выбранный Excel-файл.');
    }

    final excel = Excel.decodeBytes(bytes);
    final sheet = excel.tables['Поставщики'];
    if (sheet == null || sheet.rows.isEmpty) {
      throw Exception('В файле не найден лист «Поставщики».');
    }

    String valueAt(List<Data?> row, int index) =>
        index < row.length ? row[index]?.value?.toString().trim() ?? '' : '';

    final fileHeaders = sheet.rows.first.map((cell) => cell?.value?.toString().trim() ?? '').toList();
    if (fileHeaders.length < headers.length ||
        !headers.asMap().entries.every((entry) => fileHeaders[entry.key] == entry.value)) {
      throw Exception('Столбцы не совпадают с шаблоном поставщиков из 7 колонок.');
    }

    String normalizeDays(String value) {
      final names = <String, int>{
        'пн': 1, 'понедельник': 1,
        'вт': 2, 'вторник': 2,
        'ср': 3, 'среда': 3,
        'чт': 4, 'четверг': 4,
        'пт': 5, 'пятница': 5,
        'сб': 6, 'суббота': 6,
        'вс': 7, 'воскресенье': 7,
      };
      final days = <int>{};
      for (final part in value.split(RegExp(r'[,;|]'))) {
        final token = part.trim().toLowerCase();
        final numeric = int.tryParse(token);
        final day = numeric ?? names[token];
        if (day != null && day >= 1 && day <= 7) days.add(day);
      }
      return (days.toList()..sort()).join(',');
    }

    var imported = 0;
    await db.transaction((txn) async {
      for (var i = 1; i < sheet.rows.length; i++) {
        final row = sheet.rows[i];
        final name = valueAt(row, 1).replaceAll(RegExp(r'\s+'), ' ').trim();
        if (name.isEmpty) continue;

        final id = int.tryParse(valueAt(row, 0));
        final deliveryDays = normalizeDays(valueAt(row, 2));
        final paymentMethod = valueAt(row, 3);
        final phone = valueAt(row, 4);
        final rawChannel = valueAt(row, 5);
        const channels = {'Поделиться', 'SMS', 'WhatsApp', 'Telegram'};
        final channel = channels.contains(rawChannel) ? rawChannel : 'Поделиться';
        final rawTemplate = valueAt(row, 6);
        final values = <String, Object?>{
          'name': name,
          'delivery_days': deliveryDays,
          'payment_method': paymentMethod.isEmpty ? 'Наличный расчёт' : paymentMethod,
          'phone': phone,
          'preferred_channel': channel,
          'message_template': rawTemplate.isEmpty ? 'Здравствуйте! {items}' : rawTemplate,
        };

        Map<String, Object?>? existing;
        if (id != null) {
          final byId = await txn.query('suppliers', where: 'id = ?', whereArgs: [id], limit: 1);
          if (byId.isNotEmpty) existing = byId.first;
        }
        if (existing == null) {
          final byName = await txn.query(
            'suppliers',
            where: 'name = ? COLLATE NOCASE',
            whereArgs: [name],
            limit: 1,
          );
          if (byName.isNotEmpty) existing = byName.first;
        }

        if (existing == null) {
          await txn.insert('suppliers', values);
        } else {
          final oldName = existing['name']?.toString() ?? '';
          await txn.update('suppliers', values, where: 'id = ?', whereArgs: [existing['id']]);
          if (oldName.trim().isNotEmpty && oldName.toLowerCase() != name.toLowerCase()) {
            // Keep pending deliveries connected to the renamed supplier so the
            // calendar still finds its phone/channel and sends future requests correctly.
            await txn.update(
              'purchase_items',
              {'supplier_name': name},
              where: 'supplier_name = ? COLLATE NOCASE AND is_received = 0',
              whereArgs: [oldName],
            );
            await txn.delete(
              'supplier_request_status',
              where: 'supplier_name = ? COLLATE NOCASE',
              whereArgs: [oldName],
            );
          }
        }
        imported++;
      }
    });
    return imported;
  }
}
