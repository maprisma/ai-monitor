/// Pure view logic ported from `omarchy-ai-monitor/Model.js`.
///
/// Zero Flutter imports so every map geometry formula, drop threshold, 2-lane
/// day timeline, stacked daily chart series, and filter collector can be unit-tested
/// directly in `maprisma_ai_monitor_core`.
library;

import 'dart:math' as math;

import 'agents.dart';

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
    this.lane = 0,
    this.lanes = 1,
  });

  final double from; // 0.0..1.0
  final double to; // 0.0..1.0
  final int colorValue;
  final Map<String, Object?> work;
  int lane;
  int lanes;
}

/// Compute 24-hour timeline blocks for one local day (`"YYYY-MM-DD"`), optionally
/// placing overlapping works into up to 2 lanes.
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
    final b = endRaw is String ? (DateTime.tryParse(endRaw) ?? DateTime.fromMillisecondsSinceEpoch(nowMs)) : DateTime.fromMillisecondsSinceEpoch(nowMs);
    final aMs = a.millisecondsSinceEpoch;
    final bMs = math.max(b.millisecondsSinceEpoch, aMs);
    final fromMs = math.max(start, aMs);
    final toMs = math.min(end, bMs);
    if (toMs < start || fromMs > end) continue;
    final f = (fromMs - start) / span;
    final t = math.min(1.0, math.max(f + 0.004, (toMs - start) / span));
    out.add(
      DayTimelineBlock(
        from: f,
        to: t,
        colorValue: agentColorValue(w['agent']),
        work: w,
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
