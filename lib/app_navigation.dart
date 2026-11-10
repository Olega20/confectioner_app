import 'package:flutter/material.dart';

final GlobalKey<NavigatorState> appNavigatorKey = GlobalKey<NavigatorState>();

typedef NotificationNavigationHandler = void Function(String? payload);

NotificationNavigationHandler? notificationNavigationHandler;
