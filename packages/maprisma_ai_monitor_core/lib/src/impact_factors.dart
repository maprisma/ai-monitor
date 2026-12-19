/// Versioned datacenter energy & water scenario factor table (`impact_factors.json`),
/// strict JSON validation, diff/apply/rollback persistence (`0700`/`0600`, `O_NOFOLLOW`),
/// weighted active-token estimator, and static copyable research prompt.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:maprisma_core_kit/files.dart';
import 'package:path/path.dart' as p;

import 'paths.dart';
import 'sanitize.dart';

const int impactFactorsSchemaVersion = 1;
const int impactFactorsMaxBytes = 64 * 1024;
const String impactFactorsFileName = 'impact_factors.json';
const String impactFactorsPrevFileName = 'impact_factors.prev.json';
const String expectedEnergyUnit = 'Wh/1k_tokens';
const String expectedWaterUnit = 'mL/1k_tokens';

const double _maxEnergyWhPer1k = 10000.0;
const double _maxWaterMlPer1k = 100000.0;
const int _maxSources = 12;
const int _maxUrlChars = 300;
const int _maxVersionChars = 64;
const int _maxDateChars = 32;
const int _maxBasisChars = 400;
const int _maxSourceNameChars = 120;
const int _maxScopeNoteChars = 240;

final RegExp _isoDatePrefixRe = RegExp(r'^\d{4}-\d{2}-\d{2}');
final RegExp _controlCharsRe = RegExp(r'[\x00-\x1f\x7f]');

/// Raised when an impact factor file or JSON payload is invalid or unsafe.
class ImpactFactorError implements Exception {
  ImpactFactorError(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Low / mid / high scenario range with invariant `0 <= low <= mid <= high`.
class ImpactRange {
  const ImpactRange({
    required this.low,
    required this.mid,
    required this.high,
  });

  final double low;
  final double mid;
  final double high;

  Map<String, double> toJson() => <String, double>{
    'low': _round(low),
    'mid': _round(mid),
    'high': _round(high),
  };

  static double _round(double v) => double.parse(v.toStringAsFixed(6));

  String formatCompact() => '${_fmt(low)} / ${_fmt(mid)} / ${_fmt(high)}';

  static String _fmt(double v) {
    if (v == 0) return '0';
    if (v < 0.01) return v.toStringAsFixed(4);
    if (v < 10) return v.toStringAsFixed(2);
    return v.toStringAsFixed(1);
  }
}

/// Primary reference entry backing an [ImpactFactorTable].
class ImpactSource {
  const ImpactSource({
    required this.name,
    required this.url,
    required this.publishedDate,
    required this.scopeNote,
  });

  final String name;
  final String url;
  final String publishedDate;
  final String scopeNote;

  Map<String, String> toJson() => <String, String>{
    'name': name,
    'url': url,
    'published_date': publishedDate,
    'scope_note': scopeNote,
  };
}

/// Reviewed, versioned local factor table for energy & water scenario estimates.
class ImpactFactorTable {
  const ImpactFactorTable({
    required this.schemaVersion,
    required this.version,
    required this.updatedAt,
    required this.energyUnit,
    required this.waterUnit,
    required this.energyWhPer1k,
    required this.directWaterMlPer1k,
    required this.indirectWaterMlPer1k,
    required this.cacheReadWeight,
    required this.workloadBasis,
    required this.sources,
  });

  final int schemaVersion;
  final String version;
  final String updatedAt;
  final String energyUnit;
  final String waterUnit;
  final ImpactRange energyWhPer1k;
  final ImpactRange directWaterMlPer1k;
  final ImpactRange indirectWaterMlPer1k;
  final double cacheReadWeight;
  final String workloadBasis;
  final List<ImpactSource> sources;

  Map<String, Object?> toJson() => <String, Object?>{
    'schema_version': schemaVersion,
    'version': version,
    'updated_at': updatedAt,
    'energy_unit': energyUnit,
    'water_unit': waterUnit,
    'energy_wh_per_1k_tokens': energyWhPer1k.toJson(),
    'direct_water_ml_per_1k_tokens': directWaterMlPer1k.toJson(),
    'indirect_water_ml_per_1k_tokens': indirectWaterMlPer1k.toJson(),
    'cache_read_weight': double.parse(cacheReadWeight.toStringAsFixed(4)),
    'workload_basis': workloadBasis,
    'sources': sources.map((s) => s.toJson()).toList(),
  };

  String toPrettyJson() => const JsonEncoder.withIndent('  ').convert(toJson());
}

/// Computed energy & water scenario estimate for covered tasks in a period.
class ImpactEstimate {
  const ImpactEstimate({
    required this.coveredWorks,
    required this.totalWorks,
    required this.activeTokens,
    required this.cacheReadTokens,
    this.cacheWriteTokens = 0,
    required this.reasoningTokens,
    required this.energyWh,
    required this.directWaterMl,
    required this.indirectWaterMl,
    required this.factorVersion,
    required this.factorUpdatedAt,
  });

  final int coveredWorks;
  final int totalWorks;
  final int activeTokens;
  final int cacheReadTokens;
  final int cacheWriteTokens;
  final int reasoningTokens;
  final ImpactRange energyWh;
  final ImpactRange directWaterMl;
  final ImpactRange indirectWaterMl;
  final String factorVersion;
  final String factorUpdatedAt;

  bool get hasEstimate => coveredWorks > 0 && activeTokens > 0;

  bool get cacheOverlapUncertain => cacheReadTokens > 0 || cacheWriteTokens > 0;
}

/// 100% static research prompt for users to paste into an external AI assistant.
///
/// Contains ZERO journal entries, task counts, paths, or installed-model details.
const String staticImpactResearchPrompt = '''
Search recent peer-reviewed papers, lifecycle assessments, and official provider disclosures (2025-2026) on datacenter electricity consumption (Wh per 1,000 tokens) and water consumption (separating direct on-site cooling evaporation from indirect upstream power-plant water, in mL per 1,000 tokens) for text and coding LLM inference.

Return ONLY a valid JSON object matching this exact schema (no markdown commentary outside the JSON):
{
  "schema_version": 1,
  "version": "YYYY.MM-reviewed",
  "updated_at": "YYYY-MM-DD",
  "energy_unit": "Wh/1k_tokens",
  "water_unit": "mL/1k_tokens",
  "energy_wh_per_1k_tokens": { "low": 0.3, "mid": 1.0, "high": 2.5 },
  "direct_water_ml_per_1k_tokens": { "low": 0.05, "mid": 0.6, "high": 3.5 },
  "indirect_water_ml_per_1k_tokens": { "low": 0.5, "mid": 2.8, "high": 9.0 },
  "cache_read_weight": 0.1,
  "workload_basis": "Short plain-language description of the workload baseline and caveats.",
  "sources": [
    {
      "name": "Primary source title",
      "url": "https://example.org/primary-source",
      "published_date": "YYYY-MM-DD",
      "scope_note": "Model size, cooling/grid assumptions, direct vs indirect water, or median vs mean note."
    }
  ]
}

Rules:
- Enforce 0 <= low <= mid <= high for every range.
- Use exact units "Wh/1k_tokens" and "mL/1k_tokens".
- Do not convert per-prompt medians directly into per-token factors without explaining the token-count assumption in scope_note.
- Include 1 to 12 primary https:// sources only.
- Keep cache_read_weight between 0.0 and 1.0.
''';

/// Built-in reviewed default factor table shipped with Maprisma AI Journal.
ImpactFactorTable defaultImpactFactorTable() => const ImpactFactorTable(
  schemaVersion: impactFactorsSchemaVersion,
  version: '2026.12-default',
  updatedAt: '2026-12-19',
  energyUnit: expectedEnergyUnit,
  waterUnit: expectedWaterUnit,
  energyWhPer1k: ImpactRange(low: 0.30, mid: 1.00, high: 2.50),
  directWaterMlPer1k: ImpactRange(low: 0.05, mid: 0.60, high: 3.50),
  indirectWaterMlPer1k: ImpactRange(low: 0.50, mid: 2.80, high: 9.00),
  cacheReadWeight: 0.10,
  workloadBasis:
      'Scenario range per 1,000 weighted active tokens (input + output + '
      'cache_write + cache_read × cache_read_weight) for text/coding LLM '
      'inference. Not metered telemetry; uncovered tasks are excluded.',
  sources: <ImpactSource>[
    ImpactSource(
      name: 'EcoLogits Methodology',
      url: 'https://ecologits.ai/latest/methodology/',
      publishedDate: '2025-06',
      scopeNote: 'Open-source LLM inference energy and water estimation methodology by model size and region.',
    ),
    ImpactSource(
      name: 'Google — Measuring the environmental impact of AI inference (Gemini)',
      url: 'https://arxiv.org/abs/2508.15734',
      publishedDate: '2025-08',
      scopeNote: 'Median Gemini text prompt energy and direct cooling water footprint with full datacenter overhead.',
    ),
    ImpactSource(
      name: 'Mistral AI — Environmental footprint & LCA methodology',
      url: 'https://mistral.ai/news/our-contribution-to-a-global-environmental-standard-for-ai',
      publishedDate: '2025-07',
      scopeNote: 'Lifecycle assessment separating datacenter inference water and upstream electricity generation.',
    ),
    ImpactSource(
      name: 'IEA — Electricity 2025',
      url: 'https://www.iea.org/reports/electricity-2025',
      publishedDate: '2025-02',
      scopeNote: 'Global grid electricity and thermoelectric/hydro indirect water-intensity context for datacenters.',
    ),
  ],
);

String defaultImpactFactorsPath({
  String? configDir,
  Map<String, String>? environment,
}) => p.join(
  configDir ?? p.dirname(defaultConfigPath(environment: environment)),
  impactFactorsFileName,
);

String defaultImpactFactorsPrevPath({
  String? configDir,
  Map<String, String>? environment,
}) => p.join(
  configDir ?? p.dirname(defaultConfigPath(environment: environment)),
  impactFactorsPrevFileName,
);

/// Strictly parse and validate a factor table JSON string.
ImpactFactorTable parseImpactFactorJson(String rawJson) {
  final encodedBytes = utf8.encode(rawJson);
  if (encodedBytes.length > impactFactorsMaxBytes) {
    throw ImpactFactorError(
      'Impact factor JSON exceeds the 64 KiB size limit.',
    );
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(rawJson);
  } on FormatException catch (e) {
    throw ImpactFactorError('Invalid JSON: ${e.message}');
  }
  if (decoded is! Map) {
    throw ImpactFactorError('Factor table must be a JSON object.');
  }
  final map = Map<String, Object?>.from(decoded);

  final schema = map['schema_version'];
  if (schema != impactFactorsSchemaVersion) {
    throw ImpactFactorError(
      'Unsupported schema_version: expected $impactFactorsSchemaVersion.',
    );
  }

  final version = _requireCleanText(
    map['version'],
    field: 'version',
    maxLen: _maxVersionChars,
  );
  final updatedAt = _requireCleanText(
    map['updated_at'],
    field: 'updated_at',
    maxLen: _maxDateChars,
  );
  if (!_isoDatePrefixRe.hasMatch(updatedAt)) {
    throw ImpactFactorError('updated_at must start with YYYY-MM-DD.');
  }

  final energyUnit = map['energy_unit'];
  if (energyUnit != expectedEnergyUnit) {
    throw ImpactFactorError('energy_unit must be "$expectedEnergyUnit".');
  }
  final waterUnit = map['water_unit'];
  if (waterUnit != expectedWaterUnit) {
    throw ImpactFactorError('water_unit must be "$expectedWaterUnit".');
  }

  final energy = _requireRange(
    map['energy_wh_per_1k_tokens'],
    field: 'energy_wh_per_1k_tokens',
    maxVal: _maxEnergyWhPer1k,
  );
  final directWater = _requireRange(
    map['direct_water_ml_per_1k_tokens'],
    field: 'direct_water_ml_per_1k_tokens',
    maxVal: _maxWaterMlPer1k,
  );
  final indirectWater = _requireRange(
    map['indirect_water_ml_per_1k_tokens'],
    field: 'indirect_water_ml_per_1k_tokens',
    maxVal: _maxWaterMlPer1k,
  );

  final rawWeight = map['cache_read_weight'];
  if (rawWeight is! num || !rawWeight.isFinite) {
    throw ImpactFactorError('cache_read_weight must be a finite number (0 to 1).');
  }
  final weight = rawWeight.toDouble();
  if (weight < 0.0 || weight > 1.0) {
    throw ImpactFactorError('cache_read_weight must be between 0.0 and 1.0.');
  }

  final basis = _requireCleanText(
    map['workload_basis'],
    field: 'workload_basis',
    maxLen: _maxBasisChars,
    multiline: true,
  );

  final rawSources = map['sources'];
  if (rawSources is! List || rawSources.isEmpty) {
    throw ImpactFactorError('sources must be a non-empty list.');
  }
  if (rawSources.length > _maxSources) {
    throw ImpactFactorError('sources must contain at most $_maxSources entries.');
  }
  final sources = <ImpactSource>[];
  for (var i = 0; i < rawSources.length; i++) {
    final item = rawSources[i];
    if (item is! Map) {
      throw ImpactFactorError('sources[$i] must be an object.');
    }
    final sm = Map<String, Object?>.from(item);
    final name = _requireCleanText(
      sm['name'],
      field: 'sources[$i].name',
      maxLen: _maxSourceNameChars,
    );
    final url = _requireHttpsUrl(sm['url'], field: 'sources[$i].url');
    final pubDate = _requireCleanText(
      sm['published_date'],
      field: 'sources[$i].published_date',
      maxLen: _maxDateChars,
    );
    final scope = _requireCleanText(
      sm['scope_note'],
      field: 'sources[$i].scope_note',
      maxLen: _maxScopeNoteChars,
      multiline: true,
    );
    sources.add(
      ImpactSource(
        name: name,
        url: url,
        publishedDate: pubDate,
        scopeNote: scope,
      ),
    );
  }

  return ImpactFactorTable(
    schemaVersion: impactFactorsSchemaVersion,
    version: version,
    updatedAt: updatedAt,
    energyUnit: expectedEnergyUnit,
    waterUnit: expectedWaterUnit,
    energyWhPer1k: energy,
    directWaterMlPer1k: directWater,
    indirectWaterMlPer1k: indirectWater,
    cacheReadWeight: weight,
    workloadBasis: basis,
    sources: List<ImpactSource>.unmodifiable(sources),
  );
}

String _requireCleanText(
  Object? raw, {
  required String field,
  required int maxLen,
  bool multiline = false,
}) {
  if (raw is! String) {
    throw ImpactFactorError('$field must be a string.');
  }
  final clean = sanitizeText(raw, maxLen, multiline: multiline).trim();
  if (clean.isEmpty) {
    throw ImpactFactorError('$field must not be empty.');
  }
  return clean;
}

String _requireHttpsUrl(Object? raw, {required String field}) {
  if (raw is! String) {
    throw ImpactFactorError('$field must be an https:// URL.');
  }
  final trimmed = raw.trim();
  if (trimmed.isEmpty ||
      trimmed.length > _maxUrlChars ||
      _controlCharsRe.hasMatch(trimmed)) {
    throw ImpactFactorError('$field must be a valid https:// URL (<= $_maxUrlChars chars).');
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
    throw ImpactFactorError('$field must use https:// with a valid host.');
  }
  return trimmed;
}

ImpactRange _requireRange(
  Object? raw, {
  required String field,
  required double maxVal,
}) {
  if (raw is! Map) {
    throw ImpactFactorError('$field must be an object with low, mid, and high.');
  }
  double readPart(String key) {
    final v = raw[key];
    if (v is! num || !v.isFinite) {
      throw ImpactFactorError('$field.$key must be a finite number.');
    }
    final d = v.toDouble();
    if (d < 0 || d > maxVal) {
      throw ImpactFactorError('$field.$key must be between 0 and $maxVal.');
    }
    return d;
  }

  final low = readPart('low');
  final mid = readPart('mid');
  final high = readPart('high');
  if (!(low <= mid && mid <= high)) {
    throw ImpactFactorError('$field must satisfy low <= mid <= high.');
  }
  return ImpactRange(low: low, mid: mid, high: high);
}

String _fmtExact(double v) {
  final rounded = double.parse(v.toStringAsFixed(6));
  if (rounded == 0) return '0';
  final s = rounded.toStringAsFixed(6);
  return s.replaceFirst(RegExp(r'\.?0+$'), '');
}

String _fmtRangeExact(ImpactRange r) =>
    '${_fmtExact(r.low)} / ${_fmtExact(r.mid)} / ${_fmtExact(r.high)}';

bool _sameRange(ImpactRange a, ImpactRange b) =>
    ImpactRange._round(a.low) == ImpactRange._round(b.low) &&
    ImpactRange._round(a.mid) == ImpactRange._round(b.mid) &&
    ImpactRange._round(a.high) == ImpactRange._round(b.high);

double _roundWeight(double w) => double.parse(w.toStringAsFixed(4));

/// Produce plain-text diff lines comparing exact persisted values of [current] and [candidate].
List<String> diffImpactFactors(
  ImpactFactorTable current,
  ImpactFactorTable candidate,
) {
  final lines = <String>[];
  if (current.version != candidate.version) {
    lines.add('version: ${current.version} -> ${candidate.version}');
  }
  if (current.updatedAt != candidate.updatedAt) {
    lines.add('updated_at: ${current.updatedAt} -> ${candidate.updatedAt}');
  }
  if (!_sameRange(current.energyWhPer1k, candidate.energyWhPer1k)) {
    lines.add(
      'energy (Wh/1k): ${_fmtRangeExact(current.energyWhPer1k)} -> '
      '${_fmtRangeExact(candidate.energyWhPer1k)}',
    );
  }
  if (!_sameRange(current.directWaterMlPer1k, candidate.directWaterMlPer1k)) {
    lines.add(
      'direct water (mL/1k): ${_fmtRangeExact(current.directWaterMlPer1k)} -> '
      '${_fmtRangeExact(candidate.directWaterMlPer1k)}',
    );
  }
  if (!_sameRange(current.indirectWaterMlPer1k, candidate.indirectWaterMlPer1k)) {
    lines.add(
      'indirect water (mL/1k): ${_fmtRangeExact(current.indirectWaterMlPer1k)} -> '
      '${_fmtRangeExact(candidate.indirectWaterMlPer1k)}',
    );
  }
  if (_roundWeight(current.cacheReadWeight) != _roundWeight(candidate.cacheReadWeight)) {
    lines.add(
      'cache_read_weight: ${_fmtExact(_roundWeight(current.cacheReadWeight))} -> '
      '${_fmtExact(_roundWeight(candidate.cacheReadWeight))}',
    );
  }
  if (current.workloadBasis != candidate.workloadBasis) {
    lines.add('workload_basis: updated');
  }

  final curUrls = {for (final s in current.sources) s.url: s};
  final nextUrls = {for (final s in candidate.sources) s.url: s};
  for (final s in candidate.sources) {
    final prev = curUrls[s.url];
    if (prev == null) {
      lines.add('+ source: ${s.name} (${s.url})');
    } else if (prev.name != s.name ||
        prev.publishedDate != s.publishedDate ||
        prev.scopeNote != s.scopeNote) {
      lines.add('~ source: ${s.name} (${s.url})');
    }
  }
  for (final s in current.sources) {
    if (!nextUrls.containsKey(s.url)) {
      lines.add('- source: ${s.name} (${s.url})');
    }
  }
  return lines;
}

ImpactFactorTable _decodeTableBytes(Uint8List bytes) {
  final String text;
  try {
    text = utf8.decode(bytes);
  } on FormatException catch (e) {
    throw ImpactFactorError('Invalid UTF-8 in factor table: ${e.message}');
  }
  return parseImpactFactorJson(text);
}

ImpactFactorTable? _readSafeTableFile(String path, {required int uid}) {
  final info = fileIdentity(path, noFollow: true);
  if (info == null) return null;
  if ((info.mode & 0xf000) != 0x8000 ||
      info.uid != uid ||
      (info.mode & 0x12) != 0 ||
      info.size > impactFactorsMaxBytes) {
    throw ImpactFactorError(
      'Refusing $path: must be a regular file owned by you, <= 64 KiB, '
      'and not writable by others.',
    );
  }
  final bytes = readRegularBytes(
    path,
    maxBytes: impactFactorsMaxBytes,
    follow: false,
    requireOwner: uid == fileOwnerUid,
  );
  if (bytes == null) {
    throw ImpactFactorError('Could not read $path safely.');
  }
  return _decodeTableBytes(bytes);
}

/// Read the active impact factor table, falling back safely to built-in defaults
/// on missing, corrupt, or unsafe files.
({
  ImpactFactorTable table,
  bool isCustom,
  bool canRollback,
  String? problem,
}) readImpactFactors({
  String? configDir,
  Map<String, String>? environment,
  int? expectedUid,
}) {
  final uid = expectedUid ?? fileOwnerUid;
  final dir = configDir ?? p.dirname(defaultConfigPath(environment: environment));
  final path = p.join(dir, impactFactorsFileName);
  final prevPath = p.join(dir, impactFactorsPrevFileName);

  bool canRollback = false;
  try {
    canRollback = _readSafeTableFile(prevPath, uid: uid) != null;
  } on ImpactFactorError {
    canRollback = false;
  }

  final folderInfo = fileIdentity(dir, noFollow: true);
  if (folderInfo == null) {
    if (FileSystemEntity.typeSync(dir, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return (
        table: defaultImpactFactorTable(),
        isCustom: false,
        canRollback: false,
        problem: null,
      );
    }
    return (
      table: defaultImpactFactorTable(),
      isCustom: false,
      canRollback: false,
      problem: 'Settings folder $dir cannot be verified; using built-in factors.',
    );
  }
  if ((folderInfo.mode & 0xf000) != 0x4000 ||
      folderInfo.uid != uid ||
      (folderInfo.mode & 0x12) != 0) {
    return (
      table: defaultImpactFactorTable(),
      isCustom: false,
      canRollback: false,
      problem: 'Settings folder $dir is unsafe; using built-in factors.',
    );
  }

  final fileType = FileSystemEntity.typeSync(path, followLinks: false);
  if (fileType == FileSystemEntityType.notFound) {
    return (
      table: defaultImpactFactorTable(),
      isCustom: false,
      canRollback: canRollback,
      problem: null,
    );
  }

  try {
    final table = _readSafeTableFile(path, uid: uid);
    if (table == null) {
      return (
        table: defaultImpactFactorTable(),
        isCustom: false,
        canRollback: canRollback,
        problem: 'Could not read $path; using built-in factors.',
      );
    }
    return (
      table: table,
      isCustom: true,
      canRollback: canRollback,
      problem: null,
    );
  } on ImpactFactorError catch (e) {
    return (
      table: defaultImpactFactorTable(),
      isCustom: false,
      canRollback: canRollback,
      problem: '${e.message} Using built-in factors.',
    );
  }
}

/// Safely load and validate a user-chosen local JSON factor file (`O_NOFOLLOW`,
/// regular file, own UID, `<= 64 KiB`).
ImpactFactorTable loadImpactFactorFileForImport(
  String filePath, {
  int? expectedUid,
}) {
  final trimmed = filePath.trim();
  if (trimmed.isEmpty) {
    throw ImpactFactorError('Enter a path to a saved factor JSON file.');
  }
  final uid = expectedUid ?? fileOwnerUid;
  final info = fileIdentity(trimmed, noFollow: true);
  if (info == null) {
    if (FileSystemEntity.typeSync(trimmed, followLinks: false) ==
        FileSystemEntityType.notFound) {
      throw ImpactFactorError('File not found: $trimmed');
    }
    throw ImpactFactorError('Cannot access file: $trimmed');
  }
  if ((info.mode & 0xf000) == 0xa000) {
    throw ImpactFactorError('Refusing symbolic link: $trimmed');
  }
  if ((info.mode & 0xf000) != 0x8000) {
    throw ImpactFactorError('Not a regular file: $trimmed');
  }
  if (info.uid != uid) {
    throw ImpactFactorError('File belongs to another user: $trimmed');
  }
  if (info.size > impactFactorsMaxBytes) {
    throw ImpactFactorError('File exceeds the 64 KiB size limit.');
  }
  final bytes = readRegularBytes(
    trimmed,
    maxBytes: impactFactorsMaxBytes,
    follow: false,
    requireOwner: uid == fileOwnerUid,
  );
  if (bytes == null) {
    throw ImpactFactorError('Could not read file: $trimmed');
  }
  return _decodeTableBytes(bytes);
}

String _ensureSafeConfigDir(String dir, int uid) {
  final existing = fileIdentity(dir, noFollow: true);
  if (existing == null) {
    try {
      Directory(p.dirname(dir)).createSync(recursive: true);
      makePrivateFolder(dir);
    } on FileSystemException catch (e) {
      throw ImpactFactorError(
        'Could not create settings folder: ${e.osError?.message ?? e.message}',
      );
    }
  }
  final info = fileIdentity(dir, noFollow: true);
  if (info == null ||
      (info.mode & 0xf000) != 0x4000 ||
      info.uid != uid ||
      (info.mode & 0x12) != 0) {
    throw ImpactFactorError('Settings folder $dir is unsafe.');
  }
  return dir;
}

/// Atomically persist [next] as `impact_factors.json` (`0600`), backing up the
/// previously active table to `impact_factors.prev.json` for rollback.
///
/// Reapplying an identical table is a no-op so the existing rollback point is
/// preserved. Writes are serialized via `impact_factors.lock`, and `prev` is
/// promoted only after `active` succeeds so a failed Apply never destroys the
/// previous backup.
ImpactFactorTable applyImpactFactors(
  ImpactFactorTable next, {
  String? configDir,
  Map<String, String>? environment,
  int? expectedUid,
  void Function()? beforeActiveWriteForTest,
  void Function()? beforePrevPublishForTest,
}) {
  final uid = expectedUid ?? fileOwnerUid;
  final dir = _ensureSafeConfigDir(
    configDir ?? p.dirname(defaultConfigPath(environment: environment)),
    uid,
  );
  final lockPath = p.join(dir, 'impact_factors.lock');
  try {
    return withFileLock(lockPath, () {
      final current = readImpactFactors(
        configDir: dir,
        environment: environment,
        expectedUid: uid,
      ).table;
      if (diffImpactFactors(current, next).isEmpty) {
        return current;
      }

      final prevPath = p.join(dir, impactFactorsPrevFileName);
      final activePath = p.join(dir, impactFactorsFileName);
      final hadActiveFile = File(activePath).existsSync();
      final rand = Random.secure().nextInt(0x7fffffff).toRadixString(16);
      final prevTemp = p.join(dir, '.$impactFactorsPrevFileName.$pid.$rand.tmp');
      final origTemp = p.join(dir, '.$impactFactorsFileName.orig.$pid.$rand.tmp');
      var activeReplaced = false;
      try {
        // Preserve raw bytes of activePath separately so even a corrupt active
        // file is restored byte-for-byte if backup publication fails.
        if (hadActiveFile) {
          final rawOrig = readRegularBytes(
            activePath,
            maxBytes: impactFactorsMaxBytes,
            follow: false,
            requireOwner: uid == fileOwnerUid,
          );
          if (rawOrig == null) {
            throw ImpactFactorError('Could not read existing $activePath safely.');
          }
          atomicPrivateWriteBytes(origTemp, rawOrig, privateFolder: true);
        }
        // Write and fsync the parsed backup before replacing activePath.
        atomicPrivateWrite(prevTemp, current.toPrettyJson(), privateFolder: true);
        beforeActiveWriteForTest?.call();
        atomicPrivateWrite(activePath, next.toPrettyJson(), privateFolder: true);
        activeReplaced = true;
        beforePrevPublishForTest?.call();
        File(prevTemp).renameSync(prevPath);
      } on FileSystemException catch (e) {
        if (activeReplaced) {
          try {
            if (hadActiveFile && File(origTemp).existsSync()) {
              File(origTemp).renameSync(activePath);
            } else if (!hadActiveFile && File(activePath).existsSync()) {
              File(activePath).deleteSync();
            }
          } on FileSystemException {
            // Best-effort rollback of activePath.
          }
        }
        throw ImpactFactorError(
          'Could not save factor table: ${e.osError?.message ?? e.message}',
        );
      } finally {
        for (final tmpPath in [prevTemp, origTemp]) {
          final leftover = File(tmpPath);
          if (leftover.existsSync()) {
            try {
              leftover.deleteSync();
            } on FileSystemException {
              // Already renamed or cleaned up.
            }
          }
        }
      }
      return next;
    });
  } on ImpactFactorError {
    rethrow;
  } on FileSystemException catch (e) {
    throw ImpactFactorError(
      'Could not lock factor table: ${e.osError?.message ?? e.message}',
    );
  }
}

/// Restore `impact_factors.prev.json` into `impact_factors.json` and remove the backup.
ImpactFactorTable rollbackImpactFactors({
  String? configDir,
  Map<String, String>? environment,
  int? expectedUid,
}) {
  final uid = expectedUid ?? fileOwnerUid;
  final dir = _ensureSafeConfigDir(
    configDir ?? p.dirname(defaultConfigPath(environment: environment)),
    uid,
  );
  final lockPath = p.join(dir, 'impact_factors.lock');
  try {
    return withFileLock(lockPath, () {
      final prevPath = p.join(dir, impactFactorsPrevFileName);
      final activePath = p.join(dir, impactFactorsFileName);
      final prev = _readSafeTableFile(prevPath, uid: uid);
      if (prev == null) {
        throw ImpactFactorError('No previous factor table is available to restore.');
      }
      try {
        atomicPrivateWrite(activePath, prev.toPrettyJson(), privateFolder: true);
        File(prevPath).deleteSync();
      } on FileSystemException catch (e) {
        throw ImpactFactorError(
          'Could not roll back factor table: ${e.osError?.message ?? e.message}',
        );
      }
      return prev;
    });
  } on ImpactFactorError {
    rethrow;
  } on FileSystemException catch (e) {
    throw ImpactFactorError(
      'Could not lock factor table: ${e.osError?.message ?? e.message}',
    );
  }
}

/// Remove custom `impact_factors.json` (saving it to `impact_factors.prev.json`)
/// so the built-in default factor table becomes active again.
ImpactFactorTable resetImpactFactors({
  String? configDir,
  Map<String, String>? environment,
  int? expectedUid,
}) {
  final uid = expectedUid ?? fileOwnerUid;
  final dir = _ensureSafeConfigDir(
    configDir ?? p.dirname(defaultConfigPath(environment: environment)),
    uid,
  );
  final lockPath = p.join(dir, 'impact_factors.lock');
  try {
    return withFileLock(lockPath, () {
      final activePath = p.join(dir, impactFactorsFileName);
      final prevPath = p.join(dir, impactFactorsPrevFileName);
      final snap = readImpactFactors(
        configDir: dir,
        environment: environment,
        expectedUid: uid,
      );
      try {
        if (snap.isCustom) {
          atomicPrivateWrite(prevPath, snap.table.toPrettyJson(), privateFolder: true);
        }
        final activeFile = File(activePath);
        if (activeFile.existsSync()) {
          activeFile.deleteSync();
        }
      } on FileSystemException catch (e) {
        throw ImpactFactorError(
          'Could not reset factor table: ${e.osError?.message ?? e.message}',
        );
      }
      return defaultImpactFactorTable();
    });
  } on ImpactFactorError {
    rethrow;
  } on FileSystemException catch (e) {
    throw ImpactFactorError(
      'Could not lock factor table: ${e.osError?.message ?? e.message}',
    );
  }
}

/// Estimate datacenter energy and direct/indirect water scenario ranges from
/// `stats['totals']` using [factors].
///
/// Reasoning tokens are NOT added on top of `output_tokens` to prevent double
/// counting. Uncovered tasks (without reported tokens) are excluded.
ImpactEstimate estimateImpact(
  Map<String, Object?> totals,
  ImpactFactorTable factors,
) {
  int readNonNegInt(String key) {
    final v = totals[key];
    if (v is num && v.isFinite && v > 0) return v.toInt();
    return 0;
  }

  final totalWorks = readNonNegInt('works');
  final coveredWorks = readNonNegInt('works_with_tokens');
  final inTok = readNonNegInt('input_tokens');
  final outTok = readNonNegInt('output_tokens');
  final cacheReadTok = readNonNegInt('cache_read_tokens');
  final cacheWriteTok = readNonNegInt('cache_write_tokens');
  final reasoningTok = readNonNegInt('reasoning_tokens');

  final activeTokens =
      inTok +
      outTok +
      cacheWriteTok +
      (cacheReadTok * factors.cacheReadWeight).round();
  final k = activeTokens / 1000.0;

  ImpactRange scale(ImpactRange r) => ImpactRange(
    low: r.low * k,
    mid: r.mid * k,
    high: r.high * k,
  );

  return ImpactEstimate(
    coveredWorks: coveredWorks,
    totalWorks: totalWorks,
    activeTokens: activeTokens,
    cacheReadTokens: cacheReadTok,
    cacheWriteTokens: cacheWriteTok,
    reasoningTokens: reasoningTok,
    energyWh: scale(factors.energyWhPer1k),
    directWaterMl: scale(factors.directWaterMlPer1k),
    indirectWaterMl: scale(factors.indirectWaterMlPer1k),
    factorVersion: factors.version,
    factorUpdatedAt: factors.updatedAt,
  );
}
