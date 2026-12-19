import 'dart:convert';
import 'dart:io';

import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';
import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tempHome;
  late Map<String, String> env;
  late String cfgPath;

  setUp(() {
    tempHome = createPrivateTempDirectory(prefix: 'aim-cfg-test-');
    env = {
      'HOME': tempHome.path,
      'XDG_CONFIG_HOME': p.join(tempHome.path, '.config'),
      'XDG_DATA_HOME': p.join(tempHome.path, '.local', 'share'),
    };
    cfgPath = defaultConfigPath(environment: env);
  });

  tearDown(() {
    if (tempHome.existsSync()) tempHome.deleteSync(recursive: true);
  });

  test('missing config folder and file yield safe defaults', () {
    expect(readConfig(environment: env), isEmpty);
    final settings = readSettings(environment: env);
    expect(settings.retentionDays, defaultRetentionDays);
    expect(settings.agentsReadHistory, isFalse);
    expect(settings.problem, isNull);
    expect(retentionDaysForPrune(environment: env), defaultRetentionDays);
    expect(agentsReadHistory(environment: env), isFalse);
    expect(mutedTopicsFromConfig(environment: env), isEmpty);
  });

  test('writeConfig writes atomically with 0600 and preserves unknown keys', () {
    writeConfig((d) => d['custom_plugin_key'] = 'keep-me', environment: env);
    writeRetentionDays(90, environment: env);
    writeAgentsReadHistory(true, environment: env);
    writeBilling('claude', type: 'subscription', plan: 'Claude Max', environment: env);
    writeMutedTopic('Private Stuff', mute: true, environment: env);

    final info = fileIdentity(cfgPath, noFollow: true)!;
    expect(info.mode & 0xfff, 0x180);

    final cfg = readConfig(environment: env)!;
    expect(cfg['custom_plugin_key'], 'keep-me');
    expect(cfg['retention_days'], 90);
    expect(cfg['agents_read_history'], isTrue);
    expect(mutedTopicsFromConfig(environment: env), ['private stuff']);
    expect(
      billingForAgent('Claude Code', environment: env),
      (type: 'subscription', plan: 'Claude Max'),
    );
  });

  test('agentsReadHistory is true only for literal JSON true', () {
    for (final val in [false, null, 1, 'true', <Object?>[], <String, Object?>{}]) {
      writeConfig((d) => d['agents_read_history'] = val, environment: env);
      expect(agentsReadHistory(environment: env), isFalse, reason: 'val=$val');
    }
    writeAgentsReadHistory(true, environment: env);
    expect(agentsReadHistory(environment: env), isTrue);
  });

  test('unsafe, damaged, symlinked, or foreign config returns null and is never overwritten', () {
    final cfgDir = Directory(p.dirname(cfgPath))..createSync(recursive: true);
    chmodPath(cfgDir.path, 0x1c0);

    // 1. Corrupt JSON
    File(cfgPath).writeAsStringSync('{not valid json');
    chmodPath(cfgPath, 0x180);
    expect(readConfig(environment: env), isNull);
    expect(retentionDaysForPrune(environment: env), isNull);
    expect(agentsReadHistory(environment: env), isFalse);
    expect(readSettings(environment: env).problem, isNotNull);
    expect(
      () => writeRetentionDays(30, environment: env),
      throwsA(isA<SettingsError>()),
    );
    expect(File(cfgPath).readAsStringSync(), '{not valid json');

    // 2. Group-writable config file
    File(cfgPath).writeAsStringSync('{"agents_read_history": true}\n');
    chmodPath(cfgPath, 0x1b0); // 0660
    expect(readConfig(environment: env), isNull);
    expect(agentsReadHistory(environment: env), isFalse);
    expect(
      () => writeAgentsReadHistory(false, environment: env),
      throwsA(isA<SettingsError>()),
    );

    // 3. Symlinked config file
    final realFile = File(p.join(tempHome.path, 'target.json'))
      ..writeAsStringSync('{"agents_read_history": true}\n');
    File(cfgPath).deleteSync();
    Link(cfgPath).createSync(realFile.path);
    expect(readConfig(environment: env), isNull);
    expect(
      () => writeRetentionDays(30, environment: env),
      throwsA(isA<SettingsError>()),
    );
    Link(cfgPath).deleteSync();

    // 4. Oversized config (> 64 KiB)
    File(cfgPath).writeAsStringSync(jsonEncode({'big': 'x' * (configMaxBytes + 100)}));
    chmodPath(cfgPath, 0x180);
    expect(readConfig(environment: env), isNull);
    expect(
      () => writeRetentionDays(30, environment: env),
      throwsA(isA<SettingsError>()),
    );

    // 5. Foreign owner (simulated via expectedUid)
    File(cfgPath).writeAsStringSync('{"agents_read_history": true}\n');
    chmodPath(cfgPath, 0x180);
    expect(readConfig(environment: env, expectedUid: fileOwnerUid + 1), isNull);
    expect(
      () => writeRetentionDays(30, environment: env, expectedUid: fileOwnerUid + 1),
      throwsA(isA<SettingsError>()),
    );

    // 6. Group-writable config folder
    chmodPath(cfgDir.path, 0x1f8); // 0770
    expect(readConfig(environment: env), isNull);
    expect(
      () => writeRetentionDays(30, environment: env),
      throwsA(isA<SettingsError>()),
    );
    chmodPath(cfgDir.path, 0x1c0);
  });

  test('muted_topics enforces MAX_MUTED_TOPICS cap and cleans entries', () {
    writeConfig(
      (d) => d['muted_topics'] = [
        '  Taxes  ',
        'taxes',
        123,
        '',
        '   ',
        for (var i = 0; i < 120; i++) 'Topic $i',
      ],
      environment: env,
    );
    final muted = mutedTopicsFromConfig(environment: env);
    expect(muted.length, maxMutedTopics);
    expect(muted.first, 'taxes');
    expect(
      () => writeMutedTopic('One Too Many', mute: true, environment: env),
      throwsA(isA<SettingsError>()),
    );
  });

  test('billing supports pi and discovered dynamic add-on IDs while rejecting unknown/invalid IDs', () {
    final addons = Directory(p.join(tempHome.path, '.local', 'lib', 'maprisma', 'addons'))
      ..createSync(recursive: true);
    final openclawDir = Directory(p.join(addons.path, 'agent-openclaw'))..createSync();
    File(p.join(openclawDir.path, 'agent.toml')).writeAsStringSync(
      'command = "openclaw"\nname = "OpenClaw"\n[mcp]\npath = "~/.openclaw/openclaw.json"\nkey = "mcp.servers"\nwrite = "hook"\n',
    );
    final cursorDir = Directory(p.join(addons.path, 'agent-cursor-agent'))..createSync();
    File(p.join(cursorDir.path, 'agent.toml')).writeAsStringSync(
      'command = "cursor-agent"\nname = "Cursor Agent"\n[mcp]\npath = "~/.cursor/mcp.json"\n',
    );

    writeBilling('pi', type: 'local', environment: env);
    writeBilling('openclaw', type: 'local', environment: env);
    writeBilling('cursor-agent', type: 'subscription', plan: 'Pro', environment: env);

    final all = readBilling(environment: env);
    expect(all['pi'], (type: 'local', plan: null));
    expect(all['openclaw'], (type: 'local', plan: null));
    expect(all['cursor-agent'], (type: 'subscription', plan: 'Pro'));

    expect(billingForAgent('Pi', environment: env), (type: 'local', plan: null));
    expect(billingForAgent('OpenClaw', environment: env), (type: 'local', plan: null));
    expect(billingForAgent('Cursor Agent', environment: env), (type: 'subscription', plan: 'Pro'));

    // Removing an uninstalled dynamic add-on's stale billing entry still works.
    openclawDir.deleteSync(recursive: true);
    writeBilling('openclaw', type: null, environment: env);
    expect(readBilling(environment: env).containsKey('openclaw'), isFalse);

    // Missing HOME raises SettingsError (never ConnectError).
    expect(
      () => writeBilling('zed', type: 'free', configPath: cfgPath, environment: const {}),
      throwsA(isA<SettingsError>()),
    );

    expect(
      () => writeBilling('zed', type: 'free', environment: env),
      throwsA(isA<SettingsError>()),
    );
    expect(
      () => writeBilling('../bad', type: 'local', environment: env),
      throwsA(isA<SettingsError>()),
    );
    expect(
      () => writeBilling('Bad Agent', type: 'local', environment: env),
      throwsA(isA<SettingsError>()),
    );
  });

  test('tokenCollectionForAgent defaults true, persists overrides, and fails closed', () {
    expect(tokenCollectionForAgent('Pi', environment: env), isTrue);
    expect(tokenCollectionForAgent('Claude Code', environment: env), isTrue);
    expect(readTokenCollection(environment: env), isEmpty);

    writeConfig((d) => d['keep_me'] = 42, environment: env);
    writeTokenCollection('pi', enabled: false, environment: env);
    writeTokenCollection('claude', enabled: true, environment: env);

    expect(tokenCollectionForAgent('Pi', environment: env), isFalse);
    expect(tokenCollectionForAgent('pi', environment: env), isFalse);
    expect(tokenCollectionForAgent('Claude Code', environment: env), isTrue);
    expect(readTokenCollection(environment: env), {'pi': false, 'claude': true});
    expect(readConfig(environment: env)!['keep_me'], 42);

    expect(
      () => writeTokenCollection('unknown-agent-xyz', enabled: false, environment: env),
      throwsA(isA<SettingsError>()),
    );

    // Corrupt config fails closed (false) and is never overwritten.
    File(cfgPath).writeAsStringSync('{corrupt');
    chmodPath(cfgPath, 0x180);
    expect(tokenCollectionForAgent('Pi', environment: env), isFalse);
    expect(tokenCollectionForAgent('Claude Code', environment: env), isFalse);
    expect(
      () => writeTokenCollection('pi', enabled: true, environment: env),
      throwsA(isA<SettingsError>()),
    );
    expect(File(cfgPath).readAsStringSync(), '{corrupt');
  });

  test('tokenCollectionForAgent handles slash labels and versioned client suffixes', () {
    final cfgPath = defaultConfigPath(environment: env);
    Directory(p.dirname(cfgPath)).createSync(recursive: true);
    File(cfgPath).writeAsStringSync(
      jsonEncode({
        'token_collection': {
          'research-assistant': false,
          'pi': true,
          'claude': false,
        },
      }),
    );
    // Display labels preserve slashes as slugs.
    expect(tokenCollectionForAgent('Research/Assistant', environment: env), isFalse);
    expect(tokenCollectionForAgent('Research Assistant', environment: env), isFalse);
    // Versioned MCP clients strip /<version> and NEVER inspect the version suffix,
    // while non-version slash-containing client names keep the full string.
    expect(tokenCollectionForAgent('research-assistant/1.2.3', isClient: true, environment: env), isFalse);
    expect(tokenCollectionForAgent('pi-coding-agent/1.2.3-claude', isClient: true, environment: env), isTrue);
    expect(tokenCollectionForAgent('claude-code/2.0.0', isClient: true, environment: env), isFalse);
    expect(tokenCollectionForAgent('gateway/claude-code', isClient: true, environment: env), isFalse);

    File(cfgPath).writeAsStringSync(
      jsonEncode({
        'token_collection': {
          'pi': false,
          'claude': true,
        },
      }),
    );
    expect(tokenCollectionForAgent('pi-coding-agent/1.2.3', isClient: true, environment: env), isFalse);
    expect(tokenCollectionForAgent('pi-coding-agent/1.2.3-claude', isClient: true, environment: env), isFalse);
    expect(tokenCollectionForAgent('claude-code', isClient: true, environment: env), isTrue);
  });
}
