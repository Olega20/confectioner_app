import 'dart:convert';

/// Pure comparison rules for quantities stored locally and in MoySklad.
class ProductionCalendarQuantityReconciliation {
  const ProductionCalendarQuantityReconciliation._();

  static Map<String, dynamic> decodeConfig(Object? value) {
    try {
      final decoded = jsonDecode(value?.toString() ?? '{}');
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return <String, dynamic>{};
  }

  static String formatQuantity(Object? quantity, Object? unit) {
    final value = quantity is num ? quantity.toDouble() : double.tryParse('$quantity') ?? 0;
    final formatted = (value - value.roundToDouble()).abs() < 0.000001
        ? value.round().toString()
        : value.toStringAsFixed(3).replaceFirst(RegExp(r'\.0+, '');
    return '$formatted ${unit?.toString() ?? ''}'.trim();
  }

  static bool productsMismatch(
    Map<String, dynamic> item,
    List<Map<String, dynamic>> remoteProducts,
  ) {
    if (remoteProducts.isEmpty) return true;
    final config = decodeConfig(item['config_json']);
    if (item['item_type']?.toString() == 'processing') {
      final expectedOutputs = (config['outputs'] as List? ?? const []);
      if (expectedOutputs.length != remoteProducts.length) return true;
    }
    return remoteProducts.any(
      (product) => quantityDiffers(item, product),
    );
  }

  static bool quantityDiffers(
    Map<String, dynamic> item,
    Map<String, dynamic> remoteProduct,
  ) {
    final config = decodeConfig(item['config_json']);
    var expectedQuantity =
        ((item['quantity'] as num?)?.toDouble() ?? 0) *
            ((config['piecesPerWhole'] as num?)?.toDouble() ?? 1);
    if (item['item_type']?.toString() == 'processing') {
      final assortment = remoteProduct['assortment'];
      final meta = assortment is Map ? assortment['meta'] : null;
      final href = meta is Map ? meta['href']?.toString() ?? '' : '';
      final productIdParts =
          href.split('/').where((part) => part.isNotEmpty).toList();
      final remoteProductId =
          productIdParts.isEmpty ? '' : productIdParts.last;
      final outputs = (config['outputs'] as List? ?? const [])
          .whereType<Map>()
          .map((output) => Map<String, dynamic>.from(output))
          .toList();
      final matchingOutput = outputs.cast<Map<String, dynamic>?>().firstWhere(
            (output) =>
                output != null &&
                output['productId']?.toString() == remoteProductId,
            orElse: () => null,
          );
      if (matchingOutput == null) return true;
      expectedQuantity =
          (matchingOutput['quantity'] as num?)?.toDouble() ?? 0;
    }
    final remoteQuantity =
        (remoteProduct['quantity'] as num?)?.toDouble() ??
            double.tryParse(remoteProduct['quantity']?.toString() ?? '') ??
            0;
    return (expectedQuantity - remoteQuantity).abs() > 0.000001;
  }
}
), '');
    return '$formatted ${unit?.toString() ?? ''}'.trim();
  }

    static bool productsMismatch(
    Map<String, dynamic> item,
    List<Map<String, dynamic>> remoteProducts,
  ) {
    if (remoteProducts.isEmpty) return true;
    final config = decodeConfig(item['config_json']);
    if (item['item_type']?.toString() == 'processing') {
      final expectedOutputs = (config['outputs'] as List? ?? const []);
      if (expectedOutputs.length != remoteProducts.length) return true;
    }
    return remoteProducts.any(
      (product) => quantityDiffers(item, product),
    );
  }

  static bool quantityDiffers(
    Map<String, dynamic> item,
    Map<String, dynamic> remoteProduct,
  ) {
    final config = decodeConfig(item['config_json']);
    var expectedQuantity =
        ((item['quantity'] as num?)?.toDouble() ?? 0) *
            ((config['piecesPerWhole'] as num?)?.toDouble() ?? 1);
    if (item['item_type']?.toString() == 'processing') {
      final assortment = remoteProduct['assortment'];
      final meta = assortment is Map ? assortment['meta'] : null;
      final href = meta is Map ? meta['href']?.toString() ?? '' : '';
      final productIdParts =
          href.split('/').where((part) => part.isNotEmpty).toList();
      final remoteProductId =
          productIdParts.isEmpty ? '' : productIdParts.last;
      final outputs = (config['outputs'] as List? ?? const [])
          .whereType<Map>()
          .map((output) => Map<String, dynamic>.from(output))
          .toList();
      final matchingOutput = outputs.cast<Map<String, dynamic>?>().firstWhere(
            (output) =>
                output != null &&
                output['productId']?.toString() == remoteProductId,
            orElse: () => null,
          );
      if (matchingOutput == null) return true;
      expectedQuantity =
          (matchingOutput['quantity'] as num?)?.toDouble() ?? 0;
    }
    final remoteQuantity =
        (remoteProduct['quantity'] as num?)?.toDouble() ??
            double.tryParse(remoteProduct['quantity']?.toString() ?? '') ??
            0;
    return (expectedQuantity - remoteQuantity).abs() > 0.000001;
  }
}
