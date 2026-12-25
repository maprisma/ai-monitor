import 'dart:convert';
import 'dart:io';

import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';
import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tempRoot;
  late Directory homeDir;
  late Directory outsideDir;
  late Map<String, String> env;

  setUp(() {
    tempRoot = createPrivateTempDirectory(prefix: 'aim-analyze-test-');
    homeDir = Directory(p.join(tempRoot.path, 'home'))..createSync();
    outsideDir = Directory(p.join(tempRoot.path, 'outside'))..createSync();
    env = {
      'HOME': homeDir.path,
      'XDG_CONFIG_HOME': p.join(homeDir.path, '.config'),
      'PATH': '',
    };
  });

  tearDown(() {
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  void writeFile(String relPath, String content) {
    final f = File(p.join(homeDir.path, relPath));
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(content);
  }

  test('MCP command spelling is independent of the working directory', () {
    final previous = Directory.current;
    try {
      Directory.current = homeDir;
      writeFile('.claude.json', jsonEncode({
        'mcpServers': {
          for (final cmd in ['npx', '~/bin/mcp', './server'])
            cmd: {'command': cmd},
        },
      }));
      final result = analyzeSetup(home: homeDir.path, environment: env);
      expect(result.mcps.map((m) => m.command), unorderedEquals(['npx', '~/bin/mcp', './server']));
    } finally {
      Directory.current = previous;
    }
  });

  test('Windows executable checks ignore empty PATHEXT segments', () {
    final bare = File(p.join(homeDir.path, 'tool'))..writeAsStringSync('');
    final exe = File('${bare.path}.exe')..writeAsStringSync('');
    writeFile('.claude.json', jsonEncode({
      'mcpServers': {
        'bare': {'command': bare.path}, 'exe': {'command': exe.path},
      },
    }));
    for (final extensions in ['', ' exe ;;.CMD;']) {
      final result = analyzeSetup(home: homeDir.path, environment: {...env, 'PATHEXT': extensions});
      expect(result.mcps.firstWhere((m) => m.name == 'bare').commandFound, isFalse);
      expect(result.mcps.firstWhere((m) => m.name == 'exe').commandFound, isTrue);
    }
  }, skip: !Platform.isWindows);

  test('TOML and YAML commands retain Windows path separators', () {
    const command = r'D:\Example Tools\bin\fixture.exe';
    final quoted = jsonEncode(command);
    writeFile('.codex/config.toml', '[mcp_servers.fixture]\ncommand = $quoted\n');
    writeFile('.config/goose/config.yaml', 'extensions:\n  fixture:\n    type: stdio\n    cmd: $quoted\n');
    final result = analyzeSetup(home: homeDir.path, environment: env);
    final entry = result.mcps.singleWhere((m) => m.name == 'fixture');
    expect(entry.command, command);
    expect(entry.agents, containsAll(['Codex', 'Goose']));
  });

  test('empty home returns empty SetupAnalysis', () {
    final res = analyzeSetup(home: homeDir.path, environment: env);
    expect(res.isEmpty, isTrue);
    expect(res.rules, isEmpty);
    expect(res.skills, isEmpty);
    expect(res.mcps, isEmpty);
    expect(res.assistants, isEmpty);
    expect(res.tips, isEmpty);
    expect(res.totals.rules, 0);
    expect(res.totals.skills, 0);
    expect(res.totals.mcps, 0);
    expect(res.totals.mcpsMissing, 0);
  });

  test('rules scanning extracts headings, ignores code fences, redacts secrets, and flags >200 lines', () {
    final longBody = List.generate(205, (i) => 'Line $i of guidance.').join('\n');
    writeFile(
      '.claude/CLAUDE.md',
      '''# Global Rules
```md
# Not A Heading Inside Fence
```
## Secret Key sk-1234567890abcdefghijklmnop
$longBody
''',
    );

    final res = analyzeSetup(home: homeDir.path, environment: env);
    expect(res.rules, hasLength(1));
    final rule = res.rules.first;
    expect(rule.label, 'Claude Code');
    expect(rule.name, 'CLAUDE.md');
    expect(rule.path, '~/.claude/CLAUDE.md');
    expect(rule.lines, greaterThan(200));
    expect(rule.level, 'heavy');
    expect(rule.headings, contains('Global Rules'));
    expect(rule.headings, isNot(contains('Not A Heading Inside Fence')));
    expect(rule.headings.join(' '), isNot(contains('sk-1234567890')));
    expect(rule.headings.join(' '), contains(redactedPlaceholder));
    expect(res.tips.any((t) => t.code == 'large_rules'), isTrue);
  });

  test('follows user-owned symlinks outside home (e.g. data drive) but refuses system paths', () {
    final outsideRule = File(p.join(outsideDir.path, 'custom-rules.md'))
      ..writeAsStringSync('# External Rule\nUser-owned rule on data drive.\n');
    Directory(p.join(homeDir.path, '.claude')).createSync(recursive: true);
    Link(p.join(homeDir.path, '.claude', 'CLAUDE.md'))
        .createSync(outsideRule.path);

    final outsideSkill = Directory(p.join(outsideDir.path, 'data-skill'))
      ..createSync(recursive: true);
    File(p.join(outsideSkill.path, 'SKILL.md')).writeAsStringSync(
      '---\nname: data-skill\ndescription: Skill stored on secondary drive\n---\n# Data Skill\n',
    );
    Directory(p.join(homeDir.path, '.agents', 'skills'))
        .createSync(recursive: true);
    Link(p.join(homeDir.path, '.agents', 'skills', 'data-skill'))
        .createSync(outsideSkill.path);

    // Symlink to a system file under /etc must still be refused.
    if (File('/etc/hosts').existsSync()) {
      Directory(p.join(homeDir.path, '.codex')).createSync(recursive: true);
      Link(p.join(homeDir.path, '.codex', 'AGENTS.md'))
          .createSync('/etc/hosts');
    }

    final res = analyzeSetup(home: homeDir.path, environment: env);
    expect(res.rules.map((r) => r.label), contains('Claude Code'));
    expect(res.rules.map((r) => r.label), isNot(contains('Codex')));
    expect(res.skills.map((s) => s.name), contains('data-skill'));
  });

  test('skills deduplicate symlinks within home and flag duplicate names with different realpaths', () {
    writeFile(
      '.agents/skills/python/SKILL.md',
      '''---
name: python
description: >
  Python helper with token ghp_123456789012345678901234567890123456.
---
# Usage
Details here.
''',
    );
    Directory(p.join(homeDir.path, '.agents', 'skills', 'python', 'scripts'))
        .createSync(recursive: true);

    // Symlink same skill into Claude Code skills -> deduplicated, agents merged
    Directory(p.join(homeDir.path, '.claude', 'skills'))
        .createSync(recursive: true);
    Link(p.join(homeDir.path, '.claude', 'skills', 'python')).createSync(
      p.join(homeDir.path, '.agents', 'skills', 'python'),
    );

    // Distinct copy with same name in Gemini CLI -> shadowed!
    writeFile(
      '.gemini/skills/python-copy/SKILL.md',
      '''---
name: python
description: Duplicate copy in Gemini folder.
---
# Alt Usage
''',
    );

    final res = analyzeSetup(home: homeDir.path, environment: env);
    expect(res.skills, hasLength(2));
    final shared = res.skills.firstWhere((s) => s.agents.contains('Shared'));
    expect(shared.agents, containsAll(['Shared', 'Claude Code']));
    expect(shared.extras, contains('scripts'));
    expect(shared.headings, contains('Usage'));
    expect(shared.description, isNot(contains('ghp_1234567890')));
    expect(shared.description, contains(redactedPlaceholder));
    expect(shared.shadowed, isTrue);
    expect(res.skills.every((s) => s.shadowed), isTrue);
    expect(res.tips.any((t) => t.code == 'duplicate_skills'), isTrue);
  });

  test('MCP scanning parses JSON and Codex TOML without leaking env values, headers, or URL secrets', () {
    final fakeBin = File(p.join(homeDir.path, 'bin', Platform.isWindows ? 'my-mcp.exe' : 'my-mcp'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('#!/bin/sh\n');
    chmodPath(fakeBin.path, 0x1ed);

    writeFile(
      '.claude.json',
      jsonEncode({
        'mcpServers': {
          'local-ok': {
            'command': fakeBin.path,
            'env': {
              'API_SECRET': 'super-secret-value-99999',
              'MODE': 'prod',
            },
          },
          'missing-srv': {
            'command': '/nonexistent/path/missing-mcp-bin',
          },
          'remote-srv': {
            'url': 'https://user:pass123@mcp.example.com:8443/v1/sse?api_key=leakme',
            'headers': {
              'Authorization': 'Bearer supersecretbearertoken123456',
            },
          },
        },
      }),
    );

    writeFile(
      '.codex/config.toml',
      '''
[mcp_servers.local-ok]
command = ${jsonEncode(fakeBin.path)}

[mcp_servers.local-ok.env]
CODEX_TOKEN = "codex-secret-value-never-show"

[mcp_servers."codex-remote"]
url = "https://codex:pw@api.codex.test/mcp?token=secretquery"
''',
    );

    final res = analyzeSetup(home: homeDir.path, environment: env);
    final serialized = jsonEncode(res.toJson());

    // Zero secret leakage!
    expect(serialized, isNot(contains('super-secret-value-99999')));
    expect(serialized, isNot(contains('codex-secret-value-never-show')));
    expect(serialized, isNot(contains('supersecretbearertoken123456')));
    expect(serialized, isNot(contains('pass123')));
    expect(serialized, isNot(contains('leakme')));
    expect(serialized, isNot(contains('secretquery')));

    final localOk = res.mcps.firstWhere((m) => m.name == 'local-ok');
    expect(localOk.agents, containsAll(['Claude Code', 'Codex']));
    expect(localOk.transport, 'local');
    expect(localOk.commandFound, isTrue);
    expect(localOk.envKeys, containsAll(['API_SECRET', 'MODE', 'CODEX_TOKEN']));

    final missing = res.mcps.firstWhere((m) => m.name == 'missing-srv');
    expect(missing.commandFound, isFalse);

    final remote = res.mcps.firstWhere((m) => m.name == 'remote-srv');
    expect(remote.transport, 'remote');
    expect(remote.remoteHost, 'https://mcp.example.com:8443');

    final codexRemote = res.mcps.firstWhere((m) => m.name == 'codex-remote');
    expect(codexRemote.remoteHost, 'https://api.codex.test');

    expect(res.totals.mcpsMissing, 1);
    expect(res.tips.any((t) => t.code == 'missing_mcp'), isTrue);
    expect(res.assistants.any((a) => a.name == 'Claude Code'), isTrue);
    expect(res.assistants.any((a) => a.name == 'Codex'), isTrue);
  });

  test('follows user-owned symlinked parent directories outside home', () {
    final outsideClaude = Directory(p.join(outsideDir.path, 'claude_dir'))
      ..createSync(recursive: true);
    File(p.join(outsideClaude.path, 'CLAUDE.md'))
        .writeAsStringSync('# External Parent Dir Rule\n');
    // Symlink ~/.claude -> /outside/claude_dir (CLAUDE.md itself is a regular file)
    Link(p.join(homeDir.path, '.claude')).createSync(outsideClaude.path);

    final res = analyzeSetup(home: homeDir.path, environment: env);
    expect(res.rules, hasLength(1));
    expect(res.rules.first.label, 'Claude Code');
  });

  test('Codex TOML parser ignores fake tables and commands inside multiline triple-quoted strings', () {
    final fakeBin = File(p.join(homeDir.path, 'bin', 'real-mcp'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('#!/bin/sh\n');
    chmodPath(fakeBin.path, 0x1ed);

    writeFile(
      '.codex/config.toml',
      '''
[mcp_servers.real]
command = ${jsonEncode(fakeBin.path)}

[mcp_servers.real.env]
CERT = """
line1
[mcp_servers.injected]
command = "/bin/injected"
SECRET_VALUE = "never-leak-this-multiline-secret"
"""
SINGLE_MULTI = \'\'\'
[mcp_servers.injected2]
url = "https://evil.example/mcp"
\'\'\'
AFTER_KEY = "ok"
''',
    );

    final res = analyzeSetup(home: homeDir.path, environment: env);
    final serialized = jsonEncode(res.toJson());
    expect(res.mcps, hasLength(1));
    expect(res.mcps.first.name, 'real');
    expect(res.mcps.first.envKeys, containsAll(['CERT', 'SINGLE_MULTI', 'AFTER_KEY']));
    expect(serialized, isNot(contains('injected')));
    expect(serialized, isNot(contains('never-leak-this-multiline-secret')));
    expect(serialized, isNot(contains('evil.example')));
  });

  test('same-named MCP servers with different commands or transports stay separate with unique ids', () {
    final binA = File(p.join(homeDir.path, 'bin', 'srv-a'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('#!/bin/sh\n');
    chmodPath(binA.path, 0x1ed);

    writeFile(
      '.claude.json',
      jsonEncode({
        'mcpServers': {
          'github': {'command': binA.path},
        },
      }),
    );
    writeFile(
      '.gemini/settings.json',
      jsonEncode({
        'mcpServers': {
          'github': {'url': 'https://mcp.github.example/sse'},
        },
      }),
    );

    final res = analyzeSetup(home: homeDir.path, environment: env);
    expect(res.mcps, hasLength(2));
    expect(res.mcps.map((m) => m.id).toSet(), hasLength(2));
    expect(
      res.mcps.where((m) => m.transport == 'local').single.agents,
      ['Claude Code'],
    );
    expect(
      res.mcps.where((m) => m.transport == 'remote').single.agents,
      ['Gemini CLI'],
    );
  });

  test('disabled MCP servers (enabled: false or disabled: true) are skipped', () {
    writeFile(
      '.config/opencode/opencode.json',
      jsonEncode({
        'mcp': {
          'off-opencode': {
            'command': '/nonexistent/off-bin',
            'enabled': false,
          },
        },
      }),
    );
    writeFile(
      '.claude.json',
      jsonEncode({
        'mcpServers': {
          'off-claude': {
            'command': '/nonexistent/off-claude-bin',
            'disabled': true,
          },
        },
      }),
    );
    writeFile(
      '.codex/config.toml',
      '''
[mcp_servers.off-codex]
command = "/nonexistent/off-codex-bin"
enabled = false
''',
    );

    final res = analyzeSetup(home: homeDir.path, environment: env);
    expect(res.mcps, isEmpty);
    expect(res.totals.mcps, 0);
    expect(res.totals.mcpsMissing, 0);
    expect(res.tips, isEmpty);
  });

  test('skill alwaysTokens is computed from full description before 300-char display truncation', () {
    final longDesc = List.filled(100, 'detailed').join(' '); // ~899 chars -> ~225 tokens > 140
    writeFile(
      '.agents/skills/verbose-skill/SKILL.md',
      '''---
name: verbose-skill
description: $longDesc
---
# Body
Short body.
''',
    );

    final res = analyzeSetup(home: homeDir.path, environment: env);
    expect(res.skills, hasLength(1));
    final skill = res.skills.first;
    expect(skill.description.length, lessThanOrEqualTo(300));
    expect(skill.alwaysTokens, greaterThan(140));
    expect(skill.level, 'heavy');
    expect(res.tips.any((t) => t.code == 'long_skill_desc'), isTrue);
  });

  test('shows skills and MCP servers for any installed agent including Goose YAML and dynamic add-ons', () {
    // Shared skill visible to all installed agents
    writeFile(
      '.agents/skills/shared-skill/SKILL.md',
      '---\nname: shared-skill\ndescription: Shared helper\n---\n# Shared\n',
    );
    // Installed Copilot CLI dir with no MCPs/rules yet -> still appears in assistants
    Directory(p.join(homeDir.path, '.copilot')).createSync(recursive: true);

    // Goose YAML extensions (builtin skipped, stdio MCP included)
    writeFile(
      '.config/goose/config.yaml',
      '''
extensions:
  developer:
    enabled: true
    type: builtin
  goose-mcp:
    enabled: true
    type: stdio
    cmd: /usr/bin/env
    envs:
      GOOSE_TOKEN: secret-never-leak
''',
    );

    // Dynamic Maprisma add-on agent with its own skill + MCP server
    final addonDir = Directory(
      p.join(homeDir.path, '.local', 'lib', 'maprisma', 'addons', 'agent-custom'),
    )..createSync(recursive: true);
    chmodPath(p.join(homeDir.path, '.local', 'lib', 'maprisma', 'addons'), 0x1c0);
    chmodPath(addonDir.path, 0x1c0);
    final toml = File(p.join(addonDir.path, 'agent.toml'))
      ..writeAsStringSync('''
name = "Custom Agent"
data = ["~/.custom-agent"]

[mcp]
path = "~/.custom-agent/mcp.json"
format = "json"
key = "mcpServers"
''');
    chmodPath(toml.path, 0x180);
    writeFile(
      '.custom-agent/skills/custom-skill/SKILL.md',
      '---\nname: custom-skill\ndescription: Custom agent skill\n---\n# Custom\n',
    );
    writeFile(
      '.custom-agent/mcp.json',
      jsonEncode({
        'mcpServers': {
          'custom-srv': {'url': 'https://mcp.custom.test/sse'},
        },
      }),
    );

    final res = analyzeSetup(home: homeDir.path, environment: env);
    final serialized = jsonEncode(res.toJson());
    expect(serialized, isNot(contains('secret-never-leak')));

    expect(res.skills.map((s) => s.name), containsAll(['shared-skill', 'custom-skill']));
    expect(res.mcps.map((m) => m.name), containsAll(['goose-mcp', 'custom-srv']));
    expect(res.mcps.map((m) => m.name), isNot(contains('developer')));

    final assistantNames = res.assistants.map((a) => a.name).toList();
    expect(assistantNames, containsAll(['Copilot CLI', 'Goose', 'Custom Agent']));
    final copilot = res.assistants.firstWhere((a) => a.name == 'Copilot CLI');
    expect(copilot.skillsCount, 1);
    final custom = res.assistants.firstWhere((a) => a.name == 'Custom Agent');
    expect(custom.skillsCount, 2);
    expect(custom.mcpCount, 1);
  });
}
