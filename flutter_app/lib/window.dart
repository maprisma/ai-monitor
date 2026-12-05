import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/files.dart';
import 'package:maprisma_ui/window.dart';
import 'package:path/path.dart' as p;

const String appId = 'com.maprisma.AiMonitor';
const String appDisplayName = 'Maprisma AI Monitor';

/// Native Linux window channel (`linux/runner/my_application.cc`).
abstract final class AppWindow {
  static final _channel = WindowChannel('maprisma-ai-monitor/window');

  static Future<void> hide() => _channel.hide();
  static Future<void> close() => _channel.close();
  static Future<void> resize(int width, int height) => _channel.resize(width, height);
  static Future<Object?> geometry() => _channel.geometry();
  static Future<void> title(String text) => _channel.title(text);
  static Future<void> titlebar(bool dark) => _channel.titlebar(dark);
}

/// App-specific UI preferences stored in `$XDG_CONFIG_HOME/maprisma/ai-monitor.json`
/// (separate from the plugin-shared `~/.config/ai-monitor/config.json`).
abstract final class AppUiPrefs {
  static String prefsPath([Map<String, String>? environment]) =>
      p.join(xdgConfigHome(environment ?? Platform.environment), 'maprisma', 'ai-monitor.json');

  static Map<String, Object?> read([Map<String, String>? environment]) {
    final path = prefsPath(environment);
    final raw = readRegularNoFollow(path, maxBytes: 64 * 1024, requireOwner: true);
    if (raw.isEmpty) return <String, Object?>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, Object?>.from(decoded);
    } on Object {
      // Fall back to empty defaults on damaged UI prefs.
    }
    return <String, Object?>{};
  }

  static void update(
    void Function(Map<String, Object?> prefs) mutate, [
    Map<String, String>? environment,
  ]) {
    final path = prefsPath(environment);
    final current = read(environment);
    mutate(current);
    try {
      atomicPrivateWrite(
        path,
        '${const JsonEncoder.withIndent('  ').convert(current)}\n',
      );
    } on Object {
      // Non-fatal UI pref write failure.
    }
  }
}
