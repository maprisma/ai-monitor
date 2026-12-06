// Task 07 round 2: UI fixes after cross-review (findings a–c, §8.3, §8.12, §8.14, §8.15).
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
    tempHome = createPrivateTempDirectory(prefix: 'aim-groups-r2-ui-');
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

  String ruleText(WidgetTester tester, String id) =>
      tester.widget<TextField>(find.byKey(ValueKey('rule-text-$id'))).controller!.text;

  testWidgets('finding a: edit then remove a rule leaves no stale editor; Cancel', (tester) async {
    seed();
    final state = makeState();
    addTearDown(state.dispose);
    updateTopicGroups(
      (g) {
        g.addRule('mail', 'title', 'contains', 'first');
        g.addRule('mail', 'title', 'contains', 'second');
      },
      environment: env,
    );
    state.pollNow();
    await pumpApp(tester, state);
    state.openSettings();
    state.toggleGroupEditor('mail');
    await tester.pumpAndSettle();
    final n = state.topicGroups.byId('mail')!.rules.length;
    final last = n - 1;

    // Edit the last rule, then remove it: the editor goes back to "Add".
    await tapKey(tester, 'rule-edit-mail-$last');
    expect(ruleText(tester, 'mail'), 'second');
    expect(find.byKey(const ValueKey('rule-cancel-mail')), findsOneWidget);
    await tapKey(tester, 'rule-remove-mail-$last');
    expect(state.editingRuleIndex, isNull);
    expect(ruleText(tester, 'mail'), isEmpty);
    expect(find.byKey(const ValueKey('rule-cancel-mail')), findsNothing);
    await tester.enterText(find.byKey(const ValueKey('rule-text-mail')), 'third');
    await tapKey(tester, 'rule-save-mail');
    // Added as a new rule, not written over an old index.
    expect(state.topicGroups.byId('mail')!.rules.map((r) => r.text), contains('first'));
    expect(state.topicGroups.byId('mail')!.rules.last.text, 'third');
    expect(state.topicGroups.byId('mail')!.rules.length, n);

    // Editing a later rule while an earlier one is removed shifts the index.
    await tapKey(tester, 'rule-edit-mail-${n - 1}');
    await tapKey(tester, 'rule-remove-mail-0');
    expect(state.editingRuleIndex, n - 2);
    expect(ruleText(tester, 'mail'), 'third');

    // Cancel leaves edit mode without saving.
    await tester.enterText(find.byKey(const ValueKey('rule-text-mail')), 'changed');
    await tapKey(tester, 'rule-cancel-mail');
    expect(state.editingRuleIndex, isNull);
    expect(ruleText(tester, 'mail'), isEmpty);
    expect(state.topicGroups.byId('mail')!.rules.last.text, 'third');
  });

  for (final leave in ['tab', 'help', 'esc']) {
    testWidgets('round 3 finding 1: leaving Settings ($leave) ends rule edit mode', (tester) async {
      seed();
      final state = makeState();
      addTearDown(state.dispose);
      await pumpApp(tester, state);
      state.openSettings();
      state.toggleGroupEditor('mail');
      await tester.pumpAndSettle();
      final before = state.topicGroups.byId('mail')!.rules.map((r) => r.text).toList();
      await tapKey(tester, 'rule-edit-mail-0');
      expect(state.editingRuleIndex, 0);

      switch (leave) {
        case 'tab':
          state.setTab(MonitorTab.history);
        case 'help':
          state.openHelp();
        default:
          // Esc steps out: rule edit, editor, then Settings.
          state.goBack();
          state.goBack();
          state.goBack();
          expect(state.settingsOpen, isFalse);
      }
      await tester.pumpAndSettle();
      state.openSettings();
      state.toggleGroupEditor('mail');
      await tester.pumpAndSettle();
      expect(state.editingRuleIndex, isNull);
      expect(find.byKey(const ValueKey('rule-cancel-mail')), findsNothing);
      await tester.enterText(find.byKey(const ValueKey('rule-text-mail')), 'brand new');
      await tapKey(tester, 'rule-save-mail');
      final after = state.topicGroups.byId('mail')!.rules.map((r) => r.text).toList();
      expect(after, [...before, 'brand new']);
    });
  }

  testWidgets('round 3 finding 1: an editor that opens in edit mode shows the rule', (tester) async {
    seed();
    final state = makeState();
    addTearDown(state.dispose);
    await pumpApp(tester, state);
    state.openSettings();
    state.startRuleEdit('mail', 0);
    await tester.pumpAndSettle();
    final rule = state.topicGroups.byId('mail')!.rules.first;
    expect(ruleText(tester, 'mail'), rule.text);
  });

  testWidgets('round 3 finding 2: a failed rule removal keeps the edit', (tester) async {
    seed();
    final state = makeState();
    addTearDown(state.dispose);
    await pumpApp(tester, state);
    state.openSettings();
    state.toggleGroupEditor('mail');
    await tester.pumpAndSettle();
    await tapKey(tester, 'rule-edit-mail-0');
    final text = ruleText(tester, 'mail');
    expect(text, isNotEmpty);

    // Make the write fail: other accounts could change the settings folder.
    final folder = p.dirname(defaultConfigPath(environment: env));
    Directory(folder).createSync(recursive: true);
    Process.runSync('chmod', ['0702', folder]);
    addTearDown(() => Process.runSync('chmod', ['0700', folder]));
    await tapKey(tester, 'rule-remove-mail-0');
    expect(state.groupError, isTrue);
    expect(state.editingRuleIndex, 0);
    expect(ruleText(tester, 'mail'), text);
    expect(find.byKey(const ValueKey('rule-cancel-mail')), findsOneWidget);
  });

  testWidgets('round 4 finding B: a new group opens in add mode, not a stale edit', (tester) async {
    seed();
    final state = makeState();
    addTearDown(state.dispose);
    await pumpApp(tester, state);
    state.openSettings();
    state.toggleGroupEditor('mail');
    await tester.pumpAndSettle();
    await tapKey(tester, 'rule-edit-mail-0');
    expect(state.editingRuleIndex, 0);

    expect(state.addGroup('Taxes'), isTrue);
    await tester.pumpAndSettle();
    final id = state.topicGroups.groups.last.id;
    expect(state.editingGroupId, id);
    expect(state.editingRuleIndex, isNull);
    expect(find.byKey(ValueKey('rule-cancel-$id')), findsNothing);
    await tester.enterText(find.byKey(ValueKey('rule-text-$id')), 'tax');
    await tapKey(tester, 'rule-save-$id');
    expect(state.groupError, isFalse);
    expect(state.topicGroups.byId(id)!.rules.single.text, 'tax');
  });

  testWidgets('§9.4: an outside change closes editors; a stale rule edit is refused', (tester) async {
    seed();
    final state = makeState();
    addTearDown(state.dispose);
    await pumpApp(tester, state);
    state.openSettings();
    state.toggleGroupEditor('mail');
    await tester.pumpAndSettle();
    await tapKey(tester, 'rule-edit-mail-0');

    // The other app changes rule 0 before our save reaches the file.
    void changeOutside(String text) => writeConfig((d) {
      final g = TopicGroups.fromConfig(d).copy()
        ..editRule('mail', 0, 'topic', 'contains', text);
      d['topic_groups'] = g.toJson();
    }, environment: env);
    changeOutside('from omarchy');
    final err = state.saveRule('mail', 'topic', 'contains', 'mine', index: 0);
    expect(err, contains('changed in the meantime'));
    expect(
      TopicGroups.fromConfig(readConfig(environment: env)).byId('mail')!.rules.first.text,
      'from omarchy',
    );

    // Once the poll sees the outside change, the editors close.
    state.pollNow();
    await tester.pumpAndSettle();
    expect(state.editingGroupId, isNull);
    expect(state.editingRuleIndex, isNull);
    expect(find.byKey(const ValueKey('group-editor-mail')), findsNothing);
  });

  testWidgets('§10: Stats "all" shows This period vs last for the last 30 days', (tester) async {
    final s = openStore(dataDir: dataDir, environment: env);
    final ago40 = DateTime.now().toUtc().subtract(const Duration(days: 40)).toIso8601String();
    s.log('Old mail', 'Done.', topic: 'Email', agent: 'Claude Code', startedAt: ago40, durationMinutes: 6);
    s.log('Fix the site', 'Done.', topic: 'Website', agent: 'Claude Code', durationMinutes: 30);
    s.close();
    final state = makeState();
    addTearDown(state.dispose);
    await pumpApp(tester, state);
    state.setTab(MonitorTab.stats);
    state.setStatsPeriod('all');
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('stats-period-vs-last'));
    await tester.ensureVisible(card);
    await tester.pumpAndSettle();
    expect(find.text('This period vs last (last 30 days)'), findsOneWidget);
    expect(find.textContaining('no earlier period'), findsNothing);
    expect(
      find.descendant(of: card, matching: find.text('Mail & Office')),
      findsOneWidget,
    );
    expect(find.descendant(of: card, matching: find.text('Vibe coding')), findsOneWidget);

    state.setStatsPeriod('30d');
    await tester.pumpAndSettle();
    expect(find.text('This period vs last'), findsOneWidget);
  });

  testWidgets('§11: a too complex pattern shows its own message', (tester) async {
    seed();
    final state = makeState();
    addTearDown(state.dispose);
    await pumpApp(tester, state);
    state.openSettings();
    state.toggleGroupEditor('mail');
    await tester.pumpAndSettle();
    final before = state.topicGroups.byId('mail')!.rules.length;
    final err = state.saveRule('mail', 'title', 'regex', r'^v\d{1,3}\.\d+');
    expect(err, 'Too complex: use at most one ?, *, + or {n,m}, and only after a single character or class.');
    expect(state.saveRule('mail', 'title', 'regex', '('), 'This pattern is not valid.');
    expect(state.topicGroups.byId('mail')!.rules.length, before);
  });

  testWidgets('round 5: ending a rule edit forgets the old rule; version-only outside change closes editors', (tester) async {
    seed();
    final state = makeState();
    addTearDown(state.dispose);
    await pumpApp(tester, state);
    state.openSettings();
    state.startRuleEdit('mail', 0);
    expect(state.editingRuleOld, isNotNull);
    state.cancelRuleEdit();
    expect(state.editingRuleOld, isNull);
    state.startRuleEdit('mail', 0);
    state.goBack(); // Esc ends the rule edit
    expect(state.editingRuleOld, isNull);

    // Make the groups explicit first (our own write), then let the other app
    // write the same groups with a newer version: only newerVersion changes.
    updateTopicGroups((g) => g.setColor('mail', '#aabbcc'), environment: env);
    state.pollNow();
    state.startRuleEdit('mail', 0);
    await tester.pumpAndSettle();
    writeConfig((d) {
      final tg = Map<String, Object?>.from(d['topic_groups'] as Map);
      tg['version'] = 2;
      d['topic_groups'] = tg;
    }, environment: env);
    state.pollNow();
    await tester.pumpAndSettle();
    expect(state.topicGroups.newerVersion, isTrue);
    expect(state.editingGroupId, isNull);
    expect(state.editingRuleIndex, isNull);
  });

  testWidgets('§10: Stats "all" with nothing in the last 60 days shows a muted line', (tester) async {
    final s = openStore(dataDir: dataDir, environment: env);
    final old = DateTime.now().toUtc().subtract(const Duration(days: 100)).toIso8601String();
    s.log('Old mail', 'Done.', topic: 'Email', agent: 'Claude Code', startedAt: old, durationMinutes: 6);
    s.close();
    final state = makeState();
    addTearDown(state.dispose);
    await pumpApp(tester, state);
    state.setTab(MonitorTab.stats);
    state.setStatsPeriod('all');
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('stats-period-vs-last'));
    await tester.ensureVisible(card);
    await tester.pumpAndSettle();
    expect(state.statsData['group_trend'], isEmpty);
    expect(
      find.descendant(of: card, matching: find.byKey(const ValueKey('stats-period-vs-last-empty'))),
      findsOneWidget,
    );
    expect(find.descendant(of: card, matching: find.text('No finished tasks in this time yet.')), findsOneWidget);
  });

  testWidgets('§8.15: Esc cancels delete confirmation, rule edit, editor, then Settings', (tester) async {
    seed();
    final state = makeState();
    addTearDown(state.dispose);
    await pumpApp(tester, state);
    state.openSettings();
    state.toggleGroupEditor('mail');
    await tester.pumpAndSettle();
    await tapKey(tester, 'rule-edit-mail-0');
    await tapKey(tester, 'group-delete-mail');
    expect(state.confirmDeleteGroupId, 'mail');

    Future<void> esc() async {
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
    }

    await esc();
    expect(state.confirmDeleteGroupId, isNull);
    expect(state.settingsOpen, isTrue);
    expect(state.editingRuleIndex, 0);
    await esc();
    expect(state.editingRuleIndex, isNull);
    expect(state.editingGroupId, 'mail');
    await esc();
    expect(state.editingGroupId, isNull);
    expect(state.settingsOpen, isTrue);
    await esc();
    expect(state.settingsOpen, isFalse);
    expect(state.topicGroups.knows('mail'), isTrue);
  });

  testWidgets('§8.15: a topic_groups change by the other app regroups the view', (tester) async {
    seed();
    final state = makeState();
    addTearDown(state.dispose);
    await pumpApp(tester, state);
    state.setTab(MonitorTab.history);
    await tester.pumpAndSettle();
    String groupOfZebra() => state.historyDaysData
        .expand((d) => (d['works'] as List).cast<Map<String, Object?>>())
        .firstWhere((w) => w['topic'] == 'Zebra')['group']
        .toString();
    expect(groupOfZebra(), uncategorisedGroupId);

    // Written by the Omarchy plugin: same file, our window is not involved.
    writeConfig(
      (d) => d['topic_groups'] = {
        'version': 1,
        'groups': [
          {'id': 'mail', 'name': '', 'color': '', 'icon': '', 'topics': ['zebra'], 'rules': []},
        ],
      },
      environment: env,
    );
    state.pollNow();
    await tester.pumpAndSettle();
    expect(state.topicGroups.ids, ['mail']);
    expect(groupOfZebra(), 'mail');
  });

  testWidgets('finding b + §8.3: pin errors are shown; newer version is read-only', (tester) async {
    seed();
    writeConfig(
      (d) => d['topic_groups'] = {
        'version': 2,
        'groups': [
          {'id': 'mail', 'name': '', 'color': '', 'icon': '', 'topics': [], 'rules': []},
        ],
      },
      environment: env,
    );
    final state = makeState();
    addTearDown(state.dispose);
    await pumpApp(tester, state);
    state.setTab(MonitorTab.history);
    await tester.pumpAndSettle();

    state.pinTopicToGroup('Zebra', 'mail');
    await tester.pumpAndSettle();
    expect(state.topicError, isTrue);
    expect(state.historyMessage, contains('newer version'));
    expect(state.topicMessage, contains('newer version'));
    expect(find.textContaining('newer version'), findsWidgets);

    state.openSettings();
    state.toggleGroupEditor('mail');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('groups-newer-version')), findsOneWidget);
    final field = tester.widget<DropdownButton<String>>(find.byKey(const ValueKey('rule-field-mail')));
    expect(field.onChanged, isNull);
    final add = tester.widget<FilledButton>(find.byKey(const ValueKey('group-add-btn')));
    expect(add.onPressed, isNull);
    final reset = tester.widget<OutlinedButton>(find.byKey(const ValueKey('settings-groups-reset')));
    expect(reset.onPressed, isNotNull);
  });

  testWidgets('finding c: Sort now fits a 420 px window with a 40-character group', (tester) async {
    seed();
    updateTopicGroups((g) => g.rename('mail', 'M' * groupNameMax), environment: env);
    final state = makeState();
    addTearDown(state.dispose);
    await pumpApp(tester, state, size: const Size(420, 900));
    state.setTab(MonitorTab.history);
    await tester.pumpAndSettle();
    state.openSort();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('history-sort-list')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('§8.14 + §8.12: Sort now is all time; Markdown save follows filters', (tester) async {
    final s = openStore(dataDir: dataDir, environment: env);
    final old = DateTime.now().toUtc().subtract(const Duration(days: 200)).toIso8601String();
    s.log('Ancient', 'Done.', topic: 'Old thing', agent: 'Claude Code', startedAt: old, durationMinutes: 5);
    s.log('Fix the site', 'Done.', topic: 'Website', agent: 'Claude Code', durationMinutes: 30);
    s.log('Inbox zero', 'Done.', topic: 'Email', agent: 'Antigravity', durationMinutes: 20);
    s.close();
    final state = makeState();
    addTearDown(state.dispose);
    await pumpApp(tester, state);
    state.setTab(MonitorTab.history);
    await tester.pumpAndSettle();
    expect(state.uncategorisedTopics.map((r) => r['key']), contains('Old thing'));

    state.setHistoryFilters(group: 'mail');
    await tester.pumpAndSettle();
    final out = p.join(tempHome.path, 'out');
    state.exportHistoryMarkdown(targetDir: out);
    final md = Directory(out).listSync().whereType<File>().single.readAsStringSync();
    expect(md, contains('Inbox zero'));
    expect(md, isNot(contains('Fix the site')));
  });
}
