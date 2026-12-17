/// Stable, user-facing classifications for synchronization failures.
enum ProductionSyncFailureKind {
  temporary,
  verificationRequired,
  permanent,
}

class ProductionSyncError {
  const ProductionSyncError({
    required this.code,
    required this.title,
    required this.message,
    required this.kind,
    required this.stage,
  });

  final String code;
  final String title;
  final String message;
  final ProductionSyncFailureKind kind;
  final String stage;

  bool get canRetryAutomatically =>
      kind == ProductionSyncFailureKind.temporary;

  static ProductionSyncError classify(Object error, {String stage = 'sync'}) {
    final raw = error.toString();
    final lower = raw.toLowerCase();
    if (lower.contains('sync_result_review_required')) {
      return ProductionSyncError(
        code: 'SYNC_RESULT_REVIEW_REQUIRED',
        title: 'Нужно проверить результат',
        message: 'МойСклад мог принять запрос. Проверь документ и его состав перед повторной отправкой.',
        kind: ProductionSyncFailureKind.verificationRequired,
        stage: stage,
      );
    }
    if (lower.contains('sync_temporary_network')) {
      return ProductionSyncError(
        code: 'SYNC_TEMPORARY_NETWORK',
        title: 'Временная ошибка связи',
        message: 'Не удалось связаться с МойСклад. Можно повторить отправку позже.',
        kind: ProductionSyncFailureKind.temporary,
        stage: stage,
      );
    }
    if (lower.contains('sync_configuration')) {
      return ProductionSyncError(
        code: 'SYNC_CONFIGURATION',
        title: 'Проверь настройки',
        message: 'Проверь доступ к МойСклад, организацию и настройки склада.',
        kind: ProductionSyncFailureKind.permanent,
        stage: stage,
      );
    }
    if (lower.contains('sync_validation')) {
      return ProductionSyncError(
        code: 'SYNC_VALIDATION',
        title: 'Нужна проверка данных',
        message: 'Документ не отправлен. Проверь состав, склад и настройки позиции.',
        kind: ProductionSyncFailureKind.permanent,
        stage: stage,
      );
    }
    if (lower.contains('socket') ||
        lower.contains('timeout') ||
        lower.contains('timed out') ||
        lower.contains('429') ||
        lower.contains('503') ||
        lower.contains('502') ||
        lower.contains('500')) {
      return ProductionSyncError(
        code: 'SYNC_TEMPORARY_NETWORK',
        title: 'Временная ошибка связи',
        message: 'Не удалось связаться с МойСклад. Можно повторить отправку позже.',
        kind: ProductionSyncFailureKind.temporary,
        stage: stage,
      );
    }
    if (lower.contains('результат предыдущего') ||
        lower.contains('повторное создание заблокировано') ||
        lower.contains('не подтвердил') ||
        lower.contains('не подтверждён') ||
        lower.contains('pending_check') ||
        lower.contains('externalcode')) {
      return ProductionSyncError(
        code: 'SYNC_RESULT_REVIEW_REQUIRED',
        title: 'Нужно проверить результат',
        message: 'МойСклад мог принять запрос. Проверь документ и его состав перед повторной отправкой.',
        kind: ProductionSyncFailureKind.verificationRequired,
        stage: stage,
      );
    }
    if (lower.contains('401') ||
        lower.contains('403') ||
        lower.contains('токен') ||
        lower.contains('склад') ||
        lower.contains('организац') ||
        lower.contains('не настроен')) {
      return ProductionSyncError(
        code: 'SYNC_CONFIGURATION',
        title: 'Проверь настройки',
        message: 'Проверь доступ к МойСклад, организацию и настройки склада.',
        kind: ProductionSyncFailureKind.permanent,
        stage: stage,
      );
    }
    return ProductionSyncError(
      code: 'SYNC_VALIDATION',
      title: 'Нужна проверка данных',
      message: 'Документ не отправлен. Проверь состав, склад и настройки позиции.',
      kind: ProductionSyncFailureKind.permanent,
      stage: stage,
    );
  }

  Map<String, Object?> toDiagnosticMap({String? technicalDetails}) {
    final result = <String, Object?>{
      'code': code,
      'title': title,
      'message': message,
      'kind': kind.name,
      'stage': stage,
    };
    if (technicalDetails != null) {
      result['technical_details'] = technicalDetails;
    }
    return result;
  }
}
