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
    tempHome = createPrivateTempDirectory(prefix: 'aim-stats-metric-');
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

  AppState makeState({bool persistUiPrefs = false}) => AppState(
    dataDir: dataDir,
    home: tempHome.path,
    environment: env,
    serverCommandOverride: [p.join(tempHome.path, 'fake-mcp')],
    enableTimers: false,
    persistUiPrefs: persistUiPrefs,
    i18n: AiMonitorI18n(languageSetting: 'en'),
  )..init();

  String fmtLocalDay(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  testWidgets('Developer Stats metric selector switches Time/Tokens/Cost, supports group coloring, drills down to History, and persists', (tester) async {
    writeUiMode('developer', environment: env);
    final now = DateTime.now();
    final target = DateTime(now.year, now.month, now.day - 1, 13, 0);
    final targetDay = fmtLocalDay(target);

    final store = openStore(dataDir: dataDir, environment: env);
    store.log(
      'Token task',
      'Logged tokens and cost.',
      topic: 'Website',
      agent: 'Pi',
      durationMinutes: 25,
      inputTokens: 2000,
      outputTokens: 500,
      costUsd: 0.12,
      endedAt: target.toUtc().toIso8601String(),
    );
    store.close();

    final state = makeState(persistUiPrefs: true);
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

    expect(find.byKey(const ValueKey('stats-metric-toggle')), findsOneWidget);
    expect(find.text('Daily activity'), findsOneWidget);

    // Switch to Tokens and toggle group coloring.
    await tester.tap(find.descendant(
      of: find.byKey(const ValueKey('stats-metric-toggle')),
      matching: find.text('Tokens'),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Daily reported tokens'), findsOneWidget);
    expect(state.statsMetric, 'tokens');

    await tester.tap(find.descendant(
      of: find.byKey(const ValueKey('stats-colour-toggle')),
      matching: find.text('Colour by group'),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Switch to Cost and click bar to drill down into History.
    await tester.tap(find.descendant(
      of: find.byKey(const ValueKey('stats-metric-toggle')),
      matching: find.text('Cost'),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Daily reported cost'), findsOneWidget);

    final bar = find.byKey(ValueKey('stats-day-bar-$targetDay'));
    expect(bar, findsOneWidget);
    await tester.tap(bar);
    await tester.pumpAndSettle();
    expect(state.tab, MonitorTab.history);
    expect(state.historyDay, targetDay);
    expect(find.text('Token task'), findsOneWidget);

    // Persisted across restart.
    final reopened = makeState(persistUiPrefs: true);
    addTearDown(reopened.dispose);
    expect(reopened.statsMetric, 'cost');
  });

  testWidgets('Empty tokens/cost shows muted state, Everyday hides selector, narrow layout has zero overflow', (tester) async {
    writeUiMode('developer', environment: env);
    final store = openStore(dataDir: dataDir, environment: env);
    store.log('Time only', 'No tokens or cost.', topic: 'Docs', agent: 'Pi', durationMinutes: 15);
    store.close();

    final state = makeState();
    addTearDown(state.dispose);
    state.setTab(MonitorTab.stats);
    state.setStatsMetric('tokens');

    tester.view.physicalSize = const Size(480, 800);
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
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('stats-metric-empty')), findsOneWidget);
    expect(find.text('No tokens reported in this period.'), findsOneWidget);

    state.setStatsMetric('cost');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('No cost reported in this period.'), findsOneWidget);

    // Everyday mode hides metric toggle and forces Time chart.
    state.setExperienceMode('everyday');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('stats-metric-toggle')), findsNothing);
    expect(find.text('Daily activity'), findsOneWidget);
  });
}
