import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_ai_monitor/app.dart';
import 'package:maprisma_ai_monitor/app_state.dart';
import 'package:maprisma_ai_monitor/i18n.dart';
import 'package:maprisma_ai_monitor/window.dart';
import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';
import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tempHome;
  late Map<String, String> env;
  late String dataDir;
  late List<String> fakeCmd;

  setUp(() {
    tempHome = createPrivateTempDirectory(prefix: 'aim-journal-ui-');
    env = {
      'HOME': tempHome.path,
      'XDG_CONFIG_HOME': p.join(tempHome.path, '.config'),
      'XDG_DATA_HOME': p.join(tempHome.path, '.local', 'share'),
      'PATH': '',
    };
    dataDir = defaultDataDir(environment: env);
    final bin = File(p.join(tempHome.path, 'fake-mcp'))..writeAsStringSync('#!/bin/sh\n');
    chmodPath(bin.path, 0x1ed);
    fakeCmd = [bin.path];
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

  testWidgets('App title is Maprisma AI Journal and Experience mode toggles Everyday vs Developer', (tester) async {
    writeBilling('claude', type: 'per_use', environment: env);
    final seed = openStore(dataDir: dataDir, environment: env);
    seed.log(
      'Ship journal mode',
      'Added everyday and developer modes.',
      topic: 'Maprisma',
      agent: 'Claude Code',
      durationMinutes: 15,
      inputTokens: 1200,
      outputTokens: 800,
      costUsd: 0.42,
      repoName: 'maprisma-ai-monitor',
      repoBranch: 'main',
      gitBaseSha: '1111111aaaa',
      gitHeadSha: '2222222bbbb',
      githubUrl: 'https://github.com/maprisma/ai-monitor',
    );
    seed.close();

    final state = makeState();
    addTearDown(state.dispose);
    await pumpApp(tester, state);

    expect(appDisplayName, 'Maprisma AI Journal');
    expect(find.text('Maprisma AI Journal'), findsOneWidget);
    expect(state.experienceMode, 'everyday');
    expect(state.isDeveloperMode, isFalse);

    // Everyday mode hides Git badges on Today cards
    state.setTab(MonitorTab.today);
    await tester.pumpAndSettle();
    expect(find.text('Ship journal mode'), findsOneWidget);
    expect(find.text('maprisma-ai-monitor · main'), findsNothing);
    expect(find.text('1111111..2222222'), findsNothing);
    expect(find.text('Open on GitHub'), findsNothing);

    // Everyday mode hides CSV export on History
    state.setTab(MonitorTab.history);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('history-save-csv')), findsNothing);

    // Everyday mode hides tokens, cost, reported USD billing cost, and Group × agent on Stats
    state.setTab(MonitorTab.stats);
    await tester.pumpAndSettle();
    expect(find.text('1.2k in / 800 out'), findsNothing);
    expect(find.text(r'$0.42'), findsNothing);
    expect(find.textContaining('0.42 USD'), findsNothing);
    expect(find.text('Group × agent'), findsNothing);

    // Switch to Developer mode in Settings and verify persistence in config.json
    state.openSettings();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-experience-mode')), findsOneWidget);
    state.setExperienceMode('developer');
    await tester.pumpAndSettle();
    expect(uiMode(environment: env), 'developer');

    // Developer mode shows Git badges on Today cards
    state.setTab(MonitorTab.today);
    await tester.pumpAndSettle();
    expect(find.text('maprisma-ai-monitor · main'), findsOneWidget);
    expect(find.text('1111111..2222222'), findsOneWidget);
    expect(find.text('Open on GitHub'), findsOneWidget);

    // Developer mode shows CSV export on History
    state.setTab(MonitorTab.history);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('history-save-csv')), findsOneWidget);

    // Developer mode shows tokens, cost, reported USD billing cost, and Group × agent on Stats
    state.setTab(MonitorTab.stats);
    await tester.pumpAndSettle();
    expect(find.text('1.2k in / 800 out'), findsOneWidget);
    expect(find.text(r'$0.42'), findsWidgets);
    expect(find.textContaining('0.42 USD'), findsOneWidget);
    expect(find.text('Group × agent'), findsOneWidget);
  });

  testWidgets('Today Quick Note logs a manual browser AI task and History search filters it', (tester) async {
    final seed = openStore(dataDir: dataDir, environment: env);
    seed.log(
      'Fix audio routing',
      'Cleaned up PipeWire profile.',
      topic: 'System',
      agent: 'Claude Code',
      durationMinutes: 10,
    );
    seed.close();

    final state = makeState();
    addTearDown(state.dispose);
    await pumpApp(tester, state);

    state.setTab(MonitorTab.today);
    await tester.pumpAndSettle();

    // Open Quick Note dialog
    await tester.tap(find.byKey(const ValueKey('today-quick-note-btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('quick-note-dialog')), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('quick-note-title')),
      'Plan Italy summer trip',
    );
    await tester.enterText(
      find.byKey(const ValueKey('quick-note-summary')),
      'Compared train routes from Munich to Florence.',
    );
    await tester.enterText(
      find.byKey(const ValueKey('quick-note-topic')),
      'Travel',
    );
    await tester.enterText(
      find.byKey(const ValueKey('quick-note-minutes')),
      '12',
    );
    await tester.tap(find.text('Gemini Web'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('quick-note-save')));
    await tester.pumpAndSettle();

    expect(find.text('Plan Italy summer trip'), findsOneWidget);
    expect(find.text('Gemini Web'), findsOneWidget);

    // History search filters by title and by assistant name
    state.setTab(MonitorTab.history);
    await tester.pumpAndSettle();
    expect(find.text('Plan Italy summer trip'), findsOneWidget);
    expect(find.text('Fix audio routing'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('history-search')), 'Gemini');
    await tester.pumpAndSettle();
    expect(find.text('Plan Italy summer trip'), findsOneWidget);
    expect(find.text('Fix audio routing'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('history-search-clear')));
    await tester.pumpAndSettle();
    expect(find.text('Fix audio routing'), findsOneWidget);
  });

  testWidgets('Copy for another AI copies clean handoff text to clipboard', (tester) async {
    String? copiedText;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('maprisma-ai-monitor/window'), (call) async {
      if (call.method == 'copySensitive') {
        copiedText = call.arguments as String?;
        return true;
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('maprisma-ai-monitor/window'), null);
    });

    final seed = openStore(dataDir: dataDir, environment: env);
    final w = seed.log(
      'Draft release notes',
      'Summarized the 0.3.0 changes for users.',
      topic: 'Writing',
      agent: 'Claude Web',
      durationMinutes: 8,
      repoName: 'maprisma-ai-monitor',
      repoBranch: 'main',
      gitBaseSha: 'aaaaaaa',
      gitHeadSha: 'bbbbbbb',
    );
    seed.close();

    final state = makeState();
    addTearDown(state.dispose);
    await pumpApp(tester, state);

    state.setTab(MonitorTab.today);
    await tester.pumpAndSettle();

    // Everyday mode handoff omits Git details
    await tester.tap(find.byKey(ValueKey('copy-for-ai-${w['id']}')));
    await tester.pumpAndSettle();
    expect(copiedText, contains('Draft release notes'));
    expect(copiedText, contains('Summarized the 0.3.0 changes'));
    expect(copiedText, isNot(contains('aaaaaaa..bbbbbbb')));

    // Developer mode handoff includes repo/branch/commit range
    state.setExperienceMode('developer');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('copy-for-ai-${w['id']}')));
    await tester.pumpAndSettle();
    expect(copiedText, contains('Repository: maprisma-ai-monitor (main)'));
    expect(copiedText, contains('Commits: aaaaaaa..bbbbbbb'));
  });

  testWidgets('Analyze tab renders Rules, Skills, MCPs, Tips, and adapts to Everyday vs Developer mode', (tester) async {
    // Seed a rule, a skill, and an MCP (one missing binary, one remote)
    File(p.join(tempHome.path, '.claude', 'CLAUDE.md'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('# Coding Style\nAlways keep it simple.\n');

    File(p.join(tempHome.path, '.agents', 'skills', 'writing', 'SKILL.md'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(
        '---\nname: writing\ndescription: Clear prose helper.\n---\n# Tone\nShort sentences.\n',
      );

    File(p.join(tempHome.path, '.claude.json')).writeAsStringSync(
      '{"mcpServers":{"broken-tool":{"command":"/nonexistent/tool"},"cloud-mcp":{"url":"https://user:pw@mcp.example.org/sse?k=secret","env":{"API_KEY":"secret-val"}}}}',
    );

    final state = makeState();
    addTearDown(state.dispose);
    await pumpApp(tester, state);

    // Switch to Analyze tab
    await tester.ensureVisible(find.text('Analyze'));
    await tester.tap(find.text('Analyze'));
    await tester.pumpAndSettle();

    expect(find.text('Rules'), findsWidgets);
    expect(find.text('Skills'), findsWidgets);
    expect(find.text('MCP tools'), findsWidgets);
    expect(find.byKey(const ValueKey('analyze-tips-card')), findsOneWidget);
    expect(find.textContaining('missing command'), findsOneWidget);
    expect(find.byKey(const ValueKey('analyze-skill-writing')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('analyze-mcp-broken-tool|local|/nonexistent/tool|')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('analyze-mcp-cloud-mcp|remote||https://mcp.example.org')),
      findsOneWidget,
    );
    expect(find.text('Command not found'), findsOneWidget);
    expect(find.byKey(const ValueKey('analyze-map-hint')), findsOneWidget);

    // Everyday mode hides exact token counts on assistant weight card
    expect(find.textContaining('tok always'), findsNothing);

    // Expand MCP card: shows env key name, never secret value
    final cloudCard = find.byKey(
      const ValueKey('analyze-mcp-cloud-mcp|remote||https://mcp.example.org'),
    );
    await tester.ensureVisible(cloudCard);
    await tester.tap(cloudCard);
    await tester.pumpAndSettle();
    expect(find.text('https://mcp.example.org'), findsOneWidget);
    expect(find.text('Env keys: API_KEY'), findsOneWidget);
    expect(find.textContaining('secret-val'), findsNothing);

    // Switch to Developer mode -> token breakdown and file paths appear
    state.setExperienceMode('developer');
    await tester.pumpAndSettle();
    expect(find.textContaining('tok always'), findsWidgets);
    await tester.ensureVisible(find.byKey(const ValueKey('analyze-rule-CLAUDE.md')));
    await tester.tap(find.byKey(const ValueKey('analyze-rule-CLAUDE.md')));
    await tester.pumpAndSettle();
    expect(find.text('~/.claude/CLAUDE.md'), findsOneWidget);
    expect(find.text('• Coding Style'), findsOneWidget);
  });
}
