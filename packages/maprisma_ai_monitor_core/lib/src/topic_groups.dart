/// Topic groups (task 07): a two-level grouping (group → topic) computed when
/// works are read, from `config.json["topic_groups"]` (shared with the Omarchy
/// plugin's `store.py`).
///
/// Contract: `docs/tasks/07-topic-groups.md`. Assignment order:
/// 1. pinned topic (first group whose `topics` holds the item's topic key),
/// 2. rules (groups in order, rules in order, first match),
/// 3. otherwise [uncategorisedGroupId].
library;

import 'dart:collection';
import 'dart:convert';
import 'dart:math';

import 'sanitize.dart';
import 'topics.dart';
import 'unicode_casefold.dart';

const String uncategorisedGroupId = 'uncategorised';
const int topicGroupsVersion = 1;
const int maxTopicGroups = 32;
const int maxGroupTopics = 500;
const int maxPinnedTopics = 1000;
const int regexSubjectMax = 200;
const int regexRepeatMax = 100;

/// §11.7: (alternatives) × (brace total + 1) may be at most this.
const int regexWorkMax = 200;
const int maxGroupRules = 20;
const int groupNameMax = 40;
const int ruleTextMax = 80;

const List<String> ruleFields = <String>['topic', 'title', 'agent'];
const List<String> ruleMatches = <String>['contains', 'is', 'regex'];

/// Shared icon names (each toolkit maps them to its own symbol).
const List<String> topicGroupIcons = <String>[
  'code',
  'mail',
  'image',
  'computer',
  'edit',
  'school',
  'home',
  'event',
  'folder',
  'help',
  'chart',
  'music',
  'game',
  'work',
  'star',
  'build',
];

final RegExp groupIdRe = RegExp(r'^[a-z0-9][a-z0-9-]{0,31}$');
final RegExp _colorRe = RegExp(r'^#[0-9a-fA-F]{6}$');
/// The shared control/format character set (§9.2): C0, DEL + C1, zero-width
/// space, LRM/RLM, line/paragraph separators, bidi embeddings/overrides/isolates,
/// word joiner, BOM, interlinear annotation marks and lone surrogates.
final RegExp _ruleControlRe = RegExp(
  r'[\u0000-\u001f\u007f-\u009f\u200b\u200e\u200f\u2028\u2029\u202a-\u202e'
  r'\u2060\u2066-\u2069\ufeff\ufff9-\ufffb\ud800-\udfff]',
  unicode: true,
);

/// One default group from the contract's §5 table.
typedef DefaultGroup = ({
  String id,
  String name,
  String color,
  String icon,
  List<String> rules,
});

const List<DefaultGroup> defaultTopicGroups = <DefaultGroup>[
  (
    id: 'coding',
    name: 'Vibe coding',
    color: '#4dd6c8',
    icon: 'code',
    rules: ['code', 'app', 'plugin', 'website', 'maprisma', 'script', 'bug'],
  ),
  (
    id: 'mail',
    name: 'Mail & Office',
    color: '#f5a97f',
    icon: 'mail',
    rules: ['mail', 'email', 'office', 'calendar', 'invoice'],
  ),
  (
    id: 'media',
    name: 'Images & Media',
    color: '#c6a0f6',
    icon: 'image',
    rules: ['image', 'photo', 'picture', 'video', 'audio', 'design'],
  ),
  (
    id: 'system',
    name: 'PC setup & System',
    color: '#8aadf4',
    icon: 'computer',
    rules: [
      'setup',
      'linux',
      'system',
      'desktop',
      'driver',
      'install',
      'omarchy',
      'kde',
      'cosmic',
      'hyprland',
    ],
  ),
  (
    id: 'writing',
    name: 'Writing',
    color: '#eed49f',
    icon: 'edit',
    rules: ['writing', 'text', 'letter', 'docs', 'translation'],
  ),
  (
    id: 'research',
    name: 'Research & Learning',
    color: '#a6da95',
    icon: 'school',
    rules: ['research', 'learn', 'compare', 'study'],
  ),
  (
    id: 'home',
    name: 'Smart home',
    color: '#f0c6c6',
    icon: 'home',
    rules: ['home assistant', 'smart home', 'lights', 'hue'],
  ),
  (
    id: 'personal',
    name: 'Planning & Personal',
    color: '#ee99a0',
    icon: 'event',
    rules: ['plan', 'trip', 'holiday', 'recipe', 'shopping'],
  ),
];

const String uncategorisedName = 'Uncategorised';
const String uncategorisedColor = '#6e738d';
const String uncategorisedIcon = 'help';

/// Palette for user groups without a colour: the default colours in §5 order,
/// picked by the group's position (cycling).
List<String> get topicGroupPalette =>
    defaultTopicGroups.map((g) => g.color).toList(growable: false);

DefaultGroup? defaultGroupOf(String id) {
  for (final g in defaultTopicGroups) {
    if (g.id == id) return g;
  }
  return null;
}

/// Error raised when a requested topic-group change is invalid.
class TopicGroupsError implements Exception {
  TopicGroupsError(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Casefold + space folding used by `contains`/`is` rules (the same folding as
/// [topicKey], without its cap or secret redaction).
String ruleFold(Object? value) {
  final text = value is String ? value : (value == null ? '' : value.toString());
  return unicodeCasefold(collapseSpaces(text.replaceAll(_ruleControlRe, ' ')));
}

/// Clean a group name: control chars removed, whitespace folded, at most 40 chars.
String cleanGroupName(Object? raw) =>
    raw is String ? sanitizeText(raw, groupNameMax) : '';

/// Clean rule text (§8.5). `contains`/`is`: control chars → space, spaces
/// folded, trimmed, 1–80 chars after cleaning. `regex`: kept exactly as typed;
/// `null` when it has control chars, is empty or longer than 80 chars.
String? cleanRuleText(Object? raw, {String match = 'contains'}) {
  if (raw is! String) return null;
  if (match == 'regex') {
    if (raw.isEmpty || raw.runes.length > ruleTextMax) return null;
    if (_ruleControlRe.hasMatch(raw)) return null;
    return raw;
  }
  final text = collapseSpaces(raw.replaceAll(_ruleControlRe, ' '));
  final len = text.runes.length;
  if (len < 1 || len > ruleTextMax) return null;
  return text;
}

String _cutRunes(String text, int max) {
  if (text.length <= max) return text;
  final runes = text.runes;
  if (runes.length <= max) return text;
  return String.fromCharCodes(runes.take(max));
}

/// Why a regex is refused: outside the shared syntax, or too complex (§11).
enum RegexProblem { syntax, tooComplex }

/// Whether [pattern] uses only the regex subset shared by Dart and Python
/// (§8.6 syntax, §11 safety rule).
bool isSharedRegexSubset(String pattern) => regexSubsetProblem(pattern) == null;

/// `null` when [pattern] is in the shared subset, else why not.
///
/// Syntax (§8.6): literals, `.` `^` `$` `|`, `( … )`, `(?: … )`, classes with
/// ranges, escapes `\d \s \D \S` and `\` before ``. \ ( ) [ ] { } * + ? | ^ $ /``,
/// quantifiers `? * + {n} {n,} {n,m}` (1–3 digits, ≤ 100, n ≤ m, optionally lazy).
/// Safety (§11): a quantifier only after a single atom (literal, escape, class,
/// `.`), and at most one variable quantifier (`?`, `*`, `+`, `{n,}`, `{n,m}` with
/// n < m) in the whole pattern; fixed `{n}` does not count; at most one group
/// that contains `|` (§11.5); all brace numbers together ≤ 100 (§11.6);
/// alternatives × (brace total + 1) ≤ 200 (§11.7). This
/// bounds matching to about n² steps on the 200-character subject.
RegexProblem? regexSubsetProblem(String pattern) {
  if (pattern.isEmpty || _ruleControlRe.hasMatch(pattern)) return RegexProblem.syntax;
  if (pattern.runes.length > ruleTextMax) return RegexProblem.syntax;
  final parser = _RegexSubsetParser(pattern.runes.toList());
  if (!parser.parse()) return parser.problem;
  return null;
}

const String _escapable = r'.\()[]{}*+?|^$/';

final class _RegexSubsetParser {
  _RegexSubsetParser(this.r);

  final List<int> r;
  int i = 0;
  int depth = 0;
  int variable = 0;

  /// Per open group: how many `|` were seen directly inside it (§11.5).
  final List<int> _groupBars = <int>[];
  int barGroups = 0;

  /// `|` outside any group, and alternatives of the one `|` group (§11.7).
  int topBars = 0;
  int groupAlternatives = 1;

  /// Sum of all brace numbers (`{n}` counts n, `{n,m}` m, `{n,}` n) (§11.6).
  int braceTotal = 0;
  RegexProblem problem = RegexProblem.syntax;

  bool get _end => i >= r.length;
  String get _c => String.fromCharCode(r[i]);
  String _at(int k) => String.fromCharCode(r[k]);

  /// Set when a §11 safety rule is broken; reported only after the whole
  /// pattern passed the syntax scan, so invalid patterns stay "not valid".
  bool complex = false;

  bool parse() {
    while (!_end) {
      final c = _c;
      var atom = true; // a single atom that may take a quantifier
      if (c == '(') {
        i++;
        if (!_end && _c == '?') {
          if (i + 1 < r.length && _at(i + 1) == ':') {
            i += 2;
          } else {
            return false; // only (?: … ) is shared
          }
        }
        depth++;
        _groupBars.add(0);
        atom = false;
      } else if (c == ')') {
        if (depth == 0) return false;
        depth--;
        final bars = _groupBars.removeLast();
        if (bars > 0) {
          if (++barGroups > 1) complex = true;
          groupAlternatives = bars + 1;
        }
        i++;
        // A quantifier after a group is refused (§11.1), once it is valid syntax.
        final q = _quant();
        if (q == null) return false;
        if (q != _Quant.none) complex = true;
        continue;
      } else if (c == '|') {
        if (_groupBars.isNotEmpty) {
          _groupBars[_groupBars.length - 1]++;
        } else {
          topBars++;
        }
        i++;
        atom = false;
      } else if (c == '[') {
        if (!_class()) return false;
      } else if (c == '\\') {
        i++;
        if (_end) return false;
        final e = _c;
        if (!('dsDS'.contains(e) || _escapable.contains(e))) return false;
        i++;
      } else if (c == '^' || c == r'$') {
        i++;
        atom = false;
      } else if (c == ']' || c == '{' || c == '}' || c == '*' || c == '+' || c == '?') {
        return false; // nothing to repeat, or a lone bracket
      } else {
        i++; // literal or '.'
      }
      if (c == '(') continue;
      final q = _quant();
      if (q == null) return false;
      if (q == _Quant.none) continue;
      if (!atom) return false; // a quantifier after |, ^ or $
      if (q == _Quant.variable && ++variable > 1) complex = true;
    }
    if (depth != 0) return false;
    if (braceTotal > regexRepeatMax) complex = true; // §11.6
    // §11.7: alternatives × (brace total + 1) ≤ 200.
    final k = (topBars + 1) * groupAlternatives;
    if (k * (braceTotal + 1) > regexWorkMax) complex = true;
    if (complex) problem = RegexProblem.tooComplex;
    return !complex;
  }

  /// An optional quantifier after an atom; `null` on a syntax error.
  _Quant? _quant() {
    if (_end) return _Quant.none;
    final c = _c;
    var kind = _Quant.variable;
    if (c == '*' || c == '+' || c == '?') {
      i++;
    } else if (c == '{') {
      i++;
      final n = _number();
      if (n == null) return null;
      var count = n;
      if (!_end && _c == ',') {
        i++;
        if (!_end && _c != '}') {
          final m = _number();
          if (m == null || m < n) return null;
          if (m == n) kind = _Quant.fixed;
          count = m;
        }
      } else {
        kind = _Quant.fixed;
      }
      if (_end || _c != '}') return null;
      i++;
      braceTotal += count;
    } else {
      return _Quant.none;
    }
    if (!_end && _c == '?') i++; // lazy: part of the same quantifier
    if (!_end && '*+?{'.contains(_c)) return null; // possessive or stacked
    return kind;
  }

  int? _number() {
    final start = i;
    while (!_end && r[i] >= 0x30 && r[i] <= 0x39) {
      i++;
    }
    if (i == start || i - start > 3) return null;
    final n = int.parse(String.fromCharCodes(r.sublist(start, i)));
    return n > regexRepeatMax ? null : n;
  }

  bool _class() {
    i++; // [
    if (!_end && _c == '^') i++;
    var items = 0;
    while (true) {
      if (_end) return false;
      if (_c == ']') {
        i++;
        return items > 0;
      }
      final first = _classAtom();
      if (first == null) return false;
      items++;
      if (!_end && _c == '-' && i + 1 < r.length && _at(i + 1) != ']') {
        i++;
        final second = _classAtom();
        if (second == null || first < 0 || second < 0 || second < first) return false;
      }
    }
  }

  /// A class member: its code point, `-1` for `\d \s \D \S`, `null` on error.
  int? _classAtom() {
    final c = _c;
    if (c == '[') return null; // nested sets and POSIX classes
    if (c == '\\') {
      i++;
      if (_end) return null;
      final e = _c;
      i++;
      if ('dsDS'.contains(e)) return -1;
      if (_escapable.contains(e)) return e.runes.first;
      return null;
    }
    i++;
    return c.runes.first;
  }
}

enum _Quant { none, fixed, variable }

/// Compile a rule regex (case-insensitive, Unicode); `null` when it is outside
/// the shared subset (§8.6), invalid or too long.
RegExp? compileRuleRegex(String text) {
  if (text.isEmpty || text.runes.length > ruleTextMax) return null;
  if (!isSharedRegexSubset(text)) return null;
  try {
    return RegExp(text, caseSensitive: false, unicode: true);
  } on FormatException {
    return null;
  }
}

/// English error for a regex refused by the §11 safety rule.
const String ruleTooComplexMessage =
    'Too complex: use at most one ?, *, + or {n,m}, and only after a single '
    'character or class.';

/// Why a rule cannot be saved, or `null` when it is valid.
String? validateRule(String field, String match, String text) {
  if (!ruleFields.contains(field)) return 'Unknown rule field: $field.';
  if (!ruleMatches.contains(match)) return 'Unknown rule match: $match.';
  final clean = cleanRuleText(text, match: match);
  if (clean == null) {
    return 'The rule text must be 1 to $ruleTextMax characters.';
  }
  if (match == 'regex') {
    if (regexSubsetProblem(clean) == RegexProblem.tooComplex) return ruleTooComplexMessage;
    if (compileRuleRegex(clean) == null) {
      return 'This pattern is not a valid regular expression.';
    }
  }
  return null;
}

final class GroupRule {
  GroupRule._(this.field, this.match, this.text, this._folded, this._regex);

  /// Build a validated rule, or `null` when any part is invalid.
  static GroupRule? tryCreate(Object? field, Object? match, Object? text) {
    if (field is! String || !ruleFields.contains(field)) return null;
    if (match is! String || !ruleMatches.contains(match)) return null;
    final clean = cleanRuleText(text, match: match);
    if (clean == null) return null;
    RegExp? regex;
    if (match == 'regex') {
      regex = compileRuleRegex(clean);
      if (regex == null) return null;
    }
    return GroupRule._(field, match, clean, ruleFold(clean), regex);
  }

  final String field;
  final String match;
  final String text;
  final String _folded;
  final RegExp? _regex;

  /// [value] is already folded (topic key for `topic`, [ruleFold] otherwise).
  bool matchesFolded(String value) => switch (match) {
    'contains' => _folded.isNotEmpty && value.contains(_folded),
    'is' => value == _folded,
    _ => _regex?.hasMatch(_cutRunes(value, regexSubjectMax)) ?? false,
  };

  Map<String, Object?> toJson() => <String, Object?>{
    'field': field,
    'match': match,
    'text': text,
  };
}

final class TopicGroup {
  TopicGroup({
    required this.id,
    this.name = '',
    this.color = '',
    this.icon = '',
    List<String>? topics,
    List<GroupRule>? rules,
  }) : topics = topics ?? <String>[],
       rules = rules ?? <GroupRule>[];

  final String id;
  String name;
  String color;
  String icon;
  final List<String> topics;
  final List<GroupRule> rules;

  bool get isDefaultId => defaultGroupOf(id) != null;

  /// English display name (UI translates default ids itself when [name] is empty).
  String get displayName {
    if (name.isNotEmpty) return name;
    return defaultGroupOf(id)?.name ?? id;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'color': color,
    'icon': icon,
    'topics': List<String>.from(topics),
    'rules': rules.map((r) => r.toJson()).toList(),
  };

  TopicGroup copy() => TopicGroup(
    id: id,
    name: name,
    color: color,
    icon: icon,
    topics: List<String>.from(topics),
    rules: List<GroupRule>.from(rules),
  );
}

/// Display info for one group id (or [uncategorisedGroupId]).
typedef GroupInfo = ({String id, String name, String color, String icon, int position});

/// The cleaned `topic_groups` value plus assignment.
final class TopicGroups {
  TopicGroups(this.groups, {this.isDefault = false, this.newerVersion = false});

  /// Defaults from §5: eight groups, no topics, default `topic contains` rules.
  factory TopicGroups.defaults() => TopicGroups(
    [
      for (final d in defaultTopicGroups)
        TopicGroup(
          id: d.id,
          rules: [
            for (final word in d.rules) GroupRule.tryCreate('topic', 'contains', word)!,
          ],
        ),
    ],
    isDefault: true,
  );

  /// Clean a raw config value (`null` = key absent). Invalid entries are
  /// dropped; an invalid top-level value means defaults.
  factory TopicGroups.fromConfigValue(Object? raw) {
    if (raw is! Map) return TopicGroups.defaults();
    // §8.3: a missing version or 1 is normal; anything else is read but not changed.
    final version = raw['version'];
    final newer = raw.containsKey('version') &&
        !(version is num && version == topicGroupsVersion);
    final rawGroups = raw['groups'];
    if (rawGroups is! List) {
      final defaults = TopicGroups.defaults();
      return newer
          ? TopicGroups(defaults.groups, isDefault: true, newerVersion: true)
          : defaults;
    }
    final groups = <TopicGroup>[];
    final seenIds = <String>{};
    final seenTopics = <String>{};
    // §8.4: only the first 32 groups, 20 rules and 500 topics of a group are read.
    for (final rg in rawGroups.take(maxTopicGroups)) {
      if (rg is! Map) continue;
      final id = rg['id'];
      if (id is! String || !groupIdRe.hasMatch(id) || id == uncategorisedGroupId) {
        continue;
      }
      if (!seenIds.add(id)) continue;
      final color = rg['color'];
      final icon = rg['icon'];
      final topics = <String>[];
      final rawTopics = rg['topics'];
      if (rawTopics is List) {
        for (final t in rawTopics.take(maxGroupTopics)) {
          if (t is! String) continue;
          if (sanitizeText(t, fieldCaps['topic']!).isEmpty) continue;
          final key = topicKey(t);
          if (!seenTopics.add(key)) continue;
          topics.add(key);
        }
      }
      final rules = <GroupRule>[];
      final rawRules = rg['rules'];
      if (rawRules is List) {
        for (final r in rawRules.take(maxGroupRules)) {
          if (r is! Map) continue;
          final rule = GroupRule.tryCreate(r['field'], r['match'], r['text']);
          if (rule != null) rules.add(rule);
        }
      }
      groups.add(
        TopicGroup(
          id: id,
          name: cleanGroupName(rg['name']),
          color: color is String && _colorRe.hasMatch(color) ? color.toLowerCase() : '',
          icon: icon is String && topicGroupIcons.contains(icon) ? icon : '',
          topics: topics,
          rules: rules,
        ),
      );
    }
    return TopicGroups(groups, newerVersion: newer);
  }

  /// Read from a whole `config.json` map (`null` config = unusable → defaults).
  factory TopicGroups.fromConfig(Map<String, Object?>? config) {
    if (config == null || !config.containsKey('topic_groups')) {
      return TopicGroups.defaults();
    }
    final groups = TopicGroups.fromConfigValue(config['topic_groups']);
    return groups;
  }

  final List<TopicGroup> groups;

  /// `true` when the defaults are in effect because the key is absent/invalid.
  final bool isDefault;

  /// `true` when `topic_groups.version` is neither missing nor 1 (§8.3): the
  /// groups are used, but only Reset may change them.
  final bool newerVersion;

  int get pinnedCount => groups.fold<int>(0, (n, g) => n + g.topics.length);

  List<String> get ids => groups.map((g) => g.id).toList(growable: false);

  TopicGroup? byId(String id) {
    for (final g in groups) {
      if (g.id == id) return g;
    }
    return null;
  }

  /// Whether [id] names a group here or is [uncategorisedGroupId].
  bool knows(String id) => id == uncategorisedGroupId || byId(id) != null;

  /// Display info (English name) for [id]; unknown ids become Uncategorised.
  GroupInfo info(String id) {
    for (var i = 0; i < groups.length; i++) {
      final g = groups[i];
      if (g.id != id) continue;
      final def = defaultGroupOf(id);
      final palette = topicGroupPalette;
      final color = g.color.isNotEmpty
          ? g.color
          : (def?.color ?? palette[i % palette.length]);
      final icon = g.icon.isNotEmpty ? g.icon : (def?.icon ?? 'folder');
      return (id: id, name: g.displayName, color: color, icon: icon, position: i);
    }
    return (
      id: uncategorisedGroupId,
      name: uncategorisedName,
      color: uncategorisedColor,
      icon: uncategorisedIcon,
      position: groups.length,
    );
  }

  /// The group a topic key is pinned to, or `null`.
  String? pinnedGroupOf(String key) {
    for (final g in groups) {
      if (g.topics.contains(key)) return g.id;
    }
    return null;
  }

  /// Assign an item to a group id (pinned topic > rules > uncategorised).
  String groupOf({Object? topic, Object? title, Object? agent}) {
    final key = topicKey(topic);
    final pinned = pinnedGroupOf(key);
    if (pinned != null) return pinned;
    String? foldedTitle;
    String? foldedAgent;
    for (final g in groups) {
      for (final rule in g.rules) {
        final value = switch (rule.field) {
          'topic' => key,
          'title' => foldedTitle ??= ruleFold(title),
          _ => foldedAgent ??= ruleFold(agent),
        };
        if (rule.matchesFolded(value)) return g.id;
      }
    }
    return uncategorisedGroupId;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'version': topicGroupsVersion,
    'groups': groups.map((g) => g.toJson()).toList(),
  };

  TopicGroups copy() => TopicGroups(
    groups.map((g) => g.copy()).toList(),
    newerVersion: newerVersion,
  );

  // ---------------------------------------------------------------- Mutations

  TopicGroup _require(String id) {
    final g = byId(id);
    if (g == null) throw TopicGroupsError('Unknown group: $id.');
    return g;
  }

  /// Add a user group (`g-<8 hex>`) and return its id.
  String addGroup(String name, {Random? random}) {
    if (groups.length >= maxTopicGroups) {
      throw TopicGroupsError('At most $maxTopicGroups groups are possible.');
    }
    final clean = cleanGroupName(name);
    if (clean.isEmpty) throw TopicGroupsError('The group needs a name.');
    final rnd = random ?? Random.secure();
    String id;
    do {
      id = 'g-${List.generate(4, (_) => rnd.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
    } while (byId(id) != null);
    groups.add(TopicGroup(id: id, name: clean));
    return id;
  }

  void rename(String id, String name) {
    final g = _require(id);
    final clean = cleanGroupName(name);
    if (clean.isEmpty && !g.isDefaultId) {
      throw TopicGroupsError('The group needs a name.');
    }
    g.name = clean;
  }

  void setColor(String id, String color) {
    final g = _require(id);
    if (color.isNotEmpty && !_colorRe.hasMatch(color)) {
      throw TopicGroupsError('Colours look like #rrggbb.');
    }
    g.color = color.toLowerCase();
  }

  void setIcon(String id, String icon) {
    final g = _require(id);
    if (icon.isNotEmpty && !topicGroupIcons.contains(icon)) {
      throw TopicGroupsError('Unknown symbol: $icon.');
    }
    g.icon = icon;
  }

  /// Move a group by [delta] places (clamped).
  void move(String id, int delta) {
    final g = _require(id);
    final from = groups.indexOf(g);
    final to = (from + delta).clamp(0, groups.length - 1);
    if (to == from) return;
    groups
      ..removeAt(from)
      ..insert(to, g);
  }

  /// Delete a group; its pinned topics become uncategorised.
  void delete(String id) {
    final g = _require(id);
    groups.remove(g);
  }

  /// Pin a topic to [groupId], or unpin it when [groupId] is `null` or
  /// [uncategorisedGroupId].
  void pinTopic(Object? topic, String? groupId) {
    final key = topicKey(topic);
    final unpin = groupId == null || groupId == uncategorisedGroupId;
    if (!unpin) {
      // Validate before changing anything.
      final g = _require(groupId);
      if (g.topics.contains(key)) return;
      if (g.topics.length >= maxGroupTopics) {
        throw TopicGroupsError('A group can hold at most $maxGroupTopics topics.');
      }
      if (pinnedGroupOf(key) == null && pinnedCount >= maxPinnedTopics) {
        throw TopicGroupsError('At most $maxPinnedTopics topics can be pinned.');
      }
    }
    for (final g in groups) {
      g.topics.remove(key);
    }
    if (unpin) return;
    _require(groupId).topics.add(key);
  }

  void addRule(String id, String field, String match, String text) {
    final g = _require(id);
    if (g.rules.length >= maxGroupRules) {
      throw TopicGroupsError('A group can have at most $maxGroupRules rules.');
    }
    final problem = validateRule(field, match, text);
    if (problem != null) throw TopicGroupsError(problem);
    g.rules.add(GroupRule.tryCreate(field, match, text)!);
  }

  /// Replace rule [index]. [old] is the rule as the editor showed it (§9.4):
  /// when given and the rule at [index] differs (changed by the other app), the
  /// edit is refused.
  void editRule(
    String id,
    int index,
    String field,
    String match,
    String text, {
    ({String field, String match, String text})? old,
  }) {
    final g = _require(id);
    if (index < 0 || index >= g.rules.length) {
      throw TopicGroupsError('Unknown rule.');
    }
    if (old != null) {
      final cur = g.rules[index];
      if (cur.field != old.field || cur.match != old.match || cur.text != old.text) {
        throw TopicGroupsError(
          'This rule was changed in the meantime. Open it again to edit it.',
        );
      }
    }
    final problem = validateRule(field, match, text);
    if (problem != null) throw TopicGroupsError(problem);
    g.rules[index] = GroupRule.tryCreate(field, match, text)!;
  }

  void removeRule(String id, int index) {
    final g = _require(id);
    if (index < 0 || index >= g.rules.length) {
      throw TopicGroupsError('Unknown rule.');
    }
    g.rules.removeAt(index);
  }
}

/// Bounded cached assignment used by the `aim_group()` SQLite function.
final class TopicGroupResolver {
  TopicGroupResolver({this.capacity = 2048});

  final int capacity;
  TopicGroups _groups = TopicGroups.defaults();
  String _signature = '';
  final LinkedHashMap<String, String> _cache = LinkedHashMap<String, String>();

  TopicGroups get groups => _groups;

  String? _rawSignature;

  /// Use the groups of a whole `config.json` map; parsing (and regex compiling)
  /// happens only when the `topic_groups` content changed (§8.16).
  TopicGroups updateFromConfig(Map<String, Object?>? config) {
    final String sig;
    if (config == null) {
      sig = '\u0000unusable';
    } else if (!config.containsKey('topic_groups')) {
      sig = '\u0000absent';
    } else {
      sig = jsonEncode(config['topic_groups']);
    }
    if (sig == _rawSignature) return _groups;
    update(TopicGroups.fromConfig(config));
    _rawSignature = sig; // after update(), which forgets the raw signature
    return _groups;
  }

  /// Replace the active groups (clears the cache only when they changed).
  void update(TopicGroups groups) {
    final sig = groups.toJson().toString();
    _groups = groups;
    // Groups set directly no longer match any raw config content.
    _rawSignature = null;
    if (sig != _signature) {
      _signature = sig;
      _cache.clear();
    }
  }

  String assign(Object? topic, Object? title, Object? agent) {
    final cacheKey = '${topic ?? ''}\u0000${title ?? ''}\u0000${agent ?? ''}';
    final hit = _cache.remove(cacheKey);
    if (hit != null) {
      _cache[cacheKey] = hit;
      return hit;
    }
    final id = _groups.groupOf(topic: topic, title: title, agent: agent);
    if (_cache.length >= capacity) _cache.remove(_cache.keys.first);
    _cache[cacheKey] = id;
    return id;
  }
}
