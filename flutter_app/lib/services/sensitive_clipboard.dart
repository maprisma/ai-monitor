import 'package:flutter/services.dart';

const MethodChannel _windowChannel = MethodChannel('maprisma-ai-monitor/window');

/// Copy [text] to the system clipboard marked as sensitive so compatible
/// clipboard history managers (Wayland/KDE `x-kde-passwordManagerHint` and
/// Windows Clipboard History / Cloud Clipboard exclusion formats) skip
/// recording it.
///
/// Returns `true` if the copy succeeded, or `false` if the native clipboard
/// operation reported failure. Falls back to Flutter's `Clipboard.setData`
/// only when the native `copySensitive` handler is unavailable (e.g. widget
/// tests or platforms without a native handler).
Future<bool> copySensitiveText(String text) async {
  try {
    final ok = await _windowChannel.invokeMethod<bool>('copySensitive', text);
    return ok == true;
  } on MissingPluginException {
    await Clipboard.setData(ClipboardData(text: text));
    return true;
  } on PlatformException {
    return false;
  }
}
