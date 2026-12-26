import 'package:flutter/material.dart';
import 'package:maprisma_ui/errors.dart' show installMaprismaErrorHandlers;

import 'app.dart';
import 'app_state.dart';

void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  installMaprismaErrorHandlers(appId: 'maprisma-ai-monitor');
  final state = AppState()..init();
  if (args.contains('--tray')) {
    state.setWindowState(visible: false, focused: false);
  }
  runApp(AiMonitorApp(state: state, startUpdater: true));
}
