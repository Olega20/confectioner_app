import 'package:material_ui/material_ui.dart';

import 'production_workplace_repository.dart';

String _manualWorkDateKey(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

Future<void> showManualProductionRecordDialog(
  BuildContext context,
  ProductionWorkplaceRepository repository,
) async {
    final messenger = ScaffoldMessenger.of(context);
    final profile = await repository.loadProfile();
    if (!context.mounted) return;
    final employeeName = [
      profile['firstName']?.toString().trim() ?? '',
      profile['lastName']?.toString().trim() ?? '',
    ].where((part) => part.isNotEmpty).join(' ');
    if (employeeName.isEmpty) {
      if (!context.mounted) return;
      messenger.showSnackBar(
        const SnackBar(content: Text('Сначала заполни профиль сотрудника.')),
      );
      return;
    }

    final nameController = TextEditingController();
    final quantityController = TextEditingController();
    final unitController = TextEditingController(text: 'замес');
    try {
      final result = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Записать работу без МойСклад'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameController,
                  autofocus: true,
                  textInputAction: TextInputAction.next,
                  decoration: const InputDecoration(
                    labelText: 'Что сделано',
                    hintText: 'Например, коржи',
                  ),
                  onSubmitted: (_) => FocusScope.of(dialogContext).nextFocus(),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: quantityController,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        textInputAction: TextInputAction.next,
                        decoration: const InputDecoration(labelText: 'Количество'),
                        onSubmitted: (_) => FocusScope.of(dialogContext).nextFocus(),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: unitController,
                        textInputAction: TextInputAction.done,
                        decoration: const InputDecoration(labelText: 'Единица'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text('Сотрудник: ${profile['role'] ?? 'Кондитер'} $employeeName'),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Сохранить'),
            ),
          ],
        ),
      );
      if (result != true || !context.mounted) return;

      final title = nameController.text.trim();
      final quantity = double.tryParse(
            quantityController.text.trim().replaceAll(',', '.'),
          ) ??
          0;
      final unit = unitController.text.trim();
      if (title.isEmpty || quantity <= 0 || !quantity.isFinite || unit.isEmpty) {
        messenger.showSnackBar(
          const SnackBar(content: Text('Заполни название, количество и единицу измерения.')),
        );
        return;
      }

      await repository.createRecord(
        workDate: _manualWorkDateKey(DateTime.now()),
        recordType: 'manual',
        title: title,
        employeeName: employeeName,
        employeeRole: profile['role']?.toString() ?? 'Кондитер',
        syncStatus: 'not_required',
        items: [
          {
            'item_type': 'manual',
            'item_name': title,
            'quantity': quantity,
            'quantity_unit': unit,
            'sync_status': 'not_required',
            'config': {'needsMoySklad': false},
          },
        ],
      );
      if (context.mounted) {
        messenger.showSnackBar(
          const SnackBar(content: Text('Работа добавлена в производство без МойСклад.')),
        );
      }
    } finally {
      nameController.dispose();
      quantityController.dispose();
      unitController.dispose();
    }
  }

