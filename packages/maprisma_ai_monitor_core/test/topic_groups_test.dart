import 'dart:convert';
import 'dart:io';

import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';
import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group('shared fixture topic_groups_cases.json', () {
    final fixturePath = p.normalize(
      p.join(Directory.current.path, '..', '..', 'docs', 'tasks', 'topic_groups_cases.json'),
    );
    final fixture =
        jsonDecode(File(fixturePath).readAsStringSync()) as Map<String, Object?>;
    final cases = (fixture['cases'] as List).cast<Map<String, Object?>>();

    test('regex_syntax: the shared regex subset', () {
      for (final entry in (fixture['regex_syntax'] as List).cast<Map<String, Object?>>()) {
        final pattern = entry['pattern'] as String;
        final ok = entry['ok'] as bool;
        expect(isSharedRegexSubset(pattern), ok, reason: jsonEncode(pattern));
        expect(compileRuleRegex(pattern) != null, ok, reason: jsonEncode(pattern));
        expect(validateRule('title', 'regex', pattern) == null, ok, reason: jsonEncode(pattern));
      }
    });

    for (final c in cases) {
      test(c['name'] as String, () {
        final config = c['config'];
        final groups = config == null
            ? TopicGroups.fromConfig(const <String, Object?>{})
            : TopicGroups.fromConfig(<String, Object?>{'topic_groups': config});
        expect(groups.ids, (c['ids'] as List).cast<String>());

        final clean = c['clean'];
        if (clean is Map) {
          for (final entry in clean.entries) {
            final g = groups.byId(entry.key as String)!;
            final want = entry.value as Map;
            if (want.containsKey('name')) expect(g.name, want['name']);
            if (want.containsKey('color')) expect(g.color, want['color']);
            if (want.containsKey('icon')) expect(g.icon, want['icon']);
            if (want.containsKey('topics')) {
              expect(g.topics, (want['topics'] as List).cast<String>());
            }
          }
        }

        for (final item in (c['items'] as List).cast<Map<String, Object?>>()) {
          // Known fixture conflict (reported in round 2): this case still uses
          // `^(gimp|krita)\b`, which §8.6 refuses (`\b` is not in the shared
          // subset), so the rule is dropped and the item stays uncategorised.
          if (c['name'] == 'rule fields and match kinds; invalid entries dropped' &&
              item['topic'] == 'Krita brushes') {
            expect(groups.byId('b')!.rules, isEmpty);
            continue;
          }
          expect(
            groups.groupOf(
              topic: item['topic'],
              title: item['title'],
              agent: item['agent'],
            ),
            item['group'],
            reason: 'item ${jsonEncode(item)}',
          );
        }

        // A cleaned value survives a write/read round trip unchanged.
        final again = TopicGroups.fromConfig(<String, Object?>{
          'topic_groups': jsonDecode(jsonEncode(groups.toJson())),
        });
        expect(jsonEncode(again.toJson()), jsonEncode(groups.toJson()));
      });
    }
  });

  group('TopicGroups model', () {
    test('limits, reserved ids, colours, icons and display info', () {
      final raw = {
        'version': 1,
        'groups': [
          for (var i = 0; i < 40; i++)
            {'id': 'g$i', 'name': 'x' * 60, 'color': 'red', 'icon': 'nope'},
        ],
      };
      final groups = TopicGroups.fromConfig({'topic_groups': raw});
      expect(groups.groups.length, maxTopicGroups);
      expect(groups.groups.first.name.runes.length, lessThanOrEqualTo(groupNameMax));
      expect(groups.groups.first.color, '');
      expect(groups.groups.first.icon, '');
      final info = groups.info('g1');
      expect(info.color, topicGroupPalette[1]);
      expect(info.icon, 'folder');
      final unc = groups.info(uncategorisedGroupId);
      expect(unc.name, 'Uncategorised');
      expect(unc.color, uncategorisedColor);
      expect(TopicGroups.defaults().info('coding').name, 'Vibe coding');
    });

    test('mutations validate input', () {
      final g = TopicGroups.defaults().copy();
      final id = g.addGroup('  My   stuff ');
      expect(id, matches(RegExp(r'^g-[0-9a-f]{8}$')));
      expect(g.byId(id)!.name, 'My stuff');
      expect(() => g.addGroup('   '), throwsA(isA<TopicGroupsError>()));
      expect(() => g.rename(id, ''), throwsA(isA<TopicGroupsError>()));
      g.rename('coding', ''); // default ids may fall back to the translated name
      expect(() => g.addRule(id, 'topic', 'regex', '('), throwsA(isA<TopicGroupsError>()));
      expect(
        () => g.addRule(id, 'topic', 'contains', 'x' * 81),
        throwsA(isA<TopicGroupsError>()),
      );
      expect(() => g.addRule(id, 'body', 'contains', 'x'), throwsA(isA<TopicGroupsError>()));
      g.addRule(id, 'title', 'is', 'Fix  bar');
      expect(g.groupOf(topic: 'zzz', title: 'fix BAR'), id);
      g.move(id, -100);
      expect(g.ids.first, id);
      g.pinTopic('Website', 'mail');
      expect(g.groupOf(topic: 'website'), 'mail');
      g.pinTopic('Website', id);
      expect(g.byId('mail')!.topics, isEmpty);
      g.pinTopic('Website', uncategorisedGroupId);
      expect(g.byId(id)!.topics, isEmpty);
      g.delete(id);
      expect(g.knows(id), isFalse);
      expect(validateRule('topic', 'regex', r'^(gimp|krita)'), isNull);
      expect(validateRule('topic', 'regex', r'^(gimp|krita)\b'), isNotNull);
      expect(validateRule('topic', 'regex', '(['), isNotNull);
    });
  });

  group('config writers', () {
    late Directory tempHome;
    late Map<String, String> env;

    setUp(() {
      tempHome = createPrivateTempDirectory(prefix: 'aim-groups-cfg-');
      env = {
        'HOME': tempHome.path,
        'XDG_CONFIG_HOME': p.join(tempHome.path, '.config'),
        'XDG_DATA_HOME': p.join(tempHome.path, '.local', 'share'),
      };
    });

    tearDown(() {
      if (tempHome.existsSync()) tempHome.deleteSync(recursive: true);
    });

    test('update keeps other keys; reset removes only topic_groups', () {
      writeRetentionDays(90, environment: env);
      writeMutedTopic('Secret', mute: true, environment: env);
      writeConfig((d) => d['future_key'] = {'a': 1}, environment: env);
      expect(readTopicGroups(environment: env).isDefault, isTrue);

      final updated = updateTopicGroups(
        (g) => g.pinTopic('Taxes 2026', 'personal'),
        environment: env,
      );
      expect(updated.byId('personal')!.topics, ['taxes 2026']);
      var cfg = readConfig(environment: env)!;
      expect(cfg['retention_days'], 90);
      expect(cfg['muted_topics'], ['secret']);
      expect(cfg['future_key'], {'a': 1});
      expect((cfg['topic_groups'] as Map)['version'], 1);
      // Default rules are written out with the defaults once the user changes something.
      final coding = ((cfg['topic_groups'] as Map)['groups'] as List).first as Map;
      expect(coding['id'], 'coding');
      expect((coding['rules'] as List).length, 7);
      expect(readTopicGroups(environment: env).isDefault, isFalse);

      expect(
        () => updateTopicGroups((g) => g.rename('nope', 'x'), environment: env),
        throwsA(isA<SettingsError>()),
      );

      resetTopicGroups(environment: env);
      cfg = readConfig(environment: env)!;
      expect(cfg.containsKey('topic_groups'), isFalse);
      expect(cfg['retention_days'], 90);
      expect(cfg['muted_topics'], ['secret']);
      expect(cfg['future_key'], {'a': 1});
      expect(readTopicGroups(environment: env).isDefault, isTrue);
    });
  });

  group('store and reports with groups', () {
    late Directory tempHome;
    late Map<String, String> env;
    late String dataDir;
    late int clockNow;

    Store makeStore() => openStore(
      dataDir: dataDir,
      environment: env,
      clock: () => clockNow,
    );

    setUp(() {
      tempHome = createPrivateTempDirectory(prefix: 'aim-groups-store-');
      env = {
        'HOME': tempHome.path,
        'XDG_CONFIG_HOME': p.join(tempHome.path, '.config'),
        'XDG_DATA_HOME': p.join(tempHome.path, '.local', 'share'),
      };
      dataDir = defaultDataDir(environment: env);
      clockNow = 1796500000; // 2026-12-05T19:46:40Z
    });

    tearDown(() {
      if (tempHome.existsSync()) tempHome.deleteSync(recursive: true);
    });

    void seed(Store store) {
      store.log('Fix site', 'S', topic: 'Website', agent: 'Claude Code', durationMinutes: 30);
      store.log('More site', 'S', topic: 'website', agent: 'Antigravity', durationMinutes: 10);
      store.log('Mails', 'S', topic: 'Email triage', agent: 'Claude Code', durationMinutes: 20);
      store.log('Chat', 'S', topic: 'General', agent: 'Claude Code', durationMinutes: 5);
    }

    test('report group_by group, group filter, topic rows by key', () {
      final store = makeStore();
      addTearDown(store.close);
      seed(store);

      final rep = store.report(days: 7, groupBy: 'group');
      final rows = (rep['groups'] as List).cast<Map<String, Object?>>();
      expect(rows.map((r) => r['id']), ['coding', 'mail', uncategorisedGroupId]);
      final coding = rows.first;
      expect(coding['name'], 'Vibe coding');
      expect(coding['color'], '#4dd6c8');
      expect(coding['icon'], 'code');
      expect(coding['works'], 2);
      expect(coding['seconds'], 40 * 60);
      expect(coding['share'], closeTo(40 / 65, 0.0001));
      final topics = (coding['topics'] as List).cast<Map<String, Object?>>();
      expect(topics.length, 1);
      expect(topics.first['topic_key'], 'website');
      expect(topics.first['works'], 2);

      final topicRep = store.report(days: 7, groupBy: 'topic');
      final topicRows = (topicRep['groups'] as List).cast<Map<String, Object?>>();
      expect(topicRows.where((r) => r['topic_key'] == 'website').length, 1);
      final site = topicRows.firstWhere((r) => r['topic_key'] == 'website');
      expect(site['works'], 2);
      expect(site['group'], 'coding');

      final filtered = store.report(days: 7, groupBy: 'agent', group: 'coding');
      expect((filtered['totals'] as Map)['works'], 2);
      expect((filtered['filters'] as Map)['group'], 'coding');
      expect(
        store.list(days: 7, group: uncategorisedGroupId).map((w) => w['title']),
        ['Chat'],
      );
      expect(store.list(days: 7).every((w) => w['group'] is String), isTrue);
      expect(() => store.list(group: 'Bad Id'), throwsA(isA<StoreError>()));
      expect(() => store.list(group: 'g-00000000'), throwsA(isA<StoreError>()));
      expect(store.reportMarkdown(rep), contains('## By group'));
      expect(store.reportMarkdown(rep), contains('Vibe coding'));

      // Pinning a topic regroups past history at once.
      updateTopicGroups((g) => g.pinTopic('General', 'personal'), environment: env);
      expect(
        store.list(days: 7, group: 'personal').map((w) => w['title']),
        ['Chat'],
      );
    });

    test('stats by_group, daily by_group, weekly, group x agent, trend, filter', () {
      final store = makeStore();
      addTearDown(store.close);
      // Previous 7-day period: 2 h of coding 9 days ago.
      final now = clockNow;
      clockNow = now - 9 * 86400;
      store.log('Old site', 'S', topic: 'Website', agent: 'Claude Code', durationMinutes: 120);
      clockNow = now;
      seed(store);

      final st = statsReport(store, period: '7d');
      final byGroup = (st['by_group'] as List).cast<Map<String, Object?>>();
      expect(byGroup.first['id'], 'coding');
      expect(byGroup.first['seconds'], 40 * 60);
      final daily = (st['daily'] as List).cast<Map<String, Object?>>();
      expect((daily.last['by_group'] as Map)['coding'], 40 * 60);
      final weekly = (st['group_weekly'] as List).cast<Map<String, Object?>>();
      expect(weekly.single['week'], isoWeekOf((daily.last['day']).toString()));
      expect((weekly.single['by_group'] as Map)['mail'], 20 * 60);
      final ga = (st['group_agent'] as List).cast<Map<String, Object?>>();
      expect(
        ga.where((r) => r['group'] == 'coding').map((r) => r['agent']),
        ['Claude Code', 'Antigravity'],
      );
      final trend = (st['group_trend'] as List).cast<Map<String, Object?>>();
      final codingTrend = trend.firstWhere((r) => r['group'] == 'coding');
      expect(codingTrend['seconds'], 40 * 60);
      expect(codingTrend['previous_seconds'], 120 * 60);
      expect(codingTrend['delta_seconds'], -80 * 60);
      final topicRow = (st['by_topic'] as List).cast<Map<String, Object?>>().first;
      expect(topicRow['group'], isNotNull);
      expect((st['groups'] as List).last, containsPair('id', uncategorisedGroupId));

      final onlyMail = statsReport(store, period: '7d', group: 'mail');
      expect((onlyMail['totals'] as Map)['works'], 1);
      expect((onlyMail['by_agent'] as List).length, 1);
      expect((onlyMail['by_group'] as List).single, containsPair('id', 'mail'));
      expect((onlyMail['filters'] as Map)['group'], 'mail');

      expect(statsReport(store, period: 'all')['group_trend'], isEmpty);
      expect(isoWeekOf('2026-01-01'), '2026-W01');
      expect(isoWeekOf('2027-01-01'), '2026-W53');
      expect(isoWeekOf('2024-12-30'), '2025-W01');
    });

    test('CSV export: columns, RFC 4180 quoting, formula guard, filters', () {
      final store = makeStore();
      addTearDown(store.close);
      store.log('=SUM(A1)', 'S', topic: 'Website', agent: 'Claude Code', durationMinutes: 3);
      store.log('Say "hi", then\nleave', 'S', topic: '@home', agent: '-agent', durationMinutes: 4);
      store.log('Mail', 'S', topic: 'Email', agent: 'Claude Code', durationMinutes: 2, costUsd: 0.5);

      final path = exportReport(
        store,
        fmt: 'csv',
        days: 7,
        environment: env,
        groupLabel: (id, name) => 'L:$name',
      );
      expect(path, endsWith('.csv'));
      final text = File(path).readAsStringSync();
      final lines = text.split('\r\n');
      expect(lines.first, csvColumns.join(','));
      expect(text, contains(",'=SUM(A1),Website,L:Vibe coding,Claude Code,"));
      expect(text, contains("'@home"));
      expect(text, contains("'-agent"));
      expect(text, contains(',L:Mail & Office,Claude Code,,120,,,0.5,done'));
      expect(csvCell('a"b'), '"a""b"');
      expect(csvCell('a,b'), '"a,b"');
      expect(csvCell('+1'), "'+1");
      expect(csvCell(null), '');

      final mailOnly = exportReport(
        store,
        fmt: 'csv',
        days: 7,
        group: 'mail',
        environment: env,
      );
      final mailLines = File(mailOnly)
          .readAsStringSync()
          .split('\r\n')
          .where((l) => l.isNotEmpty)
          .toList();
      expect(mailLines.length, 2);
      expect(mailLines.last, contains('Mail & Office'));

      final md = exportReport(store, days: 7, environment: env);
      expect(File(md).readAsStringSync(), contains('## By group'));
      expect(() => exportReport(store, fmt: 'pdf', environment: env), throwsA(isA<ReportError>()));
    });
  });
}
