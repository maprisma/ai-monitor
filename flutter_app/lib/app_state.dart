import 'dart:convert';
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:maprisma_ai_monitor_core/maprisma_ai_monitor_core.dart';
import 'package:maprisma_core_kit/skin.dart';

import 'i18n.dart';
import 'window.dart';

/// Window during which recently logged/updated non-manual data counts as "receiving".
const int receivingDataWindowSec = 300;

/// Main top-level tabs matching the Omarchy plugin (`1`–`5`).
enum MonitorTab { map, today, history, stats, analyze }

/// One topic row shown in Settings → Topics, keyed by UTF-8 hex [id].
typedef TopicRow = ({
  String id,
  String topic,
  String key,
  int works,
  bool muted,
});

/// Central controller for Maprisma AI Monitor.
///
/// Privacy & performance discipline:
/// - `detectAgents()` runs ONLY while [windowActive] is true (at open, explicit
///   refresh, connect/disconnect/undo, and at most every 60 s while open).
/// - DB/WAL/config mtime polling runs every 2 s while [windowActive] is true.
/// - `autoCloseOrphans()` runs on startup and at most every 60 s while live works exist.
/// - All inline confirm prompts are centrally cleared on navigation/refresh (Known Low #4).
class AppState extends ChangeNotifier {
  AppState({
    String? dataDir,
    String? configPath,
    String? home,
    Map<String, String>? environment,
    List<String>? serverCommandOverride,
    this.enableTimers = true,
    this.persistUiPrefs = true,
    int Function()? clock,
    AiMonitorI18n? i18n,
  }) : _dataDir = dataDir,
       _configPath = configPath,
       _home = home,
       _environment = environment,
       _serverCommandOverride = serverCommandOverride,
       _clock = clock,
       i18n = i18n ?? AiMonitorI18n();

  final String? _dataDir;
  final String? _configPath;
  final String? _home;
  final Map<String, String>? _environment;
  final List<String>? _serverCommandOverride;
  final bool enableTimers;
  final bool persistUiPrefs;
  final int Function()? _clock;
  final AiMonitorI18n i18n;

  Store? _store;
  String? storeError;

  // Navigation & overlays
  MonitorTab tab = MonitorTab.map;
  bool settingsOpen = false;
  bool helpOpen = false;
  String? selectedAgentId;
  bool guideOpen = false;

  // Inline confirm prompts (cleared centrally on navigation/external updates — Known Low #4)
  bool confirmClearAll = false;
  bool confirmReadHistory = false;
  bool confirmRetention = false;
  int? pendingRetentionDays;
  int pendingRetentionPruneCount = 0;
  String? confirmDeleteTopicHex;
  String? confirmDeleteGroupId;

  // Window visibility (agents are NEVER scanned while hidden/inactive)
  bool _windowVisible = true;
  bool _windowFocused = true;
  bool get windowActive => _windowVisible;
  bool get windowFocused => _windowFocused;

  // Data snapshots
  Map<String, Object?> today = const {'day': '', 'live': <Object?>[], 'done': <Object?>[]};
  Map<String, Object?> stats7 = const {
    'period': '7d',
    'totals': <String, Object?>{},
    'by_agent': <Object?>[],
    'by_topic': <Object?>[],
    'by_billing': <Object?>[],
    'daily': <Object?>[],
  };
  List<Map<String, Object?>> agents = const [];
  Map<String, BillingSetting> billing = const {};
  Map<String, bool> tokenCollection = const {};
  Map<String, AgentActivitySummary> agentActivity = const {};
  Set<String> _deadOwnerWorkIds = const {};
  Map<String, Map<String, Object?>> guides = {};

  bool isTokenCollectionEnabledFor(String agentId) =>
      tokenCollection[agentId] ?? true;

  // Settings & Topics state
  String experienceMode = defaultUiMode;
  bool get isDeveloperMode => experienceMode == 'developer';
  bool impactEstimatesOn = false;
  ImpactFactorTable impactFactors = defaultImpactFactorTable();
  bool impactFactorsCustom = false;
  bool impactFactorsCanRollback = false;
  String? impactFactorsProblem;
  String? impactMessage;
  bool impactError = false;
  int? retentionDays = defaultRetentionDays;
  bool allowAgentsReadHistory = false;
  String? settingsProblem;
  String? settingsMessage;
  bool settingsError = false;
  List<TopicRow> topics = const [];
  String? topicMessage;
  bool topicError = false;

  // Topic groups (task 07)
  TopicGroups topicGroups = TopicGroups.defaults();
  String? groupMessage;
  bool groupError = false;
  String? editingGroupId;

  /// Index of the rule being edited in the open group editor (`null` = adding).
  /// Ending the edit also forgets [editingRuleOld] (round 5).
  int? get editingRuleIndex => _editingRuleIndex;
  set editingRuleIndex(int? value) {
    _editingRuleIndex = value;
    if (value == null) editingRuleOld = null;
  }

  int? _editingRuleIndex;

  /// The edited rule as the editor showed it; sent with the update so a rule
  /// changed by the other app in the meantime is not overwritten (§9.4).
  ({String field, String match, String text})? editingRuleOld;

  static const int maxHistoryLoadedPages = 20;
  static const int maxHistoryLoadedWorks = maxHistoryLoadedPages * maxListWorks;

  // History page state
  int historyDays = 30;
  String? historyDay;
  String? historyTopic;
  String? historyAgent;
  String? historyGroup;
  String historyQuery = '';
  bool sortOpen = false;
  List<Map<String, Object?>> uncategorisedTopics = const [];
  List<Map<String, Object?>> historyDaysData = const [];
  List<Map<String, Object?>> _historyWorks = <Map<String, Object?>>[];
  int _historyLoadedPages = 1;
  String? _historyCursorStartedAt;
  String? _historyCursorId;
  int historyShownCount = 0;
  int historyTotalCount = 0;
  bool get historyTruncated => historyTotalCount > historyShownCount;
  bool get historyHasMore =>
      _historyCursorStartedAt != null &&
      _historyCursorId != null &&
      historyTotalCount > historyShownCount &&
      _historyLoadedPages < maxHistoryLoadedPages &&
      historyShownCount < maxHistoryLoadedWorks;
  int historySearchFocusTick = 0;
  List<String> knownTopics = const [];
  List<String> knownAgents = const [];

  // Stats page state
  String statsPeriod = '7d';
  String? statsGroup;

  /// Daily chart colouring: `agent` or `group` (remembered in the UI prefs).
  String statsColorBy = 'agent';

  /// Daily chart metric in Developer mode: `time`, `tokens`, or `cost`.
  String statsMetric = 'time';

  /// F12 screenshot shortcut: disabled by default, persisted in UI prefs.
  bool screenshotKey = false;

  /// Settings › App skin (`follow`, `native`, `synthwave`, `cozy`, `terminal`, `disco`, `zen`).
  String skinSetting = followSkin;
  Map<String, Object?> statsData = const {
    'period': '7d',
    'totals': <String, Object?>{},
    'by_agent': <Object?>[],
    'by_topic': <Object?>[],
    'by_billing': <Object?>[],
    'daily': <Object?>[],
  };

  // Analyze page state (read-only setup scan)
  SetupAnalysis? analysis;
  bool analysisLoaded = false;

  // Status feedback
  String? mapMessage;
  bool mapMessageError = false;
  String? mapWarning;
  bool undoAvailable = false;
  String? undoTargetAgent;
  String? undoTargetLabel;
  String? undoTargetAction;
  String? undoTargetAt;
  String? billingMessage;
  bool billingError = false;
  String? exportMessage;
  bool exportError = false;

  // Live clock
  int snapshotAtMs = DateTime.now().millisecondsSinceEpoch;
  int nowMs = DateTime.now().millisecondsSinceEpoch;

  // Polling bookkeeping
  Timer? _pollTimer;
  Timer? _clockTimer;
  String _lastFileStamp = '';
  String _lastSignature = '';
  DateTime? _lastAgentsDetect;
  DateTime? _lastSessionImport;
  DateTime? _lastOrphanCheck;
  int detectCallsCount = 0;

  String get resolvedDataDir =>
      _store?.dataDir ?? _dataDir ?? defaultDataDir(environment: _environment);

  List<Map<String, Object?>> get liveWorks =>
      (today['live'] as List? ?? const []).cast<Map<String, Object?>>();

  List<Map<String, Object?>> get doneToday =>
      (today['done'] as List? ?? const []).cast<Map<String, Object?>>();

  int get connectedCount => agents.where((a) => a['connected'] == true).length;

  int get _nowEpochSec => _clock != null
      ? _clock()
      : DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;

  int? _ageSeconds(Object? isoRaw) {
    if (isoRaw is! String || isoRaw.trim().isEmpty) return null;
    final parsed = DateTime.tryParse(isoRaw.trim());
    if (parsed == null) return null;
    return _nowEpochSec - (parsed.toUtc().millisecondsSinceEpoch ~/ 1000);
  }

  /// Whether AI Journal has an open task or received non-manual data from
  /// [agentId] within [receivingDataWindowSec] whose owner process is still alive.
  bool isAgentReceivingNow(String agentId) {
    final open = worksOfAgent(liveWorks, agentId);
    if (open.any((w) => !_deadOwnerWorkIds.contains((w['id'] ?? '').toString()))) {
      return true;
    }
    final summary = agentActivity[agentId];
    if (summary == null) return false;
    final age = _ageSeconds(summary.lastReceivingAt);
    return age != null && age >= -60 && age <= receivingDataWindowSec;
  }

  /// Whether AI Journal has ever received non-manual data from [agentId].
  bool hasAgentReportedData(String agentId) =>
      (agentActivity[agentId]?.works ?? 0) > 0;

  /// Open tasks plus non-manual finished works received within [receivingDataWindowSec]
  /// whose owner process is still alive (or has no owner PID).
  List<Map<String, Object?>> get recentlyReceivedWorks {
    final out = <Map<String, Object?>>[];
    final seen = <String>{};
    for (final w in liveWorks) {
      final id = (w['id'] ?? '').toString();
      if (id.isNotEmpty && _deadOwnerWorkIds.contains(id)) continue;
      if (id.isNotEmpty && !seen.add(id)) continue;
      out.add(w);
    }
    for (final w in doneToday) {
      if (w['client'] == manualEntryClient) continue;
      final id = (w['id'] ?? '').toString();
      if (id.isNotEmpty && _deadOwnerWorkIds.contains(id)) continue;
      final age = _ageSeconds(w['updated_at'] ?? w['ended_at'] ?? w['started_at']);
      if (age == null || age < -60 || age > receivingDataWindowSec) continue;
      if (id.isNotEmpty && !seen.add(id)) continue;
      out.add(w);
    }
    return out;
  }

  bool get isReceivingData => recentlyReceivedWorks.isNotEmpty;

  int get receivingAgentsCount {
    final ids = <String>{
      for (final a in agents) (a['id'] ?? '').toString(),
      ...agentActivity.keys,
    }..remove('');
    var count = 0;
    for (final id in ids) {
      if (isAgentReceivingNow(id)) count++;
    }
    if (count == 0 && recentlyReceivedWorks.isNotEmpty) {
      return recentlyReceivedWorks.length;
    }
    return count;
  }

  int get reportingAgentsCount {
    var count = 0;
    for (final a in agents) {
      if (a['connected'] == true &&
          hasAgentReportedData((a['id'] ?? '').toString())) {
        count++;
      }
    }
    return count;
  }

  String formatAgeShort(Object? isoRaw) {
    final age = _ageSeconds(isoRaw);
    if (age == null || age < 60) return i18n.tr('dataJustReceived');
    if (age < 3600) return i18n.tr('dataAgoMin', [age ~/ 60]);
    if (age < 86400) return i18n.tr('dataAgoHour', [age ~/ 3600]);
    return i18n.tr('dataAgoDay', [age ~/ 86400]);
  }

  Map<String, Object?>? agentById(String? id) {
    if (id == null) return null;
    for (final a in agents) {
      if (a['id'] == id) return a;
    }
    return null;
  }

  static MonitorTab? _parseMonitorTab(Object? raw) {
    if (raw is! String) return null;
    for (final value in MonitorTab.values) {
      if (value.name == raw) return value;
    }
    return null;
  }

  /// Initialize store, run startup orphan close & prune, load initial snapshot.
  void init() {
    MonitorTab? savedTab;
    if (persistUiPrefs) {
      final prefs = AppUiPrefs.read(_environment);
      final savedLang = prefs['language'];
      if (savedLang is String && savedLang.isNotEmpty) {
        i18n.setLanguage(savedLang);
      }
      final colorBy = prefs['stats_color_by'];
      if (colorBy == 'group' || colorBy == 'agent') statsColorBy = colorBy as String;
      final metric = prefs['stats_metric'];
      if (metric == 'time' || metric == 'tokens' || metric == 'cost') {
        statsMetric = metric as String;
      }
      screenshotKey = prefs['screenshot_key'] == true;
      final rawSkin = prefs[skinKey];
      skinSetting = normalizeAppSkin(rawSkin is String ? rawSkin : null);
      savedTab = _parseMonitorTab(prefs['last_tab']);
    }

    _tryOpenStore(runStartupMaintenance: true);

    _reloadWorkData(forcePageRefresh: true);
    _reloadSettingsAndTopics();
    if (_windowFocused) {
      refreshAgents(force: true);
    }
    final hasHistory = ((stats7['totals'] as Map?)?['works'] as num?)?.toInt() ?? 0;
    if (savedTab != null &&
        (connectedCount > 0 || hasHistory > 0 || topics.isNotEmpty)) {
      tab = savedTab;
      if (savedTab == MonitorTab.history) _reloadHistory();
      if (savedTab == MonitorTab.stats) _reloadStats();
      if (savedTab == MonitorTab.analyze) _reloadAnalysis();
    }
    _lastFileStamp = _computeFileStamp();

    if (enableTimers) {
      _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) => _onPollTick());
      _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) => _onClockTick());
    }
    notifyListeners();
  }

  void _tryOpenStore({bool runStartupMaintenance = false}) {
    if (_store != null) return;
    try {
      _store = openStore(
        dataDir: _dataDir,
        configPath: _configPath,
        environment: _environment,
        clock: _clock,
      );
      storeError = null;
    } on StoreError catch (e) {
      storeError = e.message;
      return;
    }
    if (runStartupMaintenance) {
      try {
        _store!.autoCloseOrphans();
        _lastOrphanCheck = DateTime.now();
      } on StoreError {
        // Non-fatal: store is open; retry on next orphan check.
      }
      try {
        _store!.prune();
      } on StoreError {
        // Non-fatal: store is open.
      }
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _clockTimer?.cancel();
    _store?.close();
    _store = null;
    super.dispose();
  }

  /// Clear all open inline confirmation prompts (Known Low #4).
  void clearConfirmPrompts() {
    confirmClearAll = false;
    confirmReadHistory = false;
    confirmRetention = false;
    pendingRetentionDays = null;
    pendingRetentionPruneCount = 0;
    confirmDeleteTopicHex = null;
    confirmDeleteGroupId = null;
  }

  void setWindowActive(bool active) =>
      setWindowState(visible: active, focused: active);

  void setWindowState({required bool visible, required bool focused}) {
    final effectiveFocused = visible && focused;
    if (_windowVisible == visible && _windowFocused == effectiveFocused) return;
    final becameVisible = !_windowVisible && visible;
    final becameFocused = !_windowFocused && effectiveFocused;
    _windowVisible = visible;
    _windowFocused = effectiveFocused;
    if (!visible) {
      clearConfirmPrompts();
    } else {
      if (becameVisible) {
        nowMs = DateTime.now().millisecondsSinceEpoch;
        _lastOrphanCheck = null;
        _onPollTick(forceReload: true);
      }
      if (becameFocused) {
        refreshAgents(force: false);
      }
    }
    notifyListeners();
  }

  /// Leaving or opening Settings closes the group/rule editors, so a later
  /// editor never starts in a stale edit mode (round 3, finding 1).
  void _closeGroupEditors() {
    editingGroupId = null;
    editingRuleIndex = null;
    editingRuleOld = null;
  }

  void setTab(MonitorTab next) {
    tab = next;
    if (persistUiPrefs) {
      AppUiPrefs.update((p) => p['last_tab'] = next.name, _environment);
    }
    if (settingsOpen) _closeGroupEditors();
    settingsOpen = false;
    helpOpen = false;
    sortOpen = false;
    historyMessage = null;
    clearConfirmPrompts();
    if (next == MonitorTab.history) _reloadHistory();
    if (next == MonitorTab.stats) _reloadStats();
    if (next == MonitorTab.analyze && !analysisLoaded) _reloadAnalysis();
    notifyListeners();
  }

  void openSettings() {
    helpOpen = false;
    if (!settingsOpen) _closeGroupEditors();
    settingsOpen = true;
    settingsMessage = null;
    topicMessage = null;
    groupMessage = null;
    clearConfirmPrompts();
    _reloadSettingsAndTopics();
    notifyListeners();
  }

  void openHelp() {
    if (settingsOpen) _closeGroupEditors();
    settingsOpen = false;
    helpOpen = true;
    clearConfirmPrompts();
    notifyListeners();
  }

  /// Step back one level (Esc / Backspace). Returns `true` if handled internally.
  bool goBack() {
    if (helpOpen) {
      helpOpen = false;
      clearConfirmPrompts();
      notifyListeners();
      return true;
    }
    if (settingsOpen) {
      // §8.15: Esc first cancels an open confirmation or editor of the topic
      // groups, then leaves Settings.
      if (confirmDeleteGroupId != null) {
        confirmDeleteGroupId = null;
        notifyListeners();
        return true;
      }
      if (editingRuleIndex != null) {
        editingRuleIndex = null;
        notifyListeners();
        return true;
      }
      if (editingGroupId != null) {
        editingGroupId = null;
        notifyListeners();
        return true;
      }
      settingsOpen = false;
      _closeGroupEditors();
      clearConfirmPrompts();
      notifyListeners();
      return true;
    }
    if (tab == MonitorTab.history && sortOpen) {
      sortOpen = false;
      notifyListeners();
      return true;
    }
    if (tab == MonitorTab.map && selectedAgentId != null) {
      selectedAgentId = null;
      guideOpen = false;
      billingMessage = null;
      notifyListeners();
      return true;
    }
    return false;
  }

  bool get hasSidePage =>
      helpOpen ||
      settingsOpen ||
      (tab == MonitorTab.history && sortOpen) ||
      (tab == MonitorTab.map && selectedAgentId != null);

  void selectAgent(String? id) {
    selectedAgentId = id;
    guideOpen = false;
    billingMessage = null;
    if (id != null) {
      final a = agentById(id);
      if (a != null && a['mode'] == 'manual') {
        ensureGuide(id);
      }
    }
    notifyListeners();
  }

  void toggleGuide(String agentId) {
    guideOpen = !guideOpen;
    if (guideOpen) ensureGuide(agentId);
    notifyListeners();
  }

  Map<String, Object?>? ensureGuide(String agentId) {
    if (guides.containsKey(agentId)) return guides[agentId];
    try {
      final g = agentGuide(
        agentId,
        home: _home,
        environment: _environment,
        serverCommandOverride: _serverCommandOverride,
      );
      guides[agentId] = g;
      return g;
    } on ConnectError {
      return null;
    }
  }

  // ------------------------------------------------------------------ Polling

  String _computeFileStamp() {
    final s = _store;
    final parts = <String>[];
    if (s != null) {
      for (final path in [s.dbPath, '${s.dbPath}-wal']) {
        final st = FileStat.statSync(path);
        parts.add('${st.modified.microsecondsSinceEpoch}:${st.size}');
      }
    }
    final cfgPath = _configPath ?? defaultConfigPath(environment: _environment);
    final cst = FileStat.statSync(cfgPath);
    parts.add('${cst.modified.microsecondsSinceEpoch}:${cst.size}');
    return parts.join('|');
  }

  /// Run one poll tick now (tests): reloads when the files changed.
  @visibleForTesting
  void pollNow() => _onPollTick();

  void _onClockTick() {
    if (!_windowVisible || liveWorks.isEmpty) return;
    nowMs = DateTime.now().millisecondsSinceEpoch;
    notifyListeners();
  }

  void _onPollTick({bool forceReload = false}) {
    if (!_windowVisible) return;
    final now = DateTime.now();

    if (_store == null) {
      _tryOpenStore(runStartupMaintenance: true);
      if (_store != null) forceReload = true;
    }

    if (_store != null &&
        liveWorks.isNotEmpty &&
        (_lastOrphanCheck == null ||
            now.difference(_lastOrphanCheck!) >= const Duration(seconds: 60))) {
      _lastOrphanCheck = now;
      try {
        _store!.autoCloseOrphans();
      } on StoreError {
        // Ignore transient busy errors.
      }
    }

    var agentsRefreshed = false;
    if (_windowFocused &&
        (_lastAgentsDetect == null ||
            now.difference(_lastAgentsDetect!) >= const Duration(seconds: 60))) {
      refreshAgents(force: false);
      agentsRefreshed = true;
    }

    final stamp = _computeFileStamp();
    if (!forceReload && stamp == _lastFileStamp) {
      if (agentsRefreshed) notifyListeners();
      return;
    }
    _lastFileStamp = stamp;

    final prevSig = _lastSignature;
    String groupsSig() => jsonEncode([
      topicGroups.toJson(),
      topicGroups.newerVersion,
      topicGroups.isDefault,
    ]);
    final prevGroups = groupsSig();
    _reloadWorkData(forcePageRefresh: true);
    // §9.4: topic_groups changed from outside (our own writes update the file
    // stamp, so they never get here): open group/rule editors close.
    if (groupsSig() != prevGroups) _closeGroupEditors();
    _reloadSettingsAndTopics();
    if (_lastSignature != prevSig) {
      clearConfirmPrompts();
    }
    notifyListeners();
  }

  void _maybeImportSessions(Store s, {bool force = false}) {
    final now = DateTime.now();
    if (!force &&
        _lastSessionImport != null &&
        now.difference(_lastSessionImport!) < const Duration(seconds: 60)) {
      return;
    }
    _lastSessionImport = now;
    try {
      importLocalSessionUsage(s, homeDir: _home, environment: _environment);
    } on Object {
      // Session log import is best-effort and must never break UI reloads.
    }
  }

  void _reloadWorkData({
    required bool forcePageRefresh,
    bool forceSessionImport = false,
  }) {
    final s = _store;
    billing = readBilling(configPath: _configPath, environment: _environment);
    tokenCollection = readTokenCollection(
      configPath: _configPath,
      environment: _environment,
    );
    _reloadGroups();
    if (s == null) return;
    _maybeImportSessions(s, force: forceSessionImport);
    try {
      today = todayReport(s);
      stats7 = statsReport(s, period: '7d');
      agentActivity = s.agentActivitySummary();
      _deadOwnerWorkIds = s.deadOwnerWorkIds([
        for (final w in liveWorks) (w['id'] ?? '').toString(),
        for (final w in doneToday) (w['id'] ?? '').toString(),
      ]);
      snapshotAtMs = DateTime.now().millisecondsSinceEpoch;
      nowMs = snapshotAtMs;
      storeError = null;
      _lastSignature = snapshotSignature(today: today, stats7: stats7);
      if (forcePageRefresh || tab == MonitorTab.history) _reloadHistory();
      if (forcePageRefresh || tab == MonitorTab.stats) _reloadStats();
    } on StoreError catch (e) {
      storeError = e.message;
    } on ReportError catch (e) {
      storeError = e.message;
    }
  }

  void _reloadGroups() {
    topicGroups = readTopicGroups(configPath: _configPath, environment: _environment);
    if (historyGroup != null && !topicGroups.knows(historyGroup!)) historyGroup = null;
    if (statsGroup != null && !topicGroups.knows(statsGroup!)) statsGroup = null;
    if (editingGroupId != null && topicGroups.byId(editingGroupId!) == null) {
      editingGroupId = null;
    }
    final editing = editingGroupId == null ? null : topicGroups.byId(editingGroupId!);
    if (editingRuleIndex != null &&
        (editing == null || editingRuleIndex! >= editing.rules.length)) {
      editingRuleIndex = null;
    }
    if (confirmDeleteGroupId != null &&
        topicGroups.byId(confirmDeleteGroupId!) == null) {
      confirmDeleteGroupId = null;
    }
  }

  void _reloadSettingsAndTopics() {
    _reloadGroups();
    tokenCollection = readTokenCollection(
      configPath: _configPath,
      environment: _environment,
    );
    experienceMode = uiMode(configPath: _configPath, environment: _environment);
    impactEstimatesOn = impactEstimatesEnabled(
      configPath: _configPath,
      environment: _environment,
    );
    final impactSnap = readImpactFactors(
      configDir: _configPath != null ? File(_configPath).parent.path : null,
      environment: _environment,
    );
    impactFactors = impactSnap.table;
    impactFactorsCustom = impactSnap.isCustom;
    impactFactorsCanRollback = impactSnap.canRollback;
    impactFactorsProblem = impactSnap.problem;
    final snap = readSettings(configPath: _configPath, environment: _environment);
    retentionDays = snap.retentionDays;
    allowAgentsReadHistory = snap.agentsReadHistory;
    settingsProblem = snap.problem;

    final mutedList = mutedTopicsFromConfig(
      configPath: _configPath,
      environment: _environment,
    );
    final mutedSet = mutedList.toSet();
    final countsByKey = <String, ({String topic, int works})>{};
    final s = _store;
    if (s != null) {
      try {
        for (final row in s.topicCounts()) {
          final key = row['key'] as String;
          final rawTopic = (row['topic'] ?? defaultTopic).toString();
          final display = rawTopic.isEmpty ? defaultTopic : rawTopic;
          countsByKey[key] = (
            topic: display,
            works: (row['works'] as num?)?.toInt() ?? 0,
          );
        }
      } on StoreError {
        // Keep empty list on transient store error.
      }
    }
    final allKeys = <String>{...countsByKey.keys, ...mutedSet}.toList()..sort();
    topics = allKeys.map((key) {
      final kept = countsByKey[key];
      return (
        id: topicKeyToHex(key),
        topic: kept?.topic ?? key,
        key: key,
        works: kept?.works ?? 0,
        muted: mutedSet.contains(key),
      );
    }).toList();
    if (confirmDeleteTopicHex != null &&
        !topics.any((t) => t.id == confirmDeleteTopicHex && t.works > 0)) {
      confirmDeleteTopicHex = null;
    }
  }

  void _reloadHistory({bool resetPagination = false}) {
    final s = _store;
    if (s == null) return;
    if (resetPagination) {
      _historyLoadedPages = 1;
    }
    try {
      final trimmedQuery = historyQuery.trim();
      final queryArg = trimmedQuery.isEmpty ? null : trimmedQuery;
      final pagesToFetch = _historyLoadedPages.clamp(1, maxHistoryLoadedPages);
      final collected = <Map<String, Object?>>[];
      final seenIds = <String>{};
      String? cursorStartedAt;
      String? cursorId;
      var hasNextPage = false;

      for (var page = 0; page < pagesToFetch; page++) {
        final rows = s.list(
          days: historyDays,
          day: historyDay,
          topic: historyTopic,
          agent: historyAgent,
          group: historyGroup,
          query: queryArg,
          status: 'all',
          limit: maxListWorks,
          beforeStartedAt: cursorStartedAt,
          beforeId: cursorId,
        );
        for (final row in rows) {
          final id = (row['id'] ?? '').toString();
          if (id.isNotEmpty && !seenIds.add(id)) continue;
          collected.add(row);
        }
        if (rows.length < maxListWorks) {
          cursorStartedAt = null;
          cursorId = null;
          hasNextPage = false;
          break;
        }
        final last = rows.last;
        final nextStarted = last['started_at']?.toString();
        final nextId = last['id']?.toString();
        if (nextStarted == null ||
            nextStarted.isEmpty ||
            nextId == null ||
            nextId.isEmpty) {
          cursorStartedAt = null;
          cursorId = null;
          hasNextPage = false;
          break;
        }
        cursorStartedAt = nextStarted;
        cursorId = nextId;
        hasNextPage = true;
      }

      _historyWorks = collected;
      _historyCursorStartedAt = hasNextPage ? cursorStartedAt : null;
      _historyCursorId = hasNextPage ? cursorId : null;
      historyDaysData = groupHistoryWorksByDay(
        _historyWorks,
        exactDay: historyDay,
        nowTs: nowMs ~/ 1000,
      );
      final shown = _historyWorks.length;
      historyShownCount = shown;
      try {
        historyTotalCount = s.countWorks(
          days: historyDays,
          day: historyDay,
          topic: historyTopic,
          agent: historyAgent,
          group: historyGroup,
          query: queryArg,
        );
      } on Object {
        historyTotalCount = shown;
      }
      // §8.14: Sort now lists the uncategorised topics of all time.
      final uncat = s.report(
        days: null,
        groupBy: 'topic',
        group: uncategorisedGroupId,
      );
      uncategorisedTopics = (uncat['groups'] as List? ?? const [])
          .cast<Map<String, Object?>>();
      if (uncategorisedTopics.isEmpty) sortOpen = false;
      knownTopics = collectFilterValues(historyDaysData, 'topic', knownTopics);
      knownAgents = collectFilterValues(historyDaysData, 'agent', knownAgents);
    } on Object {
      // Keep prior view on transient busy error.
    }
  }

  /// Append the next cursor page of History entries using the active filters.
  void loadMoreHistory() {
    final s = _store;
    final beforeStartedAt = _historyCursorStartedAt;
    final beforeId = _historyCursorId;
    if (s == null ||
        beforeStartedAt == null ||
        beforeId == null ||
        !historyHasMore ||
        _historyLoadedPages >= maxHistoryLoadedPages ||
        historyShownCount >= maxHistoryLoadedWorks) {
      return;
    }
    try {
      final trimmedQuery = historyQuery.trim();
      final queryArg = trimmedQuery.isEmpty ? null : trimmedQuery;
      final rows = s.list(
        days: historyDays,
        day: historyDay,
        topic: historyTopic,
        agent: historyAgent,
        group: historyGroup,
        query: queryArg,
        status: 'all',
        limit: maxListWorks,
        beforeStartedAt: beforeStartedAt,
        beforeId: beforeId,
      );
      final seenIds = <String>{
        for (final w in _historyWorks) (w['id'] ?? '').toString(),
      }..remove('');
      final added = <Map<String, Object?>>[];
      for (final row in rows) {
        final id = (row['id'] ?? '').toString();
        if (id.isNotEmpty && !seenIds.add(id)) continue;
        added.add(row);
      }
      if (added.isEmpty) {
        _historyCursorStartedAt = null;
        _historyCursorId = null;
        notifyListeners();
        return;
      }
      _historyWorks = <Map<String, Object?>>[..._historyWorks, ...added];
      _historyLoadedPages++;
      if (rows.length < maxListWorks ||
          _historyLoadedPages >= maxHistoryLoadedPages ||
          _historyWorks.length >= maxHistoryLoadedWorks) {
        _historyCursorStartedAt = null;
        _historyCursorId = null;
      } else {
        final last = rows.last;
        final nextStarted = last['started_at']?.toString();
        final nextId = last['id']?.toString();
        if (nextStarted == null ||
            nextStarted.isEmpty ||
            nextId == null ||
            nextId.isEmpty) {
          _historyCursorStartedAt = null;
          _historyCursorId = null;
        } else {
          _historyCursorStartedAt = nextStarted;
          _historyCursorId = nextId;
        }
      }
      historyDaysData = groupHistoryWorksByDay(
        _historyWorks,
        exactDay: historyDay,
        nowTs: nowMs ~/ 1000,
      );
      historyShownCount = _historyWorks.length;
      knownTopics = collectFilterValues(historyDaysData, 'topic', knownTopics);
      knownAgents = collectFilterValues(historyDaysData, 'agent', knownAgents);
      notifyListeners();
    } on Object {
      // Keep prior view on transient busy error.
    }
  }

  void _reloadStats() {
    final s = _store;
    if (s == null) return;
    if (statsPeriod == '7d' && statsGroup == null) {
      statsData = stats7;
      return;
    }
    try {
      statsData = statsReport(s, period: statsPeriod, group: statsGroup);
    } on Object {
      // Keep prior view on transient busy error.
    }
  }

  void _reloadAnalysis() {
    try {
      analysis = analyzeSetup(home: _home, environment: _environment);
    } on Object {
      analysis ??= const SetupAnalysis.empty();
    }
    analysisLoaded = true;
  }

  // ------------------------------------------------------------------ Actions

  void refreshAnalysis() {
    _reloadAnalysis();
    notifyListeners();
  }

  void refreshAll() {
    clearConfirmPrompts();
    _reloadWorkData(forcePageRefresh: true, forceSessionImport: true);
    _reloadSettingsAndTopics();
    if (tab == MonitorTab.analyze || analysisLoaded) _reloadAnalysis();
    if (_windowFocused) refreshAgents(force: true);
    notifyListeners();
  }

  void refreshAgents({bool force = false}) {
    if (!_windowFocused) return;
    final now = DateTime.now();
    if (!force &&
        _lastAgentsDetect != null &&
        now.difference(_lastAgentsDetect!) < const Duration(seconds: 60)) {
      return;
    }
    _lastAgentsDetect = now;
    detectCallsCount++;
    try {
      agents = detectAgents(
        home: _home,
        environment: _environment,
        serverCommandOverride: _serverCommandOverride,
      );
    } on ConnectError catch (e) {
      mapMessage = i18n.tr('msgNotPossible', [e.message]);
      mapMessageError = true;
    }
  }

  void setLanguage(String langSetting) {
    i18n.setLanguage(langSetting);
    if (persistUiPrefs) {
      AppUiPrefs.update((p) => p['language'] = langSetting, _environment);
    }
    notifyListeners();
  }

  void setExperienceMode(String mode) {
    if (!uiModes.contains(mode) || mode == experienceMode) return;
    try {
      writeUiMode(mode, configPath: _configPath, environment: _environment);
      experienceMode = mode;
      settingsError = false;
      settingsMessage = i18n.tr('settingsSaved');
      _lastFileStamp = _computeFileStamp();
    } on SettingsError catch (e) {
      settingsError = true;
      settingsMessage = e.message;
    } on Object catch (e) {
      settingsError = true;
      settingsMessage = e.toString();
    }
    notifyListeners();
  }

  /// Up to 8 most active unmuted topic display names for Quick Note chips.
  List<String> get recentUnmutedTopics {
    final active = topics
        .where((t) => !t.muted && t.topic.trim().isNotEmpty)
        .toList()
      ..sort((a, b) {
        final c = b.works.compareTo(a.works);
        return c != 0 ? c : a.topic.toLowerCase().compareTo(b.topic.toLowerCase());
      });
    final out = <String>[];
    final seen = <String>{};
    for (final t in active) {
      if (seen.add(t.topic)) out.add(t.topic);
      if (out.length >= 8) break;
    }
    return out;
  }

  /// Log a manual quick note (e.g. from ChatGPT/Claude/Gemini Web) via [Store.log].
  /// Returns `null` on success, or an error message on failure.
  String? logQuickNote({
    required String title,
    String? summary,
    String? topic,
    String? agent,
    int durationMinutes = 5,
    DateTime? endedAt,
    String? repoName,
    String? githubUrl,
  }) {
    final s = _store;
    if (s == null) return storeError ?? 'Storage is unavailable.';
    final cleanTitle = title.trim();
    if (cleanTitle.isEmpty) {
      return 'A title is required.';
    }
    if (endedAt != null) {
      final nowUtc = _clock != null
          ? DateTime.fromMillisecondsSinceEpoch(_clock() * 1000, isUtc: true)
          : DateTime.now().toUtc();
      final endUtc = endedAt.toUtc();
      if (endUtc.isAfter(nowUtc.add(const Duration(seconds: 60)))) {
        return i18n.tr('quickLogFutureTime');
      }
      if (retentionDays != null &&
          endUtc.isBefore(nowUtc.subtract(Duration(days: retentionDays!)))) {
        return i18n.tr('quickLogOutOfRetention', [retentionDays!]);
      }
    }
    final cleanSummary = (summary ?? '').trim();
    final effectiveSummary = cleanSummary.isEmpty ? cleanTitle : cleanSummary;
    final cleanTopic = (topic ?? '').trim();
    final cleanAgent = (agent ?? '').trim();
    final cleanRepo = (repoName ?? '').trim();
    final cleanUrl = (githubUrl ?? '').trim();
    try {
      s.log(
        cleanTitle,
        effectiveSummary,
        topic: cleanTopic.isEmpty ? null : cleanTopic,
        agent: cleanAgent.isEmpty ? null : cleanAgent,
        client: manualEntryClient,
        endedAt: endedAt?.toUtc().toIso8601String(),
        durationMinutes: durationMinutes,
        repoName: cleanRepo.isEmpty ? null : cleanRepo,
        githubUrl: cleanUrl.isEmpty ? null : cleanUrl,
      );
      _reloadWorkData(forcePageRefresh: true);
      _reloadSettingsAndTopics();
      _lastFileStamp = _computeFileStamp();
      notifyListeners();
      return null;
    } on TopicMuted {
      return i18n.tr('topicOffMsg', [cleanTopic.isEmpty ? defaultTopic : cleanTopic]);
    } on StoreError catch (e) {
      return e.message;
    } on Object catch (e) {
      return e.toString();
    }
  }

  /// Edit a finished work's title and summary from the GUI.
  /// Returns `null` on success, or an error message on failure.
  bool _lastDeleteWalTruncated = true;
  bool get lastDeleteWalTruncated => _lastDeleteWalTruncated;

  String? editFinishedWork(
    String workId, {
    required String title,
    required String summary,
    String? expectedUpdatedAt,
    int? expectedRevision,
  }) {
    final s = _store;
    if (s == null) return storeError ?? 'Storage is unavailable.';
    try {
      s.editFinishedWork(
        workId,
        title: title,
        summary: summary,
        expectedUpdatedAt: expectedUpdatedAt,
        expectedRevision: expectedRevision,
      );
      _reloadWorkData(forcePageRefresh: true);
      _reloadSettingsAndTopics();
      _lastFileStamp = _computeFileStamp();
      notifyListeners();
      return null;
    } on StoreError catch (e) {
      return e.message;
    } on Object catch (e) {
      return e.toString();
    }
  }

  /// Delete a single finished work entry from the GUI (with explicit confirmation).
  /// Returns `null` on success, or an error message on failure.
  String? deleteFinishedWork(
    String workId, {
    String? expectedUpdatedAt,
    int? expectedRevision,
  }) {
    final s = _store;
    if (s == null) return storeError ?? 'Storage is unavailable.';
    try {
      final deleted = s.deleteFinishedWork(
        workId,
        confirm: true,
        expectedUpdatedAt: expectedUpdatedAt,
        expectedRevision: expectedRevision,
      );
      _lastDeleteWalTruncated = s.lastWalTruncated;
      if (!deleted) {
        _reloadWorkData(forcePageRefresh: true);
        _reloadSettingsAndTopics();
        notifyListeners();
        return 'This task no longer exists.';
      }
      _reloadWorkData(forcePageRefresh: true);
      _reloadSettingsAndTopics();
      _lastFileStamp = _computeFileStamp();
      notifyListeners();
      return null;
    } on StoreError catch (e) {
      return e.message;
    } on Object catch (e) {
      return e.toString();
    }
  }

  void setScreenshotKey(bool enabled) {
    if (screenshotKey == enabled) return;
    screenshotKey = enabled;
    if (persistUiPrefs) {
      AppUiPrefs.update((p) {
        if (enabled) {
          p['screenshot_key'] = true;
        } else {
          p.remove('screenshot_key');
        }
      }, _environment);
    }
    notifyListeners();
  }

  void setSkin(String value) {
    final normalized = normalizeAppSkin(value);
    if (skinSetting == normalized) return;
    skinSetting = normalized;
    if (persistUiPrefs) {
      AppUiPrefs.update((p) {
        if (normalized == followSkin) {
          p.remove(skinKey);
        } else {
          p[skinKey] = normalized;
        }
      }, _environment);
    }
    notifyListeners();
  }

  void setRetention(int? days) {
    clearConfirmPrompts();
    if (days == retentionDays) {
      notifyListeners();
      return;
    }
    var wouldDelete = 0;
    if (days != null && _store != null) {
      try {
        wouldDelete = _store!.countPrunable(days);
      } on StoreError {
        wouldDelete = 0;
      }
    }
    if (wouldDelete > 0) {
      confirmRetention = true;
      pendingRetentionDays = days;
      pendingRetentionPruneCount = wouldDelete;
      notifyListeners();
      return;
    }
    _applyRetention(days);
  }

  void confirmSetRetention() {
    if (!confirmRetention) return;
    final days = pendingRetentionDays;
    clearConfirmPrompts();
    _applyRetention(days);
  }

  void _applyRetention(int? days) {
    try {
      writeRetentionDays(days, configPath: _configPath, environment: _environment);
      final pruned = _store?.prune() ?? 0;
      _reloadWorkData(forcePageRefresh: true);
      _reloadSettingsAndTopics();
      settingsError = false;
      final baseMsg = pruned > 0
          ? i18n.trn('prunedN', pruned)
          : i18n.tr('settingsSaved');
      settingsMessage = (pruned > 0 && _store?.lastWalTruncated == false)
          ? '$baseMsg ${i18n.tr('workDeletedWalPending')}'
          : baseMsg;
    } on SettingsError catch (e) {
      settingsError = true;
      settingsMessage = e.message;
    } on StoreError catch (e) {
      settingsError = true;
      settingsMessage = e.message;
    } on Object catch (e) {
      settingsError = true;
      settingsMessage = e.toString();
    }
    notifyListeners();
  }

  /// Request turning read-history ON (requires second click confirmation) or
  /// turn it OFF immediately.
  void toggleReadHistory(bool wantOn) {
    if (!wantOn) {
      clearConfirmPrompts();
      _applyReadHistory(false);
      return;
    }
    // Switching ON asks once more in place.
    clearConfirmPrompts();
    confirmReadHistory = true;
    notifyListeners();
  }

  void confirmEnableReadHistory() {
    if (!confirmReadHistory) return;
    clearConfirmPrompts();
    _applyReadHistory(true);
  }

  void _applyReadHistory(bool allow) {
    try {
      writeAgentsReadHistory(
        allow,
        configPath: _configPath,
        environment: _environment,
      );
      _reloadSettingsAndTopics();
      settingsError = false;
      settingsMessage = i18n.tr('settingsSaved');
    } on SettingsError catch (e) {
      settingsError = true;
      settingsMessage = e.message;
    } on Object catch (e) {
      settingsError = true;
      settingsMessage = e.toString();
    }
    notifyListeners();
  }

  /// Mute or unmute a topic identified strictly by its UTF-8 hex [topicHexId].
  void setTopicRecordedByHex(String topicHexId, {required bool recorded}) {
    clearConfirmPrompts();
    final key = topicHexToKey(topicHexId);
    if (key == null) return;
    final display = topics
        .where((t) => t.id == topicHexId)
        .map((t) => t.topic)
        .firstOrNull ?? key;
    try {
      writeMutedTopic(
        key,
        mute: !recorded,
        configPath: _configPath,
        environment: _environment,
      );
      _reloadSettingsAndTopics();
      topicError = false;
      topicMessage = i18n.tr(recorded ? 'topicOnMsg' : 'topicOffMsg', [display]);
    } on SettingsError catch (e) {
      topicError = true;
      topicMessage = e.message;
    } on Object catch (e) {
      topicError = true;
      topicMessage = e.toString();
    }
    notifyListeners();
  }

  /// Two-step delete of finished works for a topic identified by UTF-8 hex [topicHexId].
  void requestOrConfirmDeleteTopicByHex(String topicHexId) {
    if (confirmDeleteTopicHex != topicHexId) {
      clearConfirmPrompts();
      confirmDeleteTopicHex = topicHexId;
      notifyListeners();
      return;
    }
    clearConfirmPrompts();
    final key = topicHexToKey(topicHexId);
    final s = _store;
    if (key == null || s == null) return;
    try {
      final deleted = s.deleteTopic(key, confirm: true);
      _reloadWorkData(forcePageRefresh: true);
      _reloadSettingsAndTopics();
      topicError = false;
      final baseMsg = i18n.trn('clearedN', deleted);
      topicMessage = (deleted > 0 && !s.lastWalTruncated)
          ? '$baseMsg ${i18n.tr('workDeletedWalPending')}'
          : baseMsg;
    } on StoreError catch (e) {
      topicError = true;
      topicMessage = e.message;
    } on Object catch (e) {
      topicError = true;
      topicMessage = e.toString();
    }
    notifyListeners();
  }

  /// Two-step Clear all history (finished tasks only; open tasks stay).
  void requestOrConfirmClearAll() {
    if (!confirmClearAll) {
      clearConfirmPrompts();
      confirmClearAll = true;
      notifyListeners();
      return;
    }
    clearConfirmPrompts();
    final s = _store;
    if (s == null) return;
    try {
      final deleted = s.clearAll();
      _reloadWorkData(forcePageRefresh: true);
      _reloadSettingsAndTopics();
      settingsError = false;
      final baseMsg = i18n.trn('clearedN', deleted);
      settingsMessage = (deleted > 0 && !s.lastWalTruncated)
          ? '$baseMsg ${i18n.tr('workDeletedWalPending')}'
          : baseMsg;
    } on StoreError catch (e) {
      settingsError = true;
      settingsMessage = e.message;
    } on Object catch (e) {
      settingsError = true;
      settingsMessage = e.toString();
    }
    notifyListeners();
  }

  void _recordUndoFrom(Map<String, Object?> res) {
    final undo = res['undo'];
    if (undo is Map) {
      undoAvailable = true;
      undoTargetAgent = undo['agent']?.toString();
      undoTargetLabel = undo['label']?.toString();
      undoTargetAction = undo['action']?.toString();
      undoTargetAt = undo['at']?.toString();
    } else {
      _clearUndoTarget();
    }
  }

  void _clearUndoTarget() {
    undoAvailable = false;
    undoTargetAgent = null;
    undoTargetLabel = null;
    undoTargetAction = null;
    undoTargetAt = null;
  }

  void connect(String agentId) {
    mapWarning = null;
    try {
      final res = connectAgent(
        agentId,
        home: _home,
        environment: _environment,
        serverCommandOverride: _serverCommandOverride,
      );
      final label = (res['label'] ?? agentId).toString();
      mapMessage = i18n.tr('msgConnected', [label]);
      mapMessageError = false;
      _recordUndoFrom(res);
      refreshAgents(force: true);
    } on ConnectError catch (e) {
      mapMessage = i18n.tr('msgNotPossible', [e.message]);
      mapMessageError = true;
    }
    notifyListeners();
  }

  void disconnect(String agentId) {
    mapWarning = null;
    try {
      final res = disconnectAgent(
        agentId,
        home: _home,
        environment: _environment,
        serverCommandOverride: _serverCommandOverride,
      );
      final label = (res['label'] ?? agentId).toString();
      mapMessage = i18n.tr('msgDisconnected', [label]);
      mapMessageError = false;
      mapWarning = res['warning'] as String?;
      _recordUndoFrom(res);
      refreshAgents(force: true);
    } on ConnectError catch (e) {
      mapMessage = i18n.tr('msgNotPossible', [e.message]);
      mapMessageError = true;
    }
    notifyListeners();
  }

  void undoLast() {
    mapWarning = null;
    try {
      final res = undoAgentChange(
        expectAgent: undoTargetAgent,
        expectAction: undoTargetAction,
        expectAt: undoTargetAt,
        home: _home,
        environment: _environment,
        serverCommandOverride: _serverCommandOverride,
      );
      if (res == null) {
        mapMessage = i18n.tr('msgNothingToUndo');
        mapMessageError = false;
        _clearUndoTarget();
      } else {
        final label = (res['label'] ?? res['id'] ?? '').toString();
        mapMessage = i18n.tr('msgUndone', [label]);
        mapMessageError = false;
        mapWarning = res['warning'] as String?;
        _clearUndoTarget();
        refreshAgents(force: true);
      }
    } on ConnectError catch (e) {
      mapMessage = i18n.tr('msgNotPossible', [e.message]);
      mapMessageError = true;
      _clearUndoTarget();
    }
    notifyListeners();
  }

  void saveBilling(String agentId, {required String? type, String? plan}) {
    try {
      writeBilling(
        agentId,
        type: type,
        plan: plan,
        configPath: _configPath,
        environment: _environment,
      );
      billing = readBilling(configPath: _configPath, environment: _environment);
      billingMessage = i18n.tr('billingSaved');
      billingError = false;
    } on SettingsError catch (e) {
      billingMessage = e.message;
      billingError = true;
    } on Object catch (e) {
      billingMessage = e.toString();
      billingError = true;
    }
    notifyListeners();
  }

  void setTokenCollection(String agentId, {required bool enabled}) {
    try {
      writeTokenCollection(
        agentId,
        enabled: enabled,
        configPath: _configPath,
        environment: _environment,
      );
      tokenCollection = readTokenCollection(
        configPath: _configPath,
        environment: _environment,
      );
      settingsError = false;
      settingsMessage = i18n.tr('settingsSaved');
      billingError = false;
      billingMessage = i18n.tr('billingSaved');
      _lastFileStamp = _computeFileStamp();
      if (enabled) {
        _reloadWorkData(forcePageRefresh: true, forceSessionImport: true);
      }
    } on SettingsError catch (e) {
      settingsError = true;
      settingsMessage = e.message;
      billingError = true;
      billingMessage = e.message;
    } on Object catch (e) {
      settingsError = true;
      settingsMessage = e.toString();
      billingError = true;
      billingMessage = e.toString();
    }
    notifyListeners();
  }

  void setHistoryFilters({
    int? days,
    String? day,
    bool clearDay = false,
    String? topic,
    bool clearTopic = false,
    String? agent,
    bool clearAgent = false,
    String? group,
    bool clearGroup = false,
    String? query,
    bool clearQuery = false,
  }) {
    if (days != null) {
      historyDays = days;
      if (day == null) historyDay = null;
    }
    if (clearDay) {
      historyDay = null;
    } else if (day != null) {
      historyDay = day;
    }
    if (clearGroup) {
      historyGroup = null;
    } else if (group != null) {
      historyGroup = group;
    }
    if (clearTopic) {
      historyTopic = null;
    } else if (topic != null) {
      historyTopic = topic;
    }
    if (clearAgent) {
      historyAgent = null;
    } else if (agent != null) {
      historyAgent = agent;
    }
    if (clearQuery) {
      historyQuery = '';
    } else if (query != null) {
      historyQuery = query;
    }
    _reloadHistory(resetPagination: true);
    notifyListeners();
  }

  /// Switch to the History page filtered to an exact local day (`YYYY-MM-DD`).
  ///
  /// Clears unrelated prior History filters (topic/agent/search) and carries
  /// over [group] when drilling down from Stats.
  void openHistoryForDay(String day, {String? group}) {
    final clean = day.trim();
    if (clean.isEmpty) return;
    historyDay = clean;
    historyTopic = null;
    historyAgent = null;
    historyQuery = '';
    historyGroup = (group == null || group.isEmpty) ? null : group;
    tab = MonitorTab.history;
    if (persistUiPrefs) {
      AppUiPrefs.update((p) => p['last_tab'] = MonitorTab.history.name, _environment);
    }
    if (settingsOpen) _closeGroupEditors();
    settingsOpen = false;
    helpOpen = false;
    sortOpen = false;
    historyMessage = null;
    clearConfirmPrompts();
    _reloadHistory(resetPagination: true);
    notifyListeners();
  }

  void setStatsPeriod(String period) {
    if (!validPeriods.contains(period)) return;
    statsPeriod = period;
    _reloadStats();
    notifyListeners();
  }

  /// Build plain text for *Copy as text* on the History page.
  String buildHistoryPlainText() {
    final buf = StringBuffer();
    for (final day in historyDaysData) {
      if (buf.isNotEmpty) buf.writeln();
      buf.writeln(day['day'] ?? '');
      final works = (day['works'] as List? ?? const []).cast<Map<String, Object?>>();
      for (final w in works) {
        final secs = (w['active_seconds'] as num?)?.toInt() ?? 0;
        final meta = [
          if (w['topic'] != null) w['topic'].toString(),
          if (w['agent'] != null) w['agent'].toString(),
          i18n.formatDuration(secs),
        ].join(' · ');
        buf.writeln('- ${w['title'] ?? ''} ($meta)');
        final summary = w['summary'];
        if (summary is String && summary.isNotEmpty) {
          buf.writeln('  $summary');
        }
      }
    }
    return buf.toString();
  }

  void exportHistoryMarkdown({String? targetDir}) {
    final s = _store;
    if (s == null) return;
    try {
      // §8.12: Markdown follows the view's filters, like CSV.
      final trimmedQuery = historyQuery.trim();
      final path = exportReport(
        s,
        days: historyDays,
        day: historyDay,
        topic: historyTopic,
        agent: historyAgent,
        group: historyGroup,
        query: trimmedQuery.isEmpty ? null : trimmedQuery,
        groupLabel: (id, _) => groupName(id),
        targetDir: targetDir,
        environment: _environment,
        includeUsage: isDeveloperMode,
      );
      exportMessage = i18n.tr('savedTo', [path]);
      exportError = false;
    } on ReportError catch (e) {
      exportMessage = i18n.tr('saveFailed', [e.message]);
      exportError = true;
    } on Object catch (e) {
      exportMessage = i18n.tr('saveFailed', [e.toString()]);
      exportError = true;
    }
    notifyListeners();
  }

  // ------------------------------------------------------------ Topic groups

  /// Shown name of a group id: the user's name, else the translated default
  /// name, else the id.
  String groupName(String id) {
    if (id == uncategorisedGroupId) return i18n.tr('groupUncategorised');
    final g = topicGroups.byId(id);
    if (g != null && g.name.isNotEmpty) return g.name;
    if (defaultGroupOf(id) != null) {
      return i18n.tr('group${id[0].toUpperCase()}${id.substring(1)}');
    }
    return id;
  }

  /// ARGB colour of a group id (configured, default or palette colour).
  int groupColorValue(String? id) {
    final hex = topicGroups.info(id ?? uncategorisedGroupId).color;
    return 0xff000000 | (int.tryParse(hex.substring(1), radix: 16) ?? 0x6e738d);
  }

  String groupIconName(String? id) => topicGroups.info(id ?? uncategorisedGroupId).icon;

  /// Group ids in display order, Uncategorised last.
  List<String> get groupIdsWithUncategorised => [
    ...topicGroups.ids,
    uncategorisedGroupId,
  ];

  bool _updateGroups(
    void Function(TopicGroups g) change, {
    String? message,
    void Function()? onSaved,
  }) {
    try {
      topicGroups = updateTopicGroups(
        change,
        configPath: _configPath,
        environment: _environment,
      );
      // Runs only after a successful write, before the reload re-checks state.
      onSaved?.call();
      groupError = false;
      groupMessage = message ?? i18n.tr('settingsSaved');
      _afterGroupsChanged();
      return true;
    } on SettingsError catch (e) {
      groupError = true;
      groupMessage = e.message;
    } on Object catch (e) {
      groupError = true;
      groupMessage = e.toString();
    }
    notifyListeners();
    return false;
  }

  void _afterGroupsChanged() {
    _reloadWorkData(forcePageRefresh: true);
    _reloadSettingsAndTopics();
    _lastFileStamp = _computeFileStamp();
    notifyListeners();
  }

  void toggleGroupEditor(String id) {
    clearConfirmPrompts();
    editingGroupId = editingGroupId == id ? null : id;
    editingRuleIndex = null;
    notifyListeners();
  }

  /// Add a user group; returns `true` on success.
  bool addGroup(String name) {
    clearConfirmPrompts();
    if (cleanGroupName(name).isEmpty) {
      groupError = true;
      groupMessage = i18n.tr('groupNameMissing');
      notifyListeners();
      return false;
    }
    String? newId;
    // The new group's editor opens in "add rule" mode, never in a rule edit
    // left over from another group (round 4, finding B).
    final ok = _updateGroups(
      (g) => newId = g.addGroup(name),
      onSaved: () {
        editingGroupId = newId;
        editingRuleIndex = null;
        editingRuleOld = null;
      },
    );
    if (ok) {
      notifyListeners();
    }
    return ok;
  }

  bool renameGroup(String id, String name) {
    clearConfirmPrompts();
    final g = topicGroups.byId(id);
    if (g == null) return false;
    if (cleanGroupName(name).isEmpty && !g.isDefaultId) {
      groupError = true;
      groupMessage = i18n.tr('groupNameMissing');
      notifyListeners();
      return false;
    }
    return _updateGroups((g) => g.rename(id, name));
  }

  void setGroupColor(String id, String color) =>
      _updateGroups((g) => g.setColor(id, color));

  void setGroupIcon(String id, String icon) =>
      _updateGroups((g) => g.setIcon(id, icon));

  void moveGroup(String id, int delta) {
    clearConfirmPrompts();
    _updateGroups((g) => g.move(id, delta));
  }

  /// Two-step delete of a group (its topics become Uncategorised).
  void requestOrConfirmDeleteGroup(String id) {
    if (confirmDeleteGroupId != id) {
      clearConfirmPrompts();
      confirmDeleteGroupId = id;
      notifyListeners();
      return;
    }
    clearConfirmPrompts();
    final name = groupName(id);
    _updateGroups(
      (g) => g.delete(id),
      message: i18n.tr('groupDeletedMsg', [name]),
    );
  }

  /// Pin [topic] to [groupId] ("Put into group…", Sort now, Topics picker), or
  /// unpin it when [groupId] is `null`/empty (back to the rules).
  void pinTopicToGroup(String topic, String? groupId) {
    clearConfirmPrompts();
    final target = (groupId == null || groupId.isEmpty) ? null : groupId;
    final ok = _updateGroups(
      (g) => g.pinTopic(topic, target),
      message: target == null
          ? i18n.tr('settingsSaved')
          : i18n.tr('pinnedMsg', [topic, groupName(target)]),
    );
    // Show the outcome where the user acted (History, Settings › Topics),
    // errors too (round 2, finding b).
    topicError = !ok;
    topicMessage = groupMessage;
    historyMessage = groupMessage;
    notifyListeners();
  }

  /// Message shown on the History page after "Put into group…" / Sort now.
  String? historyMessage;

  /// Add (or with [index], replace) a rule; returns a readable problem or `null`.
  String? saveRule(String id, String field, String match, String text, {int? index}) {
    final problem = validateRule(field, match, text);
    if (problem != null) {
      if (problem == ruleTooComplexMessage) return i18n.tr('ruleTooComplex');
      return match == 'regex' && cleanRuleText(text, match: match) != null
          ? i18n.tr('ruleInvalidRegex')
          : i18n.tr('ruleTextLength');
    }
    final ok = _updateGroups((g) {
      if (index == null) {
        g.addRule(id, field, match, text);
      } else {
        g.editRule(id, index, field, match, text, old: editingRuleOld);
      }
    });
    if (ok && index != null && editingRuleIndex == index) {
      editingRuleIndex = null;
      notifyListeners();
    }
    return ok ? null : groupMessage;
  }

  void removeRule(String id, int index) {
    // Never leave the editor pointing at a removed or shifted rule (finding a).
    // Changed only after a successful write: a failed write keeps the edit as
    // it is (round 3, finding 2).
    _updateGroups(
      (g) => g.removeRule(id, index),
      onSaved: () {
        final before = editingRuleIndex;
        if (editingGroupId == id && before != null) {
          editingRuleIndex = before == index ? null : (before > index ? before - 1 : before);
        }
      },
    );
  }

  /// Start editing rule [index] of group [id] in its editor.
  void startRuleEdit(String id, int index) {
    editingGroupId = id;
    editingRuleIndex = index;
    final rules = topicGroups.byId(id)?.rules ?? const <GroupRule>[];
    editingRuleOld = index < rules.length
        ? (field: rules[index].field, match: rules[index].match, text: rules[index].text)
        : null;
    notifyListeners();
  }

  /// Leave rule edit mode (Cancel button or Esc).
  void cancelRuleEdit() {
    if (editingRuleIndex == null) return;
    editingRuleIndex = null;
    notifyListeners();
  }

  /// "Reset to default grouping": removes `topic_groups` from config.json
  /// (other keys kept) and regroups History/Stats at once. Returns success.
  bool resetGroupsToDefault() {
    clearConfirmPrompts();
    try {
      resetTopicGroups(configPath: _configPath, environment: _environment);
      editingGroupId = null;
      groupError = false;
      groupMessage = i18n.tr('groupsResetDone');
      _afterGroupsChanged();
      return true;
    } on SettingsError catch (e) {
      groupError = true;
      groupMessage = e.message;
    } on Object catch (e) {
      groupError = true;
      groupMessage = e.toString();
    }
    notifyListeners();
    return false;
  }

  void focusHistorySearch() {
    tab = MonitorTab.history;
    if (settingsOpen) _closeGroupEditors();
    settingsOpen = false;
    helpOpen = false;
    sortOpen = false;
    clearConfirmPrompts();
    _reloadHistory();
    historySearchFocusTick++;
    notifyListeners();
  }

  void openSort() {
    clearConfirmPrompts();
    sortOpen = true;
    notifyListeners();
  }

  void closeSort() {
    sortOpen = false;
    notifyListeners();
  }

  void setStatsGroup(String? id) {
    statsGroup = (id == null || id.isEmpty) ? null : id;
    _reloadStats();
    notifyListeners();
  }

  void setStatsColorBy(String mode) {
    if (mode != 'agent' && mode != 'group') return;
    statsColorBy = mode;
    if (persistUiPrefs) {
      AppUiPrefs.update((p) => p['stats_color_by'] = mode, _environment);
    }
    notifyListeners();
  }

  void setStatsMetric(String metric) {
    if (metric != 'time' && metric != 'tokens' && metric != 'cost') return;
    statsMetric = metric;
    if (persistUiPrefs) {
      AppUiPrefs.update((p) => p['stats_metric'] = metric, _environment);
    }
    notifyListeners();
  }

  String? get _impactConfigDir =>
      _configPath != null ? File(_configPath).parent.path : null;

  void setImpactEstimatesOn(bool enabled) {
    try {
      writeImpactEstimatesEnabled(
        enabled,
        configPath: _configPath,
        environment: _environment,
      );
      impactEstimatesOn = enabled;
      settingsError = false;
      settingsMessage = i18n.tr('settingsSaved');
    } on SettingsError catch (e) {
      settingsError = true;
      settingsMessage = e.message;
    } on Object catch (e) {
      settingsError = true;
      settingsMessage = e.toString();
    }
    notifyListeners();
  }

  ({ImpactFactorTable table, List<String> diff}) previewImpactFactorJson(
    String rawJson,
  ) {
    final parsed = parseImpactFactorJson(rawJson);
    return (table: parsed, diff: diffImpactFactors(impactFactors, parsed));
  }

  ({ImpactFactorTable table, List<String> diff}) previewImpactFactorFile(
    String filePath,
  ) {
    final parsed = loadImpactFactorFileForImport(filePath);
    return (table: parsed, diff: diffImpactFactors(impactFactors, parsed));
  }

  bool applyImpactFactorTable(ImpactFactorTable next) {
    try {
      applyImpactFactors(
        next,
        configDir: _impactConfigDir,
        environment: _environment,
      );
      _reloadSettingsAndTopics();
      impactError = false;
      impactMessage = i18n.tr('impactApplied', [next.version]);
      notifyListeners();
      return true;
    } on ImpactFactorError catch (e) {
      impactError = true;
      impactMessage = e.message;
      notifyListeners();
      return false;
    } on Object catch (e) {
      impactError = true;
      impactMessage = e.toString();
      notifyListeners();
      return false;
    }
  }

  bool rollbackImpactFactorTable() {
    try {
      final restored = rollbackImpactFactors(
        configDir: _impactConfigDir,
        environment: _environment,
      );
      _reloadSettingsAndTopics();
      impactError = false;
      impactMessage = i18n.tr('impactRolledBack', [restored.version]);
      notifyListeners();
      return true;
    } on ImpactFactorError catch (e) {
      impactError = true;
      impactMessage = e.message;
      notifyListeners();
      return false;
    } on Object catch (e) {
      impactError = true;
      impactMessage = e.toString();
      notifyListeners();
      return false;
    }
  }

  bool resetImpactFactorTable() {
    try {
      resetImpactFactors(
        configDir: _impactConfigDir,
        environment: _environment,
      );
      _reloadSettingsAndTopics();
      impactError = false;
      impactMessage = i18n.tr('impactResetDone');
      notifyListeners();
      return true;
    } on ImpactFactorError catch (e) {
      impactError = true;
      impactMessage = e.message;
      notifyListeners();
      return false;
    } on Object catch (e) {
      impactError = true;
      impactMessage = e.toString();
      notifyListeners();
      return false;
    }
  }

  /// Save the History view (same filters) as CSV in Documents/AI Monitor.
  void exportHistoryCsv({String? targetDir}) {
    final s = _store;
    if (s == null) return;
    try {
      final trimmedQuery = historyQuery.trim();
      final path = exportReport(
        s,
        days: historyDays,
        day: historyDay,
        fmt: 'csv',
        topic: historyTopic,
        agent: historyAgent,
        group: historyGroup,
        query: trimmedQuery.isEmpty ? null : trimmedQuery,
        groupLabel: (id, _) => groupName(id),
        targetDir: targetDir,
        environment: _environment,
      );
      exportMessage = i18n.tr('savedTo', [path]);
      exportError = false;
    } on ReportError catch (e) {
      exportMessage = i18n.tr('saveFailed', [e.message]);
      exportError = true;
    } on Object catch (e) {
      exportMessage = i18n.tr('saveFailed', [e.toString()]);
      exportError = true;
    }
    notifyListeners();
  }
}
