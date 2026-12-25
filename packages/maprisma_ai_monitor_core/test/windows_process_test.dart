import 'dart:io';

import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';
import 'package:test/test.dart';

void main() {
  test(
    'a journal entry follows its Windows owner across exit and PID reuse',
    () async {
      final temp = Directory.systemTemp.createTempSync('journal-process-');
      final store = openStore(
        dataDir: temp.path,
        environment: {'HOME': temp.path},
      );
      final child = await Process.start(
        '${Platform.environment['SystemRoot']}\\System32\\cmd.exe',
        ['/d', '/q'],
      );
      try {
        final birth = readStarttime(child.pid);
        expect(birth, isNotNull);
        expect(ownStarttime(), readStarttime(pid));
        expect(ownStarttime(statPath: '${Directory.systemTemp.path}/missing-proc-${child.pid}'), isNull);
        final live = store.start(
          'Connected',
          ownerPid: child.pid,
          ownerStarttime: birth,
        );
        final stale = store.start(
          'Reused PID',
          ownerPid: child.pid,
          ownerStarttime: birth! - 1,
        );
        expect(store.autoCloseOrphans(), 1);
        expect(store.get(stale['id'])!['outcome'], 'auto_closed');
        expect(store.get(live['id'])!['status'], 'active');
        child.stdin.writeln('exit');
        await child.stdin.flush();
        await child.exitCode.timeout(const Duration(seconds: 10));
        expect(store.autoCloseOrphans(), 1);
        expect(store.get(live['id'])!['outcome'], 'auto_closed');
      } finally {
        child.kill();
        store.close();
        temp.deleteSync(recursive: true);
      }
    },
    skip: !Platform.isWindows,
  );
}
