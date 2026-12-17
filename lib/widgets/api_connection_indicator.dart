import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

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
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: IgnorePointer(
            child: Semantics(
              label: description,
              child: Container(
                height: 3,
                decoration: BoxDecoration(
                  color: color,
                  boxShadow: const [
                    BoxShadow(
                      color: Colors.black26,
                      blurRadius: 2,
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
