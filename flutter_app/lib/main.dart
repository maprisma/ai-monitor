import 'package:flutter/material.dart';
import 'package:maprisma_ui/errors.dart' show installMaprismaErrorHandlers;

import 'app.dart';
import 'app_state.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  installMaprismaErrorHandlers(appId: 'maprisma-ai-monitor');
  final state = AppState()..init();
  runApp(AiMonitorApp(state: state, startUpdater: true));
}
