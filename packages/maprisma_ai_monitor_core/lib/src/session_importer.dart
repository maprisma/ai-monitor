import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;

import 'agents.dart';
import 'store.dart';

/// Canonical IDs of agents whose local session logs are currently imported.
const Set<String> sessionImportAgentIds = <String>{'pi', 'claude'};

/// Maximum size of a single session log file scanned for token usage.
const int _maxSessionFileBytes = 20 * 1024 * 1024;

/// Maximum number of session files scanned in a single import pass.
const int _maxSessionFiles = 2000;

/// Summary returned by [importLocalSessionUsage].
class SessionImportResult {
  const SessionImportResult({
    required this.scannedFiles,
    required this.sessionsWithUsage,
    required this.matchedWorks,
    required this.updatedWorks,
  });

  final int scannedFiles;
  final int sessionsWithUsage;
  final int matchedWorks;
  final int updatedWorks;

  Map<String, Object?> toJson() => <String, Object?>{
    'scanned_files': scannedFiles,
    'sessions_with_usage': sessionsWithUsage,
    'matched_works': matchedWorks,
    'updated_works': updatedWorks,
  };
}

class _ParsedSessionUsage {
  const _ParsedSessionUsage({
    required this.startSec,
    required this.endSec,
    required this.inputTokens,
    required this.outputTokens,
    this.cacheReadTokens,
    this.cacheWriteTokens,
    this.reasoningTokens,
    required this.costUsd,
  });

  final int startSec;
  final int endSec;
  final int inputTokens;
  final int outputTokens;
  final int? cacheReadTokens;
  final int? cacheWriteTokens;
  final int? reasoningTokens;
  final double? costUsd;
}

/// Scan local agent session logs (Pi and Claude Code) and attach reported
/// token and cost totals to matching AI Journal works in [store].
///
/// Never follows symlinks and never modifies the source session files.
SessionImportResult importLocalSessionUsage(
  Store store, {
  String? homeDir,
  Map<String, String>? environment,
}) {
  final env = environment ?? Platform.environment;
  final home = (homeDir ?? env['HOME'] ?? env['USERPROFILE'] ?? '').trim();
  if (home.isEmpty) {
    return const SessionImportResult(
      scannedFiles: 0,
      sessionsWithUsage: 0,
      matchedWorks: 0,
      updatedWorks: 0,
    );
  }

  final sources = <({String agent, String root})>[
    (agent: 'Pi', root: p.join(home, '.pi', 'agent', 'sessions')),
    (agent: 'Claude Code', root: p.join(home, '.claude', 'projects')),
  ];

  var scanned = 0;
  var withUsage = 0;
  var matched = 0;
  var updated = 0;

  for (final src in sources) {
    if (scanned >= _maxSessionFiles) break;
    if (!store.isTokenCollectionEnabled(src.agent)) continue;
    final agentSlug = agentKey(src.agent) ?? src.agent.toLowerCase();
    final files = _collectJsonlFiles(src.root, limit: _maxSessionFiles - scanned);
    for (final file in files) {
      scanned++;
      FileStat stat;
      try {
        stat = file.statSync();
      } on FileSystemException {
        continue;
      }
      final mtimeMs = stat.modified.millisecondsSinceEpoch;
      final size = stat.size;
      final relPath = p.relative(file.path, from: src.root).replaceAll('\\', '/');
      final sessionKey = sha256.convert(utf8.encode('$agentSlug|$relPath')).toString();
      final meta = store.sessionLinkMeta(sessionKey);
      if (meta != null && meta.mtimeMs == mtimeMs && meta.size == size) {
        continue;
      }
      final parsed = _parseSessionFile(file);
      if (parsed == null) continue;
      withUsage++;
      final work = store.attachSessionUsage(
        sessionKey: sessionKey,
        agent: src.agent,
        startSec: parsed.startSec,
        endSec: parsed.endSec,
        inputTokens: parsed.inputTokens,
        outputTokens: parsed.outputTokens,
        cacheReadTokens: parsed.cacheReadTokens,
        cacheWriteTokens: parsed.cacheWriteTokens,
        reasoningTokens: parsed.reasoningTokens,
        costUsd: parsed.costUsd,
        fileMtimeMs: mtimeMs,
        fileSize: size,
      );
      if (work != null) {
        matched++;
        updated++;
      }
    }
  }

  return SessionImportResult(
    scannedFiles: scanned,
    sessionsWithUsage: withUsage,
    matchedWorks: matched,
    updatedWorks: updated,
  );
}

List<File> _collectJsonlFiles(String rootPath, {required int limit}) {
  if (limit <= 0) return const <File>[];
  if (FileSystemEntity.typeSync(rootPath, followLinks: false) !=
      FileSystemEntityType.directory) {
    return const <File>[];
  }
  final out = <File>[];
  final queue = <Directory>[Directory(rootPath)];
  while (queue.isNotEmpty && out.length < limit) {
    final dir = queue.removeLast();
    List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: false);
    } on FileSystemException {
      continue;
    }
    for (final entry in entries) {
      if (out.length >= limit) break;
      final type = FileSystemEntity.typeSync(entry.path, followLinks: false);
      if (type == FileSystemEntityType.directory) {
        queue.add(Directory(entry.path));
      } else if (type == FileSystemEntityType.file &&
          entry.path.endsWith('.jsonl')) {
        out.add(File(entry.path));
      }
    }
  }
  return out;
}

_ParsedSessionUsage? _parseSessionFile(File file) {
  final bytes = readRegularBytes(
    file.path,
    maxBytes: _maxSessionFileBytes,
    follow: false,
  );
  if (bytes == null || bytes.isEmpty) return null;

  final String content;
  try {
    content = utf8.decode(bytes);
  } on FormatException {
    return null;
  }
  final lines = const LineSplitter().convert(content);

  int? minSec;
  int? maxSec;
  var totalIn = 0;
  var totalOut = 0;
  var totalCacheRead = 0;
  var totalCacheWrite = 0;
  var totalReasoning = 0;
  var sawCacheRead = false;
  var sawCacheWrite = false;
  var sawReasoning = false;
  var totalCost = 0.0;
  var hasCost = false;
  var sawUsage = false;

  for (final line in lines) {
    final trimmed = line.trim();
    if (trimmed.isEmpty || !trimmed.startsWith('{')) continue;
    Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } on FormatException {
      continue;
    }
    if (decoded is! Map) continue;

    final msg = decoded['message'] is Map ? decoded['message'] as Map : null;
    final ts = _parseTsSec(decoded['timestamp']) ??
        (msg != null ? _parseTsSec(msg['timestamp']) : null);
    if (ts != null) {
      if (minSec == null || ts < minSec) minSec = ts;
      if (maxSec == null || ts > maxSec) maxSec = ts;
    }

    final usage = _extractUsageMap(decoded, msg);
    if (usage == null) continue;

    final promptDetails = usage['prompt_tokens_details'] is Map
        ? usage['prompt_tokens_details'] as Map
        : null;
    final outputDetails = usage['output_tokens_details'] is Map
        ? usage['output_tokens_details'] as Map
        : null;

    final inTok = _nonNegInt(
      usage['input_tokens'] ?? usage['input'] ?? usage['prompt_tokens'],
    );
    final outTok = _nonNegInt(
      usage['output_tokens'] ?? usage['output'] ?? usage['completion_tokens'],
    );
    final cacheReadRaw =
        usage['cacheRead'] ??
        usage['cache_read_input_tokens'] ??
        usage['cache_read_tokens'] ??
        usage['cached_tokens'] ??
        promptDetails?['cached_tokens'];
    final cacheWriteRaw =
        usage['cacheWrite'] ??
        usage['cache_creation_input_tokens'] ??
        usage['cache_write_tokens'];
    final reasoningRaw =
        usage['reasoning'] ??
        usage['reasoning_tokens'] ??
        usage['thinking_tokens'] ??
        outputDetails?['reasoning_tokens'];
    final cacheRead = _nonNegIntOrNull(cacheReadRaw);
    final cacheWrite = _nonNegIntOrNull(cacheWriteRaw);
    final reasoning = _nonNegIntOrNull(reasoningRaw);
    final cost = _extractCost(decoded, msg, usage);
    if (inTok == 0 &&
        outTok == 0 &&
        (cacheRead == null || cacheRead == 0) &&
        (cacheWrite == null || cacheWrite == 0) &&
        (reasoning == null || reasoning == 0) &&
        cost == null) {
      continue;
    }

    sawUsage = true;
    totalIn += inTok;
    totalOut += outTok;
    if (cacheRead != null) {
      sawCacheRead = true;
      totalCacheRead += cacheRead;
    }
    if (cacheWrite != null) {
      sawCacheWrite = true;
      totalCacheWrite += cacheWrite;
    }
    if (reasoning != null) {
      sawReasoning = true;
      totalReasoning += reasoning;
    }
    if (cost != null) {
      hasCost = true;
      totalCost += cost;
    }
  }

  if (!sawUsage || minSec == null || maxSec == null) return null;
  if (totalIn == 0 &&
      totalOut == 0 &&
      totalCacheRead == 0 &&
      totalCacheWrite == 0 &&
      totalReasoning == 0 &&
      !hasCost) {
    return null;
  }

  return _ParsedSessionUsage(
    startSec: minSec,
    endSec: maxSec,
    inputTokens: totalIn,
    outputTokens: totalOut,
    cacheReadTokens: sawCacheRead ? totalCacheRead : null,
    cacheWriteTokens: sawCacheWrite ? totalCacheWrite : null,
    reasoningTokens: sawReasoning ? totalReasoning : null,
    costUsd: hasCost && totalCost > 0
        ? double.parse(totalCost.toStringAsFixed(6))
        : null,
  );
}

Map? _extractUsageMap(Map root, Map? msg) {
  if (msg != null && msg['usage'] is Map) return msg['usage'] as Map;
  if (root['usage'] is Map) return root['usage'] as Map;
  return null;
}

double? _extractCost(Map root, Map? msg, Map usage) {
  final costObj = usage['cost'];
  if (costObj is Map) {
    final total = costObj['total'];
    if (total is num && total.isFinite && total >= 0) {
      return total.toDouble();
    }
  }
  for (final candidate in [
    root['total_cost_usd'],
    root['cost_usd'],
    root['costUSD'],
    msg?['total_cost_usd'],
    msg?['cost_usd'],
    usage['total_cost_usd'],
    usage['cost_usd'],
    usage['costUSD'],
  ]) {
    if (candidate is num && candidate.isFinite && candidate >= 0) {
      return candidate.toDouble();
    }
  }
  return null;
}

int _nonNegInt(Object? value) {
  if (value is int && value >= 0 && value < 1000000000000) return value;
  return 0;
}

int? _nonNegIntOrNull(Object? value) {
  if (value is int && value >= 0 && value < 1000000000000) return value;
  return null;
}

int? _parseTsSec(Object? raw) {
  if (raw is int && raw > 0) {
    // Distinguish milliseconds vs seconds.
    return raw > 100000000000 ? raw ~/ 1000 : raw;
  }
  if (raw is String && raw.isNotEmpty) {
    final dt = DateTime.tryParse(raw.trim());
    if (dt != null) return dt.toUtc().millisecondsSinceEpoch ~/ 1000;
  }
  return null;
}
