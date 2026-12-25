import 'dart:ffi';

import 'package:ffi/ffi.dart';

final _kernel = DynamicLibrary.open('kernel32.dll');
final _open = _kernel
    .lookupFunction<
      IntPtr Function(Uint32, Int32, Uint32),
      int Function(int, int, int)
    >('OpenProcess');
final _error = _kernel.lookupFunction<Uint32 Function(), int Function()>(
  'GetLastError',
);
final _times = _kernel
    .lookupFunction<
      Int32 Function(
        IntPtr,
        Pointer<Uint64>,
        Pointer<Uint64>,
        Pointer<Uint64>,
        Pointer<Uint64>,
      ),
      int Function(
        int,
        Pointer<Uint64>,
        Pointer<Uint64>,
        Pointer<Uint64>,
        Pointer<Uint64>,
      )
    >('GetProcessTimes');
final _wait = _kernel
    .lookupFunction<Uint32 Function(IntPtr, Uint32), int Function(int, int)>(
      'WaitForSingleObject',
    );
final _exitCode = _kernel
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<Uint32>),
      int Function(int, Pointer<Uint32>)
    >('GetExitCodeProcess');
final _close = _kernel
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');

/// The FILETIME creation timestamp distinguishes reused PIDs. An inaccessible
/// owner is unknown: leave its work open until its connection closes.
({bool alive, int? start}) inspectWindowsProcess(int pid) {
  if (pid < 1 || pid > 0xffffffff) return (alive: false, start: null);
  const queryLimitedInformation = 0x1000, synchronize = 0x100000;
  final lastError =
      _error; // Resolve the symbol before OpenProcess sets last error.
  var handle = _open(queryLimitedInformation | synchronize, 0, pid);
  final canWait = handle != 0;
  if (!canWait) {
    final error = lastError();
    if (error != 5) return (alive: error != 87, start: null);
    handle = _open(queryLimitedInformation, 0, pid);
    if (handle == 0) return (alive: lastError() != 87, start: null);
  }
  try {
    if (canWait && _wait(handle, 0) == 0) return (alive: false, start: null);
    return using((arena) {
      if (!canWait) {
        final code = arena<Uint32>();
        if (_exitCode(handle, code) != 0 && code.value != 259) {
          return (alive: false, start: null);
        }
      }
      final times = arena<Uint64>(4);
      final ok = _times(handle, times, times + 1, times + 2, times + 3);
      return (alive: true, start: ok == 0 ? null : times.value);
    });
  } finally {
    _close(handle);
  }
}
