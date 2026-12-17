import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import 'production_workplace_repository.dart';

/// Per-MoySklad-item defaults for organization and warehouse selection.
class ProductionCardDefaults {
  static Future<Map<String, Map<String, dynamic>>> load(
    ProductionWorkplaceRepository repository,
    String settingKey,
  ) async {
    final raw = await repository.loadSetting(settingKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      return decoded.map((key, value) => MapEntry(
            key.toString(),
            value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{},
          ));
    } catch (_) {
      return {};
    }
  }

  static Future<Map<String, dynamic>?> edit({
    required BuildContext context,
    required List<Map<String, dynamic>> organizations,
    required List<Map<String, dynamic>> stores,
    required Map<String, dynamic> initial,
    required bool isWriteoff,
  }) {
    String? organizationId = _text(initial['organizationId']);
    String? productsStoreId = _text(initial['productsStoreId']);
    String? materialsStoreId = _text(initial['materialsStoreId']);
    final piecesPerWholeController = TextEditingController(
      text: ((initial['piecesPerWhole'] as num?)?.toDouble() ?? 1).toString(),
    );
    String? multiplierError;
    if (organizationId.isEmpty) organizationId = null;
    if (productsStoreId.isEmpty) productsStoreId = null;
    if (materialsStoreId.isEmpty) materialsStoreId = null;

    String id(Map<String, dynamic> row) {
      final direct = _text(row['id']);
      if (direct.isNotEmpty) return direct;
      final meta = row['meta'];
      final href = meta is Map ? _text(meta['href']) : '';
      final parts = href.split('/').where((part) => part.isNotEmpty).toList();
      return parts.isEmpty ? '' : parts.last;
    }

    return showDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Настройки по умолчанию'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String?>(
                    initialValue: organizationId,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Организация'),
                    items: [
                      const DropdownMenuItem<String?>(
                        value: null,
                        child: Text('Не выбрана'),
                      ),
                      if (organizationId != null &&
                          !organizations.any((row) => id(row) == organizationId))
                        DropdownMenuItem<String?>(
                          value: organizationId,
                          child: Text(_text(initial['organizationName']).isEmpty
                              ? 'Сохранённая организация'
                              : _text(initial['organizationName'])),
                        ),
                      for (final row in organizations)
                        DropdownMenuItem<String?>(
                          value: id(row),
                          child: Text(_text(row['name']).isEmpty ? 'Организация' : _text(row['name'])),
                        ),
                    ],
                    onChanged: (value) => setDialogState(() => organizationId = value),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String?>(
                    initialValue: productsStoreId,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: isWriteoff ? 'Склад списания' : 'Склад готовой продукции',
                    ),
                    items: [
                      const DropdownMenuItem<String?>(
                        value: null,
                        child: Text('По умолчанию'),
                      ),
                      if (productsStoreId != null &&
                          !stores.any((row) => id(row) == productsStoreId))
                        DropdownMenuItem<String?>(
                          value: productsStoreId,
                          child: Text(_text(initial['productsStoreName']).isEmpty
                              ? 'Сохранённый склад'
                              : _text(initial['productsStoreName'])),
                        ),
                      for (final row in stores)
                        DropdownMenuItem<String?>(
                          value: id(row),
                          child: Text(_text(row['name']).isEmpty ? 'Склад' : _text(row['name'])),
                        ),
                    ],
                    onChanged: (value) => setDialogState(() => productsStoreId = value),
                  ),
                  if (!isWriteoff) ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: piecesPerWholeController,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: InputDecoration(
                        labelText: 'Кратность',
                        helperText: 'Количество штук в одном вводимом изделии',
                        errorText: multiplierError,
                        border: const OutlineInputBorder(),
                      ),
                      onChanged: (_) => setDialogState(() => multiplierError = null),
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String?>(
                      initialValue: materialsStoreId,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Склад материалов'),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('По умолчанию'),
                        ),
                        if (materialsStoreId != null &&
                            !stores.any((row) => id(row) == materialsStoreId))
                          DropdownMenuItem<String?>(
                            value: materialsStoreId,
                            child: Text(_text(initial['materialsStoreName']).isEmpty
                                ? 'Сохранённый склад'
                                : _text(initial['materialsStoreName'])),
                          ),
                        for (final row in stores)
                          DropdownMenuItem<String?>(
                            value: id(row),
                            child: Text(_text(row['name']).isEmpty ? 'Склад' : _text(row['name'])),
                          ),
                      ],
                      onChanged: (value) => setDialogState(() => materialsStoreId = value),
                    ),
                  ],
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
                final piecesPerWhole = double.tryParse(
                  piecesPerWholeController.text.trim().replaceAll(',', '.'),
                ) ?? 0;
                if (!isWriteoff &&
                    (!piecesPerWhole.isFinite || piecesPerWhole <= 0)) {
                  setDialogState(() {
                    multiplierError = 'Кратность должна быть больше нуля.';
                  });
                  return;
                }
                Map<String, dynamic>? find(
                  List<Map<String, dynamic>> rows,
                  String? selectedId,
                ) {
                  for (final row in rows) {
                    if (id(row) == selectedId) return row;
                  }
                  return null;
                }

                final organization = find(organizations, organizationId);
                final productsStore = find(stores, productsStoreId);
                final materialsStore = find(stores, materialsStoreId);
                Navigator.pop(dialogContext, {
                  'organizationId': organizationId ?? '',
                  'organizationName': _text(organization?['name']).isNotEmpty
                      ? _text(organization?['name'])
                      : _text(initial['organizationName']),
                  'productsStoreId': productsStoreId ?? '',
                  'productsStoreName': productsStoreId == null
                      ? ''
                      : (_text(productsStore?['name']).isNotEmpty
                          ? _text(productsStore?['name'])
                          : _text(initial['productsStoreName'])),
                  'materialsStoreId': materialsStoreId ?? '',
                  'materialsStoreName': materialsStoreId == null
                      ? ''
                      : (_text(materialsStore?['name']).isNotEmpty
                          ? _text(materialsStore?['name'])
                          : _text(initial['materialsStoreName'])),
                  if (!isWriteoff) 'piecesPerWhole': piecesPerWhole,
                });
              },
              child: const Text('Сохранить'),
            ),
          ],
        ),
      ),
    ).whenComplete(piecesPerWholeController.dispose);
  }

  static String _text(dynamic value) => value?.toString() ?? '';
}
