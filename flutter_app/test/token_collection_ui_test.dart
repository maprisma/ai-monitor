import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_ai_monitor/app_state.dart';
import 'package:maprisma_ai_monitor/i18n.dart';
import 'package:maprisma_ai_monitor/pages/map_page.dart';
import 'package:maprisma_ai_monitor/pages/settings_page.dart';
import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';
import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;

void main() {
  testWidgets(
    'Per-agent token collection toggle syncs between Map and Settings and gates import',
    (tester) async {
      final tempHome = createPrivateTempDirectory(prefix: 'aim_tok_ui_');
      addTearDown(() {
        if (tempHome.existsSync()) tempHome.deleteSync(recursive: true);
      });

      final env = <String, String>{
        'HOME': tempHome.path,
        'XDG_CONFIG_HOME': p.join(tempHome.path, '.config'),
        'XDG_DATA_HOME': p.join(tempHome.path, '.local', 'share'),
        'PATH': p.join(tempHome.path, 'bin'),
      };
      final dataDir = defaultDataDir(environment: env);
      final configPath = defaultConfigPath(environment: env);

      final nowSec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      final start = DateTime.fromMillisecondsSinceEpoch(
        (nowSec - 300) * 1000,
        isUtc: true,
      );

      final seed = openStore(
        dataDir: dataDir,
        configPath: configPath,
        environment: env,
      );
      final piWork = seed.log(
        'Pi UI task',
        'Ran UI update.',
        topic: 'UI',
        durationMinutes: 3,
        startedAt: start.toIso8601String(),
        agent: 'Pi',
      );
      seed.close();

      final piDir = Directory(p.join(tempHome.path, '.pi', 'agent', 'sessions', 'p'))
        ..createSync(recursive: true);
      final piFile = File(p.join(piDir.path, 's1.jsonl'))
        ..writeAsStringSync(jsonEncode({
          'timestamp': start.toIso8601String(),
          'message': {
            'usage': {
              'input': 1000,
              'output': 250,
              'cost': {'total': 0.02},
            },
          },
        }));

      final state = AppState(
        dataDir: dataDir,
        configPath: configPath,
        home: tempHome.path,
        environment: env,
        enableTimers: false,
        persistUiPrefs: false,
        i18n: AiMonitorI18n(languageSetting: 'en'),
      );
      addTearDown(state.dispose);
      state.init();
      expect(state.isTokenCollectionEnabledFor('pi'), isTrue);

      // Select Pi on Map page and verify toggle defaults ON.
      state.selectAgent('pi');
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: state,
              builder: (context, _) => MapPage(state: state),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final mapSwitch = find.byKey(const ValueKey('agent-token-collection-pi'));
      expect(mapSwitch, findsOneWidget);
      expect(tester.widget<Switch>(mapSwitch).value, isTrue);

      // Toggle OFF on Map -> persists false in config.json.
      await tester.ensureVisible(mapSwitch);
      await tester.tap(mapSwitch);
      await tester.pumpAndSettle();
      expect(state.isTokenCollectionEnabledFor('pi'), isFalse);
      expect(tokenCollectionForAgent('Pi', configPath: configPath, environment: env), isFalse);

      // Create a second non-overlapping Pi work and session file while disabled.
      final start2 = start.subtract(const Duration(minutes: 20));
      final verifyStore = openStore(dataDir: dataDir, configPath: configPath, environment: env);
      final piWork2 = verifyStore.log(
        'Pi second task',
        'Ran second task while disabled.',
        topic: 'UI',
        durationMinutes: 3,
        startedAt: start2.toIso8601String(),
        agent: 'Pi',
      );
      File(p.join(piDir.path, 's2.jsonl')).writeAsStringSync(jsonEncode({
        'timestamp': start2.toIso8601String(),
        'message': {
          'usage': {
            'input': 2000,
            'output': 400,
            'cost': {'total': 0.03},
          },
        },
      }));
      expect(piFile.existsSync(), isTrue);
      // Session import must skip Pi while disabled.
      final skippedRes = importLocalSessionUsage(verifyStore, homeDir: tempHome.path);
      expect(skippedRes.scannedFiles, 0);
      expect(verifyStore.get(piWork2['id'])!['input_tokens'], isNull);
      expect(verifyStore.get(piWork['id'])!['input_tokens'], 1000);
      verifyStore.close();

      // Switch to Settings page and confirm toggle reflects OFF.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: state,
              builder: (context, _) => MonitorSettingsPage(state: state),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final settingsToggle = find.byKey(const ValueKey('settings-token-collection-pi'));
      await tester.scrollUntilVisible(
        settingsToggle,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(settingsToggle, findsOneWidget);
      final settingsSwitch = find.descendant(
        of: settingsToggle,
        matching: find.byType(Switch),
      );
      expect(tester.widget<Switch>(settingsSwitch).value, isFalse);

      // Toggle ON in Settings -> persists true and immediately triggers backfill import.
      await tester.ensureVisible(settingsSwitch);
      await tester.pumpAndSettle();
      await tester.tap(settingsSwitch);
      await tester.pumpAndSettle();
      expect(state.isTokenCollectionEnabledFor('pi'), isTrue);
      expect(tokenCollectionForAgent('Pi', configPath: configPath, environment: env), isTrue);

      final afterStore = openStore(dataDir: dataDir, configPath: configPath, environment: env);
      expect(afterStore.get(piWork2['id'])!['input_tokens'], 2000);
      afterStore.close();
    },
  );
}
