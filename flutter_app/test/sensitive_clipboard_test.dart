import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maprisma_ai_monitor/services/sensitive_clipboard.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('copySensitiveText uses native copySensitive channel when available', () async {
    String? sentMethod;
    String? sentText;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('maprisma-ai-monitor/window'), (call) async {
      sentMethod = call.method;
      sentText = call.arguments as String?;
      return true;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('maprisma-ai-monitor/window'), null);
    });

    final ok = await copySensitiveText('secret handoff');
    expect(ok, isTrue);
    expect(sentMethod, 'copySensitive');
    expect(sentText, 'secret handoff');
  });

  test('copySensitiveText returns false when native copySensitive fails', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('maprisma-ai-monitor/window'), (call) async {
      return false;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('maprisma-ai-monitor/window'), null);
    });

    final ok = await copySensitiveText('secret handoff');
    expect(ok, isFalse);
  });

  test('copySensitiveText falls back to Clipboard.setData on MissingPluginException', () async {
    String? fallbackText;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        fallbackText = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    final ok = await copySensitiveText('fallback handoff');
    expect(ok, isTrue);
    expect(fallbackText, 'fallback handoff');
  });
}
