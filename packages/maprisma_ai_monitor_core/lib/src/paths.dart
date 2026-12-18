/// XDG path resolution and secure `0700`/`0600` folder and file validation.
///
/// Built on `maprisma_core_kit/files.dart` (`PrivateFolder`, `fileIdentity`,
/// `chmodPath`, `writeNewPrivate`, `fileOwnerUid`) so directory and database
/// checks enforce `O_NOFOLLOW`, regular-file/directory type, own-UID, and
/// non-group/other-writable invariants.
library;

import 'dart:io';

import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;

const String appDirName = 'ai-monitor';
const String dbFileName = 'ai-monitor.sqlite3';
const String configFileName = 'config.json';

/// User-readable storage error, safe to show to the user or an AI agent.
class StoreError implements Exception {
  StoreError(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Raised when a work's topic is switched off in `config.json["muted_topics"]`.
///
/// Not a failure for an AI agent: the MCP server checks `is TopicMuted` and
/// returns a plain non-error text without naming muted topics.
class TopicMuted extends StoreError {
  TopicMuted([
    super.message =
        'This topic is not recorded: the user switched it off in AI Monitor.',
  ]);

  bool get topicMuted => true;
}

/// Resolve an XDG base directory, ignoring relative values (per XDG spec).
String resolveXdgDir(
  String envVar,
  String homeFallback, {
  Map<String, String>? environment,
}) {
  final env = environment ?? Platform.environment;
  final value = env[envVar] ?? '';
  if (value.isNotEmpty && p.isAbsolute(value)) {
    return value;
  }
  final home = env['HOME'] ?? env['USERPROFILE'] ?? '';
  if (home.isEmpty) {
    throw StoreError('Cannot determine the home folder (HOME is not set).');
  }
  if (Platform.isWindows || (!env.containsKey('HOME') && env.containsKey('USERPROFILE'))) {
    return switch (envVar) {
      'XDG_CONFIG_HOME' => xdgConfigHome(env),
      'XDG_DATA_HOME' => xdgDataHome(env),
      'XDG_STATE_HOME' => xdgStateHome(env),
      'XDG_CACHE_HOME' => xdgCacheHome(env),
      _ => p.join(home, homeFallback),
    };
  }
  return p.join(home, homeFallback);
}

/// Merge `PATH=` entries from `$xdg/environment.d/*.conf` into [env] so
/// desktop/AppImage sessions find user-installed AI CLIs (e.g. `/mnt/Data/Ai/bin`).
Map<String, String> mergeEnvironmentDPath(
  Map<String, String> env, {
  required String home,
  required String xdg,
}) {
  if (!Platform.isLinux) return env;
  final dir = Directory(p.join(xdg, 'environment.d'));
  if (!dir.existsSync()) return env;
  List<FileSystemEntity> entries;
  try {
    entries = dir.listSync(followLinks: false);
  } on FileSystemException {
    return env;
  }
  entries.sort((a, b) => a.path.compareTo(b.path));
  final currentPath = env['PATH'] ?? '';
  final parts = <String>[
    for (final seg in currentPath.split(':'))
      if (seg.isNotEmpty) seg,
  ];
  final seen = parts.toSet();
  var changed = false;

  for (final entry in entries) {
    if (!entry.path.endsWith('.conf')) continue;
    final st = fileIdentity(entry.path, noFollow: false);
    if (st == null || (st.mode & 0xf000) != 0x8000 || st.size > 64 * 1024) {
      continue;
    }
    String text;
    try {
      text = File(entry.path).readAsStringSync();
    } on Object {
      continue;
    }
    for (final rawLine in text.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      if (!line.startsWith('PATH=')) continue;
      var val = line.substring('PATH='.length).trim();
      if (val.length >= 2 &&
          ((val.startsWith('"') && val.endsWith('"')) ||
              (val.startsWith("'") && val.endsWith("'")))) {
        val = val.substring(1, val.length - 1);
      }
      val = val
          .replaceAll(r'${PATH}', currentPath)
          .replaceAll(r'$PATH', currentPath)
          .replaceAll(r'${HOME}', home)
          .replaceAll(r'$HOME', home);
      for (final seg in val.split(':')) {
        final s = seg.trim();
        if (s.isNotEmpty && seen.add(s)) {
          parts.add(s);
          changed = true;
        }
      }
    }
  }
  if (!changed) return env;
  return <String, String>{...env, 'PATH': parts.join(':')};
}

/// Default work log directory: `$XDG_DATA_HOME/ai-monitor` (`~/.local/share/ai-monitor`).
String defaultDataDir({Map<String, String>? environment}) =>
    p.join(resolveXdgDir('XDG_DATA_HOME', '.local/share', environment: environment), appDirName);

/// Default shared config file: `$XDG_CONFIG_HOME/ai-monitor/config.json`.
String defaultConfigPath({Map<String, String>? environment}) => p.join(
  resolveXdgDir('XDG_CONFIG_HOME', '.config', environment: environment),
  appDirName,
  configFileName,
);

/// Default Markdown export folder: `~/Documents/AI Monitor`.
String defaultExportDir({Map<String, String>? environment}) {
  final env = environment ?? Platform.environment;
  final home = env['HOME'] ?? env['USERPROFILE'] ?? '';
  if (home.isEmpty) {
    throw StoreError('Cannot determine the home folder (HOME is not set).');
  }
  return p.join(home, 'Documents', 'AI Monitor');
}

/// Create (0700) and strictly validate a private folder (`O_NOFOLLOW`, regular
/// directory, own UID, not group/other-writable; tightens readable-only mode to `0700`).
String preparePrivateDir(
  String rawPath, {
  String label = 'data folder',
  int? expectedUid,
}) {
  if (rawPath.isEmpty || rawPath.contains('\x00')) {
    throw StoreError('Refusing the $label: invalid path.');
  }
  final absPath = p.normalize(p.absolute(rawPath));
  final uid = expectedUid ?? fileOwnerUid;

  // Check before creating so an existing symlink or file is refused with a clear message.
  final pre = fileIdentity(absPath, noFollow: true);
  if (pre != null) {
    final type = pre.mode & 0xf000;
    if (type == 0xa000) {
      throw StoreError('Refusing the $label $absPath: it is a symbolic link.');
    }
    if (type != 0x4000) {
      throw StoreError('Refusing the $label $absPath: it is not a folder.');
    }
    if (pre.uid != uid) {
      throw StoreError('Refusing the $label $absPath: it belongs to another user.');
    }
    if (pre.mode & 0x12 != 0) {
      throw StoreError('Refusing the $label $absPath: other users can write to it.');
    }
  } else {
    // Ensure parent exists, then create leaf folder atomically with 0700.
    try {
      final parent = p.dirname(absPath);
      if (parent.isNotEmpty && parent != absPath) {
        Directory(parent).createSync(recursive: true);
      }
      makePrivateFolder(absPath);
    } on FileSystemException catch (e) {
      throw StoreError('Cannot create the $label $absPath: ${e.osError?.message ?? e.message}.');
    }
  }

  // Pin with O_DIRECTORY|O_NOFOLLOW and tighten mode to 0700 on the descriptor.
  PrivateFolder folder;
  try {
    folder = PrivateFolder.open(absPath);
  } on FileSystemException catch (e) {
    throw StoreError('Refusing the $label $absPath: ${e.osError?.message ?? e.message}.');
  }
  try {
    final info = fileIdentity(absPath, noFollow: true);
    if (info == null || info.mode & 0xf000 != 0x4000) {
      throw StoreError('Refusing the $label $absPath: it is not a folder.');
    }
    if (info.uid != uid) {
      throw StoreError('Refusing the $label $absPath: it belongs to another user.');
    }
    if (info.mode & 0x12 != 0) {
      throw StoreError('Refusing the $label $absPath: other users can write to it.');
    }
    if ((info.mode & 0xfff) != 0x1c0) {
      try {
        folder.restrictToOwner();
      } on FileSystemException catch (e) {
        throw StoreError(
          'Could not set the $label $absPath to owner-only: ${e.osError?.message ?? e.message}.',
        );
      }
    }
  } finally {
    folder.close();
  }
  return absPath;
}

/// Validate an existing database-related file (`ai-monitor.sqlite3`, `-wal`, `-shm`).
///
/// Returns `false` if absent (or vanished cleanly between stat and chmod).
/// Tightens loose permissions to `0600`. Refuses symlinks, non-regular files,
/// and files owned by another user.
bool checkDbFile(
  String path, {
  String label = 'database',
  int? expectedUid,
}) {
  final info = fileIdentity(path, noFollow: true);
  if (info == null) return false;
  final uid = expectedUid ?? fileOwnerUid;
  final type = info.mode & 0xf000;
  if (type == 0xa000) {
    throw StoreError('Refusing the $label $path: it is a symbolic link.');
  }
  if (type != 0x8000) {
    throw StoreError('Refusing the $label $path: it is not a regular file.');
  }
  if (info.uid != uid) {
    throw StoreError('Refusing the $label $path: it belongs to another user.');
  }
  if ((info.mode & 0xfff) != 0x180) {
    // Re-verify non-symlink regular file before tightening mode.
    final check = fileIdentity(path, noFollow: true);
    if (check == null) return false; // e.g. WAL vanished after checkpoint
    if ((check.mode & 0xf000) != 0x8000 || check.uid != uid) {
      throw StoreError('Refusing the $label $path: it changed while being checked.');
    }
    if (!chmodPath(path, 0x180)) {
      if (fileIdentity(path, noFollow: true) == null) return false;
      throw StoreError('Cannot set permissions on the $label $path.');
    }
  }
  return true;
}

/// Validate/create the database file (`0600`, `O_NOFOLLOW | O_EXCL`) and check `-wal`/`-shm`.
String prepareDbFiles(String dataDir, {int? expectedUid}) {
  final dbPath = p.join(dataDir, dbFileName);
  final exists = checkDbFile(dbPath, label: 'database', expectedUid: expectedUid);
  for (final suffix in const ['-wal', '-shm']) {
    checkDbFile('$dbPath$suffix', label: 'database file', expectedUid: expectedUid);
  }
  if (!exists) {
    try {
      writeNewPrivate(dbPath, const <int>[]);
    } on FileSystemException catch (e) {
      // Another process may have created it concurrently: validate what exists.
      if (!checkDbFile(dbPath, label: 'database', expectedUid: expectedUid)) {
        throw StoreError(
          'Cannot create the database $dbPath: ${e.osError?.message ?? e.message}.',
        );
      }
    }
  }
  return dbPath;
}
