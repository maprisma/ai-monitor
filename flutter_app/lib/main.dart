import 'package:flutter/material.dart';

import 'app.dart';
import 'app_state.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final state = AppState()..init();
  runApp(AiMonitorApp(state: state, startUpdater: true));
}
