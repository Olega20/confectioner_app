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

  bool get isInFlight =>
      this == pendingCheck || this == sending || this == checking;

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
}
