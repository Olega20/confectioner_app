import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../app_navigation.dart';
import '../features/moysklad/moysklad_api_client.dart';

enum _ApiConnectionState { checking, offline, apiUnavailable, connected }

class ApiConnectionIndicatorOverlay extends StatefulWidget {
  const ApiConnectionIndicatorOverlay({super.key, required this.child});

  final Widget child;

  @override
  State<ApiConnectionIndicatorOverlay> createState() =>
      _ApiConnectionIndicatorOverlayState();
}

class _ApiConnectionIndicatorOverlayState
    extends State<ApiConnectionIndicatorOverlay> {
  _ApiConnectionState _state = _ApiConnectionState.checking;
  Timer? _timer;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    _checkConnection();
    _timer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => _checkConnection(),
    );
  }

  Future<void> _checkConnection() async {
    if (_checking) return;
    _checking = true;
    try {
      var hasInternet = false;
      try {
        final addresses = await InternetAddress.lookup('example.com')
            .timeout(const Duration(seconds: 5));
        hasInternet = addresses.isNotEmpty;
      } on Object {
        hasInternet = false;
      }

      if (!hasInternet) {
        if (mounted) {
          setState(() => _state = _ApiConnectionState.offline);
        }
        return;
      }

      try {
        final api = MoySkladApiClient();
        if (!await api.isConfigured) {
          if (mounted) {
            setState(() => _state = _ApiConnectionState.apiUnavailable);
          }
          return;
        }
        await api.checkConnection().timeout(const Duration(seconds: 8));
        if (mounted) {
          setState(() => _state = _ApiConnectionState.connected);
        }
      } on Object {
        if (mounted) {
          setState(() => _state = _ApiConnectionState.apiUnavailable);
        }
      }
    } finally {
      _checking = false;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final (color, description) = switch (_state) {
      _ApiConnectionState.checking => (
          Colors.amber,
          'Проверяется соединение с МойСклад',
        ),
      _ApiConnectionState.offline => (
          Colors.red,
          'Нет подключения к интернету — автономная работа',
        ),
      _ApiConnectionState.apiUnavailable => (
          Colors.amber,
          'Интернет есть, но МойСклад API недоступен',
        ),
      _ApiConnectionState.connected => (
          Colors.green,
          'Связь с МойСклад API установлена',
        ),
    };
    final canPop = appNavigatorKey.currentState?.canPop() ?? false;
    final top = MediaQuery.paddingOf(context).top + 21;

    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        Positioned(
          left: canPop ? 56 : 2,
          top: top,
          child: IgnorePointer(
            child: Semantics(
              label: description,
              child: Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  color: color,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: Theme.of(context).colorScheme.surface,
                    width: 1.5,
                  ),
                  boxShadow: const [
                    BoxShadow(
                      color: Colors.black26,
                      blurRadius: 3,
                      offset: Offset(0, 1),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
