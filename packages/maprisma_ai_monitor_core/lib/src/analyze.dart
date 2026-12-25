/// Read-only setup analyzer for AI Journal (Rules, Skills, MCP servers).
///
/// Mirrors `omarchy-ai-monitor/scripts/analyze.py` so both the Omarchy plugin
/// and Maprisma AI Journal report identical token heuristics, startup context
/// weights, health tips, and security guardrails.
///
/// Security & privacy guarantees:
/// - Zero network, zero subprocesses (never spawns third-party MCP servers or
///   executes skill scripts).
/// - Bounded file reads (`256 KiB` rules/skills, `1 MiB` configs, `8 MiB`
///   `~/.claude.json`), own-UID or root ownership check, and symlink escape
///   prevention (refuses symlinks resolving outside `home`).
/// - Never reads or returns MCP `env` values, HTTP `headers` values, or URL
///   credentials/query strings — only env key names and `scheme://host[:port]`.
/// - Every user-visible snippet, heading, or description passes through
///   [sanitizeText] (which applies [redactSecrets] and control-char stripping).
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;
import 'package:toml/toml.dart';
import 'package:yaml/yaml.dart';

import 'connect.dart';
import 'paths.dart';
import 'sanitize.dart';

const int maxRuleBytes = 256 * 1024;
const int maxSkillBytes = 256 * 1024;
const int maxConfigBytes = 1024 * 1024;
const int maxClaudeJsonBytes = 8 * 1024 * 1024;

const int maxRules = 20;
const int maxSkills = 120;
const int maxMcps = 60;
const int maxHeadings = 10;
const int maxTips = 12;
const int maxEnvKeys = 12;
const int mcpEstTokensPerServer = 1500;

final RegExp _headingRe = RegExp(r'^\s{0,3}#{1,3}\s+(.+?)\s*#*\s*$');
final RegExp _frontmatterRe = RegExp(
  r'^---\s*\r?\n(.*?)\r?\n---\s*(?:\r?\n|$)',
  dotAll: true,
);
final RegExp _fmKvRe = RegExp(r'^([A-Za-z0-9_-]+)\s*:\s*(.*)$');

/// Rough ~4 chars/token estimate for plain-language context weight.
int estimateTokens(String? text) {
  if (text == null || text.isEmpty) return 0;
  return math.max(1, (text.length + 3) ~/ 4);
}

/// One analyzed assistant rule file (e.g. `~/.claude/CLAUDE.md`).
final class RuleEntry {
  const RuleEntry({
    required this.id,
    required this.name,
    required this.label,
    required this.agents,
    required this.path,
    required this.lines,
    required this.alwaysTokens,
    required this.level,
    required this.headings,
  });

  final String id;
  final String name;
  final String label;
  final List<String> agents;
  final String path;
  final int lines;
  final int alwaysTokens;
  final String level;
  final List<String> headings;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'label': label,
    'agents': agents,
    'path': path,
    'lines': lines,
    'always_tokens': alwaysTokens,
    'level': level,
    'headings': headings,
  };
}

/// One analyzed skill (`SKILL.md`).
final class SkillEntry {
  const SkillEntry({
    required this.id,
    required this.name,
    required this.description,
    required this.agents,
    required this.path,
    required this.alwaysTokens,
    required this.ondemandTokens,
    required this.level,
    required this.extras,
    required this.headings,
    required this.shadowed,
  });

  final String id;
  final String name;
  final String description;
  final List<String> agents;
  final String path;
  final int alwaysTokens;
  final int ondemandTokens;
  final String level;
  final List<String> extras;
  final List<String> headings;
  final bool shadowed;

  SkillEntry copyWith({bool? shadowed}) => SkillEntry(
    id: id,
    name: name,
    description: description,
    agents: agents,
    path: path,
    alwaysTokens: alwaysTokens,
    ondemandTokens: ondemandTokens,
    level: level,
    extras: extras,
    headings: headings,
    shadowed: shadowed ?? this.shadowed,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'description': description,
    'agents': agents,
    'path': path,
    'always_tokens': alwaysTokens,
    'ondemand_tokens': ondemandTokens,
    'level': level,
    'extras': extras,
    'headings': headings,
    'shadowed': shadowed,
  };
}

/// One analyzed MCP server entry (local or remote).
final class McpEntry {
  const McpEntry({
    required this.id,
    required this.name,
    required this.agents,
    required this.transport,
    required this.command,
    required this.commandFound,
    required this.remoteHost,
    required this.envKeys,
    required this.estTokens,
  });

  final String id;
  final String name;
  final List<String> agents;
  final String transport;
  final String command;
  final bool? commandFound;
  final String remoteHost;
  final List<String> envKeys;
  final int estTokens;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'agents': agents,
    'transport': transport,
    'command': command,
    'command_found': commandFound,
    'remote_host': remoteHost,
    'env_keys': envKeys,
    'est_tokens': estTokens,
  };
}

/// Estimated startup context weight for one assistant.
final class AssistantWeight {
  const AssistantWeight({
    required this.name,
    required this.rulesTokens,
    required this.skillsCount,
    required this.skillsAlwaysTokens,
    required this.mcpCount,
    required this.mcpEstTokens,
    required this.totalAlwaysTokens,
    required this.level,
  });

  final String name;
  final int rulesTokens;
  final int skillsCount;
  final int skillsAlwaysTokens;
  final int mcpCount;
  final int mcpEstTokens;
  final int totalAlwaysTokens;
  final String level;

  Map<String, Object?> toJson() => {
    'name': name,
    'rules_tokens': rulesTokens,
    'skills_count': skillsCount,
    'skills_always_tokens': skillsAlwaysTokens,
    'mcp_count': mcpCount,
    'mcp_est_tokens': mcpEstTokens,
    'total_always_tokens': totalAlwaysTokens,
    'level': level,
  };
}

/// One actionable health tip or warning.
final class HealthTip {
  const HealthTip({
    required this.kind,
    required this.code,
    required this.count,
    required this.items,
  });

  final String kind; // 'warn' | 'tip'
  final String code;
  final int count;
  final List<String> items;

  Map<String, Object?> toJson() => {
    'kind': kind,
    'code': code,
    'count': count,
    'items': items,
  };
}

/// Summary counts across rules, skills, and MCP servers.
final class AnalysisTotals {
  const AnalysisTotals({
    required this.rules,
    required this.rulesTokens,
    required this.skills,
    required this.skillsAlwaysTokens,
    required this.mcps,
    required this.mcpsMissing,
  });

  final int rules;
  final int rulesTokens;
  final int skills;
  final int skillsAlwaysTokens;
  final int mcps;
  final int mcpsMissing;

  Map<String, Object?> toJson() => {
    'rules': rules,
    'rules_tokens': rulesTokens,
    'skills': skills,
    'skills_always_tokens': skillsAlwaysTokens,
    'mcps': mcps,
    'mcps_missing': mcpsMissing,
  };
}

/// Complete result of [analyzeSetup].
final class SetupAnalysis {
  const SetupAnalysis({
    required this.rules,
    required this.skills,
    required this.mcps,
    required this.assistants,
    required this.tips,
    required this.totals,
  });

  const SetupAnalysis.empty()
    : rules = const [],
      skills = const [],
      mcps = const [],
      assistants = const [],
      tips = const [],
      totals = const AnalysisTotals(
        rules: 0,
        rulesTokens: 0,
        skills: 0,
        skillsAlwaysTokens: 0,
        mcps: 0,
        mcpsMissing: 0,
      );

  final List<RuleEntry> rules;
  final List<SkillEntry> skills;
  final List<McpEntry> mcps;
  final List<AssistantWeight> assistants;
  final List<HealthTip> tips;
  final AnalysisTotals totals;

  bool get isEmpty => rules.isEmpty && skills.isEmpty && mcps.isEmpty;

  Map<String, Object?> toJson() => {
    'rules': rules.map((r) => r.toJson()).toList(),
    'skills': skills.map((s) => s.toJson()).toList(),
    'mcps': mcps.map((m) => m.toJson()).toList(),
    'assistants': assistants.map((a) => a.toJson()).toList(),
    'tips': tips.map((t) => t.toJson()).toList(),
    'totals': totals.toJson(),
  };
}

String? _realpathOrNull(String path) {
  try {
    return File(path).resolveSymbolicLinksSync();
  } on Object {
    return null;
  }
}

String _resolveHome(String? home, Map<String, String> env) {
  final raw = home ?? env['HOME'] ?? env['USERPROFILE'] ?? Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '';
  if (raw.isEmpty) return '';
  return _realpathOrNull(raw) ?? p.normalize(p.absolute(raw));
}

String _resolveXdg(String? xdgConfig, String home, Map<String, String> env) {
  if (xdgConfig != null && xdgConfig.isNotEmpty) {
    return _realpathOrNull(xdgConfig) ?? p.normalize(p.absolute(xdgConfig));
  }
  final fromEnv = env['XDG_CONFIG_HOME'] ?? '';
  if (fromEnv.isNotEmpty && p.isAbsolute(fromEnv)) {
    return _realpathOrNull(fromEnv) ?? p.normalize(fromEnv);
  }
  return p.join(home, '.config');
}

String _cleanPlain(Object? text, [int cap = 240]) =>
    sanitizeText(text, cap, multiline: false);

const List<String> _disallowedSystemRoots = <String>[
  '/proc',
  '/sys',
  '/dev',
  '/etc',
  '/usr',
  '/var',
  '/boot',
  '/run',
  '/root',
  '/bin',
  '/sbin',
  '/lib',
  '/lib64',
];

bool _isDisallowedSystemPath(String realPath) {
  for (final root in _disallowedSystemRoots) {
    if (realPath == root || realPath.startsWith('$root/')) {
      return true;
    }
  }
  return false;
}

bool _isWithin(String path, List<String> allowedRoots) {
  final rp = _realpathOrNull(path);
  if (rp == null) return false;
  for (final root in allowedRoots) {
    final rr = _realpathOrNull(root) ?? p.normalize(p.absolute(root));
    if (p.equals(rr, rp) || p.isWithin(rr, rp)) {
      return true;
    }
  }
  return false;
}

/// Returns true when [resolved] is either inside [allowedRoots] or is a
/// user-owned target outside system directories (e.g. a secondary data drive
/// such as `/mnt/Data/Ai/...` symlinked from `~/.agents/skills` or `~/.gemini`).
bool _isAllowedTarget(
  String resolved,
  List<String> allowedRoots, {
  required bool isDir,
}) {
  if (_isWithin(resolved, allowedRoots)) return true;
  if (_isDisallowedSystemPath(resolved)) return false;
  final uid = fileOwnerUid;
  if (uid <= 0) return false;
  final st = fileIdentity(resolved, noFollow: true);
  if (st == null) return false;
  if (st.uid != uid) return false;
  final kind = st.mode & 0xf000;
  return isDir ? kind == 0x4000 : kind == 0x8000;
}

String? _readSafeText(
  String path,
  int maxBytes, {
  List<String> allowSymlinkUnder = const [],
}) {
  final lst = fileIdentity(path, noFollow: true);
  if (lst == null) return null;

  final modeType = lst.mode & 0xf000;
  if (modeType == 0xa000 && allowSymlinkUnder.isEmpty) {
    return null;
  }

  // Always resolve the full path (catching symlinked parent directories too)
  // and verify it is inside allowedRoots or is a user-owned regular file
  // outside system directories.
  final resolved = _realpathOrNull(path);
  if (resolved == null) return null;
  if (allowSymlinkUnder.isNotEmpty &&
      !_isAllowedTarget(resolved, allowSymlinkUnder, isDir: false)) {
    return null;
  }
  final target = resolved;

  final st = fileIdentity(target, noFollow: true);
  if (st == null) return null;
  if ((st.mode & 0xf000) != 0x8000) return null;
  final uid = fileOwnerUid;
  if (st.uid != uid && st.uid != 0) return null;
  if (st.size > maxBytes) return null;

  final bytes = readRegularBytes(
    target,
    maxBytes: maxBytes,
    follow: false,
    requireOwner: false,
  );
  if (bytes == null || bytes.length > maxBytes) return null;
  return utf8.decode(bytes, allowMalformed: true);
}

List<String> _extractHeadings(String body) {
  final out = <String>[];
  var inFence = false;
  for (final line in const LineSplitter().convert(body)) {
    final stripped = line.trim();
    if (stripped.startsWith('```') || stripped.startsWith('~~~')) {
      inFence = !inFence;
      continue;
    }
    if (inFence) continue;
    final m = _headingRe.firstMatch(line);
    if (m != null) {
      final cleaned = _cleanPlain(m.group(1), 90);
      if (cleaned.isNotEmpty) {
        out.add(cleaned);
        if (out.length >= maxHeadings) break;
      }
    }
  }
  return out;
}

(Map<String, String>, String) _parseFrontmatter(String text) {
  final m = _frontmatterRe.firstMatch(text);
  if (m == null) return (const {}, text);
  final rawFm = m.group(1) ?? '';
  final body = text.substring(m.end);
  final meta = <String, String>{};
  String? currentKey;
  var buf = <String>[];

  void flush() {
    final key = currentKey;
    if (key != null) {
      meta[key] = buf
          .map((x) => x.trim())
          .where((x) => x.isNotEmpty)
          .join(' ')
          .trim();
    }
  }

  for (final line in const LineSplitter().convert(rawFm)) {
    if (currentKey != null &&
        (line.startsWith('  ') || line.startsWith('\t'))) {
      buf.add(line.trim());
      continue;
    }
    final kv = _fmKvRe.firstMatch(line);
    if (kv != null) {
      flush();
      currentKey = kv.group(1)!.toLowerCase();
      var val = (kv.group(2) ?? '').trim();
      if (val == '|' || val == '>' || val == '|-' || val == '>-') {
        buf = <String>[];
      } else {
        if (val.length >= 2 &&
            val[0] == val[val.length - 1] &&
            (val[0] == "'" || val[0] == '"')) {
          val = val.substring(1, val.length - 1);
        }
        buf = <String>[val];
      }
    } else {
      flush();
      currentKey = null;
      buf = <String>[];
    }
  }
  flush();
  return (meta, body);
}

String _displayPath(String path, String home) {
  if (home.isEmpty || !p.isAbsolute(path)) return path;
  if (p.equals(path, home)) return '~';
  if (p.isWithin(home, path)) {
    return '~/${p.split(p.relative(path, from: home)).join('/')}';
  }
  return path;
}

List<RuleEntry> _scanRules(
  String home,
  String xdg,
  List<AnalyzableAgent> discoveredAgents,
) {
  final candidates = <(String, List<String>, String)>[
    ('Claude Code', ['Claude Code'], p.join(home, '.claude', 'CLAUDE.md')),
    (
      'Antigravity & Gemini',
      ['Antigravity', 'Gemini CLI'],
      p.join(home, '.gemini', 'GEMINI.md'),
    ),
    ('OpenCode', ['OpenCode'], p.join(xdg, 'opencode', 'AGENTS.md')),
    (
      'Copilot CLI',
      ['Copilot CLI'],
      p.join(home, '.copilot', 'copilot-instructions.md'),
    ),
    ('Codex', ['Codex'], p.join(home, '.codex', 'AGENTS.md')),
    ('Goose', ['Goose'], p.join(xdg, 'goose', '.goosehints')),
    ('Pi', ['Pi'], p.join(home, '.pi', 'agent', 'AGENTS.md')),
    for (final a in discoveredAgents)
      if (a.isAddon) ...[
        if (a.rulePath != null && a.rulePath!.isNotEmpty)
          (a.label, [a.label], a.rulePath!),
        for (final d in a.dirs)
          (a.label, [a.label], p.join(d, 'AGENTS.md')),
      ],
  ];

  final rules = <RuleEntry>[];
  final seenReal = <String>{};
  final allowedRoots = <String>[home];
  if (xdg.isNotEmpty && xdg != p.join(home, '.config')) {
    allowedRoots.add(xdg);
  }

  for (final (label, agents, path) in candidates) {
    if (rules.length >= maxRules) break;
    final text = _readSafeText(
      path,
      maxRuleBytes,
      allowSymlinkUnder: allowedRoots,
    );
    if (text == null) continue;
    final rp = _realpathOrNull(path) ?? path;
    if (!seenReal.add(rp)) continue;
    final lines = '\n'.allMatches(text).length + (text.isNotEmpty ? 1 : 0);
    final tokens = estimateTokens(text);
    final headings = _extractHeadings(text);
    final level = lines > 200 || tokens > 3000
        ? 'heavy'
        : (lines > 80 || tokens > 1000 ? 'moderate' : 'light');
    rules.add(
      RuleEntry(
        id: rp,
        name: _cleanPlain(p.basename(path), 60),
        label: _cleanPlain(label, 60),
        agents: List<String>.unmodifiable(agents),
        path: _cleanPlain(_displayPath(path, home), 200),
        lines: lines,
        alwaysTokens: tokens,
        level: level,
        headings: List<String>.unmodifiable(headings),
      ),
    );
  }
  rules.sort((a, b) {
    final cmp = b.alwaysTokens.compareTo(a.alwaysTokens);
    return cmp != 0 ? cmp : a.label.compareTo(b.label);
  });
  return List<RuleEntry>.unmodifiable(rules);
}

List<SkillEntry> _scanSkills(
  String home,
  String xdg,
  List<AnalyzableAgent> discoveredAgents,
) {
  final roots = <(String, String)>[
    ('Shared', p.join(home, '.agents', 'skills')),
    ('Claude Code', p.join(home, '.claude', 'skills')),
    ('Antigravity', p.join(home, '.gemini', 'config', 'skills')),
    ('Antigravity', p.join(home, '.gemini', 'antigravity-cli', 'skills')),
    ('Gemini CLI', p.join(home, '.gemini', 'skills')),
    ('OpenCode', p.join(xdg, 'opencode', 'skills')),
    ('Copilot CLI', p.join(home, '.copilot', 'skills')),
    ('Codex', p.join(home, '.codex', 'skills')),
    ('Goose', p.join(xdg, 'goose', 'skills')),
    ('Pi', p.join(home, '.pi', 'agent', 'skills')),
    ('Cursor', p.join(home, '.cursor', 'skills')),
    ('Windsurf', p.join(home, '.codeium', 'windsurf', 'skills')),
    for (final a in discoveredAgents)
      if (a.isAddon)
        for (final d in a.dirs) (a.label, p.join(d, 'skills')),
  ];

  final byReal = <String, _MutableSkill>{};
  final nameToReals = <String, Set<String>>{};
  final allowedRoots = <String>[home];

  for (final (agentLabel, root) in roots) {
    final rootDir = Directory(root);
    if (!rootDir.existsSync()) continue;
    List<String> entries;
    try {
      entries = rootDir
          .listSync(followLinks: false)
          .map((e) => p.basename(e.path))
          .toList()
        ..sort();
    } on Object {
      continue;
    }

    final limit = math.min(entries.length, maxSkills * 2);
    for (var i = 0; i < limit; i++) {
      final entry = entries[i];
      if (entry.startsWith('.')) continue;
      final skillDir = p.join(root, entry);
      if (!Directory(skillDir).existsSync()) continue;
      final realDir = _realpathOrNull(skillDir);
      if (realDir == null) continue;
      if (!_isAllowedTarget(realDir, allowedRoots, isDir: true)) continue;
      final existing = byReal[realDir];
      if (existing != null) {
        if (!existing.agents.contains(agentLabel)) {
          existing.agents.add(agentLabel);
        }
        continue;
      }
      if (byReal.length >= maxSkills) continue;

      final skillMd = p.join(realDir, 'SKILL.md');
      final text = _readSafeText(
        skillMd,
        maxSkillBytes,
        allowSymlinkUnder: allowedRoots,
      );
      if (text == null) continue;

      final (meta, body) = _parseFrontmatter(text);
      final rawName = (meta['name'] ?? '').isNotEmpty ? meta['name']! : entry;
      final rawDesc = meta['description'] ?? '';
      var name = _cleanPlain(rawName, 60);
      if (name.isEmpty) name = _cleanPlain(entry, 60);
      final desc = _cleanPlain(rawDesc, 300);
      final alwaysTokens = estimateTokens('$rawName\n$rawDesc') + 12;
      final ondemandTokens = estimateTokens(body);
      final extras = <String>[
        for (final sub in const ['scripts', 'references', 'assets'])
          if (Directory(p.join(realDir, sub)).existsSync()) sub,
      ];
      final headings = _extractHeadings(body);
      final level = alwaysTokens > 140
          ? 'heavy'
          : (alwaysTokens > 85 ? 'moderate' : 'light');

      final item = _MutableSkill(
        id: _cleanPlain('${name.toLowerCase()}:${p.basename(realDir)}', 80),
        name: name,
        description: desc,
        agents: <String>[agentLabel],
        path: _cleanPlain(_displayPath(realDir, home), 200),
        alwaysTokens: alwaysTokens,
        ondemandTokens: ondemandTokens,
        level: level,
        extras: extras,
        headings: headings,
      );
      byReal[realDir] = item;
      nameToReals.putIfAbsent(name.toLowerCase(), () => <String>{}).add(realDir);
    }
  }

  for (final reals in nameToReals.values) {
    if (reals.length > 1) {
      for (final rd in reals) {
        byReal[rd]?.shadowed = true;
      }
    }
  }

  final skills = byReal.values.map((m) => m.freeze()).toList();
  skills.sort((a, b) {
    final cmp = b.alwaysTokens.compareTo(a.alwaysTokens);
    return cmp != 0
        ? cmp
        : a.name.toLowerCase().compareTo(b.name.toLowerCase());
  });
  return List<SkillEntry>.unmodifiable(skills);
}

final class _MutableSkill {
  _MutableSkill({
    required this.id,
    required this.name,
    required this.description,
    required this.agents,
    required this.path,
    required this.alwaysTokens,
    required this.ondemandTokens,
    required this.level,
    required this.extras,
    required this.headings,
  });

  final String id;
  final String name;
  final String description;
  final List<String> agents;
  final String path;
  final int alwaysTokens;
  final int ondemandTokens;
  final String level;
  final List<String> extras;
  final List<String> headings;
  bool shadowed = false;

  SkillEntry freeze() => SkillEntry(
    id: id,
    name: name,
    description: description,
    agents: List<String>.unmodifiable(agents),
    path: path,
    alwaysTokens: alwaysTokens,
    ondemandTokens: ondemandTokens,
    level: level,
    extras: List<String>.unmodifiable(extras),
    headings: List<String>.unmodifiable(headings),
    shadowed: shadowed,
  );
}

String _remoteHost(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return '';
  if ((uri.scheme != 'http' && uri.scheme != 'https') || uri.host.isEmpty) {
    return '';
  }
  if (uri.hasPort) {
    return '${uri.scheme}://${uri.host}:${uri.port}';
  }
  return '${uri.scheme}://${uri.host}';
}

bool? _commandExists(String cmd, String home, Map<String, String> env) {
  if (cmd.isEmpty) return null;
  if (p.isAbsolute(cmd) || cmd.contains('/') || cmd.contains(Platform.pathSeparator)) {
    var expanded = cmd;
    if (expanded == '~' && home.isNotEmpty) {
      expanded = home;
    } else if (expanded.startsWith('~/') && home.isNotEmpty) {
      expanded = p.join(home, expanded.substring(2));
    }
    final info = fileIdentity(expanded, noFollow: false);
    if (info == null) return false;
    return (info.mode & 0xf000) == 0x8000 &&
        (Platform.isWindows
            ? _windowsExecutableExtension(expanded, env)
            : (info.mode & 0x49) != 0);
  }
  return whichCommand(cmd, env) != null;
}

bool _windowsExecutableExtension(String path, Map<String, String> env) {
  final ext = p.extension(path).toLowerCase();
  if (ext.isEmpty) return false;
  final configured = env['PATHEXT']?.trim() ?? '';
  final extensions = configured.isEmpty ? '.COM;.EXE;.BAT;.CMD' : configured;
  return extensions.split(';').any((item) {
    final value = item.trim().toLowerCase();
    return value == ext || '.$value' == ext;
  });
}

final class _MutableMcp {
  _MutableMcp({
    required this.id,
    required this.name,
    required this.agents,
    required this.transport,
    required this.command,
    required this.commandFound,
    required this.remoteHost,
    required this.envKeys,
  });

  final String id;
  final String name;
  final List<String> agents;
  final String transport;
  final String command;
  bool? commandFound;
  final String remoteHost;
  final List<String> envKeys;

  McpEntry freeze() => McpEntry(
    id: id,
    name: name,
    agents: List<String>.unmodifiable(agents),
    transport: transport,
    command: command,
    commandFound: commandFound,
    remoteHost: remoteHost,
    envKeys: List<String>.unmodifiable(envKeys),
    estTokens: mcpEstTokensPerServer,
  );
}

_MutableMcp? _parseMcpEntry(
  String name,
  Object? rawCfg,
  String agentLabel,
  String home,
  Map<String, String> env,
) {
  if (name.trim().isEmpty || rawCfg is! Map) return null;
  if (rawCfg['enabled'] == false || rawCfg['disabled'] == true) return null;
  final cleanName = _cleanPlain(name, 60);
  if (cleanName.isEmpty) return null;

  final urlRaw = rawCfg['url'] ?? rawCfg['serverUrl'] ?? rawCfg['httpUrl'];
  final cmdRaw = rawCfg['command'];
  String cmdStr;
  if (cmdRaw is List && cmdRaw.isNotEmpty) {
    cmdStr = '${cmdRaw.first}'.trim();
  } else if (cmdRaw is String) {
    cmdStr = cmdRaw.trim();
  } else {
    cmdStr = '';
  }

  final String transport;
  final String host;
  final String cmdDisplay;
  final bool? cmdFound;
  if (urlRaw is String && urlRaw.trim().isNotEmpty) {
    transport = 'remote';
    host = _cleanPlain(_remoteHost(urlRaw), 120);
    cmdDisplay = '';
    cmdFound = null;
  } else {
    transport = 'local';
    host = '';
    cmdFound = cmdStr.isNotEmpty ? _commandExists(cmdStr, home, env) : null;
    cmdDisplay = cmdStr.isNotEmpty
        ? _cleanPlain(_displayPath(cmdStr, home), 120)
        : '';
  }

  final envKeys = <String>[];
  final envObj = rawCfg['env'];
  if (envObj is Map) {
    final keys = envObj.keys.map((k) => '$k').toList()..sort();
    for (final k in keys.take(maxEnvKeys)) {
      final ck = _cleanPlain(k, 60);
      if (ck.isNotEmpty) envKeys.add(ck);
    }
  } else if (envObj is Iterable) {
    final keys = envObj.map((k) => '$k').toList()..sort();
    for (final k in keys.take(maxEnvKeys)) {
      final ck = _cleanPlain(k, 60);
      if (ck.isNotEmpty) envKeys.add(ck);
    }
  }

  final id = '$cleanName|$transport|$cmdDisplay|$host';
  return _MutableMcp(
    id: id,
    name: cleanName,
    agents: <String>[agentLabel],
    transport: transport,
    command: cmdDisplay,
    commandFound: cmdFound,
    remoteHost: host,
    envKeys: envKeys,
  );
}

/// Safe, minimal parser for `[mcp_servers.<name>]` sections in Codex's
/// `~/.codex/config.toml`.
///
/// Extracts only `command`, `url`/`serverUrl`/`httpUrl`, and `env` key names
/// (never env values or HTTP header values).
Map<String, Map<String, Object?>> _parseCodexTomlMcps(String raw) {
  final servers = <String, Map<String, Object?>>{};
  String? currentServer;
  var inEnvSubtable = false;

  String stripComment(String line) {
    var inSingle = false;
    var inDouble = false;
    var escaped = false;
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (escaped) {
        escaped = false;
        continue;
      }
      if (ch == '\\' && inDouble) {
        escaped = true;
        continue;
      }
      if (ch == "'" && !inDouble) {
        inSingle = !inSingle;
      } else if (ch == '"' && !inSingle) {
        inDouble = !inDouble;
      } else if (ch == '#' && !inSingle && !inDouble) {
        return line.substring(0, i);
      }
    }
    return line;
  }

  String unquote(String token) {
    final s = token.trim();
    if (s.length >= 2 &&
        ((s.startsWith('"') && s.endsWith('"')) ||
            (s.startsWith("'") && s.endsWith("'")))) {
      return s.substring(1, s.length - 1);
    }
    return s;
  }

  List<String> splitTablePath(String header) {
    final parts = <String>[];
    final buf = StringBuffer();
    String? quote;
    for (var i = 0; i < header.length; i++) {
      final ch = header[i];
      if (quote != null) {
        if (ch == quote) {
          quote = null;
        } else {
          buf.write(ch);
        }
      } else if (ch == '"' || ch == "'") {
        quote = ch;
      } else if (ch == '.') {
        parts.add(buf.toString().trim());
        buf.clear();
      } else {
        buf.write(ch);
      }
    }
    parts.add(buf.toString().trim());
    return parts.where((p) => p.isNotEmpty).toList();
  }

  List<String> parseInlineTableKeys(String value) {
    final trimmed = value.trim();
    if (!trimmed.startsWith('{') || !trimmed.endsWith('}')) return const [];
    final inner = trimmed.substring(1, trimmed.length - 1);
    final keys = <String>[];
    // Split on top-level commas outside quotes
    var inSingle = false;
    var inDouble = false;
    var escaped = false;
    var start = 0;
    for (var i = 0; i <= inner.length; i++) {
      final atEnd = i == inner.length;
      final ch = atEnd ? ',' : inner[i];
      if (!atEnd && escaped) {
        escaped = false;
        continue;
      }
      if (!atEnd && ch == '\\' && inDouble) {
        escaped = true;
        continue;
      }
      if (!atEnd && ch == "'" && !inDouble) {
        inSingle = !inSingle;
      } else if (!atEnd && ch == '"' && !inSingle) {
        inDouble = !inDouble;
      } else if (ch == ',' && !inSingle && !inDouble) {
        final pair = inner.substring(start, i).trim();
        final eq = pair.indexOf('=');
        if (eq > 0) {
          final k = unquote(pair.substring(0, eq));
          if (k.isNotEmpty) keys.add(k);
        }
        start = i + 1;
      }
    }
    return keys;
  }

  // Track open multiline triple-quoted string (`"""` or `'''`) across lines.
  String? openMultilineDelim;

  int findClosingTriple(String line, String delim, int startIndex) {
    final allowEscape = delim == '"""';
    var escaped = false;
    for (var i = startIndex; i <= line.length - 3; i++) {
      if (allowEscape && escaped) {
        escaped = false;
        continue;
      }
      if (allowEscape && line[i] == '\\') {
        escaped = true;
        continue;
      }
      if (line.startsWith(delim, i)) {
        return i + 3;
      }
    }
    return -1;
  }

  String? detectUnclosedTriple(String val) {
    var i = 0;
    while (i < val.length) {
      if (val.startsWith('"""', i)) {
        final close = findClosingTriple(val, '"""', i + 3);
        if (close < 0) return '"""';
        i = close;
      } else if (val.startsWith("'''", i)) {
        final close = findClosingTriple(val, "'''", i + 3);
        if (close < 0) return "'''";
        i = close;
      } else if (val[i] == '"') {
        // Skip regular double-quoted string
        i++;
        var esc = false;
        while (i < val.length) {
          if (esc) {
            esc = false;
          } else if (val[i] == '\\') {
            esc = true;
          } else if (val[i] == '"') {
            i++;
            break;
          }
          i++;
        }
      } else if (val[i] == "'") {
        // Skip regular single-quoted string
        i++;
        while (i < val.length && val[i] != "'") {
          i++;
        }
        if (i < val.length) i++;
      } else if (val[i] == '#') {
        break;
      } else {
        i++;
      }
    }
    return null;
  }

  for (final rawLine in const LineSplitter().convert(raw)) {
    if (openMultilineDelim != null) {
      final close = findClosingTriple(rawLine, openMultilineDelim, 0);
      if (close < 0) {
        continue;
      }
      // Check if another multiline triple-quoted string opens on the remainder.
      openMultilineDelim = detectUnclosedTriple(rawLine.substring(close));
      continue;
    }

    // Before stripping comments, check if a triple-quoted string stays open
    // past the end of this line (we still parse the key on this line, e.g. env key).
    final unclosed = detectUnclosedTriple(rawLine);
    final line = unclosed == null ? stripComment(rawLine).trim() : rawLine.trim();
    if (unclosed != null) {
      openMultilineDelim = unclosed;
    }
    if (line.isEmpty) continue;
    if (line.startsWith('[') && line.endsWith(']')) {
      if (line.startsWith('[[')) {
        currentServer = null;
        inEnvSubtable = false;
        continue;
      }
      final header = line.substring(1, line.length - 1).trim();
      final parts = splitTablePath(header);
      if (parts.length == 2 && parts[0] == 'mcp_servers') {
        currentServer = parts[1];
        inEnvSubtable = false;
        servers.putIfAbsent(currentServer, () => <String, Object?>{});
      } else if (parts.length == 3 &&
          parts[0] == 'mcp_servers' &&
          parts[2] == 'env') {
        currentServer = parts[1];
        inEnvSubtable = true;
        servers.putIfAbsent(currentServer, () => <String, Object?>{});
      } else {
        currentServer = null;
        inEnvSubtable = false;
      }
      continue;
    }

    if (currentServer == null) continue;
    final eq = line.indexOf('=');
    if (eq <= 0) continue;
    final key = unquote(line.substring(0, eq));
    final val = line.substring(eq + 1).trim();
    final target = servers[currentServer]!;

    if (inEnvSubtable) {
      final envList = (target['env'] as List<String>?) ?? <String>[];
      if (key.isNotEmpty && !envList.contains(key)) {
        envList.add(key);
      }
      target['env'] = envList;
      continue;
    }

    if (key == 'command') {
      try {
        final parsed = TomlDocument.parse('command = $val').toMap()['command'];
        final command = parsed is List ? parsed.firstOrNull : parsed;
        if (command is String) target['command'] = command;
      } on Exception {
        // Ignore an invalid command field and continue scanning other servers.
      }
    } else if (key == 'url' || key == 'serverUrl' || key == 'httpUrl') {
      target[key] = unquote(val);
    } else if (key == 'enabled') {
      if (val == 'false') target['enabled'] = false;
    } else if (key == 'disabled') {
      if (val == 'true') target['disabled'] = true;
    } else if (key == 'env') {
      final keys = parseInlineTableKeys(val);
      if (keys.isNotEmpty) {
        final envList = (target['env'] as List<String>?) ?? <String>[];
        for (final k in keys) {
          if (!envList.contains(k)) envList.add(k);
        }
        target['env'] = envList;
      }
    }
  }
  return servers;
}

/// Minimal safe parser for YAML MCP sections (e.g. Goose `extensions:` in
/// `~/.config/goose/config.yaml`). Extracts only `cmd`/`command`, `uri`/`url`,
/// `enabled`, and `env_keys` / `envs` key names (never values).
Map<String, Map<String, Object?>> _parseYamlMcps(
  String raw, {
  String sectionKey = 'extensions',
}) {
  final servers = <String, Map<String, Object?>>{};
  var inSection = false;
  var sectionIndent = -1;
  String? currentServer;
  var serverIndent = -1;
  var inEnvs = false;
  var envsIndent = -1;

  String unquoteYaml(String s) {
    final t = s.trim();
    if (t.length >= 2 &&
        ((t.startsWith('"') && t.endsWith('"')) ||
            (t.startsWith("'") && t.endsWith("'")))) {
      return t.substring(1, t.length - 1);
    }
    return t;
  }

  for (final rawLine in const LineSplitter().convert(raw)) {
    final trimmed = rawLine.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
    final indent = rawLine.length - rawLine.trimLeft().length;

    if (!inSection) {
      if (indent == 0 && trimmed == '$sectionKey:') {
        inSection = true;
        sectionIndent = indent;
      }
      continue;
    }

    if (indent <= sectionIndent) {
      break;
    }

    if (inEnvs && indent <= envsIndent) {
      inEnvs = false;
    }

    if (serverIndent < 0 || indent <= serverIndent) {
      final colon = trimmed.indexOf(':');
      if (colon > 0 && colon == trimmed.length - 1) {
        currentServer = unquoteYaml(trimmed.substring(0, colon));
        serverIndent = indent;
        inEnvs = false;
        if (currentServer.isNotEmpty) {
          servers.putIfAbsent(currentServer, () => <String, Object?>{});
        }
      }
      continue;
    }

    if (currentServer == null) continue;
    final target = servers[currentServer]!;

    if (inEnvs) {
      final colon = trimmed.indexOf(':');
      if (colon > 0) {
        final k = unquoteYaml(trimmed.substring(0, colon));
        if (k.isNotEmpty) {
          final envList = (target['env'] as List<String>?) ?? <String>[];
          if (!envList.contains(k)) envList.add(k);
          target['env'] = envList;
        }
      }
      continue;
    }

    final colon = trimmed.indexOf(':');
    if (colon <= 0) continue;
    final key = unquoteYaml(trimmed.substring(0, colon));
    final val = trimmed.substring(colon + 1).trim();

    if (key == 'envs' || key == 'env') {
      if (val.isEmpty) {
        inEnvs = true;
        envsIndent = indent;
      }
    } else if (key == 'cmd' || key == 'command') {
      try {
        final command = loadYaml(val);
        if (command is String && command.isNotEmpty) target['command'] = command;
      } on YamlException {
        // A malformed scalar in this server must not hide the rest of the file.
      }
    } else if (key == 'uri' || key == 'url' || key == 'serverUrl' || key == 'httpUrl') {
      final cleaned = unquoteYaml(val);
      if (cleaned.isNotEmpty) target['url'] = cleaned;
    } else if (key == 'enabled') {
      if (val.toLowerCase() == 'false') target['enabled'] = false;
    } else if (key == 'disabled') {
      if (val.toLowerCase() == 'true') target['disabled'] = true;
    } else if (key == 'type' && val.toLowerCase() == 'builtin') {
      // Skip Goose built-in non-MCP extensions (e.g. developer, computercontroller).
      target['enabled'] = false;
    }
  }
  return servers;
}

Object? _lookupNestedKey(Map<Object?, Object?> root, String dottedKey) {
  Object? cur = root;
  for (final seg in dottedKey.split('.')) {
    if (seg.isEmpty) continue;
    if (cur is! Map) return null;
    cur = cur[seg];
  }
  return cur;
}

List<McpEntry> _scanMcps(
  String home,
  String xdg,
  Map<String, String> env,
  List<AnalyzableAgent> discoveredAgents,
) {
  final jsonSources = <(String, String, String, int)>[
    (
      'Claude Code',
      p.join(home, '.claude.json'),
      'mcpServers',
      maxClaudeJsonBytes,
    ),
    (
      'Antigravity',
      p.join(home, '.gemini', 'config', 'mcp_config.json'),
      'mcpServers',
      maxConfigBytes,
    ),
    (
      'Gemini CLI',
      p.join(home, '.gemini', 'settings.json'),
      'mcpServers',
      maxConfigBytes,
    ),
    (
      'OpenCode',
      p.join(xdg, 'opencode', 'opencode.json'),
      'mcp',
      maxConfigBytes,
    ),
    (
      'Copilot CLI',
      p.join(home, '.copilot', 'mcp-config.json'),
      'mcpServers',
      maxConfigBytes,
    ),
    (
      'LM Studio',
      p.join(home, '.lmstudio', 'mcp.json'),
      'mcpServers',
      maxConfigBytes,
    ),
    (
      'Pi',
      p.join(home, '.pi', 'agent', 'mcp.json'),
      'mcpServers',
      maxConfigBytes,
    ),
    (
      'Cursor',
      p.join(home, '.cursor', 'mcp.json'),
      'mcpServers',
      maxConfigBytes,
    ),
    (
      'Windsurf',
      p.join(home, '.codeium', 'windsurf', 'mcp_config.json'),
      'mcpServers',
      maxConfigBytes,
    ),
  ];

  final tomlSources = <(String, String)>[
    ('Codex', p.join(home, '.codex', 'config.toml')),
  ];

  final yamlSources = <(String, String, String)>[
    ('Goose', p.join(xdg, 'goose', 'config.yaml'), 'extensions'),
  ];

  for (final a in discoveredAgents) {
    if (!a.isAddon || a.configPath.isEmpty) continue;
    if (a.configStyle == 'toml') {
      tomlSources.add((a.label, a.configPath));
    } else if (a.configStyle == 'yaml') {
      yamlSources.add((a.label, a.configPath, a.configKey));
    } else {
      jsonSources.add((a.label, a.configPath, a.configKey, maxConfigBytes));
    }
  }

  final merged = <String, _MutableMcp>{};
  final allowedRoots = <String>[home];
  if (xdg.isNotEmpty && xdg != p.join(home, '.config')) {
    allowedRoots.add(xdg);
  }

  void record(_MutableMcp? entry) {
    if (entry == null) return;
    final key =
        '${entry.name.toLowerCase()}|${entry.transport}|${entry.command}|${entry.remoteHost}';
    final existing = merged[key];
    if (existing != null) {
      for (final a in entry.agents) {
        if (!existing.agents.contains(a)) existing.agents.add(a);
      }
      for (final k in entry.envKeys) {
        if (!existing.envKeys.contains(k) &&
            existing.envKeys.length < maxEnvKeys) {
          existing.envKeys.add(k);
        }
      }
      if (existing.commandFound == null && entry.commandFound != null) {
        existing.commandFound = entry.commandFound;
      }
    } else if (merged.length < maxMcps) {
      merged[key] = entry;
    }
  }

  for (final (agentLabel, path, sectionKey, cap) in jsonSources) {
    final raw = _readSafeText(path, cap, allowSymlinkUnder: allowedRoots);
    if (raw == null) continue;
    Object? data;
    try {
      data = jsonDecode(raw);
    } on Object {
      continue;
    }
    if (data is! Map) continue;
    final section = sectionKey.contains('.')
        ? _lookupNestedKey(data, sectionKey)
        : data[sectionKey];
    if (section is! Map) continue;
    for (final e in section.entries) {
      if (e.key is! String) continue;
      record(_parseMcpEntry(e.key as String, e.value, agentLabel, home, env));
    }
  }

  // TOML sources (Codex + any TOML add-on agents)
  for (final (agentLabel, path) in tomlSources) {
    final raw = _readSafeText(
      path,
      maxConfigBytes,
      allowSymlinkUnder: allowedRoots,
    );
    if (raw == null) continue;
    final servers = _parseCodexTomlMcps(raw);
    for (final e in servers.entries) {
      record(_parseMcpEntry(e.key, e.value, agentLabel, home, env));
    }
  }

  // YAML sources (Goose + any YAML add-on agents)
  for (final (agentLabel, path, sectionKey) in yamlSources) {
    final raw = _readSafeText(
      path,
      maxConfigBytes,
      allowSymlinkUnder: allowedRoots,
    );
    if (raw == null) continue;
    final servers = _parseYamlMcps(raw, sectionKey: sectionKey);
    for (final e in servers.entries) {
      record(_parseMcpEntry(e.key, e.value, agentLabel, home, env));
    }
  }

  final mcps = merged.values.map((m) => m.freeze()).toList();
  mcps.sort((a, b) {
    final aMissing = a.commandFound == false ? 0 : 1;
    final bMissing = b.commandFound == false ? 0 : 1;
    if (aMissing != bMissing) return aMissing.compareTo(bMissing);
    final aAgents = b.agents.length.compareTo(a.agents.length);
    if (aAgents != 0) return aAgents;
    return a.name.toLowerCase().compareTo(b.name.toLowerCase());
  });
  return List<McpEntry>.unmodifiable(mcps);
}

List<AssistantWeight> _buildAssistantsSummary(
  List<RuleEntry> rules,
  List<SkillEntry> skills,
  List<McpEntry> mcps, {
  Iterable<String> installedAgents = const <String>[],
}) {
  final names = <String>{...installedAgents};
  for (final r in rules) {
    names.addAll(r.agents);
  }
  for (final m in mcps) {
    names.addAll(m.agents);
  }
  for (final s in skills) {
    for (final a in s.agents) {
      if (a != 'Shared') names.add(a);
    }
  }
  if (names.isEmpty && skills.isNotEmpty) {
    names.add('Shared');
  }

  final sharedSkills = skills.where((s) => s.agents.contains('Shared')).toList();
  final sortedNames = names.toList()..sort();
  final out = <AssistantWeight>[];

  for (final name in sortedNames) {
    final rTok = rules
        .where((r) => r.agents.contains(name))
        .fold<int>(0, (acc, r) => acc + r.alwaysTokens);
    final sSeen = <String, SkillEntry>{
      for (final s in sharedSkills) s.id: s,
    };
    for (final s in skills) {
      if (s.agents.contains(name)) sSeen[s.id] = s;
    }
    final sTok = sSeen.values.fold<int>(0, (acc, s) => acc + s.alwaysTokens);
    final mList = mcps.where((m) => m.agents.contains(name)).toList();
    final mTok = mList.fold<int>(0, (acc, m) => acc + m.estTokens);
    final total = rTok + sTok + mTok;
    final level = total >= 12000
        ? 'heavy'
        : (total >= 4000 ? 'moderate' : 'light');
    out.add(
      AssistantWeight(
        name: name,
        rulesTokens: rTok,
        skillsCount: sSeen.length,
        skillsAlwaysTokens: sTok,
        mcpCount: mList.length,
        mcpEstTokens: mTok,
        totalAlwaysTokens: total,
        level: level,
      ),
    );
  }

  out.sort((a, b) {
    final cmp = b.totalAlwaysTokens.compareTo(a.totalAlwaysTokens);
    return cmp != 0
        ? cmp
        : a.name.toLowerCase().compareTo(b.name.toLowerCase());
  });
  return List<AssistantWeight>.unmodifiable(out);
}

List<HealthTip> _buildTips(
  List<RuleEntry> rules,
  List<SkillEntry> skills,
  List<McpEntry> mcps,
  List<AssistantWeight> assistants,
) {
  final tips = <HealthTip>[];

  final missingMcps = [
    for (final m in mcps)
      if (m.commandFound == false) m.name,
  ];
  if (missingMcps.isNotEmpty) {
    tips.add(
      HealthTip(
        kind: 'warn',
        code: 'missing_mcp',
        count: missingMcps.length,
        items: List<String>.unmodifiable(missingMcps.take(5)),
      ),
    );
  }

  final bigRules = rules.where((r) => r.lines > 200).toList();
  if (bigRules.isNotEmpty) {
    tips.add(
      HealthTip(
        kind: 'tip',
        code: 'large_rules',
        count: bigRules.length,
        items: List<String>.unmodifiable(
          bigRules.take(3).map((r) => '${r.label} (${r.lines} lines)'),
        ),
      ),
    );
  }

  final longSkills = skills.where((s) => s.alwaysTokens > 140).toList();
  if (longSkills.isNotEmpty) {
    tips.add(
      HealthTip(
        kind: 'tip',
        code: 'long_skill_desc',
        count: longSkills.length,
        items: List<String>.unmodifiable(longSkills.take(4).map((s) => s.name)),
      ),
    );
  }

  final shadowed = {
    for (final s in skills)
      if (s.shadowed) s.name,
  }.toList()
    ..sort();
  if (shadowed.isNotEmpty) {
    tips.add(
      HealthTip(
        kind: 'warn',
        code: 'duplicate_skills',
        count: shadowed.length,
        items: List<String>.unmodifiable(shadowed.take(4)),
      ),
    );
  }

  final heavyAssistants = assistants.where((a) => a.level == 'heavy').toList();
  if (heavyAssistants.isNotEmpty) {
    tips.add(
      HealthTip(
        kind: 'warn',
        code: 'heavy_startup',
        count: heavyAssistants.length,
        items: List<String>.unmodifiable(
          heavyAssistants
              .take(3)
              .map((a) => '${a.name} (~${a.totalAlwaysTokens} tok)'),
        ),
      ),
    );
  }

  return List<HealthTip>.unmodifiable(tips.take(maxTips));
}

/// Inspect rules, skills, and MCP servers read-only and return a clean summary.
SetupAnalysis analyzeSetup({
  String? home,
  String? xdgConfig,
  Map<String, String>? environment,
}) {
  final env = environment ?? Platform.environment;
  final resolvedHome = _resolveHome(home, env);
  if (resolvedHome.isEmpty) return const SetupAnalysis.empty();
  final resolvedXdg = _resolveXdg(xdgConfig, resolvedHome, env);
  final effectiveEnv = mergeEnvironmentDPath(
    env,
    home: resolvedHome,
    xdg: resolvedXdg,
  );
  final discoveredAgents = listAnalyzableAgents(
    home: resolvedHome,
    xdgConfig: resolvedXdg,
    environment: effectiveEnv,
  );
  final installedLabels = <String>[
    for (final a in discoveredAgents)
      if (a.installed) a.label,
    if (Directory(p.join(resolvedHome, '.cursor')).existsSync()) 'Cursor',
    if (Directory(p.join(resolvedHome, '.codeium', 'windsurf')).existsSync())
      'Windsurf',
  ];

  final rules = _scanRules(resolvedHome, resolvedXdg, discoveredAgents);
  final skills = _scanSkills(resolvedHome, resolvedXdg, discoveredAgents);
  final mcps = _scanMcps(resolvedHome, resolvedXdg, effectiveEnv, discoveredAgents);
  final assistants = _buildAssistantsSummary(
    rules,
    skills,
    mcps,
    installedAgents: installedLabels,
  );
  final tips = _buildTips(rules, skills, mcps, assistants);

  return SetupAnalysis(
    rules: rules,
    skills: skills,
    mcps: mcps,
    assistants: assistants,
    tips: tips,
    totals: AnalysisTotals(
      rules: rules.length,
      rulesTokens: rules.fold<int>(0, (acc, r) => acc + r.alwaysTokens),
      skills: skills.length,
      skillsAlwaysTokens: skills.fold<int>(0, (acc, s) => acc + s.alwaysTokens),
      mcps: mcps.length,
      mcpsMissing: mcps.where((m) => m.commandFound == false).length,
    ),
  );
}
