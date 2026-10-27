/// Rules for converting employee-entered quantities to the quantities
/// expected by MoySklad and for validating processing yield.
class ProductionQuantityRules {
  ProductionQuantityRules._();

  static double convertWholeToPieces({
    required double wholeQuantity,
    required double piecesPerWhole,
  }) {
    if (!wholeQuantity.isFinite || wholeQuantity <= 0) {
      throw ArgumentError.value(wholeQuantity, 'wholeQuantity', 'Must be > 0');
    }
    if (!piecesPerWhole.isFinite || piecesPerWhole <= 0) {
      throw ArgumentError.value(piecesPerWhole, 'piecesPerWhole', 'Must be > 0');
    }
    return wholeQuantity * piecesPerWhole;
  }

  static String? validateWholeToPieces({
    required double wholeQuantity,
    required double piecesPerWhole,
    required bool conversionReviewed,
  }) {
    if (!wholeQuantity.isFinite || wholeQuantity <= 0) {
      return 'Укажи количество целых изделий больше нуля.';
    }
    if (!piecesPerWhole.isFinite || piecesPerWhole <= 0) {
      return 'Для этой техкарты не настроен коэффициент пересчёта.';
    }
    final pieces = wholeQuantity * piecesPerWhole;
    if ((pieces - pieces.roundToDouble()).abs() > 0.000001) {
      return 'Количество кусочков должно быть целым. Проверь коэффициент пересчёта.';
    }
    if (!conversionReviewed) {
      return 'Подтверди, что проверил пересчёт целых изделий в порции.';
    }
    return null;
  }

  /// Returns the common physical dimension for a known unit, or null when
  /// it is not safe to compare it automatically.
  static String? dimensionOf(String unit) {
    switch (unit.trim().toLowerCase()) {
      case 'г':
      case 'гр':
      case 'грамм':
      case 'грамма':
      case 'граммов':
      case 'g':
      case 'kg':
      case 'кг':
      case 'килограмм':
      case 'килограмма':
      case 'килограммов':
      case 'мг':
      case 'mg':
      case 'т':
      case 'тонна':
      case 'тонны':
        return 'mass';
      case 'мл':
      case 'миллилитр':
      case 'миллилитра':
      case 'ml':
      case 'л':
      case 'литр':
      case 'литра':
      case 'литров':
      case 'l':
        return 'volume';
      case 'торт':
      case 'торта':
      case 'тортов':
      case 'изделие':
      case 'изделия':
      case 'изделий':
      case 'шт':
      case 'штука':
      case 'штуки':
      case 'штук':
      case 'кусок':
      case 'кус.':
      case 'кусочек':
      case 'кусочка':
      case 'кусочков':
      case 'порц.':
      case 'порция':
      case 'порции':
      case 'порций':
      case 'pcs':
        return 'count';
      default:
        return null;
    }
  }

  static String? _countKind(String unit) {
    switch (unit.trim().toLowerCase()) {
      case 'торт':
      case 'торта':
      case 'тортов':
      case 'изделие':
      case 'изделия':
      case 'изделий':
        return 'whole';
      case 'кусок':
      case 'кус.':
      case 'кусочек':
      case 'кусочка':
      case 'кусочков':
      case 'порц.':
      case 'порция':
      case 'порции':
      case 'порций':
        return 'portion';
      case 'шт':
      case 'штука':
      case 'штуки':
      case 'штук':
      case 'pcs':
        return 'item';
      default:
        return null;
    }
  }

  static double? toBaseQuantity(double quantity, String unit) {
    if (!quantity.isFinite || quantity < 0) return null;
    switch (unit.trim().toLowerCase()) {
      case 'г':
      case 'гр':
      case 'грамм':
      case 'грамма':
      case 'граммов':
      case 'g':
        return quantity;
      case 'kg':
      case 'кг':
      case 'килограмм':
      case 'килограмма':
      case 'килограммов':
        return quantity * 1000;
      case 'мг':
      case 'mg':
        return quantity / 1000;
      case 'т':
      case 'тонна':
      case 'тонны':
        return quantity * 1000000;
      case 'мл':
      case 'миллилитр':
      case 'миллилитра':
      case 'ml':
        return quantity;
      case 'л':
      case 'литр':
      case 'литра':
      case 'литров':
      case 'l':
        return quantity * 1000;
      case 'торт':
      case 'торта':
      case 'тортов':
      case 'изделие':
      case 'изделия':
      case 'изделий':
      case 'шт':
      case 'штука':
      case 'штуки':
      case 'штук':
      case 'кусок':
      case 'кус.':
      case 'кусочек':
      case 'кусочка':
      case 'кусочков':
      case 'порц.':
      case 'порция':
      case 'порции':
      case 'порций':
      case 'pcs':
        return quantity;
      default:
        return null;
    }
  }

  /// Calculates the unaccounted remainder when input and all outputs use
  /// compatible units. Returns null when the remainder cannot be compared safely.
  static double? remainingQuantity({
    required double inputQuantity,
    required String inputUnit,
    required List<ProcessingOutputQuantity> outputs,
  }) {
    if (!inputQuantity.isFinite || inputQuantity <= 0 || outputs.isEmpty) return null;
    final inputDimension = dimensionOf(inputUnit);
    if (inputDimension == null) return null;
    final inputCountKind = _countKind(inputUnit);
    final normalizedInput = toBaseQuantity(inputQuantity, inputUnit);
    if (normalizedInput == null) return null;
    var normalizedOutput = 0.0;
    for (final output in outputs) {
      if (dimensionOf(output.unit) != inputDimension) return null;
      if (inputDimension == 'count' && _countKind(output.unit) != inputCountKind) {
        return null;
      }
      final normalized = toBaseQuantity(output.quantity, output.unit);
      if (normalized == null) return null;
      normalizedOutput += normalized;
    }
    final remainder = normalizedInput - normalizedOutput;
    if (remainder < -0.000001) return null;
    return fromBaseQuantity(remainder < 0 ? 0 : remainder, inputUnit);
  }

  /// Converts a normalized base quantity back into the requested unit.
  static double? fromBaseQuantity(double quantity, String unit) {
    if (!quantity.isFinite || quantity < 0) return null;
    switch (unit.trim().toLowerCase()) {
      case 'г':
      case 'гр':
      case 'грамм':
      case 'грамма':
      case 'граммов':
      case 'g':
      case 'мл':
      case 'миллилитр':
      case 'миллилитра':
      case 'ml':
      case 'торт':
      case 'торта':
      case 'тортов':
      case 'изделие':
      case 'изделия':
      case 'изделий':
      case 'шт':
      case 'штука':
      case 'штуки':
      case 'штук':
      case 'кусок':
      case 'кус.':
      case 'кусочек':
      case 'кусочка':
      case 'кусочков':
      case 'порц.':
      case 'порция':
      case 'порции':
      case 'порций':
      case 'pcs':
        return quantity;
      case 'kg':
      case 'кг':
      case 'килограмм':
      case 'килограмма':
      case 'килограммов':
      case 'л':
      case 'литр':
      case 'литра':
      case 'литров':
      case 'l':
        return quantity / 1000;
      case 'мг':
      case 'mg':
        return quantity * 1000;
      case 'т':
      case 'тонна':
      case 'тонны':
        return quantity / 1000000;
      default:
        return null;
    }
  }

  /// Validates total output against input. Same-dimension units are converted
  /// automatically. If dimensions differ (for example kg of raw shrimp to
  /// pieces of cooked shrimp), an explicit maximum output-per-input ratio is
  /// required. Currency is intentionally not treated as a physical unit.
  static ProcessingOutputValidation validateProcessingOutputs({
    required double inputQuantity,
    required String inputUnit,
    required List<ProcessingOutputQuantity> outputs,
    double? maxTotalOutputPerInput,
  }) {
    if (!inputQuantity.isFinite || inputQuantity <= 0) {
      return const ProcessingOutputValidation(
        isValid: false,
        message: 'Количество исходного продукта должно быть больше нуля.',
      );
    }
    if (outputs.isEmpty) {
      return const ProcessingOutputValidation(
        isValid: false,
        message: 'Добавь хотя бы один выходной продукт.',
      );
    }
    for (final output in outputs) {
      if (!output.quantity.isFinite || output.quantity < 0) {
        return const ProcessingOutputValidation(
          isValid: false,
          message: 'Количество выходного продукта не может быть отрицательным.',
        );
      }
    }

    final inputDimension = dimensionOf(inputUnit);
    final outputDimensions = outputs
        .map((output) => dimensionOf(output.unit))
        .toSet();
    if (inputDimension == null || outputDimensions.contains(null)) {
      return const ProcessingOutputValidation(
        isValid: false,
        message: 'Не удалось определить единицы измерения. Настрой совместимые единицы или коэффициент вручную.',
      );
    }
    if (outputDimensions.length != 1) {
      return const ProcessingOutputValidation(
        isValid: false,
        message: 'Нельзя складывать выходные продукты в разных единицах. Раздели их на совместимые группы.',
      );
    }
    if (outputDimensions.single == 'count' &&
        outputs.map((output) => _countKind(output.unit)).toSet().length != 1) {
      return const ProcessingOutputValidation(
        isValid: false,
        message: 'Выходные продукты имеют разные типы счёта (например, штуки и кусочки). Их нельзя складывать без отдельного правила пересчёта.',
      );
    }

    final outputDimension = outputDimensions.single;
    final sameDimension = inputDimension == outputDimension;
    final outputUnit = outputs.first.unit;
    final differentCountKinds = inputDimension == 'count' &&
        outputDimension == 'count' &&
        _countKind(inputUnit) != _countKind(outputUnit);
    final needsYieldRatio = !sameDimension || differentCountKinds;
    if (needsYieldRatio &&
        (maxTotalOutputPerInput == null ||
            !maxTotalOutputPerInput.isFinite ||
            maxTotalOutputPerInput <= 0)) {
      return const ProcessingOutputValidation(
        isValid: false,
        message: 'Единицы входа и выхода различаются. Сначала настрой явный коэффициент выхода для этой переработки.',
      );
    }

    final normalizedOutputs = outputs
        .map((output) => toBaseQuantity(output.quantity, output.unit))
        .toList();
    if (normalizedOutputs.any((value) => value == null)) {
      return const ProcessingOutputValidation(
        isValid: false,
        message: 'Не удалось пересчитать единицы измерения выходных продуктов.',
      );
    }
    final actualOutput = normalizedOutputs.fold<double>(
      0,
      (sum, value) => sum + value!,
    );
    final normalizedInput = toBaseQuantity(inputQuantity, inputUnit);
    if (normalizedInput == null) {
      return const ProcessingOutputValidation(
        isValid: false,
        message: 'Не удалось пересчитать единицы измерения исходного продукта.',
      );
    }
    final compatibleRatio = maxTotalOutputPerInput != null &&
            maxTotalOutputPerInput < 1
        ? maxTotalOutputPerInput
        : 1.0;
    final allowedOutput = needsYieldRatio
        ? inputQuantity * maxTotalOutputPerInput!
        : normalizedInput * compatibleRatio;
    if (actualOutput - allowedOutput > 0.000001) {
      return ProcessingOutputValidation(
        isValid: false,
        message: (needsYieldRatio || (maxTotalOutputPerInput != null && maxTotalOutputPerInput < 1))
            ? 'Общий выход (${_format(actualOutput)}) превышает настроенный предел (${_format(allowedOutput)} базовых единиц).'
            : 'Общий выход (${_format(actualOutput)}) превышает вход (${_format(normalizedInput)}) в базовых единицах.',
        normalizedInput: normalizedInput,
        normalizedOutput: actualOutput,
        allowedOutput: allowedOutput,
      );
    }
    return ProcessingOutputValidation(
      isValid: true,
      message: 'Баланс входа и выхода проверен.',
      normalizedInput: normalizedInput,
      normalizedOutput: actualOutput,
      allowedOutput: allowedOutput,
    );
  }

  static String _format(double value) =>
      value.toStringAsFixed(3).replaceFirst(RegExp(r'\.0+$'), '');
}

class ProcessingOutputQuantity {
  const ProcessingOutputQuantity({
    required this.name,
    required this.quantity,
    required this.unit,
  });

  final String name;
  final double quantity;
  final String unit;
}

class ProcessingOutputValidation {
  const ProcessingOutputValidation({
    required this.isValid,
    required this.message,
    this.normalizedInput,
    this.normalizedOutput,
    this.allowedOutput,
  });

  final bool isValid;
  final String message;
  final double? normalizedInput;
  final double? normalizedOutput;
  final double? allowedOutput;
}
