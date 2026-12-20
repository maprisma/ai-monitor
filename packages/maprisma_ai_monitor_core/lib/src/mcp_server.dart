/// AI Monitor MCP server: newline-delimited JSON-RPC 2.0 over stdin/stdout.
///
/// Direct behavioral port of `omarchy-ai-monitor/scripts/mcp_server.py` using
/// the exact same wire protocol, tool/resource/prompt schemas, write-only
/// default, per-request `agents_read_history` opt-in, fixed refusal texts,
/// strict owner isolation, and streaming line/payload limits.
///
/// `stdout` carries JSON-RPC protocol messages only. Sanitized diagnostics go
/// to `stderr`, one line each.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'config.dart';
import 'paths.dart';
import 'proc.dart';
import 'store.dart';

const String mcpServerName = 'ai-monitor';
const String mcpServerTitle = 'AI Monitor';
const String mcpServerVersion = '0.2.0';

const List<String> mcpProtocolVersions = <String>[
  '2025-06-18',
  '2025-03-26',
  '2024-11-05',
];
const String mcpLatestProtocol = '2025-06-18';

const int mcpMaxLineBytes = 512 * 1024;
const int mcpMaxBatch = 32;
const int mcpMaxTextChars = 64 * 1024;
const int mcpMaxStructuredBytes = 256 * 1024;
const int mcpMaxLogText = 200;
const int mcpRecentLimit = 20;

const int jsonRpcParseError = -32700;
const int jsonRpcInvalidRequest = -32600;
const int jsonRpcMethodNotFound = -32601;
const int jsonRpcInvalidParams = -32602;
const int jsonRpcInternalError = -32603;
const int mcpResourceNotFound = -32002;

const String mcpInstructions =
    "AI Monitor logs the user's AI work: writing, research, checks, planning, learning, "
    'office, home, coding. Always call work_start at the start of every task (only skip '
    'trivial one-line greetings; if tools are deferred or lazy-loaded, load ai-monitor '
    "first) with a short plain title and a 1-2 word topic (e.g. 'Newsletter', 'Holiday "
    "trip', 'Website'). Use work_update for notable steps or to pause. When done, call "
    "work_finish with a 1-3 sentence plain summary in the user's language: what was done "
    'and why it helps. Never include code, file paths, secrets, prompts or private '
    'details. For a brief completed task, call work_log once instead.';

/// Fixed refusal returned with zero data when `agents_read_history` is off.
const String mcpReadRefusal =
    'Reading the history is switched off in AI Monitor '
    '(Settings \u2192 Assistants may read the history).';

/// Non-error reply returned when a topic is switched off in Settings → Topics.
const String mcpNotRecordedText =
    'Not recorded: the user switched this topic off. Carry on with the task; '
    'no need to log it.';

const Set<String> mcpReadTools = <String>{'work_list', 'work_report'};
const Set<String> mcpReadPrompts = <String>{'work_digest'};
const Set<String> _privateWorkKeys = <String>{'billing', 'billing_plan'};
const Set<String> _crossAssistantGitKeys = <String>{
  'repo_name',
  'repo_branch',
  'git_base_sha',
  'git_head_sha',
  'github_url',
};

final RegExp _controlRe = RegExp('[\x00-\x1f\x7f-\x9f\u2028\u2029]');
final RegExp _digits1To3Re = RegExp(r'^[0-9]{1,3}$');
final RegExp _safeIdRe = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

// ------------------------------------------------------------------ Field specs

enum _FieldKind { str, intVal, numVal, enumVal, strList }

final class _FieldSpec {
  const _FieldSpec.str(this.max, this.desc)
    : kind = _FieldKind.str,
      min = 0,
      values = const [],
      maxItems = 0,
      itemMax = 0;

  const _FieldSpec.intVal(this.min, this.max, this.desc)
    : kind = _FieldKind.intVal,
      values = const [],
      maxItems = 0,
      itemMax = 0;

  const _FieldSpec.numVal(this.min, this.max, this.desc)
    : kind = _FieldKind.numVal,
      values = const [],
      maxItems = 0,
      itemMax = 0;

  const _FieldSpec.enumVal(this.values, this.desc)
    : kind = _FieldKind.enumVal,
      min = 0,
      max = 0,
      maxItems = 0,
      itemMax = 0;

  const _FieldSpec.strList(this.maxItems, this.itemMax, this.desc)
    : kind = _FieldKind.strList,
      min = 0,
      max = 0,
      values = const [];

  final _FieldKind kind;
  final num min;
  final num max;
  final List<String> values;
  final int maxItems;
  final int itemMax;
  final String desc;

  Map<String, Object?> toJsonSchema() {
    final Map<String, Object?> out;
    switch (kind) {
      case _FieldKind.str:
        out = {'type': 'string', 'maxLength': max.toInt()};
      case _FieldKind.intVal:
        out = {'type': 'integer', 'minimum': min.toInt(), 'maximum': max.toInt()};
      case _FieldKind.numVal:
        out = {'type': 'number', 'minimum': min, 'maximum': max};
      case _FieldKind.enumVal:
        out = {'type': 'string', 'enum': List<String>.from(values)};
      case _FieldKind.strList:
        out = {
          'type': 'array',
          'maxItems': maxItems,
          'items': {'type': 'string', 'maxLength': itemMax},
        };
    }
    out['description'] = desc;
    return out;
  }
}

final class _ToolSpec {
  const _ToolSpec({
    required this.name,
    required this.title,
    required this.description,
    required this.fields,
    required this.required,
    required this.readOnly,
  });

  final String name;
  final String title;
  final String description;
  final Map<String, _FieldSpec> fields;
  final List<String> required;
  final bool readOnly;
}

const int _mcpMaxTokens = 1000000000000; // 10^12
const _workIdSpec = _FieldSpec.str(
  64,
  'Id returned by work_start. Optional when exactly one work of yours is open.',
);
const _inTokSpec = _FieldSpec.intVal(0, _mcpMaxTokens, 'Input tokens used so far, if known.');
const _outTokSpec = _FieldSpec.intVal(0, _mcpMaxTokens, 'Output tokens used so far, if known.');
const _cacheReadTokSpec = _FieldSpec.intVal(
  0,
  _mcpMaxTokens,
  'Cache-read input tokens, if known.',
);
const _cacheWriteTokSpec = _FieldSpec.intVal(
  0,
  _mcpMaxTokens,
  'Cache-write input tokens, if known.',
);
const _reasoningTokSpec = _FieldSpec.intVal(0, _mcpMaxTokens, 'Reasoning or thinking tokens, if known.');
const _costSpec = _FieldSpec.numVal(0, 1000000, 'Estimated cost in US dollars, if known.');
const _outcomeSpec = _FieldSpec.enumVal(
  ['done', 'partial', 'cancelled'],
  'How it ended (default done).',
);
const _topicSpec = _FieldSpec.str(
  60,
  "Short project or category name, e.g. 'Website' or 'Taxes 2026'.",
);
const _agentSpec = _FieldSpec.str(
  80,
  "Agent name; defaults to the connected client's name.",
);
const _modelSpec = _FieldSpec.str(80, 'Model name, if known.');
const _tagsSpec = _FieldSpec.strList(12, 40, 'Short keywords.');
const _highlightsSpec = _FieldSpec.strList(
  12,
  200,
  '1-5 short plain-language bullets of what was achieved.',
);
const _daysSpec = _FieldSpec.intVal(1, 365, 'How many days back (default 7).');
const _groupSpec = _FieldSpec.str(
  32,
  "Only work in this topic group (its id, e.g. 'coding', 'mail' or 'uncategorised').",
);
const _repoNameSpec = _FieldSpec.str(
  120,
  "Optional repository or project name (Developer mode), e.g. 'maprisma-ai-monitor'.",
);
const _repoBranchSpec = _FieldSpec.str(
  120,
  "Optional git branch name (Developer mode), e.g. 'main'.",
);
const _gitShaSpec = _FieldSpec.str(
  40,
  'Optional git commit SHA (7-40 hex chars, Developer mode).',
);
const _githubUrlSpec = _FieldSpec.str(
  300,
  'Optional https:// GitHub, GitLab, or Codeberg URL (Developer mode).',
);

final List<_ToolSpec> _tools = List<_ToolSpec>.unmodifiable([
  const _ToolSpec(
    name: 'work_start',
    title: 'Start a work entry',
    description:
        'Start logging a real task of any kind (writing, research, planning, '
        'coding, ...). Give a short plain title anyone understands. Returns the work id.',
    fields: {
      'title': _FieldSpec.str(160, 'What you are going to do, in plain words.'),
      'topic': _topicSpec,
      'description': _FieldSpec.str(500, 'A bit more context in plain words (optional).'),
      'agent': _agentSpec,
      'model': _modelSpec,
      'language': _FieldSpec.str(16, "Language of the texts, e.g. 'en' or 'de'."),
      'tags': _tagsSpec,
      'repo_name': _repoNameSpec,
      'repo_branch': _repoBranchSpec,
      'git_base_sha': _gitShaSpec,
      'git_head_sha': _gitShaSpec,
      'github_url': _githubUrlSpec,
    },
    required: ['title'],
    readOnly: false,
  ),
  const _ToolSpec(
    name: 'work_update',
    title: 'Update a work entry',
    description:
        'Add a milestone note or highlights, pause or resume, rename, '
        'or report token usage for an open work.',
    fields: {
      'work_id': _workIdSpec,
      'title': _FieldSpec.str(160, 'New title.'),
      'topic': _topicSpec,
      'status': _FieldSpec.enumVal(['active', 'paused'], 'Pause or resume the work.'),
      'note': _FieldSpec.str(240, 'A short milestone note in plain words.'),
      'add_highlights': _highlightsSpec,
      'add_tags': _tagsSpec,
      'input_tokens': _inTokSpec,
      'output_tokens': _outTokSpec,
      'cache_read_tokens': _cacheReadTokSpec,
      'cache_write_tokens': _cacheWriteTokSpec,
      'reasoning_tokens': _reasoningTokSpec,
      'cost_usd': _costSpec,
    },
    required: [],
    readOnly: false,
  ),
  const _ToolSpec(
    name: 'work_finish',
    title: 'Finish a work entry',
    description:
        'Close an open work with a 1-3 sentence summary anyone '
        'understands. No code, no secrets, no prompts.',
    fields: {
      'work_id': _workIdSpec,
      'summary': _FieldSpec.str(2000, 'What was accomplished, in 1-3 plain sentences.'),
      'highlights': _highlightsSpec,
      'outcome': _outcomeSpec,
      'duration_minutes': _FieldSpec.intVal(
        0,
        10080,
        'Override the measured duration (minutes).',
      ),
      'input_tokens': _inTokSpec,
      'output_tokens': _outTokSpec,
      'cache_read_tokens': _cacheReadTokSpec,
      'cache_write_tokens': _cacheWriteTokSpec,
      'reasoning_tokens': _reasoningTokSpec,
      'cost_usd': _costSpec,
      'repo_name': _repoNameSpec,
      'repo_branch': _repoBranchSpec,
      'git_base_sha': _gitShaSpec,
      'git_head_sha': _gitShaSpec,
      'github_url': _githubUrlSpec,
    },
    required: ['summary'],
    readOnly: false,
  ),
  const _ToolSpec(
    name: 'work_log',
    title: 'Log a finished task',
    description:
        'Log a small task that is already done, in one call '
        '(title + plain-language summary).',
    fields: {
      'title': _FieldSpec.str(160, 'What was done, in plain words.'),
      'summary': _FieldSpec.str(2000, 'What was accomplished, in 1-3 plain sentences.'),
      'topic': _topicSpec,
      'highlights': _highlightsSpec,
      'outcome': _outcomeSpec,
      'agent': _agentSpec,
      'model': _modelSpec,
      'started_at': _FieldSpec.str(
        40,
        'When it started, ISO-8601 (default: now minus the duration).',
      ),
      'duration_minutes': _FieldSpec.intVal(
        0,
        10080,
        'How long it took in minutes (default 5).',
      ),
      'tags': _tagsSpec,
      'input_tokens': _inTokSpec,
      'output_tokens': _outTokSpec,
      'cache_read_tokens': _cacheReadTokSpec,
      'cache_write_tokens': _cacheWriteTokSpec,
      'reasoning_tokens': _reasoningTokSpec,
      'cost_usd': _costSpec,
      'repo_name': _repoNameSpec,
      'repo_branch': _repoBranchSpec,
      'git_base_sha': _gitShaSpec,
      'git_head_sha': _gitShaSpec,
      'github_url': _githubUrlSpec,
    },
    required: ['title', 'summary'],
    readOnly: false,
  ),
  const _ToolSpec(
    name: 'work_list',
    title: 'List logged work',
    description:
        'Browse or search the work log. Returns a readable list plus the '
        'data as structured content.',
    fields: {
      'days': _daysSpec,
      'topic': _topicSpec,
      'agent': _FieldSpec.str(80, 'Only work by this agent.'),
      'group': _groupSpec,
      'status': _FieldSpec.enumVal(
        ['active', 'paused', 'done', 'all'],
        'Filter by status (default all).',
      ),
      'query': _FieldSpec.str(120, 'Search words in titles and summaries.'),
      'limit': _FieldSpec.intVal(1, 100, 'Maximum entries (default 20).'),
    },
    required: [],
    readOnly: true,
  ),
  const _ToolSpec(
    name: 'work_report',
    title: 'Work report',
    description:
        'A readable summary of the work log with time per day, topic, '
        'agent or topic group. Returns Markdown text plus the data as structured content.',
    fields: {
      'days': _daysSpec,
      'group_by': _FieldSpec.enumVal(
        ['day', 'topic', 'agent', 'group'],
        'How to group (default day).',
      ),
      'topic': _topicSpec,
      'agent': _FieldSpec.str(80, 'Only work by this agent.'),
      'group': _groupSpec,
      'format': _FieldSpec.enumVal(
        ['markdown', 'json'],
        'Text format of the reply (default markdown).',
      ),
    },
    required: [],
    readOnly: true,
  ),
]);

final Map<String, _ToolSpec> _toolsByName = {
  for (final t in _tools) t.name: t,
};

/// Build MCP tool definitions; read tools are included only when [readHistory] is true.
List<Map<String, Object?>> mcpToolDefinitions({bool readHistory = false}) {
  final defs = <Map<String, Object?>>[];
  for (final tool in _tools) {
    if (mcpReadTools.contains(tool.name) && !readHistory) continue;
    final schema = <String, Object?>{
      'type': 'object',
      'properties': {
        for (final entry in tool.fields.entries)
          entry.key: entry.value.toJsonSchema(),
      },
      'additionalProperties': false,
    };
    if (tool.required.isNotEmpty) {
      schema['required'] = List<String>.from(tool.required);
    }
    defs.add({
      'name': tool.name,
      'title': tool.title,
      'description': tool.description,
      'inputSchema': schema,
      'annotations': {
        'title': tool.title,
        'readOnlyHint': tool.readOnly,
        'destructiveHint': false,
        'idempotentHint': tool.readOnly,
        'openWorldHint': false,
      },
    });
  }
  return defs;
}

const List<Map<String, Object?>> mcpResources = <Map<String, Object?>>[
  {
    'uri': 'aimonitor://active',
    'name': 'active',
    'title': 'Open work',
    'description': 'Work entries that are open (active or paused), with the time so far.',
    'mimeType': 'application/json',
  },
  {
    'uri': 'aimonitor://recent',
    'name': 'recent',
    'title': 'Recently finished work',
    'description': 'The last $mcpRecentLimit finished work entries with their summaries.',
    'mimeType': 'application/json',
  },
];

const List<Map<String, Object?>> mcpPrompts = <Map<String, Object?>>[
  {
    'name': 'finish_and_summarize',
    'title': 'Finish and summarize',
    'description':
        'Write a friendly plain-language summary of the current work and '
        'close it with work_finish.',
    'arguments': [
      {
        'name': 'work_id',
        'description': 'Work to close (optional if only one is open).',
        'required': false,
      },
    ],
  },
  {
    'name': 'work_digest',
    'title': 'Work digest',
    'description': 'Turn the work report of the last days into an easy-to-read recap.',
    'arguments': [
      {
        'name': 'days',
        'description': 'How many days back (default 7).',
        'required': false,
      },
    ],
  },
];

// ------------------------------------------------------------------ Helpers

class _ArgumentError implements Exception {
  _ArgumentError(this.message);
  final String message;

  @override
  String toString() => message;
}

class _ProtocolError implements Exception {
  _ProtocolError(this.code, this.message);
  final int code;
  final String message;
}

String _cleanControl(Object? raw, int limit) {
  final cleaned = raw.toString().replaceAll(_controlRe, ' ').trim();
  return cleaned.length > limit ? cleaned.substring(0, limit) : cleaned;
}

String _formatDuration(Object? rawSeconds) {
  final seconds = rawSeconds is num ? rawSeconds.toInt() : 0;
  final minutes = seconds ~/ 60;
  if (minutes < 1) return 'under 1 min';
  if (minutes < 60) return '$minutes min';
  final h = minutes ~/ 60;
  final m = (minutes % 60).toString().padLeft(2, '0');
  return '$h h $m min';
}

String _capText(String text) {
  if (text.length <= mcpMaxTextChars) return text;
  return '${text.substring(0, mcpMaxTextChars)}\n... (output shortened; narrow the filters)';
}

int _jsonByteLength(Object? value) => utf8.encode(jsonEncode(value)).length;

Map<String, Object?> _capStructured(Map<String, Object?> value) {
  if (_jsonByteLength(value) <= mcpMaxStructuredBytes) return value;
  final copy = Map<String, Object?>.from(value);
  for (final key in const ['items', 'works', 'groups']) {
    final raw = copy[key];
    if (raw is! List) continue;
    var items = List<Object?>.from(raw);
    while (items.isNotEmpty && _jsonByteLength(copy) > mcpMaxStructuredBytes) {
      items = items.sublist(0, items.length ~/ 2);
      copy[key] = items;
      copy['truncated'] = true;
    }
    if (_jsonByteLength(copy) <= mcpMaxStructuredBytes) return copy;
  }
  return <String, Object?>{
    'truncated': true,
    'note': 'Result too large; narrow the filters.',
  };
}

bool _isValidRequestId(Object? value) {
  if (value is String) return value.length <= 256;
  if (value is int) return value.abs() < 1000000000000000000;
  if (value is double) return value.isFinite && value.abs() < 1e18;
  return false;
}

Map<String, Object?> _validateArguments(_ToolSpec tool, Map<String, Object?> args) {
  final unknown = args.keys.where((k) => !tool.fields.containsKey(k)).toList()
    ..sort();
  if (unknown.isNotEmpty) {
    final shown = unknown.take(5).map((k) => _cleanControl(k, 40)).join(', ');
    throw _ArgumentError(
      'Unknown argument(s): $shown. Allowed: ${tool.fields.keys.join(', ')}.',
    );
  }
  final out = <String, Object?>{};
  for (final entry in tool.fields.entries) {
    final name = entry.key;
    final spec = entry.value;
    if (!args.containsKey(name) || args[name] == null) {
      if (tool.required.contains(name)) {
        throw _ArgumentError("'$name' is required.");
      }
      continue;
    }
    final checked = _checkValue(name, spec, args[name]);
    if (tool.required.contains(name) &&
        spec.kind == _FieldKind.str &&
        (checked as String).trim().isEmpty) {
      throw _ArgumentError("'$name' must not be empty.");
    }
    out[name] = checked;
  }
  return out;
}

Object _checkValue(String name, _FieldSpec spec, Object? value) {
  switch (spec.kind) {
    case _FieldKind.str:
      if (value is! String) throw _ArgumentError("'$name' must be a string.");
      if (value.runes.length > spec.max.toInt()) {
        throw _ArgumentError(
          "'$name' is longer than ${spec.max.toInt()} characters; please shorten it.",
        );
      }
      return value;
    case _FieldKind.enumVal:
      if (value is! String) throw _ArgumentError("'$name' must be a string.");
      if (!spec.values.contains(value)) {
        throw _ArgumentError("'$name' must be one of: ${spec.values.join(', ')}.");
      }
      return value;
    case _FieldKind.intVal:
      if (value is bool || value is! num) {
        throw _ArgumentError("'$name' must be a whole number.");
      }
      int intVal;
      if (value is double) {
        if (!value.isFinite || value.truncateToDouble() != value) {
          throw _ArgumentError("'$name' must be a whole number.");
        }
        intVal = value.toInt();
      } else {
        intVal = value as int;
      }
      if (intVal < spec.min.toInt() || intVal > spec.max.toInt()) {
        throw _ArgumentError(
          "'$name' must be between ${spec.min.toInt()} and ${spec.max.toInt()}.",
        );
      }
      return intVal;
    case _FieldKind.numVal:
      if (value is bool || value is! num) {
        throw _ArgumentError("'$name' must be a number.");
      }
      final d = value.toDouble();
      if (!d.isFinite) throw _ArgumentError("'$name' must be a number.");
      if (d < spec.min || d > spec.max) {
        throw _ArgumentError("'$name' must be between ${spec.min} and ${spec.max}.");
      }
      return d;
    case _FieldKind.strList:
      if (value is! List || !value.every((item) => item is String)) {
        throw _ArgumentError("'$name' must be a list of strings.");
      }
      if (value.length > spec.maxItems) {
        throw _ArgumentError("'$name' has more than ${spec.maxItems} entries.");
      }
      for (final item in value.cast<String>()) {
        if (item.runes.length > spec.itemMax) {
          throw _ArgumentError(
            "Each entry of '$name' must be at most ${spec.itemMax} characters.",
          );
        }
      }
      return List<String>.from(value.cast<String>());
  }
}

Map<String, Object?> _ownWork(Map<String, Object?> work) => {
  for (final e in work.entries)
    if (!_privateWorkKeys.contains(e.key)) e.key: e.value,
};

/// Strip optional Git/GitHub repository metadata from cross-assistant read
/// responses (`work_list`, `aimonitor://active`, `aimonitor://recent`).
Map<String, Object?> _crossAssistantWork(Map<String, Object?> work) => {
  for (final e in work.entries)
    if (!_crossAssistantGitKeys.contains(e.key)) e.key: e.value,
};

Map<String, Object?> _jsonRpcError(Object? id, int code, String message) => {
  'jsonrpc': '2.0',
  'id': id,
  'error': {'code': code, 'message': message},
};

Map<String, Object?> _toolOk(String text, Map<String, Object?>? structured) {
  final out = <String, Object?>{
    'content': [
      {'type': 'text', 'text': _capText(text)},
    ],
    'isError': false,
  };
  if (structured != null) {
    out['structuredContent'] = _capStructured(structured);
  }
  return out;
}

Map<String, Object?> _toolError(String message) => {
  'content': [
    {'type': 'text', 'text': 'Error: $message'},
  ],
  'isError': true,
};

String _formatWorkList(List<Map<String, Object?>> works, int days) {
  if (works.isEmpty) return 'No work logged in the last $days days.';
  final noun = works.length == 1 ? 'entry' : 'entries';
  final lines = <String>['${works.length} work $noun (last $days days):'];
  for (final work in works) {
    var status = (work['status'] ?? '?').toString();
    final outcome = work['outcome'];
    if (status == 'done' && outcome != null && outcome != 'done') {
      status = outcome.toString();
    }
    final bits = <String>[
      if (work['topic'] != null && work['topic'].toString().isNotEmpty)
        work['topic'].toString(),
      if (work['agent'] != null && work['agent'].toString().isNotEmpty)
        work['agent'].toString(),
      _formatDuration(work['active_seconds']),
    ];
    final startedRaw = (work['started_at'] ?? '').toString();
    final started = (startedRaw.length >= 16 ? startedRaw.substring(0, 16) : startedRaw)
        .replaceAll('T', ' ');
    lines.add(
      '- [$status] ${work['title']} (${bits.join(' \u00b7 ')}; $started; ${work['id']})',
    );
    final summary = work['summary'];
    if (summary is String && summary.trim().isNotEmpty) {
      final firstLine = summary.trim().split('\n').first;
      if (firstLine.isNotEmpty) {
        lines.add(
          '  ${firstLine.length > 300 ? firstLine.substring(0, 300) : firstLine}',
        );
      }
    }
  }
  return lines.join('\n');
}

// ------------------------------------------------------------------ Server

/// One stdio MCP connection backed by [Store].
class McpServer {
  McpServer({
    Store Function(String? dataDir)? storeFactory,
    bool Function()? historyAllowed,
    String? dataDir,
    int? ownerPid,
    int? ownerStarttime,
    bool useOwnStarttime = true,
    void Function(String line)? logSink,
  }) : _storeFactory =
           storeFactory ?? ((dir) => openStore(dataDir: dir)),
       _historyAllowed = historyAllowed,
       _dataDir = dataDir,
       ownerPid = ownerPid ?? pid,
       ownerStarttime =
           ownerStarttime ?? (useOwnStarttime ? ownStarttime() : null),
       _logSink = logSink ?? _defaultStderrLog;

  final Store Function(String? dataDir) _storeFactory;
  final bool Function()? _historyAllowed;
  final String? _dataDir;
  final int ownerPid;
  final int? ownerStarttime;
  final void Function(String line) _logSink;

  Store? store;
  String? storeProblem;
  String? clientName;
  String? clientVersion;
  String? protocolVersion;

  static void _defaultStderrLog(String line) {
    try {
      stderr.writeln(line);
    } on Object {
      // Ignore closed stderr.
    }
  }

  void _logError(String message) {
    _logSink('ai-monitor-mcp: ${_cleanControl(message, mcpMaxLogText)}');
  }

  /// True ONLY when the opt-in reader returns `true`; missing or throwing = `false`.
  bool readHistoryAllowed() {
    final fn = _historyAllowed;
    if (fn == null) return false;
    try {
      return fn() == true;
    } on Object catch (e) {
      _logError('reading the history setting failed: ${e.runtimeType}');
      return false;
    }
  }

  String? get clientLabel {
    if (clientName == null || clientName!.isEmpty) return null;
    if (clientVersion != null && clientVersion!.isNotEmpty) {
      return '$clientName/$clientVersion';
    }
    return clientName;
  }

  // ---- lifecycle

  void startup() {
    try {
      store = _storeFactory(_dataDir);
    } on Object catch (e) {
      storeProblem = _cleanControl(e, 500);
      if (storeProblem!.isEmpty) storeProblem = '${e.runtimeType}';
      _logError('storage unavailable: $storeProblem');
      return;
    }
    try {
      store!.autoCloseOrphans();
    } on Object catch (e) {
      _logError('auto_close_orphans failed: ${e.runtimeType}: $e');
    }
    try {
      store!.prune();
    } on Object catch (e) {
      _logError('prune failed: ${e.runtimeType}: $e');
    }
  }

  void shutdown() {
    final s = store;
    if (s == null) return;
    store = null;
    try {
      s.autoCloseOwned(ownerPid, ownerStarttime);
    } on Object catch (e) {
      _logError('auto_close_owned failed: ${e.runtimeType}: $e');
    }
    try {
      s.close();
    } on Object catch (e) {
      _logError('close failed: ${e.runtimeType}: $e');
    }
  }

  /// Read newline-delimited JSON-RPC messages from [input] until EOF and write
  /// responses via [writeBytes]. Always calls [shutdown] on EOF or broken pipe.
  Future<int> serve(
    Stream<List<int>> input,
    void Function(List<int> bytes) writeBytes,
  ) async {
    startup();
    final buf = BytesBuilder(copy: false);
    var discarding = false;

    void emit(Object payload) {
      String encoded;
      try {
        encoded = jsonEncode(payload);
      } on Object catch (e) {
        _logError('could not encode response: ${e.runtimeType}');
        final msgId = payload is Map ? payload['id'] : null;
        encoded = jsonEncode(
          _jsonRpcError(
            _isValidRequestId(msgId) ? msgId : null,
            jsonRpcInternalError,
            'Internal error',
          ),
        );
      }
      writeBytes(utf8.encode('$encoded\n'));
    }

    Map<String, Object?> tooLongError() => _jsonRpcError(
      null,
      jsonRpcParseError,
      'Parse error: message longer than $mcpMaxLineBytes bytes',
    );

    void handleLineBytes(List<int> rawBytes) {
      String line;
      try {
        line = utf8.decode(rawBytes, allowMalformed: false).trim();
      } on FormatException {
        emit(_jsonRpcError(null, jsonRpcParseError, 'Parse error: invalid JSON'));
        return;
      }
      if (line.isEmpty) return;
      Object? decoded;
      try {
        decoded = jsonDecode(line);
      } on Object {
        emit(_jsonRpcError(null, jsonRpcParseError, 'Parse error: invalid JSON'));
        return;
      }
      Object? response;
      try {
        response = handlePayload(decoded);
      } on Object catch (e) {
        _logError('internal error: ${e.runtimeType}: $e');
        final msgId = decoded is Map ? decoded['id'] : null;
        response = _jsonRpcError(
          _isValidRequestId(msgId) ? msgId : null,
          jsonRpcInternalError,
          'Internal error',
        );
      }
      if (response != null) emit(response);
    }

    try {
      await for (final chunk in input) {
        if (chunk.isEmpty) continue;
        var start = 0;
        while (true) {
          final nl = chunk.indexOf(0x0A, start);
          final end = nl < 0 ? chunk.length : nl;
          final partLen = end - start;
          if (!discarding) {
            if (buf.length + partLen > mcpMaxLineBytes) {
              discarding = true;
              buf.clear();
            } else if (partLen > 0) {
              buf.add(
                start == 0 && end == chunk.length
                    ? chunk
                    : chunk.sublist(start, end),
              );
            }
          }
          if (nl < 0) break;
          if (discarding) {
            emit(tooLongError());
            discarding = false;
          } else {
            handleLineBytes(buf.takeBytes());
          }
          buf.clear();
          start = nl + 1;
        }
      }
      if (discarding) {
        emit(tooLongError());
      } else if (buf.isNotEmpty) {
        handleLineBytes(buf.takeBytes());
      }
    } on SocketException {
      // Broken pipe: shut down cleanly.
    } on FileSystemException {
      // Broken pipe: shut down cleanly.
    } on StdoutException {
      // Broken pipe: shut down cleanly.
    } finally {
      shutdown();
    }
    return 0;
  }

  // ---- dispatch

  /// Handle one decoded JSON-RPC message or batch; returns response object or `null`.
  Object? handlePayload(Object? decoded) {
    if (decoded is List) {
      if (decoded.isEmpty) {
        return _jsonRpcError(
          null,
          jsonRpcInvalidRequest,
          'Invalid Request: empty batch',
        );
      }
      if (decoded.length > mcpMaxBatch) {
        return _jsonRpcError(
          null,
          jsonRpcInvalidRequest,
          'Invalid Request: batch larger than $mcpMaxBatch entries',
        );
      }
      final responses = <Map<String, Object?>>[];
      for (final item in decoded) {
        final res = _safeMessage(item);
        if (res != null) responses.add(res);
      }
      return responses.isEmpty ? null : responses;
    }
    return _safeMessage(decoded);
  }

  Map<String, Object?>? _safeMessage(Object? msg) {
    try {
      return handleMessage(msg);
    } on Object catch (e) {
      _logError('internal error: ${e.runtimeType}: $e');
      if (msg is Map && msg.containsKey('id') && _isValidRequestId(msg['id'])) {
        return _jsonRpcError(msg['id'], jsonRpcInternalError, 'Internal error');
      }
      return null;
    }
  }

  Map<String, Object?>? handleMessage(Object? msg) {
    if (msg is! Map) {
      return _jsonRpcError(
        null,
        jsonRpcInvalidRequest,
        'Invalid Request: expected an object',
      );
    }
    final hasId = msg.containsKey('id');
    final msgId = msg['id'];
    final method = msg['method'];
    if (method == null &&
        hasId &&
        (msg.containsKey('result') || msg.containsKey('error'))) {
      return null; // Client response to a server request (we never send any).
    }
    final replyId = (hasId && _isValidRequestId(msgId)) ? msgId : null;
    if (msg['jsonrpc'] != '2.0') {
      return _jsonRpcError(
        replyId,
        jsonRpcInvalidRequest,
        'Invalid Request: jsonrpc must be "2.0"',
      );
    }
    if (hasId && !_isValidRequestId(msgId)) {
      return _jsonRpcError(
        null,
        jsonRpcInvalidRequest,
        'Invalid Request: id must be a string or a number',
      );
    }
    if (method is! String || method.isEmpty) {
      return _jsonRpcError(
        replyId,
        jsonRpcInvalidRequest,
        'Invalid Request: missing method',
      );
    }
    final rawParams = msg['params'];
    final Map<String, Object?> params;
    if (rawParams == null) {
      params = const <String, Object?>{};
    } else if (rawParams is Map) {
      params = Map<String, Object?>.from(rawParams);
    } else {
      if (!hasId) return null;
      return _jsonRpcError(
        msgId,
        jsonRpcInvalidParams,
        'Invalid params: params must be an object',
      );
    }

    if (!hasId) {
      // Notifications receive no reply.
      return null;
    }

    try {
      final result = _dispatch(method, params);
      return {'jsonrpc': '2.0', 'id': msgId, 'result': result};
    } on _ProtocolError catch (e) {
      return _jsonRpcError(msgId, e.code, e.message);
    }
  }

  Map<String, Object?> _dispatch(String method, Map<String, Object?> params) {
    switch (method) {
      case 'initialize':
        return _initialize(params);
      case 'ping':
        return <String, Object?>{};
      case 'tools/list':
        return {'tools': mcpToolDefinitions(readHistory: readHistoryAllowed())};
      case 'tools/call':
        return _toolsCall(params);
      case 'resources/list':
        if (!readHistoryAllowed()) return {'resources': <Object?>[]};
        return {
          'resources': mcpResources.map((r) => Map<String, Object?>.from(r)).toList(),
        };
      case 'resources/read':
        return _resourcesRead(params);
      case 'prompts/list':
        final allowed = readHistoryAllowed();
        return {
          'prompts': mcpPrompts
              .where((p) => allowed || !mcpReadPrompts.contains(p['name']))
              .map((p) => Map<String, Object?>.from(p))
              .toList(),
        };
      case 'prompts/get':
        return _promptsGet(params);
      default:
        throw _ProtocolError(
          jsonRpcMethodNotFound,
          'Method not found: ${_cleanControl(method, 64)}',
        );
    }
  }

  // ---- methods

  Map<String, Object?> _initialize(Map<String, Object?> params) {
    final requested = params['protocolVersion'];
    final version = (requested is String && mcpProtocolVersions.contains(requested))
        ? requested
        : mcpLatestProtocol;
    protocolVersion = version;
    final info = params['clientInfo'];
    if (info is Map) {
      final name = info['name'];
      final ver = info['version'];
      final cleanName = name is String ? _cleanControl(name, 60) : '';
      final cleanVer = ver is String ? _cleanControl(ver, 40) : '';
      clientName = cleanName.isEmpty ? null : cleanName;
      clientVersion = cleanVer.isEmpty ? null : cleanVer;
    }
    return {
      'protocolVersion': version,
      'capabilities': {
        'tools': {'listChanged': false},
        'resources': {'subscribe': false, 'listChanged': false},
        'prompts': {'listChanged': false},
      },
      'serverInfo': {
        'name': mcpServerName,
        'title': mcpServerTitle,
        'version': mcpServerVersion,
      },
      'instructions': mcpInstructions,
    };
  }

  Map<String, Object?> _toolsCall(Map<String, Object?> params) {
    final name = params['name'];
    if (name is! String || name.isEmpty) {
      throw _ProtocolError(jsonRpcInvalidParams, 'Invalid params: missing tool name');
    }
    final tool = _toolsByName[name];
    if (tool == null) {
      throw _ProtocolError(
        jsonRpcInvalidParams,
        'Unknown tool: ${_cleanControl(name, 64)}',
      );
    }
    if (mcpReadTools.contains(name) && !readHistoryAllowed()) {
      // Checked before argument validation and store access: fixed refusal, zero data.
      return {
        'content': [
          {'type': 'text', 'text': mcpReadRefusal},
        ],
        'isError': true,
      };
    }
    final rawArgs = params['arguments'];
    final Map<String, Object?> args;
    if (rawArgs == null) {
      args = const <String, Object?>{};
    } else if (rawArgs is Map) {
      args = Map<String, Object?>.from(rawArgs);
    } else {
      return _toolError('Arguments must be an object.');
    }

    final Map<String, Object?> clean;
    try {
      clean = _validateArguments(tool, args);
    } on _ArgumentError catch (e) {
      return _toolError(e.message);
    }

    if (store == null) {
      return _toolError(
        'AI Monitor storage is unavailable: ${storeProblem ?? 'not opened'}',
      );
    }

    try {
      return _runTool(name, clean);
    } on TopicMuted {
      return {
        'content': [
          {'type': 'text', 'text': mcpNotRecordedText},
        ],
        'isError': false,
      };
    } on StoreError catch (e) {
      return _toolError(_cleanControl(e.message, 500));
    } on Object catch (e) {
      _logError('$name failed: ${e.runtimeType}: $e');
      return _toolError('Internal error while running $name.');
    }
  }

  Map<String, Object?> _runTool(String name, Map<String, Object?> a) {
    final s = store!;
    switch (name) {
      case 'work_start':
        final work = s.start(
          a['title'],
          topic: a['topic'],
          description: a['description'],
          agent: a['agent'] ?? clientName,
          model: a['model'],
          client: clientLabel,
          language: a['language'],
          tags: a['tags'],
          ownerPid: ownerPid,
          ownerStarttime: ownerStarttime,
          repoName: a['repo_name'],
          repoBranch: a['repo_branch'],
          gitBaseSha: a['git_base_sha'],
          gitHeadSha: a['git_head_sha'],
          githubUrl: a['github_url'],
        );
        final id = work['id'];
        final text =
            'Started work $id: ${work['title']}\n'
            'Call work_finish with work_id "$id" and a plain-language '
            'summary when the task is done.';
        return _toolOk(text, _ownWork(work));

      case 'work_update':
        final work = s.update(
          workId: a['work_id'],
          title: a['title'],
          topic: a['topic'],
          status: a['status'],
          note: a['note'],
          addHighlights: a['add_highlights'],
          addTags: a['add_tags'],
          inputTokens: a['input_tokens'],
          outputTokens: a['output_tokens'],
          cacheReadTokens: a['cache_read_tokens'],
          cacheWriteTokens: a['cache_write_tokens'],
          reasoningTokens: a['reasoning_tokens'],
          costUsd: a['cost_usd'],
          ownerPid: ownerPid,
          ownerStarttime: ownerStarttime,
        );
        final text =
            'Updated work ${work['id']}: ${work['title']} (${work['status']}).';
        return _toolOk(text, _ownWork(work));

      case 'work_finish':
        final work = s.finish(
          workId: a['work_id'],
          summary: a['summary'],
          highlights: a['highlights'],
          outcome: a['outcome'] ?? 'done',
          durationMinutes: a['duration_minutes'],
          inputTokens: a['input_tokens'],
          outputTokens: a['output_tokens'],
          cacheReadTokens: a['cache_read_tokens'],
          cacheWriteTokens: a['cache_write_tokens'],
          reasoningTokens: a['reasoning_tokens'],
          costUsd: a['cost_usd'],
          ownerPid: ownerPid,
          ownerStarttime: ownerStarttime,
          repoName: a['repo_name'],
          repoBranch: a['repo_branch'],
          gitBaseSha: a['git_base_sha'],
          gitHeadSha: a['git_head_sha'],
          githubUrl: a['github_url'],
        );
        final text =
            'Finished work ${work['id']}: ${work['title']} '
            '(${work['outcome']}, ${_formatDuration(work['active_seconds'])}).';
        return _toolOk(text, _ownWork(work));

      case 'work_log':
        final startedAt = a['started_at'];
        if (startedAt is String) {
          var normalized = startedAt.trim();
          if (normalized.endsWith('z')) {
            normalized = '${normalized.substring(0, normalized.length - 1)}Z';
          }
          if (DateTime.tryParse(normalized) == null) {
            return _toolError(
              "'started_at' must be an ISO-8601 date and time, "
              'e.g. 2026-12-05T14:30:00Z.',
            );
          }
        }
        final work = s.log(
          a['title'],
          a['summary'],
          topic: a['topic'],
          highlights: a['highlights'],
          outcome: a['outcome'] ?? 'done',
          agent: a['agent'] ?? clientName,
          model: a['model'],
          client: clientLabel,
          startedAt: startedAt,
          durationMinutes: a['duration_minutes'] ?? 5,
          tags: a['tags'],
          inputTokens: a['input_tokens'],
          outputTokens: a['output_tokens'],
          cacheReadTokens: a['cache_read_tokens'],
          cacheWriteTokens: a['cache_write_tokens'],
          reasoningTokens: a['reasoning_tokens'],
          costUsd: a['cost_usd'],
          repoName: a['repo_name'],
          repoBranch: a['repo_branch'],
          gitBaseSha: a['git_base_sha'],
          gitHeadSha: a['git_head_sha'],
          githubUrl: a['github_url'],
          ownerPid: ownerPid,
          ownerStarttime: ownerStarttime,
        );
        final text = 'Logged work ${work['id']}: ${work['title']}.';
        return _toolOk(text, _ownWork(work));

      case 'work_list':
        final days = (a['days'] as int?) ?? 7;
        final works = s
            .list(
              days: days,
              topic: a['topic'],
              agent: a['agent'],
              group: a['group'],
              status: a['status'] ?? 'all',
              query: a['query'],
              includeRepo: false,
              limit: a['limit'] ?? 20,
            )
            .map(_crossAssistantWork)
            .toList();
        final structured = _capStructured({'works': works});
        final shown = (structured['works'] as List? ?? const [])
            .cast<Map<String, Object?>>();
        return _toolOk(_formatWorkList(shown, days), structured);

      case 'work_report':
        final report = s.report(
          days: a['days'] ?? 7,
          groupBy: a['group_by'] ?? 'day',
          topic: a['topic'],
          agent: a['agent'],
          group: a['group'],
        );
        final text = a['format'] == 'json'
            ? const JsonEncoder.withIndent('  ').convert(report)
            : s.reportMarkdown(report);
        return _toolOk(text, _capStructured(report));

      default:
        throw _ProtocolError(jsonRpcInvalidParams, 'Unknown tool: $name');
    }
  }

  Map<String, Object?> _resourcesRead(Map<String, Object?> params) {
    final uri = params['uri'];
    if (uri is! String || uri.isEmpty) {
      throw _ProtocolError(jsonRpcInvalidParams, 'Invalid params: missing uri');
    }
    if (uri != 'aimonitor://active' && uri != 'aimonitor://recent') {
      throw _ProtocolError(
        mcpResourceNotFound,
        'Resource not found: ${_cleanControl(uri, 100)}',
      );
    }
    if (!readHistoryAllowed()) {
      throw _ProtocolError(mcpResourceNotFound, mcpReadRefusal);
    }
    if (store == null) {
      throw _ProtocolError(jsonRpcInternalError, 'AI Monitor storage is unavailable');
    }
    Map<String, Object?> payload;
    try {
      if (uri == 'aimonitor://active') {
        payload = {'works': store!.active().map(_crossAssistantWork).toList()};
      } else {
        payload = {
          'works': store!
              .list(days: 365, status: 'done', limit: mcpRecentLimit)
              .map(_crossAssistantWork)
              .toList(),
        };
      }
    } on Object catch (e) {
      _logError('resources/read failed: ${e.runtimeType}: $e');
      throw _ProtocolError(jsonRpcInternalError, 'Could not read the work log');
    }
    payload = _capStructured(payload);
    return {
      'contents': [
        {
          'uri': uri,
          'mimeType': 'application/json',
          'text': const JsonEncoder.withIndent('  ').convert(payload),
        },
      ],
    };
  }

  Map<String, Object?> _promptsGet(Map<String, Object?> params) {
    final name = params['name'];
    final rawArgs = params['arguments'];
    final Map<String, Object?> args;
    if (rawArgs == null) {
      args = const <String, Object?>{};
    } else if (rawArgs is Map) {
      args = Map<String, Object?>.from(rawArgs);
    } else {
      throw _ProtocolError(
        jsonRpcInvalidParams,
        'Invalid params: arguments must be an object',
      );
    }

    if (name == 'finish_and_summarize') {
      final workId = args['work_id'];
      final String target;
      final String call;
      if (workId == null || workId == '') {
        target = 'the work you started in this conversation';
        call = 'work_finish';
      } else if (workId is String && _safeIdRe.hasMatch(workId)) {
        target = 'work $workId';
        call = 'work_finish with work_id "$workId"';
      } else {
        throw _ProtocolError(jsonRpcInvalidParams, 'Invalid params: bad work_id');
      }
      final text =
          'Please close $target in AI Monitor. Write a friendly summary of 1-2 sentences '
          "that anyone understands, in the user's language: what was done and "
          'why it helps. Add 1-5 short highlights as plain bullets. Do not include code, '
          "diffs, file paths, secrets or the user's prompts. Then call $call with the "
          'summary, the highlights and the outcome (done, partial or cancelled).';
      return {
        'description': 'Finish the current work with a plain-language summary.',
        'messages': [
          {
            'role': 'user',
            'content': {'type': 'text', 'text': text},
          },
        ],
      };
    }

    if (name == 'work_digest') {
      if (!readHistoryAllowed()) {
        throw _ProtocolError(jsonRpcInvalidParams, mcpReadRefusal);
      }
      final rawDays = args['days'] ?? '7';
      final String daysText;
      if (rawDays is int) {
        daysText = rawDays.toString();
      } else if (rawDays is String) {
        daysText = rawDays;
      } else {
        throw _ProtocolError(
          jsonRpcInvalidParams,
          'Invalid params: days must be 1-365',
        );
      }
      if (!_digits1To3Re.hasMatch(daysText)) {
        throw _ProtocolError(
          jsonRpcInvalidParams,
          'Invalid params: days must be 1-365',
        );
      }
      final days = int.parse(daysText);
      if (days < 1 || days > 365) {
        throw _ProtocolError(
          jsonRpcInvalidParams,
          'Invalid params: days must be 1-365',
        );
      }
      final text =
          'Call the AI Monitor tool work_report with days=$days. Turn the result into a '
          'short, friendly recap for a normal reader: what got done, which topics took '
          'the most time, and anything left open. Use plain words and short bullets, '
          'no technical jargon.';
      return {
        'description': 'A readable recap of the last $days days.',
        'messages': [
          {
            'role': 'user',
            'content': {'type': 'text', 'text': text},
          },
        ],
      };
    }

    throw _ProtocolError(
      jsonRpcInvalidParams,
      'Unknown prompt: ${_cleanControl(name, 64)}',
    );
  }
}

/// Default production server wired to the real SQLite store and `config.json`.
McpServer createDefaultMcpServer({
  String? dataDir,
  Map<String, String>? environment,
}) => McpServer(
  storeFactory: (dir) => openStore(dataDir: dir, environment: environment),
  historyAllowed: () => agentsReadHistory(environment: environment),
  dataDir: dataDir,
);
