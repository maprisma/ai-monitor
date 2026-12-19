import 'dart:convert';
import 'dart:io';

import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';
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
}
