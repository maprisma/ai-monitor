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
    tempHome = createPrivateTempDirectory(prefix: 'aim-nav-ui-');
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

  testWidgets('Narrow header switches to two-row nav with zero overflow; wide uses single row', (tester) async {
    final state = makeState();
    addTearDown(state.dispose);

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
    expect(find.byKey(const ValueKey('narrow-nav-row')), findsOneWidget);
    expect(find.text('Analyze'), findsOneWidget);

    tester.view.physicalSize = const Size(1024, 760);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('narrow-nav-row')), findsNothing);
  });

  test('Last tab persists and restores only after onboarding', () {
    // Fresh install with no connected agents or history -> opens on Map.
    final fresh = makeState(persistUiPrefs: true);
    expect(fresh.tab, MonitorTab.map);
    fresh.setTab(MonitorTab.history);
    fresh.dispose();

    final stillFresh = makeState(persistUiPrefs: true);
    expect(stillFresh.tab, MonitorTab.map);
    stillFresh.dispose();

    // Once at least one task exists, last tab is restored.
    final seed = openStore(dataDir: dataDir, environment: env);
    seed.log('Onboarded task', 'Done.', topic: 'General', durationMinutes: 5);
    seed.close();

    final onboarded = makeState(persistUiPrefs: true);
    expect(onboarded.tab, MonitorTab.history);
    onboarded.dispose();
  });

  testWidgets('Settings anchors jump cleanly and Topics search filters case-insensitively', (tester) async {
    final seed = openStore(dataDir: dataDir, environment: env);
    seed.log('Alpha work', 'Done.', topic: 'Travel Plans', durationMinutes: 5);
    seed.log('Beta work', 'Done.', topic: 'Home Finance', durationMinutes: 5);
    seed.close();

    final state = makeState();
    addTearDown(state.dispose);
    state.openSettings();

    tester.view.physicalSize = const Size(1024, 760);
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

    expect(find.byKey(const ValueKey('settings-anchor-general')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-anchor-privacy')), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-anchor-topics')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('settings-anchor-topics')));
    await tester.pumpAndSettle();

    final search = find.byKey(const ValueKey('settings-topics-search'));
    await tester.scrollUntilVisible(
      search,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    await tester.enterText(search, 'travel');
    await tester.pumpAndSettle();
    expect(find.text('Travel Plans'), findsOneWidget);
    expect(find.text('Home Finance'), findsNothing);

    await tester.enterText(search, 'zzzzz');
    await tester.pumpAndSettle();
    expect(find.text('No topics match your filter.'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('settings-topics-search-clear')));
    await tester.pumpAndSettle();
    expect(find.text('Travel Plans'), findsOneWidget);
    expect(find.text('Home Finance'), findsOneWidget);
  });

  testWidgets('Map agent cards show token source badges from sessionImportAgentIds', (tester) async {
    final state = makeState();
    addTearDown(state.dispose);

    tester.view.physicalSize = const Size(1024, 760);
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

    state.selectAgent('pi');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('agent-token-source-pi')), findsOneWidget);
    expect(find.text('MCP + Session logs'), findsOneWidget);

    state.selectAgent('claude');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('agent-token-source-claude')), findsOneWidget);
    expect(find.text('MCP + Session logs'), findsOneWidget);

    state.selectAgent('agy');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('agent-token-source-agy')), findsOneWidget);
    expect(find.text('MCP only'), findsOneWidget);
  });

  testWidgets('Start page (Map) highlights receiving data (open or recent), excludes manual notes, and shows past data dot', (tester) async {
    final state = makeState();
    addTearDown(state.dispose);

    tester.view.physicalSize = const Size(1024, 760);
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

    // Idle state: no banner or active hub status line.
    expect(find.byKey(const ValueKey('map-active-banner')), findsNothing);
    expect(find.byKey(const ValueKey('map-hub-active')), findsNothing);

    // Manual Quick Note alone does NOT trigger receiving-data indicator.
    final seed = openStore(dataDir: dataDir, environment: env);
    seed.log(
      'Manual browser chat',
      'Quick note.',
      topic: 'Notes',
      agent: 'Claude Web',
      client: manualEntryClient,
    );
    seed.close();
    state.refreshAll();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('map-active-banner')), findsNothing);
    expect(find.byKey(const ValueKey('map-hub-active')), findsNothing);

    // One-shot recent log from Pi (no open task) triggers receiving indicator.
    final seed2 = openStore(dataDir: dataDir, environment: env);
    seed2.log('Sync project stats', 'Logged once.', topic: 'Ops', agent: 'Pi', durationMinutes: 2);
    seed2.close();
    state.refreshAll();
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('map-active-banner')), findsOneWidget);
    expect(find.text('Sync project stats'), findsOneWidget);
    expect(find.text('1 receiving'), findsOneWidget);
    expect(find.byKey(const ValueKey('map-node-active-dot-pi')), findsOneWidget);

    state.selectAgent('pi');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('agent-detail-active-pi')), findsOneWidget);

    // Add an open task for Claude Code (2 receiving) and an older task (2h ago) for Antigravity.
    final oldClock = (DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000) - 7200;
    final seed3 = openStore(dataDir: dataDir, environment: env);
    seed3.start('Build live indicator', agent: 'Claude Code', topic: 'UI');
    seed3.close();
    final seedOld = openStore(dataDir: dataDir, environment: env, clock: () => oldClock);
    seedOld.log('Older agy run', 'Done 2h ago.', topic: 'Old', agent: 'Antigravity', durationMinutes: 5);
    seedOld.close();
    state.refreshAll();
    await tester.pumpAndSettle();

    expect(find.text('2 receiving'), findsOneWidget);
    expect(find.byKey(const ValueKey('map-node-active-dot-claude')), findsOneWidget);
    expect(find.byKey(const ValueKey('map-node-active-dot-agy')), findsNothing);
    expect(find.byKey(const ValueKey('map-node-data-dot-agy')), findsOneWidget);

    state.selectAgent('agy');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('agent-detail-last-data-agy')), findsOneWidget);

    // Clicking "View in Today" navigates to Today tab.
    await tester.tap(find.byKey(const ValueKey('map-active-open-today')));
    await tester.pumpAndSettle();
    expect(state.tab, MonitorTab.today);
  });
}
