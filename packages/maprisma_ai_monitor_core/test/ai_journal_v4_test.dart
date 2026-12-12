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

  Store makeStore() => openStore(
    dataDir: dataDir,
    environment: env,
    clock: () => clockNow,
  );

  setUp(() {
    tempHome = createPrivateTempDirectory(prefix: 'aim-v4-test-');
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

  group('Git SHA and repository URL validation', () {
    test('cleanGitSha accepts 7-40 hex chars (lowercased) and rejects hostile/invalid values', () {
      expect(cleanGitSha('ABCDEF1'), 'abcdef1');
      expect(
        cleanGitSha('  0123456789abcdef0123456789ABCDEF01234567  '),
        '0123456789abcdef0123456789abcdef01234567',
      );
      expect(cleanGitSha('abc123'), isNull); // too short (6)
      expect(cleanGitSha('a' * 41), isNull); // too long (41)
      expect(cleanGitSha('zzzzzzz'), isNull); // non-hex
      expect(cleanGitSha('abcdef1; rm -rf /'), isNull);
      expect(cleanGitSha(1234567), isNull);
      expect(cleanGitSha(null), isNull);
    });

    test('cleanRepoUrl accepts github/gitlab/codeberg https URLs and rejects hostile URLs', () {
      expect(
        cleanRepoUrl('https://github.com/maprisma/ai-monitor'),
        'https://github.com/maprisma/ai-monitor',
      );
      expect(
        cleanRepoUrl('https://gitlab.com/team/sub-group/project'),
        'https://gitlab.com/team/sub-group/project',
      );
      expect(
        cleanRepoUrl('https://codeberg.org/user/repo/commit/abc1234'),
        'https://codeberg.org/user/repo/commit/abc1234',
      );

      // Hostile / disallowed URLs
      expect(cleanRepoUrl('javascript:alert(1)'), isNull);
      expect(cleanRepoUrl('http://github.com/maprisma/ai-monitor'), isNull);
      expect(cleanRepoUrl('https://evil.example/maprisma/ai-monitor'), isNull);
      expect(cleanRepoUrl('https://github.com/maprisma/../etc/passwd'), isNull);
      expect(cleanRepoUrl('https://github.com/maprisma/repo?token=secret'), isNull);
      expect(cleanRepoUrl('https://github.com/maprisma/repo#frag'), isNull);
      expect(cleanRepoUrl('https://github.com/onlyowner'), isNull);
      expect(cleanRepoUrl('https://github.com/a/${'b' * 250}'), isNull);
      // Embedded secret token in path must be rejected
      expect(
        cleanRepoUrl('https://github.com/user/ghp_1234567890abcdefghij123456'),
        isNull,
      );
      expect(cleanRepoUrl(42), isNull);
    });
  });

  group('Experience mode (ui_mode) in config.json', () {
    test('defaults to everyday, persists developer and everyday, rejects invalid values', () {
      expect(uiMode(environment: env), 'everyday');

      writeUiMode('developer', environment: env);
      expect(uiMode(environment: env), 'developer');

      writeUiMode('everyday', environment: env);
      expect(uiMode(environment: env), 'everyday');

      expect(
        () => writeUiMode('expert', environment: env),
        throwsA(isA<SettingsError>()),
      );
      expect(uiMode(environment: env), 'everyday');
    });
  });

  group('Schema v4 Git/GitHub fields, query matching, and MCP', () {
    test('start, finish, and log persist valid Git/GitHub fields and drop hostile ones', () {
      final store = makeStore();
      addTearDown(store.close);

      final started = store.start(
        'Refactor window blur',
        topic: 'Maprisma',
        agent: 'Claude Code',
        repoName: 'maprisma-ai-monitor',
        repoBranch: 'feat/journal',
        gitBaseSha: 'ABCDEF12',
        githubUrl: 'javascript:alert(1)',
      );
      expect(started['repo_name'], 'maprisma-ai-monitor');
      expect(started['repo_branch'], 'feat/journal');
      expect(started['git_base_sha'], 'abcdef12');
      expect(started['git_head_sha'], isNull);
      expect(started['github_url'], isNull);

      clockNow += 300;
      final finished = store.finish(
        workId: started['id'],
        summary: 'Updated blur flags cleanly.',
        gitHeadSha: '1234567890ABCDEF',
        githubUrl: 'https://github.com/maprisma/ai-monitor/commit/1234567',
      );
      expect(finished['git_base_sha'], 'abcdef12');
      expect(finished['git_head_sha'], '1234567890abcdef');
      expect(
        finished['github_url'],
        'https://github.com/maprisma/ai-monitor/commit/1234567',
      );

      final logged = store.log(
        'Quick browser note',
        'Planned summer road trip.',
        topic: 'Travel',
        agent: 'ChatGPT Web',
        durationMinutes: 10,
        repoName: 'trip-notes',
        githubUrl: 'https://github.com/user/../../etc',
      );
      expect(logged['repo_name'], 'trip-notes');
      expect(logged['github_url'], isNull);
    });

    test('list(query) and historyReport(query) match agent and repo_name', () {
      final store = makeStore();
      addTearDown(store.close);

      store.log(
        'Draft email',
        'Wrote reply to landlord.',
        topic: 'Mail',
        agent: 'ChatGPT Web',
      );
      store.log(
        'Fix build',
        'Updated cmake target.',
        topic: 'Coding',
        agent: 'Claude Code',
        repoName: 'maprisma-launcher',
      );

      final byAgent = store.list(days: 30, query: 'ChatGPT');
      expect(byAgent.map((w) => w['title']).toList(), ['Draft email']);

      final byRepo = store.list(days: 30, query: 'maprisma-launcher');
      expect(byRepo.map((w) => w['title']).toList(), ['Fix build']);

      final histDays = historyReport(store, days: 30, query: 'launcher');
      expect(histDays, hasLength(1));
      final works = (histDays.first['works'] as List).cast<Map<String, Object?>>();
      expect(works.map((w) => w['title']).toList(), ['Fix build']);
    });

    test('MCP work_start / work_finish / work_log accept Git/GitHub arguments', () {
      final server = McpServer(
        storeFactory: (_) => makeStore(),
        historyAllowed: () => true,
        ownerPid: 12345,
        ownerStarttime: 999,
      );
      server.startup();
      addTearDown(server.shutdown);

      final startRes = server.handleMessage({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {
          'name': 'work_start',
          'arguments': {
            'title': 'Add search bar',
            'repo_name': 'maprisma-ai-monitor',
            'repo_branch': 'main',
            'git_base_sha': 'aaaaaaa',
          },
        },
      })!;
      final startStructured =
          (startRes['result'] as Map)['structuredContent'] as Map;
      expect(startStructured['repo_name'], 'maprisma-ai-monitor');
      expect(startStructured['git_base_sha'], 'aaaaaaa');

      final finishRes = server.handleMessage({
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/call',
        'params': {
          'name': 'work_finish',
          'arguments': {
            'work_id': startStructured['id'],
            'summary': 'Added live history search.',
            'git_head_sha': 'bbbbbbb',
            'github_url': 'https://github.com/maprisma/ai-monitor',
          },
        },
      })!;
      final finishStructured =
          (finishRes['result'] as Map)['structuredContent'] as Map;
      expect(finishStructured['git_head_sha'], 'bbbbbbb');
      expect(finishStructured['github_url'], 'https://github.com/maprisma/ai-monitor');
    });

    test('formatWorkForAiHandoff omits Git details in Everyday mode and includes them in Developer mode', () {
      final work = <String, Object?>{
        'title': 'Fix dark theme contrast',
        'topic': 'Design',
        'agent': 'Claude Code',
        'active_seconds': 600,
        'summary': 'Raised card border contrast on dark themes.',
        'highlights': ['Adjusted outline alpha', 'Verified on KDE Plasma'],
        'repo_name': 'maprisma-ai-monitor',
        'repo_branch': 'main',
        'git_base_sha': '1111111aaaa',
        'git_head_sha': '2222222bbbb',
        'github_url': 'https://github.com/maprisma/ai-monitor',
      };

      final everyday = formatWorkForAiHandoff(work, developerMode: false);
      expect(everyday, contains('Task: Fix dark theme contrast'));
      expect(everyday, contains('Raised card border contrast'));
      expect(everyday, contains('- Adjusted outline alpha'));
      expect(everyday, isNot(contains('maprisma-ai-monitor')));
      expect(everyday, isNot(contains('1111111..2222222')));

      final dev = formatWorkForAiHandoff(work, developerMode: true);
      expect(dev, contains('Repository: maprisma-ai-monitor (main)'));
      expect(dev, contains('Commits: 1111111..2222222'));
      expect(dev, contains('Link: https://github.com/maprisma/ai-monitor'));
    });

    test('exportReport applies query filter to both Markdown and CSV exports', () {
      final store = makeStore();
      addTearDown(store.close);
      final outDir = p.join(tempHome.path, 'exports');

      store.log(
        'Refactor audio',
        'Fixed PipeWire sink.',
        topic: 'System',
        agent: 'Claude Code',
        durationMinutes: 10,
        repoName: 'audio-tools',
      );
      store.log(
        'Plan holiday',
        'Booked train tickets.',
        topic: 'Travel',
        agent: 'Gemini Web',
        durationMinutes: 20,
      );

      final mdPath = exportReport(
        store,
        days: 30,
        fmt: 'markdown',
        query: 'audio-tools',
        targetDir: outDir,
        environment: env,
      );
      final md = File(mdPath).readAsStringSync();
      expect(md, contains('Refactor audio'));
      expect(md, isNot(contains('Plan holiday')));
      expect(md, contains('Works: 1 · Active time: 10 min'));
      expect(md, contains('Search: audio-tools'));

      final csvPath = exportReport(
        store,
        days: 30,
        fmt: 'csv',
        query: 'Gemini',
        targetDir: outDir,
        environment: env,
      );
      final csv = File(csvPath).readAsStringSync();
      expect(csv, contains('Plan holiday'));
      expect(csv, isNot(contains('Refactor audio')));
    });

    test('MCP cross-assistant reads (work_list and resources) omit Git/GitHub fields', () {
      final server = McpServer(
        storeFactory: (_) => makeStore(),
        historyAllowed: () => true,
        ownerPid: 12345,
        ownerStarttime: 999,
      );
      server.startup();
      addTearDown(server.shutdown);

      server.handleMessage({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {
          'name': 'work_start',
          'arguments': {
            'title': 'Live git task',
            'repo_name': 'secret-repo',
            'repo_branch': 'private-branch',
            'git_base_sha': 'aaaaaaa',
            'github_url': 'https://github.com/org/secret-repo',
          },
        },
      });
      server.handleMessage({
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/call',
        'params': {
          'name': 'work_log',
          'arguments': {
            'title': 'Done git task',
            'summary': 'Shipped feature.',
            'repo_name': 'secret-repo',
            'repo_branch': 'main',
            'git_base_sha': '1111111',
            'git_head_sha': '2222222',
            'github_url': 'https://github.com/org/secret-repo',
          },
        },
      });

      const gitKeys = [
        'repo_name',
        'repo_branch',
        'git_base_sha',
        'git_head_sha',
        'github_url',
      ];

      final listRes = server.handleMessage({
        'jsonrpc': '2.0',
        'id': 3,
        'method': 'tools/call',
        'params': {'name': 'work_list', 'arguments': {'days': 30}},
      })!;
      final listedWorks =
          ((listRes['result'] as Map)['structuredContent'] as Map)['works'] as List;
      expect(listedWorks, hasLength(2));
      for (final w in listedWorks.cast<Map>()) {
        for (final k in gitKeys) {
          expect(w.containsKey(k), isFalse, reason: 'work_list leaked $k');
        }
      }

      for (final uri in const ['aimonitor://active', 'aimonitor://recent']) {
        final res = server.handleMessage({
          'jsonrpc': '2.0',
          'id': 4,
          'method': 'resources/read',
          'params': {'uri': uri},
        })!;
        final text =
            (((res['result'] as Map)['contents'] as List).first as Map)['text'] as String;
        final decoded = jsonDecode(text) as Map<String, Object?>;
        final works = (decoded['works'] as List).cast<Map>();
        expect(works, isNotEmpty);
        for (final w in works) {
          for (final k in gitKeys) {
            expect(w.containsKey(k), isFalse, reason: '$uri leaked $k');
          }
        }
      }
    });

    test('barStatusSnapshot reads a schema v3 database without migrating or modifying it', () {
      final dir = preparePrivateDir(dataDir);
      final dbPath = prepareDbFiles(dir);
      final rawDb = sqlite3.open(dbPath);
      defaultMigrations[1]!(rawDb);
      defaultMigrations[2]!(rawDb);
      defaultMigrations[3]!(rawDb);
      rawDb.execute('PRAGMA user_version = 3');
      rawDb.execute(
        "INSERT INTO works (id, title, topic, status, agent, started_at, updated_at, active_seconds) "
        "VALUES ('w-v3', 'Running on v3', 'Docs', 'active', 'Claude Code', "
        "'2026-12-05T19:40:00Z', '2026-12-05T19:40:00Z', 120)",
      );
      rawDb.dispose();

      final snap = barStatusSnapshot(
        dataDir: dataDir,
        environment: env,
        clock: () => clockNow,
      );
      expect(snap['ok'], isTrue);
      expect(snap['active'], 1);
      expect(snap['paused'], 0);
      expect((snap['live'] as List).first, containsPair('title', 'Running on v3'));

      // Verify schema was NOT modified (still user_version = 3).
      final checkDb = sqlite3.open(dbPath, mode: OpenMode.readOnly);
      addTearDown(checkDb.dispose);
      expect(checkDb.select('PRAGMA user_version').first.columnAt(0), 3);
    });

    test('list(query) matches decoded highlight strings containing quotes', () {
      final store = makeStore();
      addTearDown(store.close);

      store.log(
        'Newsletter prep',
        'Prepared monthly update.',
        topic: 'Writing',
        highlights: ['Reviewed "Draft" section carefully'],
      );
      store.log(
        'Other task',
        'Unrelated work.',
        topic: 'General',
        highlights: ['Checked calendar'],
      );

      final hits = store.list(days: 30, query: '"Draft"');
      expect(hits.map((w) => w['title']).toList(), ['Newsletter prep']);
    });

    test('MCP work_list query cannot match private repo_name indirectly while local store.list can', () {
      final store = makeStore();
      addTearDown(store.close);

      store.log(
        'Routine maintenance',
        'Updated dependencies.',
        topic: 'General',
        agent: 'Claude Code',
        repoName: 'top-secret-client-repo',
      );

      // Local store.list() matches repo_name by default
      expect(
        store.list(days: 30, query: 'top-secret-client-repo'),
        hasLength(1),
      );
      expect(
        store.list(days: 30, query: 'top-secret-client-repo', includeRepo: false),
        isEmpty,
      );

      // MCP work_list must NOT match private repo_name via query
      final server = McpServer(
        storeFactory: (_) => makeStore(),
        historyAllowed: () => true,
        ownerPid: 12345,
        ownerStarttime: 999,
      );
      server.startup();
      addTearDown(server.shutdown);

      final res = server.handleMessage({
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/call',
        'params': {
          'name': 'work_list',
          'arguments': {'days': 30, 'query': 'top-secret-client-repo'},
        },
      })!;
      final works =
          ((res['result'] as Map)['structuredContent'] as Map)['works'] as List;
      expect(works, isEmpty);
    });
  });
}
