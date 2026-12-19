import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_ai_monitor/app.dart';
import 'package:maprisma_ai_monitor/app_state.dart';
import 'package:maprisma_ai_monitor/i18n.dart';
import 'package:maprisma_ai_monitor/translations_generated.dart';
import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';
import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tempHome;
  late Map<String, String> env;
  late String dataDir;

  setUp(() {
    tempHome = createPrivateTempDirectory(prefix: 'aim-qw-ui-');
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

  testWidgets('Everyday Markdown omits usage; Developer includes it', (tester) async {
    final seed = openStore(dataDir: dataDir, environment: env);
    seed.log(
      'Export test task',
      'Finished export check.',
      topic: 'Docs',
      agent: 'Claude Code',
      durationMinutes: 5,
      inputTokens: 1500,
      outputTokens: 300,
      costUsd: 0.05,
    );
    seed.close();

    final state = makeState();
    addTearDown(state.dispose);
    final outDir = Directory(p.join(tempHome.path, 'docs_out'))..createSync();

    state.exportHistoryMarkdown(targetDir: outDir.path);
    final files = outDir.listSync().whereType<File>().toList();
    expect(files.length, 1);
    final everydayMd = files.first.readAsStringSync();
    expect(everydayMd, isNot(contains('Tokens:')));
    expect(everydayMd, isNot(contains('Cost:')));

    state.setExperienceMode('developer');
    state.exportHistoryMarkdown(targetDir: outDir.path);
    final devMd = files.first.readAsStringSync();
    expect(devMd, contains('Tokens:'));
    expect(devMd, contains('Cost:'));
  });

  testWidgets('History shows truncation banner past 100 works', (tester) async {
    final seed = openStore(dataDir: dataDir, environment: env);
    for (var i = 0; i < 103; i++) {
      seed.log(
        'Entry $i',
        'Summary $i.',
        topic: 'Bulk',
        agent: 'Pi',
        durationMinutes: 1,
      );
    }
    seed.close();

    final state = makeState();
    addTearDown(state.dispose);
    await pumpApp(tester, state);

    state.setTab(MonitorTab.history);
    await tester.pumpAndSettle();
    expect(state.historyShownCount, 100);
    expect(state.historyTotalCount, 103);
    expect(state.historyTruncated, isTrue);
    expect(find.byKey(const ValueKey('history-truncated-banner')), findsOneWidget);
    expect(find.textContaining('100 of 103'), findsOneWidget);
  });

  testWidgets('Shell Quick Note button, n shortcut, Ctrl+K focus search, and typing guard', (tester) async {
    final state = makeState();
    addTearDown(state.dispose);
    await pumpApp(tester, state);

    // Header Quick Note button opens dialog from Map tab.
    await tester.tap(find.byKey(const ValueKey('shell-quick-note-btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('quick-note-dialog')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('quick-note-cancel')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('quick-note-dialog')), findsNothing);

    // Pressing 'n' opens Quick Note dialog when no text field is focused.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('quick-note-dialog')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('quick-note-cancel')));
    await tester.pumpAndSettle();

    // Ctrl+K switches to History and focuses search field.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(state.tab, MonitorTab.history);

    final searchField = tester.widget<TextField>(
      find.byKey(const ValueKey('history-search')),
    );
    expect(searchField.focusNode!.hasFocus, isTrue);

    // Typing 'n' inside the focused search field must NOT open Quick Note dialog.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('quick-note-dialog')), findsNothing);
  });

  testWidgets('Stats KPI shows partial dash, Last 30 days label, and localized Help Analyze', (tester) async {
    final seed = openStore(dataDir: dataDir, environment: env);
    seed.log(
      'Partial usage task',
      'Only input tokens reported.',
      topic: 'Research',
      agent: 'Pi',
      durationMinutes: 6,
      inputTokens: 1200,
    );
    seed.close();

    final state = makeState();
    addTearDown(state.dispose);
    state.setExperienceMode('developer');
    await pumpApp(tester, state);

    state.setTab(MonitorTab.stats);
    state.setStatsPeriod('all');
    await tester.pumpAndSettle();

    expect(find.text('1.2k in / — out'), findsOneWidget);
    expect(find.text('Daily activity (last 30 days)'), findsOneWidget);

    state.setLanguage('de');
    state.openHelp();
    await tester.pumpAndSettle();

    final deAnalyzeTitle = aiMonitorTranslations['de']!['helpAnalyzeTitle']!;
    final finder = find.text(deAnalyzeTitle);
    await tester.scrollUntilVisible(
      finder,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(finder, findsOneWidget);
  });
}
