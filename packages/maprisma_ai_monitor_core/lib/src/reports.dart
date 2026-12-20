/// User-facing views (`today`, `history`, `stats`) and atomic Markdown export.
///
/// Mirrors `omarchy-ai-monitor/scripts/reports.py` and uses ONLY the public
/// [Store] API plus `maprisma_core_kit/files.dart` for `0700`/`0600` atomic export.
library;

import 'dart:io';

import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;

import 'paths.dart';
import 'sanitize.dart';
import 'store.dart';
import 'topic_groups.dart';

const int defaultHistoryDays = 30;
const int defaultExportDays = 30;
const int maxListWorks = 100;
const int maxMarkdownExportWorks = 2000;
const int maxAgentQueries = 20;

const List<String> validPeriods = <String>['7d', '30d', 'all'];
const List<String> validExportFormats = <String>['markdown', 'csv'];

/// CSV export columns (task 07), in order.
const List<String> csvColumns = <String>[
  'started_at',
  'ended_at',
  'title',
  'topic',
  'group',
  'agent',
  'model',
  'active_seconds',
  'input_tokens',
  'output_tokens',
  'cost_usd',
  'outcome',
  'cache_read_tokens',
  'cache_write_tokens',
  'reasoning_tokens',
];

final RegExp _controlInlineRe = RegExp(
  '[\x00-\x1f\x7f-\x9f'
  '\u200b\u200e\u200f\u2028\u2029\u202a-\u202e\u2060\u2066-\u2069\ufeff\ufff9-\ufffb]',
);
final RegExp _controlMultiRe = RegExp(
  '[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f'
  '\u200b\u200e\u200f\u2028\u2029\u202a-\u202e\u2060\u2066-\u2069\ufeff\ufff9-\ufffb]',
);

/// Readable reporting or export failure.
class ReportError implements Exception {
  ReportError(this.message);
  final String message;

  @override
  String toString() => message;
}

String _pad2(int n) => n < 10 ? '0$n' : '$n';
String _pad4(int n) => n.toString().padLeft(4, '0');

int? _parseIsoTs(Object? raw) {
  if (raw is! String || raw.length < 10 || raw.length > 40) return null;
  var text = raw.trim();
  if (text.endsWith('z')) {
    text = '${text.substring(0, text.length - 1)}Z';
  }
  final hasTz = RegExp(r'(Z|[+-]\d{2}:?\d{2})$').hasMatch(text);
  final parsed = DateTime.tryParse(hasTz ? text : '${text}Z');
  if (parsed == null) return null;
  return parsed.toUtc().millisecondsSinceEpoch ~/ 1000;
}

DateTime _localDate(int epochSeconds) {
  final local = DateTime.fromMillisecondsSinceEpoch(
    epochSeconds * 1000,
    isUtc: true,
  ).toLocal();
  return DateTime(local.year, local.month, local.day);
}

String _isoDate(DateTime date) =>
    '${_pad4(date.year)}-${_pad2(date.month)}-${_pad2(date.day)}';

String? _localDay(Object? isoText) {
  final ts = _parseIsoTs(isoText);
  if (ts == null) return null;
  return _isoDate(_localDate(ts));
}

int _storeNowTs(Store store, [Map<String, Object?>? report]) {
  final rep = report ?? store.report(days: 1, groupBy: 'day');
  final period = rep['period'];
  final toIso = period is Map ? period['to'] : null;
  return _parseIsoTs(toIso) ?? (DateTime.now().millisecondsSinceEpoch ~/ 1000);
}

int _validateDays(Object? days, int fallback) {
  if (days == null) return fallback;
  if (days is bool) {
    throw ReportError('days must be a whole number between 1 and 365.');
  }
  int numVal;
  if (days is int) {
    numVal = days;
  } else if (days is double) {
    if (!days.isFinite) {
      throw ReportError('days must be a whole number between 1 and 365.');
    }
    numVal = days.toInt();
  } else if (days is String) {
    final d = double.tryParse(days.trim());
    if (d == null || !d.isFinite) {
      throw ReportError('days must be a whole number between 1 and 365.');
    }
    numVal = d.toInt();
  } else {
    throw ReportError('days must be a whole number between 1 and 365.');
  }
  if (numVal < 1) return 1;
  if (numVal > maxDays) return maxDays;
  return numVal;
}

int _intSeconds(Object? value) {
  if (value == null || value is bool) return 0;
  if (value is num) {
    if (!value.isFinite) return 0;
    final i = value.toInt();
    return i < 0 ? 0 : i;
  }
  final parsed = int.tryParse(value.toString());
  return (parsed == null || parsed < 0) ? 0 : parsed;
}

int? _nullableInt(Object? value) {
  if (value == null || value is bool) return null;
  if (value is num) return value.isFinite ? value.toInt() : null;
  return int.tryParse(value.toString());
}

double? _nullableCost(Object? value) {
  if (value == null || value is bool) return null;
  double? numVal;
  if (value is num) {
    numVal = value.toDouble();
  } else {
    numVal = double.tryParse(value.toString());
  }
  if (numVal == null || !numVal.isFinite) return null;
  return double.parse(numVal.toStringAsFixed(6));
}

String _formatDuration(int seconds) {
  final s = seconds < 0 ? 0 : seconds;
  if (s == 0) return '0 min';
  if (s < 60) return 'under 1 min';
  final totalMinutes = s ~/ 60;
  final hours = totalMinutes ~/ 60;
  final mins = totalMinutes % 60;
  return hours > 0 ? '$hours h ${_pad2(mins)} min' : '$mins min';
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

String _mdInlineCap(Object? text, {int cap = 500}) {
  if (text == null) return '';
  var cleaned = collapseSpaces(text.toString().replaceAll(_controlInlineRe, ' '));
  if (cleaned.runes.length > cap) {
    cleaned = '${String.fromCharCodes(cleaned.runes.take(cap - 1)).trimRight()}\u2026';
  }
  return mdEscape(cleaned);
}

String _mdBlockCap(Object? text, {int cap = 2000}) {
  if (text == null) return '';
  var cleaned = text
      .toString()
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .replaceAll('\t', ' ')
      .replaceAll(_controlMultiRe, '');
  cleaned = cleaned.split('\n').map(collapseSpaces).join('\n').trim();
  if (cleaned.runes.length > cap) {
    cleaned = '${String.fromCharCodes(cleaned.runes.take(cap - 1)).trimRight()}\u2026';
  }
  return mdEscape(cleaned);
}

Map<String, Object?> _normalizeWork(Map<String, Object?> work) {
  final item = Map<String, Object?>.from(work);
  item['active_seconds'] = _intSeconds(item['active_seconds']);
  if (item['highlights'] is! List) item['highlights'] = <String>[];
  if (item['tags'] is! List) item['tags'] = <String>[];
  return item;
}

// ------------------------------------------------------------------ Public API

/// Return today's open works (`live`) and finished works (`done`, newest first).
Map<String, Object?> todayReport(Store store) {
  final nowTs = _storeNowTs(store);
  final todayDay = _isoDate(_localDate(nowTs));

  final live = store.active().map(_normalizeWork).toList();
  // Query 2 days so a 25-hour local DST day is never clipped.
  final candidates = store.list(days: 2, status: 'done', limit: maxListWorks);
  final done = <Map<String, Object?>>[];
  for (final raw in candidates) {
    final work = _normalizeWork(raw);
    final ref = work['ended_at'] ?? work['started_at'] ?? work['updated_at'];
    if (_localDay(ref) == todayDay) {
      done.add(work);
    }
  }

  int cmpDesc(Map<String, Object?> a, Map<String, Object?> b) {
    final aRef = (a['ended_at'] ?? a['started_at'] ?? '').toString();
    final bRef = (b['ended_at'] ?? b['started_at'] ?? '').toString();
    final c1 = bRef.compareTo(aRef);
    if (c1 != 0) return c1;
    final c2 = (b['started_at'] ?? '').toString().compareTo((a['started_at'] ?? '').toString());
    if (c2 != 0) return c2;
    return (b['id'] ?? '').toString().compareTo((a['id'] ?? '').toString());
  }

  done.sort(cmpDesc);
  return <String, Object?>{
    'day': todayDay,
    'live': live,
    'done': done,
  };
}

int _effectiveEndTs(Map<String, Object?> work, int nowTs) {
  final startTs = _parseIsoTs(work['started_at']) ?? nowTs;
  final endRaw = work['ended_at'];
  if (endRaw is String && endRaw.isNotEmpty) {
    final parsed = _parseIsoTs(endRaw);
    if (parsed != null) return parsed < startTs ? startTs : parsed;
  }
  if (work['status'] == 'paused') {
    final pausedRef = work['paused_at'] ?? work['updated_at'] ?? work['started_at'];
    final parsed = _parseIsoTs(pausedRef);
    if (parsed != null) return parsed < startTs ? startTs : parsed;
    return startTs;
  }
  return nowTs < startTs ? startTs : nowTs;
}

/// Group raw work maps by local day (`YYYY-MM-DD`), newest day first.
///
/// When [exactDay] is provided, every work in [works] is bucketed under that
/// exact day (so midnight-crossing entries appear under the filtered day).
/// Otherwise, each entry's `works` list holds entries started on that day, and
/// `timeline_works` additionally includes midnight-crossing continuations from
/// earlier days whose span overlaps that local day.
List<Map<String, Object?>> groupHistoryWorksByDay(
  List<Map<String, Object?>> works, {
  String? exactDay,
  int? nowTs,
}) {
  final cleanExact = exactDay?.trim();
  final resolvedNow = nowTs ?? (DateTime.now().millisecondsSinceEpoch ~/ 1000);
  final normalized = works.map(_normalizeWork).toList();

  int cmpDesc(Map<String, Object?> a, Map<String, Object?> b) {
    final c1 = (b['started_at'] ?? '').toString().compareTo(
      (a['started_at'] ?? '').toString(),
    );
    if (c1 != 0) return c1;
    return (b['id'] ?? '').toString().compareTo((a['id'] ?? '').toString());
  }

  if (cleanExact != null && cleanExact.isNotEmpty) {
    if (normalized.isEmpty) return <Map<String, Object?>>[];
    normalized.sort(cmpDesc);
    return <Map<String, Object?>>[
      <String, Object?>{
        'day': cleanExact,
        'works': normalized,
        'timeline_works': normalized,
      },
    ];
  }

  final buckets = <String, List<Map<String, Object?>>>{};
  final timelineByDay = <String, List<Map<String, Object?>>>{};
  final timelineSeen = <String, Set<String>>{};

  void addTimeline(String day, Map<String, Object?> work) {
    final id = (work['id'] ?? '').toString();
    final seen = timelineSeen.putIfAbsent(day, () => <String>{});
    if (id.isNotEmpty && !seen.add(id)) return;
    timelineByDay.putIfAbsent(day, () => <Map<String, Object?>>[]).add(work);
  }

  for (final work in normalized) {
    final ref = work['started_at'] ?? work['ended_at'] ?? work['updated_at'];
    final startDay = _localDay(ref) ?? 'unknown';
    buckets.putIfAbsent(startDay, () => <Map<String, Object?>>[]).add(work);
    addTimeline(startDay, work);
  }

  // Carry midnight-crossing spans into subsequent local day timelines already
  // present in the result set (never duplicating cards in `works`).
  final existingDays = buckets.keys.where((d) => d != 'unknown').toSet();
  for (final work in normalized) {
    final startTs = _parseIsoTs(work['started_at']);
    if (startTs == null) continue;
    final startDate = _localDate(startTs);
    final endTs = _effectiveEndTs(work, resolvedNow);
    if (endTs <= startTs) continue;
    final endDate = _localDate(endTs);
    var cursor = DateTime(startDate.year, startDate.month, startDate.day + 1);
    var guard = 0;
    while (!cursor.isAfter(endDate) && guard < 366) {
      final dayStartTs = cursor.toUtc().millisecondsSinceEpoch ~/ 1000;
      if (endTs > dayStartTs) {
        final dayKey = _isoDate(cursor);
        if (existingDays.contains(dayKey)) {
          addTimeline(dayKey, work);
        }
      }
      cursor = DateTime(cursor.year, cursor.month, cursor.day + 1);
      guard++;
    }
  }

  final orderedDays = buckets.keys.toList()
    ..sort((a, b) {
      if (a == 'unknown' && b != 'unknown') return 1;
      if (b == 'unknown' && a != 'unknown') return -1;
      return b.compareTo(a);
    });

  return orderedDays.map((day) {
    final dayWorks = buckets[day]!..sort(cmpDesc);
    final tWorks = timelineByDay[day] ?? dayWorks;
    return <String, Object?>{
      'day': day,
      'works': dayWorks,
      'timeline_works': tWorks,
    };
  }).toList();
}

/// Return works grouped by local day (`YYYY-MM-DD`), newest day first.
List<Map<String, Object?>> historyReport(
  Store store, {
  Object? days = defaultHistoryDays,
  Object? day,
  Object? topic,
  Object? agent,
  Object? group,
  Object? query,
  String? beforeStartedAt,
  String? beforeId,
  int? limit,
}) {
  final cleanDays = _validateDays(days, defaultHistoryDays);
  final cleanDay = day is String && day.trim().isNotEmpty ? day.trim() : null;
  final works = store.list(
    days: cleanDays,
    day: cleanDay,
    topic: topic,
    agent: agent,
    group: group,
    query: query,
    status: 'all',
    limit: limit ?? maxListWorks,
    beforeStartedAt: beforeStartedAt,
    beforeId: beforeId,
  );
  return groupHistoryWorksByDay(
    works,
    exactDay: cleanDay,
    nowTs: _storeNowTs(store),
  );
}

List<Map<String, Object?>> _buildShares(
  List<Map<String, Object?>> groups,
  int totalSeconds,
  int totalWorks,
) {
  return groups.map((grp) {
    final secs = _intSeconds(grp['active_seconds']);
    final works = _intSeconds(grp['works']);
    double rawShare;
    if (totalSeconds > 0) {
      rawShare = secs / totalSeconds;
    } else if (totalWorks > 0) {
      rawShare = works / totalWorks;
    } else {
      rawShare = 0.0;
    }
    final clamped = rawShare.clamp(0.0, 1.0);
    final share = double.parse(clamped.toStringAsFixed(4));
    return <String, Object?>{
      'key': (grp['key'] ?? 'unknown').toString(),
      'works': works,
      'active_seconds': secs,
      'share': share,
    };
  }).toList();
}

List<Map<String, Object?>> _buildDaily(
  Store store,
  int dailyDays,
  int nowTs,
  Map<String, Object?> repDay,
  List<Map<String, Object?>> agentGroups, {
  Object? group,
  List<Map<String, Object?>> rollupRows = const [],
}) {
  final today = _localDate(nowTs);
  final calendarDays = List<String>.generate(
    dailyDays,
    (i) => _isoDate(DateTime(today.year, today.month, today.day - (dailyDays - 1 - i))),
  );
  final daySet = calendarDays.toSet();

  final dayTotals = <String, int>{for (final d in calendarDays) d: 0};
  final repDayGroups = (repDay['groups'] as List? ?? const []).cast<Map<String, Object?>>();
  for (final grp in repDayGroups) {
    final key = grp['key']?.toString();
    if (key != null && daySet.contains(key)) {
      dayTotals[key] = _intSeconds(grp['active_seconds']);
    }
  }

  final perDayAgent = <String, Map<String, int>>{
    for (final d in calendarDays) d: <String, int>{},
  };

  if (repDay['items_truncated'] != true) {
    final items = (repDay['items'] as List? ?? const []).cast<Map<String, Object?>>();
    for (final item in items) {
      final day = _localDay(item['started_at']);
      if (day == null || !daySet.contains(day)) continue;
      final secs = _intSeconds(item['active_seconds']);
      final rawAgent = item['agent']?.toString();
      final agentName = (rawAgent == null || rawAgent.isEmpty) ? 'unknown' : rawAgent;
      final bucket = perDayAgent[day]!;
      bucket[agentName] = (bucket[agentName] ?? 0) + secs;
    }
  } else {
    // More than 100 works in the window: query per-agent daily rollups.
    final seenFold = <String>{};
    var queried = 0;
    for (final grp in agentGroups) {
      if (queried >= maxAgentQueries) break;
      final agentName = (grp['key'] ?? '').toString();
      if (agentName.isEmpty || agentName == 'unknown') continue;
      final folded = agentName.toLowerCase();
      if (!seenFold.add(folded)) continue;
      queried++;
      final sub = store.report(
        days: dailyDays,
        groupBy: 'day',
        agent: agentName,
        group: group,
      );
      final subGroups = (sub['groups'] as List? ?? const []).cast<Map<String, Object?>>();
      for (final dayGrp in subGroups) {
        final day = dayGrp['key']?.toString();
        if (day == null || !daySet.contains(day)) continue;
        final secs = _intSeconds(dayGrp['active_seconds']);
        if (secs > 0) perDayAgent[day]![agentName] = secs;
      }
    }
    for (final day in calendarDays) {
      final accounted = perDayAgent[day]!.values.fold<int>(0, (a, b) => a + b);
      final remainder = dayTotals[day]! - accounted;
      if (remainder > 0) {
        final key = queried < maxAgentQueries ? 'unknown' : 'other';
        perDayAgent[day]![key] = (perDayAgent[day]![key] ?? 0) + remainder;
      }
    }
  }

  final perDayGroup = <String, Map<String, int>>{
    for (final d in calendarDays) d: <String, int>{},
  };
  final dayTokens = <String, int>{for (final d in calendarDays) d: 0};
  final perDayTokensAgent = <String, Map<String, int>>{
    for (final d in calendarDays) d: <String, int>{},
  };
  final perDayTokensGroup = <String, Map<String, int>>{
    for (final d in calendarDays) d: <String, int>{},
  };
  final dayCost = <String, double>{for (final d in calendarDays) d: 0.0};
  final perDayCostAgent = <String, Map<String, double>>{
    for (final d in calendarDays) d: <String, double>{},
  };
  final perDayCostGroup = <String, Map<String, double>>{
    for (final d in calendarDays) d: <String, double>{},
  };
  for (final row in rollupRows) {
    if (row['previous'] == true) continue;
    final day = row['day']?.toString();
    if (day == null || !daySet.contains(day)) continue;
    final id = (row['group'] ?? uncategorisedGroupId).toString();
    final rawAgent = row['agent']?.toString();
    final agentName = (rawAgent == null || rawAgent.isEmpty) ? 'unknown' : rawAgent;
    final bucket = perDayGroup[day]!;
    bucket[id] = (bucket[id] ?? 0) + _intSeconds(row['active_seconds']);

    final tok = _intSeconds(row['tokens']);
    if (tok > 0) {
      dayTokens[day] = dayTokens[day]! + tok;
      perDayTokensAgent[day]![agentName] =
          (perDayTokensAgent[day]![agentName] ?? 0) + tok;
      perDayTokensGroup[day]![id] = (perDayTokensGroup[day]![id] ?? 0) + tok;
    }

    final cost = _nullableCost(row['cost_usd']);
    if (cost != null && cost > 0) {
      dayCost[day] = dayCost[day]! + cost;
      perDayCostAgent[day]![agentName] =
          (perDayCostAgent[day]![agentName] ?? 0.0) + cost;
      perDayCostGroup[day]![id] = (perDayCostGroup[day]![id] ?? 0.0) + cost;
    }
  }

  Map<String, int> sortedPositive(Map<String, int> raw) {
    final entries = raw.entries.where((e) => e.value > 0).toList()
      ..sort((a, b) {
        final c = b.value.compareTo(a.value);
        return c != 0 ? c : a.key.compareTo(b.key);
      });
    return <String, int>{for (final e in entries) e.key: e.value};
  }

  Map<String, double> sortedPositiveDouble(Map<String, double> raw) {
    final entries = raw.entries.where((e) => e.value > 0).toList()
      ..sort((a, b) {
        final c = b.value.compareTo(a.value);
        return c != 0 ? c : a.key.compareTo(b.key);
      });
    return <String, double>{
      for (final e in entries) e.key: double.parse(e.value.toStringAsFixed(6)),
    };
  }

  return calendarDays.map((day) {
    return <String, Object?>{
      'day': day,
      'active_seconds': dayTotals[day]!,
      'by_agent': sortedPositive(perDayAgent[day]!),
      'by_group': sortedPositive(perDayGroup[day]!),
      'tokens': dayTokens[day]!,
      'tokens_by_agent': sortedPositive(perDayTokensAgent[day]!),
      'tokens_by_group': sortedPositive(perDayTokensGroup[day]!),
      'cost_usd': double.parse(dayCost[day]!.toStringAsFixed(6)),
      'cost_by_agent': sortedPositiveDouble(perDayCostAgent[day]!),
      'cost_by_group': sortedPositiveDouble(perDayCostGroup[day]!),
    };
  }).toList();
}

/// ISO 8601 week (`YYYY-Www`) of a local `YYYY-MM-DD` day, or `null`.
String? isoWeekOf(String day) {
  final parsed = DateTime.tryParse(day);
  if (parsed == null || day.length != 10) return null;
  final d = DateTime.utc(parsed.year, parsed.month, parsed.day);
  final thursday = d.add(Duration(days: 4 - d.weekday));
  final yearStart = DateTime.utc(thursday.year, 1, 1);
  final week = thursday.difference(yearStart).inDays ~/ 7 + 1;
  return '${_pad4(thursday.year)}-W${_pad2(week)}';
}

/// Aggregate totals, agent/topic/group shares, billing breakdown, and daily
/// series for `"7d"`, `"30d"`, or `"all"`, optionally only for one topic
/// [group] (task 07).
///
/// Task 07 adds `by_group` (group rows of [Store.report] with
/// `group_by: "group"`), `daily[].by_group`, `group_weekly`
/// (`[{week, active_seconds, by_group}]`, ISO weeks, oldest first),
/// `group_agent` (`[{group, agent, works, active_seconds, cost_usd}]`),
/// `group_trend` (`[{group, seconds, previous_seconds, delta_seconds}]`, this
/// period vs the previous period of the same length; for `"all"` the last
/// [allTrendDays] days vs the [allTrendDays] days before, task 07 §10), and
/// `groups` (display info of every group in order, Uncategorised last).
/// Window of `group_trend` for the range `"all"` (task 07 §10).
const int allTrendDays = 30;

Map<String, Object?> statsReport(
  Store store, {
  Object? period = '7d',
  Object? group,
}) {
  final resolved = period ?? '7d';
  if (resolved is! String || !validPeriods.contains(resolved)) {
    throw ReportError('period must be "7d", "30d", or "all".');
  }

  final int? days;
  final int dailyDays;
  if (resolved == '7d') {
    days = 7;
    dailyDays = 7;
  } else if (resolved == '30d') {
    days = 30;
    dailyDays = 30;
  } else {
    days = null;
    dailyDays = 30;
  }

  final repAgent = store.report(days: days, groupBy: 'agent', group: group);
  final repTopic = store.report(days: days, groupBy: 'topic', group: group);
  final repDay = store.report(days: dailyDays, groupBy: 'day', group: group);
  final repGroup = store.report(days: days, groupBy: 'group', group: group);
  final groupsCfg = store.topicGroups();
  final rollupRows = store.rollup(
    days: days == null ? null : days * 2,
    splitDays: days,
    group: group,
  );
  final nowTs = _storeNowTs(store, repAgent);

  final rawTotals = repAgent['totals'] is Map
      ? Map<String, Object?>.from(repAgent['totals'] as Map)
      : const <String, Object?>{};
  final totalWorks = _intSeconds(rawTotals['works']);
  final totalSeconds = _intSeconds(rawTotals['active_seconds']);

  final totals = <String, Object?>{
    'works': totalWorks,
    'active_seconds': totalSeconds,
    'input_tokens': _nullableInt(rawTotals['input_tokens']),
    'output_tokens': _nullableInt(rawTotals['output_tokens']),
    'cache_read_tokens': _nullableInt(rawTotals['cache_read_tokens']),
    'cache_write_tokens': _nullableInt(rawTotals['cache_write_tokens']),
    'reasoning_tokens': _nullableInt(rawTotals['reasoning_tokens']),
    'works_with_tokens': _intSeconds(rawTotals['works_with_tokens']),
    'cost_usd': _nullableCost(rawTotals['cost_usd']),
  };

  final agentGroups = (repAgent['groups'] as List? ?? const []).cast<Map<String, Object?>>();
  final topicGroups = (repTopic['groups'] as List? ?? const []).cast<Map<String, Object?>>();

  final byAgent = _buildShares(agentGroups, totalSeconds, totalWorks);
  final byTopic = _buildShares(topicGroups, totalSeconds, totalWorks);
  for (var i = 0; i < byTopic.length && i < topicGroups.length; i++) {
    byTopic[i]['topic_key'] = topicGroups[i]['topic_key'];
    byTopic[i]['group'] = topicGroups[i]['group'] ?? uncategorisedGroupId;
    byTopic[i]['input_tokens'] = _nullableInt(topicGroups[i]['input_tokens']);
    byTopic[i]['output_tokens'] = _nullableInt(topicGroups[i]['output_tokens']);
  }
  final byGroup = (repGroup['groups'] as List? ?? const [])
      .cast<Map<String, Object?>>();

  final dailyAgents = dailyDays == days
      ? agentGroups
      : ((store.report(days: dailyDays, groupBy: 'agent', group: group)['groups']
                    as List? ??
                const [])
            .cast<Map<String, Object?>>());
  final daily = _buildDaily(
    store,
    dailyDays,
    nowTs,
    repDay,
    dailyAgents,
    group: group,
    rollupRows: rollupRows,
  );
  final groupExtras = _groupExtras(rollupRows, groupsCfg, hasPrevious: days != null);
  // §10: for "all", "This period vs last" compares the last 30 days (same day
  // boundaries as the 30-day range) with the 30 days before.
  final trend = days != null
      ? groupExtras.trend
      : _groupExtras(
          store.rollup(days: allTrendDays * 2, splitDays: allTrendDays, group: group),
          groupsCfg,
          hasPrevious: true,
        ).trend;

  final rawBilling = (repAgent['by_billing'] as List? ?? const []).take(20);
  final byBilling = <Map<String, Object?>>[];
  for (final raw in rawBilling) {
    if (raw is! Map) continue;
    final keyStr = (raw['key'] ?? 'unset').toString();
    final key = keyStr.length > 20 ? keyStr.substring(0, 20) : keyStr;
    final rawPlan = key == 'subscription' ? raw['plan'] : null;
    final planStr = rawPlan?.toString();
    final plan = (planStr != null && planStr.isNotEmpty)
        ? (planStr.length > 80 ? planStr.substring(0, 80) : planStr)
        : null;
    byBilling.add(<String, Object?>{
      'key': key,
      'plan': plan,
      'works': _intSeconds(raw['works']),
      'active_seconds': _intSeconds(raw['active_seconds']),
      'cost_usd': _nullableCost(raw['cost_usd']),
    });
  }

  final groupInfos = <Map<String, Object?>>[
    for (final id in [...groupsCfg.ids, uncategorisedGroupId])
      () {
        final info = groupsCfg.info(id);
        return <String, Object?>{
          'id': info.id,
          'name': info.name,
          'color': info.color,
          'icon': info.icon,
        };
      }(),
  ];

  return <String, Object?>{
    'period': resolved,
    'filters': <String, Object?>{'group': repAgent['filters'] is Map
        ? (repAgent['filters'] as Map)['group']
        : null},
    'totals': totals,
    'by_agent': byAgent,
    'by_topic': byTopic,
    'by_group': byGroup,
    'by_billing': byBilling,
    'daily': daily,
    'group_weekly': groupExtras.weekly,
    'group_agent': groupExtras.agent,
    'group_trend': trend,
    'groups': groupInfos,
  };
}

({
  List<Map<String, Object?>> weekly,
  List<Map<String, Object?>> agent,
  List<Map<String, Object?>> trend,
}) _groupExtras(
  List<Map<String, Object?>> rows,
  TopicGroups groups, {
  required bool hasPrevious,
}) {
  int position(String id) => groups.info(id).position;

  final weeks = <String, Map<String, int>>{};
  final agentCells = <String, Map<String, Object?>>{};
  final current = <String, int>{};
  final previous = <String, int>{};
  for (final row in rows) {
    final id = (row['group'] ?? uncategorisedGroupId).toString();
    final secs = _intSeconds(row['active_seconds']);
    if (row['previous'] == true) {
      previous[id] = (previous[id] ?? 0) + secs;
      continue;
    }
    current[id] = (current[id] ?? 0) + secs;
    final week = isoWeekOf((row['day'] ?? '').toString());
    if (week != null && secs > 0) {
      final bucket = weeks.putIfAbsent(week, () => <String, int>{});
      bucket[id] = (bucket[id] ?? 0) + secs;
    }
    final agentName = (row['agent'] ?? 'unknown').toString();
    final cell = agentCells.putIfAbsent(
      '$id\u0000$agentName',
      () => <String, Object?>{
        'group': id,
        'agent': agentName,
        'works': 0,
        'active_seconds': 0,
        'cost_usd': null,
      },
    );
    cell['works'] = (cell['works'] as int) + _intSeconds(row['works']);
    cell['active_seconds'] = (cell['active_seconds'] as int) + secs;
    final cost = _nullableCost(row['cost_usd']);
    if (cost != null) {
      cell['cost_usd'] = _nullableCost(((cell['cost_usd'] as double?) ?? 0) + cost);
    }
  }

  final weekly = (weeks.keys.toList()..sort()).map((week) {
    final byGroup = weeks[week]!;
    final ids = byGroup.keys.toList()
      ..sort((a, b) => position(a).compareTo(position(b)));
    return <String, Object?>{
      'week': week,
      'active_seconds': byGroup.values.fold<int>(0, (a, b) => a + b),
      'by_group': <String, int>{for (final id in ids) id: byGroup[id]!},
    };
  }).toList();

  final agent = agentCells.values.toList()
    ..sort((a, b) {
      final c = position(a['group'] as String).compareTo(position(b['group'] as String));
      if (c != 0) return c;
      final d = (b['active_seconds'] as int).compareTo(a['active_seconds'] as int);
      return d != 0 ? d : (a['agent'] as String).compareTo(b['agent'] as String);
    });

  final trend = <Map<String, Object?>>[];
  if (hasPrevious) {
    final ids = {...current.keys, ...previous.keys}.toList()
      ..sort((a, b) => position(a).compareTo(position(b)));
    for (final id in ids) {
      final now = current[id] ?? 0;
      final before = previous[id] ?? 0;
      trend.add(<String, Object?>{
        'group': id,
        'seconds': now,
        'previous_seconds': before,
        'delta_seconds': now - before,
      });
    }
  }
  return (weekly: weekly, agent: agent, trend: trend);
}

String _renderExportMarkdown(
  Map<String, Object?> period,
  Map<String, Object?> totals,
  List<Map<String, Object?>> daysGrouped,
  int cleanDays, {
  String? exactDay,
  int? exportLimit,
  List<Map<String, Object?>> byGroup = const [],
  String Function(String id, String name)? groupLabel,
  List<String> filters = const [],
  bool includeUsage = true,
}) {
  String sliceDate(Object? v) {
    final s = v?.toString() ?? '';
    return _mdInlineCap(s.length >= 10 ? s.substring(0, 10) : s, cap: 20);
  }

  final start = sliceDate(period['from']);
  final end = sliceDate(period['to']);
  final totalWorks = _intSeconds(totals['works']);
  final totalSecs = _intSeconds(totals['active_seconds']);
  final periodLine = exactDay != null
      ? 'Period: ${_mdInlineCap(exactDay, cap: 20)} (1 day)'
      : 'Period: $start to $end ($cleanDays days)';

  final lines = <String>[
    '# AI Monitor \u2014 Work Log',
    '',
    periodLine,
    if (filters.isNotEmpty) 'Filter: ${filters.join(' \u00b7 ')}',
    'Works: $totalWorks \u00b7 Active time: ${_formatDuration(totalSecs)}',
    if (exportLimit != null && totalWorks > exportLimit)
      'Note: Showing the latest $exportLimit of $totalWorks matching entries.',
  ];

  if (includeUsage) {
    final usageBits = <String>[];
    final itok = totals['input_tokens'] as int?;
    final otok = totals['output_tokens'] as int?;
    if (itok != null || otok != null) {
      final parts = <String>[];
      if (itok != null) parts.add('${_formatIntWithCommas(itok)} in');
      if (otok != null) parts.add('${_formatIntWithCommas(otok)} out');
      usageBits.add('Tokens: ${parts.join(', ')}');
    }
    final cost = totals['cost_usd'] as double?;
    if (cost != null) {
      usageBits.add('Cost: ${_formatUsd(cost)}');
    }
    if (usageBits.isNotEmpty) {
      lines.add(usageBits.join(' \u00b7 '));
    }
  }

  if (byGroup.isNotEmpty) {
    lines.addAll([
      '',
      '## By group',
      '',
      '| Group | Works | Active time | Share |',
      '| --- | ---: | ---: | ---: |',
    ]);
    for (final row in byGroup) {
      final id = (row['id'] ?? uncategorisedGroupId).toString();
      final name = (row['name'] ?? id).toString();
      final label = groupLabel?.call(id, name) ?? name;
      final share = (row['share'] as num?)?.toDouble() ?? 0.0;
      lines.add(
        '| ${_mdInlineCap(label, cap: 60)} | ${_intSeconds(row['works'])} | '
        '${_formatDuration(_intSeconds(row['active_seconds']))} | '
        '${(share * 100).round()}% |',
      );
    }
  }

  if (daysGrouped.isEmpty) {
    lines.addAll(['', 'No work entries recorded in this period.']);
    return '${lines.join('\n')}\n';
  }

  var exportedCount = 0;
  for (final dayEntry in daysGrouped) {
    final dayLabel = _mdInlineCap(dayEntry['day'] ?? 'unknown', cap: 32);
    lines.addAll(['', '## $dayLabel']);
    final works = (dayEntry['works'] as List? ?? const []).cast<Map<String, Object?>>();
    for (final work in works) {
      exportedCount++;
      final title = _mdInlineCap(work['title'] ?? 'Untitled work', cap: 160);
      final agent = _mdInlineCap(work['agent'] ?? 'Unknown agent', cap: 80);
      final topic = _mdInlineCap(work['topic'] ?? defaultTopic, cap: 60);
      final duration = _formatDuration(_intSeconds(work['active_seconds']));
      final rawState = (work['outcome'] ?? work['status'] ?? '').toString();
      final stateLabel = _mdInlineCap(rawState.replaceAll('_', ' '), cap: 40);

      final metaParts = <String>[
        'Agent: $agent',
        'Topic: $topic',
        'Time: $duration',
      ];
      if (stateLabel.isNotEmpty) metaParts.add('Status: $stateLabel');

      lines.addAll(['', '### $title', '- ${metaParts.join(' \u00b7 ')}']);

      final summary = _mdBlockCap(work['summary'], cap: 2000);
      if (summary.isNotEmpty) {
        lines.addAll(['', summary]);
      }

      final highlights = (work['highlights'] as List? ?? const [])
          .map((h) => _mdInlineCap(h, cap: 200))
          .where((h) => h.isNotEmpty)
          .toList();
      if (highlights.isNotEmpty) {
        lines.addAll(['', 'Highlights:']);
        for (final bullet in highlights) {
          lines.add('- $bullet');
        }
      }
    }
  }

  if (totalWorks > exportedCount) {
    lines.addAll(['', 'Showing the latest $exportedCount of $totalWorks works.']);
  }
  return '${lines.join('\n')}\n';
}

/// One CSV cell: RFC 4180 quoting; text starting with `=`, `+`, `-` or `@` is
/// prefixed with `'` (spreadsheet formula injection guard).
String csvCell(Object? value) {
  var text = switch (value) {
    null => '',
    final double d => d.isFinite
        ? d.toStringAsFixed(6).replaceFirst(RegExp(r'\.?0+$'), '')
        : '',
    _ => value.toString(),
  };
  if (text.isNotEmpty && '=+-@'.contains(text[0])) text = "'$text";
  if (text.contains(RegExp('[",\r\n]'))) {
    text = '"${text.replaceAll('"', '""')}"';
  }
  return text;
}

/// Render CSV (header + one row per work, CRLF line ends) for [works] from
/// [Store.exportWorks]. [groupLabel] turns a group id into the shown name.
String renderCsv(
  List<Map<String, Object?>> works, {
  required String Function(String id) groupLabel,
}) {
  final buf = StringBuffer()..write('${csvColumns.join(',')}\r\n');
  for (final w in works) {
    final cells = <Object?>[
      for (final col in csvColumns)
        switch (col) {
          'group' => groupLabel((w['group'] ?? uncategorisedGroupId).toString()),
          _ => w[col],
        },
    ];
    buf.write('${cells.map(csvCell).join(',')}\r\n');
  }
  return buf.toString();
}

/// Export work history atomically as Markdown or CSV (`0700` dir, `0600` file)
/// and return the written file path.
///
/// Both formats follow the view's filters (range, [topic], [agent], [group];
/// task 07 §8.12): Markdown lists the works by day with a "By group" section,
/// CSV has one row per work, oldest first. [groupLabel] maps a group id
/// (and its English name) to the shown name (default: the English name).
String exportReport(
  Store store, {
  Object? days = defaultExportDays,
  Object? day,
  Object? fmt = 'markdown',
  Object? topic,
  Object? agent,
  Object? group,
  Object? query,
  String Function(String id, String name)? groupLabel,
  String? targetDir,
  Map<String, String>? environment,
  int? expectedUid,
  bool includeUsage = true,
}) {
  if (fmt is! String || !validExportFormats.contains(fmt)) {
    throw ReportError('fmt must be "markdown" or "csv".');
  }
  final cleanDays = _validateDays(days, defaultExportDays);
  final cleanDay = day is String && day.trim().isNotEmpty ? day.trim() : null;

  final rawDir = targetDir ?? defaultExportDir(environment: environment);
  String directory;
  try {
    directory = preparePrivateDir(
      rawDir,
      label: 'export folder',
      expectedUid: expectedUid,
    );
  } on StoreError catch (e) {
    throw ReportError(e.message);
  }

  // Only the queries the chosen format needs (round 2, finding e).
  final String content;
  final int nowTs;
  if (fmt == 'csv') {
    final groups = store.topicGroups();
    final works = store.exportWorks(
      days: cleanDays,
      day: cleanDay,
      topic: topic,
      agent: agent,
      group: group,
      query: query,
    );
    nowTs = _storeNowTs(store);
    content = renderCsv(
      works,
      groupLabel: (id) {
        final name = groups.info(id).name;
        return groupLabel?.call(id, name) ?? name;
      },
    );
  } else {
    // §8.12: Markdown follows the same range/topic/agent/group filters as CSV.
    final rep = store.report(
      days: cleanDays,
      day: cleanDay,
      groupBy: 'group',
      topic: topic,
      agent: agent,
      group: group,
      query: query,
    );
    nowTs = _storeNowTs(store, rep);
    final rawTotals = rep['totals'] is Map
        ? Map<String, Object?>.from(rep['totals'] as Map)
        : const <String, Object?>{};
    final totals = <String, Object?>{
      'works': _intSeconds(rawTotals['works']),
      'active_seconds': _intSeconds(rawTotals['active_seconds']),
      'input_tokens': _nullableInt(rawTotals['input_tokens']),
      'output_tokens': _nullableInt(rawTotals['output_tokens']),
      'cost_usd': _nullableCost(rawTotals['cost_usd']),
    };
    final period = rep['period'] is Map
        ? Map<String, Object?>.from(rep['period'] as Map)
        : const <String, Object?>{};
    final collected = <Map<String, Object?>>[];
    final seenIds = <String>{};
    String? cursorStartedAt;
    String? cursorId;
    while (collected.length < maxMarkdownExportWorks) {
      final page = store.list(
        days: cleanDays,
        day: cleanDay,
        topic: topic,
        agent: agent,
        group: group,
        query: query,
        status: 'all',
        limit: maxListWorks,
        beforeStartedAt: cursorStartedAt,
        beforeId: cursorId,
      );
      if (page.isEmpty) break;
      for (final row in page) {
        if (collected.length >= maxMarkdownExportWorks) break;
        final id = (row['id'] ?? '').toString();
        if (id.isNotEmpty && !seenIds.add(id)) continue;
        collected.add(row);
      }
      if (page.length < maxListWorks) break;
      final last = page.last;
      final nextStarted = last['started_at']?.toString();
      final nextId = last['id']?.toString();
      if (nextStarted == null ||
          nextStarted.isEmpty ||
          nextId == null ||
          nextId.isEmpty) {
        break;
      }
      cursorStartedAt = nextStarted;
      cursorId = nextId;
    }
    final daysGrouped = groupHistoryWorksByDay(
      collected,
      exactDay: cleanDay,
      nowTs: nowTs,
    );
    final byGroup = (rep['groups'] as List? ?? const []).cast<Map<String, Object?>>();
    final filterBits = <String>[
      if (cleanDay != null) 'Day: ${_mdInlineCap(cleanDay, cap: 20)}',
      if (topic is String && topic.trim().isNotEmpty) 'Topic: ${_mdInlineCap(topic, cap: 60)}',
      if (agent is String && agent.trim().isNotEmpty) 'Agent: ${_mdInlineCap(agent, cap: 80)}',
      if (group is String && group.isNotEmpty)
        'Group: ${_mdInlineCap(() {
          final name = store.topicGroups().info(group).name;
          return groupLabel?.call(group, name) ?? name;
        }(), cap: 60)}',
      if (query is String && query.trim().isNotEmpty) 'Search: ${_mdInlineCap(query, cap: 80)}',
    ];
    content = _renderExportMarkdown(
      period,
      totals,
      daysGrouped,
      cleanDays,
      exactDay: cleanDay,
      exportLimit: maxMarkdownExportWorks,
      byGroup: byGroup,
      groupLabel: groupLabel,
      filters: filterBits,
      includeUsage: includeUsage,
    );
  }
  final todayDay = _isoDate(_localDate(nowTs));
  final fileDay = cleanDay ?? todayDay;

  final destPath = p.join(
    directory,
    'ai-monitor-$fileDay.${fmt == 'csv' ? 'csv' : 'md'}',
  );
  final destInfo = fileIdentity(destPath, noFollow: true);
  if (destInfo != null) {
    final uid = expectedUid ?? fileOwnerUid;
    final type = destInfo.mode & 0xf000;
    if (type == 0xa000) {
      throw ReportError('Refusing export file $destPath: it is a symbolic link.');
    }
    if (type != 0x8000) {
      throw ReportError('Refusing export file $destPath: it is not a regular file.');
    }
    if (destInfo.uid != uid) {
      throw ReportError('Refusing export file $destPath: it belongs to another user.');
    }
  }

  try {
    atomicPrivateWrite(destPath, content, privateFolder: true);
  } on FileSystemException catch (e) {
    throw ReportError(
      'Could not write export file $destPath: ${e.osError?.message ?? e.message}.',
    );
  }
  return destPath;
}

/// Read-only status snapshot for the COSMIC panel applet and KDE/Hyprland tray.
///
/// Returns `{ok: true, active, paused, done_today, live}` without creating the
/// database when it does not exist yet and without reading any agent configs.
/// Returns `{ok: false}` if the database path fails safety or schema checks.
Map<String, Object?> barStatusSnapshot({
  String? dataDir,
  String? configPath,
  Map<String, String>? environment,
  int? expectedUid,
  int Function()? clock,
}) {
  try {
    final dir = dataDir ?? defaultDataDir(environment: environment);
    final dbPath = p.join(dir, dbFileName);
    final info = fileIdentity(dbPath, noFollow: true);
    if (info == null) {
      if (FileSystemEntity.typeSync(dbPath, followLinks: false) ==
          FileSystemEntityType.notFound) {
        return <String, Object?>{
          'ok': true,
          'active': 0,
          'paused': 0,
          'done_today': 0,
          'receiving': 0,
          'live': const <Map<String, Object?>>[],
          'recent': const <Map<String, Object?>>[],
        };
      }
      return const <String, Object?>{'ok': false};
    }

    final store = openStoreReadOnly(
      dataDir: dir,
      configPath: configPath,
      environment: environment,
      expectedUid: expectedUid,
      clock: clock,
    );
    try {
      final nowTs = _storeNowTs(store);
      final today = todayReport(store);
      final liveRaw = today['live'] as List<Map<String, Object?>>;
      final doneRaw = today['done'] as List<Map<String, Object?>>;
      final recentCandidates = <({Map<String, Object?> item, String id})>[];
      for (final item in doneRaw) {
        if (item['client'] == manualEntryClient) continue;
        final refRaw = (item['updated_at'] ?? item['ended_at'] ?? item['started_at'])?.toString();
        final parsed = refRaw == null ? null : DateTime.tryParse(refRaw.trim());
        if (parsed == null) continue;
        final age = nowTs - (parsed.toUtc().millisecondsSinceEpoch ~/ 1000);
        if (age < -60 || age > 300) continue;
        recentCandidates.add((item: item, id: (item['id'] ?? '').toString()));
      }
      final deadIds = store.deadOwnerWorkIds([
        for (final item in liveRaw) (item['id'] ?? '').toString(),
        for (final c in recentCandidates) c.id,
      ]);
      var active = 0;
      var paused = 0;
      var receiving = 0;
      final liveSummary = <Map<String, Object?>>[];
      for (final item in liveRaw) {
        final id = (item['id'] ?? '').toString();
        if (id.isNotEmpty && deadIds.contains(id)) continue;
        final status = (item['status'] ?? '').toString();
        if (status == 'paused') {
          paused++;
        } else {
          active++;
        }
        receiving++;
        if (liveSummary.length < 5) {
          final title = collapseSpaces(
            (item['title'] ?? '').toString().replaceAll(_controlInlineRe, ' '),
          );
          final agent = collapseSpaces(
            (item['agent'] ?? '').toString().replaceAll(_controlInlineRe, ' '),
          );
          liveSummary.add(<String, Object?>{
            'title': title,
            'agent': agent,
            'status': status == 'paused' ? 'paused' : 'active',
          });
        }
      }
      final recentSummary = <Map<String, Object?>>[];
      for (final c in recentCandidates) {
        if (c.id.isNotEmpty && deadIds.contains(c.id)) continue;
        final item = c.item;
        receiving++;
        if (recentSummary.length < 3) {
          final title = collapseSpaces(
            (item['title'] ?? '').toString().replaceAll(_controlInlineRe, ' '),
          );
          final agent = collapseSpaces(
            (item['agent'] ?? '').toString().replaceAll(_controlInlineRe, ' '),
          );
          recentSummary.add(<String, Object?>{
            'title': title,
            'agent': agent,
          });
        }
      }
      return <String, Object?>{
        'ok': true,
        'active': active,
        'paused': paused,
        'done_today': doneRaw.length,
        'receiving': receiving,
        'live': liveSummary,
        'recent': recentSummary,
      };
    } finally {
      store.close();
    }
  } on StoreError {
    return const <String, Object?>{'ok': false};
  } on Object {
    return const <String, Object?>{'ok': false};
  }
}
