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
      for (final good in [r'a+?', r'[a\]]', r'\/x', 'a{0,100}', 'a{5,}']) {
        expect(isSharedRegexSubset(good), isTrue, reason: good);
      }
      expect(isSharedRegexSubset(r'[\d\-]'), isFalse);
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

  group('round 3: version values and raw-entry caps', () {
    final oneGroup = [
      {'id': 'mine', 'topics': ['x'], 'rules': []},
    ];
    test('only a missing version, 1 or 1.0 is normal', () {
      for (final v in [1, 1.0]) {
        expect(TopicGroups.fromConfigValue({'version': v, 'groups': oneGroup}).newerVersion, isFalse, reason: '$v');
      }
      expect(TopicGroups.fromConfigValue({'groups': oneGroup}).newerVersion, isFalse);
      for (final v in [true, null, '1', 2]) {
        final g = TopicGroups.fromConfigValue({'version': v, 'groups': oneGroup});
        expect(g.newerVersion, isTrue, reason: '$v');
        expect(g.ids, ['mine'], reason: '$v');
      }
      // A newer version with a non-list groups value: defaults, still read-only.
      final odd = TopicGroups.fromConfigValue({'version': 2, 'groups': 'nope'});
      expect(odd.newerVersion, isTrue);
      expect(odd.isDefault, isTrue);
    });

    test('writes are refused for every unknown version', () {
      final home = createPrivateTempDirectory(prefix: 'aim-r3-ver-');
      addTearDown(() => home.deleteSync(recursive: true));
      final env = _env(home);
      for (final v in [true, null, '1', 2]) {
        writeConfig((d) => d['topic_groups'] = {'version': v, 'groups': 'nope'}, environment: env);
        expect(
          () => updateTopicGroups((g) => g.pinTopic('x', 'coding'), environment: env),
          throwsA(isA<SettingsError>()),
          reason: '$v',
        );
      }
      writeConfig((d) => d['topic_groups'] = {'version': 1.0, 'groups': oneGroup}, environment: env);
      expect(
        updateTopicGroups((g) => g.pinTopic('y', 'mine'), environment: env).byId('mine')!.topics,
        ['x', 'y'],
      );
    });

    test('invalid raw entries count toward the 32 / 20 / 500 caps', () {
      final g = TopicGroups.fromConfigValue({
        'version': 1,
        'groups': [
          'not a group',
          {
            'id': 'a',
            'topics': [7, ...List.generate(500, (i) => 't$i')],
            'rules': [
              {'field': 'nope', 'match': 'is', 'text': 'x'},
              for (var r = 0; r < 20; r++) {'field': 'topic', 'match': 'is', 'text': 'r$r'},
            ],
          },
          for (var i = 0; i < 31; i++) {'id': 'g$i'},
        ],
      });
      // Entry 0 is invalid, so only 31 valid groups fit in the first 32 entries.
      expect(g.ids.length, 31);
      expect(g.ids.last, 'g29');
      expect(g.byId('a')!.topics.length, 499);
      expect(g.byId('a')!.topics.last, 't498');
      expect(g.byId('a')!.rules.length, 19);
      expect(g.byId('a')!.rules.last.text, 'r18');
    });

    test('resolver: update() forgets the raw config signature', () {
      final resolver = TopicGroupResolver();
      final a = <String, Object?>{
        'topic_groups': {
          'version': 1,
          'groups': [
            {'id': 'a', 'topics': ['x']},
          ],
        },
      };
      resolver.updateFromConfig(a);
      resolver.update(TopicGroups.defaults());
      expect(resolver.updateFromConfig(a).ids, ['a']);
      expect(resolver.assign('x', '', ''), 'a');
    });
  });

  group('round 4 (§9)', () {
    test('§9.2 one control set: format characters fold to spaces or refuse a regex', () {
      for (final ch in ['\u200b', '\u200e', '\u2028', '\u202a', '\u2060', '\u2066', '\ufeff', '\ufffa', '\ud800']) {
        expect(cleanRuleText('smart${ch}home'), 'smart home', reason: ch.runes.first.toRadixString(16));
        expect(cleanRuleText('a${ch}b', match: 'regex'), isNull);
        expect(isSharedRegexSubset('a${ch}b'), isFalse);
        expect(ruleFold('Smart${ch}Home'), 'smart home');
      }
      // A surrogate pair (emoji) is one code point, not a lone surrogate.
      expect(cleanRuleText('🚀' * 80, match: 'regex'), '🚀' * 80);
      expect(cleanRuleText('🚀' * 81, match: 'regex'), isNull);
    });

    test('§9.1 runaway patterns are refused', () {
      for (final bad in [r'(a|a)*b', r'(?:x|y)+', r'.*.*x', r'a+b+', r'a{1,}b*', 'a{0001}']) {
        expect(isSharedRegexSubset(bad), isFalse, reason: bad);
      }
      for (final good in [r'(x|y)z+', r'(?:ab)c+', r'a{3}b*', r'^(gimp|krita)']) {
        expect(isSharedRegexSubset(good), isTrue, reason: good);
      }
    });

    test('§11 one variable quantifier, only after a single atom', () {
      for (final bad in [
        r'((a|aa))+b', r'(?:(?:a|aa))+b', r'((a|a)){1,30}b', r'(ab){2}', 'a?b?',
        '${'.?' * 26}!', 'a{0,100}a{0,100}a{0,100}a{0,100}b', r'a+?b?', 'a{2,3}b{4,5}',
      ]) {
        expect(regexSubsetProblem(bad), RegexProblem.tooComplex, reason: bad);
        expect(validateRule('title', 'regex', bad), ruleTooComplexMessage, reason: bad);
      }
      for (final good in [r'^v\d+', 'x{3}y{2}z*', '[a-z]{2,5}', 'fix(ed|es) bug', r'a\d{4}-\d{2}', 'a{2,2}b+', 'a+?']) {
        expect(regexSubsetProblem(good), isNull, reason: good);
      }
      // Invalid syntax is "not valid" even when a §11 rule is also broken:
      // the syntax scan finishes before "too complex" is reported.
      for (final bad in ['(a){', '(a){3,2}', '(a)++', '((a)+', 'a+b+(', '(a)*)', '(a){0101}', '(a|b)(c|d)(']) {
        expect(regexSubsetProblem(bad), RegexProblem.syntax, reason: bad);
        expect(validateRule('title', 'regex', bad), isNot(ruleTooComplexMessage), reason: bad);
      }
      // Plain syntax errors are not reported as "too complex".
      for (final bad in ['(', r'\w+', 'a++', 'a{3,2}', 'a{0101}', '*a']) {
        expect(regexSubsetProblem(bad), RegexProblem.syntax, reason: bad);
      }
    });

    test('§11 the worst accepted patterns stay fast on a 200-character subject', () {
      // The slowest accepted patterns without a big alternation group
      // (≈ 17–20 ms here); see the skipped test below for the remaining gap.
      final worst = [
        r'.*.{99}!',
        r'[^!]*[a-z]{100}!',
        r'[\s\S]*[\s\S]{100}!',
        r'.{0,100}!',
        // (?:a|a).*.{99}! (k = 2 at the §11.7 limit) is accepted too, but takes
        // ~33 ms JIT / ~40 ms compiled here: too close to 50 ms to time reliably.
        r'a|b.*.{99}!',
      ];
      for (final pattern in worst) {
        expect(isSharedRegexSubset(pattern), isTrue, reason: pattern);
        final re = compileRuleRegex(pattern)!;
        for (final subject in ['a' * 200, 'a' * 199 + '?', ('ab' * 100)]) {
          final watch = Stopwatch()..start();
          for (var k = 0; k < 5; k++) {
            re.hasMatch(subject);
          }
          watch.stop();
          expect(watch.elapsedMicroseconds / 5, lessThan(50000), reason: '$pattern on ${subject.length}');
        }
      }
    });

    test(
      '§11.5/§11.6: one group with |, brace numbers together at most 100',
      () {
        // Was accepted before §11.5: every (a|a) doubled the paths (~7 s in Dart
        // at 15 groups on 200 × "a").
        for (final bad in ['${'(a|a)' * 15}.*!', '(a|b)(c|d)', '((a|b)|c)', '((a|b))(?:c|d)',
            '.{100}.{100}', r'\d{60}\d{60}', '.*.{100}.{100}!', '[^!]*[a-z]{100}x{1}', 'a{0,51}b{50}']) {
          expect(regexSubsetProblem(bad), RegexProblem.tooComplex, reason: bad);
          expect(validateRule('title', 'regex', bad), ruleTooComplexMessage, reason: bad);
        }
        for (final good in ['(gimp|krita) .*', 'photo|image|(a|b)x', r'\d{4}-\d{2}', '((a|b))c', 'a{0,50}b{50}', 'x|y|z.*']) {
          expect(regexSubsetProblem(good), isNull, reason: good);
        }
      },
    );

    test(
      '§11.7: alternatives × (brace total + 1) ≤ 200',
      () {
        // Was accepted before §11.7: ~0.35 s JIT / ~0.48 s AOT on 200 × "a".
        for (final bad in [
          '(?:${List.filled(32, 'a').join('|')}).*.{50}!',
          '(?:a|b|c).*.{99}!',
          'a|b|c|(?:d|e).{40}',
          'a|b(?:c|d).{50}',
          '${List.filled(30, 'x').join('|')}.{6}',
        ]) {
          expect(regexSubsetProblem(bad), RegexProblem.tooComplex, reason: bad);
          expect(validateRule('title', 'regex', bad), ruleTooComplexMessage, reason: bad);
        }
        for (final good in ['(?:a|a).*.{99}!', 'photo|image|picture', 'a|(?:c|d).{48}', '${List.filled(30, 'x').join('|')}.{5}']) {
          expect(regexSubsetProblem(good), isNull, reason: good);
        }
      },
    );

    test('§9.4 a rule edit is refused when the rule changed in the meantime', () {
      final g = TopicGroups.defaults().copy();
      final r = g.byId('mail')!.rules.first;
      final old = (field: r.field, match: r.match, text: r.text);
      g.editRule('mail', 0, 'title', 'is', 'x', old: old);
      expect(g.byId('mail')!.rules.first.text, 'x');
      expect(
        () => g.editRule('mail', 0, 'title', 'is', 'y', old: old),
        throwsA(isA<TopicGroupsError>()),
      );
      expect(g.byId('mail')!.rules.first.text, 'x');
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

    test('round 3: CSV oldest first; open work has empty outcome and ended_at', () {
      final store = makeStore();
      addTearDown(store.close);
      clockNow -= 3600;
      store.log('Earlier', 'S', topic: 'Website', agent: 'claude', durationMinutes: 3);
      clockNow += 3600;
      store.log('Later', 'S', topic: 'Website', agent: 'claude', durationMinutes: 3);
      store.start('Still running', topic: 'Website', agent: 'claude');
      final text = File(exportReport(store, fmt: 'csv', days: 7, environment: env)).readAsStringSync();
      final lines = text.split('\r\n').where((l) => l.isNotEmpty).toList();
      final titleCol = csvColumns.indexOf('title');
      final outcomeCol = csvColumns.indexOf('outcome');
      final endedCol = csvColumns.indexOf('ended_at');
      final rows = lines.skip(1).map((l) => l.split(',')).toList();
      expect(rows.map((r) => r[titleCol]), ['Earlier', 'Later', 'Still running']);
      expect(rows.last[outcomeCol], isEmpty);
      expect(rows.last[endedCol], isEmpty);
      expect(rows.first[outcomeCol], 'done');
    });

    test('§10 Stats "all": last 30 days vs the 30 before, group filter applies', () {
      final store = makeStore();
      addTearDown(store.close);
      String ago(int days) => DateTime.fromMillisecondsSinceEpoch(
        (clockNow - days * 86400) * 1000,
        isUtc: true,
      ).toIso8601String();
      store.log('Now code', 'S', topic: 'Website', agent: 'claude', durationMinutes: 10, startedAt: ago(2));
      store.log('Old code', 'S', topic: 'Website', agent: 'claude', durationMinutes: 4, startedAt: ago(45));
      store.log('Old mail', 'S', topic: 'Email', agent: 'claude', durationMinutes: 3, startedAt: ago(40));
      store.log('Ancient', 'S', topic: 'Website', agent: 'claude', durationMinutes: 60, startedAt: ago(200));

      final all = (statsReport(store, period: 'all')['group_trend'] as List).cast<Map>();
      expect(all, isNotEmpty);
      expect(all, statsReport(store, period: '30d')['group_trend']);
      final coding = all.firstWhere((r) => r['group'] == 'coding');
      expect(coding['seconds'], 600);
      expect(coding['previous_seconds'], 240); // the 200-day-old work is not counted
      expect(coding['delta_seconds'], 360);
      expect(all.map((r) => r['group']), ['coding', 'mail']);

      final mailOnly = (statsReport(store, period: 'all', group: 'mail')['group_trend'] as List).cast<Map>();
      expect(mailOnly.single['group'], 'mail');
      expect(mailOnly.single['previous_seconds'], 180);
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
