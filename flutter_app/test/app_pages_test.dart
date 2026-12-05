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
    tempHome = createPrivateTempDirectory(prefix: 'aim-ui-test-');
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

  AppState makeState() => AppState(
    dataDir: dataDir,
    home: tempHome.path,
    environment: env,
    serverCommandOverride: fakeCmd,
    enableTimers: false,
    persistUiPrefs: false,
    i18n: AiMonitorI18n(languageSetting: 'en'),
  )..init();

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

  testWidgets('wide (>=680px) and narrow (<680px) pages render without overflow', (tester) async {
    // Seed works including markup-only topic '<>' (Known Low #6) and Q&A.
    final seed = openStore(dataDir: dataDir, environment: env);
    seed.start('Active writing task', topic: 'Q&A', agent: 'Claude Code');
    seed.log(
      'Check <b>markup</b> & tags',
      'Plain text summary with <script>alert(1)</script>.',
      topic: '<>',
      agent: 'Antigravity',
      durationMinutes: 15,
      highlights: ['First bullet'],
    );
    seed.close();

    final state = makeState();
    addTearDown(state.dispose);

    for (final size in const [Size(960, 680), Size(460, 720)]) {
      await pumpAtSize(tester, size, state);
      expect(tester.takeException(), isNull);
      expect(find.text('AI Monitor'), findsOneWidget);

      // Today tab: plain-text markup rendering & non-empty '<>' topic (Known Low #6)
      state.setTab(MonitorTab.today);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Active writing task'), findsOneWidget);
      expect(find.text('Check <b>markup</b> & tags'), findsOneWidget);
      expect(find.text('<>'), findsOneWidget);

      // History tab
      state.setTab(MonitorTab.history);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Copy as text'), findsOneWidget);

      // Stats tab
      state.setTab(MonitorTab.stats);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Daily activity'), findsOneWidget);

      // Back to Map
      state.setTab(MonitorTab.map);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('Map select, connect, undo, and disconnect update UI and files safely', (tester) async {
    final state = makeState();
    addTearDown(state.dispose);
    await pumpAtSize(tester, const Size(960, 680), state);

    await tester.tap(find.byKey(const ValueKey('map-node-claude')));
    await tester.pumpAndSettle();
    expect(find.text('Claude Code'), findsAtLeastNWidgets(1));

    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
    expect(state.agentById('claude')!['connected'], isTrue);
    expect(find.text('Undo (Claude Code)'), findsOneWidget);

    await tester.tap(find.text('Undo (Claude Code)'));
    await tester.pumpAndSettle();
    expect(state.agentById('claude')!['connected'], isFalse);
  });

  test('detectAgents is never called while window is inactive', () {
    final state = makeState();
    addTearDown(state.dispose);
    final initialCount = state.detectCallsCount;
    expect(initialCount, 1);

    state.setWindowActive(false);
    state.refreshAgents(force: true);
    expect(state.detectCallsCount, initialCount);

    state.setWindowActive(true);
    state.refreshAgents(force: true);
    expect(state.detectCallsCount, initialCount + 1);
  });
}
