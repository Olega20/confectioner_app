import 'production_calendar_quantity_reconciliation.dart';

/// Builds the text payloads used by single-record and daily production reports.
class ProductionCalendarReportComposer {
  const ProductionCalendarReportComposer._();

  static String _displayDate(DateTime date) =>
      '${date.day.toString().padLeft(2, '0')}.'
      '${date.month.toString().padLeft(2, '0')}.${date.year}';

  static String _quantity(Object? value, Object? unit) =>
      ProductionCalendarQuantityReconciliation.formatQuantity(value, unit);

  static Map<String, dynamic> _config(Object? value) =>
      ProductionCalendarQuantityReconciliation.decodeConfig(value);

  static String _convertedLine(Map<String, dynamic> item) {
    final config = _config(item['config_json']);
    final multiplier = (config['piecesPerWhole'] as num?)?.toDouble() ?? 1;
    if ((multiplier - 1).abs() <= 0.000001) return '';
    final quantity = (item['quantity'] as num?)?.toDouble() ?? 0;
    return '  В МойСклад: ${_quantity(quantity * multiplier, config['outputUnit'] ?? '')}';
  }

  static String recordText(
    Map<String, dynamic> record, {
    required DateTime selectedDate,
  }) {
    final items = (record['items'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    final lines = <String>[
      '${record['employeeRole'] ?? record['employee_role'] ?? 'Сотрудник'} '
          '${record['employeeName'] ?? record['employee_name'] ?? ''}'.trim(),
      'Дата: ${_displayDate(selectedDate)}',
      '',
    ];
    if (record['record_type'] == 'processing' && items.isNotEmpty) {
      final config = _config(items.first['config_json']);
      final sourceQuantity =
          (config['sourceQuantity'] as num?)?.toDouble() ?? 0;
      lines.add(
        'Исходный продукт: ${config['sourceProductName'] ?? 'Не указан'} — '
        '${_quantity(sourceQuantity, config['sourceUnit'] ?? '')}',
      );
      lines.add('');
    }
    lines.add('Выполнено:');
    for (final item in items) {
      lines.add(
        '• ${item['item_name'] ?? item['moysklad_plan_name'] ?? 'Работа'} — '
        '${_quantity(item['quantity'], item['quantity_unit'])}',
      );
      final converted = _convertedLine(item);
      if (converted.isNotEmpty) lines.add(converted);
    }
    return lines.join('\n');
  }

  static String dayText(
    List<Map<String, dynamic>> records, {
    required Map<String, dynamic> profile,
  }) {
    if (records.isEmpty) return '';
    final first = records.first;
    final role = (profile['role'] ?? first['employee_role'] ?? '')
        .toString()
        .trim();
    final profileName = [
      profile['firstName']?.toString().trim() ?? '',
      profile['lastName']?.toString().trim() ?? '',
    ].where((part) => part.isNotEmpty).join(' ');
    var name = profileName.isNotEmpty
        ? profileName
        : (first['employee_name']?.toString().trim() ?? '');
    if (role.isNotEmpty) {
      final prefix = RegExp(
        '^\\${RegExp.escape(role)}(?:\\s*[:：]?\\s*)',
        caseSensitive: false,
      );
      name = name.replaceFirst(prefix, '').trim();
    }
    final employee = role.isEmpty ? name : '$role: $name';
    final rawDate = first['work_date']?.toString().trim() ?? '';
    final parsedDate = DateTime.tryParse(rawDate);
    final date = parsedDate == null ? rawDate : _displayDate(parsedDate);
    final lines = <String>[
      employee.isEmpty ? 'Не указан' : employee,
      'Дата: $date',
      '',
      'Выполнено:',
    ];
    for (final record in records) {
      for (final raw in (record['items'] as List? ?? const []).whereType<Map>()) {
        final item = Map<String, dynamic>.from(raw);
        final itemName = item['item_name']?.toString().trim().isNotEmpty == true
            ? item['item_name'].toString()
            : item['moysklad_plan_name']?.toString() ??
                record['title']?.toString() ??
                'Работа';
        lines.add(
          '• $itemName — ${_quantity(item['quantity'], item['quantity_unit'])}',
        );
        final converted = _convertedLine(item);
        if (converted.isNotEmpty) lines.add(converted);
      }
    }
    return lines.join('\n');
  }
}
