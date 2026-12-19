import 'dart:convert';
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
    tempHome = createPrivateTempDirectory(prefix: 'aim-impact-ui-');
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
      'Covered task',
      'With tokens.',
      topic: 'Code',
      agent: 'Pi',
      durationMinutes: 15,
      inputTokens: 1000,
      outputTokens: 500,
      cacheReadTokens: 5000,
      cacheWriteTokens: 500,
      reasoningTokens: 200,
    );
    store.log(
      'Uncovered task',
      'No tokens.',
      topic: 'Docs',
      agent: 'Claude',
      durationMinutes: 10,
    );
    store.close();
  }

  testWidgets('Opt-in toggle gates card, Everyday hides it, Sources/Import/Apply/Rollback work', (tester) async {
    seedWorks();
    writeUiMode('developer', environment: env);

    final state = makeState();
    addTearDown(state.dispose);
    state.setTab(MonitorTab.stats);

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

    // Off by default even in Developer mode.
    expect(find.byKey(const ValueKey('stats-impact-card')), findsNothing);

    // Enable via Settings toggle.
    state.openSettings();
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('settings-impact-toggle')),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('settings-impact-toggle')));
    await tester.pumpAndSettle();
    expect(state.impactEstimatesOn, isTrue);

    // Stats card appears with coverage, separated water rows, and cache overlap caveat.
    state.setTab(MonitorTab.stats);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('stats-impact-card')), findsOneWidget);
    expect(find.text('Estimated from 1 of 2 tasks with reported tokens'), findsOneWidget);
    expect(find.text('Direct water (cooling)'), findsOneWidget);
    expect(find.text('Indirect water (power)'), findsOneWidget);
    expect(find.byKey(const ValueKey('stats-impact-cache-caveat')), findsOneWidget);

    // Open Sources & formula dialog -> verify static prompt button & open Import.
    await tester.tap(find.byKey(const ValueKey('stats-impact-sources-btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('impact-copy-prompt')), findsOneWidget);
    expect(find.textContaining('2026.12-default'), findsWidgets);

    await tester.tap(find.byKey(const ValueKey('impact-open-import')));
    await tester.pumpAndSettle();

    // Invalid JSON shows error and keeps Apply disabled.
    await tester.enterText(find.byKey(const ValueKey('impact-json-input')), '{bad');
    await tester.tap(find.byKey(const ValueKey('impact-preview-btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('impact-import-error')), findsOneWidget);

    // Valid updated JSON previews diff and applies cleanly.
    final customMap = defaultImpactFactorTable().toJson();
    customMap['version'] = '2026.12-custom';
    customMap['energy_wh_per_1k_tokens'] = {'low': 0.2, 'mid': 0.5, 'high': 1.5};
    await tester.enterText(
      find.byKey(const ValueKey('impact-json-input')),
      jsonEncode(customMap),
    );
    await tester.tap(find.byKey(const ValueKey('impact-preview-btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('impact-diff-preview')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('impact-diff-preview')),
        matching: find.textContaining('2026.12-custom'),
      ),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('impact-apply-btn')));
    await tester.pumpAndSettle();
    expect(state.impactFactors.version, '2026.12-custom');
    expect(state.impactFactorsCanRollback, isTrue);

    // Rollback inside Sources dialog restores default version.
    await tester.tap(find.byKey(const ValueKey('impact-rollback-btn')));
    await tester.pumpAndSettle();
    expect(state.impactFactors.version, '2026.12-default');

    // Close Sources dialog and verify Everyday mode hides the card.
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    state.setExperienceMode('everyday');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('stats-impact-card')), findsNothing);
  });

  testWidgets('Cache overlap caveat is hidden when no cache tokens are reported', (tester) async {
    final store = openStore(dataDir: dataDir, environment: env);
    store.log(
      'Plain task',
      'Only input/output tokens.',
      topic: 'Code',
      agent: 'Pi',
      durationMinutes: 10,
      inputTokens: 1000,
      outputTokens: 500,
    );
    store.close();
    writeUiMode('developer', environment: env);
    writeImpactEstimatesEnabled(true, environment: env);

    final state = makeState();
    addTearDown(state.dispose);
    state.setTab(MonitorTab.stats);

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

    expect(find.byKey(const ValueKey('stats-impact-card')), findsOneWidget);
    expect(find.byKey(const ValueKey('stats-impact-cache-caveat')), findsNothing);
  });
}
