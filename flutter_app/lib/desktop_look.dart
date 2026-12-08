/// The desktop look (`readDesktopLook`) is read again every few seconds; the app is rebuilt only
/// when it really changed. Looks are JSON-like: maps, lists and plain values.
bool sameDesktopLook(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final key in a.keys) {
      if (!b.containsKey(key) || !sameDesktopLook(a[key], b[key])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!sameDesktopLook(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}
