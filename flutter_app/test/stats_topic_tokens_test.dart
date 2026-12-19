import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_ai_monitor/app_state.dart';
import 'package:maprisma_ai_monitor/pages/stats_page.dart';
import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';

void main() {
  testWidgets('Stats By topic shows compact tokens only in Developer mode', (
    tester,
  ) async {
    final tmp = Directory.systemTemp.createTempSync('aim_stats_tok_');
    addTearDown(() => tmp.deleteSync(recursive: true));

    final dataDir = '${tmp.path}/data';
    final configPath = '${tmp.path}/config.json';
    final store = openStore(dataDir: dataDir, configPath: configPath);
    store.log(
      'Add token UI',
      'Added per-topic token display.',
      topic: 'AI Journal',
      durationMinutes: 10,
      agent: 'Pi',
      inputTokens: 1200,
      outputTokens: 300,
    );
    store.close();

    final state = AppState(
      home: tmp.path,
      dataDir: dataDir,
      configPath: configPath,
      enableTimers: false,
      persistUiPrefs: false,
    );
    state.init();
    state.setStatsPeriod('all');

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(
            listenable: state,
            builder: (context, _) => StatsPage(state: state),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Everyday mode hides token counts.
    expect(find.textContaining('1.5k tok'), findsNothing);

    // Switch to Developer mode -> By topic row shows compact token total.
    state.setExperienceMode('developer');
    await tester.pumpAndSettle();

    expect(find.textContaining('1.5k tok'), findsWidgets);
    state.dispose();
  });
}
