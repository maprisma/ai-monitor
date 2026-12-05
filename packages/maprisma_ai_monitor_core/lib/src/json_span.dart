/// Byte-preserving JSON object span scanner and editor.
///
/// Direct port of the JSON text-span logic in `omarchy-ai-monitor/scripts/connect.py`.
/// Edits only the target member (and optionally its container) in place so
/// unrelated keys, whitespace, indentation, colon spacing, and ordering stay
/// byte-identical across Connect → Disconnect round-trips.
library;

import 'dart:convert';

const String _ws = ' \t\n\r';

/// Error thrown when an agent's JSON config file cannot be safely parsed or edited.
class JsonSpanError implements Exception {
  JsonSpanError(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Exact character offsets of one member in a JSON object.
final class JsonMemberSpan {
  const JsonMemberSpan({
    required this.key,
    required this.leadStart,
    required this.keyStart,
    required this.keyEnd,
    required this.valStart,
    required this.valEnd,
  });

  final String key;
  final int leadStart;
  final int keyStart;
  final int keyEnd;
  final int valStart;
  final int valEnd;
}

int _skipWs(String text, int i) {
  final n = text.length;
  while (i < n && _ws.contains(text[i])) {
    i++;
  }
  return i;
}

/// Scan a strict RFC 8259 JSON string starting at `text[start] == '"'`.
/// Returns `(decodedString, endIndexAfterClosingQuote)`.
(String, int) _scanString(String text, int start) {
  final n = text.length;
  if (start >= n || text[start] != '"') {
    throw const FormatException('expected string');
  }
  var i = start + 1;
  while (i < n) {
    final c = text.codeUnitAt(i);
    if (c == 0x22) {
      // '"'
      final raw = text.substring(start, i + 1);
      final decoded = jsonDecode(raw);
      if (decoded is! String) throw const FormatException('invalid string');
      return (decoded, i + 1);
    }
    if (c == 0x5C) {
      // '\'
      i += 2;
      continue;
    }
    if (c < 0x20) throw const FormatException('unescaped control char');
    i++;
  }
  throw const FormatException('unterminated string');
}

/// Scan any strict JSON value starting at `text[start]`; returns index right after it.
int _scanValueEnd(String text, int start, {int depth = 0}) {
  if (depth > 256) throw const FormatException('JSON nested too deeply');
  final n = text.length;
  if (start >= n) throw const FormatException('unexpected end of JSON');
  final ch = text[start];
  if (ch == '"') {
    final (_, end) = _scanString(text, start);
    return end;
  }
  if (ch == '{') {
    var i = _skipWs(text, start + 1);
    if (i < n && text[i] == '}') return i + 1;
    while (true) {
      final (_, keyEnd) = _scanString(text, i);
      i = _skipWs(text, keyEnd);
      if (i >= n || text[i] != ':') throw const FormatException("expected ':'");
      i = _skipWs(text, i + 1);
      i = _scanValueEnd(text, i, depth: depth + 1);
      i = _skipWs(text, i);
      if (i >= n) throw const FormatException('unterminated object');
      if (text[i] == ',') {
        i = _skipWs(text, i + 1);
        continue;
      }
      if (text[i] == '}') return i + 1;
      throw const FormatException("expected ',' or '}'");
    }
  }
  if (ch == '[') {
    var i = _skipWs(text, start + 1);
    if (i < n && text[i] == ']') return i + 1;
    while (true) {
      i = _scanValueEnd(text, i, depth: depth + 1);
      i = _skipWs(text, i);
      if (i >= n) throw const FormatException('unterminated array');
      if (text[i] == ',') {
        i = _skipWs(text, i + 1);
        continue;
      }
      if (text[i] == ']') return i + 1;
      throw const FormatException("expected ',' or ']'");
    }
  }
  if (text.startsWith('true', start)) return start + 4;
  if (text.startsWith('false', start)) return start + 5;
  if (text.startsWith('null', start)) return start + 4;
  // Number
  var i = start;
  if (i < n && text[i] == '-') i++;
  if (i >= n) throw const FormatException('invalid number');
  if (text[i] == '0') {
    i++;
  } else if (text.codeUnitAt(i) >= 0x31 && text.codeUnitAt(i) <= 0x39) {
    while (i < n && text.codeUnitAt(i) >= 0x30 && text.codeUnitAt(i) <= 0x39) {
      i++;
    }
  } else {
    throw const FormatException('invalid JSON value');
  }
  if (i < n && text[i] == '.') {
    i++;
    if (i >= n || text.codeUnitAt(i) < 0x30 || text.codeUnitAt(i) > 0x39) {
      throw const FormatException('invalid fraction');
    }
    while (i < n && text.codeUnitAt(i) >= 0x30 && text.codeUnitAt(i) <= 0x39) {
      i++;
    }
  }
  if (i < n && (text[i] == 'e' || text[i] == 'E')) {
    i++;
    if (i < n && (text[i] == '+' || text[i] == '-')) i++;
    if (i >= n || text.codeUnitAt(i) < 0x30 || text.codeUnitAt(i) > 0x39) {
      throw const FormatException('invalid exponent');
    }
    while (i < n && text.codeUnitAt(i) >= 0x30 && text.codeUnitAt(i) <= 0x39) {
      i++;
    }
  }
  return i;
}

/// Scan the members of the JSON object whose `{` is at [openI].
/// Returns `(members, closeBraceIndex)`.
(List<JsonMemberSpan>, int) scanJsonObjectMembers(String text, int openI) {
  final n = text.length;
  if (openI >= n || text[openI] != '{') {
    throw const FormatException("expected '{'");
  }
  final members = <JsonMemberSpan>[];
  var after = openI + 1;
  var i = _skipWs(text, after);
  if (i < n && text[i] == '}') return (members, i);
  while (true) {
    if (i >= n || text[i] != '"') throw const FormatException('expected a key');
    final (key, keyEnd) = _scanString(text, i);
    final j = _skipWs(text, keyEnd);
    if (j >= n || text[j] != ':') throw const FormatException("expected ':'");
    final valStart = _skipWs(text, j + 1);
    final valEnd = _scanValueEnd(text, valStart);
    members.add(
      JsonMemberSpan(
        key: key,
        leadStart: after,
        keyStart: i,
        keyEnd: keyEnd,
        valStart: valStart,
        valEnd: valEnd,
      ),
    );
    i = _skipWs(text, valEnd);
    if (i >= n) throw const FormatException('unterminated object');
    if (text[i] == ',') {
      after = i + 1;
      i = _skipWs(text, after);
      continue;
    }
    if (text[i] == '}') return (members, i);
    throw const FormatException("expected ',' or '}'");
  }
}

/// Leading spaces/tabs on the line containing offset [index].
String jsonLineIndent(String text, int index) {
  final lineStart = text.lastIndexOf('\n', index > 0 ? index - 1 : 0) + 1;
  var end = lineStart;
  while (end < text.length && (text[end] == ' ' || text[end] == '\t')) {
    end++;
  }
  return text.substring(lineStart, end);
}

/// Encode [value] with [unit] indentation (or compact when `unit == null`),
/// shifting subsequent lines by [indent].
String jsonFormatValue(Object? value, String? unit, String indent) {
  if (unit == null) return jsonEncode(value);
  return JsonEncoder.withIndent(unit)
      .convert(value)
      .replaceAll('\n', '\n$indent');
}

/// Insert `(key, value)` at the end of a JSON object without re-serializing siblings.
String jsonInsertMember(
  String text,
  int openI,
  List<JsonMemberSpan> members,
  int closeI,
  String key,
  Object? value,
  String? unit,
) {
  final keyText = jsonEncode(key);
  if (members.isNotEmpty) {
    final last = members.last;
    final lead = text.substring(last.leadStart, last.keyStart);
    final colon = text.substring(last.keyEnd, last.valStart);
    final String val;
    if (lead.contains('\n')) {
      final indent = lead.substring(lead.lastIndexOf('\n') + 1);
      val = jsonFormatValue(value, unit ?? '  ', indent);
    } else {
      val = jsonFormatValue(value, null, '');
    }
    return '${text.substring(0, last.valEnd)},$lead$keyText$colon$val'
        '${text.substring(last.valEnd)}';
  }
  if (unit == null) {
    return '${text.substring(0, openI + 1)}$keyText: '
        '${jsonFormatValue(value, null, '')}${text.substring(closeI)}';
  }
  final outer = jsonLineIndent(text, openI);
  final indent = outer + unit;
  final inner =
      '\n$indent$keyText: ${jsonFormatValue(value, unit, indent)}\n$outer';
  return '${text.substring(0, openI + 1)}$inner${text.substring(closeI)}';
}

/// Remove member at index [j] from a JSON object without re-serializing siblings.
String jsonRemoveMember(
  String text,
  int openI,
  List<JsonMemberSpan> members,
  int closeI,
  int j,
) {
  if (members.length == 1) {
    return '${text.substring(0, openI + 1)}${text.substring(closeI)}';
  }
  if (j > 0) {
    return '${text.substring(0, members[j - 1].valEnd)}'
        '${text.substring(members[j].valEnd)}';
  }
  return '${text.substring(0, members[0].keyStart)}'
      '${text.substring(members[1].keyStart)}';
}

/// Validated JSON settings document and exact spans for container [containerKey]
/// and entry [entryKey].
final class JsonConfigDoc {
  JsonConfigDoc._({
    required this.text,
    required this.containerKey,
    required this.root,
    required this.openI,
    required this.closeI,
    required this.top,
    required this.unit,
    this.container,
    this.inner,
    this.innerClose,
    this.entry,
    this.entryValue,
  });

  factory JsonConfigDoc.parse(
    String text, {
    required String containerKey,
    required String entryKey,
    required String displayPath,
  }) {
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on Object {
      throw JsonSpanError(
        '$displayPath is not plain JSON (it may contain comments or a typing error). '
        "AI Monitor does not repair other apps' files.",
      );
    }
    if (decoded is! Map) {
      throw JsonSpanError(
        '$displayPath does not hold a JSON object. '
        "AI Monitor does not repair other apps' files.",
      );
    }
    final root = Map<String, Object?>.from(decoded);

    late final int openI;
    late final List<JsonMemberSpan> top;
    late final int closeI;
    JsonMemberSpan? container;
    List<JsonMemberSpan>? inner;
    int? innerClose;
    JsonMemberSpan? entry;
    Object? entryValue;

    try {
      openI = _skipWs(text, 0);
      final (topMembers, topClose) = scanJsonObjectMembers(text, openI);
      top = topMembers;
      closeI = topClose;
      final hits = top.where((m) => m.key == containerKey).toList();
      if (hits.length > 1) {
        throw JsonSpanError(
          '$displayPath has "$containerKey" more than once. Please fix it by hand.',
        );
      }
      container = hits.isEmpty ? null : hits.first;
      if (container != null) {
        final rawContainer = root[containerKey];
        if (rawContainer is! Map) {
          throw JsonSpanError(
            '"$containerKey" in $displayPath is not a JSON object. '
            "AI Monitor does not repair other apps' files.",
          );
        }
        final (innerMembers, inClose) = scanJsonObjectMembers(
          text,
          container.valStart,
        );
        inner = innerMembers;
        innerClose = inClose;
        final ours = inner.where((m) => m.key == entryKey).toList();
        if (ours.length > 1) {
          throw JsonSpanError(
            '$displayPath has "$entryKey" more than once. Please fix it by hand.',
          );
        }
        if (ours.isNotEmpty) {
          entry = ours.first;
          entryValue = rawContainer[entryKey];
        }
      }
    } on JsonSpanError {
      rethrow;
    } on Object {
      throw JsonSpanError('$displayPath could not be read as JSON.');
    }

    String? unit;
    if (top.isEmpty) {
      unit = '  ';
    } else {
      final first = top.first;
      final lead = text.substring(first.leadStart, first.keyStart);
      if (lead.contains('\n')) {
        final candidate = lead.substring(lead.lastIndexOf('\n') + 1);
        unit = candidate.isEmpty ? '  ' : candidate;
      } else {
        unit = null;
      }
    }

    return JsonConfigDoc._(
      text: text,
      containerKey: containerKey,
      root: root,
      openI: openI,
      closeI: closeI,
      top: top,
      unit: unit,
      container: container,
      inner: inner,
      innerClose: innerClose,
      entry: entry,
      entryValue: entryValue,
    );
  }

  final String text;
  final String containerKey;
  final Map<String, Object?> root;
  final int openI;
  final int closeI;
  final List<JsonMemberSpan> top;
  final String? unit;
  final JsonMemberSpan? container;
  final List<JsonMemberSpan>? inner;
  final int? innerClose;
  final JsonMemberSpan? entry;
  final Object? entryValue;
}
