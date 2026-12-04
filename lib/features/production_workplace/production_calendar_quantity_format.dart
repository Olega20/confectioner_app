import 'dart:convert';

/// Formatting helpers for quantities stored in the local production journal.
class ProductionCalendarQuantityFormat {
  const ProductionCalendarQuantityFormat._();

  static const int _quantityDecimalPlaces = 3;

  static Map<String, dynamic> decodeConfig(Object? value) {
    try {
      final decoded = jsonDecode(value?.toString() ?? '{}');
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return <String, dynamic>{};
  }

  static double _roundedQuantity(Object? quantity) {
    final value = quantity is num
        ? quantity.toDouble()
        : double.tryParse('$quantity') ?? 0;
    if (!value.isFinite) return 0;
    return double.parse(value.toStringAsFixed(_quantityDecimalPlaces));
  }

  static String formatQuantity(Object? quantity, Object? unit) {
    final value = _roundedQuantity(quantity);
    var formatted = value.toStringAsFixed(_quantityDecimalPlaces);
    while (formatted.contains('.') && formatted.endsWith('0')) {
      formatted = formatted.substring(0, formatted.length - 1);
    }
    if (formatted.endsWith('.')) {
      formatted = formatted.substring(0, formatted.length - 1);
    }
    if (value == value.roundToDouble()) {
      formatted = value.round().toString();
    }
    return formatted + ' ' + (unit?.toString() ?? '').trim();
  }
}
