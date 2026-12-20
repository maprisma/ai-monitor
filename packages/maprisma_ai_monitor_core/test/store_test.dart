import 'dart:convert';
import 'dart:io';

import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';
import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Directory tempHome;
  late Map<String, String> env;
  late String dataDir;
  late int clockNow;

  Store makeStore({
    String? dir,
    String? procRoot,
    int? expectedUid,
    Map<int, SchemaMigration>? migrations,
    int targetSchemaVersion = schemaVersion,
  }) => openStore(
    dataDir: dir ?? dataDir,
    environment: env,
    clock: () => clockNow,
    procRoot: procRoot ?? '/proc',
    expectedUid: expectedUid,
    migrations: migrations,
    targetSchemaVersion: targetSchemaVersion,
  );

  setUp(() {
    tempHome = createPrivateTempDirectory(prefix: 'aim-store-test-');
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

  group('File security, permissions, and migrations', () {
    test('default location, 0700/0600 modes, WAL, user_version=6', () {
      final store = makeStore();
      addTearDown(store.close);
      expect(store.dataDir, dataDir);
      expect(fileIdentity(dataDir, noFollow: true)!.mode & 0xfff, 0x1c0);
      expect(fileIdentity(store.dbPath, noFollow: true)!.mode & 0xfff, 0x180);
      expect(store.userVersion, 6);
      store.start('Check WAL');
      final walInfo = fileIdentity('${store.dbPath}-wal', noFollow: true);
      if (walInfo != null) {
        expect(walInfo.mode & 0xfff, 0x180);
      }
    });

    test('existing readable dir and loose DB file are tightened to 0700/0600', () {
      Directory(dataDir).createSync(recursive: true);
      chmodPath(dataDir, 0x1ed); // 0755
      final dbPath = p.join(dataDir, dbFileName);
      File(dbPath).writeAsBytesSync(const <int>[]);
      chmodPath(dbPath, 0x1a4); // 0644

      final store = makeStore();
      addTearDown(store.close);
      expect(fileIdentity(dataDir, noFollow: true)!.mode & 0xfff, 0x1c0);
      expect(fileIdentity(dbPath, noFollow: true)!.mode & 0xfff, 0x180);
    });

    test('refuses symlinked, group-writable, foreign, or non-dir data dir', () {
      final realDir = Directory(p.join(tempHome.path, 'real'))..createSync();
      Directory(p.dirname(dataDir)).createSync(recursive: true);
      Link(dataDir).createSync(realDir.path);
      expect(() => makeStore(), throwsA(isA<StoreError>()));
      Link(dataDir).deleteSync();

      File(dataDir).writeAsStringSync('not a dir');
      expect(() => makeStore(), throwsA(isA<StoreError>()));
      File(dataDir).deleteSync();

      Directory(dataDir).createSync();
      chmodPath(dataDir, 0x1f8); // 0770
      expect(() => makeStore(), throwsA(isA<StoreError>()));

      chmodPath(dataDir, 0x1c0);
      expect(
        () => makeStore(expectedUid: fileOwnerUid + 1),
        throwsA(isA<StoreError>()),
      );
    });

    test('refuses symlinked or corrupt database and symlinked WAL', () {
      Directory(dataDir).createSync(recursive: true);
      chmodPath(dataDir, 0x1c0);
      final target = File(p.join(tempHome.path, 'other.db'))..writeAsBytesSync(const []);
      final dbPath = p.join(dataDir, dbFileName);
      Link(dbPath).createSync(target.path);
      expect(() => makeStore(), throwsA(isA<StoreError>()));
      Link(dbPath).deleteSync();

      File(dbPath).writeAsStringSync('this is definitely not sqlite');
      chmodPath(dbPath, 0x180);
      expect(() => makeStore(), throwsA(isA<StoreError>()));
      File(dbPath).deleteSync();

      final s = makeStore();
      s.close();
      final wal = '$dbPath-wal';
      if (File(wal).existsSync()) File(wal).deleteSync();
      Link(wal).createSync(target.path);
      expect(() => makeStore(), throwsA(isA<StoreError>()));
      Link(wal).deleteSync();
    });

    test('closed store raises StoreError', () {
      final store = makeStore();
      store.close();
      expect(() => store.active(), throwsA(isA<StoreError>()));
    });

    test('additive migrations v1 -> v6 and forward compatibility with v99', () {
      // Create a v1 database manually with a legacy raw client name.
      final dir = preparePrivateDir(dataDir);
      final dbPath = prepareDbFiles(dir);
      final rawDb = sqlite3.open(dbPath);
      defaultMigrations[1]!(rawDb);
      rawDb.execute('PRAGMA user_version = 1');
      rawDb.execute(
        "INSERT INTO works (id, title, topic, status, agent, started_at, updated_at, active_seconds) "
        "VALUES ('w-1', 'Legacy task', 'Docs', 'done', 'claude-code', "
        "'2026-12-05T10:00:00Z', '2026-12-05T10:05:00Z', 300)",
      );
      rawDb.dispose();

      final store = makeStore();
      expect(store.userVersion, 6);
      final work = store.get('w-1')!;
      expect(work['agent'], 'Claude Code');
      expect(work['billing'], isNull);
      expect(work['repo_name'], isNull);
      expect(work['repo_branch'], isNull);
      expect(work['git_base_sha'], isNull);
      expect(work['git_head_sha'], isNull);
      expect(work['github_url'], isNull);
      expect(work['cache_read_tokens'], isNull);
      expect(work['cache_write_tokens'], isNull);
      expect(work['reasoning_tokens'], isNull);
      expect(work['revision'], 0);
      store.close();

      // Upgrade user_version to 99 (simulating a newer future version) and verify open as-is.
      final futureDb = sqlite3.open(dbPath);
      expect(
        futureDb.select(
          "SELECT name FROM sqlite_master WHERE type='table' AND name='session_links'",
        ),
        isNotEmpty,
      );
      futureDb.execute('ALTER TABLE works ADD COLUMN future_col TEXT');
      futureDb.execute('PRAGMA user_version = 99');
      futureDb.dispose();

      final reopened = makeStore();
      addTearDown(reopened.close);
      expect(reopened.userVersion, 99);
      expect(reopened.get('w-1')!['title'], 'Legacy task');
    });

    test('explicit targetSchemaVersion=2 does not add revision column or trigger', () {
      final store = makeStore(targetSchemaVersion: 2);
      addTearDown(store.close);
      expect(store.userVersion, 2);
      final check = sqlite3.open(store.dbPath);
      try {
        final cols = check
            .select('PRAGMA table_info(works)')
            .map((r) => r['name']?.toString())
            .toSet();
        expect(cols.contains('revision'), isFalse);
        final trigs = check.select(
          "SELECT 1 FROM sqlite_master WHERE type='trigger' AND name='works_bump_revision'",
        );
        expect(trigs, isEmpty);
      } finally {
        check.dispose();
      }
    });

    test('v5 database upgrades to v6 adding revision and trigger; future DB without revision stays untouched', () {
      final dir = preparePrivateDir(dataDir);
      final dbPath = prepareDbFiles(dir);
      final raw = sqlite3.open(dbPath);
      for (var step = 1; step <= 5; step++) {
        defaultMigrations[step]!(raw);
      }
      raw.execute('PRAGMA user_version = 5');
      raw.dispose();

      final upgraded = makeStore();
      expect(upgraded.userVersion, 6);
      upgraded.close();
      final verify = sqlite3.open(dbPath);
      try {
        final cols = verify
            .select('PRAGMA table_info(works)')
            .map((r) => r['name']?.toString())
            .toSet();
        expect(cols.contains('revision'), isTrue);
        final trigs = verify.select(
          "SELECT 1 FROM sqlite_master WHERE type='trigger' AND name='works_bump_revision'",
        );
        expect(trigs, isNotEmpty);
      } finally {
        verify.dispose();
      }

      // Future v99 DB lacking revision must NOT be mutated on open.
      final futDir = preparePrivateDir(p.join(tempHome.path, 'future-store'));
      final futDbPath = prepareDbFiles(futDir);
      final futRaw = sqlite3.open(futDbPath);
      for (var step = 1; step <= 5; step++) {
        defaultMigrations[step]!(futRaw);
      }
      futRaw.execute('PRAGMA user_version = 99');
      futRaw.dispose();

      final futStore = makeStore(dir: futDir);
      expect(futStore.userVersion, 99);
      futStore.close();
      final futVerify = sqlite3.open(futDbPath);
      try {
        final cols = futVerify
            .select('PRAGMA table_info(works)')
            .map((r) => r['name']?.toString())
            .toSet();
        expect(cols.contains('revision'), isFalse);
      } finally {
        futVerify.dispose();
      }
    });

    test('custom migration hook runs additive steps in order', () {
      final ran = <int>[];
      final custom = Map<int, SchemaMigration>.from(defaultMigrations);
      custom[7] = (db) {
        ran.add(7);
        db.execute('ALTER TABLE works ADD COLUMN extra_test TEXT');
      };
      final store = makeStore(migrations: custom, targetSchemaVersion: 7);
      addTearDown(store.close);
      expect(ran, [7]);
      expect(store.userVersion, 7);
    });
  });

  group('Work lifecycle, timing, notes, highlights, and billing', () {
    test('active_seconds tracks active time minus paused time and finish while paused', () {
      final store = makeStore();
      addTearDown(store.close);

      final w = store.start('Draft newsletter', topic: 'Newsletter', agent: 'claude-code');
      expect(w['id'].toString(), matches(RegExp(r'^w-\d{8}-\d{6}-[0-9a-f]{6}$')));
      expect(w['agent'], 'Claude Code');
      expect(w['active_seconds'], 0);

      clockNow += 120;
      expect(store.active().first['active_seconds'], 120);

      final paused = store.update(workId: w['id'], status: 'paused', note: 'coffee break');
      expect(paused['status'], 'paused');
      expect(paused['active_seconds'], 120);

      clockNow += 600; // paused time must not count
      expect(store.active().first['active_seconds'], 120);

      final resumed = store.update(workId: w['id'], status: 'active');
      expect(resumed['status'], 'active');
      clockNow += 60;

      final done = store.finish(workId: w['id'], summary: 'Finished the draft.');
      expect(done['status'], 'done');
      expect(done['outcome'], 'done');
      expect(done['active_seconds'], 180);

      // Finish while paused + duration override clamped
      final w2 = store.start('Short check');
      clockNow += 90;
      store.update(workId: w2['id'], status: 'paused');
      clockNow += 500;
      final done2 = store.finish(
        workId: w2['id'],
        summary: 'Done while paused.',
        durationMinutes: 99999,
      );
      expect(done2['active_seconds'], maxDurationMinutes * 60);
    });

    test('title and summary required, default topic, invalid numbers rejected', () {
      final store = makeStore();
      addTearDown(store.close);
      expect(() => store.start('   '), throwsA(isA<StoreError>()));
      final w = store.start('Task without topic');
      expect(w['topic'], 'General');
      expect(() => store.finish(workId: w['id'], summary: '  '), throwsA(isA<StoreError>()));
      expect(
        () => store.update(workId: w['id'], inputTokens: -1),
        throwsA(isA<StoreError>()),
      );
      expect(
        () => store.update(workId: w['id'], costUsd: double.nan),
        throwsA(isA<StoreError>()),
      );
      expect(
        () => store.update(workId: w['id'], outputTokens: true),
        throwsA(isA<StoreError>()),
      );
    });

    test('notes capped at 50 keeping start and newest; highlights newest 12, tags oldest 12', () {
      final store = makeStore();
      addTearDown(store.close);
      final w = store.start('Long work', tags: ['t0', 'T0', 't1']);
      for (var i = 0; i < 60; i++) {
        store.update(
          workId: w['id'],
          note: 'step $i',
          addHighlights: ['h$i'],
          addTags: ['tag$i'],
        );
      }
      final loaded = store.get(w['id'])!;
      final notes = (loaded['notes'] as List).cast<Map<String, Object?>>();
      expect(notes.length, notesPerWork);
      expect(notes.first['kind'], 'start');
      expect(notes.last['text'], 'step 59');

      final highlights = (loaded['highlights'] as List).cast<String>();
      expect(highlights.length, maxHighlights);
      expect(highlights.first, 'h48');
      expect(highlights.last, 'h59');

      final tags = (loaded['tags'] as List).cast<String>();
      expect(tags.length, maxTags);
      expect(tags.first, 't0');
    });

    test('log validates future started_at and copies billing snapshot at creation time', () {
      writeBilling('claude', type: 'subscription', plan: 'Claude Max', environment: env);
      final store = makeStore();
      addTearDown(store.close);

      final logged = store.log(
        'Plan trip',
        'Picked hotels and train connections.',
        agent: 'claude-code',
        durationMinutes: 15,
      );
      expect(logged['billing'], 'subscription');
      expect(logged['billing_plan'], 'Claude Max');
      expect(logged['active_seconds'], 900);

      // Changing billing later does not rewrite history.
      writeBilling('claude', type: 'per_use', environment: env);
      expect(store.get(logged['id'])!['billing'], 'subscription');

      // Future started_at rejected.
      final futureIso = DateTime.fromMillisecondsSinceEpoch(
        (clockNow + 3600) * 1000,
        isUtc: true,
      ).toIso8601String();
      expect(
        () => store.log('Future', 'Nope', startedAt: futureIso),
        throwsA(isA<StoreError>()),
      );
    });
  });

  group('Owner isolation & Known Low #3 (strict owner_starttime)', () {
    test('explicit foreign ID and unknown ID return identical error without leaking details', () {
      final store = makeStore();
      addTearDown(store.close);

      final w1 = store.start('Secret A', ownerPid: 1001, ownerStarttime: 5000);
      store.start('Secret B', ownerPid: 1002, ownerStarttime: 6000);

      StoreError? errForeign;
      StoreError? errUnknown;
      try {
        store.update(workId: w1['id'], note: 'peek', ownerPid: 1002, ownerStarttime: 6000);
      } on StoreError catch (e) {
        errForeign = e;
      }
      try {
        store.update(workId: 'w-does-not-exist', note: 'peek', ownerPid: 1002, ownerStarttime: 6000);
      } on StoreError catch (e) {
        errUnknown = e;
      }
      expect(errForeign, isNotNull);
      expect(errUnknown, isNotNull);
      expect(errForeign!.message, errUnknown!.message);
      expect(errForeign.message, isNot(contains('Secret A')));

      // Known Low #3: missing ownerStarttime (null) must NOT match a row that has owner_starttime!
      expect(
        () => store.update(workId: w1['id'], note: 'hijack', ownerPid: 1001, ownerStarttime: null),
        throwsA(
          isA<StoreError>().having(
            (e) => e.message,
            'message',
            'That work was not started in this connection.',
          ),
        ),
      );
      expect(
        () => store.finish(summary: 'hijack', ownerPid: 1001, ownerStarttime: null),
        throwsA(isA<StoreError>()),
      );

      // Muted topic cannot delete another connection's work.
      writeMutedTopic('Private', mute: true, environment: env);
      expect(
        () => store.update(workId: w1['id'], topic: 'Private', ownerPid: 1002, ownerStarttime: 6000),
        throwsA(
          isA<StoreError>().having((e) => e is TopicMuted, 'isTopicMuted', isFalse),
        ),
      );
      expect(store.get(w1['id']), isNotNull);
    });

    test('no open work for connection lists nothing of other connections', () {
      final store = makeStore();
      addTearDown(store.close);
      store.start('Other Work', ownerPid: 1001, ownerStarttime: 5000);
      expect(
        () => store.finish(summary: 'Done', ownerPid: 9999, ownerStarttime: 1234),
        throwsA(
          isA<StoreError>().having((e) => e.message, 'message', isNot(contains('Other Work'))),
        ),
      );
    });
  });

  group('List, filters, report, auto-close, prune, clearAll, and muted topics', () {
    test('query LIKE escaping, loose topic filter, and report without cutoff', () {
      writeBilling('claude', type: 'subscription', plan: 'Pro', environment: env);
      final store = makeStore();
      addTearDown(store.close);

      store.log(
        'Fix 100% of _wild_ bugs',
        'Escaped wildcards cleanly.',
        topic: 'Q&A',
        agent: 'Claude Code',
        durationMinutes: 10,
        inputTokens: 1000,
        outputTokens: 500,
        costUsd: 0.25,
      );
      // Old work 400 days ago
      clockNow -= 400 * 86400;
      store.log('Very old task', 'Archived.', topic: 'Archive', durationMinutes: 20);
      clockNow += 400 * 86400;

      expect(store.list(query: '100%').length, 1);
      expect(store.list(query: '_wild_').length, 1);
      expect(store.list(topic: 'QA').length, 1); // loose filter matches Q&A
      expect(store.list(limit: 999).length, 1); // 400d old is outside default 7d

      final repAll = store.report(days: null, groupBy: 'topic');
      expect((repAll['totals'] as Map)['works'], 2);
      expect((repAll['period'] as Map)['days'], isNull);
      final byBilling = (repAll['by_billing'] as List).cast<Map<String, Object?>>();
      expect(byBilling.any((b) => b['key'] == 'subscription' && b['plan'] == 'Pro'), isTrue);

      final md = store.reportMarkdown(repAll);
      expect(md, contains('Period: everything kept'));
      expect(md, contains(r'Q\&A'));
    });

    test('autoCloseOwned and autoCloseOrphans with fake /proc', () {
      final fakeProc = Directory(p.join(tempHome.path, 'fake_proc'))..createSync();
      // Alive PID 2001 with starttime 777
      Directory(p.join(fakeProc.path, '2001')).createSync();
      File(p.join(fakeProc.path, '2001', 'stat')).writeAsStringSync(
        '2001 (agent (v2)) S 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 777 0 0\n',
      );
      // Zombie PID 2002 with starttime 888
      Directory(p.join(fakeProc.path, '2002')).createSync();
      File(p.join(fakeProc.path, '2002', 'stat')).writeAsStringSync(
        '2002 (agent) Z 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 888 0 0\n',
      );

      final store = makeStore(procRoot: fakeProc.path);
      addTearDown(store.close);

      final wAlive = store.start('Alive work', ownerPid: 2001, ownerStarttime: 777);
      final wZombie = store.start('Zombie work', ownerPid: 2002, ownerStarttime: 888);
      final wDead = store.start('Dead work', ownerPid: 2003, ownerStarttime: 999);

      clockNow += 300;
      expect(store.autoCloseOrphans(), 2);
      expect(store.get(wAlive['id'])!['status'], 'active');
      expect(store.get(wZombie['id'])!['outcome'], 'auto_closed');
      expect(store.get(wZombie['id'])!['active_seconds'], 0); // orphans do not fold elapsed
      expect(store.get(wDead['id'])!['outcome'], 'auto_closed');

      expect(store.autoCloseOwned(2001, 777), 1);
      final closedAlive = store.get(wAlive['id'])!;
      expect(closedAlive['outcome'], 'auto_closed');
      expect(closedAlive['active_seconds'], 300); // owned folds elapsed to now

      // Real /proc/self/stat sanity check
      expect(ownStarttime(), isNotNull);
    });

    test('prune respects retention, skips on unusable config, and clearAll wipes DB bytes', () {
      final store = makeStore();
      addTearDown(store.close);

      clockNow -= 100 * 86400;
      store.log('Old Secret Marker 987654', 'Sensitive old note.', durationMinutes: 5);
      clockNow += 100 * 86400;
      store.log('Recent Secret Marker 123456', 'Recent note.', durationMinutes: 5);
      store.start('Still running task');

      writeRetentionDays(30, environment: env);
      expect(store.prune(), 1);
      expect(store.getMeta('last_prune'), isNotNull);

      expect(store.clearAll(), 1);
      expect(store.active().length, 1);
      final dbBytes = File(store.dbPath).readAsBytesSync();
      final dbText = latin1.decode(dbBytes);
      expect(dbText, isNot(contains('Recent Secret Marker 123456')));
    });

    test('muted topics block start/log, delete on update/finish/auto-close, and deleteTopic', () {
      final store = makeStore();
      addTearDown(store.close);

      writeMutedTopic('Straße', mute: true, environment: env);
      expect(() => store.start('Test', topic: 'STRASSE'), throwsA(isA<TopicMuted>()));
      expect(() => store.log('Test', 'Sum', topic: 'straße'), throwsA(isA<TopicMuted>()));

      // Start unmuted, then mute before finish -> work is deleted!
      final w = store.start('Started early', topic: 'Q&A');
      writeMutedTopic('Q&A', mute: true, environment: env);
      expect(
        () => store.finish(workId: w['id'], summary: 'Done'),
        throwsA(isA<TopicMuted>()),
      );
      expect(store.get(w['id']), isNull);

      // Exactness: muting Q&A does not mute QA; markup-only topic '<>' works end-to-end.
      final qa = store.log('QA item', 'Summary', topic: 'QA');
      final markup = store.log('Markup item', 'Summary', topic: '<>');
      expect(qa['topic'], 'QA');
      expect(markup['topic'], '<>');

      final counts = store.topicCounts();
      expect(counts.any((c) => c['key'] == '<>' && c['works'] == 1), isTrue);
      expect(() => store.deleteTopic('<>'), throwsA(isA<StoreError>()));
      expect(store.deleteTopic('<>', confirm: true), 1);
      expect(store.get(markup['id']), isNull);
      expect(store.get(qa['id']), isNotNull);
    });
  });

  group('Cross-compatibility with omarchy-ai-monitor Python plugin', () {
    test('Python store.py and Dart Store share DB, schema v3, and topic_key identically', () {
      const pyScripts = '/mnt/Data/Projects/omarchy-ai-monitor/scripts';
      if (!File('$pyScripts/store.py').existsSync()) {
        return; // Skip gracefully if plugin checkout is absent.
      }

      // 1. Python creates DB, writes works, and computes topic_keys.
      final pyCreate = Process.runSync(
        'python3',
        [
          '-c',
          '''
import json, sys
sys.path.insert(0, "$pyScripts")
import store
s = store.open_store("$dataDir")
w = s.log("Python work", "Written by the Omarchy plugin.", topic="Straße & Q&A", agent="claude-code", duration_minutes=12)
keys = {t: store.topic_key(t) for t in ["Straße", "STRASSE", "Q&A", "QA", "<>", "  Tax  2026 ", "password=secret", ""]}
s.close()
print(json.dumps({"id": w["id"], "keys": keys}))
''',
        ],
        environment: env,
      );
      expect(pyCreate.exitCode, 0, reason: pyCreate.stderr.toString());
      final pyOut = jsonDecode(pyCreate.stdout.toString()) as Map<String, dynamic>;
      final pyKeys = (pyOut['keys'] as Map).cast<String, String>();

      // Verify exact byte-for-byte topicKey parity with Python.
      for (final entry in pyKeys.entries) {
        expect(topicKey(entry.key), entry.value, reason: 'topicKey mismatch for ${entry.key}');
      }

      // 2. Dart opens the Python-created DB, reads it, and writes a Dart work.
      final dartStore = makeStore();
      final readFromPy = dartStore.get(pyOut['id'] as String)!;
      expect(readFromPy['title'], 'Python work');
      expect(readFromPy['agent'], 'Claude Code');
      expect(readFromPy['topic'], 'Straße & Q&A');

      final dartWork = dartStore.log(
        'Dart work',
        'Written by Maprisma AI Monitor.',
        topic: 'Straße & Q&A',
        agent: 'antigravity-client',
        durationMinutes: 8,
      );
      dartStore.close();

      // 3. Python re-opens and verifies both works and topic counts.
      final pyVerify = Process.runSync(
        'python3',
        [
          '-c',
          '''
import json, sys
sys.path.insert(0, "$pyScripts")
import store
s = store.open_store("$dataDir")
w = s.get("${dartWork['id']}")
counts = s.topic_counts()
s.close()
print(json.dumps({"work": w, "counts": counts}))
''',
        ],
        environment: env,
      );
      expect(pyVerify.exitCode, 0, reason: pyVerify.stderr.toString());
      final pyBack = jsonDecode(pyVerify.stdout.toString()) as Map<String, dynamic>;
      expect((pyBack['work'] as Map)['title'], 'Dart work');
      expect((pyBack['work'] as Map)['agent'], 'Antigravity');
      final counts = (pyBack['counts'] as List).cast<Map<String, dynamic>>();
      expect(counts.length, 1);
      expect(counts.first['works'], 2);
    });
  });

  group('Journal slice: log endedAt/clamping, editFinishedWork, deleteFinishedWork', () {
    test('log accepts endedAt, rejects future endedAt, and clamps near-now startedAt duration', () {
      final store = makeStore();
      addTearDown(store.close);

      final endIso = DateTime.fromMillisecondsSinceEpoch(
        (clockNow - 3600) * 1000,
        isUtc: true,
      ).toIso8601String();
      final backdated = store.log(
        'Backdated note',
        'Logged for an hour ago.',
        topic: 'Notes',
        endedAt: endIso,
        durationMinutes: 15,
        client: manualEntryClient,
      );
      expect(backdated['ended_at'], endIso.replaceFirst('.000Z', 'Z'));
      expect(backdated['active_seconds'], 15 * 60);
      expect(backdated['client'], manualEntryClient);

      final futureIso = DateTime.fromMillisecondsSinceEpoch(
        (clockNow + 600) * 1000,
        isUtc: true,
      ).toIso8601String();
      expect(
        () => store.log('Future', 'Nope.', endedAt: futureIso),
        throwsA(isA<StoreError>()),
      );

      // Started 2 minutes ago with 5 minute duration -> active_seconds clamped to 120s.
      final nearNowStart = DateTime.fromMillisecondsSinceEpoch(
        (clockNow - 120) * 1000,
        isUtc: true,
      ).toIso8601String();
      final clamped = store.log(
        'Near-now work',
        'Clamped span.',
        startedAt: nearNowStart,
        durationMinutes: 5,
      );
      expect(clamped['active_seconds'], 120);
    });

    test('editFinishedWork validates, sanitizes secrets, rejects stale/open/unknown works', () {
      final store = makeStore();
      addTearDown(store.close);

      final w = store.log(
        'Initial title',
        'Initial summary.',
        topic: 'Writing',
        durationMinutes: 10,
      );
      final open = store.start('Open task');

      final updated = store.editFinishedWork(
        w['id'],
        title: 'Updated title',
        summary: 'Summary with sk-1234567890abcdefghijklmnop secret.',
        expectedUpdatedAt: w['updated_at']?.toString(),
      );
      expect(updated['title'], 'Updated title');
      expect(updated['summary'], contains('[REDACTED]'));
      expect(updated['summary'], isNot(contains('sk-1234567890')));

      expect(
        () => store.editFinishedWork(w['id'], title: '   ', summary: 'Ok.'),
        throwsA(isA<StoreError>()),
      );
      expect(
        () => store.editFinishedWork(w['id'], title: 'Ok', summary: '   '),
        throwsA(isA<StoreError>()),
      );
      expect(
        () => store.editFinishedWork(
          w['id'],
          title: 'Stale',
          summary: 'Stale.',
          expectedUpdatedAt: '1999-01-01T00:00:00Z',
        ),
        throwsA(isA<StoreError>()),
      );
      expect(
        () => store.editFinishedWork(open['id'], title: 'No', summary: 'No.'),
        throwsA(isA<StoreError>()),
      );
      expect(
        () => store.editFinishedWork('w-20261205-000000-000000', title: 'No', summary: 'No.'),
        throwsA(isA<StoreError>()),
      );
    });

    test('deleteFinishedWork requires confirm, removes only one work, rejects stale/open', () {
      final store = makeStore();
      addTearDown(store.close);

      final w1 = store.log('Keep me', 'Sibling work.', topic: 'Docs', durationMinutes: 5);
      final w2 = store.log('Delete me', 'Mistyped entry.', topic: 'Docs', durationMinutes: 5);
      final open = store.start('Running task');

      expect(
        () => store.deleteFinishedWork(w2['id'], confirm: false),
        throwsA(isA<StoreError>()),
      );
      expect(
        () => store.deleteFinishedWork(
          w2['id'],
          confirm: true,
          expectedUpdatedAt: '1999-01-01T00:00:00Z',
        ),
        throwsA(isA<StoreError>()),
      );
      expect(
        () => store.deleteFinishedWork(open['id'], confirm: true),
        throwsA(isA<StoreError>()),
      );

      final deleted = store.deleteFinishedWork(
        w2['id'],
        confirm: true,
        expectedUpdatedAt: w2['updated_at']?.toString(),
      );
      expect(deleted, isTrue);
      expect(store.get(w2['id']), isNull);
      expect(store.get(w1['id']), isNotNull);
      expect(store.deleteFinishedWork(w2['id'], confirm: true), isFalse);
    });

    test('agentActivitySummary merges canonical IDs and excludes manual Quick Notes', () {
      final store = makeStore();
      addTearDown(store.close);

      store.log('Manual chat', 'Quick note.', topic: 'Notes', agent: 'Claude Web', client: manualEntryClient);
      clockNow += 10;
      store.log('First claude', 'Done.', topic: 'Code', agent: 'claude-code', durationMinutes: 5);
      clockNow += 10;
      store.start('Second claude', topic: 'Code', agent: 'Claude Code');
      clockNow += 10;
      store.log('Pi work', 'Done.', topic: 'Ops', agent: 'Pi', durationMinutes: 3);

      final summary = store.agentActivitySummary();
      expect(summary.containsKey('claude-web'), isFalse);
      expect(summary['claude']!.works, 2);
      expect(summary['claude']!.hasOpen, isTrue);
      expect(summary['claude']!.lastTitle, 'Second claude');
      expect(summary['pi']!.works, 1);
      expect(summary['pi']!.hasOpen, isFalse);
      expect(summary['pi']!.lastTitle, 'Pi work');
    });

    test('agentActivitySummary and deadOwnerWorkIds ignore closed owner_pid for receiving', () {
      final fakeProc = Directory(p.join(tempHome.path, 'fake_proc_recv'))..createSync();
      Directory(p.join(fakeProc.path, '3001')).createSync();
      File(p.join(fakeProc.path, '3001', 'stat')).writeAsStringSync(
        '3001 (agy) S 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 555 0 0\n',
      );
      final store = makeStore(procRoot: fakeProc.path);
      addTearDown(store.close);

      // Dead owner PID (3002 does not exist): counted in works/lastAt, NOT in lastReceivingAt.
      final deadLogged = store.log(
        'Closed agy run',
        'Done.',
        agent: 'Antigravity',
        ownerPid: 3002,
        ownerStarttime: 666,
      );
      // Alive owner PID (3001 exists): counted in lastReceivingAt.
      final aliveLogged = store.log(
        'Open claude run',
        'Done.',
        agent: 'Claude Code',
        ownerPid: 3001,
        ownerStarttime: 555,
      );

      final summary = store.agentActivitySummary();
      expect(summary['agy']!.works, 1);
      expect(summary['agy']!.lastAt, isNotEmpty);
      expect(summary['agy']!.lastReceivingAt, isNull);
      expect(summary['claude']!.lastReceivingAt, isNotNull);

      final dead = store.deadOwnerWorkIds([
        deadLogged['id'] as String,
        aliveLogged['id'] as String,
      ]);
      expect(dead, equals({deadLogged['id']}));
    });

    test('exact-day filter handles midnight crossing, paused cutoff, exact midnight, and invalid day', () {
      final store = makeStore();
      addTearDown(store.close);

      // Invalid day strings throw StoreError.
      expect(() => store.list(day: '2026-13-01'), throwsA(isA<StoreError>()));
      expect(() => store.list(day: '2026-02-30'), throwsA(isA<StoreError>()));
      expect(() => store.list(day: 'not-a-date'), throwsA(isA<StoreError>()));

      // Local day anchor: 2026-12-10
      final day1 = DateTime(2026, 12, 10);
      final day2 = DateTime(2026, 12, 11);
      final day3 = DateTime(2026, 12, 12);
      String isoLocal(DateTime d) => d.toUtc().toIso8601String();
      clockNow = DateTime(2026, 12, 11, 12, 0).toUtc().millisecondsSinceEpoch ~/ 1000;

      // 1) Crosses midnight from day1 23:00 to day2 01:00.
      final cross = store.log(
        'Midnight cross',
        'Spans midnight.',
        topic: 'Code',
        agent: 'Pi',
        durationMinutes: 120,
        endedAt: isoLocal(DateTime(2026, 12, 11, 1, 0)),
      );
      // 2) Ends at exact midnight between day1 and day2 -> belongs only to day1.
      final exactMid = store.log(
        'Exact midnight end',
        'Ends at 00:00.',
        topic: 'Code',
        agent: 'Pi',
        durationMinutes: 60,
        endedAt: isoLocal(DateTime(2026, 12, 11, 0, 0)),
      );
      // 3) Started and paused on day1 -> does NOT leak into day2 or day3.
      clockNow = DateTime(2026, 12, 10, 14, 0).toUtc().millisecondsSinceEpoch ~/ 1000;
      final paused = store.start('Paused task', topic: 'Code', agent: 'Pi');
      clockNow = DateTime(2026, 12, 10, 15, 0).toUtc().millisecondsSinceEpoch ~/ 1000;
      store.update(workId: paused['id'], status: 'paused');
      // Advance clock to day3.
      clockNow = DateTime(2026, 12, 12, 12, 0).toUtc().millisecondsSinceEpoch ~/ 1000;

      String fmt(DateTime d) =>
          '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

      final idsDay1 = store.list(day: fmt(day1), limit: 50).map((w) => w['id']).toSet();
      expect(idsDay1, containsAll([cross['id'], exactMid['id'], paused['id']]));
      expect(store.countWorks(day: fmt(day1)), 3);

      final idsDay2 = store.list(day: fmt(day2), limit: 50).map((w) => w['id']).toSet();
      expect(idsDay2, contains(cross['id']));
      expect(idsDay2, isNot(contains(exactMid['id'])));
      expect(idsDay2, isNot(contains(paused['id'])));
      expect(store.countWorks(day: fmt(day2)), 1);

      final idsDay3 = store.list(day: fmt(day3), limit: 50).map((w) => w['id']).toSet();
      expect(idsDay3, isEmpty);
      expect(store.exportWorks(day: fmt(day2)).length, 1);
    });

    test('cursor pagination walks >100 rows with identical timestamps without duplicates or gaps', () {
      final store = makeStore();
      addTearDown(store.close);

      // Log 105 works sharing the same clockNow (same started_at).
      final inserted = <String>{};
      for (var i = 0; i < 105; i++) {
        final w = store.log('Item $i', 'Done.', topic: 'Batch', agent: 'Pi', durationMinutes: 1);
        inserted.add(w['id'] as String);
      }

      expect(() => store.list(beforeStartedAt: '2026-12-10T00:00:00Z'), throwsA(isA<StoreError>()));
      expect(() => store.list(beforeId: 'w-bad id'), throwsA(isA<StoreError>()));

      final page1 = store.list(days: 7, limit: 100);
      expect(page1.length, 100);
      final last1 = page1.last;
      final page2 = store.list(
        days: 7,
        limit: 100,
        beforeStartedAt: last1['started_at'] as String,
        beforeId: last1['id'] as String,
      );
      expect(page2.length, 5);

      final seen = <String>{
        for (final w in page1) w['id'] as String,
        for (final w in page2) w['id'] as String,
      };
      expect(seen.length, 105);
      expect(seen, inserted);
    });

    test('canonical client opt-out blocks tokens/cost even with custom display label', () {
      writeTokenCollection('pi', enabled: false, environment: env);
      writeTokenCollection('claude', enabled: false, environment: env);
      final store = makeStore();
      addTearDown(store.close);

      final wLog = store.log(
        'Custom label',
        'Should drop tokens.',
        agent: 'Research assistant',
        client: 'pi-coding-agent/1.2.3-claude',
        inputTokens: 500,
        outputTokens: 200,
        cacheReadTokens: 100,
        costUsd: 0.05,
      );
      expect(wLog['input_tokens'], isNull);
      expect(wLog['cache_read_tokens'], isNull);
      expect(wLog['cost_usd'], isNull);

      final wOpen = store.start(
        'Open custom',
        agent: 'Research assistant',
        client: 'claude-code',
      );
      final wUpd = store.update(
        workId: wOpen['id'] as String,
        inputTokens: 400,
        outputTokens: 100,
        costUsd: 0.04,
      );
      expect(wUpd['input_tokens'], isNull);
      final wFin = store.finish(
        workId: wOpen['id'] as String,
        summary: 'Done.',
        inputTokens: 400,
        outputTokens: 100,
        costUsd: 0.04,
      );
      expect(wFin['input_tokens'], isNull);
      expect(wFin['cost_usd'], isNull);

      final imported = store.recordExternalUsage(
        agent: 'Research assistant',
        client: 'pi-coding-agent/1.2.3-claude',
        title: 'Imported Pi',
        inputTokens: 900,
        outputTokens: 100,
        costUsd: 0.09,
      );
      expect(imported['skipped'], isTrue);
      expect(imported['matched'], isFalse);
    });

    test('usage attachment checks stored work client even when incoming agent is enabled', () {
      writeTokenCollection('claude', enabled: false, environment: env);
      writeTokenCollection('pi', enabled: true, environment: env);
      final store = makeStore();
      addTearDown(store.close);

      // Work created by opted-out Claude client, labeled "Pi".
      final w = store.log(
        'Claude work labeled Pi',
        'Must not receive tokens via later Pi attach.',
        agent: 'Pi',
        client: 'claude-code',
        durationMinutes: 10,
      );
      expect(w['input_tokens'], isNull);

      final attached = store.attachUsageByWindow(
        agent: 'Pi',
        startSec: clockNow - 600,
        endSec: clockNow,
        inputTokens: 1200,
        outputTokens: 300,
        costUsd: 0.12,
      );
      expect(attached, isNull);
      expect(store.get(w['id'] as String)!['input_tokens'], isNull);

      final sessAttached = store.attachSessionUsage(
        sessionKey: 'sess_pi_claude_guard_1',
        agent: 'Pi',
        startSec: clockNow - 600,
        endSec: clockNow,
        inputTokens: 1500,
        outputTokens: 400,
        costUsd: 0.15,
      );
      expect(sessAttached, isNull);
      expect(store.get(w['id'] as String)!['input_tokens'], isNull);

      // Existing session link pointing at a now-opted-out client row is also blocked.
      writeTokenCollection('claude', enabled: true, environment: env);
      final linked = store.attachSessionUsage(
        sessionKey: 'sess_pi_claude_guard_2',
        agent: 'Pi',
        startSec: clockNow - 600,
        endSec: clockNow,
        inputTokens: 500,
        outputTokens: 100,
        costUsd: 0.05,
      );
      expect(linked, isNotNull);
      expect(linked!['input_tokens'], 500);

      writeTokenCollection('claude', enabled: false, environment: env);
      final blockedUpdate = store.attachSessionUsage(
        sessionKey: 'sess_pi_claude_guard_2',
        agent: 'Pi',
        startSec: clockNow - 600,
        endSec: clockNow,
        inputTokens: 9999,
        outputTokens: 999,
        costUsd: 0.99,
      );
      expect(blockedUpdate, isNull);
      expect(store.get(w['id'] as String)!['input_tokens'], 500);
    });

    test('same-second edit/delete increments revision and trigger catches external updates', () {
      final store = makeStore();
      addTearDown(store.close);

      final w = store.log('Initial', 'Summary.', durationMinutes: 5);
      expect(w['revision'], 0);
      final id = w['id'] as String;

      final edited = store.editFinishedWork(
        id,
        title: 'Rev 1',
        summary: 'Updated.',
        expectedRevision: 0,
      );
      expect(edited['revision'], 1);
      expect(edited['updated_at'], w['updated_at']);

      // Stale revision rejected even within the same second.
      expect(
        () => store.editFinishedWork(id, title: 'Stale', summary: 'Bad.', expectedRevision: 0),
        throwsA(isA<StoreError>()),
      );
      expect(
        () => store.deleteFinishedWork(id, confirm: true, expectedRevision: 0),
        throwsA(isA<StoreError>()),
      );

      // External shared-DB writer updates title without touching revision.
      final ext = sqlite3.open(store.dbPath);
      try {
        ext.execute('UPDATE works SET title = ? WHERE id = ?', ['External edit', id]);
      } finally {
        ext.dispose();
      }
      final afterExt = store.get(id)!;
      expect(afterExt['revision'], 2);
      expect(
        () => store.editFinishedWork(id, title: 'Stale 2', summary: 'Bad.', expectedRevision: 1),
        throwsA(isA<StoreError>()),
      );
      expect(store.deleteFinishedWork(id, confirm: true, expectedRevision: 2), isTrue);
      expect(store.get(id), isNull);
    });

    test('deleteFinishedWork reports honest WAL truncation status quickly when reader is busy', () {
      final store = makeStore();
      addTearDown(store.close);

      final w1 = store.log('Sensitive note', 'Temporary content.', durationMinutes: 5);
      final reader = sqlite3.open(store.dbPath);
      try {
        reader.execute('BEGIN');
        reader.select('SELECT COUNT(*) FROM works');
        final sw = Stopwatch()..start();
        expect(store.deleteFinishedWork(w1['id'] as String, confirm: true), isTrue);
        sw.stop();
        expect(store.lastWalTruncated, isFalse);
        expect(sw.elapsedMilliseconds, lessThan(1000));
      } finally {
        try {
          reader.execute('ROLLBACK');
        } on Object {
          // ignore
        }
        reader.dispose();
      }

      final w2 = store.log('Second note', 'Unblocked cleanup.', durationMinutes: 5);
      expect(store.deleteFinishedWork(w2['id'] as String, confirm: true), isTrue);
      expect(store.lastWalTruncated, isTrue);
    });

    test('usage import bumps revision and rejects stale delete; MCP tokens link cleanly', () {
      final store = makeStore();
      addTearDown(store.close);

      final w = store.log(
        'Pre-import task',
        'Finished without tokens.',
        agent: 'Pi',
        durationMinutes: 10,
      );
      final id = w['id'] as String;
      final preRev = w['revision'] as int;

      final attached = store.attachSessionUsage(
        sessionKey: 'sess_rev_bump_test_1',
        agent: 'Pi',
        startSec: clockNow - 600,
        endSec: clockNow,
        inputTokens: 1000,
        outputTokens: 200,
        costUsd: 0.05,
      );
      expect(attached, isNotNull);
      expect(attached!['revision'], greaterThan(preRev));
      expect(
        () => store.deleteFinishedWork(id, confirm: true, expectedRevision: preRev),
        throwsA(isA<StoreError>()),
      );

      // MCP-logged task reporting exact provider input/output counts adopts session link cleanly.
      final mcpWork = store.log(
        'MCP task with cache',
        'Reported tokens.',
        agent: 'Pi',
        durationMinutes: 10,
        inputTokens: 1000,
        outputTokens: 200,
        cacheReadTokens: 800,
        costUsd: 0.05,
      );
      final linkCheck = store.attachSessionUsage(
        sessionKey: 'sess_mcp_link_ok_1',
        agent: 'Pi',
        startSec: clockNow - 600,
        endSec: clockNow,
        inputTokens: 1000,
        outputTokens: 200,
        cacheReadTokens: 800,
        costUsd: 0.05,
      );
      // Already matched cleanly without duplicating tokens onto mcpWork.
      expect(linkCheck, isNull);
      final after = store.get(mcpWork['id'] as String)!;
      expect(after['input_tokens'], 1000);
      expect(after['cache_read_tokens'], 800);
    });
  });
}
