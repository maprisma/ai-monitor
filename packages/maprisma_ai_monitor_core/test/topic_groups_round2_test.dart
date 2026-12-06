// Task 07 round 2 (§8): shared rules with the Omarchy plugin after cross-review.
import 'dart:convert';
import 'dart:io';

import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';
import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

Map<String, String> _env(Directory home) => {
  'HOME': home.path,
  'XDG_CONFIG_HOME': p.join(home.path, '.config'),
  'XDG_DATA_HOME': p.join(home.path, '.local', 'share'),
};

void main() {
  group('§8.10 topicKey equals Python store.topic_key()', () {
    // Expected values produced by Python 3.14 `store.topic_key()`.
    const cases = {
      'İstanbul Trip': 'i̇stanbul trip',
      'xİy': 'xi̇y',
      'ΣΊΣΥΦΟΣ': 'σίσυφοσ',
      'ᾼ': 'αι',
      'Straße': 'strasse',
      'Ა': 'ა', // Georgian Mtavruli (Dart's own tables are older)
      'Ϳ': 'ϳ',
      'Ԧ': 'ԧ',
      '  Hello   World ': 'hello world',
    };
    for (final e in cases.entries) {
      test(jsonEncode(e.key), () => expect(topicKey(e.key), e.value));
    }
  });

  group('§8.5–8.7 rule text, regex subset and subject', () {
    test('contains/is text is cleaned, regex is kept exactly', () {
      expect(cleanRuleText('  Anti \t gravity '), 'Anti gravity');
      expect(cleanRuleText(' a  b ', match: 'is'), 'a b');
      expect(cleanRuleText(' ^a  b ', match: 'regex'), ' ^a  b ');
      expect(cleanRuleText('a\u0001b', match: 'regex'), isNull);
      expect(cleanRuleText('', match: 'regex'), isNull);
      expect(cleanRuleText('x' * 81, match: 'regex'), isNull);
      final rule = GroupRule.tryCreate('title', 'regex', ' fix')!;
      expect(rule.text, ' fix');
    });

    test('nested quantifiers, possessive and big repeats are refused', () {
      for (final bad in [r'(a+)+', r'(?:a|b*)*', 'a*+', 'a{2,101}', r'[[:alpha:]]', r'\bx', r'(?=a)', 'a{3,2}']) {
        expect(isSharedRegexSubset(bad), isFalse, reason: bad);
      }
      for (final good in [r'(ab)+', r'a+?', r'[\d\-]', r'[a\]]', r'\/x', 'a{0,100}', 'a{5,}']) {
        expect(isSharedRegexSubset(good), good != r'[\d\-]', reason: good);
      }
    });

    test('regex subject is cut to 200 characters', () {
      final groups = TopicGroups.fromConfigValue({
        'version': 1,
        'groups': [
          {
            'id': 'a',
            'rules': [
              {'field': 'title', 'match': 'regex', 'text': r'z$'},
            ],
          },
        ],
      });
      expect(groups.groupOf(topic: 't', title: '${'x' * 150}z'), 'a');
      expect(groups.groupOf(topic: 't', title: '${'x' * 250}z'), uncategorisedGroupId);
    });
  });

  group('§8.2/§8.3/finding d: model changes', () {
    test('pinTopic validates before it changes anything', () {
      final g = TopicGroups.defaults().copy();
      g.pinTopic('Website', 'mail');
      expect(() => g.pinTopic('Website', 'g-00000000'), throwsA(isA<TopicGroupsError>()));
      expect(g.pinnedGroupOf('website'), 'mail');
    });

    test('at most 1000 pinned topics in all groups', () {
      final g = TopicGroups.defaults().copy();
      for (var i = 0; i < maxPinnedTopics; i++) {
        g.pinTopic('topic $i', i.isEven ? 'coding' : 'mail');
      }
      expect(g.pinnedCount, maxPinnedTopics);
      expect(() => g.pinTopic('one more', 'home'), throwsA(isA<TopicGroupsError>()));
      // Moving an already pinned topic is still allowed.
      g.pinTopic('topic 0', 'home');
      expect(g.pinnedGroupOf('topic 0'), 'home');
    });

    test('list limits on read: first 32 groups, 20 rules, 500 topics', () {
      final raw = {
        'version': 1,
        'groups': [
          for (var i = 0; i < 40; i++)
            {
              'id': 'g$i',
              'topics': [for (var t = 0; t < 600; t++) 'g$i t$t'],
              'rules': [
                for (var r = 0; r < 25; r++) {'field': 'topic', 'match': 'is', 'text': 'g$i r$r'},
              ],
            },
        ],
      };
      final g = TopicGroups.fromConfigValue(raw);
      expect(g.ids.length, 32);
      expect(g.groups.first.topics.length, 500);
      expect(g.groups.first.rules.length, 20);
      expect(g.groups.first.topics.last, 'g0 t499');
    });
  });

  group('config writes', () {
    late Directory home;
    late Map<String, String> env;

    setUp(() {
      home = createPrivateTempDirectory(prefix: 'aim-r2-cfg-');
      env = _env(home);
    });
    tearDown(() {
      if (home.existsSync()) home.deleteSync(recursive: true);
    });

    test('§8.1 every write takes the flock on config.json.lock', () async {
      final path = writeRetentionDays(90, environment: env);
      final lock = File('$path.lock');
      expect(lock.existsSync(), isTrue);
      expect(lock.statSync().mode & 0x1ff, 0x180);

      // Another process holds the lock for a while: the write waits for it.
      final holder = await Process.start('python3', [
        '-I',
        '-c',
        'import fcntl,sys,time\n'
            'f=open(sys.argv[1],"a")\n'
            'fcntl.flock(f,fcntl.LOCK_EX)\n'
            'print("held",flush=True)\n'
            'time.sleep(1.0)\n',
        lock.path,
      ]);
      await holder.stdout.transform(utf8.decoder).firstWhere((l) => l.contains('held'));
      final watch = Stopwatch()..start();
      writeRetentionDays(30, environment: env);
      watch.stop();
      await holder.exitCode;
      expect(watch.elapsedMilliseconds, greaterThan(500));
      expect(readConfig(environment: env)!['retention_days'], 30);
    });

    test('§8.1 a symlinked lock file is refused', () {
      final path = writeRetentionDays(90, environment: env);
      File('$path.lock').deleteSync();
      final target = File(p.join(home.path, 'elsewhere'))..writeAsStringSync('');
      Link('$path.lock').createSync(target.path);
      expect(() => writeRetentionDays(30, environment: env), throwsA(isA<SettingsError>()));
      expect(readConfig(environment: env)!['retention_days'], 90);
    });

    test('§8.2 a write over 64 KiB is refused and nothing is written', () {
      writeRetentionDays(90, environment: env);
      final before = File(defaultConfigPath(environment: env)).readAsStringSync();
      expect(
        () => updateTopicGroups(
          (g) {
            for (var i = 0; i < 990; i++) {
              final name = 'a long topic name to fill the settings file ${'$i'.padLeft(4, '0')}';
              g.pinTopic(name.padRight(58, 'x'), i.isEven ? 'coding' : 'mail');
            }
          },
          environment: env,
        ),
        throwsA(
          isA<SettingsError>().having((e) => e.message, 'message', contains('Too many topic groups')),
        ),
      );
      expect(File(defaultConfigPath(environment: env)).readAsStringSync(), before);
    });

    test('§8.3 an unknown version is used but only Reset changes it', () {
      writeConfig(
        (d) => d['topic_groups'] = {
          'version': 2,
          'groups': [
            {'id': 'mine', 'name': 'Mine', 'topics': ['x'], 'rules': []},
          ],
        },
        environment: env,
      );
      final g = readTopicGroups(environment: env);
      expect(g.newerVersion, isTrue);
      expect(g.groupOf(topic: 'X'), 'mine');
      expect(
        () => updateTopicGroups((g) => g.rename('mine', 'Other'), environment: env),
        throwsA(isA<SettingsError>().having((e) => e.message, 'message', contains('newer version'))),
      );
      expect(((readConfig(environment: env)!['topic_groups'] as Map)['version']), 2);
      resetTopicGroups(environment: env);
      expect(readTopicGroups(environment: env).isDefault, isTrue);
    });
  });

  group('store, reports and export', () {
    late Directory home;
    late Map<String, String> env;
    late int clockNow;

    Store makeStore() => openStore(
      dataDir: defaultDataDir(environment: env),
      environment: env,
      clock: () => clockNow,
    );

    setUp(() {
      home = createPrivateTempDirectory(prefix: 'aim-r2-store-');
      env = _env(home);
      clockNow = 1796500000;
    });
    tearDown(() {
      if (home.existsSync()) home.deleteSync(recursive: true);
    });

    test('§8.11 group rows: tokens 0 when none, top topics tie by topic_key', () {
      final store = makeStore();
      addTearDown(store.close);
      store.log('b', 'S', topic: 'Zeta code', agent: 'claude', durationMinutes: 3);
      store.log('a', 'S', topic: 'Alpha code', agent: 'claude', durationMinutes: 3);
      final rep = store.report(days: 7, groupBy: 'group');
      final coding = (rep['groups'] as List).cast<Map>().firstWhere((r) => r['key'] == 'coding');
      expect(coding['tokens'], 0);
      final topics = (coding['topics'] as List).cast<Map>();
      expect(topics.map((t) => t['topic_key']), ['alpha code', 'zeta code']);
    });

    test('§8.13 an unknown group id is an error', () {
      final store = makeStore();
      addTearDown(store.close);
      expect(() => store.report(days: 7, group: 'g-00000000'), throwsA(isA<StoreError>()));
    });

    test('finding c: 0-second works are not drawn in the weekly groups', () {
      final store = makeStore();
      addTearDown(store.close);
      store.log('Mail', 'S', topic: 'Email', agent: 'claude', durationMinutes: 0);
      store.log('Code', 'S', topic: 'Website', agent: 'claude', durationMinutes: 4);
      final st = statsReport(store, period: '7d');
      for (final week in (st['group_weekly'] as List).cast<Map>()) {
        for (final secs in (week['by_group'] as Map).values) {
          expect(secs, greaterThan(0), reason: '$week');
        }
      }
    });

    test('§8.12 Markdown export follows the filters; CSV cost and newlines', () {
      final store = makeStore();
      addTearDown(store.close);
      store.log('Code work', 'S', topic: 'Website', agent: 'claude', durationMinutes: 3, costUsd: 0.0000123);
      store.log('Mail work', 'S', topic: 'Email', agent: 'agy', durationMinutes: 2, costUsd: 12.5);

      final md = File(exportReport(store, days: 7, group: 'mail', environment: env)).readAsStringSync();
      expect(md, contains('Mail work'));
      expect(md, isNot(contains('Code work')));
      expect(md, contains(r'Filter: Group: Mail \& Office'));
      expect(md, contains('Works: 1'));

      final byAgent = File(exportReport(store, days: 7, agent: 'claude', environment: env)).readAsStringSync();
      expect(byAgent, contains('Code work'));
      expect(byAgent, isNot(contains('Mail work')));

      expect(csvCell(0.0000123), '0.000012');
      expect(csvCell(12.5), '12.5');
      expect(csvCell(1e-7), '0');
      expect(csvCell(100.0), '100');
      expect(csvCell('a\nb'), '"a\nb"');
    });

    test('§8.16 the matcher is built once per config content', () {
      final resolver = TopicGroupResolver();
      final cfg = <String, Object?>{
        'topic_groups': {
          'version': 1,
          'groups': [
            {'id': 'a', 'rules': [{'field': 'topic', 'match': 'regex', 'text': 'x'}]},
          ],
        },
      };
      final first = resolver.updateFromConfig(cfg);
      final second = resolver.updateFromConfig(jsonDecode(jsonEncode(cfg)) as Map<String, Object?>);
      expect(identical(first, second), isTrue);
      final changed = resolver.updateFromConfig(<String, Object?>{});
      expect(identical(first, changed), isFalse);
    });
  });
}
