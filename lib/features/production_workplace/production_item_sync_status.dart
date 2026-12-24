/// Typed representation of item sync states persisted in SQLite.
///
/// The storage values intentionally match the existing database strings so
/// this model can be introduced without a schema migration.
enum ProductionItemSyncStatus {
  local('local'),
  pending('pending'),
  pendingUpdate('pending_update'),
  pendingCheck('pending_check'),
  sending('sending'),
  checking('checking'),
  synced('synced'),
  notRequired('not_required'),
  error('error'),
  deleted('deleted'),
  remoteDeleted('remote_deleted'),
  remoteDeleteCheck('remote_delete_check'),
  remoteEditCheck('remote_edit_check'),
  unknown('');

  const ProductionItemSyncStatus(this.storageValue);

  final String storageValue;

  static ProductionItemSyncStatus fromStorage(Object? value) {
    final raw = value?.toString().trim();
    for (final status in values) {
      if (status != unknown && status.storageValue == raw) return status;
    }
    return unknown;
  }

  /// Legacy transient labels are no longer used for recovery or automatic
  /// replay. A request result is recorded immediately as synced or error.
  bool get isInFlight => false;

  bool get calendarOnly =>
      this == remoteDeleted || this == remoteDeleteCheck || this == remoteEditCheck;

  bool get needsSync =>
      this == local ||
      this == pending ||
      this == pendingUpdate ||
      this == pendingCheck ||
      this == sending ||
      this == checking ||
      this == error ||
      this == deleted;

  bool get isIncomplete => needsSync;

  bool get isTerminalFailure => this == error || this == deleted;

  /// States that should be surfaced as requiring user or background attention.
  bool get isActive =>
      this == local ||
      this == pending ||
      this == pendingUpdate ||
      this == pendingCheck ||
      this == sending ||
      this == checking ||
      this == error;

  /// Central transition policy for persisted item states.
  ///
  /// Unknown values are deliberately permissive so records remain recoverable.
  bool canTransitionTo(ProductionItemSyncStatus next) {
    if (this == next) return true;
    if (calendarOnly || next.calendarOnly) return false;
    if (this == unknown) return true;
    return switch (this) {
      local => true,
      pending => next != unknown,
      pendingUpdate => next != unknown,
      pendingCheck =>
        next == local ||
        next == pending ||
        next == checking ||
        next == sending ||
        next == synced ||
        next == error ||
        next == deleted,
      sending =>
        next == pending ||
        next == checking ||
        next == synced ||
        next == pendingCheck ||
        next == error ||
        next == deleted,
      checking =>
        next == pending ||
        next == synced ||
        next == pendingCheck ||
        next == error ||
        next == deleted,
      synced =>
        next == pendingUpdate ||
        next == pendingCheck ||
        next == checking ||
        next == local ||
        next == notRequired ||
        next == deleted,
      notRequired => next == local || next == pending || next == synced,
      error =>
        next == local ||
        next == pending ||
        next == pendingUpdate ||
        next == pendingCheck ||
        next == sending ||
        next == checking ||
        next == synced ||
        next == deleted ||
        next == notRequired,
      deleted => next == local || next == pending || next == pendingCheck,
      remoteDeleted || remoteDeleteCheck || remoteEditCheck => false,
      unknown => true,
    };
  }

  ProductionItemSyncStatus transitionTo(ProductionItemSyncStatus next) {
    if (!canTransitionTo(next)) {
      final currentValue = storageValue.isEmpty ? 'unknown' : storageValue;
      final nextValue = next.storageValue.isEmpty ? 'unknown' : next.storageValue;
      throw StateError(
        'Недопустимый переход статуса синхронизации: $currentValue -> $nextValue',
      );
    }
    return next;
  }
}
