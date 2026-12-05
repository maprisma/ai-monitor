import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_ai_monitor/theme.dart';
import 'package:maprisma_core_kit/desktop.dart' show chosenWindowStyle, resolvedWindowStyle, windowAlpha;
import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;

void main() {
  test('buildDesktopTheme respects COSMIC/KDE/Hyprland palettes and windowAlpha', () {
    final darkCosmicLook = <String, dynamic>{
      'colors': {
        'background': '#1b1b1f',
        'foreground': '#f2f2f5',
        'accent': '#4f8ef7',
        'green': '#50c878',
      },
      'fonts': {'ui': 'Inter', 'mono': 'JetBrains Mono'},
      'rounding': 10,
    };

    final solid = buildDesktopTheme(
      platformBrightness: Brightness.light,
      look: darkCosmicLook,
      windowAlpha: 1.0,
    );
    expect(solid.brightness, Brightness.dark);
    expect(solid.scaffoldBackgroundColor.a, closeTo(1.0, 0.01));

    final glassy = buildDesktopTheme(
      platformBrightness: Brightness.light,
      look: darkCosmicLook,
      windowAlpha: 0.6,
    );
    expect(glassy.scaffoldBackgroundColor.a, closeTo(0.6, 0.02));
    // Dialogs stay solid when window is see-through!
    expect(glassy.dialogTheme.backgroundColor?.a, closeTo(1.0, 0.01));
  });

  test('windows.json styles resolve Solid, Transparent, Glassy, and Follow (KDE/COSMIC theme_blur)', () {
    final tmp = createPrivateTempDirectory(prefix: 'aim-winstyle-test-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final env = {
      'HOME': tmp.path,
      'XDG_CONFIG_HOME': p.join(tmp.path, '.config'),
      'XDG_STATE_HOME': p.join(tmp.path, '.local', 'state'),
    };
    final winFile = File(p.join(tmp.path, '.config', 'maprisma', 'windows.json'))
      ..createSync(recursive: true);

    winFile.writeAsStringSync('{"style":"glassy"}\n');
    expect(chosenWindowStyle(env), 'glassy');
    expect(windowAlpha(resolvedWindowStyle(env)), closeTo(0.6, 0.001));

    winFile.writeAsStringSync('{"style":"transparent"}\n');
    expect(windowAlpha(resolvedWindowStyle(env)), closeTo(0.9, 0.001));

    // Follow on KDE/COSMIC (no omarchy state dir): theme_blur true -> glassy, false -> solid.
    winFile.writeAsStringSync('{"style":"follow","theme_blur":true}\n');
    expect(resolvedWindowStyle(env), 'glassy');

    winFile.writeAsStringSync('{"style":"follow","theme_blur":false}\n');
    expect(resolvedWindowStyle(env), 'solid');
  });
}
