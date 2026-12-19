import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_ai_monitor/app.dart';
import 'package:maprisma_ai_monitor/app_state.dart';
import 'package:maprisma_ai_monitor/i18n.dart';
import 'package:maprisma_ai_monitor/pages/settings_page.dart';
import 'package:maprisma_ai_monitor/theme.dart';
import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';
import 'package:maprisma_core_kit/files.dart';
import 'package:maprisma_ui/skin.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tempHome;
  late Map<String, String> env;
  late String dataDir;

  setUp(() {
    tempHome = createPrivateTempDirectory(prefix: 'aim-skin-test-');
    env = {
      'HOME': tempHome.path,
      'XDG_CONFIG_HOME': p.join(tempHome.path, '.config'),
      'XDG_DATA_HOME': p.join(tempHome.path, '.local', 'share'),
      'PATH': p.join(tempHome.path, 'bin'),
    };
    dataDir = defaultDataDir(environment: env);
  });

  tearDown(() {
    if (tempHome.existsSync()) tempHome.deleteSync(recursive: true);
  });

  AppState makeState({bool persistUiPrefs = true}) => AppState(
    dataDir: dataDir,
    home: tempHome.path,
    environment: env,
    serverCommandOverride: [p.join(tempHome.path, 'opt', 'bin', appMcpBinaryName)],
    enableTimers: false,
    persistUiPrefs: persistUiPrefs,
    i18n: AiMonitorI18n(languageSetting: 'en'),
  )..init();

  test('normalizeAppSkin, resolveAppSkin, and buildDesktopTheme apply skins', () {
    expect(normalizeAppSkin(null), followSkin);
    expect(normalizeAppSkin(''), followSkin);
    expect(normalizeAppSkin('follow'), followSkin);
    expect(normalizeAppSkin('unknown'), 'native');
    expect(resolveAppSkin('follow', globalSkin: 'cozy'), 'cozy');
    expect(resolveAppSkin('terminal', globalSkin: 'cozy'), 'terminal');

    final winFile = File(p.join(env['XDG_CONFIG_HOME']!, 'maprisma', 'windows.json'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(jsonEncode({skinKey: 'disco'}));
    expect(winFile.existsSync(), isTrue);
    expect(resolveAppSkin('follow', env: env), 'disco');

    final nativeTheme = buildDesktopTheme(
      platformBrightness: Brightness.dark,
      look: const {},
      windowAlpha: 1.0,
      skin: 'native',
    );
    expect(nativeTheme.extension<AppSkin>(), isNull);

    final synthTheme = buildDesktopTheme(
      platformBrightness: Brightness.dark,
      look: const {},
      windowAlpha: 0.8,
      skin: 'synthwave',
    );
    expect(synthTheme.extension<AppSkin>()?.skin, 'synthwave');
    expect(synthTheme.scaffoldBackgroundColor.a, closeTo(0.8, 0.02));
  });

  test('AppState persists skin setting in ai-monitor.json', () {
    final state = makeState();
    expect(state.skinSetting, followSkin);

    state.setSkin('zen');
    expect(state.skinSetting, 'zen');
    state.dispose();

    final reloaded = makeState();
    expect(reloaded.skinSetting, 'zen');
    reloaded.setSkin('follow');
    expect(reloaded.skinSetting, followSkin);
    reloaded.dispose();
  });

  testWidgets('Settings › App skin row updates AppState and AiMonitorApp theme', (tester) async {
    final state = makeState(persistUiPrefs: false);
    await tester.pumpWidget(
      AiMonitorApp(
        state: state,
        followWindowStyle: false,
        followDesktopLook: false,
        enableWindowKeepers: false,
      ),
    );
    await tester.pumpAndSettle();

    state.openSettings();
    await tester.pumpAndSettle();

    final row = find.byKey(const ValueKey('settings-skin'));
    expect(row, findsOneWidget);
    final dropdown = find.descendant(
      of: row,
      matching: find.byType(DropdownButton<String>),
    );
    await tester.ensureVisible(dropdown);
    await tester.tap(dropdown);
    await tester.pumpAndSettle();

    for (final s in perAppSkins) {
      expect(find.text(skinLabel(s, state.i18n.tr)), findsWidgets);
    }

    await tester.tap(find.text(skinLabel('cozy', state.i18n.tr)).last);
    await tester.pumpAndSettle();
    expect(state.skinSetting, 'cozy');

    final page = tester.element(find.byType(MonitorSettingsPage));
    expect(AppSkin.of(page)?.skin, 'cozy');

    await tester.pumpWidget(const SizedBox.shrink());
    state.dispose();
  });
}
