/// Shared `$XDG_CONFIG_HOME/ai-monitor/config.json` safe reader and atomic writer.
///
/// Mirrors `store._read_config()`, `store.muted_topics()`, `store.agents_read_history()`,
/// `store.billing_for()`, and `monitor.write_config()` in `omarchy-ai-monitor`.
///
/// Security invariants:
/// - Bounded read (<= 64 KiB), `O_NOFOLLOW`, regular file, own UID, not group/other-writable.
/// - Config folder is checked too (non-symlink directory, own UID, not group/other-writable).
/// - Missing config returns `{}` (safe defaults).
/// - Unusable/unsafe/corrupt config returns `null`: defaults apply, pruning skips,
///   read-history stays `false`, and writers **refuse** to overwrite the file.
/// - Writers preserve unknown keys and write atomically (`0600`, fsync, rename).
library;

import 'dart:convert';
import 'dart:io';

import 'windows_config_lock.dart';

import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;

import 'agents.dart';
import 'connect.dart';
import 'paths.dart';
import 'sanitize.dart';
import 'topic_groups.dart';
import 'topics.dart';

const int configMaxBytes = 64 * 1024;
const int defaultRetentionDays = 365;
const int maxRetentionDays = 36500;
const List<int?> retentionChoices = <int?>[30, 90, 365, null];
const List<String> uiModes = <String>['everyday', 'developer'];
const String defaultUiMode = 'everyday';

/// Readable reason why `config.json` could not be saved.
class SettingsError implements Exception {
  SettingsError(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Billing setting for one agent.
typedef BillingSetting = ({String type, String? plan});

/// Parsed settings view matching `monitor.read_settings()`.
typedef SettingsSnapshot = ({
  int? retentionDays,
  bool agentsReadHistory,
  String? problem,
});

/// Read `config.json` safely.
///
/// Returns:
/// - `{}` if the file (or its parent folder) does not exist
/// - the decoded JSON object if valid and safe
/// - `null` if the file or folder exists but is unsafe (symlink, foreign owner,
///   group/other-writable, not a regular file/dir), unreadable, > 64 KiB,
///   invalid JSON, or not a JSON object.
Map<String, Object?>? readConfig({
  String? configPath,
  Map<String, String>? environment,
  int? expectedUid,
}) {
  final path = configPath ?? defaultConfigPath(environment: environment);
  final folderPath = p.dirname(path);
  final uid = expectedUid ?? fileOwnerUid;

  final folderInfo = fileIdentity(folderPath, noFollow: true);
  if (folderInfo == null) {
    // Distinguish ENOENT (missing folder -> defaults `{}`) from permission/other errors.
    if (FileSystemEntity.typeSync(folderPath, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return <String, Object?>{};
    }
    return null;
  }
  if ((folderInfo.mode & 0xf000) != 0x4000 ||
      folderInfo.uid != uid ||
      (folderInfo.mode & 0x12) != 0) {
    return null;
  }

  final fileInfo = fileIdentity(path, noFollow: true);
  if (fileInfo == null) {
    if (FileSystemEntity.typeSync(path, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return <String, Object?>{};
    }
    return null;
  }
  if ((fileInfo.mode & 0xf000) != 0x8000 ||
      fileInfo.uid != uid ||
      (fileInfo.mode & 0x12) != 0 ||
      fileInfo.size > configMaxBytes) {
    return null;
  }

  final bytes = readRegularBytes(
    path,
    maxBytes: configMaxBytes,
    follow: false,
    requireOwner: false,
  );
  if (bytes == null) return null;

  try {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is Map) {
      return Map<String, Object?>.from(decoded);
    }
    return null;
  } on Object {
    return null;
  }
}

/// Extract normalized muted topic keys from [config] (or from disk if omitted).
List<String> mutedTopicsFromConfig({
  Map<String, Object?>? config,
  bool readDisk = true,
  String? configPath,
  Map<String, String>? environment,
  int? expectedUid,
}) {
  final cfg = config ??
      (readDisk
          ? readConfig(
              configPath: configPath,
              environment: environment,
              expectedUid: expectedUid,
            )
          : null);
  final raw = cfg?['muted_topics'];
  if (raw is! List) return <String>[];
  final out = <String>[];
  final seen = <String>{};
  final cap = fieldCaps['topic']!;
  for (final item in raw.take(maxMutedTopics * 4)) {
    if (item is! String) continue;
    if (sanitizeText(item, cap).isEmpty) continue;
    final key = topicKey(item);
    if (key.isEmpty || !seen.add(key)) continue;
    out.add(key);
    if (out.length >= maxMutedTopics) break;
  }
  return out;
}

/// Whether connected agents may read the history (`config.json["agents_read_history"]`).
///
/// `true` ONLY for an actual JSON boolean `true`; missing, any other value, or
/// an unsafe/unusable config always returns `false`.
bool agentsReadHistory({
  Map<String, Object?>? config,
  bool readDisk = true,
  String? configPath,
  Map<String, String>? environment,
  int? expectedUid,
}) {
  final cfg = config ??
      (readDisk
          ? readConfig(
              configPath: configPath,
              environment: environment,
              expectedUid: expectedUid,
            )
          : null);
  return cfg != null && identical(cfg['agents_read_history'], true);
}

/// Whether opt-in energy & water scenario estimates are enabled in
/// `config.json["impact_estimates_enabled"]`.
///
/// Defaults to `false` and fails closed (`false`) on damaged/unsafe config.
bool impactEstimatesEnabled({
  Map<String, Object?>? config,
  bool readDisk = true,
  String? configPath,
  Map<String, String>? environment,
  int? expectedUid,
}) {
  final cfg = config ??
      (readDisk
          ? readConfig(
              configPath: configPath,
              environment: environment,
              expectedUid: expectedUid,
            )
          : null);
  return cfg != null && identical(cfg['impact_estimates_enabled'], true);
}

/// Persist `config.json["impact_estimates_enabled"]` atomically.
String writeImpactEstimatesEnabled(
  bool enabled, {
  String? configPath,
  Map<String, String>? environment,
  int? expectedUid,
}) => writeConfig(
  (data) {
    data['impact_estimates_enabled'] = enabled;
  },
  configPath: configPath,
  environment: environment,
  expectedUid: expectedUid,
);

/// Configured UI experience mode (`"everyday"` or `"developer"`, default `"everyday"`).
String uiMode({
  Map<String, Object?>? config,
  bool readDisk = true,
  String? configPath,
  Map<String, String>? environment,
  int? expectedUid,
}) {
  final cfg = config ??
      (readDisk
          ? readConfig(
              configPath: configPath,
              environment: environment,
              expectedUid: expectedUid,
            )
          : null);
  final raw = cfg?['ui_mode'];
  return raw == 'developer' ? 'developer' : defaultUiMode;
}

/// Payment type and optional subscription plan for [agent], or `(type: null, plan: null)`.
({String? type, String? plan}) billingForAgent(
  Object? agent, {
  Map<String, Object?>? config,
  bool readDisk = true,
  String? configPath,
  Map<String, String>? environment,
  int? expectedUid,
}) {
  final key = agentKey(agent) ?? normalizeAgentSlug(agent);
  if (key == null) return (type: null, plan: null);
  final cfg = config ??
      (readDisk
          ? readConfig(
              configPath: configPath,
              environment: environment,
              expectedUid: expectedUid,
            )
          : null);
  final billing = cfg?['billing'];
  if (billing is! Map) return (type: null, plan: null);
  final entry = billing[key];
  if (entry is! Map) return (type: null, plan: null);
  final kind = entry['type'];
  if (kind is! String || !billingTypes.contains(kind)) {
    return (type: null, plan: null);
  }
  final plan = kind == 'subscription'
      ? sanitizeText(entry['plan'], billingPlanCap)
      : '';
  return (type: kind, plan: plan.isEmpty ? null : plan);
}

/// Read all known agents' billing settings from `config.json`.
Map<String, BillingSetting> readBilling({
  String? configPath,
  Map<String, String>? environment,
  int? expectedUid,
}) {
  final cfg = readConfig(
    configPath: configPath,
    environment: environment,
    expectedUid: expectedUid,
  );
  final billing = cfg?['billing'];
  if (billing is! Map) return <String, BillingSetting>{};
  final out = <String, BillingSetting>{};
  for (final rawKey in billing.keys) {
    if (rawKey is! String) continue;
    if (!billingAgentIds.contains(rawKey) && !isValidAgentId(rawKey)) continue;
    final entry = billing[rawKey];
    if (entry is! Map) continue;
    final kind = entry['type'];
    if (kind is! String || !billingTypes.contains(kind)) continue;
    final rawPlan = kind == 'subscription' ? entry['plan'] : null;
    final cleanPlan = sanitizeText(rawPlan, billingPlanCap);
    out[rawKey] = (type: kind, plan: cleanPlan.isEmpty ? null : cleanPlan);
  }
  return out;
}

/// Whether token and cost collection is enabled for [agent].
///
/// Defaults to `true` when unset. Fails closed (`false`) if `config.json`
/// exists but is damaged or unsafe.
bool tokenCollectionForAgent(
  Object? agent, {
  Map<String, Object?>? config,
  bool readDisk = true,
  bool isClient = false,
  String? configPath,
  Map<String, String>? environment,
  int? expectedUid,
}) {
  final cfg = config ??
      (readDisk
          ? readConfig(
              configPath: configPath,
              environment: environment,
              expectedUid: expectedUid,
            )
          : null);
  if (cfg == null) return false;
  final Object? target =
      (isClient && agent is String && _isVersionedClientName(agent))
          ? agent.split('/').first.trim()
          : agent;
  final key = agentKey(target) ?? normalizeAgentSlug(target);
  if (key == null) return true;
  final raw = cfg['token_collection'];
  if (raw is! Map) return true;
  final entry = raw[key];
  if (entry is bool) return entry;
  return true;
}

final RegExp _versionSuffixRe = RegExp(r'^v?\d', caseSensitive: false);

bool _isVersionedClientName(String raw) {
  final slash = raw.indexOf('/');
  if (slash <= 0 || slash + 1 >= raw.length) return false;
  final suffix = raw.substring(slash + 1).trim();
  return _versionSuffixRe.hasMatch(suffix);
}

/// Read all valid per-agent token collection overrides from `config.json`.
Map<String, bool> readTokenCollection({
  String? configPath,
  Map<String, String>? environment,
  int? expectedUid,
}) {
  final cfg = readConfig(
    configPath: configPath,
    environment: environment,
    expectedUid: expectedUid,
  );
  final raw = cfg?['token_collection'];
  if (raw is! Map) return <String, bool>{};
  final out = <String, bool>{};
  for (final rawKey in raw.keys) {
    if (rawKey is! String) continue;
    if (!billingAgentIds.contains(rawKey) && !isValidAgentId(rawKey)) continue;
    final value = raw[rawKey];
    if (value is bool) out[rawKey] = value;
  }
  return out;
}

/// Set or update an agent's token collection flag in `config.json["token_collection"]`.
String writeTokenCollection(
  String agentId, {
  required bool enabled,
  String? configPath,
  Map<String, String>? environment,
  int? expectedUid,
}) {
  var allowed = billingAgentIds.contains(agentId);
  if (!allowed && isValidAgentId(agentId)) {
    try {
      final explicitHome = environment != null ? environment['HOME'] : null;
      allowed = knownAgentIds(
        home: (explicitHome != null && explicitHome.isNotEmpty) ? explicitHome : null,
        environment: environment,
        expectedUid: expectedUid,
      ).contains(agentId);
    } on ConnectError {
      allowed = false;
    }
  }
  if (!allowed) {
    throw SettingsError('Unknown agent: $agentId.');
  }
  return writeConfig(
    (data) {
      final raw = data['token_collection'];
      final map = raw is Map
          ? Map<String, Object?>.from(raw)
          : <String, Object?>{};
      map[agentId] = enabled;
      data['token_collection'] = map;
    },
    configPath: configPath,
    environment: environment,
    expectedUid: expectedUid,
  );
}

/// Read `retention_days` and `agents_read_history` with a user-readable [problem]
/// when `config.json` is unusable or holds an invalid retention value.
SettingsSnapshot readSettings({
  String? configPath,
  Map<String, String>? environment,
  int? expectedUid,
}) {
  final path = configPath ?? defaultConfigPath(environment: environment);
  final cfg = readConfig(
    configPath: path,
    environment: environment,
    expectedUid: expectedUid,
  );
  if (cfg == null) {
    return (
      retentionDays: defaultRetentionDays,
      agentsReadHistory: false,
      problem:
          'The settings file $path cannot be used (damaged, or other accounts '
          'can change it or its folder), so old works are not deleted and '
          'nothing is saved. Fix or delete it.',
    );
  }
  final allowRead = identical(cfg['agents_read_history'], true);
  if (!cfg.containsKey('retention_days')) {
    return (
      retentionDays: defaultRetentionDays,
      agentsReadHistory: allowRead,
      problem: null,
    );
  }
  final raw = cfg['retention_days'];
  if (raw == null) {
    return (retentionDays: null, agentsReadHistory: allowRead, problem: null);
  }
  if (raw is! int || raw < 1) {
    return (
      retentionDays: defaultRetentionDays,
      agentsReadHistory: allowRead,
      problem:
          'The settings file holds an unknown history length, so old works '
          'are not deleted. Saving a choice here fixes it.',
    );
  }
  return (
    retentionDays: raw > maxRetentionDays ? maxRetentionDays : raw,
    agentsReadHistory: allowRead,
    problem: null,
  );
}

/// Configured retention days for pruning; `null` means keep forever OR skip
/// pruning because `config.json` is unusable or invalid.
int? retentionDaysForPrune({
  String? configPath,
  Map<String, String>? environment,
  int? expectedUid,
}) {
  final cfg = readConfig(
    configPath: configPath,
    environment: environment,
    expectedUid: expectedUid,
  );
  if (cfg == null) return null; // present but unusable: never prune on a guess
  if (!cfg.containsKey('retention_days')) return defaultRetentionDays;
  final value = cfg['retention_days'];
  if (value == null) return null;
  if (value is! int || value < 1) return null;
  return value > maxRetentionDays ? maxRetentionDays : value;
}

/// Atomically mutate and save `config.json` (`0600`), preserving unknown keys.
///
/// Refuses to overwrite an existing symlinked, foreign-owned, group/other-writable,
/// unreadable, oversized, or damaged `config.json` (throws [SettingsError]).
String writeConfig(
  void Function(Map<String, Object?> data) change, {
  String? configPath,
  Map<String, String>? environment,
  int? expectedUid,
}) {
  final path = configPath ?? defaultConfigPath(environment: environment);
  final folder = p.dirname(path);
  final uid = expectedUid ?? fileOwnerUid;

  // Validate or create parent folder (0700).
  final preFolder = fileIdentity(folder, noFollow: true);
  if (preFolder == null) {
    try {
      Directory(p.dirname(folder)).createSync(recursive: true);
      makePrivateFolder(folder);
    } on FileSystemException catch (e) {
      throw SettingsError(
        'The settings folder could not be created (${e.osError?.message ?? e.message}).',
      );
    }
  }
  final folderInfo = fileIdentity(folder, noFollow: true);
  if (folderInfo == null || (folderInfo.mode & 0xf000) != 0x4000) {
    throw SettingsError('The settings folder is not a plain folder.');
  }
  if (folderInfo.uid != uid) {
    throw SettingsError('The settings folder belongs to another account.');
  }
  if ((folderInfo.mode & 0x12) != 0) {
    throw SettingsError('Other accounts can change the settings folder.');
  }

  // §8.1: one exclusive flock on `config.json.lock` around read → change →
  // atomic replace (shared with the Omarchy plugin's writer).
  try {
    final lock = Platform.isWindows ? withWindowsConfigLock : withFileLock;
    return lock(
      '$path.lock',
      () => _writeConfigLocked(change, path, uid, environment),
    );
  } on FileSystemException catch (e) {
    throw SettingsError(
      'The settings file could not be locked (${e.osError?.message ?? e.message}).',
    );
  }
}

String _writeConfigLocked(
  void Function(Map<String, Object?> data) change,
  String path,
  int uid,
  Map<String, String>? environment,
) {
  final fileInfo = fileIdentity(path, noFollow: true);
  if (fileInfo != null) {
    if ((fileInfo.mode & 0xf000) != 0x8000) {
      throw SettingsError('The settings file is not a plain file.');
    }
    if (fileInfo.uid != uid) {
      throw SettingsError('The settings file belongs to another account.');
    }
    if ((fileInfo.mode & 0x12) != 0) {
      throw SettingsError(
        'Other accounts can change the settings file $path, so it was not '
        'changed. Fix its permissions or delete it.',
      );
    }
  }

  final current = fileInfo != null
      ? readConfig(configPath: path, environment: environment, expectedUid: uid)
      : <String, Object?>{};
  if (current == null) {
    throw SettingsError(
      'The settings file $path cannot be read or is damaged, so it was not '
      'replaced. Fix or delete it, then try again.',
    );
  }

  final next = Map<String, Object?>.from(current);
  change(next);
  final encoded = '${const JsonEncoder.withIndent('  ').convert(next)}\n';
  // §8.2: never write a file that the readers would refuse (> 64 KiB).
  if (utf8.encode(encoded).length > configMaxBytes) {
    throw SettingsError('Too many topic groups, topics or rules.');
  }

  try {
    atomicPrivateWrite(path, encoded, privateFolder: false);
  } on FileSystemException catch (e) {
    throw SettingsError(
      'The settings file could not be written (${e.osError?.message ?? e.message}).',
    );
  } on StateError catch (e) {
    throw SettingsError('The settings file could not be written (${e.message}).');
  }
  return path;
}

/// Set `retention_days` (must be one of `30`, `90`, `365`, or `null`).
String writeRetentionDays(
  int? retentionDays, {
  String? configPath,
  Map<String, String>? environment,
  int? expectedUid,
}) {
  if (!retentionChoices.contains(retentionDays)) {
    throw SettingsError('Keep history must be 30, 90 or 365 days, or forever.');
  }
  return writeConfig(
    (data) => data['retention_days'] = retentionDays,
    configPath: configPath,
    environment: environment,
    expectedUid: expectedUid,
  );
}

/// Set `agents_read_history` (`true` or `false`).
String writeAgentsReadHistory(
  bool allow, {
  String? configPath,
  Map<String, String>? environment,
  int? expectedUid,
}) => writeConfig(
  (data) => data['agents_read_history'] = allow,
  configPath: configPath,
  environment: environment,
  expectedUid: expectedUid,
);

/// Set `ui_mode` (`"everyday"` or `"developer"`).
String writeUiMode(
  String mode, {
  String? configPath,
  Map<String, String>? environment,
  int? expectedUid,
}) {
  if (!uiModes.contains(mode)) {
    throw SettingsError('Experience mode must be "everyday" or "developer".');
  }
  return writeConfig(
    (data) => data['ui_mode'] = mode,
    configPath: configPath,
    environment: environment,
    expectedUid: expectedUid,
  );
}

/// Set or remove an agent's payment type in `config.json["billing"]`.
String writeBilling(
  String agentId, {
  required String? type,
  String? plan,
  String? configPath,
  Map<String, String>? environment,
  int? expectedUid,
}) {
  var allowed = billingAgentIds.contains(agentId) ||
      (type == null && isValidAgentId(agentId));
  if (!allowed && isValidAgentId(agentId)) {
    try {
      final explicitHome = environment != null ? environment['HOME'] : null;
      allowed = knownAgentIds(
        home: (explicitHome != null && explicitHome.isNotEmpty) ? explicitHome : null,
        environment: environment,
        expectedUid: expectedUid,
      ).contains(agentId);
    } on ConnectError {
      allowed = false;
    }
  }
  if (!allowed) {
    throw SettingsError('Unknown agent: $agentId.');
  }
  if (type != null && !billingTypes.contains(type)) {
    throw SettingsError('Unknown payment type: $type.');
  }
  final cleanPlan = type == 'subscription' ? sanitizeText(plan, billingPlanCap) : '';
  return writeConfig(
    (data) {
      final raw = data['billing'];
      final billing = raw is Map
          ? Map<String, Object?>.from(raw)
          : <String, Object?>{};
      if (type == null) {
        billing.remove(agentId);
      } else {
        final entry = <String, Object?>{'type': type};
        if (type == 'subscription' && cleanPlan.isNotEmpty) {
          entry['plan'] = cleanPlan;
        }
        billing[agentId] = entry;
      }
      data['billing'] = billing;
    },
    configPath: configPath,
    environment: environment,
    expectedUid: expectedUid,
  );
}

/// Mute or unmute a topic in `config.json["muted_topics"]`; returns the updated list.
List<String> writeMutedTopic(
  String topic, {
  required bool mute,
  String? configPath,
  Map<String, String>? environment,
  int? expectedUid,
}) {
  final key = topicKey(topic);
  var result = <String>[];
  writeConfig(
    (data) {
      final current = mutedTopicsFromConfig(config: data, readDisk: false);
      if (mute && !current.contains(key)) {
        if (current.length >= maxMutedTopics) {
          throw SettingsError(
            'At most $maxMutedTopics topics can be switched off. Switch another one on first.',
          );
        }
        current.add(key);
      } else if (!mute) {
        current.removeWhere((t) => t == key);
      }
      data['muted_topics'] = current;
      result = List<String>.from(current);
    },
    configPath: configPath,
    environment: environment,
    expectedUid: expectedUid,
  );
  return result;
}

/// Cleaned topic groups from `config.json["topic_groups"]` (defaults when the key
/// is absent, invalid, or the config is unusable).
TopicGroups readTopicGroups({
  Map<String, Object?>? config,
  bool readDisk = true,
  String? configPath,
  Map<String, String>? environment,
  int? expectedUid,
}) {
  final cfg = config ??
      (readDisk
          ? readConfig(
              configPath: configPath,
              environment: environment,
              expectedUid: expectedUid,
            )
          : null);
  return TopicGroups.fromConfig(cfg);
}

/// Change the topic groups under the same atomic write as the other keys
/// (unknown keys kept). [change] mutates a cleaned copy; the result is written
/// back as `topic_groups` and returned.
///
/// Throws [SettingsError] when the change is invalid or the file cannot be written.
TopicGroups updateTopicGroups(
  void Function(TopicGroups groups) change, {
  String? configPath,
  Map<String, String>? environment,
  int? expectedUid,
}) {
  late TopicGroups result;
  writeConfig(
    (data) {
      final current = TopicGroups.fromConfig(data).copy();
      if (current.newerVersion) {
        throw SettingsError(
          'These topic groups were made by a newer version of AI Monitor, so '
          'they cannot be changed here. Reset to default grouping replaces them.',
        );
      }
      try {
        change(current);
      } on TopicGroupsError catch (e) {
        throw SettingsError(e.message);
      }
      data['topic_groups'] = current.toJson();
      result = current;
    },
    configPath: configPath,
    environment: environment,
    expectedUid: expectedUid,
  );
  return result;
}

/// "Reset to default grouping": remove the `topic_groups` key (other keys kept).
String resetTopicGroups({
  String? configPath,
  Map<String, String>? environment,
  int? expectedUid,
}) => writeConfig(
  (data) => data.remove('topic_groups'),
  configPath: configPath,
  environment: environment,
  expectedUid: expectedUid,
);
