import 'dart:convert';
import 'dart:io';

import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';
import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tempHome;
  late Directory binDir;
  late Map<String, String> env;
  late List<String> fakeServerCmd;

  void installFakeBin(String name) {
    final f = File(p.join(binDir.path, name))..writeAsStringSync('#!/bin/sh\n');
    chmodPath(f.path, 0x1ed); // 0755
  }

  setUp(() {
    tempHome = createPrivateTempDirectory(prefix: 'aim-conn-test-');
    binDir = Directory(p.join(tempHome.path, 'bin'))..createSync();
    env = {
      'HOME': tempHome.path,
      'XDG_CONFIG_HOME': p.join(tempHome.path, '.config'),
      'XDG_DATA_HOME': p.join(tempHome.path, '.local', 'share'),
      'PATH': binDir.path,
    };
    fakeServerCmd = [p.join(tempHome.path, 'opt', 'bin', appMcpBinaryName)];
  });

  tearDown(() {
    if (tempHome.existsSync()) tempHome.deleteSync(recursive: true);
  });

  group('Detection, paths, and agent configuration', () {
    test('detect returns all 9 built-in agents in fixed order; gemini requires its binary', () {
      Directory(p.join(tempHome.path, '.claude')).createSync();
      Directory(p.join(tempHome.path, '.gemini', 'antigravity-cli')).createSync(recursive: true);

      final list = detectAgents(
        home: tempHome.path,
        environment: env,
        serverCommandOverride: fakeServerCmd,
      );
      expect(list.map((a) => a['id']).toList(), [
        'claude',
        'agy',
        'gemini',
        'opencode',
        'copilot',
        'lmstudio',
        'codex',
        'goose',
        'pi',
      ]);
      expect(list.map((a) => a['mode']), everyElement('auto'));
      final byId = {for (final a in list) a['id'] as String: a};
      expect(byId['claude']!['installed'], isTrue);
      expect(byId['agy']!['installed'], isTrue);
      expect(byId['gemini']!['installed'], isFalse); // ~/.gemini alone does not count!

      installFakeBin('gemini');
      final list2 = detectAgents(
        home: tempHome.path,
        environment: env,
        serverCommandOverride: fakeServerCmd,
      );
      expect(list2.firstWhere((a) => a['id'] == 'gemini')['installed'], isTrue);
    });

    for (final id in ['codex', 'goose']) {
      test('$id connects, disconnects and supports undo', () {
        installFakeBin(id);
        final config = File(p.join(tempHome.path, id == 'codex' ? '.codex/config.toml' : '.config/goose/config.yaml'));
        config.parent.createSync(recursive: true);
        final original = id == 'codex'
            ? '# user settings\n[mcp_servers.other]\ncommand = "other"'
            : '# user settings\nextensions:\n  other:\n    enabled: true\n';
        config.writeAsStringSync(original);
        fakeServerCmd = [p.join(tempHome.path, 'AI Monitor', 'maprisma-ai-monitor.AppImage'), 'mcp'];
        Map detect() => detectAgents(home:tempHome.path,environment:env,serverCommandOverride:fakeServerCmd).singleWhere((a)=>a['id']==id);
        void connect() => connectAgent(id,home:tempHome.path,environment:env,serverCommandOverride:fakeServerCmd);
        void disconnect() => disconnectAgent(id,home:tempHome.path,environment:env,serverCommandOverride:fakeServerCmd);
        void undo() => undoAgentChange(home:tempHome.path,environment:env,serverCommandOverride:fakeServerCmd);
        expect(detect()['mode'],'auto');
        connect();
        expect(detect()['connected'],isTrue);
        expect(File('${config.path}.ai-monitor.bak').readAsStringSync(),original);
        final saved = config.readAsStringSync();
        connect();
        expect(config.readAsStringSync(),saved);
        disconnect();
        expect(config.readAsStringSync(),original);
        undo();
        expect(detect()['connected'],isTrue);
        disconnect();
        config.deleteSync();
        connect();
        expect(detect()['connected'],isTrue);
        undo();
        expect(config.existsSync(),isFalse);
        config.writeAsStringSync('invalid: [');
        expect(connect, throwsA(isA<ConnectError>()));
        expect(config.readAsStringSync(),'invalid: [');
      });
    }
    test('foreign TOML and YAML entries are protected', () {
      final codexDir = Directory(p.join(tempHome.path, '.codex'))..createSync();
      File(p.join(codexDir.path, 'config.toml')).writeAsStringSync(
        '[mcp_servers.ai-monitor]\ncommand = "/bin/true"\nargs = []\n',
      );
      final gooseDir = Directory(p.join(tempHome.path, '.config', 'goose'))
        ..createSync(recursive: true);
      File(p.join(gooseDir.path, 'config.yaml')).writeAsStringSync(
        'extensions:\n  ai-monitor:\n    enabled: true\n',
      );

      final detected = {
        for (final a in detectAgents(
          home: tempHome.path,
          environment: env,
          serverCommandOverride: fakeServerCmd,
        ))
          a['id'] as String: a,
      };
      expect(detected['codex']!['connected'], isFalse);
      expect(detected['goose']!['connected'], isFalse);

      expect(
        () => connectAgent('codex', home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd),
        throwsA(isA<ConnectError>()),
      );
      expect(
        () => disconnectAgent('goose', home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd),
        throwsA(isA<ConnectError>()),
      );
    });
  });

  group('Byte-identical JSON span editing, entry shapes, and shared GEMINI.md', () {
    test('existing config and rule files are byte-identical after connect + disconnect', () {
      Directory(p.join(tempHome.path, '.claude')).createSync();
      final cfgFile = File(p.join(tempHome.path, '.claude.json'));
      const originalJson = '{\n  "theme": "dark",\n  "mcpServers": {\n    "other": {"command": "/bin/x"}\n  },\n  "last": 1\n}\n';
      cfgFile.writeAsStringSync(originalJson);
      chmodPath(cfgFile.path, 0x1a0); // 0640 preserved

      final ruleFile = File(p.join(tempHome.path, '.claude', 'CLAUDE.md'));
      const originalRule = '# My rules\nKeep it concise.\n';
      ruleFile.writeAsStringSync(originalRule);

      final connected = connectAgent(
        'claude',
        home: tempHome.path,
        environment: env,
        serverCommandOverride: fakeServerCmd,
      );
      expect(connected['connected'], isTrue);
      expect(connected['rule'], isTrue);
      expect(connected['server_source'], 'app');

      // Backup created once (0600) with original content.
      final bak = File('${cfgFile.path}$backupSuffix');
      expect(bak.existsSync(), isTrue);
      expect(bak.readAsStringSync(), originalJson);
      expect(fileIdentity(bak.path, noFollow: true)!.mode & 0xfff, 0x180);
      expect(fileIdentity(cfgFile.path, noFollow: true)!.mode & 0xfff, 0x1a0);

      // Verify entry shape for claude.
      final parsed = jsonDecode(cfgFile.readAsStringSync()) as Map<String, dynamic>;
      final entry = parsed['mcpServers']['ai-monitor'] as Map<String, dynamic>;
      expect(entry['type'], 'stdio');
      expect(entry['command'], fakeServerCmd.first);
      expect(entry['args'], isEmpty);
      expect(entry['env'], isEmpty);

      // Second connect is a no-op.
      final again = connectAgent(
        'claude',
        home: tempHome.path,
        environment: env,
        serverCommandOverride: fakeServerCmd,
      );
      expect(again['connected'], isTrue);

      // Disconnect restores byte-identical content without warning.
      final disc = disconnectAgent(
        'claude',
        home: tempHome.path,
        environment: env,
        serverCommandOverride: fakeServerCmd,
      );
      expect(disc['connected'], isFalse);
      expect(disc['rule'], isFalse);
      expect(disc.containsKey('warning'), isFalse);
      expect(cfgFile.readAsStringSync(), originalJson);
      expect(ruleFile.readAsStringSync(), originalRule);
    });

    test('newly created files are deleted on disconnect and container shapes match per agent', () {
      installFakeBin('opencode');
      installFakeBin('copilot');
      installFakeBin('lms');

      final oc = connectAgent('opencode', home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd);
      final ocFile = File(oc['config_path'] as String);
      final ocJson = jsonDecode(ocFile.readAsStringSync()) as Map<String, dynamic>;
      expect(ocJson['mcp']['ai-monitor'], {'type': 'local', 'command': fakeServerCmd, 'enabled': true});

      // OpenCode disabled entry shows disconnected and is re-enabled on connect.
      ocFile.writeAsStringSync(
        '${const JsonEncoder.withIndent('  ').convert({'mcp': {'ai-monitor': {'type': 'local', 'command': fakeServerCmd, 'enabled': false}}})}\n',
      );
      expect(
        detectAgents(home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd)
            .firstWhere((a) => a['id'] == 'opencode')['connected'],
        isFalse,
      );
      connectAgent('opencode', home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd);
      expect(
        (jsonDecode(ocFile.readAsStringSync()) as Map)['mcp']['ai-monitor']['enabled'],
        isTrue,
      );

      disconnectAgent('opencode', home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd);
      expect(ocFile.existsSync(), isFalse);

      final cp = connectAgent('copilot', home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd);
      final cpJson = jsonDecode(File(cp['config_path'] as String).readAsStringSync()) as Map<String, dynamic>;
      expect(cpJson['mcpServers']['ai-monitor']['tools'], ['*']);

      final lm = connectAgent('lmstudio', home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd);
      expect(lm['rule'], isFalse);
      expect(lm['rule_path'], isNull);
    });

    test('shared GEMINI.md stays while either agy or gemini remains connected', () {
      installFakeBin('agy');
      installFakeBin('gemini');

      connectAgent('agy', home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd);
      connectAgent('gemini', home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd);
      final geminiMd = File(p.join(tempHome.path, '.gemini', 'GEMINI.md'));
      expect(geminiMd.existsSync(), isTrue);

      disconnectAgent('agy', home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd);
      expect(geminiMd.existsSync(), isTrue); // gemini still needs it

      disconnectAgent('gemini', home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd);
      expect(geminiMd.existsSync(), isFalse); // last one removed it
    });
  });

  group('Plugin coexistence and AppImage path stability', () {
    test('detects Omarchy plugin entry as connected, avoids duplicates, and disconnects cleanly', () {
      Directory(p.join(tempHome.path, '.claude')).createSync();
      final pluginLauncher = File(
        p.join(tempHome.path, 'plugin', 'scripts', pluginMcpLauncherName),
      )..createSync(recursive: true);

      final cfgFile = File(p.join(tempHome.path, '.claude.json'));
      cfgFile.writeAsStringSync(
        '${const JsonEncoder.withIndent('  ').convert({
          'mcpServers': {
            'ai-monitor': {
              'type': 'stdio',
              'command': pluginLauncher.path,
              'args': <String>[],
              'env': <String, Object?>{},
            },
          },
        })}\n',
      );

      final detected = detectAgents(
        home: tempHome.path,
        environment: env,
        serverCommandOverride: fakeServerCmd,
      ).firstWhere((a) => a['id'] == 'claude');
      expect(detected['connected'], isTrue);
      expect(detected['server_source'], 'plugin');
      expect(detected['problem'], isNull);

      // Connecting while plugin launcher exists keeps the live plugin entry without duplicating.
      final kept = connectAgent(
        'claude',
        home: tempHome.path,
        environment: env,
        serverCommandOverride: fakeServerCmd,
      );
      expect(kept['connected'], isTrue);
      expect(kept['server_source'], 'plugin');

      // Removing the plugin script makes connect upgrade seamlessly to the app's binary.
      pluginLauncher.deleteSync();
      final upgraded = connectAgent(
        'claude',
        home: tempHome.path,
        environment: env,
        serverCommandOverride: fakeServerCmd,
      );
      expect(upgraded['connected'], isTrue);
      expect(upgraded['server_source'], 'app');

      // Disconnect cleans up cleanly.
      final disc = disconnectAgent(
        'claude',
        home: tempHome.path,
        environment: env,
        serverCommandOverride: fakeServerCmd,
      );
      expect(disc['connected'], isFalse);
    });

    test('resolveServerCommand guards APPIMAGE with APPDIR and basename, refuses /tmp/.mount_* and relative PATH', () {
      final fakeAppImage = File(p.join(tempHome.path, 'Maprisma-AI-Monitor-0.1.0-x86_64.AppImage'))
        ..writeAsStringSync('#!/bin/sh\n');
      chmodPath(fakeAppImage.path, 0x1ed);

      const appDir = '/tmp/.mount_MaprisXYZ';
      const mountExe = '$appDir/usr/lib/maprisma-ai-monitor/maprisma-ai-monitor';

      // Valid AppImage: APPDIR set, exe inside APPDIR, basename contains ai-monitor or ai-journal.
      final cmd = resolveServerCommand(
        environment: {...env, 'APPIMAGE': fakeAppImage.path, 'APPDIR': appDir},
        executableOverride: mountExe,
      );
      expect(cmd, [fakeAppImage.path, 'mcp']);

      final journalAppImage = File(p.join(tempHome.path, 'Maprisma-AI-Journal-0.3.8-x86_64.AppImage'))
        ..writeAsStringSync('#!/bin/sh\n');
      chmodPath(journalAppImage.path, 0x1ed);
      final journalCmd = resolveServerCommand(
        environment: {...env, 'APPIMAGE': journalAppImage.path, 'APPDIR': appDir},
        executableOverride: mountExe,
      );
      expect(journalCmd, [journalAppImage.path, 'mcp']);

      // Inherited foreign APPIMAGE (e.g. Cursor.AppImage) is ignored when launched from tarball!
      final foreignAppImage = File(p.join(tempHome.path, 'Cursor.AppImage'))
        ..writeAsStringSync('#!/bin/sh\n');
      chmodPath(foreignAppImage.path, 0x1ed);
      final appRoot = Directory(p.join(tempHome.path, 'opt', 'maprisma-ai-monitor'))
        ..createSync(recursive: true);
      final mcpBin = File(p.join(appRoot.path, 'bin', appMcpBinaryName))
        ..createSync(recursive: true)
        ..writeAsStringSync('#!/bin/sh\n');
      chmodPath(mcpBin.path, 0x1ed);

      final fromTarball = resolveServerCommand(
        environment: {
          ...env,
          'APPIMAGE': foreignAppImage.path,
          'APPDIR': '/tmp/.mount_Cursor123',
        },
        executableOverride: p.join(appRoot.path, 'maprisma-ai-monitor'),
      );
      expect(fromTarball, [mcpBin.path]);

      // Foreign basename even with matching APPDIR is ignored (and ephemeral mount throws).
      expect(
        () => resolveServerCommand(
          environment: {...env, 'APPIMAGE': foreignAppImage.path, 'APPDIR': appDir},
          executableOverride: mountExe,
        ),
        throwsA(isA<ConnectError>()),
      );

      // Missing APPIMAGE from ephemeral mount throws.
      expect(
        () => resolveServerCommand(
          environment: env,
          executableOverride: mountExe,
        ),
        throwsA(isA<ConnectError>()),
      );

      // Relative PATH entry is ignored (Low 3).
      final relExe = p.join(tempHome.path, 'no-bin-here', 'maprisma-ai-monitor');
      final cmdRel = resolveServerCommand(
        environment: {...env, 'PATH': '.:relative/bin'},
        executableOverride: relExe,
      );
      expect(p.isAbsolute(cmdRel.first), isTrue);
    });

    test('undo restores previous plugin entry on switchToApp and guards shared journal', () {
      installFakeBin('claude');
      installFakeBin('opencode');
      final pluginLauncher = File(
        p.join(tempHome.path, '.config', 'omarchy', 'plugins', 'ubruckhaus.ai-monitor', 'scripts', pluginMcpLauncherName),
      )
        ..createSync(recursive: true)
        ..writeAsStringSync('#!/bin/sh\n');
      chmodPath(pluginLauncher.path, 0x1ed);

      final claudeCfg = File(p.join(tempHome.path, '.claude.json'))
        ..writeAsStringSync(
          '{\n  "mcpServers": {\n    "ai-monitor": {\n      "type": "stdio",\n      "command": "${pluginLauncher.path}",\n      "args": []\n    }\n  }\n}\n',
        );

      // Switch from plugin to app.
      final switched = connectAgent(
        'claude',
        switchToApp: true,
        home: tempHome.path,
        environment: env,
        serverCommandOverride: fakeServerCmd,
      );
      expect(switched['server_source'], 'app');
      final undoMeta = switched['undo']! as Map<String, Object?>;
      expect(undoMeta['agent'], 'claude');

      // Another tool modifies a different agent (pushes onto shared journal).
      connectAgent(
        'opencode',
        home: tempHome.path,
        environment: env,
        serverCommandOverride: fakeServerCmd,
      );

      // Guarded undo for claude refuses instead of silently undoing opencode!
      expect(
        () => undoAgentChange(
          expectAgent: 'claude',
          expectAction: 'connect',
          expectAt: undoMeta['at']! as String,
          home: tempHome.path,
          environment: env,
          serverCommandOverride: fakeServerCmd,
        ),
        throwsA(isA<ConnectError>()),
      );

      // Undo opencode first, then undo claude -> restores plugin entry!
      final undoneOc = undoAgentChange(
        expectAgent: 'opencode',
        home: tempHome.path,
        environment: env,
        serverCommandOverride: fakeServerCmd,
      );
      expect(undoneOc?['connected'], isFalse);

      final undoneClaude = undoAgentChange(
        expectAgent: 'claude',
        expectAction: 'connect',
        expectAt: undoMeta['at']! as String,
        home: tempHome.path,
        environment: env,
        serverCommandOverride: fakeServerCmd,
      );
      expect(undoneClaude?['connected'], isTrue);
      expect(undoneClaude?['server_source'], 'plugin');
      expect(claudeCfg.readAsStringSync(), contains(pluginLauncher.path));
    });
  });

  group('Security refusals, busy retries, undo, and guides', () {
    test('refuses symlinked config/rule, foreign entry, bad JSON, group-writable, opencode.jsonc', () {
      installFakeBin('claude');
      installFakeBin('opencode');

      // Symlinked rule stops connect BEFORE modifying ~/.claude.json.
      final target = File(p.join(tempHome.path, 'decoy.md'))..writeAsStringSync('hi\n');
      Directory(p.join(tempHome.path, '.claude')).createSync();
      Link(p.join(tempHome.path, '.claude', 'CLAUDE.md')).createSync(target.path);
      expect(
        () => connectAgent('claude', home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd),
        throwsA(isA<ConnectError>()),
      );
      expect(File(p.join(tempHome.path, '.claude.json')).existsSync(), isFalse);
      Link(p.join(tempHome.path, '.claude', 'CLAUDE.md')).deleteSync();

      // Foreign ai-monitor entry is refused and untouched.
      final cfg = File(p.join(tempHome.path, '.claude.json'))
        ..writeAsStringSync('{"mcpServers":{"ai-monitor":{"command":"/usr/bin/other"}}}\n');
      expect(
        () => connectAgent('claude', home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd),
        throwsA(isA<ConnectError>()),
      );
      disconnectAgent('claude', home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd);
      expect(cfg.readAsStringSync(), contains('/usr/bin/other'));

      // Group-writable config refused.
      cfg.writeAsStringSync('{}\n');
      chmodPath(cfg.path, 0x1b0);
      expect(
        () => connectAgent('claude', home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd),
        throwsA(isA<ConnectError>()),
      );
      chmodPath(cfg.path, 0x180);

      // opencode.jsonc reports problem.
      final ocDir = Directory(p.join(tempHome.path, '.config', 'opencode'))
        ..createSync(recursive: true);
      File(p.join(ocDir.path, 'opencode.jsonc')).writeAsStringSync('// comment\n{}\n');
      expect(
        () => connectAgent('opencode', home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd),
        throwsA(isA<ConnectError>().having((e) => e.message, 'msg', contains('opencode.jsonc'))),
      );
    });

    test('disconnect still removes MCP entry and returns warning when rule file is symlinked', () {
      installFakeBin('claude');
      connectAgent('claude', home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd);
      final ruleFile = File(p.join(tempHome.path, '.claude', 'CLAUDE.md'));
      final decoy = File(p.join(tempHome.path, 'other.md'))..writeAsStringSync(ruleBlockText);
      ruleFile.deleteSync();
      Link(ruleFile.path).createSync(decoy.path);

      final disc = disconnectAgent(
        'claude',
        home: tempHome.path,
        environment: env,
        serverCommandOverride: fakeServerCmd,
      );
      expect(disc['connected'], isFalse);
      expect(disc['warning'], isNotNull);
    });

    test('busy file retries once and succeeds, busy twice fails', () {
      installFakeBin('claude');
      final cfg = File(p.join(tempHome.path, '.claude.json'))..writeAsStringSync('{"a": 1}\n');
      var hits = 0;
      connectAgent(
        'claude',
        home: tempHome.path,
        environment: env,
        serverCommandOverride: fakeServerCmd,
        beforeReplace: (path) {
          if (path == cfg.path && hits == 0) {
            hits++;
            cfg.writeAsStringSync('{"a": 1, "b": 2}\n');
          }
        },
      );
      expect(hits, 1);
      expect(jsonDecode(cfg.readAsStringSync())['b'], 2);

      // Busy twice -> throws ConnectError.
      var busyCount = 0;
      expect(
        () => disconnectAgent(
          'claude',
          home: tempHome.path,
          environment: env,
          serverCommandOverride: fakeServerCmd,
          beforeReplace: (path) {
            if (path == cfg.path) {
              busyCount++;
              cfg.writeAsStringSync('${cfg.readAsStringSync()} ');
            }
          },
        ),
        throwsA(isA<ConnectError>().having((e) => e.message, 'msg', contains('busy'))),
      );
      expect(busyCount, 2);
    });

    test('undo reverses actions in LIFO order and respects partial changes', () {
      installFakeBin('claude');
      final rulePath = p.join(tempHome.path, '.claude', 'CLAUDE.md');
      Directory(p.dirname(rulePath)).createSync(recursive: true);
      File(rulePath).writeAsStringSync('$ruleBlockText\n'); // already had rule

      connectAgent('claude', home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd);
      final undone = undoAgentChange(home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd)!;
      expect(undone['undone'], 'connect');
      expect(undone['connected'], isFalse);
      expect(undone['rule'], isTrue); // rule wasn't added by connect, so undo kept it!
      expect(undoAgentChange(home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd), isNull);
    });

    test('every agent has a valid guide with absolute paths and non-empty snippet', () {
      for (final id in connectAgentIds) {
        final g = agentGuide(id, home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd);
        expect((g['title'] as String), isNotEmpty);
        expect((g['steps'] as List), isNotEmpty);
        expect((g['config_snippet'] as String), contains(fakeServerCmd.first));
        if (id == 'lmstudio') {
          expect(g['rule_text'], '');
        } else {
          expect((g['rule_text'] as String), contains(ruleStartMarker));
        }
        if (id == 'claude') {
          expect((g['steps'] as List).first, contains('settings.json'));
        }
      }
    });

    test('claude connect pre-allows only the 4 write-only tools and reverses cleanly', () {
      Directory(p.join(tempHome.path, '.claude')).createSync();
      final settingsFile = File(p.join(tempHome.path, '.claude', 'settings.json'));
      const originalSettings = '{\n  "theme": "dark",\n  "env": {"FOO": "1"}\n}\n';
      settingsFile.writeAsStringSync(originalSettings);

      connectAgent('claude', home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd);
      final parsed = jsonDecode(settingsFile.readAsStringSync()) as Map<String, Object?>;
      final allow = ((parsed['permissions'] as Map)['allow'] as List).cast<String>();
      expect(allow, claudeWriteAllowTools);
      expect(allow.any((t) => t.contains('work_list') || t.contains('work_report') || t.contains('*')), isFalse);

      // Re-connecting is idempotent.
      final afterFirst = settingsFile.readAsStringSync();
      connectAgent('claude', home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd);
      expect(settingsFile.readAsStringSync(), afterFirst);

      // Disconnect restores settings.json byte-identically.
      disconnectAgent('claude', home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd);
      expect(settingsFile.readAsStringSync(), originalSettings);

      // Undo reverses disconnect (re-adds permissions), second undo reverses connect (removes them).
      undoAgentChange(home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd);
      final reAdded = ((jsonDecode(settingsFile.readAsStringSync()) as Map)['permissions'] as Map)['allow'] as List;
      expect(reAdded, claudeWriteAllowTools);
      undoAgentChange(home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd);
      expect(settingsFile.readAsStringSync(), originalSettings);
    });

    test('claude connect preserves user allow entries and warns on damaged settings.json', () {
      Directory(p.join(tempHome.path, '.claude')).createSync();
      final settingsFile = File(p.join(tempHome.path, '.claude', 'settings.json'));
      settingsFile.writeAsStringSync(
        '{\n  "permissions": {\n    "allow": [\n      "Bash(git status)",\n      "mcp__ai-monitor__work_start"\n    ]\n  }\n}\n',
      );

      connectAgent('claude', home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd);
      final allow = (((jsonDecode(settingsFile.readAsStringSync()) as Map)['permissions'] as Map)['allow'] as List).cast<String>();
      expect(allow.first, 'Bash(git status)');
      expect(allow.where((t) => t == 'mcp__ai-monitor__work_start').length, 1);
      expect(allow.toSet().containsAll(claudeWriteAllowTools), isTrue);

      // Disconnect removes ONLY the 3 tools Connect added, keeping user's Bash and work_start.
      disconnectAgent('claude', home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd);
      final after = (((jsonDecode(settingsFile.readAsStringSync()) as Map)['permissions'] as Map)['allow'] as List).cast<String>();
      expect(after, ['Bash(git status)', 'mcp__ai-monitor__work_start']);

      // Damaged permissions.allow warns instead of blocking Connect.
      settingsFile.writeAsStringSync('{"permissions": {"allow": "not-a-list"}}\n');
      final res = connectAgent('claude', home: tempHome.path, environment: env, serverCommandOverride: fakeServerCmd);
      expect(res['connected'], isTrue);
      expect(res['warning'], isA<String>());
    });

    test('pi auto-connects with direct exposure and AGENTS.md rule, then disconnects cleanly', () {
      Directory(p.join(tempHome.path, '.pi', 'agent')).createSync(recursive: true);
      final mcpFile = File(p.join(tempHome.path, '.pi', 'agent', 'mcp.json'));
      final ruleFile = File(p.join(tempHome.path, '.pi', 'agent', 'AGENTS.md'));

      final res = connectAgent(
        'pi',
        home: tempHome.path,
        environment: env,
        serverCommandOverride: fakeServerCmd,
      );
      expect(res['connected'], isTrue);
      expect(res['rule'], isTrue);
      final parsed = jsonDecode(mcpFile.readAsStringSync()) as Map<String, Object?>;
      final entry = (parsed['mcpServers'] as Map)['ai-monitor'] as Map;
      expect(entry['command'], fakeServerCmd.first);
      expect(entry['exposure'], 'direct');
      expect(ruleFile.readAsStringSync(), contains(ruleStartMarker));

      final disc = disconnectAgent(
        'pi',
        home: tempHome.path,
        environment: env,
        serverCommandOverride: fakeServerCmd,
      );
      expect(disc['connected'], isFalse);
      expect(disc['rule'], isFalse);
    });

    test('dynamic Maprisma add-ons are discovered when installed or connected and ignore unsafe TOMLs', () {
      final addonsDir = Directory(p.join(tempHome.path, '.local', 'lib', 'maprisma', 'addons'))
        ..createSync(recursive: true);

      // 1. Uninstalled JSON auto add-on: hidden until installed.
      final cursorAddon = Directory(p.join(addonsDir.path, 'agent-cursor-agent'))..createSync();
      File(p.join(cursorAddon.path, 'agent.toml')).writeAsStringSync('''
command = "cursor-agent"
name = "Cursor Agent"
data = ["~/.cursor"]

[mcp]
path = "~/.cursor/mcp.json"
''');

      // 2. Installed manual JSON add-on with nested dotted key (like OpenClaw).
      final openclawAddon = Directory(p.join(addonsDir.path, 'agent-openclaw'))..createSync();
      File(p.join(openclawAddon.path, 'agent.toml')).writeAsStringSync('''
command = "openclaw"
name = "OpenClaw"
data = ["~/.openclaw"]

[mcp]
path = "~/.openclaw/openclaw.json"
key = "mcp.servers"
shape = "openclaw"
write = "hook"
''');
      final openclawDir = Directory(p.join(tempHome.path, '.openclaw'))..createSync();
      File(p.join(openclawDir.path, 'openclaw.json')).writeAsStringSync(
        '{"mcp": {"servers": {"ai-monitor": {"command": "/bin/true"}}}}\n',
      );

      // 3. Unsafe add-on with path traversal, unknown format, or group-writable dir: ignored.
      final badAddon = Directory(p.join(addonsDir.path, 'agent-evil'))..createSync();
      File(p.join(badAddon.path, 'agent.toml')).writeAsStringSync('''
command = "evil"
name = "Evil"
data = ["~/.evil"]

[mcp]
path = "~/../etc/passwd"
''');
      Directory(p.join(tempHome.path, '.evil')).createSync();

      final weirdFmtAddon = Directory(p.join(addonsDir.path, 'agent-weirdfmt'))..createSync();
      File(p.join(weirdFmtAddon.path, 'agent.toml')).writeAsStringSync('''
command = "weirdfmt"
name = "WeirdFmt"
data = ["~/.weirdfmt"]

[mcp]
path = "~/.weirdfmt/cfg.jsonc"
format = "jsonc"
''');
      Directory(p.join(tempHome.path, '.weirdfmt')).createSync();

      final writableAddon = Directory(p.join(addonsDir.path, 'agent-worldwrite'))..createSync();
      File(p.join(writableAddon.path, 'agent.toml')).writeAsStringSync('''
command = "worldwrite"
name = "WorldWrite"
data = ["~/.worldwrite"]

[mcp]
path = "~/.worldwrite/mcp.json"
''');
      chmodPath(writableAddon.path, 0x1ff); // 0777
      Directory(p.join(tempHome.path, '.worldwrite')).createSync();

      final list1 = detectAgents(
        home: tempHome.path,
        environment: env,
        serverCommandOverride: fakeServerCmd,
      );
      final ids1 = list1.map((a) => a['id']).toList();
      expect(ids1, isNot(contains('cursor-agent'))); // not installed yet
      expect(ids1, isNot(contains('evil'))); // unsafe path rejected
      expect(ids1, isNot(contains('weirdfmt'))); // unknown format rejected
      expect(ids1, isNot(contains('worldwrite'))); // writable dir rejected
      expect(ids1, contains('openclaw'));
      final openclaw = list1.firstWhere((a) => a['id'] == 'openclaw');
      expect(openclaw['mode'], 'manual');
      expect(openclaw['connected'], isTrue);
      final openclawGuide = agentGuide(
        'openclaw',
        home: tempHome.path,
        environment: env,
        serverCommandOverride: fakeServerCmd,
      );
      expect(openclawGuide['config_snippet'], contains('"servers"'));

      // Install cursor-agent and verify dynamic auto connect/disconnect/undo!
      Directory(p.join(tempHome.path, '.cursor')).createSync();
      final list2 = detectAgents(
        home: tempHome.path,
        environment: env,
        serverCommandOverride: fakeServerCmd,
      );
      final cursor = list2.firstWhere((a) => a['id'] == 'cursor-agent');
      expect(cursor['mode'], 'auto');
      expect(cursor['installed'], isTrue);

      final conn = connectAgent(
        'cursor-agent',
        home: tempHome.path,
        environment: env,
        serverCommandOverride: fakeServerCmd,
      );
      expect(conn['connected'], isTrue);
      final undone = undoAgentChange(
        home: tempHome.path,
        environment: env,
        serverCommandOverride: fakeServerCmd,
      );
      expect(undone?['connected'], isFalse);
    });
  });
}
