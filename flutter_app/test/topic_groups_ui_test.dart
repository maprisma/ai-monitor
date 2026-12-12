import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
    tempHome = createPrivateTempDirectory(prefix: 'aim-groups-ui-');
    env = {
      'HOME': tempHome.path,
      'XDG_CONFIG_HOME': p.join(tempHome.path, '.config'),
      'XDG_DATA_HOME': p.join(tempHome.path, '.local', 'share'),
      'PATH': p.join(tempHome.path, 'bin'),
    };
    dataDir = defaultDataDir(environment: env);
  });

  tearDown(() {
    if (tempHome.existsSync()) tempHome.deleteSync(recursive: true);
  });

  void seed() {
    final s = openStore(dataDir: dataDir, environment: env);
    s.log('Fix the site', 'Done.', topic: 'Website', agent: 'Claude Code', durationMinutes: 30);
    s.log('Inbox zero', 'Done.', topic: 'Email', agent: 'Antigravity', durationMinutes: 20);
    s.log('Chat a bit', 'Done.', topic: 'General', agent: 'Claude Code', durationMinutes: 5);
    s.log('Odd one', 'Done.', topic: 'Zebra', agent: 'Claude Code', durationMinutes: 7);
    s.close();
  }

  AppState makeState() => AppState(
    dataDir: dataDir,
    home: tempHome.path,
    environment: env,
    serverCommandOverride: [p.join(tempHome.path, 'bin', appMcpBinaryName)],
    enableTimers: false,
    persistUiPrefs: false,
    i18n: AiMonitorI18n(languageSetting: 'en'),
  )..init();

  Future<void> pumpApp(
    WidgetTester tester,
    AppState state, {
    Size size = const Size(960, 900),
  }) async {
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

  Future<void> tapKey(WidgetTester tester, String key) async {
    final f = find.byKey(ValueKey(key));
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  Future<void> pickFromDropdown(WidgetTester tester, String key, String text) async {
    await tapKey(tester, key);
    await tester.tap(find.text(text).last);
    await tester.pumpAndSettle();
  }

  Map<String, Object?> config() => readConfig(environment: env)!;

  testWidgets('Settings › Topic groups: add, rename, move, rule validation, delete', (tester) async {
    seed();
    writeRetentionDays(90, environment: env);
    final state = makeState();
    addTearDown(state.dispose);
    state.setExperienceMode('developer');
    await pumpApp(tester, state);
    state.openSettings();
    await tester.pumpAndSettle();

    expect(find.text('Topic groups'), findsOneWidget);
    expect(find.text('Vibe coding'), findsWidgets);
    expect(tester.takeException(), isNull);

    // Add
    final nameField = find.byKey(const ValueKey('group-add-name'));
    await tester.ensureVisible(nameField);
    await tester.enterText(nameField, 'Taxes');
    await tapKey(tester, 'group-add-btn');
    final added = state.topicGroups.groups.last;
    expect(added.name, 'Taxes');
    expect(added.id, startsWith('g-'));
    expect(config()['retention_days'], 90);
    expect((config()['topic_groups'] as Map)['groups'], hasLength(9));
    // The new group's editor is open.
    expect(find.byKey(ValueKey('group-editor-${added.id}')), findsOneWidget);

    // Rename
    final rename = find.byKey(ValueKey('group-name-${added.id}'));
    await tester.ensureVisible(rename);
    await tester.enterText(rename, 'Taxes 2026');
    await tapKey(tester, 'group-rename-${added.id}');
    expect(state.topicGroups.byId(added.id)!.name, 'Taxes 2026');

    // Rule validation: invalid regex is refused, a valid rule is saved
    await pickFromDropdown(tester, 'rule-match-${added.id}', 'matches pattern');
    final ruleText = find.byKey(ValueKey('rule-text-${added.id}'));
    await tester.ensureVisible(ruleText);
    await tester.enterText(ruleText, '(tax');
    await tapKey(tester, 'rule-save-${added.id}');
    expect(find.byKey(ValueKey('rule-error-${added.id}')), findsOneWidget);
    expect(find.text('This pattern is not valid.'), findsOneWidget);
    expect(state.topicGroups.byId(added.id)!.rules, isEmpty);

    await tester.enterText(ruleText, r'^ze[b]ra?$');
    await tapKey(tester, 'rule-save-${added.id}');
    expect(find.byKey(ValueKey('rule-error-${added.id}')), findsNothing);
    expect(state.topicGroups.byId(added.id)!.rules.single.match, 'regex');
    expect(state.topicGroups.groupOf(topic: 'Zebra'), added.id);

    // Move up
    await tapKey(tester, 'group-up-${added.id}');
    expect(state.topicGroups.ids[7], added.id);

    // Delete (two steps)
    await tapKey(tester, 'group-delete-${added.id}');
    expect(state.topicGroups.byId(added.id), isNotNull);
    expect(find.text('Really delete this group?'), findsOneWidget);
    await tapKey(tester, 'group-delete-${added.id}');
    expect(state.topicGroups.byId(added.id), isNull);
    expect(state.topicGroups.groupOf(topic: 'Zebra'), uncategorisedGroupId);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Topics row group picker pins a topic; Reset to default grouping asks first', (tester) async {
    seed();
    writeMutedTopic('Secret', mute: true, environment: env);
    final state = makeState();
    addTearDown(state.dispose);
    state.setExperienceMode('developer');
    await pumpApp(tester, state);
    state.openSettings();
    await tester.pumpAndSettle();

    final general = state.topics.firstWhere((t) => t.key == 'general');
    await pickFromDropdown(tester, 'topic-group-${general.id}', 'Writing');
    expect(state.topicGroups.byId('writing')!.topics, ['general']);
    expect(config()['muted_topics'], ['secret']);

    // Reset: cancel keeps everything.
    await tapKey(tester, 'settings-groups-reset');
    expect(find.byKey(const ValueKey('groups-reset-dialog')), findsOneWidget);
    expect(find.textContaining('8 default groups'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('groups-reset-cancel')));
    await tester.pumpAndSettle();
    expect(config().containsKey('topic_groups'), isTrue);

    // Esc closes the dialog without resetting.
    await tapKey(tester, 'settings-groups-reset');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('groups-reset-dialog')), findsNothing);
    expect(config().containsKey('topic_groups'), isTrue);
    expect(state.settingsOpen, isTrue);

    // Confirm: key removed, other keys kept, toast, regrouped at once.
    await tapKey(tester, 'settings-groups-reset');
    await tester.tap(find.byKey(const ValueKey('groups-reset-confirm')));
    await tester.pump();
    expect(find.text('Default grouping restored.'), findsWidgets);
    await tester.pumpAndSettle();
    expect(config().containsKey('topic_groups'), isFalse);
    expect(config()['muted_topics'], ['secret']);
    expect(state.topicGroups.isDefault, isTrue);
    expect(state.topicGroups.groupOf(topic: 'General'), uncategorisedGroupId);
    final stats = state.stats7['by_group'] as List;
    expect(stats.map((r) => (r as Map)['id']), contains(uncategorisedGroupId));
  });

  testWidgets('History: group filter, Put into group…, Sort now list, CSV', (tester) async {
    seed();
    final state = makeState();
    addTearDown(state.dispose);
    await pumpApp(tester, state);
    state.setTab(MonitorTab.history);
    await tester.pumpAndSettle();

    // Two uncategorised topics: General and Zebra.
    expect(find.text('2 topics uncategorised'), findsOneWidget);
    await tapKey(tester, 'history-sort-now');
    expect(find.byKey(const ValueKey('history-sort-list')), findsOneWidget);
    expect(state.hasSidePage, isTrue);
    await pickFromDropdown(tester, 'sort-pick-zebra', 'Smart home');
    expect(state.topicGroups.byId('home')!.topics, ['zebra']);
    expect(state.uncategorisedTopics, hasLength(1));

    // Esc / Backspace closes the sort list first.
    expect(state.goBack(), isTrue);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('history-sort-list')), findsNothing);

    // Group filter
    await pickFromDropdown(tester, 'history-group-filter', 'Vibe coding');
    expect(state.historyGroup, 'coding');
    expect(find.text('Fix the site'), findsOneWidget);
    expect(find.text('Inbox zero'), findsNothing);

    // Put into group… from the topic chip (pins the topic, regroups at once).
    final work = (state.historyDaysData.first['works'] as List).first as Map;
    await tapKey(tester, 'topic-chip-${work['id']}');
    expect(find.text('Put into group…'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('put-into-media')));
    await tester.pumpAndSettle();
    expect(state.topicGroups.byId('media')!.topics, ['website']);
    expect(find.text('Fix the site'), findsNothing);

    // CSV with the view's filters (Developer mode)
    state.setExperienceMode('developer');
    state.setHistoryFilters(group: 'media');
    await tester.pumpAndSettle();
    await tapKey(tester, 'history-save-csv');
    expect(state.exportError, isFalse);
    final path = state.exportMessage!.replaceFirst('Saved: ', '');
    expect(path, endsWith('.csv'));
    final csv = File(path).readAsStringSync();
    expect(csv, contains('Images & Media'));
    expect(csv, isNot(contains('Inbox zero')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Stats: group filter, By group card, colour toggle, narrow layout', (tester) async {
    seed();
    final state = makeState();
    addTearDown(state.dispose);
    state.setExperienceMode('developer');
    await pumpApp(tester, state);
    state.setTab(MonitorTab.stats);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('stats-by-group')), findsOneWidget);
    expect(find.text('By group'), findsOneWidget);
    expect(find.text('Groups by week'), findsOneWidget);
    expect(find.text('This period vs last'), findsOneWidget);
    expect(find.text('Group × agent'), findsOneWidget);

    // Expand a group to its top topics.
    await tapKey(tester, 'stats-group-row-coding');
    expect(find.text('Website'), findsWidgets);

    // Colour toggle
    expect(state.statsColorBy, 'agent');
    await tester.ensureVisible(find.text('Colour by group'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Colour by group'));
    await tester.pumpAndSettle();
    expect(state.statsColorBy, 'group');

    // Group filter: only that group's numbers.
    await pickFromDropdown(tester, 'stats-group-filter', 'Mail & Office');
    expect(state.statsGroup, 'mail');
    expect((state.statsData['totals'] as Map)['works'], 1);
    expect((state.statsData['by_group'] as List).single, containsPair('id', 'mail'));
    expect(tester.takeException(), isNull);

    // Narrow layout renders all pages without overflow.
    await pumpApp(tester, state, size: const Size(460, 760));
    expect(tester.takeException(), isNull);
    state.setTab(MonitorTab.history);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    state.openSettings();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
