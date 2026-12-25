/// Bounded, read-only Linux `/proc/<pid>/stat` inspector for orphan detection.
///
/// Mirrors `store._read_proc_stat()` and `store.read_starttime()` in
/// `omarchy-ai-monitor`: reads at most 4096 bytes with `O_NOFOLLOW`, never
/// sends signals, and verifies process ownership via UID.
library;

import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;

import 'windows_process.dart';

int get maxPid => Platform.isWindows ? 0xffffffff : 4194304;
const int procStatReadLimit = 4096;

/// Parsed process state from `/proc/<pid>/stat`.
typedef ProcStatInfo = ({String state, int starttime, int uid});

/// Read `(state, starttime, uid)` of [pid] from `<procRoot>/<pid>/stat`, or `null`.
///
/// Uses `O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC` bounded to [procStatReadLimit] bytes.
ProcStatInfo? readProcStat(
  int? pid, {
  String procRoot = '/proc',
}) {
  if (!Platform.isLinux && procRoot == '/proc') return null;
  if (pid == null || pid < 1 || pid > maxPid) return null;
  final statPath = p.join(procRoot, '$pid', 'stat');
  final identity = fileIdentity(statPath, noFollow: true);
  if (identity == null || identity.mode & 0xf000 != 0x8000) return null;
  final bytes = readRegularBytes(
    statPath,
    maxBytes: procStatReadLimit,
    follow: false,
    requireOwner: false,
  );
  if (bytes == null || bytes.isEmpty) return null;
  final closeParen = bytes.lastIndexOf(0x29); // ')' — comm may contain spaces & parens
  if (closeParen < 0 || closeParen + 1 >= bytes.length) return null;
  final tail = ascii.decode(bytes.sublist(closeParen + 1), allowInvalid: true);
  final fields = tail.trim().split(RegExp(r'\s+'));
  // fields[0] is field 3 (state); field 22 (starttime) is fields[19].
  if (fields.length < 20) return null;
  final starttime = int.tryParse(fields[19]);
  if (starttime == null || starttime < 0) return null;
  return (state: fields[0], starttime: starttime, uid: identity.uid);
}

/// Start time in clock ticks since boot (`/proc/<pid>/stat` field 22), or `null`.
int? readStarttime(int? pid, {String procRoot = '/proc'}) =>
    Platform.isWindows && procRoot == '/proc'
        ? (pid == null ? null : inspectWindowsProcess(pid).start)
        : readProcStat(pid, procRoot: procRoot)?.starttime;

/// This process's own start time (`/proc/self/stat` field 22), or `null`.
int? ownStarttime({String statPath = '/proc/self/stat'}) {
  if (statPath == '/proc/self/stat' && !Platform.isLinux) {
    return Platform.isWindows ? readStarttime(pid) : null;
  }
  final bytes = readRegularBytes(
    statPath,
    maxBytes: procStatReadLimit,
    follow: false,
    requireOwner: false,
  );
  if (bytes == null || bytes.isEmpty) return null;
  final closeParen = bytes.lastIndexOf(0x29);
  if (closeParen < 0 || closeParen + 1 >= bytes.length) return null;
  final tail = ascii.decode(bytes.sublist(closeParen + 1), allowInvalid: true);
  final fields = tail.trim().split(RegExp(r'\s+'));
  if (fields.length < 20) return null;
  final starttime = int.tryParse(fields[19]);
  return (starttime != null && starttime >= 0) ? starttime : null;
}

/// Whether [pid] is alive, owned by [expectedUid], not a zombie, and matches [starttime].
bool isOwnerAlive(
  int pid,
  int? starttime, {
  String procRoot = '/proc',
  int? expectedUid,
}) {
  if (Platform.isWindows && procRoot == '/proc') {
    final owner = inspectWindowsProcess(pid);
    return owner.alive &&
        (starttime == null || owner.start == null || owner.start == starttime);
  }
  if (!Platform.isLinux && procRoot == '/proc') return true;
  final info = readProcStat(pid, procRoot: procRoot);
  if (info == null) return false;
  final uid = expectedUid ?? fileOwnerUid;
  if (info.uid != uid) return false;
  if (info.state == 'Z' || info.state == 'X' || info.state == 'x') return false;
  return starttime == null || info.starttime == starttime;
}
