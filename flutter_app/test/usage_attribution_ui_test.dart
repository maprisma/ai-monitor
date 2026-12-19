import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_ai_monitor/app.dart';
import 'package:maprisma_ai_monitor/app_state.dart';
import 'package:maprisma_ai_monitor/i18n.dart';
import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';
import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tempHome;
  late Map<String, String> env;
  late String dataDir;

  setUp(() {
    tempHome = createPrivateTempDirectory(prefix: 'aim-attr-ui-');
    env = {
      'HOME': tempHome.path,
      'XDG_CONFIG_HOME': p.join(tempHome.path, '.config'),
      'XDG_DATA_HOME': p.join(tempHome.path, '.local', 'share'),
      'PATH': '',
    };
    dataDir = defaultDataDir(environment: env);
  });

  tearDown(() {
    if (tempHome.existsSync()) tempHome.deleteSync(recursive: true);
  });

  AppState makeState() => AppState(
    dataDir: dataDir,
    home: tempHome.path,
    environment: env,
    serverCommandOverride: [p.join(tempHome.path, 'fake-mcp')],
    enableTimers: false,
    persistUiPrefs: false,
    i18n: AiMonitorI18n(languageSetting: 'en'),
  )..init();

  void seedWorks() {
    final store = openStore(dataDir: dataDir, environment: env);
    store.log(
      'Attributed task',
      'Full breakdown recorded.',
      topic: 'Core',
      agent: 'Pi',
      durationMinutes: 20,
      inputTokens: 1200,
      outputTokens: 300,
      cacheReadTokens: 8400,
      cacheWriteTokens: 500,
      reasoningTokens: 250,
      costUsd: 0.08,
    );
    store.log(
      'Plain task',
      'No token info reported.',
      topic: 'Docs',
      agent: 'Claude',
      durationMinutes: 10,
    );
    store.close();
  }

  testWidgets('Developer mode shows cache/reasoning in WorkCard and coverage in Stats; Everyday hides them', (tester) async {
    seedWorks();
    writeUiMode('developer', environment: env);

    final state = makeState();
    addTearDown(state.dispose);
    state.setTab(MonitorTab.today);

    tester.view.physicalSize = const Size(1100, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      AiMonitorApp(
        state: state,
        followWindowStyle: false,
        followDesktopLook: false,
        enableWindowKeepers: false,
      ),
    );
    await tester.pumpAndSettle();

    // Expand the attributed card in Developer mode.
    await tester.tap(find.text('Attributed task'));
    await tester.pumpAndSettle();

    expect(find.textContaining('8.4k cache read'), findsOneWidget);
    expect(find.textContaining('500 cache write'), findsOneWidget);
    expect(find.textContaining('250 reasoning'), findsOneWidget);

    // Stats page in Developer mode shows Tokens KPI card with coverage & exact tooltip.
    state.setTab(MonitorTab.stats);
    await tester.pumpAndSettle();

    final kpiFinder = find.byKey(const ValueKey('stats-kpi-tokens'));
    expect(kpiFinder, findsOneWidget);
    expect(find.text('Reported on 1 of 2 tasks'), findsOneWidget);
    final tooltip = tester.widget<Tooltip>(
      find.descendant(of: kpiFinder, matching: find.byType(Tooltip)),
    );
    expect(tooltip.message, contains('Cache: 8400 read / 500 write'));
    expect(tooltip.message, contains('Reasoning: 250'));
    expect(tooltip.message, contains('Reported on 1 of 2 tasks'));

    // Switch to Everyday mode -> Tokens KPI card disappears and WorkCard hides breakdown.
    state.setExperienceMode('everyday');
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('stats-kpi-tokens')), findsNothing);

    state.setTab(MonitorTab.today);
    await tester.pumpAndSettle();
    expect(find.textContaining('cache read'), findsNothing);
    expect(find.textContaining('reasoning'), findsNothing);
  });
}
