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

  for (final id in connectAgentIds) {
    testWidgets('Drag $id onto the MCP hub and away again', (tester) async {
      final bin = File(p.join(env['PATH']!, id == 'lmstudio' ? 'lms' : id))
        ..createSync(recursive: true);
      chmodPath(bin.path, 0x1ed);
      final state = makeState();
      addTearDown(state.dispose);
      await pumpAtSize(tester, const Size(1100, 800), state);
      final node = find.byKey(ValueKey('map-node-$id'));
      final hub = find.byKey(const ValueKey('map-hub'));
      await tester.drag(node, tester.getCenter(hub) - tester.getCenter(node));
      await tester.pumpAndSettle();
      expect(state.agentById(id)!['connected'], isTrue);
      await tester.drag(node, const Offset(450, 0));
      await tester.pumpAndSettle();
      expect(state.agentById(id)!['connected'], isFalse);
    });
  }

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

  testWidgets('Map page renders cleanly with centered geometry at 420x700 and 1920x1080', (tester) async {
    final state = makeState();
    addTearDown(state.dispose);

    // Small / narrow layout (420x700): tight vertical fit, zero wasted top band.
    await pumpAtSize(tester, const Size(420, 700), state);
    expect(tester.takeException(), isNull);
    final narrowCanvas = tester.getRect(find.byKey(const ValueKey('map-canvas')));
    final narrowHub = tester.getRect(find.byKey(const ValueKey('map-hub')));
    expect(narrowHub.center.dx, closeTo(narrowCanvas.center.dx, 1.0));
    final firstAgentId = state.agents.first['id'] as String;
    final narrowTopNode = tester.getRect(find.byKey(ValueKey('map-node-$firstAgentId')));
    expect(narrowTopNode.top - narrowCanvas.top, inInclusiveRange(10.0, 28.0));
    for (final a in state.agents) {
      final r = tester.getRect(find.byKey(ValueKey('map-node-${a['id']}')));
      expect(r.left, greaterThanOrEqualTo(narrowCanvas.left - 0.5));
      expect(r.right, lessThanOrEqualTo(narrowCanvas.right + 0.5));
      expect(r.top, greaterThanOrEqualTo(narrowCanvas.top - 0.5));
      expect(r.bottom, lessThanOrEqualTo(narrowCanvas.bottom + 0.5));
    }
    expect(find.text(state.i18n.tr('mapNoSelection')), findsOneWidget);

    // Maximized / wide layout (1920x1080): centered row <=1280px, ring capped at 180px, centered vertically.
    await pumpAtSize(tester, const Size(1920, 1080), state);
    expect(tester.takeException(), isNull);
    final wideCanvas = tester.getRect(find.byKey(const ValueKey('map-canvas')));
    final wideHub = tester.getRect(find.byKey(const ValueKey('map-hub')));
    final wideTopNode = tester.getRect(find.byKey(ValueKey('map-node-$firstAgentId')));
    expect(wideCanvas.height, greaterThan(700));
    expect(wideCanvas.left, greaterThanOrEqualTo((1920 - 1280) / 2));
    expect(wideHub.center.dx, closeTo(wideCanvas.center.dx, 1.0));
    expect((wideHub.center.dy - wideCanvas.center.dy).abs(), lessThan(20.0));
    expect(wideHub.center.dy - wideTopNode.center.dy, closeTo(180.0, 1.0));
    for (final a in state.agents) {
      final r = tester.getRect(find.byKey(ValueKey('map-node-${a['id']}')));
      expect(r.left, greaterThanOrEqualTo(wideCanvas.left - 0.5));
      expect(r.right, lessThanOrEqualTo(wideCanvas.right + 0.5));
      expect(r.top, greaterThanOrEqualTo(wideCanvas.top - 0.5));
      expect(r.bottom, lessThanOrEqualTo(wideCanvas.bottom + 0.5));
    }
  });

  test('unfocused visible window keeps polling DB but never scans agent configs', () {
    final state = makeState();
    addTearDown(state.dispose);
    final initialCount = state.detectCallsCount;
    expect(initialCount, 1);

    // Unfocused but visible (AppLifecycleState.inactive): agent scans stop, DB polling stays live.
    state.setWindowState(visible: true, focused: false);
    expect(state.windowActive, isTrue);
    expect(state.windowFocused, isFalse);
    state.refreshAgents(force: true);
    expect(state.detectCallsCount, initialCount);

    // External agent starts a work while AI Monitor is unfocused: refreshAll picks it up!
    final ext = openStore(dataDir: dataDir, environment: env);
    ext.start('Side-by-side task', topic: 'Coding', agent: 'Claude Code');
    ext.close();
    state.refreshAll();
    expect(state.liveWorks.length, 1);
    expect(state.detectCallsCount, initialCount);

    // Hidden: both polling and agent scans stop.
    state.setWindowState(visible: false, focused: false);
    expect(state.windowActive, isFalse);
    state.refreshAgents(force: true);
    expect(state.detectCallsCount, initialCount);

    // Refocused: agent scans resume.
    state.setWindowState(visible: true, focused: true);
    state.refreshAgents(force: true);
    expect(state.detectCallsCount, initialCount + 1);
  });
}
