import 'dart:io';

import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';
import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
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
    tempHome = createPrivateTempDirectory(prefix: 'aim-rep-test-');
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

  test('empty today, history, stats, and markdown export', () {
    final store = makeStore();
    addTearDown(store.close);

    final t = todayReport(store);
    expect(t['live'], isEmpty);
    expect(t['done'], isEmpty);
    expect(historyReport(store), isEmpty);

    final st = statsReport(store, period: '7d');
    expect((st['totals'] as Map)['works'], 0);
    expect((st['daily'] as List).length, 7);

    final outPath = exportReport(store, environment: env);
    expect(File(outPath).existsSync(), isTrue);
    expect(File(outPath).readAsStringSync(), contains('No work entries recorded'));
  });

  test('today separates live, today done, and yesterday', () {
    final store = makeStore();
    addTearDown(store.close);

    // Yesterday
    clockNow -= 86400;
    store.log('Yesterday task', 'Done yesterday.', durationMinutes: 10);
    clockNow += 86400;

    // Today done & live
    store.log('Today finished', 'Done today.', durationMinutes: 15);
    store.start('Today live');

    final t = todayReport(store);
    expect((t['live'] as List).length, 1);
    expect(((t['live'] as List).first as Map)['title'], 'Today live');
    expect((t['done'] as List).length, 1);
    expect(((t['done'] as List).first as Map)['title'], 'Today finished');
  });

  test('history groups by local day, filters, and validates days', () {
    final store = makeStore();
    addTearDown(store.close);

    clockNow -= 2 * 86400;
    store.log('Older', 'Sum', topic: 'Garden', agent: 'Claude Code', durationMinutes: 5);
    clockNow += 2 * 86400;
    store.log('Newer', 'Sum', topic: 'Taxes', agent: 'Antigravity', durationMinutes: 5);

    final all = historyReport(store, days: 30);
    expect(all.length, 2);
    expect((all.first['works'] as List).first['title'], 'Newer');

    final filtered = historyReport(store, days: 30, topic: 'Garden');
    expect(filtered.length, 1);
    expect((filtered.first['works'] as List).first['title'], 'Older');

    expect(() => historyReport(store, days: true), throwsA(isA<ReportError>()));
    expect(() => historyReport(store, days: 'abc'), throwsA(isA<ReportError>()));
  });

  test('stats shares, null tokens, all period, by_billing plan, and >100 works rollup', () {
    writeBilling('claude', type: 'subscription', plan: 'Claude Max', environment: env);
    final store = makeStore();
    addTearDown(store.close);

    // 105 works to trigger the >100 items_truncated rollup branch in _buildDaily.
    for (var i = 0; i < 105; i++) {
      store.log(
        'Batch $i',
        'Summary $i',
        topic: i.isEven ? 'Writing' : 'Research',
        agent: i < 70 ? 'Claude Code' : 'Antigravity',
        durationMinutes: 2,
      );
    }

    final st = statsReport(store, period: '7d');
    final totals = st['totals'] as Map<String, Object?>;
    expect(totals['works'], 105);
    expect(totals['active_seconds'], 105 * 120);
    expect(totals['input_tokens'], isNull);
    expect(totals['cost_usd'], isNull);

    final daily = (st['daily'] as List).cast<Map<String, Object?>>();
    expect(daily.last['active_seconds'], 105 * 120);
    final dayAgents = (daily.last['by_agent'] as Map).cast<String, int>();
    expect(dayAgents['Claude Code'], 70 * 120);
    expect(dayAgents['Antigravity'], 35 * 120);

    final byBilling = (st['by_billing'] as List).cast<Map<String, Object?>>();
    expect(
      byBilling.any((b) => b['key'] == 'subscription' && b['plan'] == 'Claude Max'),
      isTrue,
    );

    final stAll = statsReport(store, period: 'all');
    expect((stAll['daily'] as List).length, 30);
    expect((stAll['totals'] as Map)['works'], 105);

    expect(() => statsReport(store, period: '99d'), throwsA(isA<ReportError>()));
  });

  test('export enforces 0700/0600, markdown escaping, and refuses unsafe paths/formats', () {
    final store = makeStore();
    addTearDown(store.close);

    store.log(
      'Check *bold* & <tag>',
      'Summary with [link](x) and #heading',
      topic: 'Q&A',
      highlights: ['Bullet | pipe'],
      agent: 'Claude Code',
      durationMinutes: 5,
    );

    final outPath = exportReport(store, environment: env);
    expect(p.dirname(outPath), defaultExportDir(environment: env));
    expect(fileIdentity(p.dirname(outPath), noFollow: true)!.mode & 0xfff, 0x1c0);
    expect(fileIdentity(outPath, noFollow: true)!.mode & 0xfff, 0x180);

    final md = File(outPath).readAsStringSync();
    expect(md, contains(r'\*bold\*'));
    expect(md, contains(r'Q\&A'));
    expect(md, contains(r'Bullet \| pipe'));

    // JSON export is removed
    expect(
      () => exportReport(store, fmt: 'json', environment: env),
      throwsA(isA<ReportError>()),
    );

    // Symlinked folder refused
    final realDir = Directory(p.join(tempHome.path, 'real_exp'))..createSync();
    final symDir = p.join(tempHome.path, 'sym_exp');
    Link(symDir).createSync(realDir.path);
    expect(
      () => exportReport(store, targetDir: symDir, environment: env),
      throwsA(isA<ReportError>()),
    );

    // Group-writable folder refused
    final badDir = Directory(p.join(tempHome.path, 'bad_exp'))..createSync();
    chmodPath(badDir.path, 0x1f8);
    expect(
      () => exportReport(store, targetDir: badDir.path, environment: env),
      throwsA(isA<ReportError>()),
    );

    // Foreign-owned folder refused
    chmodPath(badDir.path, 0x1c0);
    expect(
      () => exportReport(
        store,
        targetDir: badDir.path,
        environment: env,
        expectedUid: fileOwnerUid + 1,
      ),
      throwsA(isA<ReportError>()),
    );

    // Symlinked destination file refused
    final destFile = File(outPath);
    final decoy = File(p.join(tempHome.path, 'decoy.md'))..writeAsStringSync('keep');
    destFile.deleteSync();
    Link(outPath).createSync(decoy.path);
    expect(
      () => exportReport(store, environment: env),
      throwsA(isA<ReportError>()),
    );
    expect(decoy.readAsStringSync(), 'keep');
  });

  test('barStatusSnapshot reads active/paused/done without creating missing DB', () {
    final configPath = defaultConfigPath(environment: env);
    final freshDir = p.join(tempHome.path, 'bar_fresh');
    final missing = barStatusSnapshot(dataDir: freshDir, configPath: configPath);
    expect(missing['ok'], isTrue);
    expect(missing['active'], 0);
    expect(missing['paused'], 0);
    expect(missing['done_today'], 0);
    expect(missing['live'], isEmpty);
    expect(Directory(freshDir).existsSync(), isFalse);

    final store = makeStore();
    addTearDown(store.close);
    final activeWork = store.start(
      'Draft quarterly report',
      agent: 'Claude Code',
      topic: 'Writing',
    );
    final pausedWork = store.start(
      'Plan weekend hike',
      agent: 'Codex',
      topic: 'Planning',
    );
    store.update(workId: pausedWork['id']! as String, status: 'paused');
    final finishedWork = store.start(
      'Sort invoices',
      agent: 'Gemini CLI',
      topic: 'Finance',
    );
    store.finish(workId: finishedWork['id']! as String, summary: 'All sorted');

    final snap = barStatusSnapshot(
      dataDir: dataDir,
      configPath: configPath,
      clock: () => clockNow,
    );
    expect(snap['ok'], isTrue);
    expect(snap['active'], 1);
    expect(snap['paused'], 1);
    expect(snap['done_today'], 1);
    final live = (snap['live']! as List).cast<Map<String, Object?>>();
    expect(live.length, 2);
    expect(live.map((e) => e['title']), containsAll(<String>[
      activeWork['title']! as String,
      'Plan weekend hike',
    ]));

    // Symlinked DB file refused safely
    final symData = Directory(p.join(tempHome.path, 'bar_sym'))..createSync();
    final targetDb = File(p.join(dataDir, dbFileName));
    Link(p.join(symData.path, dbFileName)).createSync(targetDb.path);
    final bad = barStatusSnapshot(dataDir: symData.path, configPath: configPath);
    expect(bad['ok'], isFalse);

    // Strictly read-only: v2 database is refused with ok:false and left byte-identical (B5)
    final v2Dir = Directory(p.join(tempHome.path, 'bar_v2'))..createSync();
    final v2Store = openStore(
      dataDir: v2Dir.path,
      environment: env,
      targetSchemaVersion: 2,
      migrations: {1: defaultMigrations[1]!, 2: defaultMigrations[2]!},
    );
    expect(v2Store.userVersion, 2);
    v2Store.close();
    final v2Db = File(p.join(v2Dir.path, dbFileName));
    final beforeBytes = v2Db.readAsBytesSync();
    final beforeMtime = v2Db.lastModifiedSync();

    final v2Snap = barStatusSnapshot(dataDir: v2Dir.path, configPath: configPath);
    expect(v2Snap['ok'], isFalse);
    expect(v2Db.readAsBytesSync(), beforeBytes);
    expect(v2Db.lastModifiedSync(), beforeMtime);
  });

  test('exportReport includeUsage gates tokens/cost and countWorks counts past 100', () {
    final store = makeStore();
    addTearDown(store.close);
    for (var i = 0; i < 105; i++) {
      store.log(
        'Task $i',
        'Completed step $i.',
        topic: 'Batch',
        agent: 'Claude Code',
        durationMinutes: 1,
        inputTokens: i == 0 ? 1000 : null,
        outputTokens: i == 0 ? 250 : null,
        costUsd: i == 0 ? 0.05 : null,
      );
    }

    expect(store.countWorks(days: 30), 105);
    expect(store.list(days: 30, limit: maxListWorks).length, maxListWorks);

    final exportDir = Directory(p.join(tempHome.path, 'exports_qw'))..createSync();
    final mdNoUsage = exportReport(
      store,
      days: 30,
      targetDir: exportDir.path,
      environment: env,
      includeUsage: false,
    );
    final textNoUsage = File(mdNoUsage).readAsStringSync();
    expect(textNoUsage, isNot(contains('Tokens:')));
    expect(textNoUsage, isNot(contains('Cost:')));

    final mdWithUsage = exportReport(
      store,
      days: 30,
      targetDir: exportDir.path,
      environment: env,
      includeUsage: true,
    );
    final textWithUsage = File(mdWithUsage).readAsStringSync();
    expect(textWithUsage, contains('Tokens:'));
    expect(textWithUsage, contains('Cost:'));
  });

  test('barStatusSnapshot counts recently received non-manual works and ignores manual or old ones', () {
    final store = makeStore();
    addTearDown(store.close);
    final configPath = defaultConfigPath(environment: env);

    // Manual Quick Note does not trigger receiving.
    store.log('Manual note', 'Done.', agent: 'Claude Web', client: manualEntryClient);
    final snapManual = barStatusSnapshot(
      dataDir: dataDir,
      configPath: configPath,
      clock: () => clockNow,
    );
    expect(snapManual['receiving'], 0);
    expect((snapManual['recent'] as List), isEmpty);

    // Older finished work (2 hours ago) does not trigger receiving.
    clockNow -= 7200;
    store.log('Old work', 'Done.', agent: 'Pi');
    clockNow += 7200;
    final snapOld = barStatusSnapshot(
      dataDir: dataDir,
      configPath: configPath,
      clock: () => clockNow,
    );
    expect(snapOld['receiving'], 0);

    // Fresh non-manual finished work triggers receiving and populates recent.
    store.log('Fresh work', 'Just logged.', agent: 'Pi');
    final snapFresh = barStatusSnapshot(
      dataDir: dataDir,
      configPath: configPath,
      clock: () => clockNow,
    );
    expect(snapFresh['active'], 0);
    expect(snapFresh['receiving'], 1);
    final recent = (snapFresh['recent'] as List).cast<Map<String, Object?>>();
    expect(recent.length, 1);
    expect(recent.first['title'], 'Fresh work');
    expect(recent.first['agent'], 'Pi');
  });
}
