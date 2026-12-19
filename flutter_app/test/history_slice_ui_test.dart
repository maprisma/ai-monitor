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
    tempHome = createPrivateTempDirectory(prefix: 'aim-hist-ui-');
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

  String fmtLocalDay(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  testWidgets('Load more pagination loads past 100 entries and clears truncation banner', (tester) async {
    final now = DateTime.now();
    final baseSec = now.toUtc().millisecondsSinceEpoch ~/ 1000;
    final store = openStore(
      dataDir: dataDir,
      environment: env,
      clock: () => baseSec,
    );
    for (var i = 0; i < 105; i++) {
      store.log('Paginated task $i', 'Done.', topic: 'Batch', agent: 'Pi', durationMinutes: 1);
    }
    store.close();

    final state = makeState();
    addTearDown(state.dispose);
    state.setTab(MonitorTab.history);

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

    expect(state.historyShownCount, 100);
    expect(state.historyTotalCount, 105);
    expect(state.historyHasMore, isTrue);
    expect(find.byKey(const ValueKey('history-truncated-banner')), findsOneWidget);
    expect(find.byKey(const ValueKey('history-load-more-top')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('history-load-more-top')));
    await tester.pumpAndSettle();

    expect(state.historyShownCount, 105);
    expect(state.historyHasMore, isFalse);
    expect(find.byKey(const ValueKey('history-truncated-banner')), findsNothing);
    expect(find.byKey(const ValueKey('history-load-more')), findsNothing);
  });

  testWidgets('Exact-day chip filters History and clearing restores rolling window', (tester) async {
    final now = DateTime.now();
    final yesterday = DateTime(now.year, now.month, now.day - 1, 14, 0);
    final today = DateTime(now.year, now.month, now.day, 10, 0);
    final yesterdayDay = fmtLocalDay(yesterday);
    final store = openStore(dataDir: dataDir, environment: env);
    store.log(
      'Yesterday task',
      'Done.',
      topic: 'Alpha',
      agent: 'Pi',
      durationMinutes: 15,
      endedAt: yesterday.toUtc().toIso8601String(),
    );
    store.log(
      'Today task',
      'Done.',
      topic: 'Beta',
      agent: 'Claude',
      durationMinutes: 20,
      endedAt: today.toUtc().toIso8601String(),
    );
    store.close();

    final state = makeState();
    addTearDown(state.dispose);
    state.setHistoryFilters(day: yesterdayDay);
    state.setTab(MonitorTab.history);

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

    expect(find.byKey(const ValueKey('history-day-chip')), findsOneWidget);
    expect(find.text('Yesterday task'), findsOneWidget);
    expect(find.text('Today task'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('history-day-clear')));
    await tester.pumpAndSettle();

    expect(state.historyDay, isNull);
    expect(find.byKey(const ValueKey('history-day-picker')), findsOneWidget);
    expect(find.text('Yesterday task'), findsOneWidget);
    expect(find.text('Today task'), findsOneWidget);
  });

  testWidgets('Stats daily bar click drills down into exact day in History', (tester) async {
    final now = DateTime.now();
    final target = DateTime(now.year, now.month, now.day - 2, 12, 0);
    final targetDay = fmtLocalDay(target);
    final store = openStore(dataDir: dataDir, environment: env);
    store.log(
      'Drilldown task',
      'Done.',
      topic: 'Research',
      agent: 'Pi',
      durationMinutes: 30,
      endedAt: target.toUtc().toIso8601String(),
    );
    store.log(
      'Other day task',
      'Done.',
      topic: 'Other',
      agent: 'Claude',
      durationMinutes: 10,
      endedAt: DateTime(now.year, now.month, now.day, 10, 0).toUtc().toIso8601String(),
    );
    store.close();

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

    final bar = find.byKey(ValueKey('stats-day-bar-$targetDay'));
    expect(bar, findsOneWidget);
    await tester.tap(bar);
    await tester.pumpAndSettle();

    expect(state.tab, MonitorTab.history);
    expect(state.historyDay, targetDay);
    expect(find.byKey(const ValueKey('history-day-chip')), findsOneWidget);
    expect(find.text('Drilldown task'), findsOneWidget);
    expect(find.text('Other day task'), findsNothing);
  });

  testWidgets('Task spans timeline shows ticks, overlap badge, and expands collapsed cluster on tap', (tester) async {
    final now = DateTime.now();
    final dayDt = DateTime(now.year, now.month, now.day - 1);
    final dayStr = fmtLocalDay(dayDt);
    final store = openStore(dataDir: dataDir, environment: env);
    final w1 = store.log(
      'Cluster task 1',
      'First.',
      topic: 'OverlapTopic',
      agent: 'Pi',
      durationMinutes: 120,
      endedAt: DateTime(dayDt.year, dayDt.month, dayDt.day, 14, 0).toUtc().toIso8601String(),
    );
    store.log(
      'Cluster task 2',
      'Second.',
      topic: 'OverlapTopic',
      agent: 'Claude',
      durationMinutes: 120,
      endedAt: DateTime(dayDt.year, dayDt.month, dayDt.day, 14, 0).toUtc().toIso8601String(),
    );
    store.log(
      'Cluster task 3',
      'Third.',
      topic: 'OverlapTopic',
      agent: 'Gemini',
      durationMinutes: 120,
      endedAt: DateTime(dayDt.year, dayDt.month, dayDt.day, 14, 0).toUtc().toIso8601String(),
    );
    store.close();

    final state = makeState();
    addTearDown(state.dispose);
    state.setTab(MonitorTab.history);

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

    expect(find.byKey(ValueKey('timeline-axis-$dayStr')), findsOneWidget);
    expect(find.text('00:00'), findsOneWidget);
    expect(find.text('12:00'), findsOneWidget);
    expect(find.text('24:00'), findsOneWidget);
    expect(find.byKey(ValueKey('timeline-overlap-$dayStr')), findsOneWidget);
    expect(find.text('+1 overlap'), findsOneWidget);

    // Cluster starts collapsed -> task card not visible yet.
    expect(find.byKey(ValueKey('hist-${w1['id']}')), findsNothing);

    // Tap timeline block -> opens overlap chooser for the 3 overlapping spans.
    await tester.tap(find.byKey(ValueKey('timeline-block-$dayStr-${w1['id']}')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('timeline-overlap-chooser')), findsOneWidget);
    await tester.tap(find.byKey(ValueKey('timeline-choice-${w1['id']}')));
    await tester.pumpAndSettle();

    expect(find.byKey(ValueKey('hist-${w1['id']}')), findsOneWidget);
  });

  testWidgets('Stats drill-down clears stale History search and carries over Stats group', (tester) async {
    final now = DateTime.now();
    final target = DateTime(now.year, now.month, now.day - 1, 11, 0);
    final targetDay = fmtLocalDay(target);
    final store = openStore(dataDir: dataDir, environment: env);
    store.log(
      'Coding task',
      'Done.',
      topic: 'Website',
      agent: 'Pi',
      durationMinutes: 15,
      endedAt: target.toUtc().toIso8601String(),
    );
    store.log(
      'Mail task',
      'Done.',
      topic: 'Email',
      agent: 'Claude',
      durationMinutes: 10,
      endedAt: target.toUtc().toIso8601String(),
    );
    store.close();

    final state = makeState();
    addTearDown(state.dispose);
    state.setHistoryFilters(query: 'nonexistent-search');
    state.setStatsGroup('coding');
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

    await tester.tap(find.byKey(ValueKey('stats-day-bar-$targetDay')));
    await tester.pumpAndSettle();

    expect(state.historyQuery, isEmpty);
    expect(state.historyGroup, 'coding');
    expect(find.text('Coding task'), findsOneWidget);
    expect(find.text('Mail task'), findsNothing);
  });
}
