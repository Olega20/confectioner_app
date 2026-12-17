import 'package:material_ui/material_ui.dart';

final GlobalKey<NavigatorState> appNavigatorKey = GlobalKey<NavigatorState>();

typedef NotificationNavigationHandler = void Function(String? payload);

NotificationNavigationHandler? notificationNavigationHandler;
