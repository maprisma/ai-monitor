import 'dart:ffi';
import 'dart:io';
import 'package:ffi/ffi.dart';

final _kernel = DynamicLibrary.open('kernel32.dll');
final _create = _kernel
    .lookupFunction<
      IntPtr Function(
        Pointer<Utf16>,
        Uint32,
        Uint32,
        Pointer<Void>,
        Uint32,
        Uint32,
        IntPtr,
      ),
      int Function(Pointer<Utf16>, int, int, Pointer<Void>, int, int, int)
    >('CreateFileW');
final _info = _kernel
    .lookupFunction<
      Int32 Function(IntPtr, Pointer<Uint32>),
      int Function(int, Pointer<Uint32>)
    >('GetFileInformationByHandle');
final _error = _kernel.lookupFunction<Uint32 Function(), int Function()>(
  'GetLastError',
);
final _close = _kernel
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');

/// Open the lock file itself, without following a junction or truncating data.
/// Share read access only so other writers and replacements wait until close.
T withWindowsConfigLock<T>(String path, T Function() action) => using((arena) {
  final name = path.toNativeUtf16(allocator: arena);
  final elapsed = Stopwatch()..start();
  const openAlways = 4, openReparsePoint = 0x00200000;
  final lastError = _error;
  while (true) {
    final handle = _create(
      name,
      0x0002, // FILE_WRITE_DATA: no truncation with OPEN_ALWAYS.
      1, // FILE_SHARE_READ allows passive readers.
      nullptr,
      openAlways,
      openReparsePoint,
      0,
    );
    if (handle == -1) {
      final code = lastError();
      if (code == 32 && elapsed.elapsed < const Duration(seconds: 5)) {
        sleep(const Duration(milliseconds: 25));
        continue;
      }
      throw FileSystemException(
        'Cannot open settings lock',
        path,
        OSError('Windows error $code', code),
      );
    }
    try {
      // BY_HANDLE_FILE_INFORMATION contains 13 DWORDs. Check attributes and nNumberOfLinks.
      final info = arena<Uint32>(13);
      if (_info(handle, info) == 0 ||
          info[0] & (0x400 | 0x10) != 0 ||
          info[10] != 1) {
        throw FileSystemException('Invalid settings lock file', path);
      }
      return action();
    } finally {
      _close(handle);
    }
  }
});
