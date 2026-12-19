/// Pure view logic ported from `omarchy-ai-monitor/Model.js`.
///
/// Zero Flutter imports so every map geometry formula, drop threshold, 2-lane
/// day timeline, stacked daily chart series, and filter collector can be unit-tested
/// directly in `maprisma_ai_monitor_core`.
library;

import 'dart:math' as math;

import 'agents.dart';
import 'sanitize.dart';
import 'topic_groups.dart';
import 'topics.dart';

/// Fixed visual identity for each known agent.
const Map<String, ({String short, int colorValue})> agentVisuals = {
  'claude': (short: 'Cl', colorValue: 0xFFD97757),
  'agy': (short: 'Ag', colorValue: 0xFF5B8DEF),
  'gemini': (short: 'Ge', colorValue: 0xFFA78BFA),
  'opencode': (short: 'Oc', colorValue: 0xFF9CBA64),
  'copilot': (short: 'Co', colorValue: 0xFF56B6C2),
  'lmstudio': (short: 'LM', colorValue: 0xFFE0B45E),
  'codex': (short: 'Cx', colorValue: 0xFF5FB38F),
  'goose': (short: 'Go', colorValue: 0xFFE06C75),
  'pi': (short: 'Pi', colorValue: 0xFF4EC9B0),
};

const List<int> extraAgentColors = <int>[
  0xFFC678DD,
  0xFF61AFEF,
  0xFFD19A66,
  0xFF98C379,
  0xFFBE5046,
  0xFF7F848E,
];

/// Map an agent name to its known agent id (`"claude"`, `"agy"`, …) or `""`.
String matchAgent(Object? name) => agentKey(name) ?? '';

/// Two-letter map node initials for an agent.
String agentInitials(String id, [String? label]) {
  final known = agentVisuals[id];
  if (known != null) return known.short;
  final raw = (label != null && label.isNotEmpty) ? label : (id.isNotEmpty ? id : '?');
  final words = raw
      .replaceAll(RegExp(r'[^A-Za-z0-9 ]'), ' ')
      .trim()
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty)
      .toList();
  if (words.length >= 2) {
    return '${words[0][0]}${words[1][0]}'.toUpperCase();
  }
  final word = words.isEmpty ? '?' : words.first;
  final first = word.substring(0, 1).toUpperCase();
  final second = word.length > 1 ? word.substring(1, 2).toLowerCase() : '';
  return '$first$second';
}

/// Stable ARGB colour integer per agent name.
int agentColorValue(Object? name) {
  final id = matchAgent(name);
  final vis = id.isNotEmpty ? agentVisuals[id] : null;
  if (vis != null) return vis.colorValue;
  final text = name?.toString() ?? '';
  var hash = 0;
  for (var i = 0; i < text.length; i++) {
    hash = (hash * 31 + text.codeUnitAt(i)) % 1000003;
  }
  return extraAgentColors[hash % extraAgentColors.length];
}

/// Hex colour string `#rrggbb` per agent name (matches `Model.js`).
String agentColorHex(Object? name) {
  final rgb = agentColorValue(name) & 0xFFFFFF;
  return '#${rgb.toRadixString(16).padLeft(6, '0')}';
}

/// Filter open [works] belonging to agent [id].
List<Map<String, Object?>> worksOfAgent(
  List<Map<String, Object?>> works,
  String id,
) {
  final lowerId = id.toLowerCase();
  return works.where((w) {
    final matched = matchAgent(w['agent']);
    if (matched.isNotEmpty) return matched == id;
    final slug = normalizeAgentSlug(w['agent']);
    return slug != null && slug == lowerId;
  }).toList();
}

/// Points on a circle for [count] nodes, starting at the top and going clockwise.
List<({double x, double y})> ringPoints(
  int count,
  double cx,
  double cy,
  double radius,
) {
  final out = <({double x, double y})>[];
  final denom = count < 1 ? 1 : count;
  for (var i = 0; i < count; i++) {
    final angle = -math.pi / 2 + (2 * math.pi * i) / denom;
    out.add((x: cx + radius * math.cos(angle), y: cy + radius * math.sin(angle)));
  }
  return out;
}

double pointDistance(double ax, double ay, double bx, double by) {
  final dx = ax - bx;
  final dy = ay - by;
  return math.sqrt(dx * dx + dy * dy);
}

/// Responsive hub, node, ring, label, padding, height, and drag-reach geometry
/// for a Map canvas.
typedef MapGeometry = ({
  double cx,
  double cy,
  double hubR,
  double nodeD,
  double ringR,
  double reach,
  double labelW,
  double pad,
  double height,
});

MapGeometry computeMapGeometry(
  double width,
  double height, {
  double unit = 1.0,
  double labelH = 0.0,
  bool fit = false,
}) {
  final u = unit > 0 ? unit : 1.0;
  final w = width < 0 ? 0.0 : width;
  final h = height < 0 ? 0.0 : height;
  final side = fit ? w : math.min(w, h);
  final hubR = math.max(36 * u, math.min(56 * u, side * 0.12));
  final nodeD = math.max(40 * u, math.min(54 * u, side * 0.135));
  final labelW = math.max(96 * u, 2.4 * nodeD);
  final pad = math.max(14 * u, 0.3 * nodeD);
  final minR = hubR + nodeD;
  final maxR = 180 * u;
  final rW = (w - 2 * pad) / 2 - labelW / 2;
  final rH = fit ? double.infinity : (h - 2 * pad - nodeD - labelH) / 2;
  final ringR = math.max(minR, math.min(maxR, math.min(rW, rH)));
  final outH = fit ? 2 * ringR + nodeD + labelH + 2 * pad : h;
  final cx = w / 2;
  final cy = outH / 2 - labelH / 2;
  final reach = math.max(
    0.0,
    math.min(math.min(cx, w - cx), math.min(cy, outH - cy)) - nodeD / 2,
  );
  return (
    cx: cx,
    cy: cy,
    hubR: hubR,
    nodeD: nodeD,
    ringR: ringR,
    reach: reach,
    labelW: labelW,
    pad: pad,
    height: outH,
  );
}

/// Interpret a drag drop on the Map: `"connect"`, `"disconnect"`, or `"none"`.
String computeDropAction({
  required double dropX,
  required double dropY,
  required double hubX,
  required double hubY,
  required double hubRadius,
  required double ringRadius,
  required bool connected,
  double? reach,
}) {
  final d = pointDistance(dropX, dropY, hubX, hubY);
  if (d <= hubRadius * 1.25) return connected ? 'none' : 'connect';
  var away = ringRadius + hubRadius * 0.6;
  if (reach != null && reach > ringRadius) {
    away = math.min(away, ringRadius + (reach - ringRadius) * 0.8);
  }
  if (connected && d >= away) return 'disconnect';
  return 'none';
}

/// Live active seconds of [work] at [nowMs] given snapshot timestamp [snapshotAtMs].
int liveWorkSeconds(Map<String, Object?>? work, int snapshotAtMs, int nowMs) {
  final raw = work?['active_seconds'];
  final base = raw is num && raw > 0 ? raw.toInt() : 0;
  if (work == null || work['status'] != 'active') return base;
  final delta = (nowMs - snapshotAtMs) ~/ 1000;
  return base + (delta > 0 ? delta : 0);
}

String _pad2(int n) => n < 10 ? '0$n' : '$n';

/// Format seconds as a running clock (`"1:02:05"`).
String formatClock(int seconds) {
  final s = seconds < 0 ? 0 : seconds;
  return '${s ~/ 3600}:${_pad2((s % 3600) ~/ 60)}:${_pad2(s % 60)}';
}

/// Split seconds into hours and minutes (`{h, m, mm}`).
({int h, int m, String mm}) splitHm(int seconds) {
  final mins = (seconds < 0 ? 0 : seconds) ~/ 60;
  return (h: mins ~/ 60, m: mins % 60, mm: _pad2(mins % 60));
}

/// Local calendar date `"YYYY-MM-DD"`.
String localDayString(DateTime date) {
  final local = date.toLocal();
  return '${local.year.toString().padLeft(4, '0')}-${_pad2(local.month)}-${_pad2(local.day)}';
}

/// One block on a 24-hour day timeline bar.
final class DayTimelineBlock {
  DayTimelineBlock({
    required this.from,
    required this.to,
    required this.colorValue,
    required this.work,
    this.fromMs = 0,
    this.toMs = 0,
    this.lane = 0,
    this.lanes = 1,
    this.overflowed = false,
  });

  final double from; // 0.0..1.0
  final double to; // 0.0..1.0
  final int colorValue;
  final Map<String, Object?> work;
  final int fromMs;
  final int toMs;
  int lane;
  int lanes;
  bool overflowed;
}

/// Compute 24-hour timeline blocks for one local day (`"YYYY-MM-DD"`), optionally
/// placing overlapping works into up to 2 lanes and marking overflowed 3+ overlaps.
List<DayTimelineBlock> computeDayBlocks(
  List<Map<String, Object?>> works,
  String day,
  int nowMs, {
  bool splitLanes = true,
}) {
  final parts = day.split('-');
  if (parts.length != 3) return <DayTimelineBlock>[];
  final y = int.tryParse(parts[0]);
  final m = int.tryParse(parts[1]);
  final d = int.tryParse(parts[2]);
  if (y == null || m == null || d == null) return <DayTimelineBlock>[];

  final start = DateTime(y, m, d).millisecondsSinceEpoch;
  final end = DateTime(y, m, d + 1).millisecondsSinceEpoch;
  final span = end - start;
  if (span <= 0) return <DayTimelineBlock>[];

  final out = <DayTimelineBlock>[];
  for (final w in works) {
    final startRaw = w['started_at'];
    if (startRaw is! String) continue;
    final a = DateTime.tryParse(startRaw);
    if (a == null) continue;
    final endRaw = w['ended_at'];
    final DateTime b;
    if (endRaw is String && endRaw.isNotEmpty) {
      b = DateTime.tryParse(endRaw) ?? DateTime.fromMillisecondsSinceEpoch(nowMs);
    } else if (w['status'] == 'paused') {
      final pausedRef = w['paused_at'] ?? w['updated_at'] ?? startRaw;
      b = (pausedRef is String ? DateTime.tryParse(pausedRef) : null) ?? a;
    } else {
      b = DateTime.fromMillisecondsSinceEpoch(nowMs);
    }
    final aMs = a.millisecondsSinceEpoch;
    final bMs = math.max(b.millisecondsSinceEpoch, aMs);
    if (bMs < start || aMs >= end || (aMs < start && bMs <= start)) continue;
    final fromMs = math.max(start, aMs);
    final toMs = math.min(end, bMs);
    final f = (fromMs - start) / span;
    final t = math.min(1.0, math.max(f + 0.004, (toMs - start) / span));
    out.add(
      DayTimelineBlock(
        from: f,
        to: t,
        colorValue: agentColorValue(w['agent']),
        work: w,
        fromMs: fromMs,
        toMs: toMs,
      ),
    );
  }

  if (!splitLanes || out.length < 2) return out;
  final ordered = List<DayTimelineBlock>.from(out)
    ..sort((x, y) {
      final c = x.from.compareTo(y.from);
      return c != 0 ? c : x.to.compareTo(y.to);
    });
  final ends = <double>[-1.0, -1.0];
  var used = 1;
  for (final blk in ordered) {
    final int lane;
    if (ends[0] <= blk.from) {
      lane = 0;
    } else if (ends[1] <= blk.from) {
      lane = 1;
    } else {
      blk.overflowed = true;
      lane = ends[1] < ends[0] ? 1 : 0;
    }
    blk.lane = lane;
    ends[lane] = math.max(ends[lane], blk.to);
    if (lane == 1) used = 2;
  }
  for (final blk in out) {
    blk.lanes = used;
  }
  return out;
}

/// One stacked bar segment for the Stats daily chart.
typedef DailyBarPart = ({String agent, int seconds, int colorValue});

/// One day bar in the Stats daily chart.
typedef DailyBarEntry = ({String day, int total, List<DailyBarPart> parts});

/// Convert `stats['daily']` into stacked bar data for the last [count] days.
({List<DailyBarEntry> bars, int maxSeconds}) computeDailyBars(
  List<Map<String, Object?>> daily,
  int count,
) {
  final slice = daily.length > count ? daily.sublist(daily.length - count) : daily;
  var maxSeconds = 0;
  final bars = <DailyBarEntry>[];
  for (final d in slice) {
    final rawMap = d['by_agent'];
    final parts = <DailyBarPart>[];
    if (rawMap is Map) {
      final keys = rawMap.keys.map((k) => k.toString()).toList()..sort();
      for (final agent in keys) {
        final rawSec = rawMap[agent];
        final secs = rawSec is num && rawSec > 0 ? rawSec.toInt() : 0;
        if (secs > 0) {
          parts.add((agent: agent, seconds: secs, colorValue: agentColorValue(agent)));
        }
      }
    }
    final rawTotal = d['active_seconds'];
    final total = rawTotal is num && rawTotal > 0 ? rawTotal.toInt() : 0;
    if (total > maxSeconds) maxSeconds = total;
    bars.add((day: (d['day'] ?? '').toString(), total: total, parts: parts));
  }
  return (bars: bars, maxSeconds: maxSeconds);
}

/// Sorted, distinct, non-empty values of [field] across history days merged with [known].
List<String> collectFilterValues(
  List<Map<String, Object?>> days,
  String field, [
  List<String> known = const <String>[],
]) {
  final seen = <String>{};
  final out = <String>[];
  void add(Object? value) {
    final text = value?.toString().trim() ?? '';
    if (text.isEmpty) return;
    if (seen.add(text.toLowerCase())) out.add(text);
  }

  for (final k in known) {
    add(k);
  }
  for (final d in days) {
    final works = d['works'];
    if (works is List) {
      for (final w in works) {
        if (w is Map) add(w[field]);
      }
    }
  }
  out.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  return out;
}

/// Change-detection signature for snapshots (ignores live clock ticks).
String snapshotSignature({
  required Map<String, Object?> today,
  required Map<String, Object?> stats7,
}) {
  String ids(Object? list) {
    if (list is! List) return '';
    return list
        .whereType<Map>()
        .map((w) => '${w['id']}:${w['status']}')
        .join(',');
  }

  final totals = stats7['totals'] is Map ? stats7['totals'] as Map : const {};
  return '${today['day'] ?? ''}|${ids(today['live'])}|${ids(today['done'])}|${totals['works'] ?? 0}';
}

/// First-word tokens too generic to form an automatic prefix family.
const Set<String> _prefixStopwords = <String>{
  'the',
  'a',
  'an',
  'my',
  'new',
  'old',
  'all',
  'fix',
  'add',
  'update',
  'general',
  'misc',
  'other',
  'local',
  'linux',
  'home',
};

/// Last-word tokens too generic to absorb unrelated `<modifier> <word>` topics.
const Set<String> _suffixStopwords = <String>{
  ..._prefixStopwords,
  'review',
  'release',
  'releases',
  'setup',
  'test',
  'tests',
  'monitor',
  'app',
  'apps',
  'cli',
  'ui',
  'bug',
  'task',
  'work',
  'help',
  'info',
  'tool',
  'tools',
};

final RegExp _wsSplit = RegExp(r'\s+');

String _normGroupId(Object? raw) {
  final s = raw?.toString().trim() ?? '';
  return s.isEmpty ? uncategorisedGroupId : s;
}

String _displayTopic(Object? raw) {
  final s = raw?.toString().trim() ?? '';
  return s.isEmpty ? defaultTopic : s;
}

int _compareWorkRecency(Map<String, Object?> a, Map<String, Object?> b) {
  final sa = (a['started_at'] ?? '').toString();
  final sb = (b['started_at'] ?? '').toString();
  final byStart = sb.compareTo(sa);
  if (byStart != 0) return byStart;
  final ia = (a['id'] ?? '').toString();
  final ib = (b['id'] ?? '').toString();
  return ib.compareTo(ia);
}

/// Computes `topicKey -> (rootKey, displayLabel)` within a single topic group.
Map<String, ({String rootKey, String label})> _buildGroupClusters(
  Map<String, ({String display, int weight})> topicsInGroup,
  Map<String, String> standaloneKnown,
) {
  // Pass 1: count distinct topicKeys per eligible first token.
  final byFirst = <String, List<String>>{};
  for (final key in topicsInGroup.keys) {
    final tokens = key.split(_wsSplit);
    if (tokens.isEmpty) continue;
    final first = tokens.first;
    if (first.length >= 2 && !_prefixStopwords.contains(first)) {
      byFirst.putIfAbsent(first, () => <String>[]).add(key);
    }
  }

  final familyRoots = <String>{
    for (final entry in byFirst.entries)
      if (entry.value.length >= 2) entry.key,
  };

  // Pass 2: collect standalone 1-word topics present in this group or knownTopics.
  final standalone = <String, String>{...standaloneKnown};
  for (final entry in topicsInGroup.entries) {
    final tokens = entry.key.split(_wsSplit);
    if (tokens.length == 1 &&
        entry.key.length >= 3 &&
        !_suffixStopwords.contains(entry.key)) {
      standalone[entry.key] = entry.value.display;
    }
  }

  final keyToRoot = <String, String>{};
  for (final key in topicsInGroup.keys) {
    final tokens = key.split(_wsSplit);
    final first = tokens.isNotEmpty ? tokens.first : key;
    if (familyRoots.contains(first)) {
      keyToRoot[key] = first;
    } else if (tokens.length >= 2 && standalone.containsKey(tokens.last)) {
      keyToRoot[key] = tokens.last;
    } else {
      keyToRoot[key] = key;
    }
  }

  // Group member keys by root to pick a deterministic display label.
  final rootMembers = <String, List<String>>{};
  for (final entry in keyToRoot.entries) {
    rootMembers.putIfAbsent(entry.value, () => <String>[]).add(entry.key);
  }

  final rootLabel = <String, String>{};
  for (final entry in rootMembers.entries) {
    final root = entry.key;
    final members = entry.value;
    if (topicsInGroup.containsKey(root)) {
      rootLabel[root] = topicsInGroup[root]!.display;
    } else if (standalone.containsKey(root) && members.length > 1) {
      rootLabel[root] = standalone[root]!;
    } else if (members.length == 1) {
      final only = members.first;
      // If absorbed into a standalone known topic (e.g. "Linux Gaming" -> "Gaming"),
      // keep the standalone root label for consistency across views.
      if (root != only && standalone.containsKey(root)) {
        rootLabel[root] = standalone[root]!;
      } else {
        rootLabel[root] = topicsInGroup[only]!.display;
      }
    } else {
      // Multi-topic prefix family without an exact 1-word topic (e.g. "Pi CLI", "Pi Review"):
      // take the first whitespace token of the highest-weight member (tie-break: lexicographical).
      members.sort((a, b) {
        final wa = topicsInGroup[a]!.weight;
        final wb = topicsInGroup[b]!.weight;
        if (wb != wa) return wb.compareTo(wa);
        return topicsInGroup[a]!.display.compareTo(topicsInGroup[b]!.display);
      });
      final bestDisplay = topicsInGroup[members.first]!.display;
      rootLabel[root] = bestDisplay.split(_wsSplit).first;
    }
  }

  return <String, ({String rootKey, String label})>{
    for (final entry in keyToRoot.entries)
      entry.key: (rootKey: entry.value, label: rootLabel[entry.value]!),
  };
}

Map<String, String> _standaloneKnownMap(Iterable<String> knownTopics) {
  final out = <String, String>{};
  for (final raw in knownTopics) {
    final display = raw.trim();
    if (display.isEmpty) continue;
    final key = topicKey(display);
    final tokens = key.split(_wsSplit);
    if (tokens.length == 1 &&
        key.length >= 3 &&
        !_suffixStopwords.contains(key)) {
      out.putIfAbsent(key, () => display);
    }
  }
  return out;
}

/// A collapsed/expandable topic cluster of works for Today or History.
class TopicWorkCluster {
  const TopicWorkCluster({
    required this.id,
    required this.rootKey,
    required this.label,
    required this.group,
    required this.works,
    required this.totalSeconds,
    required this.subTopics,
    required this.agents,
  });

  final String id;
  final String rootKey;
  final String label;
  final String group;
  final List<Map<String, Object?>> works;
  final int totalSeconds;
  final List<String> subTopics;
  final List<String> agents;

  int get totalWorks => works.length;
}

String _dominantGroup(
  Map<String, ({int secs, int count})> groupTotals,
) {
  if (groupTotals.isEmpty) return uncategorisedGroupId;
  final entries = groupTotals.entries.toList()
    ..sort((a, b) {
      // Prefer non-uncategorised when seconds & count tie.
      if (b.value.secs != a.value.secs) {
        return b.value.secs.compareTo(a.value.secs);
      }
      if (b.value.count != a.value.count) {
        return b.value.count.compareTo(a.value.count);
      }
      final aUncat = a.key == uncategorisedGroupId ? 1 : 0;
      final bUncat = b.key == uncategorisedGroupId ? 1 : 0;
      if (aUncat != bUncat) return aUncat.compareTo(bUncat);
      return a.key.compareTo(b.key);
    });
  return entries.first.key;
}

/// Groups [works] into deterministic topic clusters.
///
/// When [preserveOrder] is true (e.g. Today's finished list, already ordered by
/// completion time), cluster members and clusters keep their input order.
/// Otherwise works and clusters are sorted by `(started_at, id)` descending.
List<TopicWorkCluster> groupWorksByTopicCluster(
  List<Map<String, Object?>> works, {
  Iterable<String> knownTopics = const <String>[],
  bool preserveOrder = false,
}) {
  if (works.isEmpty) return const <TopicWorkCluster>[];
  final standaloneKnown = _standaloneKnownMap(knownTopics);

  // Collect topic weights (by task count, keeping most frequent display casing).
  final topicDisplays = <String, Map<String, int>>{};
  for (final w in works) {
    final display = _displayTopic(w['topic']);
    final key = topicKey(display);
    final displays = topicDisplays.putIfAbsent(key, () => <String, int>{});
    displays[display] = (displays[display] ?? 0) + 1;
  }

  final summary = <String, ({String display, int weight})>{};
  for (final tEntry in topicDisplays.entries) {
    final variants = tEntry.value.entries.toList()
      ..sort((a, b) {
        if (b.value != a.value) return b.value.compareTo(a.value);
        return a.key.compareTo(b.key);
      });
    final total = tEntry.value.values.fold<int>(0, (s, v) => s + v);
    summary[tEntry.key] = (display: variants.first.key, weight: total);
  }
  final mapping = _buildGroupClusters(summary, standaloneKnown);

  final bucketWorks = <String, List<Map<String, Object?>>>{};
  final bucketLabel = <String, String>{};

  for (final w in works) {
    final display = _displayTopic(w['topic']);
    final key = topicKey(display);
    final info = mapping[key]!;
    final id = info.rootKey;
    bucketWorks.putIfAbsent(id, () => <Map<String, Object?>>[]).add(w);
    bucketLabel.putIfAbsent(id, () => info.label);
  }

  final clusters = <TopicWorkCluster>[];
  for (final entry in bucketWorks.entries) {
    final id = entry.key;
    final sorted = List<Map<String, Object?>>.from(entry.value);
    if (!preserveOrder) sorted.sort(_compareWorkRecency);

    var totalSeconds = 0;
    final groupTotals = <String, ({int secs, int count})>{};
    final subTopicCounts = <String, int>{};
    final subTopicDisplay = <String, String>{};
    final seenAgents = <String>{};
    final agents = <String>[];

    for (final w in sorted) {
      final secs = (w['active_seconds'] as num?)?.toInt() ?? 0;
      totalSeconds += secs;
      final g = _normGroupId(w['group']);
      final prevG = groupTotals[g];
      groupTotals[g] = (
        secs: (prevG?.secs ?? 0) + secs,
        count: (prevG?.count ?? 0) + 1,
      );
      final d = _displayTopic(w['topic']);
      final k = topicKey(d);
      subTopicCounts[k] = (subTopicCounts[k] ?? 0) + 1;
      subTopicDisplay.putIfAbsent(k, () => d);
      final agent = (w['agent'] ?? '').toString().trim();
      if (agent.isNotEmpty && seenAgents.add(agent.toLowerCase())) {
        agents.add(agent);
      }
    }

    final subKeys = subTopicCounts.keys.toList()
      ..sort((a, b) {
        final byCount = subTopicCounts[b]!.compareTo(subTopicCounts[a]!);
        if (byCount != 0) return byCount;
        return subTopicDisplay[a]!.compareTo(subTopicDisplay[b]!);
      });

    clusters.add(
      TopicWorkCluster(
        id: id,
        rootKey: id,
        label: bucketLabel[id]!,
        group: _dominantGroup(groupTotals),
        works: sorted,
        totalSeconds: totalSeconds,
        subTopics: [for (final k in subKeys) subTopicDisplay[k]!],
        agents: agents,
      ),
    );
  }

  if (!preserveOrder) {
    clusters.sort((a, b) => _compareWorkRecency(a.works.first, b.works.first));
  }
  return clusters;
}

/// A collapsed/expandable topic cluster for Stats → By topic.
class TopicStatCluster {
  const TopicStatCluster({
    required this.id,
    required this.rootKey,
    required this.label,
    required this.group,
    required this.rows,
    required this.works,
    required this.activeSeconds,
    required this.share,
  });

  final String id;
  final String rootKey;
  final String label;
  final String group;
  final List<Map<String, Object?>> rows;
  final int works;
  final int activeSeconds;
  final double share;
}

/// Groups Stats `by_topic` [rows] into deterministic collapsible topic clusters.
///
/// Normalises keys via `topicKey(row['topic_key'] ?? row['key'])` and computes
/// `share` against [totalSeconds]/[totalWorks] when provided (so truncated topic
/// lists do not overstate shares), falling back to summed row totals and then
/// `works / grandWorks` when total duration is zero.
List<TopicStatCluster> clusterTopicStats(
  List<Map<String, Object?>> rows, {
  Iterable<String> knownTopics = const <String>[],
  int? totalSeconds,
  int? totalWorks,
}) {
  if (rows.isEmpty) return const <TopicStatCluster>[];
  final standaloneKnown = _standaloneKnownMap(knownTopics);

  var rowSeconds = 0;
  var rowWorks = 0;
  final topics = <String, ({String display, int weight})>{};

  for (final r in rows) {
    final display = _displayTopic(r['key']);
    final key = topicKey(r['topic_key'] ?? display);
    final secs = (r['active_seconds'] as num?)?.toInt() ?? 0;
    final w = (r['works'] as num?)?.toInt() ?? 0;
    rowSeconds += secs;
    rowWorks += w;
    final prev = topics[key];
    final weight = secs > 0 ? secs : (w > 0 ? w : 1);
    if (prev == null || weight > prev.weight) {
      topics[key] = (display: display, weight: (prev?.weight ?? 0) + weight);
    } else {
      topics[key] = (display: prev.display, weight: prev.weight + weight);
    }
  }

  final grandSeconds = totalSeconds != null && totalSeconds >= rowSeconds
      ? totalSeconds
      : rowSeconds;
  final grandWorks = totalWorks != null && totalWorks >= rowWorks
      ? totalWorks
      : rowWorks;

  final mapping = _buildGroupClusters(topics, standaloneKnown);

  final bucketRows = <String, List<Map<String, Object?>>>{};
  final bucketLabel = <String, String>{};

  for (final r in rows) {
    final display = _displayTopic(r['key']);
    final key = topicKey(r['topic_key'] ?? display);
    final info = mapping[key]!;
    final id = info.rootKey;
    bucketRows.putIfAbsent(id, () => <Map<String, Object?>>[]).add(r);
    bucketLabel.putIfAbsent(id, () => info.label);
  }

  final clusters = <TopicStatCluster>[];
  for (final entry in bucketRows.entries) {
    final id = entry.key;
    final subRows = List<Map<String, Object?>>.from(entry.value)
      ..sort((a, b) {
        final sa = (a['active_seconds'] as num?)?.toInt() ?? 0;
        final sb = (b['active_seconds'] as num?)?.toInt() ?? 0;
        if (sb != sa) return sb.compareTo(sa);
        final wa = (a['works'] as num?)?.toInt() ?? 0;
        final wb = (b['works'] as num?)?.toInt() ?? 0;
        if (wb != wa) return wb.compareTo(wa);
        return _displayTopic(a['key']).compareTo(_displayTopic(b['key']));
      });

    var secs = 0;
    var w = 0;
    final groupTotals = <String, ({int secs, int count})>{};
    for (final r in subRows) {
      final rSecs = (r['active_seconds'] as num?)?.toInt() ?? 0;
      final rWorks = (r['works'] as num?)?.toInt() ?? 0;
      secs += rSecs;
      w += rWorks;
      final g = _normGroupId(r['group']);
      final prevG = groupTotals[g];
      groupTotals[g] = (
        secs: (prevG?.secs ?? 0) + rSecs,
        count: (prevG?.count ?? 0) + rWorks,
      );
    }
    final share = grandSeconds > 0
        ? (secs / grandSeconds).clamp(0.0, 1.0)
        : (grandWorks > 0 ? (w / grandWorks).clamp(0.0, 1.0) : 0.0);

    clusters.add(
      TopicStatCluster(
        id: id,
        rootKey: id,
        label: bucketLabel[id]!,
        group: _dominantGroup(groupTotals),
        rows: subRows,
        works: w,
        activeSeconds: secs,
        share: share,
      ),
    );
  }

  clusters.sort((a, b) {
    if (b.activeSeconds != a.activeSeconds) {
      return b.activeSeconds.compareTo(a.activeSeconds);
    }
    if (b.works != a.works) return b.works.compareTo(a.works);
    return a.id.compareTo(b.id);
  });

  return clusters;
}

/// Format a short git commit range (`"abc1234..def5678"` or `"abc1234"`), or `null`.
String? formatCommitRange(Object? baseSha, Object? headSha) {
  final b = cleanGitSha(baseSha);
  final h = cleanGitSha(headSha);
  String short(String sha) => sha.length > 7 ? sha.substring(0, 7) : sha;
  if (b != null && h != null) {
    return b == h ? short(h) : '${short(b)}..${short(h)}';
  }
  if (h != null) return short(h);
  if (b != null) return short(b);
  return null;
}

/// Build a clean plain-language handoff recap of [work] for pasting into another AI chat.
///
/// In Developer mode ([developerMode] == true), appends repository, branch,
/// commit range, and validated GitHub/GitLab/Codeberg URL when present.
String formatWorkForAiHandoff(
  Map<String, Object?> work, {
  bool developerMode = false,
  String Function(int seconds)? formatDuration,
}) {
  final title = (work['title'] ?? '').toString().trim();
  final topic = (work['topic'] ?? '').toString().trim();
  final agent = (work['agent'] ?? '').toString().trim();
  final secs = (work['active_seconds'] as num?)?.toInt() ?? 0;
  final summary = (work['summary'] ?? '').toString().trim();
  final highlights = (work['highlights'] as List? ?? const [])
      .map((e) => e.toString().trim())
      .where((e) => e.isNotEmpty)
      .toList();

  final dur = formatDuration != null
      ? formatDuration(secs)
      : () {
          final hm = splitHm(secs);
          if (secs > 0 && secs < 60) return 'under 1 min';
          return hm.h > 0 ? '${hm.h} h ${hm.mm} min' : '${hm.m} min';
        }();

  final buf = StringBuffer();
  buf.writeln('Context from my AI Journal:');
  if (title.isNotEmpty) buf.writeln('Task: $title');
  final meta = <String>[
    if (topic.isNotEmpty) 'Topic: $topic',
    if (agent.isNotEmpty) 'Assistant: $agent',
    if (secs > 0) 'Duration: $dur',
  ];
  if (meta.isNotEmpty) buf.writeln(meta.join(' · '));
  if (summary.isNotEmpty) {
    buf.writeln();
    buf.writeln(summary);
  }
  if (highlights.isNotEmpty) {
    buf.writeln();
    buf.writeln('Highlights:');
    for (final h in highlights) {
      buf.writeln('- $h');
    }
  }
  if (developerMode) {
    final repo = (work['repo_name'] ?? '').toString().trim();
    final branch = (work['repo_branch'] ?? '').toString().trim();
    final commits = formatCommitRange(work['git_base_sha'], work['git_head_sha']);
    final url = cleanRepoUrl(work['github_url']);
    final devLines = <String>[
      if (repo.isNotEmpty)
        branch.isNotEmpty ? 'Repository: $repo ($branch)' : 'Repository: $repo'
      else if (branch.isNotEmpty)
        'Branch: $branch',
      if (commits != null) 'Commits: $commits',
      if (url != null) 'Link: $url',
    ];
    if (devLines.isNotEmpty) {
      buf.writeln();
      for (final line in devLines) {
        buf.writeln(line);
      }
    }
  }
  return buf.toString().trimRight();
}
