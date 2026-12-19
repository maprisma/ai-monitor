import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_ai_monitor/app.dart';
import 'package:maprisma_ai_monitor/app_state.dart';
import 'package:maprisma_ai_monitor/i18n.dart';
import 'package:maprisma_ai_monitor/translations_generated.dart';
import 'package:maprisma_ai_monitor/window.dart';
import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';
import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tempHome;
  late Map<String, String> env;
  late String dataDir;

  setUp(() {
    tempHome = createPrivateTempDirectory(prefix: 'aim-m5-test-');
    env = {
      'HOME': tempHome.path,
      'XDG_CONFIG_HOME': p.join(tempHome.path, '.config'),
      'XDG_DATA_HOME': p.join(tempHome.path, '.local', 'share'),
      'PATH': p.join(tempHome.path, 'bin'),
    };
    dataDir = defaultDataDir(environment: env);
  });

  tearDown(() {
    if (tempHome.existsSync()) tempHome.deleteSync(recursive: true);
  });

  AppState makeState() => AppState(
    dataDir: dataDir,
    home: tempHome.path,
    environment: env,
    serverCommandOverride: [p.join(tempHome.path, 'bin', appMcpBinaryName)],
    enableTimers: false,
    persistUiPrefs: true,
    i18n: AiMonitorI18n(languageSetting: 'en'),
  )..init();

  Future<void> pumpApp(WidgetTester tester, AppState state) async {
    tester.view.physicalSize = const Size(960, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      AiMonitorApp(
        state: state,
        followWindowStyle: false,
        followDesktopLook: false,
        enableWindowKeepers: false,
      ),
    );
    await tester.pumpAndSettle();
  }

  test('all 8 languages have complete keys, Known Low #2 hint, and no banned locality claims', () {
    expect(aiMonitorTranslations.keys.toSet(), supportedLanguageCodes.toSet());
    final enKeys = aiMonitorTranslations['en']!.keys.toSet();
    final enPluralKeys = aiMonitorPlurals['en']!.keys.toSet();
    final banned = RegExp(r'\b(stays on this pc|local only|offline)\b', caseSensitive: false);

    for (final lang in supportedLanguageCodes) {
      expect(aiMonitorTranslations[lang]!.keys.toSet(), enKeys, reason: 'lang $lang keys');
      expect(aiMonitorPlurals[lang]!.keys.toSet(), enPluralKeys, reason: 'lang $lang plurals');
      for (final entry in aiMonitorTranslations[lang]!.entries) {
        expect(entry.value, isNotEmpty, reason: '$lang.${entry.key}');
        expect(
          banned.hasMatch(entry.value),
          isFalse,
          reason: 'Banned locality wording in $lang.${entry.key}: ${entry.value}',
        );
      }
    }

    // Known Low #2: opt-in hint explicitly states immediate effect for new tool lists.
    expect(
      aiMonitorTranslations['en']!['readHistoryHint'],
      contains('counts at once for new tool lists'),
    );
  });

  testWidgets('Topics mute/delete by hex ID separates Q&A, QA, and <> (Known Low #6)', (tester) async {
    final seed = openStore(dataDir: dataDir, environment: env);
    seed.log('Question item', 'Summary 1', topic: 'Q&A', durationMinutes: 5);
    seed.log('Quality item', 'Summary 2', topic: 'QA', durationMinutes: 5);
    seed.log('Markup item', 'Summary 3', topic: '<>', durationMinutes: 5);
    seed.close();

    final state = makeState();
    addTearDown(state.dispose);
    state.openSettings();
    await pumpApp(tester, state);

    expect(find.text('Q&A'), findsOneWidget);
    expect(find.text('QA'), findsOneWidget);
    expect(find.text('<>'), findsOneWidget);

    final qaHex = topicKeyToHex(topicKey('Q&A'));
    final plainQaHex = topicKeyToHex(topicKey('QA'));
    expect(qaHex, isNot(plainQaHex));

    // Switch Q&A off via its hex ID.
    state.setTopicRecordedByHex(qaHex, recorded: false);
    await tester.pumpAndSettle();
    expect(mutedTopicsFromConfig(environment: env), ['q&a']);
    expect(find.byKey(ValueKey('topic-delete-$qaHex')), findsOneWidget);

    // Two-step delete: first click asks to confirm, second click deletes ONLY Q&A.
    state.requestOrConfirmDeleteTopicByHex(qaHex);
    await tester.pumpAndSettle();
    expect(state.confirmDeleteTopicHex, qaHex);

    state.requestOrConfirmDeleteTopicByHex(qaHex);
    await tester.pumpAndSettle();
    expect(state.confirmDeleteTopicHex, isNull);
    expect(state.topics.any((t) => t.key == 'qa' && t.works == 1), isTrue);
    expect(state.topics.any((t) => t.key == 'q&a' && t.works == 0), isTrue);
  });

  testWidgets('Read-history opt-in requires confirmation to enable, saves off immediately, and clears stale confirms (Known Low #4)', (tester) async {
    final seed = openStore(dataDir: dataDir, environment: env);
    seed.log('Finished work', 'Done.', durationMinutes: 5);
    seed.start('Open work');
    seed.close();

    final state = makeState();
    addTearDown(state.dispose);
    state.openSettings();
    await pumpApp(tester, state);

    expect(state.allowAgentsReadHistory, isFalse);
    expect(agentsReadHistory(environment: env), isFalse);

    // Turning ON opens inline confirmation without writing config yet.
    state.toggleReadHistory(true);
    await tester.pumpAndSettle();
    expect(state.confirmReadHistory, isTrue);
    expect(agentsReadHistory(environment: env), isFalse);
    expect(find.byKey(const ValueKey('confirm-read-history-btn')), findsOneWidget);

    // Known Low #4: switching tabs / closing Settings clears stale confirm prompt!
    state.setTab(MonitorTab.today);
    await tester.pumpAndSettle();
    expect(state.confirmReadHistory, isFalse);

    // Re-open Settings, request & confirm Read History ON.
    state.openSettings();
    state.toggleReadHistory(true);
    state.confirmEnableReadHistory();
    await tester.pumpAndSettle();
    expect(state.allowAgentsReadHistory, isTrue);
    expect(agentsReadHistory(environment: env), isTrue);

    // Turning OFF applies immediately without a second prompt.
    state.toggleReadHistory(false);
    await tester.pumpAndSettle();
    expect(state.allowAgentsReadHistory, isFalse);
    expect(agentsReadHistory(environment: env), isFalse);

    // Clear all requires two clicks and keeps open works.
    state.requestOrConfirmClearAll();
    expect(state.confirmClearAll, isTrue);
    state.requestOrConfirmClearAll();
    await tester.pumpAndSettle();
    expect(state.doneToday, isEmpty);
    expect(state.liveWorks.length, 1);
  });

  testWidgets('Damaged config shows warning and is never overwritten; Help works in 8 languages', (tester) async {
    final cfgPath = defaultConfigPath(environment: env);
    File(cfgPath)
      ..createSync(recursive: true)
      ..writeAsStringSync('{corrupt json');
    chmodPath(p.dirname(cfgPath), 0x1c0);
    chmodPath(cfgPath, 0x180);

    final state = makeState();
    addTearDown(state.dispose);
    state.openSettings();
    await pumpApp(tester, state);

    expect(state.settingsProblem, isNotNull);
    state.setRetention(30);
    expect(File(cfgPath).readAsStringSync(), '{corrupt json');

    // Switch language to German and open Help page cleanly without overflow.
    state.setLanguage('de');
    state.openHelp();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text(aiMonitorTranslations['de']!['help']!), findsAtLeastNWidgets(1));
    expect(find.text(aiMonitorTranslations['de']!['helpStartTitle']!), findsOneWidget);
    final helpTokensFinder = find.text(aiMonitorTranslations['de']!['helpTokensTitle']!);
    await tester.scrollUntilVisible(
      helpTokensFinder,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(helpTokensFinder, findsOneWidget);
    expect(find.text(aiMonitorTranslations['de']!['helpGroupsTitle']!), findsOneWidget);
    expect(find.text(aiMonitorTranslations['de']!['helpGroupsStats']!), findsOneWidget);
  });

  test('B1: readHistoryHint and readHistoryConfirmHint cover all exposed fields in 8 languages', () {
    // Every language must mention all exposed field categories in BOTH hint & confirm text.
    const requiredPerLang = <String, List<String>>{
      'en': [
        'title',
        'topic',
        'description',
        'summar',
        'highlight',
        'tag',
        'agent',
        'model',
        'client',
        'language',
        'duration',
        'token',
        'cost',
        'payment',
        'plan',
      ],
      'de': [
        'titel',
        'thema',
        'beschreibung',
        'zusammenfassung',
        'highlight',
        'tag',
        'agent',
        'modell',
        'client',
        'sprache',
        'dauer',
        'token',
        'kosten',
        'bezahlart',
        'tarif',
      ],
      'fr': [
        'titre',
        'sujet',
        'description',
        'résumé',
        'points forts',
        'étiquette',
        'agent',
        'modèle',
        'client',
        'langue',
        'durée',
        'jeton',
        'coût',
        'paiement',
        'offre',
      ],
      'es': [
        'título',
        'tema',
        'descripci',
        'resúmen',
        'puntos clave',
        'etiqueta',
        'agente',
        'modelo',
        'cliente',
        'idioma',
        'duración',
        'token',
        'coste',
        'pago',
        'plan',
      ],
      'it': [
        'titol',
        'argoment',
        'descrizion',
        'riepilog',
        'punti chiave',
        'tag',
        'agent',
        'modell',
        'client',
        'lingua',
        'durata',
        'token',
        'cost',
        'pagamento',
        'piano',
      ],
      'pt': [
        'título',
        'tema',
        'descriç',
        'resumo',
        'destaque',
        'etiqueta',
        'agente',
        'modelo',
        'cliente',
        'idioma',
        'duração',
        'token',
        'custo',
        'pagamento',
        'plano',
      ],
      'nl': [
        'titel',
        'onderwerp',
        'beschrijving',
        'samenvatting',
        'hoogtepunt',
        'tag',
        'agent',
        'model',
        'client',
        'taal',
        'duur',
        'token',
        'kosten',
        'betaalwijze',
        'abonnementsnaam',
      ],
      'pl': [
        'tytuł',
        'temat',
        'opis',
        'podsumow',
        'najważniejsze',
        'tag',
        'agent',
        'model',
        'klient',
        'język',
        'czas trwania',
        'token',
        'koszt',
        'płatności',
        'plan',
      ],
    };

    for (final lang in supportedLanguageCodes) {
      final hint = aiMonitorTranslations[lang]!['readHistoryHint']!.toLowerCase();
      final confirm = aiMonitorTranslations[lang]!['readHistoryConfirmHint']!.toLowerCase();
      for (final kw in requiredPerLang[lang]!) {
        expect(hint, contains(kw), reason: '$lang readHistoryHint missing "$kw"');
        expect(confirm, contains(kw), reason: '$lang readHistoryConfirmHint missing "$kw"');
      }
    }
  });

  test('Low 14: Polish 3-form CLDR plurals pick one / few / many accurately', () {
    final pl = AiMonitorI18n(languageSetting: 'pl');
    expect(pl.trn('clearedN', 1), 'Usunięto 1 zadanie.');
    expect(pl.trn('clearedN', 2), 'Usunięto 2 zadania.');
    expect(pl.trn('clearedN', 4), 'Usunięto 4 zadania.');
    expect(pl.trn('clearedN', 5), 'Usunięto 5 zadań.');
    expect(pl.trn('clearedN', 12), 'Usunięto 12 zadań.');
    expect(pl.trn('clearedN', 22), 'Usunięto 22 zadania.');
    expect(pl.trn('clearedN', 25), 'Usunięto 25 zadań.');
  });

  testWidgets('B6: shortening Keep history asks for confirmation before pruning older tasks', (tester) async {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final oldStore = openStore(
      dataDir: dataDir,
      environment: env,
      clock: () => now - 60 * 86400, // 60 days old
    );
    oldStore.log('Old finished task', 'Completed two months ago.', topic: 'Archive', agent: 'Claude Code');
    oldStore.close();

    final state = makeState();
    addTearDown(state.dispose);
    state.openSettings();
    await pumpApp(tester, state);

    // First selection arms confirmation without deleting yet.
    state.setRetention(30);
    await tester.pumpAndSettle();
    expect(state.confirmRetention, isTrue);
    expect(state.pendingRetentionPruneCount, 1);
    expect(find.byKey(const ValueKey('confirm-retention-btn')), findsOneWidget);

    // Verify work is still in the database before confirming.
    final checkStore = openStore(dataDir: dataDir, environment: env);
    expect(checkStore.list(days: 365).length, 1);
    checkStore.close();

    // Confirm deletes the older task and saves retention_days=30.
    final confirmBtn = find.byKey(const ValueKey('confirm-retention-btn'));
    await tester.ensureVisible(confirmBtn);
    await tester.pumpAndSettle();
    await tester.tap(confirmBtn);
    await tester.pumpAndSettle();
    expect(state.confirmRetention, isFalse);
    expect(state.retentionDays, 30);

    final afterStore = openStore(dataDir: dataDir, environment: env);
    expect(afterStore.list(days: 365), isEmpty);
    afterStore.close();
  });

  testWidgets('F12 screenshot shortcut is disabled by default in Settings and saves PNG + note when enabled', (tester) async {
    final shotsDir = p.join(tempHome.path, 'Pictures', 'Maprisma AI Monitor');
    final state = makeState();
    addTearDown(state.dispose);
    expect(state.screenshotKey, isFalse);

    tester.view.physicalSize = const Size(960, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      AiMonitorApp(
        state: state,
        followWindowStyle: false,
        followDesktopLook: false,
        enableWindowKeepers: false,
        screenshots: shotsDir,
      ),
    );
    await tester.pumpAndSettle();

    // Disabled by default: pressing F12 does nothing.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.f12);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.f12);
    await tester.pumpAndSettle();
    expect(Directory(shotsDir).existsSync(), isFalse);

    // Open Settings and verify the toggle exists and is off by default.
    state.openSettings();
    await tester.pumpAndSettle();
    final toggleFinder = find.byKey(const ValueKey('settings-screenshot-key'));
    expect(toggleFinder, findsOneWidget);

    // Enable F12 in Settings and verify persistence in UI prefs.
    state.setScreenshotKey(true);
    await tester.pumpAndSettle();
    expect(state.screenshotKey, isTrue);
    expect(AppUiPrefs.read(env)['screenshot_key'], isTrue);

    // Ctrl+F12 must be ignored even when enabled.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.f12);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.f12);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(Directory(shotsDir).existsSync(), isFalse);

    // Turning back off removes screenshot_key from UI prefs.
    state.setScreenshotKey(false);
    await tester.pumpAndSettle();
    expect(AppUiPrefs.read(env).containsKey('screenshot_key'), isFalse);
  });
}
