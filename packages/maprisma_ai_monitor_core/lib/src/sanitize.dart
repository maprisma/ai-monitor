/// Write-boundary text sanitization, secret redaction, and Markdown escaping.
///
/// Mirrors `omarchy-ai-monitor/scripts/store.py` so both the Python plugin and
/// the Maprisma desktop app apply identical length caps, control-character
/// stripping, and secret redaction before anything is written to SQLite.
library;

import 'dart:convert';

const String defaultTopic = 'General';
const String redactedPlaceholder = '[REDACTED]';

const int maxHighlights = 12;
const int maxTags = 12;
const int billingPlanCap = 40;

/// Per-field character caps (measured in Unicode scalar values / runes).
const Map<String, int> fieldCaps = {
  'title': 160,
  'topic': 60,
  'description': 500,
  'note': 240,
  'summary': 2000,
  'highlight': 200,
  'tag': 40,
  'agent': 80,
  'model': 120,
  'client': 120,
  'language': 35,
  'query': 200,
  'repo_name': 120,
  'repo_branch': 120,
  'git_sha': 40,
  'github_url': 300,
};

final RegExp _newlinesRe = RegExp('(?:\r\n|[\r\x0b\x0c\x85\u2028\u2029])');
final RegExp _controlRe = RegExp(
  '[\x00-\x08\x0e-\x1f\x7f-\x84\x86-\x9f'
  '\u200b\u200e\u200f\u202a-\u202e\u2060\u2066-\u2069\ufeff\ufff9-\ufffb]',
);
final RegExp _spacesRe = RegExp(r'[ \t]+');
final RegExp _manyNewlinesRe = RegExp(r'\n{3,}');
final RegExp _mdEscapeRe = RegExp(r'([\\`*_\[\]|<>#&])');

/// One redaction rule in [secretPatterns].
final class SecretPattern {
  const SecretPattern(this.name, this.regex, this.replace);

  final String name;
  final RegExp regex;
  final String Function(Match m) replace;
}

/// Ordered secret redaction patterns (identical order and shapes to `store.py`).
final List<SecretPattern> secretPatterns = List<SecretPattern>.unmodifiable([
  SecretPattern(
    'pem_private_key',
    RegExp(
      r'-----BEGIN[A-Z0-9 ]*PRIVATE KEY[A-Z ]*-----.*?'
      r'(?:-----END[A-Z0-9 ]*PRIVATE KEY[A-Z ]*-----|$)',
      dotAll: true,
    ),
    (_) => redactedPlaceholder,
  ),
  SecretPattern(
    'url_credentials',
    RegExp(r'\b([A-Za-z][A-Za-z0-9+.\-]{0,20}://)[^\s/@:]*:[^\s/@]+@'),
    (m) => '${m.group(1)}$redactedPlaceholder@',
  ),
  SecretPattern(
    'bearer',
    RegExp(
      r'\b(bearer)\s+(?=[A-Za-z._~+/\-]*[0-9])[A-Za-z0-9._~+/\-]{16,}=*',
      caseSensitive: false,
    ),
    (m) => '${m.group(1)} $redactedPlaceholder',
  ),
  SecretPattern(
    'sk_key',
    RegExp(r'(?<![A-Za-z0-9])sk-[A-Za-z0-9_\-]{16,}'),
    (_) => redactedPlaceholder,
  ),
  SecretPattern(
    'github_token',
    RegExp(
      r'(?<![A-Za-z0-9])(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})',
    ),
    (_) => redactedPlaceholder,
  ),
  SecretPattern(
    'google_api_key',
    RegExp(r'(?<![A-Za-z0-9])AIza[0-9A-Za-z_\-]{30,}'),
    (_) => redactedPlaceholder,
  ),
  SecretPattern(
    'slack_token',
    RegExp(r'(?<![A-Za-z0-9])xox[a-z]-[A-Za-z0-9\-]{10,}'),
    (_) => redactedPlaceholder,
  ),
  SecretPattern(
    'aws_access_key',
    RegExp(r'(?<![A-Za-z0-9])(?:AKIA|ASIA)[0-9A-Z]{16}(?![0-9A-Za-z])'),
    (_) => redactedPlaceholder,
  ),
  SecretPattern(
    'huggingface_token',
    RegExp(r'(?<![A-Za-z0-9])hf_[A-Za-z0-9]{30,}'),
    (_) => redactedPlaceholder,
  ),
  SecretPattern(
    'jwt',
    RegExp(
      r'(?<![A-Za-z0-9])eyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}',
    ),
    (_) => redactedPlaceholder,
  ),
  SecretPattern(
    'keyword_token',
    RegExp(
      r'''((?:key|token|secret|passw(?:or)?d|pwd)[A-Za-z0-9_\-]*["']?\s*'''
      r'''(?:[:=]|\bis\b)?\s*["']?)[A-Za-z0-9+/_\-]{32,}={0,2}''',
      caseSensitive: false,
    ),
    (m) => '${m.group(1)}$redactedPlaceholder',
  ),
  SecretPattern(
    'password_assignment',
    RegExp(
      r'\b(passw(?:or)?d|passwd|pwd)(\s*[:=]\s*)(?!\[REDACTED\])[^\s,;]+',
      caseSensitive: false,
    ),
    (m) => '${m.group(1)}${m.group(2)}$redactedPlaceholder',
  ),
]);

/// Replace common secret shapes with `[REDACTED]`.
String redactSecrets(String text) {
  var out = text;
  for (final rule in secretPatterns) {
    out = out.replaceAllMapped(rule.regex, rule.replace);
  }
  return out;
}

/// Remove unpaired UTF-16 surrogates while preserving valid surrogate pairs.
String _stripLoneSurrogates(String text) {
  var hasLone = false;
  final len = text.length;
  for (var i = 0; i < len; i++) {
    final unit = text.codeUnitAt(i);
    if (unit >= 0xD800 && unit <= 0xDBFF) {
      if (i + 1 < len) {
        final next = text.codeUnitAt(i + 1);
        if (next >= 0xDC00 && next <= 0xDFFF) {
          i++;
          continue;
        }
      }
      hasLone = true;
      break;
    } else if (unit >= 0xDC00 && unit <= 0xDFFF) {
      hasLone = true;
      break;
    }
  }
  if (!hasLone) return text;
  final buf = StringBuffer();
  for (var i = 0; i < len; i++) {
    final unit = text.codeUnitAt(i);
    if (unit >= 0xD800 && unit <= 0xDBFF) {
      if (i + 1 < len) {
        final next = text.codeUnitAt(i + 1);
        if (next >= 0xDC00 && next <= 0xDFFF) {
          buf.writeCharCode(unit);
          buf.writeCharCode(next);
          i++;
        }
      }
    } else if (unit < 0xDC00 || unit > 0xDFFF) {
      buf.writeCharCode(unit);
    }
  }
  return buf.toString();
}

/// Take at most [maxRunes] Unicode scalar values without splitting surrogate pairs.
String _takeRunes(String text, int maxRunes) {
  if (text.length <= maxRunes) return text;
  var count = 0;
  var i = 0;
  final len = text.length;
  while (i < len && count < maxRunes) {
    final unit = text.codeUnitAt(i);
    if (unit >= 0xD800 &&
        unit <= 0xDBFF &&
        i + 1 < len &&
        text.codeUnitAt(i + 1) >= 0xDC00 &&
        text.codeUnitAt(i + 1) <= 0xDFFF) {
      i += 2;
    } else {
      i += 1;
    }
    count += 1;
  }
  return text.substring(0, i);
}

int _runeLength(String text) {
  var count = 0;
  var i = 0;
  final len = text.length;
  while (i < len) {
    final unit = text.codeUnitAt(i);
    if (unit >= 0xD800 &&
        unit <= 0xDBFF &&
        i + 1 < len &&
        text.codeUnitAt(i + 1) >= 0xDC00 &&
        text.codeUnitAt(i + 1) <= 0xDFFF) {
      i += 2;
    } else {
      i += 1;
    }
    count += 1;
  }
  return count;
}

String _coerceText(Object? value, int window) {
  if (value == null) return '';
  if (value is String) {
    // Bounded slice on UTF-16 length (at most 2 code units per rune).
    final slice = value.length > window * 2 ? value.substring(0, window * 2) : value;
    return _takeRunes(slice, window);
  }
  if (value is List<int>) {
    final limited = value.length > window * 4 ? value.sublist(0, window * 4) : value;
    return _takeRunes(utf8.decode(limited, allowMalformed: true), window);
  }
  if (value is bool) return value ? 'true' : 'false';
  if (value is num) return _takeRunes(value.toString(), window);
  return '';
}

String _sanitizeInternal(Object? value, int cap, bool multiline) {
  final effectiveCap = cap < 1 ? 1 : cap;
  final window = effectiveCap * 2 + 8192;
  var text = _coerceText(value, window);
  if (text.isEmpty) return '';
  text = _stripLoneSurrogates(text);
  text = text.replaceAll(_newlinesRe, '\n');
  text = text.replaceAll('\t', ' ');
  text = text.replaceAll(_controlRe, '');
  if (multiline) {
    text = text
        .split('\n')
        .map((line) => line.replaceAll(_spacesRe, ' ').trim())
        .join('\n');
    text = text.replaceAll(_manyNewlinesRe, '\n\n');
  } else {
    text = text.replaceAll('\n', ' ').replaceAll(_spacesRe, ' ');
  }
  text = redactSecrets(text).trim();
  if (_runeLength(text) > effectiveCap) {
    final prefix = _takeRunes(text, effectiveCap - 1).trimRight();
    text = '$prefix\u2026';
  }
  return text;
}

/// Clean one text for storage. Never throws; odd input becomes `''`.
String sanitizeText(Object? value, int cap, {bool multiline = false}) {
  try {
    return _sanitizeInternal(value, cap, multiline);
  } on Object {
    return '';
  }
}

/// Clean a list of short texts: drop empties and duplicates, preserve order. Never throws.
List<String> sanitizeList(
  Object? value,
  int cap,
  int maxItems, {
  bool casefoldDedupe = false,
}) {
  try {
    final Iterable<Object?> items;
    if (value is String || value is List<int>) {
      items = [value];
    } else if (value is Iterable) {
      items = value.take(maxItems * 8 + 32);
    } else {
      return <String>[];
    }
    final out = <String>[];
    final seen = <String>{};
    for (final item in items) {
      final text = sanitizeText(item, cap);
      if (text.isEmpty) continue;
      final key = casefoldDedupe ? text.toLowerCase() : text;
      if (!seen.add(key)) continue;
      out.add(text);
    }
    return out;
  } on Object {
    return <String>[];
  }
}

/// Merge [existing] and [added] lists without duplicates, capping to [maxItems].
List<String> mergeStringLists(
  List<String> existing,
  List<String> added,
  int maxItems, {
  required bool keepNewest,
  required bool casefold,
}) {
  final out = <String>[];
  final seen = <String>{};
  for (final text in [...existing, ...added]) {
    final key = casefold ? text.toLowerCase() : text;
    if (!seen.add(key)) continue;
    out.add(text);
  }
  if (out.length > maxItems) {
    return keepNewest
        ? out.sublist(out.length - maxItems)
        : out.sublist(0, maxItems);
  }
  return out;
}

/// Backslash-escape Markdown punctuation (the single Markdown escaper across
/// store and reports).
String mdEscape(String text) =>
    text.replaceAllMapped(_mdEscapeRe, (m) => '\\${m.group(1)}');

/// Inline Markdown-safe text (one line, sanitized, punctuation escaped).
String mdInline(Object? text, {int cap = 2000}) =>
    mdEscape(sanitizeText(text, cap));

/// Collapse all runs of Unicode/ASCII whitespace to single ASCII spaces and trim.
String collapseSpaces(String text) =>
    text.trim().split(RegExp(r'\s+')).where((s) => s.isNotEmpty).join(' ');

final RegExp _gitShaRe = RegExp(r'^[0-9a-fA-F]{7,40}$');
final RegExp _repoUrlRe = RegExp(
  r'^https://(?:github\.com|gitlab\.com|codeberg\.org)/[A-Za-z0-9._-]+/[A-Za-z0-9._/-]{1,220}$',
);

/// Return a validated lowercase git hex SHA (7-40 chars) or `null`.
String? cleanGitSha(Object? value) {
  if (value is! String) return null;
  final s = value.trim();
  if (!_gitShaRe.hasMatch(s)) return null;
  return s.toLowerCase();
}

/// Return a validated `https://` GitHub/GitLab/Codeberg URL (no `..`, no secrets) or `null`.
String? cleanRepoUrl(Object? value) {
  if (value is! String) return null;
  final s = value.trim();
  if (s.length > fieldCaps['github_url']! || s.contains('..')) return null;
  if (!_repoUrlRe.hasMatch(s)) return null;
  if (redactSecrets(s) != s) return null;
  return s;
}
