import 'dart:convert';
import 'dart:io';

import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';
import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  group('attachUsageByWindow & recordExternalUsage', () {
    late Directory tmp;
    late Store store;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('aim_usage_test_');
      store = openStore(
        dataDir: '${tmp.path}/data',
        configPath: '${tmp.path}/config.json',
      );
    });

    tearDown(() {
      store.close();
      tmp.deleteSync(recursive: true);
    });

    test('attachUsageByWindow updates matching overlapping work once', () {
      final nowSec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      final startedIso = DateTime.fromMillisecondsSinceEpoch(
        (nowSec - 300) * 1000,
        isUtc: true,
      ).toIso8601String();
      final logged = store.log(
        'Inspect widget tree',
        'Checked widget tree and spacing.',
        topic: 'UI Polish',
        durationMinutes: 4,
        startedAt: startedIso,
        agent: 'Pi',
      );

      final updated = store.attachUsageByWindow(
        agent: 'Pi',
        startSec: nowSec - 280,
        endSec: nowSec - 80,
        inputTokens: 1200,
        outputTokens: 350,
        costUsd: 0.012,
      );
      expect(updated, isNotNull);
      expect(updated!['id'], logged['id']);
      expect(updated['input_tokens'], 1200);
      expect(updated['output_tokens'], 350);
      expect(updated['cost_usd'], 0.012);

      // Idempotent: second call without overwrite does not re-update.
      final second = store.attachUsageByWindow(
        agent: 'Pi',
        startSec: nowSec - 280,
        endSec: nowSec - 80,
        inputTokens: 9999,
        outputTokens: 999,
      );
      expect(second, isNull);
    });

    test('recordExternalUsage creates work when no overlapping match exists', () {
      final nowSec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      final res = store.recordExternalUsage(
        agent: 'claude',
        title: 'Project Center: coder',
        topic: 'Maprisma Radio',
        model: 'claude-sonnet',
        startSec: nowSec - 120,
        endSec: nowSec - 10,
        inputTokens: 2400,
        outputTokens: 600,
        costUsd: 0.025,
      );
      expect(res['matched'], isFalse);
      expect(res['created'], isTrue);
      final work = res['work'] as Map<String, Object?>;
      expect(work['agent'], 'claude');
      expect(work['topic'], 'Maprisma Radio');
      expect(work['input_tokens'], 2400);
      expect(work['output_tokens'], 600);
      expect(work['cost_usd'], 0.025);
    });
  });

  group('importLocalSessionUsage', () {
    late Directory tmp;
    late Store store;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('aim_session_imp_');
      store = openStore(
        dataDir: '${tmp.path}/data',
        configPath: '${tmp.path}/config.json',
      );
    });

    tearDown(() {
      store.close();
      tmp.deleteSync(recursive: true);
    });

    test('imports Pi and Claude Code jsonl usage and skips symlinks', () {
      final nowSec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      final piStart = DateTime.fromMillisecondsSinceEpoch(
        (nowSec - 600) * 1000,
        isUtc: true,
      );
      final piEnd = DateTime.fromMillisecondsSinceEpoch(
        (nowSec - 480) * 1000,
        isUtc: true,
      );
      final claudeStart = DateTime.fromMillisecondsSinceEpoch(
        (nowSec - 300) * 1000,
        isUtc: true,
      );

      final piWork = store.log(
        'Pi refactor',
        'Refactored helper.',
        topic: 'Backend',
        durationMinutes: 3,
        startedAt: piStart.toIso8601String(),
        agent: 'Pi',
      );
      final claudeWork = store.log(
        'Claude review',
        'Reviewed PR.',
        topic: 'Review',
        durationMinutes: 3,
        startedAt: claudeStart.toIso8601String(),
        agent: 'Claude Code',
      );

      final piDir = Directory('${tmp.path}/.pi/agent/sessions/proj')
        ..createSync(recursive: true);
      File('${piDir.path}/s1.jsonl').writeAsStringSync([
        jsonEncode({
          'type': 'message',
          'timestamp': piStart.toIso8601String(),
          'message': {
            'role': 'assistant',
            'usage': {
              'input': 1000,
              'output': 200,
              'cost': {'total': 0.01},
            },
          },
        }),
        jsonEncode({
          'type': 'message',
          'timestamp': piEnd.toIso8601String(),
          'message': {
            'role': 'assistant',
            'usage': {
              'input': 500,
              'output': 100,
              'cost': {'total': 0.005},
            },
          },
        }),
      ].join('\n'));

      final claudeDir = Directory('${tmp.path}/.claude/projects/proj')
        ..createSync(recursive: true);
      final claudeFile = File('${claudeDir.path}/s2.jsonl')
        ..writeAsStringSync(jsonEncode({
          'timestamp': claudeStart.toIso8601String(),
          'message': {
            'role': 'assistant',
            'usage': {
              'input_tokens': 3000,
              'output_tokens': 450,
            },
          },
          'total_cost_usd': 0.03,
        }));

      // Symlinked file must be ignored.
      Link('${claudeDir.path}/sym.jsonl').createSync(claudeFile.path);

      final res = importLocalSessionUsage(store, homeDir: tmp.path);
      expect(res.scannedFiles, 2);
      expect(res.sessionsWithUsage, 2);
      expect(res.updatedWorks, 2);

      final piFetched = store.get(piWork['id'])!;
      expect(piFetched['input_tokens'], 1500);
      expect(piFetched['output_tokens'], 300);
      expect(piFetched['cost_usd'], 0.015);

      final claudeFetched = store.get(claudeWork['id'])!;
      expect(claudeFetched['input_tokens'], 3000);
      expect(claudeFetched['output_tokens'], 450);
      expect(claudeFetched['cost_usd'], 0.03);

      // Second pass does not re-update already populated rows.
      final res2 = importLocalSessionUsage(store, homeDir: tmp.path);
      expect(res2.updatedWorks, 0);
    });

    test('does not double-count one session across two overlapping works on rescan', () {
      final nowSec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      final start = DateTime.fromMillisecondsSinceEpoch(
        (nowSec - 400) * 1000,
        isUtc: true,
      );

      final w1 = store.log(
        'First overlapping Pi task',
        'Summary 1.',
        topic: 'Core',
        durationMinutes: 4,
        startedAt: start.toIso8601String(),
        agent: 'Pi',
      );
      final w2 = store.log(
        'Second overlapping Pi task',
        'Summary 2.',
        topic: 'Core',
        durationMinutes: 4,
        startedAt: start.add(const Duration(seconds: 20)).toIso8601String(),
        agent: 'Pi',
      );

      final piDir = Directory('${tmp.path}/.pi/agent/sessions/overlap')
        ..createSync(recursive: true);
      File('${piDir.path}/s1.jsonl').writeAsStringSync(jsonEncode({
        'timestamp': start.toIso8601String(),
        'message': {
          'usage': {'input': 1111, 'output': 222, 'cost': {'total': 0.011}},
        },
      }));

      final res1 = importLocalSessionUsage(store, homeDir: tmp.path);
      expect(res1.updatedWorks, 1);

      final res2 = importLocalSessionUsage(store, homeDir: tmp.path);
      expect(res2.updatedWorks, 0);

      final toks = [
        store.get(w1['id'])!['input_tokens'],
        store.get(w2['id'])!['input_tokens'],
      ];
      expect(toks.where((v) => v == 1111).length, 1);
      expect(toks.where((v) => v == null).length, 1);
    });

    test('skips disabled agent completely and fails closed on damaged config', () {
      final nowSec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      final start = DateTime.fromMillisecondsSinceEpoch(
        (nowSec - 300) * 1000,
        isUtc: true,
      );

      final piWork = store.log(
        'Pi task',
        'Ran refactor.',
        topic: 'Core',
        durationMinutes: 3,
        startedAt: start.toIso8601String(),
        agent: 'Pi',
      );
      final claudeWork = store.log(
        'Claude task',
        'Reviewed diff.',
        topic: 'Review',
        durationMinutes: 3,
        startedAt: start.toIso8601String(),
        agent: 'Claude Code',
      );

      final piDir = Directory('${tmp.path}/.pi/agent/sessions/proj')
        ..createSync(recursive: true);
      File('${piDir.path}/p1.jsonl').writeAsStringSync(jsonEncode({
        'timestamp': start.toIso8601String(),
        'message': {
          'usage': {'input': 800, 'output': 200, 'cost': {'total': 0.02}},
        },
      }));
      final claudeDir = Directory('${tmp.path}/.claude/projects/proj')
        ..createSync(recursive: true);
      File('${claudeDir.path}/c1.jsonl').writeAsStringSync(jsonEncode({
        'timestamp': start.toIso8601String(),
        'message': {
          'usage': {'input_tokens': 1600, 'output_tokens': 400},
        },
        'total_cost_usd': 0.04,
      }));

      writeTokenCollection('pi', enabled: false, configPath: '${tmp.path}/config.json');

      final res = importLocalSessionUsage(store, homeDir: tmp.path);
      // Pi directory was not even scanned.
      expect(res.scannedFiles, 1);
      expect(res.sessionsWithUsage, 1);
      expect(res.updatedWorks, 1);
      expect(store.get(piWork['id'])!['input_tokens'], isNull);
      expect(store.get(claudeWork['id'])!['input_tokens'], 1600);

      // Damaged config fails closed: nothing scanned or imported.
      File('${tmp.path}/config.json').writeAsStringSync('{broken');
      final resCorrupt = importLocalSessionUsage(store, homeDir: tmp.path);
      expect(resCorrupt.scannedFiles, 0);
      expect(resCorrupt.updatedWorks, 0);
    });
  });

  group('per-agent token collection gating on Store writes', () {
    late Directory tmp;
    late String cfgPath;
    late Store store;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('aim_tok_gate_');
      cfgPath = '${tmp.path}/config.json';
      store = openStore(
        dataDir: '${tmp.path}/data',
        configPath: cfgPath,
      );
    });

    tearDown(() {
      store.close();
      tmp.deleteSync(recursive: true);
    });

    test('log, update, finish drop tokens/cost when disabled while preserving work', () {
      writeTokenCollection('pi', enabled: false, configPath: cfgPath);

      final logged = store.log(
        'Logged Pi work',
        'Summary text.',
        topic: 'Code',
        agent: 'Pi',
        inputTokens: 1000,
        outputTokens: 250,
        costUsd: 0.05,
      );
      expect(logged['title'], 'Logged Pi work');
      expect(logged['input_tokens'], isNull);
      expect(logged['output_tokens'], isNull);
      expect(logged['cost_usd'], isNull);

      final started = store.start('Live Pi work', agent: 'Pi');
      final updated = store.update(
        workId: started['id'],
        note: 'progress',
        inputTokens: 500,
        outputTokens: 100,
        costUsd: 0.01,
      );
      expect(updated['input_tokens'], isNull);
      expect(updated['output_tokens'], isNull);
      expect(updated['cost_usd'], isNull);

      final finished = store.finish(
        workId: started['id'],
        summary: 'All done.',
        inputTokens: 900,
        outputTokens: 300,
        costUsd: 0.03,
      );
      expect(finished['status'], 'done');
      expect(finished['input_tokens'], isNull);
      expect(finished['output_tokens'], isNull);
      expect(finished['cost_usd'], isNull);
    });

    test('attachUsageByWindow matches canonically and respects toggle', () {
      final nowSec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      final startIso = DateTime.fromMillisecondsSinceEpoch(
        (nowSec - 200) * 1000,
        isUtc: true,
      ).toIso8601String();
      final claudeWork = store.log(
        'Canonical match',
        'Summary.',
        topic: 'Review',
        durationMinutes: 3,
        startedAt: startIso,
        agent: 'Claude Code',
      );

      // Canonical match: 'claude' matches 'Claude Code'.
      final attached = store.attachUsageByWindow(
        agent: 'claude',
        startSec: nowSec - 180,
        endSec: nowSec - 40,
        inputTokens: 700,
        outputTokens: 150,
        costUsd: 0.02,
      );
      expect(attached, isNotNull);
      expect(attached!['id'], claudeWork['id']);
      expect(attached['input_tokens'], 700);

      // Disabled agent returns null.
      writeTokenCollection('pi', enabled: false, configPath: cfgPath);
      store.log(
        'Pi work',
        'Summary.',
        topic: 'Code',
        durationMinutes: 3,
        startedAt: startIso,
        agent: 'Pi',
      );
      expect(
        store.attachUsageByWindow(
          agent: 'pi',
          startSec: nowSec - 180,
          endSec: nowSec - 40,
          inputTokens: 100,
          outputTokens: 50,
        ),
        isNull,
      );
    });

    test('recordExternalUsage reports skipped when disabled and muted when topic muted', () {
      final nowSec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      writeTokenCollection('pi', enabled: false, configPath: cfgPath);

      final skipped = store.recordExternalUsage(
        agent: 'pi',
        title: 'Should skip',
        topic: 'Work',
        startSec: nowSec - 120,
        endSec: nowSec - 10,
        inputTokens: 200,
        outputTokens: 50,
      );
      expect(skipped['skipped'], isTrue);
      expect(skipped['created'], isFalse);
      expect(skipped['matched'], isFalse);
      expect(skipped['work'], isNull);

      writeMutedTopic('Secret Topic', mute: true, configPath: cfgPath);
      final muted = store.recordExternalUsage(
        agent: 'claude',
        title: 'Muted task',
        topic: 'Secret Topic',
        endSec: nowSec,
        inputTokens: 200,
        outputTokens: 50,
      );
      expect(muted['muted'], isTrue);
      expect(muted['created'], isFalse);
      expect(muted['work'], isNull);
    });
  });

  group('schema v5 session_links & normalized cache/reasoning tokens', () {
    late Directory tmp;
    late String cfgPath;
    late Store store;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('aim_v5_links_');
      cfgPath = '${tmp.path}/config.json';
      store = openStore(
        dataDir: '${tmp.path}/data',
        configPath: cfgPath,
      );
    });

    tearDown(() {
      store.close();
      tmp.deleteSync(recursive: true);
    });

    test('growing session updates same linked work, uses hashed key, and cascades on delete', () {
      final nowSec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      final start = DateTime.fromMillisecondsSinceEpoch(
        (nowSec - 400) * 1000,
        isUtc: true,
      );
      final w1 = store.log(
        'Primary overlapping Pi task',
        'Summary 1.',
        topic: 'Core',
        durationMinutes: 6,
        startedAt: start.toIso8601String(),
        agent: 'Pi',
      );
      final w2 = store.log(
        'Secondary overlapping Pi task',
        'Summary 2.',
        topic: 'Core',
        durationMinutes: 6,
        startedAt: start.add(const Duration(seconds: 25)).toIso8601String(),
        agent: 'Pi',
      );

      final piDir = Directory('${tmp.path}/.pi/agent/sessions/secret-proj')
        ..createSync(recursive: true);
      final sessionFile = File('${piDir.path}/private-session.jsonl');
      final turn1 = jsonEncode({
        'timestamp': start.toIso8601String(),
        'message': {
          'usage': {
            'input': 1000,
            'output': 200,
            'cacheRead': 4000,
            'cacheWrite': 500,
            'reasoning': 150,
            'cost': {'total': 0.02},
          },
        },
      });
      sessionFile.writeAsStringSync(turn1);

      final r1 = importLocalSessionUsage(store, homeDir: tmp.path);
      expect(r1.updatedWorks, 1);

      final fetched1 = store.get(w1['id'])!;
      expect(fetched1['input_tokens'], 1000);
      expect(fetched1['output_tokens'], 200);
      expect(fetched1['cache_read_tokens'], 4000);
      expect(fetched1['cache_write_tokens'], 500);
      expect(fetched1['reasoning_tokens'], 150);
      expect(store.get(w2['id'])!['input_tokens'], isNull);

      // Same unchanged file (mtime & size unchanged) -> skipped.
      final rSame = importLocalSessionUsage(store, homeDir: tmp.path);
      expect(rSame.updatedWorks, 0);
      expect(rSame.sessionsWithUsage, 0);

      // Session grows with a second turn -> updates the SAME work w1, never w2!
      final turn2 = jsonEncode({
        'timestamp': start.add(const Duration(seconds: 90)).toIso8601String(),
        'message': {
          'usage': {
            'input': 1200,
            'output': 250,
            'cacheRead': 5000,
            'cacheWrite': 300,
            'reasoning': 200,
            'cost': {'total': 0.03},
          },
        },
      });
      sessionFile.writeAsStringSync('$turn1\n$turn2');

      final r2 = importLocalSessionUsage(store, homeDir: tmp.path);
      expect(r2.updatedWorks, 1);

      final fetched2 = store.get(w1['id'])!;
      expect(fetched2['input_tokens'], 2200);
      expect(fetched2['output_tokens'], 450);
      expect(fetched2['cache_read_tokens'], 9000);
      expect(fetched2['cache_write_tokens'], 800);
      expect(fetched2['reasoning_tokens'], 350);
      expect(fetched2['cost_usd'], 0.05);
      expect(store.get(w2['id'])!['input_tokens'], isNull);

      // Verify opaque SHA-256 session_key (no path leak).
      final db = sqlite3.open(store.dbPath);
      addTearDown(db.dispose);
      final linkRows = db.select('SELECT session_key, work_id FROM session_links');
      expect(linkRows.length, 1);
      final key = linkRows.first['session_key'] as String;
      expect(RegExp(r'^[a-f0-9]{64}$').hasMatch(key), isTrue);
      expect(key.contains('secret-proj'), isFalse);
      expect(key.contains('private-session'), isFalse);

      // Deleting the work cascades and removes its session_links row.
      expect(store.deleteFinishedWork(w1['id'], confirm: true), isTrue);
      expect(db.select('SELECT * FROM session_links'), isEmpty);
    });

    test('adopts legacy work with matching (in, out) and backfills cache/reasoning tokens', () {
      final nowSec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      final start = DateTime.fromMillisecondsSinceEpoch(
        (nowSec - 300) * 1000,
        isUtc: true,
      );
      final legacy = store.log(
        'Legacy v4 work',
        'Had only in/out tokens.',
        topic: 'Code',
        durationMinutes: 4,
        startedAt: start.toIso8601String(),
        agent: 'Claude Code',
        inputTokens: 1500,
        outputTokens: 300,
      );
      final neighbor = store.log(
        'Overlapping neighbor',
        'Should stay untouched.',
        topic: 'Code',
        durationMinutes: 4,
        startedAt: start.add(const Duration(seconds: 10)).toIso8601String(),
        agent: 'Claude Code',
      );

      final claudeDir = Directory('${tmp.path}/.claude/projects/legacy')
        ..createSync(recursive: true);
      File('${claudeDir.path}/s.jsonl').writeAsStringSync(jsonEncode({
        'timestamp': start.toIso8601String(),
        'message': {
          'usage': {
            'input_tokens': 1500,
            'output_tokens': 300,
            'cache_read_input_tokens': 6200,
            'cache_creation_input_tokens': 400,
            'output_tokens_details': {'reasoning_tokens': 90},
          },
        },
        'total_cost_usd': 0.04,
      }));

      final res = importLocalSessionUsage(store, homeDir: tmp.path);
      expect(res.updatedWorks, 1);

      final updated = store.get(legacy['id'])!;
      expect(updated['cache_read_tokens'], 6200);
      expect(updated['cache_write_tokens'], 400);
      expect(updated['reasoning_tokens'], 90);
      expect(updated['cost_usd'], 0.04);
      expect(store.get(neighbor['id'])!['input_tokens'], isNull);
    });

    test('disabled agent drops cache_read, cache_write, and reasoning tokens', () {
      writeTokenCollection('pi', enabled: false, configPath: cfgPath);
      final w = store.log(
        'No tokens',
        'Done.',
        agent: 'Pi',
        inputTokens: 100,
        outputTokens: 50,
        cacheReadTokens: 200,
        cacheWriteTokens: 40,
        reasoningTokens: 25,
      );
      expect(w['cache_read_tokens'], isNull);
      expect(w['cache_write_tokens'], isNull);
      expect(w['reasoning_tokens'], isNull);

      final live = store.start('Live no tokens', agent: 'Pi');
      final upd = store.update(
        workId: live['id'],
        cacheReadTokens: 100,
        cacheWriteTokens: 20,
        reasoningTokens: 10,
      );
      expect(upd['cache_read_tokens'], isNull);
      expect(upd['cache_write_tokens'], isNull);
      expect(upd['reasoning_tokens'], isNull);

      final fin = store.finish(
        workId: live['id'],
        summary: 'Done.',
        cacheReadTokens: 150,
        cacheWriteTokens: 30,
        reasoningTokens: 15,
      );
      expect(fin['cache_read_tokens'], isNull);
      expect(fin['cache_write_tokens'], isNull);
      expect(fin['reasoning_tokens'], isNull);
    });

    test('attachSessionUsage preserves active timer updated_at on running works', () {
      var nowSec = 1765000000;
      final timedStore = openStore(
        dataDir: '${tmp.path}/timed-data',
        configPath: cfgPath,
        clock: () => nowSec,
      );
      addTearDown(timedStore.close);

      final live = timedStore.start('Running task', agent: 'Pi');
      final origUpdatedAt = live['updated_at'];

      nowSec += 300; // 5 minutes elapsed
      final updated = timedStore.attachSessionUsage(
        sessionKey: 'a' * 64,
        agent: 'Pi',
        startSec: nowSec - 300,
        endSec: nowSec,
        inputTokens: 1000,
        outputTokens: 200,
      );
      expect(updated, isNotNull);
      expect(updated!['updated_at'], origUpdatedAt);
      expect(updated['active_seconds'], 300);

      nowSec += 120; // 7 minutes total elapsed
      final done = timedStore.finish(workId: live['id'], summary: 'Done.');
      expect(done['active_seconds'], 420);
    });

    test('grown pre-v5 session does not attach to a second overlapping empty work', () {
      final nowSec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      final start = DateTime.fromMillisecondsSinceEpoch(
        (nowSec - 300) * 1000,
        isUtc: true,
      );
      // Pre-v5 populated work A (e.g. had 1000 tokens before session grew to 2000).
      final workA = store.log(
        'Populated v4 work',
        'Had earlier token count.',
        topic: 'Core',
        durationMinutes: 4,
        startedAt: start.toIso8601String(),
        agent: 'Pi',
        inputTokens: 1000,
        outputTokens: 200,
      );
      final workB = store.log(
        'Nearby empty work',
        'Must not steal grown session.',
        topic: 'Core',
        durationMinutes: 4,
        startedAt: start.add(const Duration(seconds: 15)).toIso8601String(),
        agent: 'Pi',
      );

      final res = store.attachSessionUsage(
        sessionKey: 'b' * 64,
        agent: 'Pi',
        startSec: nowSec - 290,
        endSec: nowSec - 60,
        inputTokens: 2000,
        outputTokens: 400,
      );
      expect(res, isNull);
      expect(store.get(workA['id'])!['input_tokens'], 1000);
      expect(store.get(workB['id'])!['input_tokens'], isNull);
    });

    test('cache-only recordExternalUsage updates existing work and does not duplicate on replay', () {
      final nowSec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      final start = DateTime.fromMillisecondsSinceEpoch(
        (nowSec - 200) * 1000,
        isUtc: true,
      );
      final existing = store.log(
        'Existing Pi task',
        'Done.',
        topic: 'Core',
        durationMinutes: 3,
        startedAt: start.toIso8601String(),
        agent: 'Pi',
      );

      final first = store.recordExternalUsage(
        agent: 'Pi',
        title: 'Existing Pi task',
        startSec: nowSec - 180,
        endSec: nowSec - 20,
        cacheReadTokens: 3500,
      );
      expect(first['matched'], isTrue);
      expect(first['created'], isFalse);
      expect((first['work'] as Map)['id'], existing['id']);
      expect(store.get(existing['id'])!['cache_read_tokens'], 3500);

      // Replay with exact same cache_read_tokens must NOT create a duplicate work!
      final replay = store.recordExternalUsage(
        agent: 'Pi',
        title: 'Existing Pi task',
        startSec: nowSec - 180,
        endSec: nowSec - 20,
        cacheReadTokens: 3500,
      );
      expect(replay['matched'], isTrue);
      expect(replay['created'], isFalse);
      expect(store.countWorks(days: 7), 1);
    });

    test('importLocalSessionUsage joins paths cleanly and normalizes backslash session keys', () {
      final home = createPrivateTempDirectory(prefix: 'aim-win-sess-');
      addTearDown(() {
        if (home.existsSync()) home.deleteSync(recursive: true);
      });
      final rel = r'proj\sub\session.jsonl';
      final normalized = rel.replaceAll('\\', '/');
      final sessionDir = Directory(p.join(home.path, '.pi', 'agent', 'sessions', 'proj', 'sub'))
        ..createSync(recursive: true);
      final file = File(p.join(sessionDir.path, 'session.jsonl'));
      final ts = DateTime.now().toUtc().toIso8601String();
      file.writeAsStringSync(
        '{"timestamp":"$ts","type":"message","message":{"role":"assistant","usage":{"input":120,"output":40}}}\n',
      );
      expect(normalized, 'proj/sub/session.jsonl');
      final store = openStore(dataDir: p.join(home.path, 'store'), environment: {'HOME': home.path});
      addTearDown(store.close);
      store.log('Win path test', 'Done.', agent: 'Pi', durationMinutes: 5);
      final res = importLocalSessionUsage(store, homeDir: home.path, environment: {'HOME': home.path});
      expect(res.scannedFiles, 1);
      expect(res.sessionsWithUsage, 1);
      expect(res.updatedWorks, 1);
    });
  });
}
