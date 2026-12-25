/// Safe AI agent detector, connector, undo journal, and copy-paste guides.
///
/// Port of `omarchy-ai-monitor/scripts/connect.py` with full coexistence support
/// between the Omarchy plugin (`scripts/ai-monitor-mcp`) and Maprisma AI Monitor
/// (`bin/maprisma-ai-monitor-mcp` or `[<AppImage>, "mcp"]`).
///
/// Safety guarantees:
/// - Zero network, zero subprocesses; agents are never started.
/// - Files of other apps are opened with `O_NOFOLLOW`, verified as regular files
///   owned by this account and not group/other-writable, with bounded reads
///   (8 MiB for `~/.claude.json`, 1 MiB for all others).
/// - Writes are atomic (`0600` or preserved mode, fsync, rename) with a busy
///   check (inode + size + mtime) and 1 retry.
/// - First change to an existing file writes a one-time `<file>.ai-monitor.bak`
///   (`O_EXCL | O_NOFOLLOW`, `0600`), unlinked on partial failure.
/// - JSON files are edited in place via [JsonConfigDoc] spans (byte-identical
///   after connect → disconnect).
/// - Shared rule block markers (`<!-- ai-monitor:start -->` … `<!-- ai-monitor:end -->`),
///   `connect-undo.json`, and `connect-state.json` match the Omarchy plugin.
library;

import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:toml/toml.dart';
import 'package:yaml/yaml.dart';
import 'package:yaml_edit/yaml_edit.dart';
import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;

import 'agents.dart';
import 'json_span.dart';
import 'paths.dart';

part 'structured_connect.dart';

const String connectServerName = 'ai-monitor';
const String appMcpBinaryName = 'maprisma-ai-monitor-mcp';
const String pluginMcpLauncherName = 'ai-monitor-mcp';

const String ruleStartMarker = '<!-- ai-monitor:start -->';
const String ruleEndMarker = '<!-- ai-monitor:end -->';
const String ruleBodyText =
    '## AI Monitor\n'
    'Always log every task (writing, research, checks, planning, learning, coding, ...) with '
    'the `ai-monitor` MCP server \u2014 only skip trivial one-line greetings. If the `ai-monitor` '
    'MCP tools are deferred or lazy-loaded, load them first (e.g. via tool search). Call '
    '`work_start` at the start with a short, plain title and a one- or two-word topic, and '
    "call `work_finish` when done with a short plain-language summary in the user's language "
    '(or `work_log` once for a brief completed task). Never put code, file paths, secrets, '
    "passwords, private details or the user's prompts into titles, notes or summaries.";
const String ruleBlockText = '$ruleStartMarker\n$ruleBodyText\n$ruleEndMarker';

/// Write-only AI Monitor tools pre-allowed in Claude Code's user settings so
/// Claude can log work without prompting on every task (read tools are never
/// pre-allowed here).
const List<String> claudeWriteAllowTools = <String>[
  'mcp__ai-monitor__work_start',
  'mcp__ai-monitor__work_update',
  'mcp__ai-monitor__work_finish',
  'mcp__ai-monitor__work_log',
];

const int connectMaxBytes = 1024 * 1024;
const int claudeMaxBytes = 8 * 1024 * 1024;
const int connectDataMaxBytes = 256 * 1024;
const String undoJournalName = 'connect-undo.json';
const String connectStateName = 'connect-state.json';
const int undoJournalLimit = 20;
const String backupSuffix = '.ai-monitor.bak';

/// Readable reason why a Connect / Disconnect / Undo operation was not performed.
class ConnectError implements Exception {
  ConnectError(this.message);
  final String message;

  @override
  String toString() => message;
}

class _BusyException implements Exception {}

const Object _deleteSentinel = Object();

enum _PathBase { home, xdg }

final class _PathRef {
  const _PathRef(this.base, this.rel);
  final _PathBase base;
  final String rel;
}

final class _AgentSpec {
  const _AgentSpec({
    required this.id,
    required this.label,
    required this.mode,
    required this.bins,
    required this.dirs,
    required this.config,
    required this.key,
    required this.style,
    required this.rule,
    required this.maxBytes,
    this.permissionsConfig,
    this.allowTools = const <String>[],
  });

  final String id;
  final String label;
  final String mode; // 'auto' | 'manual'
  final List<String> bins;
  final List<_PathRef> dirs;
  final _PathRef config;
  final String key;
  final String style; // 'claude' | 'plain' | 'opencode' | 'copilot' | 'toml' | 'yaml'
  final _PathRef? rule;
  final int maxBytes;
  final _PathRef? permissionsConfig;
  final List<String> allowTools;
}

const List<_AgentSpec> _agentSpecs = <_AgentSpec>[
  _AgentSpec(
    id: 'claude',
    label: 'Claude Code',
    mode: 'auto',
    bins: ['claude'],
    dirs: [_PathRef(_PathBase.home, '.claude')],
    config: _PathRef(_PathBase.home, '.claude.json'),
    key: 'mcpServers',
    style: 'claude',
    rule: _PathRef(_PathBase.home, '.claude/CLAUDE.md'),
    maxBytes: claudeMaxBytes,
    permissionsConfig: _PathRef(_PathBase.home, '.claude/settings.json'),
    allowTools: claudeWriteAllowTools,
  ),
  _AgentSpec(
    id: 'agy',
    label: 'Antigravity',
    mode: 'auto',
    bins: ['agy'],
    dirs: [_PathRef(_PathBase.home, '.gemini/antigravity-cli')],
    config: _PathRef(_PathBase.home, '.gemini/config/mcp_config.json'),
    key: 'mcpServers',
    style: 'plain',
    rule: _PathRef(_PathBase.home, '.gemini/GEMINI.md'),
    maxBytes: connectMaxBytes,
  ),
  // ~/.gemini is shared with Antigravity, so only the binary indicates Gemini CLI.
  _AgentSpec(
    id: 'gemini',
    label: 'Gemini CLI',
    mode: 'auto',
    bins: ['gemini'],
    dirs: [],
    config: _PathRef(_PathBase.home, '.gemini/settings.json'),
    key: 'mcpServers',
    style: 'plain',
    rule: _PathRef(_PathBase.home, '.gemini/GEMINI.md'),
    maxBytes: connectMaxBytes,
  ),
  _AgentSpec(
    id: 'opencode',
    label: 'OpenCode',
    mode: 'auto',
    bins: ['opencode'],
    dirs: [_PathRef(_PathBase.xdg, 'opencode')],
    config: _PathRef(_PathBase.xdg, 'opencode/opencode.json'),
    key: 'mcp',
    style: 'opencode',
    rule: _PathRef(_PathBase.xdg, 'opencode/AGENTS.md'),
    maxBytes: connectMaxBytes,
  ),
  _AgentSpec(
    id: 'copilot',
    label: 'Copilot CLI',
    mode: 'auto',
    bins: ['copilot'],
    dirs: [_PathRef(_PathBase.home, '.copilot')],
    config: _PathRef(_PathBase.home, '.copilot/mcp-config.json'),
    key: 'mcpServers',
    style: 'copilot',
    rule: _PathRef(_PathBase.home, '.copilot/copilot-instructions.md'),
    maxBytes: connectMaxBytes,
  ),
  _AgentSpec(
    id: 'lmstudio',
    label: 'LM Studio',
    mode: 'auto',
    bins: ['lms'],
    dirs: [_PathRef(_PathBase.home, '.lmstudio')],
    config: _PathRef(_PathBase.home, '.lmstudio/mcp.json'),
    key: 'mcpServers',
    style: 'plain',
    rule: null,
    maxBytes: connectMaxBytes,
  ),
  _AgentSpec(
    id: 'codex',
    label: 'Codex',
    mode: 'auto',
    bins: ['codex'],
    dirs: [_PathRef(_PathBase.home, '.codex')],
    config: _PathRef(_PathBase.home, '.codex/config.toml'),
    key: 'mcp_servers',
    style: 'toml',
    rule: _PathRef(_PathBase.home, '.codex/AGENTS.md'),
    maxBytes: connectMaxBytes,
  ),
  _AgentSpec(
    id: 'goose',
    label: 'Goose',
    mode: 'auto',
    bins: ['goose'],
    dirs: [_PathRef(_PathBase.xdg, 'goose')],
    config: _PathRef(_PathBase.xdg, 'goose/config.yaml'),
    key: 'extensions',
    style: 'yaml',
    rule: _PathRef(_PathBase.xdg, 'goose/.goosehints'),
    maxBytes: connectMaxBytes,
  ),
  _AgentSpec(
    id: 'pi',
    label: 'Pi',
    mode: 'auto',
    bins: ['pi'],
    dirs: [_PathRef(_PathBase.home, '.pi/agent')],
    config: _PathRef(_PathBase.home, '.pi/agent/mcp.json'),
    key: 'mcpServers',
    style: 'pi',
    rule: _PathRef(_PathBase.home, '.pi/agent/AGENTS.md'),
    maxBytes: connectMaxBytes,
  ),
];

/// Fixed ordered list of built-in agent IDs.
final List<String> connectAgentIds = List<String>.unmodifiable(
  _agentSpecs.map((a) => a.id),
);

const int _addonTomlMaxBytes = 64 * 1024;
const Set<String> _safeAutoJsonShapes = <String>{
  '',
  'plain',
  'claude',
  'copilot',
  'opencode',
  'gemini',
  'antigravity',
  'omp',
};

_PathRef? _parseHomeOrXdgRef(String raw, _Ctx ctx) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed.contains('\x00')) return null;
  String rel;
  _PathBase base;
  if (trimmed.startsWith('~/.config/')) {
    base = _PathBase.xdg;
    rel = trimmed.substring('~/.config/'.length);
  } else if (trimmed.startsWith('~/')) {
    base = _PathBase.home;
    rel = trimmed.substring(2);
  } else {
    return null;
  }
  final norm = p.normalize(rel);
  if (norm.isEmpty || norm == '.' || norm.startsWith('..') || p.isAbsolute(norm)) {
    return null;
  }
  final resolved = ctx.resolve(_PathRef(base, norm))!;
  if (!_withinBounds(resolved, <String>[ctx.home, ctx.xdg])) return null;
  return _PathRef(base, norm);
}

String? _unquoteTomlValue(String raw) {
  final trimmed = raw.trim();
  if (trimmed.length < 2) return null;
  final quote = trimmed[0];
  if (quote != '"' && quote != "'") return null;
  // Reject triple-quoted strings (not supported by this simple subset parser).
  if (trimmed.length >= 3 && trimmed[1] == quote && trimmed[2] == quote) {
    return null;
  }
  final buf = StringBuffer();
  var escaped = false;
  var endIdx = -1;
  for (var i = 1; i < trimmed.length; i++) {
    final ch = trimmed[i];
    if (quote == '"' && escaped) {
      buf.write(ch);
      escaped = false;
      continue;
    }
    if (quote == '"' && ch == r'\') {
      escaped = true;
      continue;
    }
    if (ch == quote) {
      endIdx = i;
      break;
    }
    buf.write(ch);
  }
  if (endIdx < 0) return null;
  final rest = trimmed.substring(endIdx + 1).trim();
  if (rest.isNotEmpty && !rest.startsWith('#')) return null;
  return buf.toString();
}

List<String> _parseTomlStringList(String raw) {
  final trimmed = raw.trim();
  if (!trimmed.startsWith('[')) return const <String>[];
  final out = <String>[];
  var i = 1;
  while (i < trimmed.length) {
    final ch = trimmed[i];
    if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n' || ch == ',') {
      i++;
      continue;
    }
    if (ch == '#') {
      final nl = trimmed.indexOf('\n', i);
      if (nl < 0) break;
      i = nl + 1;
      continue;
    }
    if (ch == ']') break;
    if (ch == '"' || ch == "'") {
      final quote = ch;
      if (i + 2 < trimmed.length && trimmed[i + 1] == quote && trimmed[i + 2] == quote) {
        return const <String>[];
      }
      final buf = StringBuffer();
      var escaped = false;
      var closed = false;
      i++;
      while (i < trimmed.length) {
        final c = trimmed[i];
        if (quote == '"' && escaped) {
          buf.write(c);
          escaped = false;
          i++;
          continue;
        }
        if (quote == '"' && c == r'\') {
          escaped = true;
          i++;
          continue;
        }
        if (c == quote) {
          closed = true;
          i++;
          break;
        }
        buf.write(c);
        i++;
      }
      if (!closed) return const <String>[];
      final val = buf.toString();
      if (val.isNotEmpty) out.add(val);
      continue;
    }
    return const <String>[];
  }
  return out;
}

bool _isTrustedAddonDir(String path, _Ctx ctx) {
  final info = fileIdentity(path, noFollow: true);
  if (info == null) return false;
  if ((info.mode & 0xf000) != 0x4000) return false;
  if (info.uid != ctx.uid && info.uid != 0) return false;
  if ((info.mode & 0x012) != 0) return false;
  return true;
}

String? _readAddonTomlSafe(String path, _Ctx ctx) {
  final info = fileIdentity(path, noFollow: true);
  if (info == null) return null;
  if ((info.mode & 0xf000) != 0x8000) return null;
  if (info.uid != ctx.uid && info.uid != 0) return null;
  if ((info.mode & 0x012) != 0) return null;
  if (info.size > _addonTomlMaxBytes) return null;
  final bytes = readRegularBytes(
    path,
    maxBytes: _addonTomlMaxBytes,
    follow: false,
    requireOwner: false,
  );
  if (bytes == null) return null;
  try {
    return utf8.decode(bytes);
  } on FormatException {
    return null;
  }
}

_AgentSpec? _parseAddonSpec(String id, String text, _Ctx ctx) {
  var section = '';
  String? command;
  String? name;
  String? label;
  final dataPaths = <String>[];
  String? mcpPath;
  String? mcpFormat;
  String? mcpKey;
  String? mcpShape;
  String? mcpWrite;

  final lines = text.split('\n');
  for (var idx = 0; idx < lines.length; idx++) {
    final line = lines[idx].trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    if (line.startsWith('[')) {
      final close = line.indexOf(']');
      if (close > 0) {
        section = line.substring(1, close).trim();
      }
      continue;
    }
    final eq = line.indexOf('=');
    if (eq <= 0) continue;
    final key = line.substring(0, eq).trim();
    var rhs = line.substring(eq + 1).trim();
    if (section.isEmpty) {
      if (key == 'command') {
        command = _unquoteTomlValue(rhs);
      } else if (key == 'name') {
        name = _unquoteTomlValue(rhs);
      } else if (key == 'label') {
        label = _unquoteTomlValue(rhs);
      } else if (key == 'data') {
        final buf = StringBuffer(rhs);
        while (!rhs.contains(']') && idx + 1 < lines.length) {
          idx++;
          rhs = lines[idx];
          buf.write('\n');
          buf.write(rhs);
        }
        dataPaths.addAll(_parseTomlStringList(buf.toString()));
      }
    } else if (section == 'mcp') {
      if (key == 'path') {
        mcpPath = _unquoteTomlValue(rhs);
      } else if (key == 'format') {
        mcpFormat = _unquoteTomlValue(rhs)?.toLowerCase();
      } else if (key == 'key') {
        mcpKey = _unquoteTomlValue(rhs);
      } else if (key == 'shape') {
        mcpShape = _unquoteTomlValue(rhs)?.toLowerCase();
      } else if (key == 'write') {
        mcpWrite = _unquoteTomlValue(rhs)?.toLowerCase();
      }
    }
  }

  if (mcpPath == null || mcpPath.isEmpty) return null;
  final configRef = _parseHomeOrXdgRef(mcpPath, ctx);
  if (configRef == null) return null;

  final dirRefs = <_PathRef>[];
  for (final d in dataPaths) {
    final ref = _parseHomeOrXdgRef(d, ctx);
    if (ref != null) dirRefs.add(ref);
  }
  final bins = (command != null && command.isNotEmpty) ? <String>[command] : const <String>[];
  final displayLabel = (label != null && label.isNotEmpty)
      ? label
      : ((name != null && name.isNotEmpty) ? name : id);

  final format = mcpFormat ?? 'json';
  final key = (mcpKey != null && mcpKey.isNotEmpty)
      ? mcpKey
      : (format == 'toml' ? 'mcp_servers' : 'mcpServers');
  final shape = mcpShape ?? '';

  final String mode;
  final String style;
  if (format == 'toml') {
    mode = 'manual';
    style = 'toml';
  } else if (format == 'yaml' || format == 'yml') {
    mode = 'manual';
    style = 'yaml';
  } else if (format == 'json' || format == 'claude') {
    if (mcpWrite == 'hook' ||
        key.contains('.') ||
        !_safeAutoJsonShapes.contains(shape)) {
      mode = 'manual';
      style = 'json-manual';
    } else {
      mode = 'auto';
      if (shape == 'claude' || format == 'claude') {
        style = 'claude';
      } else if (shape == 'copilot') {
        style = 'copilot';
      } else if (shape == 'opencode') {
        style = 'opencode';
      } else {
        style = 'plain';
      }
    }
  } else {
    return null;
  }

  return _AgentSpec(
    id: id,
    label: displayLabel,
    mode: mode,
    bins: bins,
    dirs: dirRefs,
    config: configRef,
    key: key,
    style: style,
    rule: null,
    maxBytes: connectMaxBytes,
  );
}

List<_AgentSpec> _discoverDynamicSpecs(_Ctx ctx) {
  final builtinIds = <String>{for (final s in _agentSpecs) s.id};
  final seen = <String>{...builtinIds};
  final found = <_AgentSpec>[];
  final roots = <String>[
    p.join(ctx.home, '.local', 'lib', 'maprisma', 'addons'),
    if (!ctx.explicitHome && Platform.isLinux) '/usr/share/maprisma/addons',
    if (!ctx.explicitHome && Platform.isWindows &&
        p.isAbsolute(ctx.env['LOCALAPPDATA'] ?? ''))
      p.join(ctx.env['LOCALAPPDATA']!, 'Maprisma', 'Settings', 'Apps',
          'maprisma', 'addons'),
  ];

  for (final root in roots) {
    if (!_isTrustedAddonDir(root, ctx)) continue;
    final dir = Directory(root);
    List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: false);
    } on FileSystemException {
      continue;
    }
    entries.sort((a, b) => a.path.compareTo(b.path));
    for (final entry in entries) {
      if (entry is! Directory) continue;
      if (!_isTrustedAddonDir(entry.path, ctx)) continue;
      final base = p.basename(entry.path);
      if (!base.startsWith('agent-')) continue;
      final id = base.substring('agent-'.length);
      if (!isValidAgentId(id) || seen.contains(id)) continue;
      final tomlPath = p.join(entry.path, 'agent.toml');
      final text = _readAddonTomlSafe(tomlPath, ctx);
      if (text == null) continue;
      final spec = _parseAddonSpec(id, text, ctx);
      if (spec != null) {
        seen.add(id);
        found.add(spec);
      }
    }
  }
  return found;
}

_AgentSpec _specFor(Object? agentId, [_Ctx? ctx]) {
  for (final spec in _agentSpecs) {
    if (spec.id == agentId) return spec;
  }
  if (ctx != null && agentId is String) {
    for (final spec in _discoverDynamicSpecs(ctx)) {
      if (spec.id == agentId) return spec;
    }
  }
  final shown = agentId.toString();
  final cut = shown.length > 40 ? shown.substring(0, 40) : shown;
  throw ConnectError("Unknown agent: '$cut'.");
}

typedef _FileStamp = ({int inode, int size, int mtimeUs, int mode});

/// Lightweight description of a built-in or dynamic add-on agent for [analyzeSetup].
final class AnalyzableAgent {
  const AnalyzableAgent({
    required this.id,
    required this.label,
    required this.installed,
    required this.isAddon,
    required this.configPath,
    required this.configKey,
    required this.configStyle,
    required this.rulePath,
    required this.dirs,
  });

  final String id;
  final String label;
  final bool installed;
  final bool isAddon;
  final String configPath;
  final String configKey;
  final String configStyle;
  final String? rulePath;
  final List<String> dirs;
}

/// Return all built-in and dynamic add-on agents with their install status and paths.
List<AnalyzableAgent> listAnalyzableAgents({
  String? home,
  String? xdgConfig,
  Map<String, String>? environment,
}) {
  final ctx = _Ctx(
    home: home,
    xdgConfig: xdgConfig,
    environment: environment,
  );
  final builtinIds = <String>{for (final s in _agentSpecs) s.id};
  final specs = <_AgentSpec>[..._agentSpecs, ..._discoverDynamicSpecs(ctx)];
  return List<AnalyzableAgent>.unmodifiable([
    for (final spec in specs)
      AnalyzableAgent(
        id: spec.id,
        label: spec.label,
        installed: _isInstalled(spec, ctx),
        isAddon: !builtinIds.contains(spec.id),
        configPath: ctx.resolve(spec.config) ?? '',
        configKey: spec.key,
        configStyle: spec.style,
        rulePath: ctx.resolve(spec.rule),
        dirs: List<String>.unmodifiable([
          for (final d in spec.dirs) ?ctx.resolve(d),
        ]),
      ),
  ]);
}

final class _Ctx {
  _Ctx({
    String? home,
    String? xdgConfig,
    Map<String, String>? environment,
    int? expectedUid,
    List<String>? serverCommandOverride,
    this.beforeReplace,
  }) : uid = expectedUid ?? fileOwnerUid,
       serverCmdOverride = serverCommandOverride,
       explicitHome = home != null {
    final baseEnv = environment ?? Platform.environment;
    if (home == null) {
      final rawHome = baseEnv['HOME'] ?? baseEnv['USERPROFILE'] ?? '';
      if (rawHome.isEmpty) {
        throw ConnectError('Cannot determine the home folder (HOME is not set).');
      }
      this.home = p.normalize(p.absolute(rawHome));
      final rawXdg = xdgConfig ?? baseEnv['XDG_CONFIG_HOME'] ?? '';
      xdg = (rawXdg.isNotEmpty && p.isAbsolute(rawXdg))
          ? p.normalize(p.absolute(rawXdg))
          : p.join(this.home, '.config');
      env = mergeEnvironmentDPath(baseEnv, home: this.home, xdg: xdg);
      dataDir = defaultDataDir(environment: env);
    } else {
      // Explicit home pins every path below it (tests, previews).
      this.home = p.normalize(p.absolute(home));
      xdg = (xdgConfig != null && xdgConfig.isNotEmpty)
          ? p.normalize(p.absolute(xdgConfig))
          : p.join(this.home, '.config');
      env = mergeEnvironmentDPath(baseEnv, home: this.home, xdg: xdg);
      dataDir = p.join(this.home, '.local', 'share', appDirName);
    }
  }

  late final String home;
  late final String xdg;
  late final String dataDir;
  late final Map<String, String> env;
  final int uid;
  final List<String>? serverCmdOverride;
  final void Function(String path)? beforeReplace;
  final bool explicitHome;

  String? resolve(_PathRef? ref) {
    if (ref == null) return null;
    final base = ref.base == _PathBase.home ? home : xdg;
    return p.join(base, ref.rel);
  }

  String show(String path) {
    if (!p.isAbsolute(path)) return path;
    if (p.equals(path, home)) return '~';
    if (p.isWithin(home, path)) return '~/${p.split(p.relative(path, from: home)).join('/')}';
    return path;
  }

  List<String> get serverCmd =>
      serverCmdOverride ?? resolveServerCommand(environment: env);
}

bool _isEphemeralMountPath(String path) =>
    path.startsWith('/tmp/.mount_') || path.contains('/.mount_');

/// Resolve the stable absolute argv for this app's MCP server launcher.
///
/// - Never returns an ephemeral `/tmp/.mount_*` AppImage mount path.
/// - When launched from an AppImage (`$APPIMAGE` set and valid), returns `[APPIMAGE, 'mcp']`.
/// - Otherwise resolves the installed `bin/maprisma-ai-monitor-mcp` binary next
///   to the executable or on `PATH`.
List<String> resolveServerCommand({
  Map<String, String>? environment,
  String? executableOverride,
}) {
  final env = environment ?? Platform.environment;
  final exe = executableOverride ?? Platform.resolvedExecutable;
  final exeNorm = p.normalize(p.absolute(exe));
  final exeDir = p.dirname(exeNorm);

  final appImage = env['APPIMAGE'] ?? '';
  final appDir = env['APPDIR'] ?? '';
  if (appImage.isNotEmpty &&
      p.isAbsolute(appImage) &&
      !_isEphemeralMountPath(appImage) &&
      appDir.isNotEmpty &&
      p.isAbsolute(appDir) &&
      p.isWithin(p.normalize(appDir), exeNorm) &&
      (p.basename(appImage).toLowerCase().contains('ai-monitor') ||
          p.basename(appImage).toLowerCase().contains('ai-journal'))) {
    final abs = p.normalize(appImage);
    final info = fileIdentity(abs, noFollow: false);
    if (info != null &&
        (info.mode & 0xf000) == 0x8000 &&
        (info.uid == fileOwnerUid || info.uid == 0) &&
        executableByUser(abs)) {
      return <String>[abs, 'mcp'];
    }
  }

  final binName = Platform.isWindows ? '$appMcpBinaryName.exe' : appMcpBinaryName;
  for (final candidate in <String>[
    p.join(exeDir, binName),
    p.join(exeDir, 'bin', binName),
  ]) {
    if (!_isEphemeralMountPath(candidate) && executableByUser(candidate)) {
      return <String>[candidate];
    }
  }

  final onPath = whichCommand(appMcpBinaryName, env);
  if (onPath != null && p.isAbsolute(onPath) && !_isEphemeralMountPath(onPath)) {
    return <String>[onPath];
  }

  if (_isEphemeralMountPath(exeDir)) {
    throw ConnectError(
      'Cannot determine a stable MCP server path from a temporary AppImage mount. '
      'Run the AppImage directly so APPIMAGE is set, or install the tarball/package.',
    );
  }
  return <String>[p.join(exeDir, Platform.isWindows ? binName : p.join('bin', binName))];
}

bool _listEquals(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

bool _isPluginLauncherArgv(List<String> argv) {
  if (argv.length != 1) return false;
  final head = argv.first;
  return p.isAbsolute(head) &&
      p.basename(head) == pluginMcpLauncherName &&
      p.basename(p.dirname(head)) == 'scripts';
}

bool _isAppBinaryArgv(List<String> argv) {
  if (argv.length == 1) {
    final head = argv.first;
    final base = p.basename(head);
    final lower = base.toLowerCase();
    return p.isAbsolute(head) && (base == appMcpBinaryName || lower == '$appMcpBinaryName.exe');
  }
  if (argv.length == 2 && argv[1] == 'mcp') {
    final head = argv.first;
    final base = p.basename(head).toLowerCase();
    return p.isAbsolute(head) &&
        base.contains('ai-monitor') &&
        base.endsWith('.appimage');
  }
  return false;
}

bool _isOpenCodeDisabled(Object? value, String style) =>
    style == 'opencode' && value is Map && identical(value['enabled'], false);

Map<String, Object?> _buildEntry(String style, List<String> cmd) {
  if (style == 'claude') {
    return {
      'type': 'stdio',
      'command': cmd.first,
      'args': cmd.sublist(1),
      'env': <String, Object?>{},
    };
  }
  if (style == 'copilot') {
    return {
      'type': 'local',
      'command': cmd.first,
      'args': cmd.sublist(1),
      'tools': ['*'],
    };
  }
  if (style == 'opencode') {
    return {
      'type': 'local',
      'command': List<String>.from(cmd),
      'enabled': true,
    };
  }
  if (style == 'pi') {
    return {
      'command': cmd.first,
      'args': cmd.sublist(1),
      'exposure': 'direct',
    };
  }
  return {
    'command': cmd.first,
    'args': cmd.sublist(1),
  };
}

/// Classify an existing `ai-monitor` MCP entry:
/// `'current'`, `'older'`, `'plugin'`, or `'foreign'`.
String _entryKind(Object? value, String style, List<String> currentCmd) {
  if (value is! Map) return 'foreign';
  final command = value['command'];
  final List<String> argv;
  if (style == 'opencode') {
    if (command is! List || command.isEmpty || !command.every((c) => c is String)) {
      return 'foreign';
    }
    argv = command.cast<String>();
  } else {
    final rawArgs = value.containsKey('args') ? value['args'] : const <Object?>[];
    if (command is! String || rawArgs is! List || !rawArgs.every((a) => a is String)) {
      return 'foreign';
    }
    argv = <String>[command, ...rawArgs.cast<String>()];
  }

  if (_listEquals(argv, currentCmd)) {
    return _isOpenCodeDisabled(value, style) ? 'older' : 'current';
  }
  if (_isPluginLauncherArgv(argv)) {
    return _isOpenCodeDisabled(value, style) ? 'older' : 'plugin';
  }
  if (_isAppBinaryArgv(argv)) {
    return 'older';
  }
  return 'foreign';
}

bool _pluginEntryTargetExists(Object? value, String style) {
  if (value is! Map) return false;
  final command = value['command'];
  String? head;
  if (style == 'opencode' && command is List && command.isNotEmpty && command.first is String) {
    head = command.first as String;
  } else if (command is String) {
    head = command;
  }
  if (head == null || head.isEmpty) return false;
  return File(head).existsSync();
}

// ------------------------------------------------------------------ Safe I/O

bool _withinBounds(String path, List<String> bounds) =>
    bounds.any((root) => p.equals(root, path) || p.isWithin(root, path));

void _checkDir(String dirPath, _Ctx ctx, {bool follow = true}) {
  final bounds = <String>[ctx.home, ctx.xdg];
  var current = p.normalize(dirPath);
  FileIdentity? info;
  while (true) {
    info = fileIdentity(current, noFollow: !follow);
    if (info != null) break;
    if (FileSystemEntity.typeSync(current, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw ConnectError('The folder ${ctx.show(current)} cannot be used.');
    }
    final parent = p.dirname(current);
    if (bounds.contains(current) ||
        parent == current ||
        !_withinBounds(parent, bounds)) {
      return;
    }
    current = parent;
  }

  final show = ctx.show(current);
  final type = info.mode & 0xf000;
  if (type == 0xa000) {
    throw ConnectError('The folder $show is a symbolic link.');
  }
  if (type != 0x4000) {
    throw ConnectError('$show is not a folder.');
  }
  if (info.uid != ctx.uid) {
    throw ConnectError('The folder $show belongs to another user.');
  }
  if ((info.mode & 0x12) != 0) {
    throw ConnectError('The folder $show can be changed by other users.');
  }
}

String _sizeLabel(int limit) {
  if (limit >= 1024 * 1024) return '${limit ~/ (1024 * 1024)} MB';
  final kb = limit ~/ 1024;
  return '${kb < 1 ? 1 : kb} KB';
}

_FileStamp? _statStamp(String path) {
  final info = fileIdentity(path, noFollow: true);
  if (info == null) return null;
  final dartStat = FileStat.statSync(path);
  return (
    inode: info.inode,
    size: info.size,
    mtimeUs: dartStat.modified.microsecondsSinceEpoch,
    mode: info.mode & 0xfff,
  );
}

bool _sameStamp(_FileStamp? now, _FileStamp? old) {
  if (now == null || old == null) return now == null && old == null;
  return now.inode == old.inode &&
      now.size == old.size &&
      now.mtimeUs == old.mtimeUs;
}

(String?, _FileStamp?) _safeRead(
  String path,
  int limit,
  _Ctx ctx, {
  bool followDir = true,
}) {
  final show = ctx.show(path);
  _checkDir(p.dirname(path), ctx, follow: followDir);
  final info = fileIdentity(path, noFollow: true);
  if (info == null) {
    if (FileSystemEntity.typeSync(path, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return (null, null);
    }
    throw ConnectError('$show cannot be read.');
  }
  final type = info.mode & 0xf000;
  if (type == 0xa000) {
    throw ConnectError(
      '$show is a symbolic link. AI Monitor only changes plain files; '
      'please make the change by hand.',
    );
  }
  if (type != 0x8000) {
    throw ConnectError('$show is not a regular file.');
  }
  if (info.uid != ctx.uid) {
    throw ConnectError('$show belongs to another user.');
  }
  if ((info.mode & 0x12) != 0) {
    throw ConnectError('$show can be changed by other users.');
  }
  if (info.size > limit) {
    throw ConnectError('$show is too big (more than ${_sizeLabel(limit)}).');
  }
  final bytes = readRegularBytes(
    path,
    maxBytes: limit,
    follow: false,
    requireOwner: false,
  );
  if (bytes == null) {
    // Could have grown past limit or become unreadable between stat and read.
    final recheck = fileIdentity(path, noFollow: true);
    if (recheck != null && recheck.size > limit) {
      throw ConnectError('$show is too big (more than ${_sizeLabel(limit)}).');
    }
    throw ConnectError('$show cannot be read.');
  }
  final stamp = _statStamp(path);
  try {
    return (utf8.decode(bytes, allowMalformed: false), stamp);
  } on FormatException {
    throw ConnectError('$show is not UTF-8 text.');
  }
}

void _recheckBusy(String path, _FileStamp? oldStamp, _Ctx ctx) {
  ctx.beforeReplace?.call(path);
  final now = _statStamp(path);
  if (!_sameStamp(now, oldStamp)) {
    throw _BusyException();
  }
}

void _backupOnce(String path, String oldText, _Ctx ctx) {
  final bakPath = '$path$backupSuffix';
  if (fileIdentity(bakPath, noFollow: true) != null) return;
  try {
    writeNewPrivate(bakPath, utf8.encode(oldText));
  } on FileSystemException catch (e) {
    // EEXIST (17): another process created the backup first.
    if (e.osError?.errorCode == 17) return;
    throw ConnectError(
      'Cannot write the backup ${ctx.show(bakPath)} (${e.osError?.message ?? e.message}).',
    );
  }
}

void _safeWrite(
  String path,
  String text,
  _FileStamp? oldStamp,
  String? oldText,
  _Ctx ctx, {
  bool backup = true,
  int? modeOverride,
  bool followDir = true,
}) {
  final parent = p.dirname(path);
  if (oldStamp == null) {
    _checkDir(parent, ctx, follow: followDir);
    try {
      Directory(p.dirname(parent)).createSync(recursive: true);
      makePrivateFolder(parent);
    } on FileSystemException catch (e) {
      throw ConnectError(
        'Cannot create the folder ${ctx.show(parent)} (${e.osError?.message ?? e.message}).',
      );
    }
    _checkDir(parent, ctx, follow: followDir);
  }
  final targetMode = modeOverride ?? (oldStamp != null ? oldStamp.mode : 0x180);
  if (backup && oldStamp != null && oldText != null) {
    _backupOnce(path, oldText, ctx);
  }

  final temp = p.join(
    parent,
    '.${p.basename(path)}.$pid.${DateTime.now().microsecondsSinceEpoch}.ai-monitor-tmp',
  );
  final staging = StagingFile(temp, exclusive: true);
  try {
    staging.add(utf8.encode(text));
    if (targetMode != 0x180) {
      chmodPath(temp, targetMode);
    }
    _recheckBusy(path, oldStamp, ctx);
    staging.publish(path);
    if (targetMode != 0x180) {
      chmodPath(path, targetMode);
    }
  } on _BusyException {
    rethrow;
  } on FileSystemException catch (e) {
    throw ConnectError(
      'Cannot write in ${ctx.show(parent)} (${e.osError?.message ?? e.message}).',
    );
  } finally {
    staging.close();
  }
}

void _safeDelete(String path, _FileStamp? oldStamp, _Ctx ctx) {
  _recheckBusy(path, oldStamp, ctx);
  try {
    File(path).deleteSync();
  } on FileSystemException catch (e) {
    throw ConnectError(
      'Cannot change ${ctx.show(path)} (${e.osError?.message ?? e.message}).',
    );
  }
}

bool _editFile(
  String path,
  int limit,
  _Ctx ctx,
  Object? Function(String? text) transform,
) {
  for (var attempt = 0; attempt < 2; attempt++) {
    final (text, stamp) = _safeRead(path, limit, ctx);
    final result = transform(text);
    if (result == null) return false;
    try {
      if (identical(result, _deleteSentinel)) {
        _safeDelete(path, stamp, ctx);
      } else {
        _safeWrite(path, result as String, stamp, text, ctx);
      }
      return true;
    } on _BusyException {
      continue;
    }
  }
  throw ConnectError('${ctx.show(path)} is busy, try again in a moment.');
}

// ------------------------------------------------------------------ Own state

final class _ConnectData {
  _ConnectData(this.ctx) {
    try {
      dir = preparePrivateDir(
        ctx.dataDir,
        label: 'data folder',
        expectedUid: ctx.uid,
      );
    } on StoreError catch (e) {
      throw ConnectError(e.message);
    }
    journal = _loadJournal();
    created = _loadCreated();
  }

  final _Ctx ctx;
  late final String dir;
  late List<Map<String, Object?>> journal;
  late Map<String, Map<String, Object?>> created;

  List<Map<String, Object?>> _loadJournal() {
    final path = p.join(dir, undoJournalName);
    final (text, _) = _safeRead(path, connectDataMaxBytes, ctx, followDir: false);
    if (text == null || text.isEmpty) return <Map<String, Object?>>[];
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map && decoded['actions'] is List) {
        final list = (decoded['actions'] as List)
            .whereType<Map>()
            .map((m) => Map<String, Object?>.from(m))
            .toList();
        return list.length > undoJournalLimit
            ? list.sublist(list.length - undoJournalLimit)
            : list;
      }
    } on Object {
      // Corrupt journal content resets safely on load.
    }
    return <Map<String, Object?>>[];
  }

  Map<String, Map<String, Object?>> _loadCreated() {
    final path = p.join(dir, connectStateName);
    final (text, _) = _safeRead(path, connectDataMaxBytes, ctx, followDir: false);
    if (text == null || text.isEmpty) return <String, Map<String, Object?>>{};
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map && decoded['files'] is Map) {
        final out = <String, Map<String, Object?>>{};
        for (final e in (decoded['files'] as Map).entries) {
          if (e.key is String && e.value is Map) {
            out[e.key as String] = Map<String, Object?>.from(e.value as Map);
          }
        }
        return out;
      }
    } on Object {
      // Ignore corrupt state map.
    }
    return <String, Map<String, Object?>>{};
  }

  void _save(String fileName, Map<String, Object?> payload) {
    try {
      preparePrivateDir(dir, label: 'data folder', expectedUid: ctx.uid);
    } on StoreError catch (e) {
      throw ConnectError(e.message);
    }
    final path = p.join(dir, fileName);
    final text = '${const JsonEncoder.withIndent(' ').convert(payload)}\n';
    for (var attempt = 0; attempt < 2; attempt++) {
      final (_, stamp) = _safeRead(path, connectDataMaxBytes, ctx, followDir: false);
      try {
        _safeWrite(
          path,
          text,
          stamp,
          null,
          ctx,
          backup: false,
          modeOverride: 0x180,
          followDir: false,
        );
        return;
      } on _BusyException {
        continue;
      }
    }
    throw ConnectError('${ctx.show(path)} is busy, try again in a moment.');
  }

  void push(Map<String, Object?> action) {
    final now = DateTime.now().toUtc();
    String pad2(int n) => n < 10 ? '0$n' : '$n';
    action['at'] =
        '${now.year.toString().padLeft(4, '0')}-${pad2(now.month)}-${pad2(now.day)}'
        'T${pad2(now.hour)}:${pad2(now.minute)}:${pad2(now.second)}Z';
    journal.add(action);
    if (journal.length > undoJournalLimit) {
      journal = journal.sublist(journal.length - undoJournalLimit);
    }
    _save(undoJournalName, {'version': 1, 'actions': journal});
  }

  void pop() {
    if (journal.isEmpty) return;
    journal = journal.sublist(0, journal.length - 1);
    _save(undoJournalName, {'version': 1, 'actions': journal});
  }

  Map<String, Object?> fileState(String path) =>
      Map<String, Object?>.from(created[path] ?? const <String, Object?>{});

  void setFileState(String path, Map<String, Object?> value) {
    final cleaned = <String, Object?>{
      for (final e in value.entries)
        if (e.value != null && e.value != false) e.key: e.value,
    };
    if (cleaned.isNotEmpty) {
      created[path] = cleaned;
    } else if (created.containsKey(path)) {
      created.remove(path);
    } else {
      return;
    }
    _save(connectStateName, {'version': 1, 'files': created});
  }
}

// ------------------------------------------------------------------ Four edits

String _foreignProblem(_Ctx ctx, String path) =>
    '${ctx.show(path)} already has a different "$connectServerName" entry. '
    'Remove it by hand first, then connect again.';

String? _configProblem(_AgentSpec spec, _Ctx ctx, String path) {
  if (spec.id == 'opencode' &&
      fileIdentity(path, noFollow: true) == null &&
      fileIdentity(p.join(p.dirname(path), 'opencode.jsonc'), noFollow: true) !=
          null) {
    return 'OpenCode uses ${ctx.show(p.dirname(path))}/opencode.jsonc, which may '
        'contain comments. Please add AI Monitor by hand (see the guide).';
  }
  return null;
}

({bool changed, String? prevEntryJson}) _addEntry(
  _AgentSpec spec,
  _Ctx ctx,
  _ConnectData data, {
  bool switchToApp = false,
  Map<String, Object?>? entryOverride,
}) {
  if (_structured(spec)) {
    return _editStructured(spec, ctx, data, add: true, override: entryOverride,
        switchToApp: switchToApp);
  }
  final path = ctx.resolve(spec.config)!;
  final problem = _configProblem(spec, ctx, path);
  if (problem != null) throw ConnectError(problem);
  final show = ctx.show(path);
  final key = spec.key;
  final cmd = ctx.serverCmd;
  final entry = entryOverride ?? _buildEntry(spec.style, cmd);
  final flags = <String, Object?>{};

  final changed = _editFile(path, spec.maxBytes, ctx, (text) {
    flags.clear();
    if (text == null || text.trim().isEmpty) {
      flags['created_file'] = text == null;
      flags['created_container'] = true;
      return '${const JsonEncoder.withIndent('  ').convert({key: {connectServerName: entry}})}\n';
    }
    final JsonConfigDoc doc;
    try {
      doc = JsonConfigDoc.parse(
        text,
        containerKey: key,
        entryKey: connectServerName,
        displayPath: show,
      );
    } on JsonSpanError catch (e) {
      throw ConnectError(e.message);
    }
    if (doc.container == null) {
      flags['created_container'] = true;
      return jsonInsertMember(
        text,
        doc.openI,
        doc.top,
        doc.closeI,
        key,
        {connectServerName: entry},
        doc.unit,
      );
    }
    final kind = doc.entry == null
        ? null
        : _entryKind(doc.entryValue, spec.style, cmd);
    if (entryOverride != null) {
      if (kind == 'foreign') throw ConnectError(_foreignProblem(ctx, path));
      if (doc.entry != null) {
        if (jsonEncode(doc.entryValue) == jsonEncode(entry)) return null;
        flags['keep_state'] = true;
        final m = doc.entry!;
        final lead = text.substring(m.leadStart, m.keyStart);
        final unit = lead.contains('\n') ? (doc.unit ?? '  ') : null;
        return '${text.substring(0, m.valStart)}'
            '${jsonFormatValue(entry, unit, jsonLineIndent(text, m.keyStart))}'
            '${text.substring(m.valEnd)}';
      }
      return jsonInsertMember(
        text,
        doc.container!.valStart,
        doc.inner!,
        doc.innerClose!,
        connectServerName,
        entry,
        doc.unit,
      );
    }
    if (kind == 'current') return null;
    if (kind == 'plugin') {
      // Coexistence: keep a live plugin entry intact unless switching explicitly or target is gone.
      if (!switchToApp && _pluginEntryTargetExists(doc.entryValue, spec.style)) {
        return null;
      }
      flags['keep_state'] = true;
      flags['prev_entry'] = jsonEncode(doc.entryValue);
      final m = doc.entry!;
      final lead = text.substring(m.leadStart, m.keyStart);
      final unit = lead.contains('\n') ? (doc.unit ?? '  ') : null;
      return '${text.substring(0, m.valStart)}'
          '${jsonFormatValue(entry, unit, jsonLineIndent(text, m.keyStart))}'
          '${text.substring(m.valEnd)}';
    }
    if (kind == 'foreign') throw ConnectError(_foreignProblem(ctx, path));
    if (kind == 'older') {
      flags['keep_state'] = true;
      flags['prev_entry'] = jsonEncode(doc.entryValue);
      final m = doc.entry!;
      final lead = text.substring(m.leadStart, m.keyStart);
      final unit = lead.contains('\n') ? (doc.unit ?? '  ') : null;
      return '${text.substring(0, m.valStart)}'
          '${jsonFormatValue(entry, unit, jsonLineIndent(text, m.keyStart))}'
          '${text.substring(m.valEnd)}';
    }
    return jsonInsertMember(
      text,
      doc.container!.valStart,
      doc.inner!,
      doc.innerClose!,
      connectServerName,
      entry,
      doc.unit,
    );
  });

  if (changed && flags['keep_state'] != true) {
    final state = data.fileState(path);
    state['created_file'] = flags['created_file'] == true;
    state['created_container'] = flags['created_container'] == true;
    data.setFileState(path, state);
  }
  return (
    changed: changed,
    prevEntryJson: changed ? flags['prev_entry'] as String? : null,
  );
}

({bool changed, String? prevEntryJson}) _removeEntry(
  _AgentSpec spec,
  _Ctx ctx,
  _ConnectData data,
) {
  if (_structured(spec)) {
    return _editStructured(spec, ctx, data, add: false);
  }
  final path = ctx.resolve(spec.config)!;
  final show = ctx.show(path);
  final key = spec.key;
  final cmd = ctx.serverCmd;
  final state = data.fileState(path);
  String? removedEntryJson;

  final changed = _editFile(path, spec.maxBytes, ctx, (text) {
    removedEntryJson = null;
    if (text == null || text.trim().isEmpty) return null;
    final JsonConfigDoc doc;
    try {
      doc = JsonConfigDoc.parse(
        text,
        containerKey: key,
        entryKey: connectServerName,
        displayPath: show,
      );
    } on JsonSpanError catch (e) {
      throw ConnectError(e.message);
    }
    if (doc.entry == null) return null;
    final kind = _entryKind(doc.entryValue, spec.style, cmd);
    if (kind == 'foreign') return null;
    removedEntryJson = jsonEncode(doc.entryValue);

    final String next;
    if (state['created_container'] == true && doc.inner!.length == 1) {
      final j = doc.top.indexOf(doc.container!);
      next = jsonRemoveMember(text, doc.openI, doc.top, doc.closeI, j);
    } else {
      final j = doc.inner!.indexOf(doc.entry!);
      next = jsonRemoveMember(
        text,
        doc.container!.valStart,
        doc.inner!,
        doc.innerClose!,
        j,
      );
    }
    if (state['created_file'] == true) {
      try {
        final parsed = jsonDecode(next);
        if (parsed is Map && parsed.isEmpty) return _deleteSentinel;
      } on Object {
        // Leave file if not an empty JSON object.
      }
    }
    return next;
  });

  if (changed) {
    state.remove('created_file');
    state.remove('created_container');
    data.setFileState(path, state);
  }
  return (changed: changed, prevEntryJson: changed ? removedEntryJson : null);
}

(int, int)? _findRuleBlock(String text, String show) {
  final starts = ruleStartMarker.allMatches(text).length;
  final ends = ruleEndMarker.allMatches(text).length;
  if (starts == 0 && ends == 0) return null;
  final s = text.indexOf(ruleStartMarker);
  final e = text.indexOf(ruleEndMarker);
  if (starts != 1 || ends != 1 || e < s) {
    throw ConnectError(
      '$show has a damaged AI Monitor block (its start and end marks do '
      'not match). Please fix it by hand.',
    );
  }
  return (s, e + ruleEndMarker.length);
}

bool _addRule(_AgentSpec spec, _Ctx ctx, _ConnectData data) {
  final path = ctx.resolve(spec.rule)!;
  final show = ctx.show(path);
  final flags = <String, Object?>{};

  final changed = _editFile(path, connectMaxBytes, ctx, (text) {
    flags.clear();
    if (text == null) {
      flags['created_file'] = true;
      flags['prefix'] = '';
      return '$ruleBlockText\n';
    }
    final span = _findRuleBlock(text, show);
    if (span != null) {
      final (s, e) = span;
      if (text.substring(s, e) == ruleBlockText) return null;
      return '${text.substring(0, s)}$ruleBlockText${text.substring(e)}';
    }
    final String prefix;
    if (text.isEmpty || text.endsWith('\n\n')) {
      prefix = '';
    } else if (text.endsWith('\n')) {
      prefix = '\n';
    } else {
      prefix = '\n\n';
    }
    flags['prefix'] = prefix;
    return '$text$prefix$ruleBlockText\n';
  });

  if (changed && flags.containsKey('prefix')) {
    final state = data.fileState(path);
    state['created_file'] = flags['created_file'] == true;
    state['prefix'] = flags['prefix'];
    state['has_prefix'] = true;
    data.setFileState(path, state);
  }
  return changed;
}

bool _removeRule(_AgentSpec spec, _Ctx ctx, _ConnectData data) {
  final path = ctx.resolve(spec.rule)!;
  final show = ctx.show(path);
  final state = data.fileState(path);

  final changed = _editFile(path, connectMaxBytes, ctx, (text) {
    if (text == null) return null;
    final span = _findRuleBlock(text, show);
    if (span == null) return null;
    var (start, end) = span;
    if (end < text.length && text[end] == '\n') end++;
    if (state['has_prefix'] == true) {
      final prefix = state['prefix'];
      if (prefix is String && text.substring(0, start).endsWith(prefix)) {
        start -= prefix.length;
      }
    } else if (text.substring(0, start).endsWith('\n\n')) {
      start -= 1;
    }
    final next = '${text.substring(0, start)}${text.substring(end)}';
    if (next.isEmpty && state['created_file'] == true) {
      return _deleteSentinel;
    }
    return next;
  });

  if (changed) {
    state.remove('created_file');
    state.remove('prefix');
    state.remove('has_prefix');
    data.setFileState(path, state);
  }
  return changed;
}

bool _addPermissions(_AgentSpec spec, _Ctx ctx, _ConnectData data) {
  if (spec.permissionsConfig == null || spec.allowTools.isEmpty) return false;
  final path = ctx.resolve(spec.permissionsConfig)!;
  final show = ctx.show(path);
  final tools = spec.allowTools;
  final flags = <String, Object?>{};

  final changed = _editFile(path, connectMaxBytes, ctx, (text) {
    flags.clear();
    if (text == null || text.trim().isEmpty) {
      flags['created_file'] = text == null;
      flags['created_container'] = true;
      flags['created_allow'] = true;
      flags['added_allow'] = List<String>.from(tools);
      flags['reset_state'] = true;
      return '${const JsonEncoder.withIndent('  ').convert({'permissions': {'allow': tools}})}\n';
    }
    final JsonConfigDoc doc;
    try {
      doc = JsonConfigDoc.parse(
        text,
        containerKey: 'permissions',
        entryKey: 'allow',
        displayPath: show,
      );
    } on JsonSpanError catch (e) {
      throw ConnectError(e.message);
    }
    if (doc.container == null) {
      flags['created_file'] = false;
      flags['created_container'] = true;
      flags['created_allow'] = true;
      flags['added_allow'] = List<String>.from(tools);
      flags['reset_state'] = true;
      return jsonInsertMember(
        text,
        doc.openI,
        doc.top,
        doc.closeI,
        'permissions',
        {'allow': tools},
        doc.unit,
      );
    }
    if (doc.entry == null) {
      flags['created_file'] = false;
      flags['created_container'] = false;
      flags['created_allow'] = true;
      flags['added_allow'] = List<String>.from(tools);
      flags['reset_state'] = true;
      return jsonInsertMember(
        text,
        doc.container!.valStart,
        doc.inner!,
        doc.innerClose!,
        'allow',
        tools,
        doc.unit,
      );
    }
    final rawAllow = doc.entryValue;
    if (rawAllow is! List) {
      throw ConnectError(
        '"permissions.allow" in $show is not a JSON list. '
        "AI Monitor does not repair other apps' files.",
      );
    }
    final existingStrs = rawAllow.whereType<String>().toSet();
    final missing = tools.where((t) => !existingStrs.contains(t)).toList();
    if (missing.isEmpty) return null;
    flags['added_allow'] = missing;
    flags['existing_strs'] = existingStrs;
    final nextAllow = <Object?>[...rawAllow, ...missing];
    final m = doc.entry!;
    final lead = text.substring(m.leadStart, m.keyStart);
    final unit = lead.contains('\n') ? (doc.unit ?? '  ') : null;
    return '${text.substring(0, m.valStart)}'
        '${jsonFormatValue(nextAllow, unit, jsonLineIndent(text, m.keyStart))}'
        '${text.substring(m.valEnd)}';
  });

  if (changed) {
    final state = data.fileState(path);
    if (flags['reset_state'] == true) {
      state['created_file'] = flags['created_file'] == true;
      state['created_container'] = flags['created_container'] == true;
      state['created_allow'] = flags['created_allow'] == true;
      state['added_allow'] = List<String>.from(
        (flags['added_allow'] as List<String>?) ?? const <String>[],
      );
    } else {
      final existingStrs = (flags['existing_strs'] as Set<String>?) ?? const <String>{};
      final prev = state['added_allow'] is List
          ? (state['added_allow'] as List)
                .whereType<String>()
                .where(existingStrs.contains)
                .toList()
          : <String>[];
      if (prev.isEmpty) {
        state['created_file'] = false;
        state['created_container'] = false;
        state['created_allow'] = false;
      }
      final added = (flags['added_allow'] as List<String>?) ?? const <String>[];
      final merged = <String>[...prev];
      for (final item in added) {
        if (!merged.contains(item)) merged.add(item);
      }
      state['added_allow'] = merged.isEmpty ? null : merged;
    }
    data.setFileState(path, state);
  }
  return changed;
}

bool _removePermissions(_AgentSpec spec, _Ctx ctx, _ConnectData data) {
  if (spec.permissionsConfig == null || spec.allowTools.isEmpty) return false;
  final path = ctx.resolve(spec.permissionsConfig)!;
  final show = ctx.show(path);
  final state = data.fileState(path);
  final rawTracked = state['added_allow'];
  if (rawTracked is! List) return false;
  final toRemove = rawTracked.whereType<String>().toSet().intersection(spec.allowTools.toSet());
  if (toRemove.isEmpty) return false;

  final changed = _editFile(path, connectMaxBytes, ctx, (text) {
    if (text == null || text.trim().isEmpty) return null;
    final JsonConfigDoc doc;
    try {
      doc = JsonConfigDoc.parse(
        text,
        containerKey: 'permissions',
        entryKey: 'allow',
        displayPath: show,
      );
    } on JsonSpanError catch (e) {
      throw ConnectError(e.message);
    }
    if (doc.entry == null) return null;
    final rawAllow = doc.entryValue;
    if (rawAllow is! List) {
      throw ConnectError(
        '"permissions.allow" in $show is not a JSON list. '
        "AI Monitor does not repair other apps' files.",
      );
    }
    final remaining = rawAllow
        .where((item) => !(item is String && toRemove.contains(item)))
        .toList();
    if (remaining.length == rawAllow.length) return null;

    final String next;
    if (remaining.isEmpty && state['created_allow'] == true) {
      if (state['created_container'] == true && doc.inner!.length == 1) {
        final j = doc.top.indexOf(doc.container!);
        next = jsonRemoveMember(text, doc.openI, doc.top, doc.closeI, j);
      } else {
        final j = doc.inner!.indexOf(doc.entry!);
        next = jsonRemoveMember(
          text,
          doc.container!.valStart,
          doc.inner!,
          doc.innerClose!,
          j,
        );
      }
    } else {
      final m = doc.entry!;
      final lead = text.substring(m.leadStart, m.keyStart);
      final unit = lead.contains('\n') ? (doc.unit ?? '  ') : null;
      next = '${text.substring(0, m.valStart)}'
          '${jsonFormatValue(remaining, unit, jsonLineIndent(text, m.keyStart))}'
          '${text.substring(m.valEnd)}';
    }
    if (state['created_file'] == true) {
      try {
        final parsed = jsonDecode(next);
        if (parsed is Map && parsed.isEmpty) return _deleteSentinel;
      } on Object {
        // Leave file if not an empty JSON object.
      }
    }
    return next;
  });

  state.remove('created_file');
  state.remove('created_container');
  state.remove('created_allow');
  state.remove('added_allow');
  data.setFileState(path, state);
  return changed;
}

// ------------------------------------------------------------------ Inspection

bool _isInstalled(_AgentSpec spec, _Ctx ctx) {
  for (final bin in spec.bins) {
    if (whichCommand(bin, ctx.env) != null) return true;
  }
  for (final dirRef in spec.dirs) {
    final dirPath = ctx.resolve(dirRef);
    if (dirPath != null && Directory(dirPath).existsSync()) return true;
  }
  return false;
}

({bool connected, String? source, String? problem}) _autoState(
  _AgentSpec spec,
  _Ctx ctx,
) {
  final path = ctx.resolve(spec.config)!;
  final preProblem = _configProblem(spec, ctx, path);
  if (preProblem != null) {
    return (connected: false, source: null, problem: preProblem);
  }
  final String? text;
  try {
    final (readText, _) = _safeRead(path, spec.maxBytes, ctx);
    text = readText;
  } on ConnectError catch (e) {
    return (connected: false, source: null, problem: e.message);
  }
  if (text == null || text.trim().isEmpty) {
    return (connected: false, source: null, problem: null);
  }
  if (_structured(spec)) {
    try {
      final entry = _readStructured(text, spec, ctx.show(path)).entry;
      if (entry == null || entry['enabled'] == false) {
        return (connected: false, source: null, problem: null);
      }
      final kind = _structuredKind(entry, spec, ctx);
      if (kind == 'foreign') {
        return (connected: false, source: null, problem: _foreignProblem(ctx, path));
      }
      return (connected: true, source: kind == 'plugin' ? 'plugin' : 'app', problem: null);
    } on ConnectError catch (e) {
      return (connected: false, source: null, problem: e.message);
    }
  }
  final JsonConfigDoc doc;
  try {
    doc = JsonConfigDoc.parse(
      text,
      containerKey: spec.key,
      entryKey: connectServerName,
      displayPath: ctx.show(path),
    );
  } on JsonSpanError catch (e) {
    return (connected: false, source: null, problem: e.message);
  }
  if (doc.entry == null) {
    return (connected: false, source: null, problem: null);
  }
  final kind = _entryKind(doc.entryValue, spec.style, ctx.serverCmd);
  if (kind == 'foreign') {
    return (connected: false, source: null, problem: _foreignProblem(ctx, path));
  }
  if (_isOpenCodeDisabled(doc.entryValue, spec.style)) {
    return (connected: false, source: null, problem: null);
  }
  final source = kind == 'plugin' ? 'plugin' : 'app';
  return (connected: true, source: source, problem: null);
}

({bool connected, String? source, String? problem}) _manualState(
  _AgentSpec spec,
  _Ctx ctx,
) {
  final path = ctx.resolve(spec.config)!;
  final String? text;
  try {
    final (readText, _) = _safeRead(path, spec.maxBytes, ctx);
    text = readText;
  } on ConnectError catch (e) {
    return (connected: false, source: null, problem: e.message);
  }
  if (text == null || text.isEmpty) {
    return (connected: false, source: null, problem: null);
  }
  if (spec.style == 'json-manual') {
    try {
      final decoded = jsonDecode(text);
      Object? cursor = decoded;
      for (final seg in spec.key.split('.')) {
        if (seg.isEmpty) continue;
        if (cursor is! Map) {
          cursor = null;
          break;
        }
        cursor = cursor[seg];
      }
      if (cursor is Map && cursor.containsKey(connectServerName)) {
        return (connected: true, source: 'manual', problem: null);
      }
    } on FormatException {
      return (connected: false, source: null, problem: null);
    }
    return (connected: false, source: null, problem: null);
  }
  if (spec.style == 'toml') {
    final sectionRe = RegExp(
      '^\\s*\\[\\s*${RegExp.escape(spec.key)}\\.(?:ai-monitor|"ai-monitor"|\'ai-monitor\')\\s*\\]\\s*(?:#.*)?\$',
    );
    var insideServers = false;
    for (final rawLine in text.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      if (sectionRe.hasMatch(rawLine)) {
        return (connected: true, source: 'manual', problem: null);
      }
      if (line.startsWith('[')) {
        insideServers = line == '[${spec.key}]' || line.startsWith('[${spec.key}] ');
        continue;
      }
      if (insideServers &&
          RegExp(r'''^(?:ai-monitor|"ai-monitor"|'ai-monitor')\s*=''').hasMatch(line)) {
        return (connected: true, source: 'manual', problem: null);
      }
    }
    return (connected: false, source: null, problem: null);
  }
  // YAML without external parser: an `ai-monitor:` key indented under top-level `extensions:`.
  var inside = false;
  for (final rawLine in text.split('\n')) {
    final noComment = rawLine.split('#').first.trimRight();
    if (noComment.trim().isEmpty) continue;
    final leadingSpace = rawLine.isNotEmpty && (rawLine[0] == ' ' || rawLine[0] == '\t');
    if (!leadingSpace) {
      inside = noComment == '${spec.key}:';
      continue;
    }
    final trimmed = noComment.trim();
    if (inside &&
        (trimmed == '$connectServerName:' ||
            trimmed == '"$connectServerName":' ||
            trimmed == "'$connectServerName':")) {
      return (connected: true, source: 'manual', problem: null);
    }
  }
  return (connected: false, source: null, problem: null);
}

({bool rule, String? problem}) _ruleState(_AgentSpec spec, _Ctx ctx) {
  if (spec.rule == null) return (rule: false, problem: null);
  final path = ctx.resolve(spec.rule)!;
  try {
    final (text, _) = _safeRead(path, connectMaxBytes, ctx);
    final present = text != null && _findRuleBlock(text, ctx.show(path)) != null;
    return (rule: present, problem: null);
  } on ConnectError catch (e) {
    return (rule: false, problem: e.message);
  }
}

Map<String, Object?> _detectOne(_AgentSpec spec, _Ctx ctx) {
  final state = spec.mode == 'auto' ? _autoState(spec, ctx) : _manualState(spec, ctx);
  final rule = _ruleState(spec, ctx);
  return <String, Object?>{
    'id': spec.id,
    'label': spec.label,
    'mode': spec.mode,
    'installed': _isInstalled(spec, ctx),
    'connected': state.connected,
    'server_source': state.source,
    'rule': rule.rule,
    'config_path': ctx.resolve(spec.config),
    'rule_path': ctx.resolve(spec.rule),
    'problem': state.problem ?? rule.problem,
  };
}

bool _ruleSharedInUse(_AgentSpec spec, _Ctx ctx) {
  if (spec.rule == null) return false;
  final myRule = ctx.resolve(spec.rule);
  for (final other in _agentSpecs) {
    if (other.id == spec.id || other.mode != 'auto' || other.rule == null) continue;
    if (ctx.resolve(other.rule) != myRule) continue;
    final st = _autoState(other, ctx);
    if (st.connected || st.problem != null) return true;
  }
  return false;
}

({
  bool entryChanged,
  bool ruleChanged,
  bool permsChanged,
  String? prevEntryJson,
  ConnectError? error,
  String? warning,
}) _applyAction(
  _AgentSpec spec,
  _Ctx ctx,
  _ConnectData data, {
  bool addEntry = false,
  bool addRule = false,
  bool addPerms = false,
  bool removeEntry = false,
  bool removeRule = false,
  bool removePerms = false,
  bool switchToApp = false,
  Map<String, Object?>? entryOverride,
}) {
  if (spec.mode != 'auto') {
    throw ConnectError(
      '${spec.label} is connected by hand; AI Monitor does not change its files.',
    );
  }
  final hasRule = spec.rule != null;
  final hasPerms = spec.permissionsConfig != null && spec.allowTools.isNotEmpty;
  if (addRule && hasRule) {
    // Check rule file BEFORE touching the MCP entry so a bad rule file stops cleanly.
    final rulePath = ctx.resolve(spec.rule)!;
    final (text, _) = _safeRead(rulePath, connectMaxBytes, ctx);
    if (text != null) _findRuleBlock(text, ctx.show(rulePath));
  }
  var entryChanged = false;
  var ruleChanged = false;
  var permsChanged = false;
  String? prevEntryJson;
  ConnectError? error;
  final warnings = <String>[];

  if (addEntry) {
    final added = _addEntry(
      spec,
      ctx,
      data,
      switchToApp: switchToApp,
      entryOverride: entryOverride,
    );
    entryChanged = added.changed;
    prevEntryJson = added.prevEntryJson;
  } else if (removeEntry) {
    final removed = _removeEntry(spec, ctx, data);
    entryChanged = removed.changed;
    prevEntryJson = removed.prevEntryJson;
  }

  if (addRule && hasRule) {
    try {
      ruleChanged = _addRule(spec, ctx, data);
    } on ConnectError catch (e) {
      if (!entryChanged) rethrow;
      error = e;
    }
  } else if (removeRule && hasRule && !_ruleSharedInUse(spec, ctx)) {
    try {
      ruleChanged = _removeRule(spec, ctx, data);
    } on ConnectError catch (e) {
      warnings.add(
        'The AI Monitor rule block was not removed: ${e.message} You can delete it by hand '
        '(the lines from the AI Monitor start mark to its end mark).',
      );
    }
  }

  if (addPerms && hasPerms) {
    try {
      permsChanged = _addPermissions(spec, ctx, data);
    } on ConnectError catch (e) {
      warnings.add(
        'Tool permissions were not added automatically: ${e.message} '
        '${spec.label} may ask for permission before logging a task.',
      );
    }
  } else if (removePerms && hasPerms) {
    try {
      permsChanged = _removePermissions(spec, ctx, data);
    } on ConnectError catch (e) {
      warnings.add(
        'The AI Monitor tool permissions were not removed: ${e.message}',
      );
    }
  }

  return (
    entryChanged: entryChanged,
    ruleChanged: ruleChanged,
    permsChanged: permsChanged,
    prevEntryJson: prevEntryJson,
    error: error,
    warning: warnings.isEmpty ? null : warnings.join(' '),
  );
}

Map<String, Object?> _finishAction(
  _AgentSpec spec,
  _Ctx ctx,
  _ConnectData data,
  String action,
  ({
    bool entryChanged,
    bool ruleChanged,
    bool permsChanged,
    String? prevEntryJson,
    ConnectError? error,
    String? warning,
  }) res,
) {
  Map<String, Object?>? undoRecord;
  if (res.entryChanged || res.ruleChanged || res.permsChanged) {
    try {
      final rec = <String, Object?>{
        'action': action,
        'agent': spec.id,
        'entry': res.entryChanged,
        'rule': res.ruleChanged,
        if (res.permsChanged) 'perms': true,
        if (res.prevEntryJson != null) 'prev_entry': res.prevEntryJson,
      };
      data.push(rec);
      undoRecord = <String, Object?>{
        'agent': spec.id,
        'label': spec.label,
        'action': action,
        'at': rec['at'],
      };
    } on ConnectError {
      // Change itself succeeded; only Undo will not know about it.
    }
  }
  if (res.error != null) {
    final part = action == 'connect'
        ? 'the rule could not be added'
        : 'the rule could not be removed';
    throw ConnectError(
      '${spec.label}: the server entry was changed, but $part: ${res.error!.message}',
    );
  }
  final detected = _detectOne(spec, ctx);
  if (res.warning != null) detected['warning'] = res.warning;
  if (undoRecord != null) detected['undo'] = undoRecord;
  return detected;
}

// ------------------------------------------------------------------ Public API

/// Built-in agent IDs plus any dynamically discovered Maprisma add-on agent IDs.
List<String> knownAgentIds({
  String? home,
  Map<String, String>? environment,
  int? expectedUid,
}) {
  final ctx = _Ctx(
    home: home,
    environment: environment,
    expectedUid: expectedUid,
  );
  return <String>[
    ...connectAgentIds,
    for (final spec in _discoverDynamicSpecs(ctx)) spec.id,
  ];
}

/// Detect status of all built-in AI agents plus any installed/connected
/// Maprisma add-on agents discovered dynamically (read-only; never modifies files).
List<Map<String, Object?>> detectAgents({
  String? home,
  Map<String, String>? environment,
  int? expectedUid,
  List<String>? serverCommandOverride,
}) {
  final ctx = _Ctx(
    home: home,
    environment: environment,
    expectedUid: expectedUid,
    serverCommandOverride: serverCommandOverride,
  );
  final out = _agentSpecs.map((spec) => _detectOne(spec, ctx)).toList();
  for (final spec in _discoverDynamicSpecs(ctx)) {
    final det = _detectOne(spec, ctx);
    if (det['installed'] == true || det['connected'] == true) {
      out.add(det);
    }
  }
  return out;
}

/// Add our MCP server entry (and marked rule block) for an auto agent.
Map<String, Object?> connectAgent(
  String agentId, {
  bool withRule = true,
  bool switchToApp = false,
  String? home,
  Map<String, String>? environment,
  int? expectedUid,
  List<String>? serverCommandOverride,
  void Function(String path)? beforeReplace,
}) {
  final ctx = _Ctx(
    home: home,
    environment: environment,
    expectedUid: expectedUid,
    serverCommandOverride: serverCommandOverride,
    beforeReplace: beforeReplace,
  );
  final spec = _specFor(agentId, ctx);
  if (spec.mode != 'auto') {
    throw ConnectError(
      '${spec.label} is connected by hand in this version. '
      'Open the guide and follow the steps.',
    );
  }
  if (!_isInstalled(spec, ctx)) {
    throw ConnectError('${spec.label} is not installed on this computer.');
  }
  final data = _ConnectData(ctx);
  final res = _applyAction(
    spec,
    ctx,
    data,
    addEntry: true,
    addRule: withRule,
    addPerms: true,
    switchToApp: switchToApp,
  );
  return _finishAction(spec, ctx, data, 'connect', res);
}

/// Remove our MCP entry (and unshared rule block) for an auto agent.
Map<String, Object?> disconnectAgent(
  String agentId, {
  String? home,
  Map<String, String>? environment,
  int? expectedUid,
  List<String>? serverCommandOverride,
  void Function(String path)? beforeReplace,
}) {
  final ctx = _Ctx(
    home: home,
    environment: environment,
    expectedUid: expectedUid,
    serverCommandOverride: serverCommandOverride,
    beforeReplace: beforeReplace,
  );
  final spec = _specFor(agentId, ctx);
  if (spec.mode != 'auto') {
    throw ConnectError(
      '${spec.label} was connected by hand. To disconnect it, delete the '
      'AI Monitor lines from its files again (see the guide).',
    );
  }
  final data = _ConnectData(ctx);
  final res = _applyAction(
    spec,
    ctx,
    data,
    removeEntry: true,
    removeRule: true,
    removePerms: true,
  );
  return _finishAction(spec, ctx, data, 'disconnect', res);
}

Map<String, Object?>? _decodeEntryOverride(Object? raw) {
  if (raw is! String || raw.isEmpty) return null;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map) return Map<String, Object?>.from(decoded);
  } on Object {
    // Ignore damaged prev_entry payloads and fall back to default undo.
  }
  return null;
}

/// Reverse the last connect/disconnect action; returns `null` when nothing to undo.
///
/// When [expectAgent], [expectAction], or [expectAt] are provided, refuses to undo
/// if the top of the shared undo journal does not match (for example when the
/// Omarchy plugin recorded a newer change in the same journal).
Map<String, Object?>? undoAgentChange({
  String? expectAgent,
  String? expectAction,
  String? expectAt,
  String? home,
  Map<String, String>? environment,
  int? expectedUid,
  List<String>? serverCommandOverride,
  void Function(String path)? beforeReplace,
}) {
  final ctx = _Ctx(
    home: home,
    environment: environment,
    expectedUid: expectedUid,
    serverCommandOverride: serverCommandOverride,
    beforeReplace: beforeReplace,
  );
  final data = _ConnectData(ctx);
  while (data.journal.isNotEmpty) {
    final last = data.journal.last;
    _AgentSpec spec;
    try {
      spec = _specFor(last['agent'], ctx);
    } on ConnectError {
      data.pop();
      continue;
    }
    if (spec.mode != 'auto') {
      data.pop();
      continue;
    }
    final action = last['action'];
    if ((expectAgent != null && last['agent'] != expectAgent) ||
        (expectAction != null && action != expectAction) ||
        (expectAt != null && last['at'] != expectAt)) {
      throw ConnectError(
        'Another tool changed agent settings since then; nothing was undone.',
      );
    }
    final entryFlag = last['entry'] == true;
    final ruleFlag = last['rule'] == true;
    final permsFlag = last['perms'] == true;
    final prevEntry = _decodeEntryOverride(last['prev_entry']);
    late final ({
      bool entryChanged,
      bool ruleChanged,
      bool permsChanged,
      String? prevEntryJson,
      ConnectError? error,
      String? warning,
    }) res;
    if (action == 'connect') {
      if (entryFlag && prevEntry != null) {
        // Restore the replaced plugin or older entry rather than deleting it.
        res = _applyAction(
          spec,
          ctx,
          data,
          addEntry: true,
          entryOverride: prevEntry,
          removeRule: ruleFlag,
          removePerms: permsFlag,
        );
      } else {
        res = _applyAction(
          spec,
          ctx,
          data,
          removeEntry: entryFlag,
          removeRule: ruleFlag,
          removePerms: permsFlag,
        );
      }
    } else if (action == 'disconnect') {
      res = _applyAction(
        spec,
        ctx,
        data,
        addEntry: entryFlag,
        entryOverride: prevEntry,
        addRule: ruleFlag,
        addPerms: permsFlag,
      );
    } else {
      data.pop();
      continue;
    }
    if (res.error != null) {
      throw ConnectError(
        'Undo for ${spec.label} was only partly done: ${res.error!.message}',
      );
    }
    data.pop();
    final detected = _detectOne(spec, ctx);
    detected['undone'] = action;
    if (res.warning != null) detected['warning'] = res.warning;
    return detected;
  }
  return null;
}

/// Plain-language copy guide for manual add-ons or "What Connect changes"
/// preview for auto agents.
Map<String, Object?> agentGuide(
  String agentId, {
  String? home,
  Map<String, String>? environment,
  int? expectedUid,
  List<String>? serverCommandOverride,
}) {
  final ctx = _Ctx(
    home: home,
    environment: environment,
    expectedUid: expectedUid,
    serverCommandOverride: serverCommandOverride,
  );
  final spec = _specFor(agentId, ctx);
  final config = ctx.resolve(spec.config)!;
  final rule = ctx.resolve(spec.rule);
  final cmd = ctx.serverCmd;
  final label = spec.label;

  if (spec.style == 'toml') {
    final argsJson = jsonEncode(cmd.sublist(1));
    final snippet =
        '[${spec.key}.$connectServerName]\n'
        'command = ${jsonEncode(cmd.first)}\n'
        'args = $argsJson\n';
    return {
      'title': 'Connect $label to AI Monitor',
      'steps': [
        'Open the file $config in a text editor. If it does not exist yet, create it. '
            'The folder name starts with a dot, so your file manager may hide it.',
        'Copy the settings below, paste them at the end of the file and save it.',
        if (rule != null)
          'Open the file $rule (create it if it does not exist yet), paste the rule text '
              'at the end and save it.',
        'Close $label and start it again. From now on it writes a short note to AI Monitor '
            'for each task.',
        if (rule != null)
          'To disconnect later, delete the pasted lines from both files again.'
        else
          'To disconnect later, delete the pasted lines from the file again.',
      ],
      'config_snippet': snippet,
      'rule_text': rule != null ? ruleBlockText : '',
    };
  }

  if (spec.style == 'yaml') {
    final argsYaml = cmd.length <= 1
        ? '[]'
        : '[${cmd.sublist(1).map(jsonEncode).join(', ')}]';
    final snippet = spec.key == 'extensions'
        ? 'extensions:\n'
              '  $connectServerName:\n'
              '    enabled: true\n'
              '    type: stdio\n'
              '    name: $connectServerName\n'
              '    cmd: ${jsonEncode(cmd.first)}\n'
              '    args: $argsYaml\n'
              '    envs: {}\n'
              '    timeout: 300\n'
        : '${spec.key}:\n'
              '  $connectServerName:\n'
              '    command: ${jsonEncode(cmd.first)}\n'
              '    args: $argsYaml\n';
    return {
      'title': 'Connect $label to AI Monitor',
      'steps': [
        'Open the file $config in a text editor. If it does not exist yet, create it. '
            'The folder name starts with a dot, so your file manager may hide it.',
        'If the file already has a line that says ${spec.key}:, paste the settings below '
            'without their first line, directly under that line. Otherwise paste all of them '
            'at the end of the file.',
        'Keep the spaces at the start of each line exactly as they are, then save the file.',
        if (rule != null)
          'Open the file $rule (create it if it does not exist yet), paste the rule text '
              'at the end and save it.',
        'Close $label and start it again. From now on it writes a short note to AI Monitor '
            'for each task.',
        if (rule != null)
          'To disconnect later, delete the pasted lines from both files again.'
        else
          'To disconnect later, delete the pasted lines from the file again.',
      ],
      'config_snippet': snippet,
      'rule_text': rule != null ? ruleBlockText : '',
    };
  }

  if (spec.style == 'json-manual') {
    Map<String, Object?> nested = {
      connectServerName: _buildEntry('plain', cmd),
    };
    for (final seg in spec.key.split('.').reversed) {
      if (seg.isEmpty) continue;
      nested = {seg: nested};
    }
    final snippet = '${const JsonEncoder.withIndent('  ').convert(nested)}\n';
    return {
      'title': 'Connect $label to AI Monitor',
      'steps': [
        'Open the file $config in a text editor and add the "$connectServerName" entry under "${spec.key}".',
        'Close $label and start it again. From now on it writes a short note to AI Monitor for each task.',
        'To disconnect later, remove the "$connectServerName" entry again.',
      ],
      'config_snippet': snippet,
      'rule_text': '',
    };
  }

  final snippet =
      '${const JsonEncoder.withIndent('  ').convert({spec.key: {connectServerName: _buildEntry(spec.style, cmd)}})}\n';
  final where =
      'Connect adds an entry named "$connectServerName" to the "${spec.key}" section of $config';
  if (rule == null) {
    return {
      'title': 'What Connect changes for $label',
      'steps': [
        '$where, and Disconnect removes it again; no rule file is needed because '
            'AI Monitor tells $label what to do when it starts.',
      ],
      'config_snippet': snippet,
      'rule_text': '',
    };
  }
  final shared = _agentSpecs
      .where((a) => a.id != spec.id && a.rule != null && ctx.resolve(a.rule) == rule)
      .map((a) => a.label)
      .toList();
  final also = shared.isNotEmpty ? ' (a file that ${shared.first} reads too)' : '';
  final permsPath = ctx.resolve(spec.permissionsConfig);
  final step = permsPath != null && spec.allowTools.isNotEmpty
      ? '$where, allows the four write-only AI Monitor tools in $permsPath so $label '
            'can log work without prompting each time, and adds a short AI Monitor rule '
            'block to $rule$also. Disconnect removes all three again without touching '
            'anything else in these files.'
      : '$where and a short AI Monitor rule block to $rule$also, and Disconnect '
            'removes both again without touching anything else in these files.';
  return {
    'title': 'What Connect changes for $label',
    'steps': [step],
    'config_snippet': snippet,
    'rule_text': ruleBlockText,
  };
}
