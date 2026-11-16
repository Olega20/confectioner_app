import 'package:flutter_test/flutter_test.dart';
import 'package:confectioner_app/features/production_workplace/production_sync_error_catalog.dart';

void main() {
  test('classifies temporary failures as automatically retryable', () {
    final error = ProductionSyncError.classify('[SYNC_TEMPORARY_NETWORK] HTTP 503: service unavailable');
    expect(error.code, 'SYNC_TEMPORARY_NETWORK');
    expect(error.kind, ProductionSyncFailureKind.temporary);
    expect(error.canRetryAutomatically, isTrue);
  });

  test('classifies uncertain create results as manual verification', () {
    final error = ProductionSyncError.classify(
      '[SYNC_RESULT_REVIEW_REQUIRED] HTTP 503: Результат предыдущего запроса ещё не подтверждён. Повторное создание заблокировано.',
    );
    expect(error.code, 'SYNC_RESULT_REVIEW_REQUIRED');
    expect(error.kind, ProductionSyncFailureKind.verificationRequired);
    expect(error.canRetryAutomatically, isFalse);
  });

  test('classifies invalid configuration and payload as final', () {
    final error = ProductionSyncError.classify('[SYNC_VALIDATION] HTTP 400: invalid warehouse');
    expect(error.code, 'SYNC_VALIDATION');
    expect(error.kind, ProductionSyncFailureKind.permanent);
    expect(error.canRetryAutomatically, isFalse);
  });
}
