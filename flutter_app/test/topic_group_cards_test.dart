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
  late List<String> fakeCmd;

  setUp(() {
    tempHome = createPrivateTempDirectory(prefix: 'aim-group-cards-');
    env = {
      'HOME': tempHome.path,
      'XDG_CONFIG_HOME': p.join(tempHome.path, '.config'),
      'XDG_DATA_HOME': p.join(tempHome.path, '.local', 'share'),
      'PATH': p.join(tempHome.path, 'bin'),
    };
    dataDir = defaultDataDir(environment: env);
    fakeCmd = [p.join(tempHome.path, 'opt', 'bin', appMcpBinaryName)];
    Directory(p.join(tempHome.path, '.claude')).createSync();
  });

  tearDown(() {
    if (tempHome.existsSync()) tempHome.deleteSync(recursive: true);
  });

  Future<void> pumpAtSize(WidgetTester tester, Size size, AppState state) async {
    tester.view.physicalSize = size;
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
  }

  testWidgets('Today, History, and Stats collapse topic families into group cards', (tester) async {
    final middaySec = DateTime(2026, 12, 11, 14, 0).millisecondsSinceEpoch ~/ 1000;
    final seed = openStore(
      dataDir: dataDir,
      environment: env,
      clock: () => middaySec,
    );
    seed.log(
      'Fix sound layout',
      'Fixed dropdown width.',
      topic: 'Maprisma Settings',
      agent: 'Antigravity',
      durationMinutes: 10,
    );
    seed.log(
      'Build screenshot app',
      'Built Rust app.',
      topic: 'Maprisma Screenshot',
      agent: 'Antigravity',
      durationMinutes: 20,
    );
    seed.log(
      'Update kit widgets',
      'Updated shared widgets.',
      topic: 'Maprisma Kit',
      agent: 'Claude Code',
      durationMinutes: 15,
    );
    seed.log(
      'Solo research note',
      'Checked papers.',
      topic: 'Research',
      agent: 'Antigravity',
      durationMinutes: 5,
    );
    seed.close();

    final state = AppState(
      dataDir: dataDir,
      home: tempHome.path,
      environment: env,
      serverCommandOverride: fakeCmd,
      enableTimers: false,
      persistUiPrefs: false,
      clock: () => middaySec,
      i18n: AiMonitorI18n(languageSetting: 'en'),
    )..init();
    addTearDown(state.dispose);

    await pumpAtSize(tester, const Size(1100, 800), state);

    // 1. Today: Finished today collapses the 3 Maprisma tasks into one card; Research stays standalone.
    await tester.tap(find.text('Today'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('topic-group-header-maprisma')), findsOneWidget);
    expect(find.text('3 tasks'), findsOneWidget);
    expect(find.text('Solo research note'), findsOneWidget);
    // Child task titles are hidden while collapsed.
    expect(find.text('Fix sound layout'), findsNothing);

    // Tap header to expand and verify child cards appear.
    await tester.tap(find.byKey(const ValueKey('topic-group-header-maprisma')));
    await tester.pumpAndSettle();
    expect(find.text('Fix sound layout'), findsOneWidget);
    expect(find.text('Build screenshot app'), findsOneWidget);
    expect(find.text('Update kit widgets'), findsOneWidget);

    // 2. History: collapsed by default, expands into 2-column child cards; plain-text export stays flat.
    await tester.tap(find.text('History'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('topic-group-header-maprisma')), findsOneWidget);
    expect(find.text('Fix sound layout'), findsNothing);
    expect(find.text('Solo research note'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('topic-group-header-maprisma')));
    await tester.pumpAndSettle();
    expect(find.text('Fix sound layout'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Exports remain flat (every task listed individually).
    final plain = state.buildHistoryPlainText();
    expect(plain, contains('Fix sound layout'));
    expect(plain, contains('Build screenshot app'));
    expect(plain, contains('Update kit widgets'));

    // 3. Stats → By topic: collapses the 3 Maprisma topics into 1 expandable cluster row.
    await tester.tap(find.text('Stats'));
    await tester.pumpAndSettle();

    final statsCluster = find.byKey(const ValueKey('stats-topic-cluster-maprisma'));
    expect(statsCluster, findsOneWidget);
    expect(find.text('Maprisma Settings'), findsNothing);

    await tester.ensureVisible(statsCluster);
    await tester.tap(statsCluster);
    await tester.pumpAndSettle();
    expect(find.text('Maprisma Settings'), findsOneWidget);
    expect(find.text('Maprisma Screenshot'), findsOneWidget);
    expect(find.text('Maprisma Kit'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
