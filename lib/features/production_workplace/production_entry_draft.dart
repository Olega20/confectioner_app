import 'package:material_ui/material_ui.dart';

/// Editable quantity state for one row in the production entry workflow.
class ProductionEntryDraft {
  ProductionEntryDraft({
    required this.templateItem,
    required this.name,
    required this.remoteId,
    required this.config,
    required this.isProcessing,
  }) : quantityController = TextEditingController();

  final Map<String, dynamic> templateItem;
  final String name;
  final String remoteId;
  final Map<String, dynamic> config;
  final bool isProcessing;
  final TextEditingController quantityController;

  double get enteredQuantity =>
      double.tryParse(quantityController.text.trim().replaceAll(',', '.')) ?? 0;

  double get multiplier =>
      (config['piecesPerWhole'] as num?)?.toDouble() ?? 1;

  String get entryUnit => isProcessing
      ? outputUnit
      : config['entryUnit']?.toString().trim().isNotEmpty == true
          ? config['entryUnit'].toString().trim()
          : (templateItem['source_unit']?.toString() ?? 'шт');

  String get outputUnit =>
      config['outputUnit']?.toString().trim().isNotEmpty == true
          ? config['outputUnit'].toString().trim()
          : (templateItem['quantity_unit']?.toString() ?? entryUnit);

  bool get needsMoySklad => config['needsMoySklad'] != false;

  double get moySkladQuantity => enteredQuantity * multiplier;

  bool get hasConversion => (multiplier - 1).abs() > 0.000001;

  void dispose() => quantityController.dispose();
}
