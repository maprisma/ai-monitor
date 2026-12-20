/// Shared SQLite WAL work-log store (schema v3, additive migrations).
///
/// Direct behavioral port of `omarchy-ai-monitor/scripts/store.py` so the
/// Omarchy plugin and Maprisma AI Monitor desktop app share the same database
/// (`~/.local/share/ai-monitor/ai-monitor.sqlite3`) and config
/// (`~/.config/ai-monitor/config.json`) concurrently without conflict.
///
/// Includes M1 fixes for Known Lows from the 0.1.1 review:
/// - Strict `owner_starttime` matching in `_resolve` (Known Low #3).
/// - Bounded 512-entry LRU cache on SQL `aim_topic_key` / `aim_topic_loose` (Known Low #5).
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'agents.dart';
import 'config.dart';
import 'paths.dart';
import 'proc.dart';
import 'sanitize.dart';
import 'topic_groups.dart';
import 'topics.dart';

const int schemaVersion = 6;
const int minReadOnlySchemaVersion = 3;
const int busyTimeoutMs = 5000;
const int notesPerWork = 50;
const int maxDurationMinutes = 1440;
const int maxDays = 365;
const int maxLimit = 100;
const int reportItemsLimit = 100;
const int reportGroupsLimit = 400;
const int activeLimit = 100;
const int orphanScanLimit = 1000;
const int autoCloseLimit = 1000;
const int pruneBatchSize = 500;
const int pruneMaxBatches = 10;
const int maxTokens = 10000000000000; // 10^13
const double maxCostUsd = 1000000.0;
const String manualEntryClient = 'manual-quick-note';

const List<String> workStatuses = <String>['active', 'paused', 'done'];
const List<String> finishOutcomes = <String>['done', 'partial', 'cancelled'];
const List<String> allOutcomes = <String>[
  'done',
  'partial',
  'cancelled',
  'auto_closed',
];
const List<String> noteKinds = <String>[
  'start',
  'note',
  'pause',
  'resume',
  'finish',
  'auto_closed',
];
const List<String> groupByModes = <String>['day', 'topic', 'agent', 'group'];
const int groupTopicsLimit = 10;
const int rollupRowsLimit = 50000;
const int exportRowsLimit = 50000;

const List<String> _publicColumns = <String>[
  'id',
  'title',
  'topic',
  'description',
  'summary',
  'status',
  'outcome',
  'agent',
  'model',
  'client',
  'language',
  'started_at',
  'updated_at',
  'ended_at',
  'active_seconds',
  'paused_at',
  'input_tokens',
  'output_tokens',
  'cache_read_tokens',
  'cache_write_tokens',
  'reasoning_tokens',
  'cost_usd',
  'billing',
  'billing_plan',
  'repo_name',
  'repo_branch',
  'git_base_sha',
  'git_head_sha',
  'github_url',
  'revision',
];

final RegExp _workIdRe = RegExp(r'^[A-Za-z0-9._:\-]{1,64}$');
final RegExp _dayRe = RegExp(r'^\d{4}-\d{2}-\d{2}$');
final RegExp _sessionKeyRe = RegExp(r'^[A-Za-z0-9._:\-]{8,128}$');
final Random _secureRandom = Random.secure();

({String day, String startIso, String endIso})? _parseLocalDayBounds(
  Object? rawDay,
) {
  if (rawDay == null) return null;
  if (rawDay is! String) {
    throw StoreError('day must be YYYY-MM-DD.');
  }
  final clean = rawDay.trim();
  if (!_dayRe.hasMatch(clean)) {
    throw StoreError('day must be YYYY-MM-DD.');
  }
  final parts = clean.split('-');
  final y = int.parse(parts[0]);
  final m = int.parse(parts[1]);
  final d = int.parse(parts[2]);
  final startLocal = DateTime(y, m, d);
  if (startLocal.year != y || startLocal.month != m || startLocal.day != d) {
    throw StoreError('day must be YYYY-MM-DD.');
  }
  final endLocal = DateTime(y, m, d + 1);
  return (
    day: clean,
    startIso: _isoUtc(startLocal.toUtc().millisecondsSinceEpoch ~/ 1000),
    endIso: _isoUtc(endLocal.toUtc().millisecondsSinceEpoch ~/ 1000),
  );
}

/// Signature for additive schema migrations.
typedef SchemaMigration = void Function(Database db);

/// Aggregated non-manual data-reception summary for one canonical agent ID.
typedef AgentActivitySummary = ({
  String lastAt,
  String? lastReceivingAt,
  String lastTitle,
  int works,
  bool hasOpen,
});

/// Additive-only migrations bringing the SQLite schema to [schemaVersion].
final Map<int, SchemaMigration> defaultMigrations =
    Map<int, SchemaMigration>.unmodifiable({
      1: _migrateTo1,
      2: _migrateTo2,
      3: _migrateTo3,
      4: _migrateTo4,
      5: _migrateTo5,
      6: _migrateTo6,
    });

void _migrateTo1(Database db) {
  db.execute('''
    CREATE TABLE IF NOT EXISTS works (
      id TEXT PRIMARY KEY,
      title TEXT NOT NULL,
      topic TEXT,
      description TEXT,
      summary TEXT,
      highlights_json TEXT NOT NULL DEFAULT '[]',
      tags_json TEXT NOT NULL DEFAULT '[]',
      status TEXT NOT NULL,
      outcome TEXT,
      agent TEXT,
      model TEXT,
      client TEXT,
      language TEXT,
      started_at TEXT NOT NULL,
      updated_at TEXT NOT NULL,
      ended_at TEXT,
      active_seconds INTEGER NOT NULL DEFAULT 0,
      paused_at TEXT,
      input_tokens INTEGER,
      output_tokens INTEGER,
      cost_usd REAL,
      owner_pid INTEGER,
      owner_starttime INTEGER
    )
  ''');
  db.execute('CREATE INDEX IF NOT EXISTS works_started_at ON works(started_at)');
  db.execute('CREATE INDEX IF NOT EXISTS works_status ON works(status)');
  db.execute('CREATE INDEX IF NOT EXISTS works_ended_at ON works(ended_at)');
  db.execute('''
    CREATE TABLE IF NOT EXISTS notes (
      id INTEGER PRIMARY KEY,
      work_id TEXT NOT NULL REFERENCES works(id) ON DELETE CASCADE,
      ts TEXT NOT NULL,
      kind TEXT NOT NULL,
      text TEXT
    )
  ''');
  db.execute('CREATE INDEX IF NOT EXISTS notes_work ON notes(work_id, id)');
  db.execute('CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT)');
}

void _migrateTo2(Database db) {
  final cols = db
      .select('PRAGMA table_info(works)')
      .map((r) => r['name']?.toString())
      .toSet();
  if (!cols.contains('billing')) {
    db.execute('ALTER TABLE works ADD COLUMN billing TEXT');
  }
  if (!cols.contains('billing_plan')) {
    db.execute('ALTER TABLE works ADD COLUMN billing_plan TEXT');
  }
}

void _migrateTo3(Database db) {
  for (final entry in clientLabels.entries) {
    db.execute(
      'UPDATE works SET agent = ? WHERE lower(agent) = ?',
      [entry.value, entry.key],
    );
  }
}

void _migrateTo4(Database db) {
  final cols = db
      .select('PRAGMA table_info(works)')
      .map((r) => r['name']?.toString())
      .toSet();
  for (final col in const [
    'repo_name',
    'repo_branch',
    'git_base_sha',
    'git_head_sha',
    'github_url',
  ]) {
    if (!cols.contains(col)) {
      db.execute('ALTER TABLE works ADD COLUMN $col TEXT');
    }
  }
}

void _migrateTo5(Database db) {
  final cols = db
      .select('PRAGMA table_info(works)')
      .map((r) => r['name']?.toString())
      .toSet();
  for (final col in const [
    'cache_read_tokens',
    'cache_write_tokens',
    'reasoning_tokens',
  ]) {
    if (!cols.contains(col)) {
      db.execute('ALTER TABLE works ADD COLUMN $col INTEGER');
    }
  }
  db.execute('''
    CREATE TABLE IF NOT EXISTS session_links (
      session_key TEXT PRIMARY KEY,
      agent TEXT NOT NULL,
      work_id TEXT NOT NULL REFERENCES works(id) ON DELETE CASCADE,
      input_tokens INTEGER,
      output_tokens INTEGER,
      cache_read_tokens INTEGER,
      cache_write_tokens INTEGER,
      reasoning_tokens INTEGER,
      cost_usd REAL,
      file_mtime_ms INTEGER,
      file_size INTEGER,
      updated_at TEXT NOT NULL
    )
  ''');
  db.execute('CREATE INDEX IF NOT EXISTS session_links_work ON session_links(work_id)');
}

void _migrateTo6(Database db) {
  final cols = db
      .select('PRAGMA table_info(works)')
      .map((r) => r['name']?.toString())
      .toSet();
  if (!cols.contains('revision')) {
    db.execute('ALTER TABLE works ADD COLUMN revision INTEGER NOT NULL DEFAULT 0');
  }
  db.execute('DROP TRIGGER IF EXISTS works_bump_revision');
  db.execute('''
    CREATE TRIGGER works_bump_revision
    AFTER UPDATE OF title, summary, topic, status, outcome, updated_at,
      input_tokens, output_tokens, cache_read_tokens, cache_write_tokens,
      reasoning_tokens, cost_usd ON works
    WHEN NEW.revision = OLD.revision
    BEGIN
      UPDATE works SET revision = COALESCE(OLD.revision, 0) + 1 WHERE id = NEW.id;
    END
  ''');
}

void _normalizeAgents(Database db) {
  final rows = db.select(
    'SELECT DISTINCT agent FROM works WHERE agent IS NOT NULL LIMIT 500',
  );
  for (final row in rows) {
    final raw = row['agent'];
    if (raw is! String) continue;
    final label = agentLabel(raw);
    if (label != null && label != raw) {
      db.execute('UPDATE works SET agent = ? WHERE agent = ?', [label, raw]);
    }
  }
}

int _userVersion(Database db) =>
    (db.select('PRAGMA user_version').first.columnAt(0) as int?) ?? 0;

void _runMigrations(
  Database db,
  Map<int, SchemaMigration> migrations,
  int target,
) {
  if (_userVersion(db) >= target) {
    return; // Newer schemas are additive; never downgrade.
  }
  db.execute('BEGIN IMMEDIATE');
  try {
    final version = _userVersion(db); // re-check under the write lock
    for (var step = version + 1; step <= target; step++) {
      final fn = migrations[step];
      if (fn == null) {
        throw StoreError('Missing migration step $step.');
      }
      fn(db);
      db.execute('PRAGMA user_version = $step');
    }
    db.execute('COMMIT');
  } on Object {
    try {
      db.execute('ROLLBACK');
    } on Object {
      // Ignore rollback error if transaction already rolled back.
    }
    rethrow;
  }
}

String _pad2(int n) => n < 10 ? '0$n' : '$n';
String _pad4(int n) => n.toString().padLeft(4, '0');

String _isoUtc(int epochSeconds) {
  final dt = DateTime.fromMillisecondsSinceEpoch(epochSeconds * 1000, isUtc: true);
  return '${_pad4(dt.year)}-${_pad2(dt.month)}-${_pad2(dt.day)}'
      'T${_pad2(dt.hour)}:${_pad2(dt.minute)}:${_pad2(dt.second)}Z';
}

int? _parseIsoUtc(Object? raw) {
  if (raw is! String || raw.length < 10 || raw.length > 40) return null;
  var text = raw.trim();
  if (text.endsWith('z')) {
    text = '${text.substring(0, text.length - 1)}Z';
  }
  // If no explicit timezone suffix, treat stored ISO strings as UTC.
  final hasTz = RegExp(r'(Z|[+-]\d{2}:?\d{2})$').hasMatch(text);
  final normalized = hasTz ? text : '${text}Z';
  final parsed = DateTime.tryParse(normalized);
  if (parsed == null) return null;
  return parsed.toUtc().millisecondsSinceEpoch ~/ 1000;
}

int _parseUserTime(Object? raw) {
  if (raw is! String) {
    throw StoreError(
      'started_at must be an ISO-8601 time such as 2026-12-05T14:30:00Z.',
    );
  }
  final trimmed = raw.trim();
  if (trimmed.length < 10 || trimmed.length > 40) {
    throw StoreError(
      'started_at must be an ISO-8601 time such as 2026-12-05T14:30:00Z.',
    );
  }
  var normalized = trimmed;
  if (normalized.endsWith('z')) {
    normalized = '${normalized.substring(0, normalized.length - 1)}Z';
  }
  // Dart's DateTime.tryParse treats naive timestamps as local time and
  // offset/Z timestamps as UTC — matching Python's astimezone() behavior.
  final parsed = DateTime.tryParse(normalized);
  if (parsed == null) {
    throw StoreError(
      'started_at must be an ISO-8601 time such as 2026-12-05T14:30:00Z.',
    );
  }
  return parsed.toUtc().millisecondsSinceEpoch ~/ 1000;
}

num? _parseNumber(String name, Object? value, {required bool integer}) {
  if (value == null) return null;
  if (value is bool) throw StoreError('$name must be a number.');
  num parsed;
  if (value is num) {
    parsed = value;
  } else if (value is String) {
    final trimmed = value.trim();
    final bounded = trimmed.length > 40 ? trimmed.substring(0, 40) : trimmed;
    final n = num.tryParse(bounded);
    if (n == null) throw StoreError('$name must be a number.');
    parsed = n;
  } else {
    throw StoreError('$name must be a number.');
  }
  if (parsed is double && !parsed.isFinite) {
    throw StoreError('$name must be a finite number.');
  }
  return integer ? parsed.toInt() : parsed.toDouble();
}

int? _parseTokens(String name, Object? value) {
  final n = _parseNumber(name, value, integer: true) as int?;
  if (n == null) return null;
  if (n < 0) throw StoreError('$name cannot be negative.');
  return n > maxTokens ? maxTokens : n;
}

double? _parseCost(Object? value) {
  final n = _parseNumber('cost_usd', value, integer: false) as double?;
  if (n == null) return null;
  if (n < 0) throw StoreError('cost_usd cannot be negative.');
  final clamped = n > maxCostUsd ? maxCostUsd : n;
  return double.parse(clamped.toStringAsFixed(6));
}

int? _parseDurationSeconds(Object? value) {
  final n = _parseNumber('duration_minutes', value, integer: false) as double?;
  if (n == null) return null;
  var minutes = n.round();
  if (minutes < 0) minutes = 0;
  if (minutes > maxDurationMinutes) minutes = maxDurationMinutes;
  return minutes * 60;
}

int _clampInt(Object? value, int lo, int hi, int fallback) {
  if (value == null || value is bool) return fallback;
  int n;
  if (value is int) {
    n = value;
  } else if (value is double) {
    if (!value.isFinite) return fallback;
    n = value.toInt();
  } else if (value is String) {
    final d = double.tryParse(value.trim());
    if (d == null || !d.isFinite) return fallback;
    n = d.toInt();
  } else {
    return fallback;
  }
  if (n < lo) return lo;
  if (n > hi) return hi;
  return n;
}

int? _validateOwnerPid(Object? value) {
  if (value == null) return null;
  if (value is! int || value < 1 || value > maxPid) {
    throw StoreError('owner_pid must be a process id.');
  }
  return value;
}

int? _validateOwnerStarttime(Object? value) {
  if (value == null) return null;
  if (value is! int || value < 0) {
    throw StoreError('owner_starttime must be a non-negative whole number.');
  }
  return value;
}

List<String> _loadStringList(Object? raw) {
  if (raw is! String || raw.length > 200000) return <String>[];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return <String>[];
    return decoded.take(50).whereType<String>().toList();
  } on Object {
    return <String>[];
  }
}

String _formatSeconds(Object? seconds) {
  final s = _clampInt(seconds, 0, 1000000000000, 0);
  if (s < 60) return s > 0 ? 'under 1 min' : '0 min';
  final totalMinutes = s ~/ 60;
  final hours = totalMinutes ~/ 60;
  final minutes = totalMinutes % 60;
  return hours > 0 ? '$hours h ${_pad2(minutes)} min' : '$minutes min';
}

String _formatIntWithCommas(int n) {
  final neg = n < 0;
  final digits = (neg ? -n : n).toString();
  final buf = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) buf.write(',');
    buf.write(digits[i]);
  }
  return neg ? '-$buf' : buf.toString();
}

String _formatUsd(double amount) {
  final fixed = amount.toStringAsFixed(2);
  final dot = fixed.indexOf('.');
  final whole = int.parse(fixed.substring(0, dot));
  return '\$${_formatIntWithCommas(whole)}${fixed.substring(dot)}';
}

/// The AI Monitor SQLite work-log store. Create via [openStore].
class Store {
  Store._(
    Database db,
    this.dataDir,
    this.dbPath, {
    required this.topicCache,
    required this.groupResolver,
    required Set<String> worksColumns,
    String? configPath,
    Map<String, String>? environment,
    int Function()? clock,
    String procRoot = '/proc',
    int? expectedUid,
  }) : _db = db,
       _worksColumns = worksColumns,
       _configPath = configPath,
       _environment = environment,
       _clock = clock ?? (() => DateTime.now().millisecondsSinceEpoch ~/ 1000),
       _procRoot = procRoot,
       _expectedUid = expectedUid;

  Database? _db;
  final Set<String> _worksColumns;
  final String dataDir;
  final String dbPath;
  final TopicKeyCache topicCache;

  /// Active topic groups behind the `aim_group(topic, title, agent)` SQL function.
  final TopicGroupResolver groupResolver;
  final String? _configPath;
  final Map<String, String>? _environment;
  final int Function() _clock;
  final String _procRoot;
  final int? _expectedUid;

  /// Close the underlying SQLite connection.
  void close() {
    final db = _db;
    if (db != null) {
      _db = null;
      db.dispose();
    }
  }

  int _now() => _clock();

  T _guard<T>(T Function(Database db) body) {
    final db = _db;
    if (db == null) throw StoreError('The work log is closed.');
    try {
      return body(db);
    } on StoreError {
      rethrow;
    } on SqliteException catch (e) {
      final lower = e.message.toLowerCase();
      if (lower.contains('locked') ||
          lower.contains('busy') ||
          e.extendedResultCode == 5 ||
          e.extendedResultCode == 6) {
        throw StoreError('The work log is busy right now; please try again.');
      }
      if (lower.contains('not a database') ||
          lower.contains('malformed') ||
          lower.contains('corrupt')) {
        throw StoreError('The work log database is damaged or not a database.');
      }
      throw StoreError('The work log could not be read or written.');
    }
  }

  T _tx<T>(Database db, T Function(Database db) body) {
    db.execute('BEGIN IMMEDIATE');
    try {
      final result = body(db);
      db.execute('COMMIT');
      return result;
    } on TopicMuted {
      // Muted-topic deletion inside update/finish must be committed before rethrowing.
      db.execute('COMMIT');
      rethrow;
    } on Object {
      try {
        db.execute('ROLLBACK');
      } on Object {
        // Ignore secondary rollback errors.
      }
      rethrow;
    }
  }

  void _fixWalModes() {
    for (final suffix in const ['-wal', '-shm']) {
      try {
        checkDbFile(
          '$dbPath$suffix',
          label: 'database file',
          expectedUid: _expectedUid,
        );
      } on StoreError {
        rethrow;
      } on Object {
        // Vanished cleanly between stat and chmod.
      }
    }
  }

  int _liveSeconds(Row row, int now) {
    var seconds = (row['active_seconds'] as int?) ?? 0;
    if (row['status'] == 'active') {
      final since = _parseIsoUtc(row['updated_at']);
      if (since != null && now > since) {
        seconds += now - since;
      }
    }
    return seconds;
  }

  Map<String, Object?> _workMap(Row row, int now) {
    final out = <String, Object?>{};
    for (final col in _publicColumns) {
      out[col] = _worksColumns.contains(col) ? row[col] : null;
    }
    if (out['revision'] == null) out['revision'] = 0;
    out['highlights'] = _loadStringList(row['highlights_json']);
    out['tags'] = _loadStringList(row['tags_json']);
    out['active_seconds'] = _liveSeconds(row, now);
    return out;
  }

  Row? _row(Database db, String workId) {
    final rows = db.select('SELECT * FROM works WHERE id = ?', [workId]);
    return rows.isEmpty ? null : rows.first;
  }

  void _addNote(Database db, String workId, String ts, String kind, [String? text]) {
    db.execute(
      'INSERT INTO notes (work_id, ts, kind, text) VALUES (?, ?, ?, ?)',
      [workId, ts, kind, text],
    );
    final count =
        (db.select('SELECT COUNT(*) FROM notes WHERE work_id = ?', [workId]).first.columnAt(0)
            as int?) ??
        0;
    final excess = count - notesPerWork;
    if (excess > 0) {
      db.execute(
        'DELETE FROM notes WHERE id IN ('
        "SELECT id FROM notes WHERE work_id = ? AND kind != 'start' "
        'ORDER BY id LIMIT ?)',
        [workId, excess],
      );
    }
  }

  String _newId(int now) {
    final dt = DateTime.fromMillisecondsSinceEpoch(now * 1000, isUtc: true);
    final stamp =
        '${_pad4(dt.year)}${_pad2(dt.month)}${_pad2(dt.day)}-'
        '${_pad2(dt.hour)}${_pad2(dt.minute)}${_pad2(dt.second)}';
    final hex = List<String>.generate(
      3,
      (_) => _secureRandom.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    return 'w-$stamp-$hex';
  }

  String _insertWork(Database db, Map<String, Object?> values) {
    final keys = values.keys.where((k) => k != 'id').toList();
    final colsSql = keys.join(', ');
    final marksSql = List<String>.filled(keys.length, '?').join(', ');
    final params = keys.map((k) => values[k]).toList();
    for (var attempt = 0; attempt < 8; attempt++) {
      final id = _newId(_now());
      try {
        db.execute(
          'INSERT INTO works (id, $colsSql) VALUES (?, $marksSql)',
          [id, ...params],
        );
        return id;
      } on SqliteException catch (e) {
        if (e.extendedResultCode == 19 ||
            e.message.toLowerCase().contains('unique') ||
            e.message.toLowerCase().contains('constraint')) {
          continue;
        }
        rethrow;
      }
    }
    throw StoreError('Could not create a new work id; please try again.');
  }

  int _deleteWorks(Database db, List<String> ids) {
    if (ids.isEmpty) return 0;
    db.execute('PRAGMA secure_delete = ON');
    try {
      var deleted = 0;
      for (final workId in ids) {
        db.execute('DELETE FROM works WHERE id = ?', [workId]);
        if (db.updatedRows > 0) deleted += db.updatedRows;
      }
      return deleted;
    } finally {
      db.execute('PRAGMA secure_delete = OFF');
    }
  }

  String _choices(List<Row> rows) {
    final parts = rows
        .take(10)
        .map((r) => '${r['id']} "${r['title']}"')
        .toList();
    final more = rows.length > 10 ? ' and ${rows.length - 10} more' : '';
    return '${parts.join('; ')}$more';
  }

  /// Resolve a target work row with strict `owner_pid` + `owner_starttime` isolation.
  ///
  /// Addresses Known Low #3: when `ownerPid` is provided, `ownerStarttime` is
  /// compared strictly (`row['owner_starttime'] == ownerStarttime`) so a caller
  /// with missing `ownerStarttime` (`null`) can NEVER match a work row whose
  /// `owner_starttime` is non-null.
  Row _resolve(
    Database db,
    Object? workId,
    Object? rawOwnerPid,
    Object? rawOwnerStarttime,
  ) {
    final ownerPid = _validateOwnerPid(rawOwnerPid);
    final ownerStarttime = ownerPid != null
        ? _validateOwnerStarttime(rawOwnerStarttime)
        : null;

    bool owned(Row row) =>
        row['owner_pid'] == ownerPid &&
        row['owner_starttime'] == ownerStarttime;

    if (workId != null) {
      if (workId is! String || !_workIdRe.hasMatch(workId)) {
        throw StoreError('Unknown work id.');
      }
      final row = _row(db, workId);
      if (ownerPid != null) {
        if (row == null || !owned(row)) {
          throw StoreError('That work was not started in this connection.');
        }
        return row;
      }
      if (row == null) {
        throw StoreError('No work with id $workId.');
      }
      return row;
    }

    final openRows = db.select(
      "SELECT * FROM works WHERE status IN ('active','paused') "
      'ORDER BY started_at DESC LIMIT 200',
    );
    if (ownerPid != null) {
      final mine = openRows.where(owned).toList();
      if (mine.length == 1) return mine.first;
      if (mine.length > 1) {
        throw StoreError(
          'This connection has more than one open work; pass work_id, '
          'one of: ${_choices(mine)}.',
        );
      }
      throw StoreError(
        'This connection has no open work. Start one with work_start first.',
      );
    }
    if (openRows.length == 1) return openRows.first;
    if (openRows.isEmpty) {
      throw StoreError('There is no open work. Start one with work_start first.');
    }
    throw StoreError(
      'More than one work is open; pass work_id, one of: ${_choices(openRows)}.',
    );
  }

  void _requireOpen(Row row) {
    if (row['status'] == 'done') {
      throw StoreError('Work ${row['id']} "${row['title']}" is already finished.');
    }
  }

  /// Re-read `config.json["topic_groups"]` into [groupResolver].
  TopicGroups _refreshGroups() {
    final cfg = readConfig(
      configPath: _configPath,
      environment: _environment,
      expectedUid: _expectedUid,
    );
    return groupResolver.updateFromConfig(cfg);
  }

  /// The topic groups in effect now (cleaned; defaults when the key is absent).
  TopicGroups topicGroups() => _refreshGroups();

  Map<String, Object?> _withGroup(Map<String, Object?> work, Row row) {
    work['group'] = groupResolver.assign(row['topic'], row['title'], row['agent']);
    return work;
  }

  List<String> _readMuted() => mutedTopicsFromConfig(
    configPath: _configPath,
    environment: _environment,
    expectedUid: _expectedUid,
  );

  // ------------------------------------------------------------------ Public API

  /// Start a new active work entry.
  Map<String, Object?> start(
    Object? title, {
    Object? topic,
    Object? description,
    Object? agent,
    Object? model,
    Object? client,
    Object? language,
    Object? tags,
    Object? ownerPid,
    Object? ownerStarttime,
    Object? repoName,
    Object? repoBranch,
    Object? gitBaseSha,
    Object? gitHeadSha,
    Object? githubUrl,
  }) => _guard((db) {
    final rawTopic = sanitizeText(topic, fieldCaps['topic']!);
    final cleanTopic = rawTopic.isEmpty ? defaultTopic : rawTopic;
    if (_readMuted().contains(topicKey(cleanTopic))) {
      throw TopicMuted();
    }
    final cleanTitle = sanitizeText(title, fieldCaps['title']!);
    if (cleanTitle.isEmpty) {
      throw StoreError(
        'A title is required: say in plain words what the work is about.',
      );
    }
    final cleanDesc = sanitizeText(
      description,
      fieldCaps['description']!,
      multiline: true,
    );
    final cleanAgentRaw = sanitizeText(agent, fieldCaps['agent']!);
    final cleanAgent = cleanAgentRaw.isEmpty ? null : agentLabel(cleanAgentRaw);
    final cleanModel = sanitizeText(model, fieldCaps['model']!);
    final cleanClient = sanitizeText(client, fieldCaps['client']!);
    final cleanLang = sanitizeText(language, fieldCaps['language']!);
    final cleanRepoName = sanitizeText(repoName, fieldCaps['repo_name']!);
    final cleanRepoBranch = sanitizeText(repoBranch, fieldCaps['repo_branch']!);
    final cleanBaseSha = cleanGitSha(gitBaseSha);
    final cleanHeadSha = cleanGitSha(gitHeadSha);
    final cleanGithubUrl = cleanRepoUrl(githubUrl);
    final cleanTags = sanitizeList(
      tags,
      fieldCaps['tag']!,
      maxTags,
      casefoldDedupe: true,
    ).take(maxTags).toList();
    final pid = _validateOwnerPid(ownerPid);
    final st = _validateOwnerStarttime(ownerStarttime);
    final billing = billingForAgent(
      cleanAgent,
      configPath: _configPath,
      environment: _environment,
      expectedUid: _expectedUid,
    );

    late final Row inserted;
    late final int now;
    _tx(db, (conn) {
      now = _now();
      final ts = _isoUtc(now);
      final workId = _insertWork(conn, {
        'title': cleanTitle,
        'topic': cleanTopic,
        'description': cleanDesc.isEmpty ? null : cleanDesc,
        'summary': null,
        'highlights_json': '[]',
        'tags_json': jsonEncode(cleanTags),
        'status': 'active',
        'outcome': null,
        'agent': cleanAgent,
        'model': cleanModel.isEmpty ? null : cleanModel,
        'client': cleanClient.isEmpty ? null : cleanClient,
        'language': cleanLang.isEmpty ? null : cleanLang,
        'started_at': ts,
        'updated_at': ts,
        'active_seconds': 0,
        'owner_pid': pid,
        'owner_starttime': st,
        'billing': billing.type,
        'billing_plan': billing.plan,
        'repo_name': cleanRepoName.isEmpty ? null : cleanRepoName,
        'repo_branch': cleanRepoBranch.isEmpty ? null : cleanRepoBranch,
        'git_base_sha': cleanBaseSha,
        'git_head_sha': cleanHeadSha,
        'github_url': cleanGithubUrl,
      });
      _addNote(conn, workId, ts, 'start');
      inserted = _row(conn, workId)!;
    });
    _fixWalModes();
    return _workMap(inserted, now);
  });

  /// Update an open work entry (title, topic, status, notes, highlights, tags, usage).
  Map<String, Object?> update({
    Object? workId,
    Object? title,
    Object? topic,
    Object? status,
    Object? note,
    Object? addHighlights,
    Object? addTags,
    Object? inputTokens,
    Object? outputTokens,
    Object? cacheReadTokens,
    Object? cacheWriteTokens,
    Object? reasoningTokens,
    Object? costUsd,
    Object? ownerPid,
    Object? ownerStarttime,
  }) => _guard((db) {
    if (status != null && status != 'active' && status != 'paused') {
      throw StoreError(
        'status must be "active" or "paused"; use work_finish to end a work.',
      );
    }
    final inTok = _parseTokens('input_tokens', inputTokens);
    final outTok = _parseTokens('output_tokens', outputTokens);
    final cacheReadTok = _parseTokens('cache_read_tokens', cacheReadTokens);
    final cacheWriteTok = _parseTokens('cache_write_tokens', cacheWriteTokens);
    final reasoningTok = _parseTokens('reasoning_tokens', reasoningTokens);
    final cost = _parseCost(costUsd);
    final cleanTitle = title != null
        ? sanitizeText(title, fieldCaps['title']!)
        : '';
    final cleanTopic = topic != null
        ? sanitizeText(topic, fieldCaps['topic']!)
        : '';
    final cleanNote = note != null
        ? sanitizeText(note, fieldCaps['note']!)
        : '';
    final newHighlights = sanitizeList(
      addHighlights,
      fieldCaps['highlight']!,
      maxHighlights,
    );
    final newTags = sanitizeList(
      addTags,
      fieldCaps['tag']!,
      maxTags,
      casefoldDedupe: true,
    );
    final muted = _readMuted();

    late final Row updated;
    late final int now;
    _tx(db, (conn) {
      now = _now();
      final ts = _isoUtc(now);
      final row = _resolve(conn, workId, ownerPid, ownerStarttime);
      _requireOpen(row);
      final id = row['id'] as String;
      if (muted.contains(topicKey(row['topic'])) ||
          (cleanTopic.isNotEmpty && muted.contains(topicKey(cleanTopic)))) {
        _deleteWorks(conn, [id]);
        throw TopicMuted();
      }
      final collectTokens = isTokenCollectionEnabled(
        row['agent'],
        client: row['client'],
      );
      final activeSeconds = _liveSeconds(row, now);
      final sets = <String, Object?>{
        'updated_at': ts,
        'active_seconds': activeSeconds,
      };
      if (cleanTitle.isNotEmpty) sets['title'] = cleanTitle;
      if (cleanTopic.isNotEmpty) sets['topic'] = cleanTopic;
      if (newHighlights.isNotEmpty) {
        sets['highlights_json'] = jsonEncode(
          mergeStringLists(
            _loadStringList(row['highlights_json']),
            newHighlights,
            maxHighlights,
            keepNewest: true,
            casefold: false,
          ),
        );
      }
      if (newTags.isNotEmpty) {
        sets['tags_json'] = jsonEncode(
          mergeStringLists(
            _loadStringList(row['tags_json']),
            newTags,
            maxTags,
            keepNewest: false,
            casefold: true,
          ),
        );
      }
      if (collectTokens && inTok != null) sets['input_tokens'] = inTok;
      if (collectTokens && outTok != null) sets['output_tokens'] = outTok;
      if (collectTokens &&
          cacheReadTok != null &&
          _worksColumns.contains('cache_read_tokens')) {
        sets['cache_read_tokens'] = cacheReadTok;
      }
      if (collectTokens &&
          cacheWriteTok != null &&
          _worksColumns.contains('cache_write_tokens')) {
        sets['cache_write_tokens'] = cacheWriteTok;
      }
      if (collectTokens &&
          reasoningTok != null &&
          _worksColumns.contains('reasoning_tokens')) {
        sets['reasoning_tokens'] = reasoningTok;
      }
      if (collectTokens && cost != null) sets['cost_usd'] = cost;

      String? statusNote;
      if (status == 'paused' && row['status'] == 'active') {
        sets['status'] = 'paused';
        sets['paused_at'] = ts;
        statusNote = 'pause';
      } else if (status == 'active' && row['status'] == 'paused') {
        sets['status'] = 'active';
        sets['paused_at'] = null;
        statusNote = 'resume';
      }

      final assignments = sets.keys.map((k) => '$k = ?').join(', ');
      conn.execute(
        'UPDATE works SET $assignments WHERE id = ?',
        [...sets.values, id],
      );
      if (statusNote != null) _addNote(conn, id, ts, statusNote);
      if (cleanNote.isNotEmpty) _addNote(conn, id, ts, 'note', cleanNote);
      updated = _row(conn, id)!;
    });
    return _workMap(updated, now);
  });

  /// Close an open work entry with a plain-language summary.
  Map<String, Object?> finish({
    Object? workId,
    required Object? summary,
    Object? highlights,
    Object? outcome = 'done',
    Object? durationMinutes,
    Object? inputTokens,
    Object? outputTokens,
    Object? cacheReadTokens,
    Object? cacheWriteTokens,
    Object? reasoningTokens,
    Object? costUsd,
    Object? ownerPid,
    Object? ownerStarttime,
    Object? repoName,
    Object? repoBranch,
    Object? gitBaseSha,
    Object? gitHeadSha,
    Object? githubUrl,
  }) => _guard((db) {
    final cleanSummary = sanitizeText(
      summary,
      fieldCaps['summary']!,
      multiline: true,
    );
    if (cleanSummary.isEmpty) {
      throw StoreError(
        'A summary is required: one to three plain sentences about what was done.',
      );
    }
    final resolvedOutcome = outcome ?? 'done';
    if (resolvedOutcome is! String || !finishOutcomes.contains(resolvedOutcome)) {
      throw StoreError('outcome must be "done", "partial" or "cancelled".');
    }
    final overrideSeconds = _parseDurationSeconds(durationMinutes);
    final inTok = _parseTokens('input_tokens', inputTokens);
    final outTok = _parseTokens('output_tokens', outputTokens);
    final cacheReadTok = _parseTokens('cache_read_tokens', cacheReadTokens);
    final cacheWriteTok = _parseTokens('cache_write_tokens', cacheWriteTokens);
    final reasoningTok = _parseTokens('reasoning_tokens', reasoningTokens);
    final cost = _parseCost(costUsd);
    final newHighlights = highlights != null
        ? sanitizeList(highlights, fieldCaps['highlight']!, maxHighlights)
        : null;
    final muted = _readMuted();

    late final Row finished;
    late final int now;
    _tx(db, (conn) {
      now = _now();
      final ts = _isoUtc(now);
      final row = _resolve(conn, workId, ownerPid, ownerStarttime);
      _requireOpen(row);
      final id = row['id'] as String;
      if (muted.contains(topicKey(row['topic']))) {
        _deleteWorks(conn, [id]);
        throw TopicMuted();
      }
      final collectTokens = isTokenCollectionEnabled(
        row['agent'],
        client: row['client'],
      );
      final sets = <String, Object?>{
        'summary': cleanSummary,
        'status': 'done',
        'outcome': resolvedOutcome,
        'ended_at': ts,
        'updated_at': ts,
        'paused_at': null,
        'active_seconds': overrideSeconds ?? _liveSeconds(row, now),
      };
      if (newHighlights != null && newHighlights.isNotEmpty) {
        sets['highlights_json'] = jsonEncode(
          newHighlights.take(maxHighlights).toList(),
        );
      }
      if (collectTokens && inTok != null) sets['input_tokens'] = inTok;
      if (collectTokens && outTok != null) sets['output_tokens'] = outTok;
      if (collectTokens &&
          cacheReadTok != null &&
          _worksColumns.contains('cache_read_tokens')) {
        sets['cache_read_tokens'] = cacheReadTok;
      }
      if (collectTokens &&
          cacheWriteTok != null &&
          _worksColumns.contains('cache_write_tokens')) {
        sets['cache_write_tokens'] = cacheWriteTok;
      }
      if (collectTokens &&
          reasoningTok != null &&
          _worksColumns.contains('reasoning_tokens')) {
        sets['reasoning_tokens'] = reasoningTok;
      }
      if (collectTokens && cost != null) sets['cost_usd'] = cost;
      if (repoName != null) {
        final cleanRn = sanitizeText(repoName, fieldCaps['repo_name']!);
        if (cleanRn.isNotEmpty) sets['repo_name'] = cleanRn;
      }
      if (repoBranch != null) {
        final cleanRb = sanitizeText(repoBranch, fieldCaps['repo_branch']!);
        if (cleanRb.isNotEmpty) sets['repo_branch'] = cleanRb;
      }
      if (gitBaseSha != null) {
        final cleanBs = cleanGitSha(gitBaseSha);
        if (cleanBs != null) sets['git_base_sha'] = cleanBs;
      }
      if (gitHeadSha != null) {
        final cleanHs = cleanGitSha(gitHeadSha);
        if (cleanHs != null) sets['git_head_sha'] = cleanHs;
      }
      if (githubUrl != null) {
        final cleanGu = cleanRepoUrl(githubUrl);
        if (cleanGu != null) sets['github_url'] = cleanGu;
      }

      final assignments = sets.keys.map((k) => '$k = ?').join(', ');
      conn.execute(
        'UPDATE works SET $assignments WHERE id = ?',
        [...sets.values, id],
      );
      _addNote(conn, id, ts, 'finish', resolvedOutcome);
      finished = _row(conn, id)!;
    });
    return _workMap(finished, now);
  });

  /// Log an already-finished task in a single call.
  Map<String, Object?> log(
    Object? title,
    Object? summary, {
    Object? topic,
    Object? highlights,
    Object? outcome = 'done',
    Object? agent,
    Object? model,
    Object? client,
    Object? startedAt,
    Object? endedAt,
    Object? durationMinutes = 5,
    Object? tags,
    Object? inputTokens,
    Object? outputTokens,
    Object? cacheReadTokens,
    Object? cacheWriteTokens,
    Object? reasoningTokens,
    Object? costUsd,
    Object? repoName,
    Object? repoBranch,
    Object? gitBaseSha,
    Object? gitHeadSha,
    Object? githubUrl,
    Object? ownerPid,
    Object? ownerStarttime,
  }) => _guard((db) {
    final cleanTitle = sanitizeText(title, fieldCaps['title']!);
    if (cleanTitle.isEmpty) {
      throw StoreError(
        'A title is required: say in plain words what the work was about.',
      );
    }
    final rawTopic = sanitizeText(topic, fieldCaps['topic']!);
    final cleanTopic = rawTopic.isEmpty ? defaultTopic : rawTopic;
    if (_readMuted().contains(topicKey(cleanTopic))) {
      throw TopicMuted();
    }
    final cleanSummary = sanitizeText(
      summary,
      fieldCaps['summary']!,
      multiline: true,
    );
    if (cleanSummary.isEmpty) {
      throw StoreError(
        'A summary is required: one to three plain sentences about what was done.',
      );
    }
    final resolvedOutcome = outcome ?? 'done';
    if (resolvedOutcome is! String || !finishOutcomes.contains(resolvedOutcome)) {
      throw StoreError('outcome must be "done", "partial" or "cancelled".');
    }
    final duration = _parseDurationSeconds(durationMinutes ?? 5)!;
    final inTok = _parseTokens('input_tokens', inputTokens);
    final outTok = _parseTokens('output_tokens', outputTokens);
    final cacheReadTok = _parseTokens('cache_read_tokens', cacheReadTokens);
    final cacheWriteTok = _parseTokens('cache_write_tokens', cacheWriteTokens);
    final reasoningTok = _parseTokens('reasoning_tokens', reasoningTokens);
    final cost = _parseCost(costUsd);
    final now = _now();

    late final int startTs;
    late final int endTs;
    late final int effectiveDuration;
    if (endedAt != null) {
      final parsedEnd = _parseUserTime(endedAt);
      if (parsedEnd > now + 60) {
        throw StoreError('ended_at lies in the future.');
      }
      endTs = parsedEnd < now ? parsedEnd : now;
      if (startedAt != null) {
        final parsedStart = _parseUserTime(startedAt);
        if (parsedStart > endTs) {
          throw StoreError('started_at must not be after ended_at.');
        }
        startTs = parsedStart;
        effectiveDuration = (endTs - startTs).clamp(0, maxDurationMinutes * 60);
      } else {
        startTs = endTs - duration;
        effectiveDuration = duration;
      }
    } else if (startedAt != null) {
      final parsedStart = _parseUserTime(startedAt);
      if (parsedStart > now + 60) {
        throw StoreError('started_at lies in the future.');
      }
      startTs = parsedStart < now ? parsedStart : now;
      final rawEnd = startTs + duration;
      endTs = rawEnd < now ? rawEnd : now;
      effectiveDuration = rawEnd > now
          ? (endTs - startTs).clamp(0, duration)
          : duration;
    } else {
      endTs = now;
      startTs = now - duration;
      effectiveDuration = duration;
    }

    final cleanAgentRaw = sanitizeText(agent, fieldCaps['agent']!);
    final cleanAgent = cleanAgentRaw.isEmpty ? null : agentLabel(cleanAgentRaw);
    final cleanModel = sanitizeText(model, fieldCaps['model']!);
    final cleanClient = sanitizeText(client, fieldCaps['client']!);
    final cleanRepoName = sanitizeText(repoName, fieldCaps['repo_name']!);
    final cleanRepoBranch = sanitizeText(repoBranch, fieldCaps['repo_branch']!);
    final cleanBaseSha = cleanGitSha(gitBaseSha);
    final cleanHeadSha = cleanGitSha(gitHeadSha);
    final cleanGithubUrl = cleanRepoUrl(githubUrl);
    final pid = _validateOwnerPid(ownerPid);
    final st = pid != null ? _validateOwnerStarttime(ownerStarttime) : null;
    final cleanHighlights = sanitizeList(
      highlights,
      fieldCaps['highlight']!,
      maxHighlights,
    ).take(maxHighlights).toList();
    final cleanTags = sanitizeList(
      tags,
      fieldCaps['tag']!,
      maxTags,
      casefoldDedupe: true,
    ).take(maxTags).toList();
    final billing = billingForAgent(
      cleanAgent,
      configPath: _configPath,
      environment: _environment,
      expectedUid: _expectedUid,
    );
    final collectTokens = isTokenCollectionEnabled(
      cleanAgent,
      client: cleanClient.isEmpty ? null : cleanClient,
    );

    late final Row inserted;
    _tx(db, (conn) {
      final workId = _insertWork(conn, {
        'title': cleanTitle,
        'topic': cleanTopic,
        'description': null,
        'summary': cleanSummary,
        'highlights_json': jsonEncode(cleanHighlights),
        'tags_json': jsonEncode(cleanTags),
        'status': 'done',
        'outcome': resolvedOutcome,
        'agent': cleanAgent,
        'model': cleanModel.isEmpty ? null : cleanModel,
        'client': cleanClient.isEmpty ? null : cleanClient,
        'language': null,
        'started_at': _isoUtc(startTs),
        'updated_at': _isoUtc(now),
        'ended_at': _isoUtc(endTs),
        'active_seconds': effectiveDuration,
        'paused_at': null,
        'input_tokens': collectTokens ? inTok : null,
        'output_tokens': collectTokens ? outTok : null,
        if (_worksColumns.contains('cache_read_tokens'))
          'cache_read_tokens': collectTokens ? cacheReadTok : null,
        if (_worksColumns.contains('cache_write_tokens'))
          'cache_write_tokens': collectTokens ? cacheWriteTok : null,
        if (_worksColumns.contains('reasoning_tokens'))
          'reasoning_tokens': collectTokens ? reasoningTok : null,
        'cost_usd': collectTokens ? cost : null,
        'owner_pid': pid,
        'owner_starttime': st,
        'billing': billing.type,
        'billing_plan': billing.plan,
        'repo_name': cleanRepoName.isEmpty ? null : cleanRepoName,
        'repo_branch': cleanRepoBranch.isEmpty ? null : cleanRepoBranch,
        'git_base_sha': cleanBaseSha,
        'git_head_sha': cleanHeadSha,
        'github_url': cleanGithubUrl,
      });
      _addNote(conn, workId, _isoUtc(startTs), 'start');
      _addNote(conn, workId, _isoUtc(endTs), 'finish', resolvedOutcome);
      inserted = _row(conn, workId)!;
    });
    _fixWalModes();
    return _workMap(inserted, now);
  });

  /// Whether token and cost collection is currently enabled for [agent] / [client].
  bool isTokenCollectionEnabled(Object? agent, {Object? client}) {
    final cfg = readConfig(
      configPath: _configPath,
      environment: _environment,
      expectedUid: _expectedUid,
    );
    if (cfg == null) return false;
    if (client != null &&
        client.toString().trim().isNotEmpty &&
        !tokenCollectionForAgent(client, config: cfg, readDisk: false, isClient: true)) {
      return false;
    }
    if (agent != null &&
        agent.toString().trim().isNotEmpty &&
        !tokenCollectionForAgent(agent, config: cfg, readDisk: false, isClient: false)) {
      return false;
    }
    return true;
  }

  static bool _sameCanonicalAgent(Object? target, Object? candidate) {
    final targetKey = agentKey(target) ?? normalizeAgentSlug(target);
    final candidateKey = agentKey(candidate) ?? normalizeAgentSlug(candidate);
    if (targetKey != null && candidateKey != null) {
      return targetKey == candidateKey;
    }
    final tLabel = (agentLabel(target) ?? '').trim().toLowerCase();
    final cLabel = (agentLabel(candidate) ?? '').trim().toLowerCase();
    return tLabel.isNotEmpty && tLabel == cLabel;
  }

  bool _hasSessionLinksTable(Database db) => db
      .select(
        "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'session_links' LIMIT 1",
      )
      .isNotEmpty;

  /// Return stored `(file_mtime_ms, file_size)` for [sessionKey], or `null`.
  ({int? mtimeMs, int? size})? sessionLinkMeta(String sessionKey) => _guard((db) {
    if (!_sessionKeyRe.hasMatch(sessionKey)) return null;
    if (!_hasSessionLinksTable(db)) return null;
    final rows = db.select(
      'SELECT file_mtime_ms, file_size FROM session_links WHERE session_key = ?',
      [sessionKey],
    );
    if (rows.isEmpty) return null;
    final row = rows.first;
    return (
      mtimeMs: (row['file_mtime_ms'] as num?)?.toInt(),
      size: (row['file_size'] as num?)?.toInt(),
    );
  });

  /// Persist session-level usage linked by an opaque [sessionKey] so growing
  /// multi-turn sessions update their assigned work instead of duplicating or
  /// drifting across overlapping tasks.
  Map<String, Object?>? attachSessionUsage({
    required String sessionKey,
    required String agent,
    required int startSec,
    required int endSec,
    Object? inputTokens,
    Object? outputTokens,
    Object? cacheReadTokens,
    Object? cacheWriteTokens,
    Object? reasoningTokens,
    Object? costUsd,
    int? fileMtimeMs,
    int? fileSize,
    int toleranceSec = 120,
  }) => _guard((db) {
    if (!_sessionKeyRe.hasMatch(sessionKey)) return null;
    final inTok = _parseTokens('input_tokens', inputTokens);
    final outTok = _parseTokens('output_tokens', outputTokens);
    final cacheReadTok = _parseTokens('cache_read_tokens', cacheReadTokens);
    final cacheWriteTok = _parseTokens('cache_write_tokens', cacheWriteTokens);
    final reasoningTok = _parseTokens('reasoning_tokens', reasoningTokens);
    final cost = _parseCost(costUsd);
    if (inTok == null &&
        outTok == null &&
        cacheReadTok == null &&
        cacheWriteTok == null &&
        reasoningTok == null &&
        cost == null) {
      return null;
    }

    final cleanAgentRaw = sanitizeText(agent, fieldCaps['agent']!);
    if (cleanAgentRaw.isEmpty) return null;
    if (!isTokenCollectionEnabled(cleanAgentRaw)) return null;

    if (!_hasSessionLinksTable(db)) {
      return attachUsageByWindow(
        agent: cleanAgentRaw,
        startSec: startSec,
        endSec: endSec,
        inputTokens: inTok,
        outputTokens: outTok,
        cacheReadTokens: cacheReadTok,
        cacheWriteTokens: cacheWriteTok,
        reasoningTokens: reasoningTok,
        costUsd: cost,
        toleranceSec: toleranceSec,
      );
    }

    final agentSlug = agentKey(cleanAgentRaw) ?? normalizeAgentSlug(cleanAgentRaw) ?? cleanAgentRaw.toLowerCase();
    final lo = startSec <= endSec ? startSec : endSec;
    final hi = startSec <= endSec ? endSec : startSec;
    final loIso = _isoUtc(lo - toleranceSec);
    final hiIso = _isoUtc(hi + toleranceSec);
    final now = _now();
    final ts = _isoUtc(now);

    Map<String, Object?>? applyAggregated(Database conn, String workId) {
      final agg = conn.select(
        'SELECT '
        'SUM(input_tokens) AS itok, '
        'SUM(output_tokens) AS otok, '
        'SUM(cache_read_tokens) AS crtok, '
        'SUM(cache_write_tokens) AS cwtok, '
        'SUM(reasoning_tokens) AS rtok, '
        'SUM(cost_usd) AS cost '
        'FROM session_links WHERE work_id = ?',
        [workId],
      ).first;
      final sets = <String, Object?>{};
      if (agg['itok'] is num) sets['input_tokens'] = (agg['itok'] as num).toInt();
      if (agg['otok'] is num) sets['output_tokens'] = (agg['otok'] as num).toInt();
      if (_worksColumns.contains('cache_read_tokens') && agg['crtok'] is num) {
        sets['cache_read_tokens'] = (agg['crtok'] as num).toInt();
      }
      if (_worksColumns.contains('cache_write_tokens') && agg['cwtok'] is num) {
        sets['cache_write_tokens'] = (agg['cwtok'] as num).toInt();
      }
      if (_worksColumns.contains('reasoning_tokens') && agg['rtok'] is num) {
        sets['reasoning_tokens'] = (agg['rtok'] as num).toInt();
      }
      if (agg['cost'] is num && (agg['cost'] as num).isFinite) {
        sets['cost_usd'] = double.parse((agg['cost'] as num).toDouble().toStringAsFixed(6));
      }
      if (sets.isEmpty) return null;
      final assignments = sets.keys.map((k) => '$k = ?').join(', ');
      conn.execute(
        'UPDATE works SET $assignments WHERE id = ?',
        [...sets.values, workId],
      );
      final updated = _row(conn, workId);
      return updated == null ? null : _workMap(updated, now);
    }

    Map<String, Object?>? result;
    _tx(db, (conn) {
      final existingRows = conn.select(
        'SELECT * FROM session_links WHERE session_key = ?',
        [sessionKey],
      );
      if (existingRows.isNotEmpty) {
        final link = existingRows.first;
        final workId = link['work_id'] as String;
        final workRow = _row(conn, workId);
        if (workRow != null) {
          if (!isTokenCollectionEnabled(workRow['agent'], client: workRow['client'])) {
            return;
          }
          final sameUsage =
              link['input_tokens'] == inTok &&
              link['output_tokens'] == outTok &&
              link['cache_read_tokens'] == cacheReadTok &&
              link['cache_write_tokens'] == cacheWriteTok &&
              link['reasoning_tokens'] == reasoningTok &&
              link['cost_usd'] == cost;
          if (sameUsage) {
            if (link['file_mtime_ms'] != fileMtimeMs ||
                link['file_size'] != fileSize) {
              conn.execute(
                'UPDATE session_links SET file_mtime_ms = ?, file_size = ?, updated_at = ? '
                'WHERE session_key = ?',
                [fileMtimeMs, fileSize, ts, sessionKey],
              );
            }
            return;
          }
          conn.execute(
            'UPDATE session_links SET '
            'input_tokens = ?, output_tokens = ?, cache_read_tokens = ?, '
            'cache_write_tokens = ?, reasoning_tokens = ?, cost_usd = ?, '
            'file_mtime_ms = ?, file_size = ?, updated_at = ? '
            'WHERE session_key = ?',
            [
              inTok,
              outTok,
              cacheReadTok,
              cacheWriteTok,
              reasoningTok,
              cost,
              fileMtimeMs,
              fileSize,
              ts,
              sessionKey,
            ],
          );
          result = applyAggregated(conn, workId);
          return;
        }
        // Stale link whose work was removed: clean up and fall through to match.
        conn.execute('DELETE FROM session_links WHERE session_key = ?', [sessionKey]);
      }

      final windowRows = conn.select(
        'SELECT * FROM works '
        "WHERE COALESCE(client, '') != ? "
        'AND started_at <= ? AND COALESCE(ended_at, updated_at) >= ? '
        'ORDER BY started_at DESC LIMIT 100',
        [manualEntryClient, hiIso, loIso],
      );
      final candidates = windowRows
          .where((row) =>
              _sameCanonicalAgent(cleanAgentRaw, row['agent'] ?? row['client']) &&
              isTokenCollectionEnabled(row['agent'], client: row['client']))
          .toList();
      if (candidates.isEmpty) return;

      // Legacy adoption: check unlinked overlapping candidates that already
      // carry token counts (from pre-v5 window attachment).
      var hasUnlinkedPopulated = false;
      for (final row in candidates) {
        final hasAnyRowTok =
            row['input_tokens'] != null ||
            row['output_tokens'] != null ||
            (_worksColumns.contains('cache_read_tokens') && row['cache_read_tokens'] != null) ||
            (_worksColumns.contains('cache_write_tokens') && row['cache_write_tokens'] != null) ||
            (_worksColumns.contains('reasoning_tokens') && row['reasoning_tokens'] != null);
        if (!hasAnyRowTok) continue;
        final workId = row['id'] as String;
        final linked = conn.select(
          'SELECT COUNT(*) AS c FROM session_links WHERE work_id = ?',
          [workId],
        ).first['c'] as int;
        if (linked > 0) continue;

        final sameInOut =
            row['input_tokens'] == inTok && row['output_tokens'] == outTok;
        final costOk = cost == null || row['cost_usd'] == null || row['cost_usd'] == cost;
        if (!sameInOut || !costOk) {
          hasUnlinkedPopulated = true;
          continue;
        }

        conn.execute(
          'INSERT INTO session_links '
          '(session_key, agent, work_id, input_tokens, output_tokens, '
          'cache_read_tokens, cache_write_tokens, reasoning_tokens, cost_usd, '
          'file_mtime_ms, file_size, updated_at) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
          [
            sessionKey,
            agentSlug,
            workId,
            inTok,
            outTok,
            cacheReadTok,
            cacheWriteTok,
            reasoningTok,
            cost,
            fileMtimeMs,
            fileSize,
            ts,
          ],
        );
        final needsBackfill =
            (_worksColumns.contains('cache_read_tokens') &&
                row['cache_read_tokens'] == null &&
                cacheReadTok != null) ||
            (_worksColumns.contains('cache_write_tokens') &&
                row['cache_write_tokens'] == null &&
                cacheWriteTok != null) ||
            (_worksColumns.contains('reasoning_tokens') &&
                row['reasoning_tokens'] == null &&
                reasoningTok != null) ||
            (row['cost_usd'] == null && cost != null);
        if (needsBackfill) {
          result = applyAggregated(conn, workId);
        }
        return;
      }

      // If an unlinked overlapping work already has tokens, a pre-v5 session
      // may have grown before upgrade — do NOT assign it to another empty work.
      if (hasUnlinkedPopulated) return;

      // Fresh match: pick closest overlapping work with no tokens yet.
      final targetMid = (lo + hi) ~/ 2;
      Row? best;
      var bestDist = 1 << 60;
      for (final row in candidates) {
        final hasAnyRowTok =
            row['input_tokens'] != null ||
            row['output_tokens'] != null ||
            (_worksColumns.contains('cache_read_tokens') && row['cache_read_tokens'] != null) ||
            (_worksColumns.contains('cache_write_tokens') && row['cache_write_tokens'] != null) ||
            (_worksColumns.contains('reasoning_tokens') && row['reasoning_tokens'] != null);
        if (hasAnyRowTok) continue;
        final wStart = _parseIsoUtc(row['started_at']?.toString()) ?? lo;
        final wEnd =
            _parseIsoUtc((row['ended_at'] ?? row['updated_at'])?.toString()) ?? wStart;
        final dist = (((wStart + wEnd) ~/ 2) - targetMid).abs();
        if (best == null || dist < bestDist) {
          best = row;
          bestDist = dist;
        }
      }
      if (best == null) return;

      final workId = best['id'] as String;
      conn.execute(
        'INSERT INTO session_links '
        '(session_key, agent, work_id, input_tokens, output_tokens, '
        'cache_read_tokens, cache_write_tokens, reasoning_tokens, cost_usd, '
        'file_mtime_ms, file_size, updated_at) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        [
          sessionKey,
          agentSlug,
          workId,
          inTok,
          outTok,
          cacheReadTok,
          cacheWriteTok,
          reasoningTok,
          cost,
          fileMtimeMs,
          fileSize,
          ts,
        ],
      );
      result = applyAggregated(conn, workId);
    });
    if (result != null) _fixWalModes();
    return result;
  });

  ({bool matched, Map<String, Object?>? work}) _attachUsageByWindowInternal({
    required String agent,
    required int startSec,
    required int endSec,
    Object? inputTokens,
    Object? outputTokens,
    Object? cacheReadTokens,
    Object? cacheWriteTokens,
    Object? reasoningTokens,
    Object? costUsd,
    int toleranceSec = 120,
    bool overwrite = false,
  }) => _guard((db) {
    final inTok = _parseTokens('input_tokens', inputTokens);
    final outTok = _parseTokens('output_tokens', outputTokens);
    final cacheReadTok = _parseTokens('cache_read_tokens', cacheReadTokens);
    final cacheWriteTok = _parseTokens('cache_write_tokens', cacheWriteTokens);
    final reasoningTok = _parseTokens('reasoning_tokens', reasoningTokens);
    final cost = _parseCost(costUsd);
    if (inTok == null &&
        outTok == null &&
        cacheReadTok == null &&
        cacheWriteTok == null &&
        reasoningTok == null &&
        cost == null) {
      return (matched: false, work: null);
    }

    final cleanAgentRaw = sanitizeText(agent, fieldCaps['agent']!);
    if (cleanAgentRaw.isEmpty) return (matched: false, work: null);
    if (!isTokenCollectionEnabled(cleanAgentRaw)) return (matched: false, work: null);

    final lo = startSec <= endSec ? startSec : endSec;
    final hi = startSec <= endSec ? endSec : startSec;
    final loIso = _isoUtc(lo - toleranceSec);
    final hiIso = _isoUtc(hi + toleranceSec);

    final windowRows = db.select(
      'SELECT * FROM works '
      'WHERE started_at <= ? AND COALESCE(ended_at, updated_at) >= ? '
      'ORDER BY started_at DESC LIMIT 100',
      [hiIso, loIso],
    );
    final candidates = windowRows
        .where((row) =>
            _sameCanonicalAgent(cleanAgentRaw, row['agent'] ?? row['client']) &&
            isTokenCollectionEnabled(row['agent'], client: row['client']))
        .toList();
    if (candidates.isEmpty) return (matched: false, work: null);

    final hasCrCol = _worksColumns.contains('cache_read_tokens');
    final hasCwCol = _worksColumns.contains('cache_write_tokens');
    final hasRCol = _worksColumns.contains('reasoning_tokens');

    if (!overwrite) {
      for (final row in candidates) {
        final inOk = inTok == null || row['input_tokens'] == inTok;
        final outOk = outTok == null || row['output_tokens'] == outTok;
        final crOk = !hasCrCol || cacheReadTok == null || row['cache_read_tokens'] == cacheReadTok;
        final cwOk = !hasCwCol || cacheWriteTok == null || row['cache_write_tokens'] == cacheWriteTok;
        final rOk = !hasRCol || reasoningTok == null || row['reasoning_tokens'] == reasoningTok;
        final costOk = cost == null || row['cost_usd'] == cost;
        final samePresent =
            (inTok != null && row['input_tokens'] == inTok) ||
            (outTok != null && row['output_tokens'] == outTok) ||
            (hasCrCol && cacheReadTok != null && row['cache_read_tokens'] == cacheReadTok) ||
            (hasCwCol && cacheWriteTok != null && row['cache_write_tokens'] == cacheWriteTok) ||
            (hasRCol && reasoningTok != null && row['reasoning_tokens'] == reasoningTok) ||
            (cost != null && row['cost_usd'] == cost);
        if (samePresent && inOk && outOk && crOk && cwOk && rOk && costOk) {
          return (matched: true, work: null);
        }
      }
    }

    final targetMid = (lo + hi) ~/ 2;
    Row? best;
    var bestMissing = false;
    var bestDist = 1 << 60;
    for (final row in candidates) {
      final needsUpdate =
          overwrite ||
          (inTok != null && row['input_tokens'] == null) ||
          (outTok != null && row['output_tokens'] == null) ||
          (hasCrCol && cacheReadTok != null && row['cache_read_tokens'] == null) ||
          (hasCwCol && cacheWriteTok != null && row['cache_write_tokens'] == null) ||
          (hasRCol && reasoningTok != null && row['reasoning_tokens'] == null) ||
          (cost != null && row['cost_usd'] == null);
      if (!needsUpdate) continue;
      final hasNone =
          row['input_tokens'] == null &&
          row['output_tokens'] == null &&
          (!hasCrCol || row['cache_read_tokens'] == null) &&
          (!hasCwCol || row['cache_write_tokens'] == null) &&
          (!hasRCol || row['reasoning_tokens'] == null);
      final wStart = _parseIsoUtc(row['started_at']?.toString()) ?? lo;
      final wEnd =
          _parseIsoUtc((row['ended_at'] ?? row['updated_at'])?.toString()) ?? wStart;
      final dist = (((wStart + wEnd) ~/ 2) - targetMid).abs();
      if (best == null ||
          (hasNone && !bestMissing) ||
          (hasNone == bestMissing && dist < bestDist)) {
        best = row;
        bestMissing = hasNone;
        bestDist = dist;
      }
    }
    if (best == null) return (matched: false, work: null);

    final sets = <String, Object?>{};
    if (inTok != null && (overwrite || best['input_tokens'] == null)) {
      sets['input_tokens'] = inTok;
    }
    if (outTok != null && (overwrite || best['output_tokens'] == null)) {
      sets['output_tokens'] = outTok;
    }
    if (cacheReadTok != null &&
        hasCrCol &&
        (overwrite || best['cache_read_tokens'] == null)) {
      sets['cache_read_tokens'] = cacheReadTok;
    }
    if (cacheWriteTok != null &&
        hasCwCol &&
        (overwrite || best['cache_write_tokens'] == null)) {
      sets['cache_write_tokens'] = cacheWriteTok;
    }
    if (reasoningTok != null &&
        hasRCol &&
        (overwrite || best['reasoning_tokens'] == null)) {
      sets['reasoning_tokens'] = reasoningTok;
    }
    if (cost != null && (overwrite || best['cost_usd'] == null)) {
      sets['cost_usd'] = cost;
    }
    if (sets.isEmpty) return (matched: true, work: null);

    final now = _now();
    final workId = best['id'] as String;
    late final Row updated;
    _tx(db, (conn) {
      final assignments = sets.keys.map((k) => '$k = ?').join(', ');
      conn.execute(
        'UPDATE works SET $assignments WHERE id = ?',
        [...sets.values, workId],
      );
      updated = _row(conn, workId)!;
    });
    _fixWalModes();
    return (matched: true, work: _workMap(updated, now));
  });

  /// Attach reported token/cost usage to an existing work whose active window
  /// overlaps `[startSec, endSec]` for [agent]. Returns the updated work map
  /// or `null` if no matching work needed an update.
  Map<String, Object?>? attachUsageByWindow({
    required String agent,
    required int startSec,
    required int endSec,
    Object? inputTokens,
    Object? outputTokens,
    Object? cacheReadTokens,
    Object? cacheWriteTokens,
    Object? reasoningTokens,
    Object? costUsd,
    int toleranceSec = 120,
    bool overwrite = false,
  }) => _attachUsageByWindowInternal(
    agent: agent,
    startSec: startSec,
    endSec: endSec,
    inputTokens: inputTokens,
    outputTokens: outputTokens,
    cacheReadTokens: cacheReadTokens,
    cacheWriteTokens: cacheWriteTokens,
    reasoningTokens: reasoningTokens,
    costUsd: costUsd,
    toleranceSec: toleranceSec,
    overwrite: overwrite,
  ).work;

  /// Record externally captured usage (e.g. from an ACP runner) by attaching
  /// it to an overlapping work or logging a completed entry when missing.
  Map<String, Object?> recordExternalUsage({
    required String agent,
    required String title,
    String? topic,
    String? summary,
    String? model,
    String? client,
    int? startSec,
    int? endSec,
    Object? inputTokens,
    Object? outputTokens,
    Object? cacheReadTokens,
    Object? cacheWriteTokens,
    Object? reasoningTokens,
    Object? costUsd,
    String? outcome,
    bool createIfMissing = true,
  }) {
    if (!isTokenCollectionEnabled(agent, client: client)) {
      return <String, Object?>{
        'matched': false,
        'created': false,
        'skipped': true,
        'work': null,
      };
    }
    if (endSec != null) {
      final attached = _attachUsageByWindowInternal(
        agent: agent,
        startSec: startSec ?? (endSec - 60),
        endSec: endSec,
        inputTokens: inputTokens,
        outputTokens: outputTokens,
        cacheReadTokens: cacheReadTokens,
        cacheWriteTokens: cacheWriteTokens,
        reasoningTokens: reasoningTokens,
        costUsd: costUsd,
      );
      if (attached.matched) {
        return <String, Object?>{
          'matched': true,
          'created': false,
          'work': attached.work,
        };
      }
    }
    if (!createIfMissing) {
      return <String, Object?>{
        'matched': false,
        'created': false,
        'work': null,
      };
    }

    final now = _now();
    final rawStart = startSec ?? (now - 60);
    final rawEnd = endSec ?? now;
    final clampedStart = rawStart < now ? rawStart : now;
    final clampedEnd = rawEnd >= clampedStart ? rawEnd : clampedStart;
    final durationMinutes = ((clampedEnd - clampedStart) / 60).round().clamp(1, 10080);

    final cleanAgentRaw = sanitizeText(agent, fieldCaps['agent']!);
    final cleanAgent = cleanAgentRaw.isEmpty ? 'Assistant' : agentLabel(cleanAgentRaw);
    final cleanSummary = sanitizeText(summary, fieldCaps['summary']!, multiline: true);
    final resolvedSummary =
        cleanSummary.isEmpty ? 'Completed task via $cleanAgent.' : cleanSummary;

    try {
      final created = log(
        title,
        resolvedSummary,
        topic: topic,
        outcome: outcome ?? 'done',
        durationMinutes: durationMinutes,
        startedAt: _isoUtc(clampedStart),
        agent: cleanAgent,
        model: model,
        client: client,
        inputTokens: inputTokens,
        outputTokens: outputTokens,
        cacheReadTokens: cacheReadTokens,
        cacheWriteTokens: cacheWriteTokens,
        reasoningTokens: reasoningTokens,
        costUsd: costUsd,
      );
      return <String, Object?>{
        'matched': false,
        'created': true,
        'work': created,
      };
    } on TopicMuted {
      return <String, Object?>{
        'matched': false,
        'created': false,
        'muted': true,
        'work': null,
      };
    }
  }

  /// GUI-only transactional edit of a finished work's title and summary.
  ///
  /// Not exposed over MCP so agent ownership and write-only rules stay intact.
  Map<String, Object?> editFinishedWork(
    Object? workId, {
    required Object? title,
    required Object? summary,
    String? expectedUpdatedAt,
    int? expectedRevision,
  }) => _guard((db) {
    if (workId is! String || !_workIdRe.hasMatch(workId)) {
      throw StoreError('Unknown work id.');
    }
    final cleanTitle = sanitizeText(title, fieldCaps['title']!);
    if (cleanTitle.isEmpty) {
      throw StoreError(
        'A title is required: say in plain words what the work was about.',
      );
    }
    final cleanSummary = sanitizeText(
      summary,
      fieldCaps['summary']!,
      multiline: true,
    );
    if (cleanSummary.isEmpty) {
      throw StoreError(
        'A summary is required: one to three plain sentences about what was done.',
      );
    }

    late final Row updated;
    late final int now;
    _tx(db, (conn) {
      final row = _row(conn, workId);
      if (row == null) {
        throw StoreError('This task no longer exists.');
      }
      if (row['status'] != 'done') {
        throw StoreError('Only finished tasks can be edited.');
      }
      if (expectedUpdatedAt != null &&
          row['updated_at']?.toString() != expectedUpdatedAt) {
        throw StoreError(
          'This task was changed elsewhere. Refresh and try again.',
        );
      }
      if (expectedRevision != null &&
          _worksColumns.contains('revision') &&
          ((row['revision'] as num?)?.toInt() ?? 0) != expectedRevision) {
        throw StoreError(
          'This task was changed elsewhere. Refresh and try again.',
        );
      }
      now = _now();
      final ts = _isoUtc(now);
      if (_worksColumns.contains('revision')) {
        conn.execute(
          'UPDATE works SET title = ?, summary = ?, updated_at = ?, '
          'revision = COALESCE(revision, 0) + 1 WHERE id = ?',
          [cleanTitle, cleanSummary, ts, workId],
        );
      } else {
        conn.execute(
          'UPDATE works SET title = ?, summary = ?, updated_at = ? WHERE id = ?',
          [cleanTitle, cleanSummary, ts, workId],
        );
      }
      updated = _row(conn, workId)!;
    });
    _fixWalModes();
    _refreshGroups();
    return _withGroup(_workMap(updated, now), updated);
  });

  /// GUI-only transactional deletion of a single finished work entry and its notes.
  ///
  /// Uses `PRAGMA secure_delete = ON` and truncates the WAL afterwards.
  /// Not exposed over MCP.
  bool deleteFinishedWork(
    Object? workId, {
    bool confirm = false,
    String? expectedUpdatedAt,
    int? expectedRevision,
  }) => _guard((db) {
    if (!confirm) {
      throw StoreError('Deleting a task needs confirm=true.');
    }
    if (workId is! String || !_workIdRe.hasMatch(workId)) {
      throw StoreError('Unknown work id.');
    }
    db.execute('PRAGMA secure_delete = ON');
    late final int deleted;
    try {
      deleted = _tx(db, (conn) {
        final row = _row(conn, workId);
        if (row == null) return 0;
        if (row['status'] != 'done') {
          throw StoreError('Only finished tasks can be deleted.');
        }
        if (expectedUpdatedAt != null &&
            row['updated_at']?.toString() != expectedUpdatedAt) {
          throw StoreError(
            'This task was changed elsewhere. Refresh and try again.',
          );
        }
        if (expectedRevision != null &&
            _worksColumns.contains('revision') &&
            ((row['revision'] as num?)?.toInt() ?? 0) != expectedRevision) {
          throw StoreError(
            'This task was changed elsewhere. Refresh and try again.',
          );
        }
        return _deleteWorks(conn, [workId]);
      });
    } finally {
      db.execute('PRAGMA secure_delete = OFF');
    }
    if (deleted > 0) {
      lastWalTruncated = _checkpointTruncate(db, timeoutMs: 250);
    }
    return deleted > 0;
  });

  /// Fetch one work entry by id (including its `notes`), or `null`.
  Map<String, Object?>? get(Object? workId) => _guard((db) {
    if (workId is! String || !_workIdRe.hasMatch(workId)) return null;
    final now = _now();
    final row = _row(db, workId);
    if (row == null) return null;
    final notes = db.select(
      'SELECT ts, kind, text FROM notes WHERE work_id = ? ORDER BY id LIMIT ?',
      [workId, notesPerWork],
    );
    final work = _workMap(row, now);
    work['notes'] = notes
        .map((n) => <String, Object?>{
          'ts': n['ts'],
          'kind': n['kind'],
          'text': n['text'],
        })
        .toList();
    return work;
  });

  ({
    int? days,
    int? cutoff,
    List<String> where,
    List<Object?> params,
    String? topicFilter,
    String? agentFilter,
    String? groupFilter,
  }) _buildWindow({
    required Object? days,
    Object? day,
    required Object? topic,
    required Object? agent,
    Object? group,
    Object? query,
    bool includeRepo = true,
    required int now,
    required bool allowAll,
  }) {
    final where = <String>[];
    final params = <Object?>[];
    int? resolvedDays;
    int? cutoff;
    final dayBounds = _parseLocalDayBounds(day);
    if (dayBounds != null) {
      where.add(
        "started_at < ? AND (started_at >= ? OR ("
        "CASE "
        "WHEN status = 'active' THEN ? "
        "WHEN status = 'paused' THEN COALESCE(paused_at, updated_at, started_at) "
        "ELSE COALESCE(ended_at, updated_at, started_at) "
        "END"
        ") > ?)",
      );
      params.addAll([
        dayBounds.endIso,
        dayBounds.startIso,
        _isoUtc(now),
        dayBounds.startIso,
      ]);
    } else if (allowAll && days == null) {
      where.add('1');
    } else {
      resolvedDays = _clampInt(days, 1, maxDays, 7);
      cutoff = now - resolvedDays * 86400;
      where.add(
        "(status IN ('active','paused') OR COALESCE(ended_at, updated_at) >= ?)",
      );
      params.add(_isoUtc(cutoff));
    }
    final cleanTopic = topic != null ? sanitizeText(topic, fieldCaps['topic']!) : '';
    String? topicFilter;
    if (cleanTopic.isNotEmpty) {
      where.add('aim_topic_loose(topic) = ?');
      params.add(topicLoose(cleanTopic));
      topicFilter = cleanTopic;
    }
    final cleanAgent = agent != null ? sanitizeText(agent, fieldCaps['agent']!) : '';
    String? agentFilter;
    if (cleanAgent.isNotEmpty) {
      where.add('agent = ? COLLATE NOCASE');
      params.add(cleanAgent);
      agentFilter = cleanAgent;
    }
    String? groupFilter;
    if (group != null) {
      if (group is! String || (group.isNotEmpty && !groupIdRe.hasMatch(group))) {
        throw StoreError(
          'group must be a group id such as "coding" or "uncategorised".',
        );
      }
      if (group.isNotEmpty && !groupResolver.groups.knows(group)) {
        throw StoreError('Unknown group: $group.');
      }
      if (group.isNotEmpty) {
        where.add('aim_group(topic, title, agent) = ?');
        params.add(group);
        groupFilter = group;
      }
    }
    final cleanQuery = query != null ? sanitizeText(query, fieldCaps['query']!) : '';
    if (cleanQuery.isNotEmpty) {
      final escaped = cleanQuery
          .replaceAll(r'\', r'\\')
          .replaceAll('%', r'\%')
          .replaceAll('_', r'\_');
      final pattern = '%$escaped%';
      final clauses = <String>[
        "COALESCE(title,'') LIKE ? ESCAPE '\\'",
        "COALESCE(topic,'') LIKE ? ESCAPE '\\'",
        "COALESCE(summary,'') LIKE ? ESCAPE '\\'",
        "aim_highlights_text(highlights_json) LIKE ? ESCAPE '\\'",
        "COALESCE(agent,'') LIKE ? ESCAPE '\\'",
        if (includeRepo && _worksColumns.contains('repo_name'))
          "COALESCE(repo_name,'') LIKE ? ESCAPE '\\'",
      ];
      where.add('(${clauses.join(' OR ')})');
      for (var i = 0; i < clauses.length; i++) {
        params.add(pattern);
      }
    }
    return (
      days: resolvedDays,
      cutoff: cutoff,
      where: where,
      params: params,
      topicFilter: topicFilter,
      agentFilter: agentFilter,
      groupFilter: groupFilter,
    );
  }

  /// List works matching optional filters (`days`, `day`, `topic`, `agent`, `group`,
  /// `status`, `query`, `limit`, and cursor `beforeStartedAt` + `beforeId`).
  /// Each work carries its computed `group` id.
  List<Map<String, Object?>> list({
    Object? days = 7,
    Object? day,
    Object? topic,
    Object? agent,
    Object? group,
    Object? status = 'all',
    Object? query,
    bool includeRepo = true,
    Object? limit = 20,
    String? beforeStartedAt,
    String? beforeId,
  }) => _guard((db) {
    const statusMap = <String, List<String>?>{
      'all': null,
      'active': ['active'],
      'paused': ['paused'],
      'done': ['done'],
      'completed': ['done'],
      'open': ['active', 'paused'],
    };
    final key = status ?? 'all';
    if (key is! String || !statusMap.containsKey(key)) {
      throw StoreError('status must be "active", "paused", "done" or "all".');
    }
    if (beforeStartedAt != null || beforeId != null) {
      if (beforeStartedAt == null ||
          beforeStartedAt.isEmpty ||
          beforeId == null ||
          beforeId.isEmpty ||
          !_workIdRe.hasMatch(beforeId)) {
        throw StoreError('Invalid pagination cursor.');
      }
    }
    final effectiveLimit = _clampInt(limit, 1, maxLimit, 20);
    final now = _now();
    _refreshGroups();
    final win = _buildWindow(
      days: days,
      day: day,
      topic: topic,
      agent: agent,
      group: group,
      query: query,
      includeRepo: includeRepo,
      now: now,
      allowAll: false,
    );
    final where = List<String>.from(win.where);
    final params = List<Object?>.from(win.params);

    final statuses = statusMap[key];
    if (statuses != null) {
      final marks = List<String>.filled(statuses.length, '?').join(', ');
      where.add('status IN ($marks)');
      params.addAll(statuses);
    }

    if (beforeStartedAt != null && beforeId != null) {
      where.add('(started_at < ? OR (started_at = ? AND id < ?))');
      params.addAll([beforeStartedAt, beforeStartedAt, beforeId]);
    }

    params.add(effectiveLimit);
    final rows = db.select(
      'SELECT * FROM works WHERE ${where.join(' AND ')} '
      'ORDER BY started_at DESC, id DESC LIMIT ?',
      params,
    );
    return rows.map((r) => _withGroup(_workMap(r, now), r)).toList();
  });

  /// Count works matching optional filters without row limit (used to surface
  /// truncation when more works match than [list] returns).
  int countWorks({
    Object? days = 7,
    Object? day,
    Object? topic,
    Object? agent,
    Object? group,
    Object? status = 'all',
    Object? query,
    bool includeRepo = true,
  }) => _guard((db) {
    const statusMap = <String, List<String>?>{
      'all': null,
      'active': ['active'],
      'paused': ['paused'],
      'done': ['done'],
      'completed': ['done'],
      'open': ['active', 'paused'],
    };
    final key = status ?? 'all';
    if (key is! String || !statusMap.containsKey(key)) {
      throw StoreError('status must be "active", "paused", "done" or "all".');
    }
    final now = _now();
    _refreshGroups();
    final win = _buildWindow(
      days: days,
      day: day,
      topic: topic,
      agent: agent,
      group: group,
      query: query,
      includeRepo: includeRepo,
      now: now,
      allowAll: false,
    );
    final where = List<String>.from(win.where);
    final params = List<Object?>.from(win.params);

    final statuses = statusMap[key];
    if (statuses != null) {
      final marks = List<String>.filled(statuses.length, '?').join(', ');
      where.add('status IN ($marks)');
      params.addAll(statuses);
    }

    final rows = db.select(
      'SELECT COUNT(*) AS c FROM works WHERE ${where.join(' AND ')}',
      params,
    );
    return rows.isEmpty ? 0 : (rows.first['c'] as num?)?.toInt() ?? 0;
  });

  /// Aggregated data-reception summary per canonical agent ID, excluding manual Quick Notes.
  Map<String, AgentActivitySummary> agentActivitySummary() => _guard((db) {
    final aggRows = db.select(
      'SELECT '
      "COALESCE(agent, client, '') AS sample_name, "
      'MAX(COALESCE(updated_at, ended_at, started_at)) AS last_at, '
      'COUNT(*) AS works, '
      "MAX(CASE WHEN status IN ('active', 'paused') THEN 1 ELSE 0 END) AS has_open "
      'FROM works '
      "WHERE COALESCE(client, '') != ? "
      "AND TRIM(COALESCE(agent, client, '')) != '' "
      "GROUP BY LOWER(COALESCE(agent, client, ''))",
      [manualEntryClient],
    );

    final latestTitleByKey = <String, String>{};
    final lastReceivingByKey = <String, String>{};
    final aliveCache = <(int, int?), bool>{};
    final recentRows = db.select(
      "SELECT COALESCE(agent, client, '') AS sample_name, title, "
      'COALESCE(updated_at, ended_at, started_at) AS ref_at, '
      'owner_pid, owner_starttime '
      'FROM works '
      "WHERE COALESCE(client, '') != ? "
      "AND TRIM(COALESCE(agent, client, '')) != '' "
      'ORDER BY COALESCE(updated_at, ended_at, started_at) DESC, id DESC '
      'LIMIT 60',
      [manualEntryClient],
    );
    for (final row in recentRows) {
      final sample = (row['sample_name'] ?? '').toString();
      final key = agentKey(sample) ?? normalizeAgentSlug(sample);
      if (key == null) continue;
      if (!latestTitleByKey.containsKey(key)) {
        latestTitleByKey[key] = (row['title'] ?? '').toString();
      }
      if (!lastReceivingByKey.containsKey(key) &&
          _isRowOwnerAlive(row, aliveCache)) {
        final refAt = (row['ref_at'] ?? '').toString();
        if (refAt.isNotEmpty) lastReceivingByKey[key] = refAt;
      }
    }

    final merged = <String, AgentActivitySummary>{};
    for (final row in aggRows) {
      final sample = (row['sample_name'] ?? '').toString();
      final key = agentKey(sample) ?? normalizeAgentSlug(sample);
      if (key == null) continue;
      final lastAt = (row['last_at'] ?? '').toString();
      final lastReceivingAt = lastReceivingByKey[key];
      final works = (row['works'] as num?)?.toInt() ?? 0;
      final hasOpen = ((row['has_open'] as num?)?.toInt() ?? 0) != 0;
      final prev = merged[key];
      if (prev == null) {
        merged[key] = (
          lastAt: lastAt,
          lastReceivingAt: lastReceivingAt,
          lastTitle: latestTitleByKey[key] ?? '',
          works: works,
          hasOpen: hasOpen,
        );
      } else {
        final prevRec = prev.lastReceivingAt;
        final mergedRec = lastReceivingAt == null
            ? prevRec
            : (prevRec == null || lastReceivingAt.compareTo(prevRec) >= 0
                  ? lastReceivingAt
                  : prevRec);
        merged[key] = (
          lastAt: lastAt.compareTo(prev.lastAt) >= 0 ? lastAt : prev.lastAt,
          lastReceivingAt: mergedRec,
          lastTitle: latestTitleByKey[key] ?? prev.lastTitle,
          works: prev.works + works,
          hasOpen: prev.hasOpen || hasOpen,
        );
      }
    }
    return merged;
  });

  /// Return currently open (active or paused) works with live `active_seconds`.
  List<Map<String, Object?>> active() => _guard((db) {
    final now = _now();
    final rows = db.select(
      "SELECT * FROM works WHERE status IN ('active','paused') "
      'ORDER BY started_at DESC LIMIT ?',
      [activeLimit],
    );
    _refreshGroups();
    return rows.map((r) => _withGroup(_workMap(r, now), r)).toList();
  });

  /// Aggregate totals, grouped stats, billing breakdown, and latest items.
  ///
  /// Passing `days: null` means no cutoff (everything kept); otherwise clamped `1..365`.
  /// `groupBy` is `day`, `topic` (grouped by topic key, display = latest
  /// spelling), `agent` or `group` (topic groups, task 07). `group` filters to
  /// one group id (`uncategorised` allowed).
  Map<String, Object?> report({
    Object? days = 7,
    Object? day,
    Object? groupBy = 'day',
    Object? topic,
    Object? agent,
    Object? group,
    Object? query,
  }) => _guard((db) {
    final resolvedGroup = groupBy ?? 'day';
    if (resolvedGroup is! String || !groupByModes.contains(resolvedGroup)) {
      throw StoreError('group_by must be "day", "topic", "agent" or "group".');
    }
    final now = _now();
    final groups = _refreshGroups();
    final win = _buildWindow(
      days: days,
      day: day,
      topic: topic,
      agent: agent,
      group: group,
      query: query,
      now: now,
      allowAll: true,
    );
    final cond = win.where.join(' AND ');
    final liveExpr = _liveExpr(now);
    final hasCr = _worksColumns.contains('cache_read_tokens');
    final hasCw = _worksColumns.contains('cache_write_tokens');
    final hasR = _worksColumns.contains('reasoning_tokens');
    final crSum = hasCr ? 'SUM(cache_read_tokens)' : 'NULL';
    final cwSum = hasCw ? 'SUM(cache_write_tokens)' : 'NULL';
    final rSum = hasR ? 'SUM(reasoning_tokens)' : 'NULL';
    final hasAnyTok = [
      'input_tokens IS NOT NULL',
      'output_tokens IS NOT NULL',
      if (hasCr) 'cache_read_tokens IS NOT NULL',
      if (hasCw) 'cache_write_tokens IS NOT NULL',
      if (hasR) 'reasoning_tokens IS NOT NULL',
    ].join(' OR ');
    final aggregates =
        'COUNT(*) AS n, SUM($liveExpr) AS secs, SUM(input_tokens) AS itok, '
        'SUM(output_tokens) AS otok, $crSum AS crtok, $cwSum AS cwtok, '
        '$rSum AS rtok, SUM(CASE WHEN $hasAnyTok THEN 1 ELSE 0 END) AS tok_works, '
        'SUM(cost_usd) AS cost';

    final totalRow = db.select(
      'SELECT $aggregates FROM works WHERE $cond',
      win.params,
    ).first;

    double? roundMoney(Object? value) {
      if (value is! num || !value.isFinite) return null;
      return double.parse(value.toDouble().toStringAsFixed(6));
    }

    Map<String, Object?> numbers(Row r) => <String, Object?>{
      'works': (r['n'] as int?) ?? 0,
      'active_seconds': ((r['secs'] as num?) ?? 0).toInt(),
      'input_tokens': r['itok'] is num ? (r['itok'] as num).toInt() : null,
      'output_tokens': r['otok'] is num ? (r['otok'] as num).toInt() : null,
      'cache_read_tokens': r['crtok'] is num ? (r['crtok'] as num).toInt() : null,
      'cache_write_tokens': r['cwtok'] is num ? (r['cwtok'] as num).toInt() : null,
      'reasoning_tokens': r['rtok'] is num ? (r['rtok'] as num).toInt() : null,
      'works_with_tokens': (r['tok_works'] as num?)?.toInt() ?? 0,
      'cost_usd': roundMoney(r['cost']),
    };

    final totals = numbers(totalRow);
    final List<Map<String, Object?>> groupOut;
    if (resolvedGroup == 'group') {
      groupOut = _groupRows(db, cond, win.params, liveExpr, groups, totals);
    } else if (resolvedGroup == 'topic') {
      // Group by topic key; bare columns come from the latest row (MAX).
      final rows = db.select(
        'SELECT aim_topic_key(topic) AS tk, COALESCE(NULLIF(topic, \'\'), ?) AS k, '
        'aim_group(topic, title, agent) AS g, MAX(started_at) AS latest, $aggregates '
        'FROM works WHERE $cond '
        'GROUP BY tk ORDER BY secs DESC, k LIMIT $reportGroupsLimit',
        [defaultTopic, ...win.params],
      );
      groupOut = rows
          .map(
            (g) => <String, Object?>{
              'key': g['k'],
              'topic_key': g['tk'],
              'group': g['g'],
              ...numbers(g),
            },
          )
          .toList();
    } else {
      final String keyExpr;
      final String orderBy;
      if (resolvedGroup == 'day') {
        keyExpr = "COALESCE(date(started_at, 'localtime'), '?')";
        orderBy = 'k DESC';
      } else {
        keyExpr = "COALESCE(NULLIF(agent, ''), 'unknown')";
        orderBy = 'secs DESC, k';
      }
      final rows = db.select(
        'SELECT $keyExpr AS k, $aggregates FROM works WHERE $cond '
        'GROUP BY k ORDER BY $orderBy LIMIT $reportGroupsLimit',
        win.params,
      );
      groupOut = rows
          .map((g) => <String, Object?>{'key': g['k'], ...numbers(g)})
          .toList();
    }

    final billingRows = db.select(
      "SELECT COALESCE(billing, 'unset') AS k, "
      "CASE WHEN billing = 'subscription' THEN NULLIF(billing_plan, '') END AS p, "
      'COUNT(*) AS n, SUM($liveExpr) AS secs, SUM(cost_usd) AS cost '
      'FROM works WHERE $cond '
      'GROUP BY k, p ORDER BY secs DESC, k, p LIMIT $reportGroupsLimit',
      win.params,
    );

    final itemRows = db.select(
      'SELECT *, $liveExpr AS live_secs FROM works WHERE $cond '
      'ORDER BY started_at DESC, id DESC LIMIT ${reportItemsLimit + 1}',
      win.params,
    );

    return <String, Object?>{
      'period': <String, Object?>{
        'from': win.cutoff != null ? _isoUtc(win.cutoff!) : null,
        'to': _isoUtc(now),
        'days': win.days,
      },
      'group_by': resolvedGroup,
      'filters': <String, Object?>{
        'topic': win.topicFilter,
        'agent': win.agentFilter,
        'group': win.groupFilter,
      },
      'totals': totals,
      'groups': groupOut,
      'by_billing': billingRows
          .map(
            (b) => <String, Object?>{
              'key': b['k'],
              'plan': b['p'],
              'works': (b['n'] as int?) ?? 0,
              'active_seconds': ((b['secs'] as num?) ?? 0).toInt(),
              'cost_usd': roundMoney(b['cost']),
            },
          )
          .toList(),
      'items': itemRows
          .take(reportItemsLimit)
          .map(
            (r) => <String, Object?>{
              'id': r['id'],
              'title': r['title'],
              'topic': r['topic'],
              'group': groupResolver.assign(r['topic'], r['title'], r['agent']),
              'agent': r['agent'],
              'status': r['status'],
              'outcome': r['outcome'],
              'started_at': r['started_at'],
              'ended_at': r['ended_at'],
              'active_seconds': ((r['live_secs'] as num?) ?? 0).toInt(),
              'summary': r['summary'],
              'highlights': _loadStringList(r['highlights_json']),
              'billing': r['billing'],
              'billing_plan': r['billing_plan'],
            },
          )
          .toList(),
      'items_truncated': itemRows.length > reportItemsLimit,
    };
  });

  String _liveExpr(int now) =>
      "(CASE WHEN status = 'active' THEN active_seconds + MAX(0, $now - "
      "COALESCE(CAST(strftime('%s', updated_at) AS INTEGER), $now)) "
      'ELSE active_seconds END)';

  /// Group rows for `group_by: "group"`: `id`, `name`, `color`, `icon`, `works`,
  /// `seconds`, `tokens`, `cost_usd`, `share` and the top 10 `topics`, plus the
  /// usual `key`/`active_seconds`/`input_tokens`/`output_tokens`. Ordered by
  /// time (desc), then group order (Uncategorised last on ties).
  List<Map<String, Object?>> _groupRows(
    Database db,
    String cond,
    List<Object?> params,
    String liveExpr,
    TopicGroups groups,
    Map<String, Object?> totals,
  ) {
    final rows = db.select(
      'SELECT aim_group(topic, title, agent) AS g, COUNT(*) AS n, '
      'SUM($liveExpr) AS secs, SUM(input_tokens) AS itok, '
      'SUM(output_tokens) AS otok, SUM(cost_usd) AS cost '
      'FROM works WHERE $cond GROUP BY g',
      params,
    );
    final topicRows = db.select(
      'SELECT aim_group(topic, title, agent) AS g, aim_topic_key(topic) AS tk, '
      "COALESCE(NULLIF(topic, ''), ?) AS t, MAX(started_at) AS latest, "
      'COUNT(*) AS n, SUM($liveExpr) AS secs, SUM(cost_usd) AS cost '
      'FROM works WHERE $cond GROUP BY g, tk ORDER BY secs DESC, tk '
      'LIMIT $rollupRowsLimit',
      [defaultTopic, ...params],
    );
    final topicsByGroup = <String, List<Map<String, Object?>>>{};
    for (final r in topicRows) {
      final list = topicsByGroup.putIfAbsent(r['g'] as String, () => []);
      if (list.length >= groupTopicsLimit) continue;
      list.add(<String, Object?>{
        'topic': r['t'],
        'topic_key': r['tk'],
        'works': (r['n'] as int?) ?? 0,
        'seconds': ((r['secs'] as num?) ?? 0).toInt(),
        'cost_usd': _roundMoney(r['cost']),
      });
    }
    final totalSecs = (totals['active_seconds'] as int?) ?? 0;
    final totalWorks = (totals['works'] as int?) ?? 0;
    final out = <Map<String, Object?>>[];
    for (final r in rows) {
      final id = r['g'] as String;
      final info = groups.info(id);
      final secs = ((r['secs'] as num?) ?? 0).toInt();
      final works = (r['n'] as int?) ?? 0;
      final itok = r['itok'] is num ? (r['itok'] as num).toInt() : null;
      final otok = r['otok'] is num ? (r['otok'] as num).toInt() : null;
      final share = totalSecs > 0
          ? secs / totalSecs
          : (totalWorks > 0 ? works / totalWorks : 0.0);
      out.add(<String, Object?>{
        'key': info.id,
        'id': info.id,
        'name': info.name,
        'color': info.color,
        'icon': info.icon,
        'position': info.position,
        'works': works,
        'seconds': secs,
        'active_seconds': secs,
        'tokens': (itok ?? 0) + (otok ?? 0),
        'input_tokens': itok,
        'output_tokens': otok,
        'cost_usd': _roundMoney(r['cost']),
        'share': double.parse(share.clamp(0.0, 1.0).toStringAsFixed(4)),
        'topics': topicsByGroup[id] ?? const <Map<String, Object?>>[],
      });
    }
    out.sort((a, b) {
      final c = (b['seconds'] as int).compareTo(a['seconds'] as int);
      if (c != 0) return c;
      return (a['position'] as int).compareTo(b['position'] as int);
    });
    for (final row in out) {
      row.remove('position');
    }
    return out;
  }

  static double? _roundMoney(Object? value) {
    if (value is! num || !value.isFinite) return null;
    return double.parse(value.toDouble().toStringAsFixed(6));
  }

  /// Per (group, local start day, agent) rollup for stats (task 07).
  ///
  /// The window is the last [days] days (`null` = everything kept) with the same
  /// membership rule as [report]. When [splitDays] is set, rows of works that
  /// fall outside the last [splitDays] days are flagged `previous: true` (used
  /// for "this period vs last"). Rows: `{group, day, agent, previous, works,
  /// active_seconds, cost_usd}`.
  List<Map<String, Object?>> rollup({
    Object? days = 7,
    int? splitDays,
    Object? topic,
    Object? agent,
    Object? group,
  }) => _guard((db) {
    final now = _now();
    _refreshGroups();
    final win = _buildWindow(
      days: days,
      topic: topic,
      agent: agent,
      group: group,
      now: now,
      allowAll: true,
    );
    final liveExpr = _liveExpr(now);
    final String prevExpr;
    final prevParams = <Object?>[];
    if (splitDays != null) {
      prevExpr =
          "(CASE WHEN status IN ('active','paused') OR "
          'COALESCE(ended_at, updated_at) >= ? THEN 0 ELSE 1 END)';
      prevParams.add(_isoUtc(now - splitDays.clamp(1, maxDays * 2) * 86400));
    } else {
      prevExpr = '0';
    }
    final rows = db.select(
      'SELECT aim_group(topic, title, agent) AS g, '
      "COALESCE(date(started_at, 'localtime'), '?') AS d, "
      "COALESCE(NULLIF(agent, ''), 'unknown') AS a, $prevExpr AS prev, "
      'COUNT(*) AS n, SUM($liveExpr) AS secs, '
      'SUM(input_tokens) AS itok, SUM(output_tokens) AS otok, '
      'SUM(cost_usd) AS cost '
      'FROM works WHERE ${win.where.join(' AND ')} '
      'GROUP BY g, d, a, prev ORDER BY d, g, a LIMIT $rollupRowsLimit',
      [...prevParams, ...win.params],
    );
    return rows.map((r) {
      final itok = r['itok'] is num ? (r['itok'] as num).toInt() : null;
      final otok = r['otok'] is num ? (r['otok'] as num).toInt() : null;
      return <String, Object?>{
        'group': r['g'],
        'day': r['d'],
        'agent': r['a'],
        'previous': r['prev'] == 1,
        'works': (r['n'] as int?) ?? 0,
        'active_seconds': ((r['secs'] as num?) ?? 0).toInt(),
        'input_tokens': itok,
        'output_tokens': otok,
        'tokens': (itok ?? 0) + (otok ?? 0),
        'cost_usd': _roundMoney(r['cost']),
      };
    }).toList();
  });

  /// Every work of the window for CSV export (oldest first, at most
  /// [exportRowsLimit]), with its computed `group` id.
  List<Map<String, Object?>> exportWorks({
    Object? days = 30,
    Object? day,
    Object? topic,
    Object? agent,
    Object? group,
    Object? query,
  }) => _guard((db) {
    final now = _now();
    _refreshGroups();
    final win = _buildWindow(
      days: days,
      day: day,
      topic: topic,
      agent: agent,
      group: group,
      query: query,
      now: now,
      allowAll: true,
    );
    final rows = db.select(
      'SELECT *, ${_liveExpr(now)} AS live_secs FROM works '
      'WHERE ${win.where.join(' AND ')} '
      'ORDER BY started_at, id LIMIT $exportRowsLimit',
      win.params,
    );
    return rows
        .map(
          (r) => <String, Object?>{
            'started_at': r['started_at'],
            'ended_at': r['ended_at'],
            'title': r['title'],
            'topic': r['topic'],
            'group': groupResolver.assign(r['topic'], r['title'], r['agent']),
            'agent': r['agent'],
            'model': r['model'],
            'active_seconds': ((r['live_secs'] as num?) ?? 0).toInt(),
            'input_tokens': r['input_tokens'],
            'output_tokens': r['output_tokens'],
            'cache_read_tokens': _worksColumns.contains('cache_read_tokens')
                ? r['cache_read_tokens']
                : null,
            'cache_write_tokens': _worksColumns.contains('cache_write_tokens')
                ? r['cache_write_tokens']
                : null,
            'reasoning_tokens': _worksColumns.contains('reasoning_tokens')
                ? r['reasoning_tokens']
                : null,
            'cost_usd': r['cost_usd'],
            'outcome': r['outcome'],
            'status': r['status'],
          },
        )
        .toList();
  });

  /// Plain readable Markdown for a [report] result (English in v1).
  String reportMarkdown(Map<String, Object?> report, {String language = 'en'}) {
    final period = report['period'] is Map
        ? Map<String, Object?>.from(report['period'] as Map)
        : const <String, Object?>{};
    final totals = report['totals'] is Map
        ? Map<String, Object?>.from(report['totals'] as Map)
        : const <String, Object?>{};
    final rawGroupBy = report['group_by'];
    final groupBy = rawGroupBy is String && groupByModes.contains(rawGroupBy)
        ? rawGroupBy
        : 'day';

    String sliceDate(Object? v) {
      final s = v?.toString() ?? '';
      return mdInline(s.length >= 10 ? s.substring(0, 10) : s);
    }

    final lines = <String>['# AI work report', ''];
    final end = sliceDate(period['to']);
    if (period.containsKey('days') && period['days'] == null) {
      lines.add('Period: everything kept, up to $end');
    } else {
      final start = sliceDate(period['from']);
      final daysNum = _clampInt(period['days'], 0, maxRetentionDays, 0);
      lines.add('Period: $start to $end ($daysNum days)');
    }
    lines.add('');
    lines.add('- Works: ${_clampInt(totals['works'], 0, 1000000000, 0)}');
    lines.add('- Active time: ${_formatSeconds(totals['active_seconds'])}');
    final itok = totals['input_tokens'];
    final otok = totals['output_tokens'];
    if (itok != null || otok != null) {
      final inNum = _clampInt(itok, 0, 1000000000000000, 0);
      final outNum = _clampInt(otok, 0, 1000000000000000, 0);
      lines.add(
        '- Tokens: ${_formatIntWithCommas(inNum)} in, ${_formatIntWithCommas(outNum)} out',
      );
    }
    final cost = totals['cost_usd'];
    if (cost is num && cost.isFinite) {
      lines.add('- Cost: ${_formatUsd(cost.toDouble())}');
    }

    final groups = report['groups'] is List ? report['groups'] as List : const [];
    if (groups.isNotEmpty) {
      const titles = {
        'day': 'By day',
        'topic': 'By topic',
        'agent': 'By agent',
        'group': 'By group',
      };
      const columns = {
        'day': 'Day',
        'topic': 'Topic',
        'agent': 'Agent',
        'group': 'Group',
      };
      lines.addAll([
        '',
        '## ${titles[groupBy]}',
        '',
        '| ${columns[groupBy]} | Works | Active time |',
        '| --- | ---: | ---: |',
      ]);
      for (final rawGroup in groups.take(reportGroupsLimit)) {
        if (rawGroup is! Map) continue;
        final label = groupBy == 'group' ? rawGroup['name'] : rawGroup['key'];
        lines.add(
          '| ${mdInline(label)} | '
          '${_clampInt(rawGroup['works'], 0, 1000000000, 0)} | '
          '${_formatSeconds(rawGroup['active_seconds'])} |',
        );
      }
    }

    final items = report['items'] is List ? report['items'] as List : const [];
    lines.addAll(['', '## Works', '']);
    if (items.isEmpty) {
      lines.add('No work was logged in this period.');
    }
    for (final rawItem in items.take(reportItemsLimit)) {
      if (rawItem is! Map) continue;
      final meta = <String>[
        mdInline(rawItem['topic']),
        mdInline(rawItem['agent']),
      ].where((s) => s.isNotEmpty).toList();
      final state = (rawItem['outcome'] ?? rawItem['status'] ?? '').toString();
      var head = '- **${mdInline(rawItem['title'])}**';
      if (meta.isNotEmpty) head += ' (${meta.join(', ')})';
      head += ': ${_formatSeconds(rawItem['active_seconds'])}';
      if (state.isNotEmpty) {
        head += ', ${mdInline(state.replaceAll('_', ' '))}';
      }
      lines.add(head);
      final summary = rawItem['summary'];
      if (summary is String && summary.isNotEmpty) {
        lines.add('  ${mdInline(summary)}');
      }
      final highlights = rawItem['highlights'] is List
          ? rawItem['highlights'] as List
          : const [];
      for (final h in highlights.take(maxHighlights)) {
        lines.add('  - ${mdInline(h)}');
      }
    }

    if (report['items_truncated'] == true) {
      lines.addAll(['', 'Only the latest $reportItemsLimit works are listed.']);
    }
    return '${lines.join('\n')}\n';
  }

  // --------------------------------------------------------- Auto-close & prune

  void _autoCloseRow(
    Database db,
    Row row,
    int now, {
    required bool foldToNow,
    required List<String> muted,
  }) {
    final id = row['id'] as String;
    if (muted.contains(topicKey(row['topic']))) {
      _deleteWorks(db, [id]);
      return;
    }
    final ts = _isoUtc(now);
    final seconds = foldToNow
        ? _liveSeconds(row, now)
        : ((row['active_seconds'] as int?) ?? 0);
    final highlights = _loadStringList(row['highlights_json']);
    var summary = (row['title'] as String?) ?? '';
    if (highlights.isNotEmpty) {
      summary = '$summary. Highlights: ${highlights.join('; ')}';
    }
    summary = sanitizeText(summary, fieldCaps['summary']!, multiline: true);
    db.execute(
      "UPDATE works SET status = 'done', outcome = 'auto_closed', summary = ?, "
      'ended_at = ?, updated_at = ?, paused_at = NULL, active_seconds = ? WHERE id = ?',
      [summary, ts, ts, seconds, id],
    );
    _addNote(
      db,
      id,
      ts,
      'auto_closed',
      "Closed automatically because the agent's connection ended.",
    );
  }

  /// Close open works owned by `(ownerPid, ownerStarttime)` (on MCP stdin EOF).
  int autoCloseOwned(Object? ownerPid, Object? ownerStarttime) => _guard((db) {
    final pid = _validateOwnerPid(ownerPid);
    final st = _validateOwnerStarttime(ownerStarttime);
    if (pid == null) return 0;
    final muted = _readMuted();
    return _tx(db, (conn) {
      final now = _now();
      final rows = conn.select(
        "SELECT * FROM works WHERE status IN ('active','paused') "
        'AND owner_pid = ? AND owner_starttime IS ? LIMIT ?',
        [pid, st, autoCloseLimit],
      );
      for (final row in rows) {
        _autoCloseRow(conn, row, now, foldToNow: true, muted: muted);
      }
      return rows.length;
    });
  });

  bool _isRowOwnerAlive(Row row, Map<(int, int?), bool> aliveCache) {
    final pid = row['owner_pid'];
    if (pid is! int) return true;
    final st = row['owner_starttime'] as int?;
    return aliveCache.putIfAbsent(
      (pid, st),
      () => isOwnerAlive(
        pid,
        st,
        procRoot: _procRoot,
        expectedUid: _expectedUid,
      ),
    );
  }

  /// Return the subset of [workIds] whose `owner_pid` is set and no longer alive.
  Set<String> deadOwnerWorkIds(Iterable<String> workIds) => _guard((db) {
    final ids = workIds.where((id) => id.isNotEmpty).toSet().toList();
    if (ids.isEmpty) return const <String>{};
    final alive = <(int, int?), bool>{};
    final dead = <String>{};
    const chunkSize = 400;
    for (var i = 0; i < ids.length; i += chunkSize) {
      final chunk = ids.sublist(i, (i + chunkSize).clamp(0, ids.length));
      final placeholders = List.filled(chunk.length, '?').join(',');
      final rows = db.select(
        'SELECT id, owner_pid, owner_starttime FROM works '
        'WHERE owner_pid IS NOT NULL AND id IN ($placeholders)',
        chunk,
      );
      for (final row in rows) {
        if (!_isRowOwnerAlive(row, alive)) {
          dead.add(row['id'] as String);
        }
      }
    }
    return dead;
  });

  /// Close open works whose owner process is no longer alive (reads `/proc` only).
  int autoCloseOrphans() => _guard((db) {
    final rows = db.select(
      "SELECT id, owner_pid, owner_starttime FROM works WHERE status IN ('active','paused') "
      'AND owner_pid IS NOT NULL LIMIT ?',
      [orphanScanLimit],
    );
    final alive = <(int, int?), bool>{};
    final dead = <String>[];
    for (final row in rows) {
      if (!_isRowOwnerAlive(row, alive)) dead.add(row['id'] as String);
    }
    if (dead.isEmpty) return 0;
    final muted = _readMuted();
    return _tx(db, (conn) {
      final now = _now();
      var closed = 0;
      for (final id in dead) {
        final row = _row(conn, id);
        if (row == null || row['status'] == 'done') continue;
        _autoCloseRow(conn, row, now, foldToNow: false, muted: muted);
        closed++;
      }
      return closed;
    });
  });

  /// Count finished works older than [retentionDays] that [prune] would delete.
  int countPrunable(int? retentionDays) => _guard((db) {
    if (retentionDays == null || retentionDays < 1) return 0;
    final cutoff = _isoUtc(_now() - retentionDays * 86400);
    final rows = db.select(
      "SELECT COUNT(*) AS n FROM works WHERE status = 'done' "
      'AND COALESCE(ended_at, updated_at) < ?',
      [cutoff],
    );
    return (rows.first['n'] as int?) ?? 0;
  });

  /// True when the last [clearAll], [deleteTopic], or [prune] truncated the WAL cleanly.
  bool lastWalTruncated = true;

  bool _checkpointTruncate(Database db, {int timeoutMs = busyTimeoutMs}) {
    if (timeoutMs >= busyTimeoutMs) {
      try {
        final rows = db.select('PRAGMA wal_checkpoint(TRUNCATE)');
        if (rows.isEmpty) return true;
        final busy = (rows.first.columnAt(0) as int?) ?? 1;
        return busy == 0;
      } on SqliteException {
        return false;
      }
    }
    final sw = Stopwatch()..start();
    try {
      db.execute('PRAGMA busy_timeout = 50');
      while (true) {
        final rows = db.select('PRAGMA wal_checkpoint(TRUNCATE)');
        if (rows.isEmpty) return true;
        final busy = (rows.first.columnAt(0) as int?) ?? 1;
        if (busy == 0) return true;
        if (sw.elapsedMilliseconds >= timeoutMs) return false;
        sleep(const Duration(milliseconds: 10));
      }
    } on SqliteException {
      return false;
    } finally {
      try {
        db.execute('PRAGMA busy_timeout = $busyTimeoutMs');
      } on Object {
        // Ignore if connection is shutting down.
      }
    }
  }

  /// Delete finished works older than the configured retention in bounded batches.
  int prune() => _guard((db) {
    final days = retentionDaysForPrune(
      configPath: _configPath,
      environment: _environment,
      expectedUid: _expectedUid,
    );
    if (days == null) return 0;
    final now = _now();
    final cutoff = _isoUtc(now - days * 86400);
    var total = 0;
    db.execute('PRAGMA secure_delete = ON');
    try {
      for (var batch = 0; batch < pruneMaxBatches; batch++) {
        final deleted = _tx(db, (conn) {
          conn.execute(
            "DELETE FROM works WHERE id IN (SELECT id FROM works WHERE status = 'done' "
            'AND COALESCE(ended_at, updated_at) < ? ORDER BY ended_at LIMIT ?)',
            [cutoff, pruneBatchSize],
          );
          return conn.updatedRows < 0 ? 0 : conn.updatedRows;
        });
        total += deleted;
        if (deleted < pruneBatchSize) break;
      }
    } finally {
      db.execute('PRAGMA secure_delete = OFF');
    }
    _tx(db, (conn) {
      conn.execute(
        "INSERT INTO meta (key, value) VALUES ('last_prune', ?) "
        'ON CONFLICT(key) DO UPDATE SET value = excluded.value',
        [_isoUtc(now)],
      );
    });
    if (total > 0) {
      lastWalTruncated = _checkpointTruncate(db);
    }
    return total;
  });

  /// Delete every finished work and overwrite freed SQLite pages (`secure_delete`).
  int clearAll() => _guard((db) {
    db.execute('PRAGMA secure_delete = ON');
    late final int deleted;
    try {
      deleted = _tx(db, (conn) {
        conn.execute("DELETE FROM works WHERE status = 'done'");
        return conn.updatedRows < 0 ? 0 : conn.updatedRows;
      });
    } finally {
      db.execute('PRAGMA secure_delete = OFF');
    }
    lastWalTruncated = _checkpointTruncate(db);
    return deleted;
  });

  // -------------------------------------------------------------------- Topics

  /// Normalized muted topic keys from `config.json`.
  List<String> mutedTopics() => _readMuted();

  /// Finished works grouped by exact topic key: `[{topic, key, works}]` ordered by key.
  List<Map<String, Object?>> topicCounts() => _guard((db) {
    final rows = db.select(
      "SELECT aim_topic_key(topic) AS k, topic, MAX(rowid), COUNT(*) AS n "
      "FROM works WHERE status = 'done' GROUP BY k ORDER BY k LIMIT ?",
      [topicListLimit],
    );
    return rows.map((r) {
      final cleaned = sanitizeText(r['topic'], fieldCaps['topic']!);
      return <String, Object?>{
        'topic': cleaned.isEmpty ? defaultTopic : cleaned,
        'key': r['k'] as String,
        'works': (r['n'] as int?) ?? 0,
      };
    }).toList();
  });

  /// Delete every finished work matching the exact topic key of [topic].
  ///
  /// Requires `confirm: true`. Open works stay.
  int deleteTopic(Object? topic, {bool confirm = false}) => _guard((db) {
    if (!confirm) {
      throw StoreError("Deleting a topic's works needs confirm=true.");
    }
    if (sanitizeText(topic, fieldCaps['topic']!).isEmpty) {
      throw StoreError('Which topic? The topic is empty.');
    }
    final key = topicKey(topic);
    final deleted = _tx(db, (conn) {
      final ids = conn
          .select(
            "SELECT id FROM works WHERE status = 'done' AND aim_topic_key(topic) = ?",
            [key],
          )
          .map((r) => r['id'] as String)
          .toList();
      return _deleteWorks(conn, ids);
    });
    lastWalTruncated = _checkpointTruncate(db);
    return deleted;
  });

  /// Read a value from the `meta` table (helper for diagnostics/tests).
  String? getMeta(String key) => _guard((db) {
    final rows = db.select('SELECT value FROM meta WHERE key = ?', [key]);
    return rows.isEmpty ? null : rows.first['value'] as String?;
  });

  /// Current SQLite `PRAGMA user_version` (helper for diagnostics/tests).
  int get userVersion => _guard(_userVersion);
}

/// Open (and create/migrate if needed) the shared AI Monitor SQLite work log.
Store openStore({
  String? dataDir,
  String? configPath,
  Map<String, String>? environment,
  int Function()? clock,
  String procRoot = '/proc',
  int? expectedUid,
  Map<int, SchemaMigration>? migrations,
  int targetSchemaVersion = schemaVersion,
  int topicCacheCapacity = defaultTopicCacheCapacity,
}) {
  final dir = preparePrivateDir(
    dataDir ?? defaultDataDir(environment: environment),
    label: 'data folder',
    expectedUid: expectedUid,
  );
  final dbPath = prepareDbFiles(dir, expectedUid: expectedUid);
  final topicCache = TopicKeyCache(capacity: topicCacheCapacity);
  final groupResolver = TopicGroupResolver();

  Database? db;
  try {
    db = sqlite3.open(dbPath, mode: OpenMode.readWrite);
    db.createFunction(
      functionName: 'aim_topic_key',
      argumentCount: const AllowedArgumentCount(1),
      deterministic: true,
      function: (args) => topicCache.exact(args[0]),
    );
    db.createFunction(
      functionName: 'aim_topic_loose',
      argumentCount: const AllowedArgumentCount(1),
      deterministic: true,
      function: (args) => topicCache.loose(args[0]),
    );
    db.createFunction(
      functionName: 'aim_group',
      argumentCount: const AllowedArgumentCount(3),
      deterministic: false,
      function: (args) => groupResolver.assign(args[0], args[1], args[2]),
    );
    db.createFunction(
      functionName: 'aim_highlights_text',
      argumentCount: const AllowedArgumentCount(1),
      deterministic: true,
      function: (args) => _loadStringList(args[0]).join('\n'),
    );
    db.execute('PRAGMA busy_timeout = $busyTimeoutMs');
    final mode = db
        .select('PRAGMA journal_mode = WAL')
        .first
        .columnAt(0)
        .toString()
        .toLowerCase();
    if (mode != 'wal') {
      throw StoreError('The work log database cannot use write-ahead logging.');
    }
    db.execute('PRAGMA synchronous = NORMAL');
    db.execute('PRAGMA foreign_keys = ON');
    _runMigrations(db, migrations ?? defaultMigrations, targetSchemaVersion);
    _normalizeAgents(db);
  } on StoreError {
    db?.dispose();
    rethrow;
  } on SqliteException catch (e) {
    db?.dispose();
    final lower = e.message.toLowerCase();
    if (lower.contains('locked') ||
        lower.contains('busy') ||
        e.extendedResultCode == 5 ||
        e.extendedResultCode == 6) {
      throw StoreError('The work log is busy right now; please try again.');
    }
    throw StoreError('The work log database is damaged or not a database.');
  } on Object {
    db?.dispose();
    rethrow;
  }

  final worksCols = db
      .select('PRAGMA table_info(works)')
      .map((r) => r['name']?.toString())
      .whereType<String>()
      .toSet();
  final store = Store._(
    db,
    dir,
    dbPath,
    topicCache: topicCache,
    groupResolver: groupResolver,
    worksColumns: worksCols,
    configPath: configPath,
    environment: environment,
    clock: clock,
    procRoot: procRoot,
    expectedUid: expectedUid,
  );
  store._fixWalModes();
  return store;
}

/// Open an existing AI Monitor SQLite database strictly read-only (no `chmod`,
/// no directory or file creation, no WAL mode change, no migrations, no updates).
///
/// Uses `PRAGMA query_only = ON` so WAL databases without a pre-existing `-shm`
/// file can still be queried safely without mutating the database. Throws
/// [StoreError] if the folder or database fails safety checks or has
/// `user_version < schemaVersion`.
Store openStoreReadOnly({
  String? dataDir,
  String? configPath,
  Map<String, String>? environment,
  int Function()? clock,
  String procRoot = '/proc',
  int? expectedUid,
  int topicCacheCapacity = defaultTopicCacheCapacity,
}) {
  final rawDir = dataDir ?? defaultDataDir(environment: environment);
  if (rawDir.isEmpty || rawDir.contains('\x00')) {
    throw StoreError('Refusing the data folder: invalid path.');
  }
  final dir = p.normalize(p.absolute(rawDir));
  final uid = expectedUid ?? fileOwnerUid;

  final dirInfo = fileIdentity(dir, noFollow: true);
  if (dirInfo == null ||
      (dirInfo.mode & 0xf000) != 0x4000 ||
      dirInfo.uid != uid ||
      (dirInfo.mode & 0x12) != 0) {
    throw StoreError('Refusing the data folder $dir: unsafe or missing.');
  }

  final dbPath = p.join(dir, dbFileName);
  final dbInfo = fileIdentity(dbPath, noFollow: true);
  if (dbInfo == null || (dbInfo.mode & 0xf000) != 0x8000 || dbInfo.uid != uid) {
    throw StoreError('Refusing the database $dbPath: unsafe or missing.');
  }
  for (final suffix in const ['-wal', '-shm']) {
    final sidePath = '$dbPath$suffix';
    final sideInfo = fileIdentity(sidePath, noFollow: true);
    if (sideInfo != null &&
        ((sideInfo.mode & 0xf000) != 0x8000 || sideInfo.uid != uid)) {
      throw StoreError('Refusing the database file $sidePath: unsafe.');
    }
  }

  final topicCache = TopicKeyCache(capacity: topicCacheCapacity);
  final groupResolver = TopicGroupResolver();
  Database? db;
  try {
    // Open readWrite + immediate PRAGMA query_only=ON so SQLite can read WAL
    // databases even if -shm is absent, while strictly rejecting all writes.
    db = sqlite3.open(dbPath, mode: OpenMode.readWrite);
    db.execute('PRAGMA query_only = ON');
    db.execute('PRAGMA busy_timeout = 1000');
    db.createFunction(
      functionName: 'aim_topic_key',
      argumentCount: const AllowedArgumentCount(1),
      deterministic: true,
      function: (args) => topicCache.exact(args[0]),
    );
    db.createFunction(
      functionName: 'aim_topic_loose',
      argumentCount: const AllowedArgumentCount(1),
      deterministic: true,
      function: (args) => topicCache.loose(args[0]),
    );
    db.createFunction(
      functionName: 'aim_group',
      argumentCount: const AllowedArgumentCount(3),
      deterministic: false,
      function: (args) => groupResolver.assign(args[0], args[1], args[2]),
    );
    db.createFunction(
      functionName: 'aim_highlights_text',
      argumentCount: const AllowedArgumentCount(1),
      deterministic: true,
      function: (args) => _loadStringList(args[0]).join('\n'),
    );
    final ver = _userVersion(db);
    if (ver < minReadOnlySchemaVersion) {
      throw StoreError('The work log database schema ($ver) is not initialized yet.');
    }
  } on StoreError {
    db?.dispose();
    rethrow;
  } on SqliteException catch (e) {
    db?.dispose();
    final lower = e.message.toLowerCase();
    if (lower.contains('locked') ||
        lower.contains('busy') ||
        e.extendedResultCode == 5 ||
        e.extendedResultCode == 6) {
      throw StoreError('The work log is busy right now; please try again.');
    }
    throw StoreError('The work log database is damaged or not a database.');
  } on Object {
    db?.dispose();
    rethrow;
  }

  final worksCols = db
      .select('PRAGMA table_info(works)')
      .map((r) => r['name']?.toString())
      .whereType<String>()
      .toSet();
  return Store._(
    db,
    dir,
    dbPath,
    topicCache: topicCache,
    groupResolver: groupResolver,
    worksColumns: worksCols,
    configPath: configPath,
    environment: environment,
    clock: clock,
    procRoot: procRoot,
    expectedUid: expectedUid,
  );
}
