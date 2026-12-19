import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';

/// Native stdio MCP server binary (`maprisma-ai-monitor-mcp`).
///
/// Compiled with `dart compile exe` into `bin/maprisma-ai-monitor-mcp`.
/// Speaks newline-delimited JSON-RPC 2.0 on stdin/stdout; diagnostics go to stderr.
/// `--bar-status` prints one read-only JSON status line for the bar applet/tray.
Future<void> main(List<String> args) async {
  if (args.contains('--version') || args.contains('-v')) {
    stdout.writeln('$mcpServerName $mcpServerVersion');
    return;
  }
  if (args.contains('--bar-status')) {
    stdout.writeln(jsonEncode(barStatusSnapshot()));
    return;
  }
  if (args.contains('--import-sessions')) {
    final store = openStore();
    try {
      final result = importLocalSessionUsage(store);
      stdout.writeln(jsonEncode(result.toJson()));
    } finally {
      store.close();
    }
    return;
  }
  if (args.contains('--record-usage')) {
    const maxBytes = 65536;
    final builder = BytesBuilder(copy: false);
    var tooLarge = false;
    await for (final chunk in stdin) {
      if (builder.length + chunk.length > maxBytes) {
        tooLarge = true;
        break;
      }
      builder.add(chunk);
    }
    if (tooLarge) {
      stderr.writeln('Usage payload exceeds 64 KiB limit.');
      exitCode = 2;
      return;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(builder.takeBytes()));
    } on FormatException catch (e) {
      stderr.writeln('Invalid JSON usage payload: ${e.message}');
      exitCode = 2;
      return;
    }
    if (decoded is! Map) {
      stderr.writeln('Usage payload must be a JSON object.');
      exitCode = 2;
      return;
    }
    final payload = Map<String, Object?>.from(decoded);
    final agent = payload['agent']?.toString() ?? '';
    final title = payload['title']?.toString() ?? '';
    if (agent.trim().isEmpty || title.trim().isEmpty) {
      stderr.writeln('agent and title are required.');
      exitCode = 2;
      return;
    }
    final store = openStore();
    try {
      final res = store.recordExternalUsage(
        agent: agent,
        title: title,
        topic: payload['topic']?.toString(),
        summary: payload['summary']?.toString(),
        model: payload['model']?.toString(),
        client: payload['client']?.toString(),
        startSec: (payload['started_at'] as num?)?.toInt(),
        endSec: (payload['ended_at'] as num?)?.toInt(),
        inputTokens: payload['input_tokens'],
        outputTokens: payload['output_tokens'],
        cacheReadTokens: payload['cache_read_tokens'],
        cacheWriteTokens: payload['cache_write_tokens'],
        reasoningTokens: payload['reasoning_tokens'],
        costUsd: payload['cost_usd'],
        outcome: payload['outcome']?.toString(),
        createIfMissing: payload['create_if_missing'] != false,
      );
      final work = res['work'] as Map<String, Object?>?;
      stdout.writeln(jsonEncode(<String, Object?>{
        'matched': res['matched'] == true,
        'created': res['created'] == true,
        'skipped': res['skipped'] == true,
        'muted': res['muted'] == true,
        'work_id': work?['id'],
      }));
    } finally {
      store.close();
    }
    return;
  }

  final server = createDefaultMcpServer();
  final controller = StreamController<List<int>>();
  final sub = stdin.listen(
    controller.add,
    onError: (_) => controller.close(),
    onDone: controller.close,
    cancelOnError: true,
  );

  void handleSignal(ProcessSignal _) {
    sub.cancel();
    if (!controller.isClosed) controller.close();
  }

  final sigterm = Platform.isWindows ? null : ProcessSignal.sigterm.watch().listen(handleSignal);
  final sigint = ProcessSignal.sigint.watch().listen(handleSignal);

  var code = 0;
  try {
    code = await server.serve(controller.stream, (bytes) {
      stdout.add(bytes);
    });
    await stdout.flush();
  } on Object {
    // Broken pipe or closed stdout: server.serve already ran shutdown().
  } finally {
    await sigterm?.cancel();
    await sigint.cancel();
    await sub.cancel();
  }
  exit(code);
}
