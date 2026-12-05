/// Exact fixed-point topic keys, loose filter keys, hex IDs, and bounded LRU cache.
///
/// Matches `store.topic_key()` and `store.topic_loose()` in `omarchy-ai-monitor`
/// byte-for-byte (including full Unicode casefolding via [unicodeCasefold]), plus
/// adds a bounded LRU cache for SQLite scalar function calls (Known Low #5).
library;

import 'dart:collection';
import 'dart:convert';

import 'sanitize.dart';
import 'unicode_casefold.dart';

const int maxMutedTopics = 100;
const int topicListLimit = 200;
const int defaultTopicCacheCapacity = 512;

final RegExp _topicMarkupRe = RegExp(r'[<>&]');

String _keyNorm(String text) {
  final folded = unicodeCasefold(collapseSpaces(text));
  final cap = fieldCaps['topic']!;
  if (folded.runes.length <= cap) return folded.trimRight();
  final buf = StringBuffer();
  var count = 0;
  for (final rune in folded.runes) {
    if (count >= cap) break;
    buf.writeCharCode(rune);
    count++;
  }
  return buf.toString().trimRight();
}

/// Exact normalized key used to mute and delete topics.
///
/// - Cleaned like a stored topic (control chars stripped, secrets redacted, cap 60)
/// - Spaces collapsed, full-Unicode casefolded, capped at 60 runes
/// - Empty becomes `"general"` (`defaultTopic`)
/// - `"Q&A"` and `"QA"` remain distinct keys
/// - Iterated up to 4 times until stable so every key is a fixed point:
///   `topicKey(topicKey(t)) == topicKey(t)`
String topicKey(Object? topic) {
  final cap = fieldCaps['topic']!;
  final initial = sanitizeText(topic, cap);
  var key = _keyNorm(initial.isEmpty ? defaultTopic : initial);
  for (var i = 0; i < 4; i++) {
    final cleaned = sanitizeText(key, cap);
    final again = _keyNorm(cleaned.isEmpty ? defaultTopic : cleaned);
    if (again == key) break;
    key = again;
  }
  return key;
}

/// Loose key used **only** for history/list/report filters (strips `<`, `>`, `&`
/// for compatibility with Omarchy plugin filters; never used to mute or delete).
String topicLoose(Object? topic) =>
    collapseSpaces(topicKey(topic).replaceAll(_topicMarkupRe, ''));

/// Encode an exact topic key as lowercase UTF-8 hex for safe UI transport.
String topicKeyToHex(String key) {
  final bytes = utf8.encode(key);
  final buf = StringBuffer();
  for (final b in bytes) {
    buf.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return buf.toString();
}

/// Decode a UTF-8 hex topic ID back into a normalized exact key, or `null` if invalid.
String? topicHexToKey(String? hexId) {
  if (hexId == null || hexId.isEmpty || hexId.length.isOdd || hexId.length > 512) {
    return null;
  }
  final bytes = <int>[];
  for (var i = 0; i < hexId.length; i += 2) {
    final byte = int.tryParse(hexId.substring(i, i + 2), radix: 16);
    if (byte == null) return null;
    bytes.add(byte);
  }
  try {
    final decoded = utf8.decode(bytes);
    if (sanitizeText(decoded, fieldCaps['topic']!).isEmpty) return null;
    return topicKey(decoded);
  } on FormatException {
    return null;
  }
}

/// Bounded LRU cache for [topicKey] and [topicLoose] SQL scalar functions.
///
/// Addresses Known Low #5 (avoids repeating regex redaction and fixed-point
/// passes on every scanned row during `GROUP BY aim_topic_key(topic)` queries).
final class TopicKeyCache {
  TopicKeyCache({this.capacity = defaultTopicCacheCapacity})
    : assert(capacity > 0);

  final int capacity;
  final LinkedHashMap<String, String> _exact = LinkedHashMap<String, String>();
  final LinkedHashMap<String, String> _loose = LinkedHashMap<String, String>();

  int get exactLength => _exact.length;
  int get looseLength => _loose.length;

  String exact(Object? topic) {
    if (topic is! String) return topicKey(topic);
    final cached = _exact.remove(topic);
    if (cached != null) {
      _exact[topic] = cached;
      return cached;
    }
    final computed = topicKey(topic);
    if (_exact.length >= capacity) {
      _exact.remove(_exact.keys.first);
    }
    _exact[topic] = computed;
    return computed;
  }

  String loose(Object? topic) {
    if (topic is! String) return topicLoose(topic);
    final cached = _loose.remove(topic);
    if (cached != null) {
      _loose[topic] = cached;
      return cached;
    }
    final computed = topicLoose(topic);
    if (_loose.length >= capacity) {
      _loose.remove(_loose.keys.first);
    }
    _loose[topic] = computed;
    return computed;
  }

  void clear() {
    _exact.clear();
    _loose.clear();
  }
}
