import 'dart:async';
import 'dart:convert';
import 'dart:io';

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
