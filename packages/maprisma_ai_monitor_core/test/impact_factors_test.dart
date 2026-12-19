import 'dart:convert';
import 'dart:io';

import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';
import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group('impact factor schema validation', () {
    test('defaultImpactFactorTable round-trips cleanly', () {
      final def = defaultImpactFactorTable();
      final reparsed = parseImpactFactorJson(def.toPrettyJson());
      expect(reparsed.schemaVersion, impactFactorsSchemaVersion);
      expect(reparsed.version, def.version);
      expect(reparsed.energyWhPer1k.mid, def.energyWhPer1k.mid);
      expect(reparsed.directWaterMlPer1k.high, def.directWaterMlPer1k.high);
      expect(reparsed.indirectWaterMlPer1k.low, def.indirectWaterMlPer1k.low);
      expect(reparsed.sources.length, def.sources.length);
    });

    test('rejects invalid schema, units, ranges, weights, URLs, and oversized JSON', () {
      Map<String, Object?> base() => defaultImpactFactorTable().toJson();

      final badSchema = base()..['schema_version'] = 2;
      expect(() => parseImpactFactorJson(jsonEncode(badSchema)), throwsA(isA<ImpactFactorError>()));

      final badEnergyUnit = base()..['energy_unit'] = 'kWh/token';
      expect(() => parseImpactFactorJson(jsonEncode(badEnergyUnit)), throwsA(isA<ImpactFactorError>()));

      final badWaterUnit = base()..['water_unit'] = 'L/prompt';
      expect(() => parseImpactFactorJson(jsonEncode(badWaterUnit)), throwsA(isA<ImpactFactorError>()));

      final inverted = base()
        ..['energy_wh_per_1k_tokens'] = {'low': 2.0, 'mid': 1.0, 'high': 3.0};
      expect(() => parseImpactFactorJson(jsonEncode(inverted)), throwsA(isA<ImpactFactorError>()));

      final negative = base()
        ..['direct_water_ml_per_1k_tokens'] = {'low': -0.1, 'mid': 0.5, 'high': 1.0};
      expect(() => parseImpactFactorJson(jsonEncode(negative)), throwsA(isA<ImpactFactorError>()));

      final badWeight = base()..['cache_read_weight'] = 1.5;
      expect(() => parseImpactFactorJson(jsonEncode(badWeight)), throwsA(isA<ImpactFactorError>()));

      final emptySources = base()..['sources'] = <Object?>[];
      expect(() => parseImpactFactorJson(jsonEncode(emptySources)), throwsA(isA<ImpactFactorError>()));

      for (final badUrl in ['http://example.com/a', 'file:///etc/passwd', 'javascript:alert(1)']) {
        final badSrc = base()
          ..['sources'] = [
            {
              'name': 'Bad',
              'url': badUrl,
              'published_date': '2026-01',
              'scope_note': 'Test',
            },
          ];
        expect(
          () => parseImpactFactorJson(jsonEncode(badSrc)),
          throwsA(isA<ImpactFactorError>()),
          reason: badUrl,
        );
      }

      final huge = base()..['pad'] = 'x' * (impactFactorsMaxBytes + 100);
      expect(() => parseImpactFactorJson(jsonEncode(huge)), throwsA(isA<ImpactFactorError>()));
    });

    test('staticImpactResearchPrompt is static and specifies schema v1 units', () {
      expect(staticImpactResearchPrompt, contains('"schema_version": 1'));
      expect(staticImpactResearchPrompt, contains('Wh/1k_tokens'));
      expect(staticImpactResearchPrompt, contains('mL/1k_tokens'));
    });
  });

  group('estimateImpact', () {
    test('weights cache_read, avoids double-counting reasoning, and preserves coverage', () {
      final factors = defaultImpactFactorTable();
      final est = estimateImpact({
        'works': 4,
        'works_with_tokens': 2,
        'input_tokens': 1000,
        'output_tokens': 500,
        'cache_write_tokens': 500,
        'cache_read_tokens': 10000, // * 0.10 = 1000
        'reasoning_tokens': 400, // must NOT be added twice
      }, factors);

      expect(est.hasEstimate, isTrue);
      expect(est.coveredWorks, 2);
      expect(est.totalWorks, 4);
      expect(est.activeTokens, 3000);
      expect(est.energyWh.mid, closeTo(3.0, 0.0001));
      expect(est.energyWh.low, closeTo(0.9, 0.0001));
      expect(est.energyWh.high, closeTo(7.5, 0.0001));
      expect(est.directWaterMl.mid, closeTo(1.8, 0.0001));
      expect(est.indirectWaterMl.mid, closeTo(8.4, 0.0001));

      final empty = estimateImpact({'works': 3, 'works_with_tokens': 0}, factors);
      expect(empty.hasEstimate, isFalse);
      expect(empty.coveredWorks, 0);
      expect(empty.totalWorks, 3);
    });
  });

  group('safe persistence, diff, rollback, reset, and config toggle', () {
    late Directory tmp;
    late String cfgDir;
    late String cfgPath;

    setUp(() {
      tmp = createPrivateTempDirectory(prefix: 'aim-impact-');
      cfgDir = p.join(tmp.path, 'ai-monitor');
      cfgPath = p.join(cfgDir, configFileName);
    });

    tearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test('apply, diff, rollback, reset, and symlink refusal work safely', () {
      final initial = readImpactFactors(configDir: cfgDir);
      expect(initial.isCustom, isFalse);
      expect(initial.canRollback, isFalse);
      expect(initial.problem, isNull);

      final customJson = defaultImpactFactorTable().toJson();
      customJson['version'] = '2026.12-custom';
      customJson['energy_wh_per_1k_tokens'] = {'low': 0.2, 'mid': 0.8, 'high': 2.0};
      final custom = parseImpactFactorJson(jsonEncode(customJson));

      final diff = diffImpactFactors(initial.table, custom);
      expect(diff.any((l) => l.contains('2026.12-custom')), isTrue);
      expect(diff.any((l) => l.contains('energy (Wh/1k)')), isTrue);

      applyImpactFactors(custom, configDir: cfgDir);
      final activePath = p.join(cfgDir, impactFactorsFileName);
      expect(fileIdentity(activePath, noFollow: true)!.mode & 0xfff, 0x180);

      final afterApply = readImpactFactors(configDir: cfgDir);
      expect(afterApply.isCustom, isTrue);
      expect(afterApply.canRollback, isTrue);
      expect(afterApply.table.version, '2026.12-custom');

      // Symlink refusal on import.
      final symPath = p.join(tmp.path, 'link.json');
      Link(symPath).createSync(activePath);
      expect(() => loadImpactFactorFileForImport(symPath), throwsA(isA<ImpactFactorError>()));

      // Rollback restores built-in version snapshot.
      final restored = rollbackImpactFactors(configDir: cfgDir);
      expect(restored.version, '2026.12-default');
      final afterRollback = readImpactFactors(configDir: cfgDir);
      expect(afterRollback.canRollback, isFalse);

      // Corrupt file falls back cleanly to built-in defaults with problem set.
      File(activePath).writeAsStringSync('{corrupt');
      final corrupt = readImpactFactors(configDir: cfgDir);
      expect(corrupt.isCustom, isFalse);
      expect(corrupt.table.version, '2026.12-default');
      expect(corrupt.problem, isNotNull);

      resetImpactFactors(configDir: cfgDir);
      expect(File(activePath).existsSync(), isFalse);
    });

    test('impactEstimatesEnabled defaults false, persists, and fails closed on damaged config', () {
      expect(impactEstimatesEnabled(configPath: cfgPath), isFalse);
      writeImpactEstimatesEnabled(true, configPath: cfgPath);
      expect(impactEstimatesEnabled(configPath: cfgPath), isTrue);
      writeImpactEstimatesEnabled(false, configPath: cfgPath);
      expect(impactEstimatesEnabled(configPath: cfgPath), isFalse);

      File(cfgPath).writeAsStringSync('{broken');
      expect(impactEstimatesEnabled(configPath: cfgPath), isFalse);
    });

    test('invalid UTF-8 in active, backup, and import files fails gracefully without FormatException', () {
      Directory(cfgDir).createSync(recursive: true);
      final activePath = p.join(cfgDir, impactFactorsFileName);
      final prevPath = p.join(cfgDir, impactFactorsPrevFileName);
      final badBytes = <int>[0xff, 0xfe, 0x80, 0x81];

      // Invalid UTF-8 in active table -> fallback to built-in default with problem.
      File(activePath).writeAsBytesSync(badBytes);
      chmodPath(activePath, 0x180);
      final badActive = readImpactFactors(configDir: cfgDir);
      expect(badActive.isCustom, isFalse);
      expect(badActive.problem, contains('UTF-8'));

      // Invalid UTF-8 in backup file while active is valid -> does NOT throw.
      applyImpactFactors(defaultImpactFactorTable(), configDir: cfgDir);
      File(prevPath).writeAsBytesSync(badBytes);
      chmodPath(prevPath, 0x180);
      File(activePath).writeAsStringSync(defaultImpactFactorTable().toPrettyJson());
      chmodPath(activePath, 0x180);
      final badPrev = readImpactFactors(configDir: cfgDir);
      expect(badPrev.isCustom, isTrue);
      expect(badPrev.canRollback, isFalse);

      // Invalid UTF-8 in import file -> throws ImpactFactorError.
      final impPath = p.join(tmp.path, 'bad-utf8.json');
      File(impPath).writeAsBytesSync(badBytes);
      chmodPath(impPath, 0x180);
      expect(() => loadImpactFactorFileForImport(impPath), throwsA(isA<ImpactFactorError>()));
    });

    test('precision diff detects sub-percent changes, identical apply is a no-op, failed apply keeps backup', () {
      final a = defaultImpactFactorTable();
      final bJson = a.toJson()
        ..['version'] = '2026.12-b'
        ..['energy_wh_per_1k_tokens'] = {'low': 0.304, 'mid': 1.001, 'high': 2.5};
      final b = parseImpactFactorJson(jsonEncode(bJson));

      final diff = diffImpactFactors(a, b);
      expect(diff.any((l) => l.contains('0.304') && l.contains('1.001')), isTrue);

      applyImpactFactors(b, configDir: cfgDir);
      // Reapplying identical table b must NOT overwrite prev backup (a).
      applyImpactFactors(b, configDir: cfgDir);
      final cJson = b.toJson()..['version'] = '2026.12-c';
      final c = parseImpactFactorJson(jsonEncode(cJson));
      // Simulated failure before active write leaves prev (a) and active (b) intact.
      expect(
        () => applyImpactFactors(
          c,
          configDir: cfgDir,
          beforeActiveWriteForTest: () => throw const FileSystemException('disk full'),
        ),
        throwsA(isA<ImpactFactorError>()),
      );
      expect(readImpactFactors(configDir: cfgDir).table.version, '2026.12-b');
      final leftTmp = Directory(cfgDir)
          .listSync()
          .where((e) => e.path.endsWith('.tmp'))
          .toList();
      expect(leftTmp, isEmpty);

      // Failure during backup publication restores prior active table (b) and keeps prev (a).
      expect(
        () => applyImpactFactors(
          c,
          configDir: cfgDir,
          beforePrevPublishForTest: () => throw const FileSystemException('rename failed'),
        ),
        throwsA(isA<ImpactFactorError>()),
      );
      expect(readImpactFactors(configDir: cfgDir).table.version, '2026.12-b');
      final leftTmpAfterPubFail = Directory(cfgDir)
          .listSync()
          .where((e) => e.path.endsWith('.tmp'))
          .toList();
      expect(leftTmpAfterPubFail, isEmpty);

      final rolledBack = rollbackImpactFactors(configDir: cfgDir);
      expect(rolledBack.version, '2026.12-default');
    });

    test('failed backup publish preserves raw bytes even when active file is corrupt', () {
      Directory(cfgDir).createSync(recursive: true);
      final activePath = p.join(cfgDir, impactFactorsFileName);
      final corruptBytes = <int>[0xff, 0xfe, 0x80, 0x81, 0x00];
      File(activePath).writeAsBytesSync(corruptBytes);
      chmodPath(activePath, 0x180);

      final nextJson = defaultImpactFactorTable().toJson()
        ..['version'] = '2026.12-replace-corrupt';
      final next = parseImpactFactorJson(jsonEncode(nextJson));
      expect(
        () => applyImpactFactors(
          next,
          configDir: cfgDir,
          beforePrevPublishForTest: () => throw const FileSystemException('rename failed'),
        ),
        throwsA(isA<ImpactFactorError>()),
      );
      expect(File(activePath).readAsBytesSync(), corruptBytes);
      final leftTmp = Directory(cfgDir)
          .listSync()
          .where((e) => e.path.endsWith('.tmp'))
          .toList();
      expect(leftTmp, isEmpty);
    });

    test('cacheOverlapUncertain is true when cache read or cache write tokens are reported', () {
      final f = defaultImpactFactorTable();
      final none = estimateImpact({
        'works': 1,
        'works_with_tokens': 1,
        'input_tokens': 1000,
        'output_tokens': 500,
      }, f);
      expect(none.cacheOverlapUncertain, isFalse);

      final withRead = estimateImpact({
        'works': 1,
        'works_with_tokens': 1,
        'input_tokens': 1000,
        'cache_read_tokens': 200,
      }, f);
      expect(withRead.cacheOverlapUncertain, isTrue);

      final withWrite = estimateImpact({
        'works': 1,
        'works_with_tokens': 1,
        'input_tokens': 1000,
        'cache_write_tokens': 50,
      }, f);
      expect(withWrite.cacheOverlapUncertain, isTrue);
      expect(withWrite.cacheWriteTokens, 50);
    });
  });
}
