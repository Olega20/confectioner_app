import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'production_workplace_repository.dart';
import 'production_workplace_sync_service.dart';

/// Retries durable remote-operation recovery whenever the app starts or
/// returns to the foreground. Failed operations remain in SQLite and are
/// retried on the next foreground cycle.
class ProductionRemoteRecoveryLifecycle with WidgetsBindingObserver {
  ProductionRemoteRecoveryLifecycle({
    ProductionWorkplaceSyncService? syncService,
    this.retryInterval = const Duration(minutes: 2),
  }) : _syncService = syncService ?? ProductionWorkplaceSyncService();

  final ProductionWorkplaceSyncService _syncService;
  final Duration retryInterval;
  Timer? _retryTimer;
  Future<void>? _recoveryInFlight;
  bool _started = false;

  void start() {
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    unawaited(recoverNow());
    _startRetryTimer();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_started) return;
    if (state == AppLifecycleState.resumed) {
      unawaited(recoverNow());
      _startRetryTimer();
    } else {
      _retryTimer?.cancel();
      _retryTimer = null;
    }
  }

  void _startRetryTimer() {
    _retryTimer?.cancel();
    _retryTimer = Timer.periodic(retryInterval, (_) {
      unawaited(recoverNow());
    });
  }

  Future<void> recoverNow() {
    final active = _recoveryInFlight;
    if (active != null) return active;
    final future = _runRecovery();
    _recoveryInFlight = future;
    return future.whenComplete(() {
      if (identical(_recoveryInFlight, future)) {
        _recoveryInFlight = null;
      }
    });
  }

  Future<void> _runRecovery() async {
    try {
      final resumed = await _syncService.resumePendingRemoteOperations();
      if (resumed > 0) {
        debugPrint('Recovered $resumed pending production operation(s).');
      }
    } catch (error, stackTrace) {
      // The durable journal is intentionally retained. A later foreground
      // cycle or timer tick will retry after connectivity/API recovery.
      debugPrint('Production recovery attempt failed: $error\\n$stackTrace');
    }
  }

  @visibleForTesting
  Future<void> disposeForTesting() async {
    _retryTimer?.cancel();
    _retryTimer = null;
    if (_started) WidgetsBinding.instance.removeObserver(this);
    _started = false;
    await _recoveryInFlight;
  }
}
