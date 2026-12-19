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
    tempHome = createPrivateTempDirectory(prefix: 'aim-jslice-ui-');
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

  Future<void> pumpApp(WidgetTester tester, AppState state) async {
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
  }

  testWidgets('Finished card overflow menu edits and deletes a single entry', (tester) async {
    final seed = openStore(dataDir: dataDir, environment: env);
    final w1 = seed.log(
      'First entry',
      'Initial summary.',
      topic: 'Notes',
      agent: 'Claude Code',
      durationMinutes: 10,
    );
    final w2 = seed.log(
      'Second entry',
      'Keep this one.',
      topic: 'Docs',
      agent: 'Pi',
      durationMinutes: 5,
    );
    seed.close();

    final state = makeState();
    addTearDown(state.dispose);
    await pumpApp(tester, state);
    state.setTab(MonitorTab.today);
    await tester.pumpAndSettle();

    // Edit w1
    await tester.tap(find.byKey(ValueKey('work-menu-${w1['id']}')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('work-edit-${w1['id']}')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('work-edit-dialog')), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('work-edit-title')),
      'Renamed entry',
    );
    await tester.enterText(
      find.byKey(const ValueKey('work-edit-summary')),
      'Updated summary text.',
    );
    await tester.tap(find.byKey(const ValueKey('work-edit-save')));
    await tester.pumpAndSettle();

    expect(find.text('Renamed entry'), findsOneWidget);
    expect(find.text('First entry'), findsNothing);

    final checkStore = openStore(dataDir: dataDir, environment: env);
    expect(checkStore.get(w1['id'])!['title'], 'Renamed entry');
    expect(checkStore.get(w1['id'])!['summary'], 'Updated summary text.');
    checkStore.close();

    // Delete w1; w2 remains intact.
    await tester.tap(find.byKey(ValueKey('work-menu-${w1['id']}')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('work-delete-${w1['id']}')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('work-delete-dialog')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('work-delete-confirm')));
    await tester.pumpAndSettle();

    expect(find.text('Renamed entry'), findsNothing);
    expect(find.text('Second entry'), findsOneWidget);

    final afterStore = openStore(dataDir: dataDir, environment: env);
    expect(afterStore.get(w1['id']), isNull);
    expect(afterStore.get(w2['id']), isNotNull);
    afterStore.close();
  });

  testWidgets('Expanded finished card shows timestamps in both modes and tokens/cost in Developer mode', (tester) async {
    final seed = openStore(dataDir: dataDir, environment: env);
    final w = seed.log(
      'Timestamped task',
      'Checked formatting.',
      topic: 'Polish',
      agent: 'Pi',
      durationMinutes: 12,
      inputTokens: 1200,
      outputTokens: 300,
      costUsd: 0.05,
    );
    seed.close();

    final state = makeState();
    addTearDown(state.dispose);
    await pumpApp(tester, state);
    state.setTab(MonitorTab.today);
    await tester.pumpAndSettle();

    // Expand card in Everyday mode: shows time range, hides tokens/cost.
    await tester.tap(find.text('Timestamped task'));
    await tester.pumpAndSettle();
    final metaFinder = find.byKey(ValueKey('work-expanded-meta-${w['id']}'));
    expect(metaFinder, findsOneWidget);
    final everydayMeta = tester.widget<Text>(metaFinder).data!;
    expect(everydayMeta, contains('–'));
    expect(everydayMeta, isNot(contains('in /')));
    expect(everydayMeta, isNot(contains(r'$0.05')));

    // Switch to Developer mode: tokens/cost appear on the expanded metadata row.
    state.setExperienceMode('developer');
    await tester.pumpAndSettle();
    final devMeta = tester.widget<Text>(metaFinder).data!;
    expect(devMeta, contains('1.2k in / 300 out'));
    expect(devMeta, contains(r'$0.05'));
  });

  testWidgets('Quick Note validates minutes, offers unmuted topic chips, rejects future/out-of-retention, tags client', (tester) async {
    writeRetentionDays(30, environment: env);
    writeMutedTopic('Private', mute: true, environment: env);
    final seed = openStore(dataDir: dataDir, environment: env);
    seed.log('Existing work', 'Done.', topic: 'Travel', durationMinutes: 5);
    seed.close();

    final state = makeState();
    addTearDown(state.dispose);
    await pumpApp(tester, state);

    // State-level backdate validation: future and out-of-retention rejected.
    expect(
      state.logQuickNote(
        title: 'Future note',
        endedAt: DateTime.now().add(const Duration(hours: 2)),
      ),
      isNotNull,
    );
    expect(
      state.logQuickNote(
        title: 'Too old note',
        endedAt: DateTime.now().subtract(const Duration(days: 45)),
      ),
      isNotNull,
    );

    // Open Quick Note dialog from shell header.
    await tester.tap(find.byKey(const ValueKey('shell-quick-note-btn')));
    await tester.pumpAndSettle();

    // Recent unmuted topic chip appears; muted topic does not.
    expect(find.byKey(const ValueKey('quick-note-topic-chip-Travel')), findsOneWidget);
    expect(find.byKey(const ValueKey('quick-note-topic-chip-Private')), findsNothing);

    await tester.enterText(find.byKey(const ValueKey('quick-note-title')), 'Validated note');
    await tester.enterText(find.byKey(const ValueKey('quick-note-minutes')), 'abc');
    await tester.tap(find.byKey(const ValueKey('quick-note-save')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('quick-note-error')), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('quick-note-minutes')), '-2');
    await tester.tap(find.byKey(const ValueKey('quick-note-save')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('quick-note-error')), findsOneWidget);

    // Fix minutes and pick Travel topic chip -> saves with manualEntryClient.
    await tester.tap(find.byKey(const ValueKey('quick-note-topic-chip-Travel')));
    await tester.enterText(find.byKey(const ValueKey('quick-note-minutes')), '8');
    await tester.tap(find.byKey(const ValueKey('quick-note-save')));
    await tester.pumpAndSettle();

    final verifyStore = openStore(dataDir: dataDir, environment: env);
    final matches = verifyStore.list(query: 'Validated note');
    expect(matches.length, 1);
    expect(matches.first['topic'], 'Travel');
    expect(matches.first['client'], manualEntryClient);
    expect(matches.first['active_seconds'], 8 * 60);
    verifyStore.close();
  });
}
