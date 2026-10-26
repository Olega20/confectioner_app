import 'package:flutter/material.dart';

/// Supplier picker used by the delivery calendar.
///
/// The search controller belongs to this dialog's State and is disposed only
/// when Flutter actually removes the dialog from the widget tree.
class SupplierPickerDialog extends StatefulWidget {
  const SupplierPickerDialog({
    super.key,
    required this.suppliers,
  });

  final List<Map<String, Object?>> suppliers;

  @override
  State<SupplierPickerDialog> createState() => _SupplierPickerDialogState();
}

class _SupplierPickerDialogState extends State<SupplierPickerDialog> {
  final TextEditingController _searchController = TextEditingController();
  int? _selectedId;
  String _search = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final filteredSuppliers = widget.suppliers.where((supplier) {
      final name = supplier['name']?.toString() ?? '';
      return name.toLowerCase().contains(_search.trim().toLowerCase());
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
              controller: _searchController,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Поиск поставщика',
                prefixIcon: Icon(Icons.search),
              ),
              onChanged: (value) => setState(() => _search = value),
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
                            selected: _selectedId == supplier['id'],
                            leading: Icon(
                              _selectedId == supplier['id']
                                  ? Icons.radio_button_checked
                                  : Icons.radio_button_off,
                            ),
                            title: Text(supplier['name'].toString()),
                            onTap: () {
                              setState(() {
                                _selectedId = supplier['id'] as int;
                              });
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
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: _selectedId == null
              ? null
              : () => Navigator.of(context).pop(_selectedId),
          child: const Text('Сохранить'),
        ),
      ],
    );
  }
}
