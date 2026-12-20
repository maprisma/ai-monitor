import 'package:maprisma_core_kit/i18n.dart';

import 'translations_generated.dart';

/// Supported UI language codes in display order (`'auto'` + 8 built-in languages).
const List<String> supportedLanguageCodes = <String>[
  'en',
  'de',
  'fr',
  'es',
  'it',
  'pt',
  'nl',
  'pl',
];

const Map<String, String> languageNativeNames = <String, String>{
  'en': 'English',
  'de': 'Deutsch',
  'fr': 'Français',
  'es': 'Español',
  'it': 'Italiano',
  'pt': 'Português',
  'nl': 'Nederlands',
  'pl': 'Polski',
};

/// 8-language translator backed by [aiMonitorTranslations] and [aiMonitorPlurals]
/// generated from `~/Projects/omarchy-plugin-i18n/strings/aim/*.py`.
class AiMonitorI18n {
  AiMonitorI18n({String languageSetting = 'auto'})
    : _languageSetting = _normalizeSetting(languageSetting);

  String _languageSetting;

  static String _normalizeSetting(String raw) {
    if (raw == 'auto' || raw.isEmpty) return 'auto';
    final norm = normalizeLanguageCode(raw);
    return supportedLanguageCodes.contains(norm) ? norm : 'en';
  }

  String get languageSetting => _languageSetting;

  String get effectiveLanguage {
    if (_languageSetting != 'auto') return _languageSetting;
    final sys = normalizeLanguageCode(systemLanguage());
    return supportedLanguageCodes.contains(sys) ? sys : 'en';
  }

  void setLanguage(String setting) {
    _languageSetting = _normalizeSetting(setting);
  }

  /// Compatibility aliases mapping M4 short keys onto the generated plugin keys.
  static const Map<String, String> _keyAliases = {
    'mapHubTitle': 'appTitle',
    'days7': 'period7',
    'days30': 'period30',
    'allTime': 'periodAll',
    'agentNotFound': 'stNotFound',
    'agentConnected': 'stConnected',
    'agentDisconnected': 'stNotConnected',
    'agentManual': 'stManual',
    'whatDoesThisChange': 'whatChanges',
    'guideEnglishNote': 'guideEnglish',
    'paymentType': 'billQuestion',
    'billSubscription': 'billSub',
    'billingSaved': 'billSaved',
    'billingDisclaimer': 'billStatsHint',
    'noLiveWorks': 'nothingRunning',
    'noFinishedToday': 'nothingFinished',
    'autoClosed': 'outAutoClosed',
    'partial': 'outPartial',
    'cancelled': 'outCancelled',
    'noHistory': 'historyEmpty',
    'copyAsText': 'copyText',
    'noStats': 'statsEmpty',
    'coveredBySub': 'billLineSub',
    'coveredBySubPlan': 'billLineSubPlan',
    'highlights': 'moreDetails',
  };

  /// English fallbacks for keys added ahead of the next `tools/gen-translations` run.
  static const Map<String, String> _fallbackEn = {
    'appTitle': 'AI Journal',
    'setMode': 'Experience mode',
    'modeEveryday': 'Everyday',
    'modeDeveloper': 'Developer',
    'modeEverydayHint':
        'Simple, plain-language journal for daily AI tasks. Hides tokens, regex rules, and Git details.',
    'modeDeveloperHint':
        'Full developer view with tokens, costs, CSV export, custom rules, and Git/GitHub repository context.',
    'searchPlaceholder': 'Search notes, topics, assistants…',
    'searchClear': 'Clear search',
    'quickLogBtn': '+ Quick note',
    'quickLogTitle': 'Log a quick note',
    'quickLogHint':
        'Save a task from ChatGPT, Claude, Gemini in the browser, or any quick note.',
    'quickLogTitlePh': 'What did the AI help with? (e.g. Plan summer trip)',
    'quickLogSummaryPh': 'Short note or takeaway (optional)',
    'quickLogTopicPh': 'Topic (e.g. Travel, Writing, Home)',
    'quickLogAgentPh': 'Assistant (e.g. ChatGPT Web, Claude Web)',
    'quickLogMins': 'Minutes',
    'quickLogSave': 'Save note',
    'quickLogSaved': 'Saved to your AI Journal.',
    'quickLogCancel': 'Cancel',
    'copyForAi': 'Copy for another AI',
    'copyForAiTip':
        'Copy a clean recap of this task so you can continue it in another AI chat. Marked sensitive so compatible clipboard managers skip history; the text remains available to paste until the clipboard is replaced or cleared.',
    'copyForAiClipboardNote':
        'Clipboard: marked sensitive for compatible history managers; stays available to paste until replaced or cleared.',
    'copyFailed': 'Copy failed',
    'copiedForAi': 'Copied recap for another AI',
    'welcomeTitle': 'Welcome to AI Journal',
    'welcomeBody':
        'Keep a simple, private diary of everything your AI assistants finish for you — in plain words.',
    'welcomeConnectAll': 'Connect detected assistants',
    'welcomeOpenMap': 'Open Map',
    'gitRepo': 'Repository',
    'gitOpenGithub': 'Open on GitHub',
    'gitCommits': 'Commits',
    // Analyze tab
    'tabAnalyze': 'Analyze',
    'analyzeIntro':
        'See what your AI assistants load into every chat — Rules, Skills, and MCP tools — and how much context space they use.',
    'analyzeRefresh': 'Refresh scan',
    'analyzeLoading': 'Scanning your AI setup…',
    'analyzeEmpty':
        'No rules, skills, or MCP servers were found in your home folder yet.',
    'analyzeRulesTitle': 'Rules',
    'analyzeRulesWhat': 'Always read on every message',
    'analyzeSkillsTitle': 'Skills',
    'analyzeSkillsWhat':
        'Short summary always loaded · full guide only when needed',
    'analyzeMcpsTitle': 'MCP tools',
    'analyzeMcpsWhat': 'Live tools plugged into your assistant',
    'analyzeWeightTitle': 'Startup context per assistant',
    'analyzeWeightNote':
        'Estimated tokens loaded before your first message (Rules + Skill summaries + ~1,500 per MCP).',
    'analyzeLevelLight': 'Light',
    'analyzeLevelModerate': 'Moderate',
    'analyzeLevelHeavy': 'Heavy',
    'analyzeTipsTitle': 'Health tips',
    'analyzeAlwaysTokens': '~{0} tok always',
    'analyzeOnDemandTokens': '~{0} tok when used',
    'analyzeMcpLocal': 'Local',
    'analyzeMcpRemote': 'Remote',
    'analyzeMcpMissing': 'Command not found',
    'analyzeMcpEnvKeys': 'Env keys: {0}',
    'analyzeInside': 'Inside:',
    'analyzeMapHint':
        'AI Journal only inspects your setup read-only. Want to manage or edit skills & MCPs visually? Try AI Agents Map.',
    'appSkin': 'App skin',
    'appSkinHint':
        'Visual accent for cards and borders; Follow Maprisma uses the global skin, Native keeps your desktop theme untouched.',
    'tokenCollectionSection': 'Token collection per agent',
    'tokenCollectionSectionHint':
        'Choose which agents may record token counts and reported costs, including session log imports and forwarded runs.',
    'tokenCollectionTitle': 'Collect token usage',
    'tokenCollectionAgentHint':
        'Store reported token counts and costs for this agent (MCP, session logs, and forwarded runs).',
    'helpTokensTitle': 'Token collection: how it works & limitations',
    'helpTokensHow':
        'Where tokens come from: (1) direct MCP reports (input_tokens, output_tokens, cost_usd), (2) read-only session log imports for supported agents (currently Pi in ~/.pi/agent/sessions and Claude Code in ~/.claude/projects, skipping symlinks, files over 20 MiB, and stopping after 2,000 files without modifying source files), and (3) runs forwarded from AI Agents Map (Project Center / ACP).',
    'helpTokensControl':
        'Per-agent control: each agent card on the Map and Settings → Token collection per agent include a toggle. Switching an agent off skips its session logs, ignores forwarded usage, and drops token/cost fields for new tasks of that agent while still recording tasks and active time. Token and cost totals (including Stats → By topic) are shown only in Developer mode and hidden in Everyday mode.',
    'helpTokensLimits':
        'Limitations: many agents (such as Antigravity, Gemini CLI, Codex, Copilot CLI, Goose, LM Studio, or web chats) do not expose session token logs or know their own usage during MCP calls, so their token and cost fields stay empty unless reported. Session log imports match by agent and overlapping time window (±2 minutes) without overwriting already populated tasks, so long multi-task sessions may attach to only one task or remain unmatched. Reported tokens and costs are not official invoices (cached or reasoning tokens, subscription quotas, and discounts may differ); AI Journal does not estimate missing tokens, and real bills are on the provider\'s website.',
    'historyTruncatedCount':
        'Showing the latest {0} of {1} matching tasks. Narrow your filters or save a report to see older entries.',
    'copyTextShownTip': 'Copy the {0} shown entries as plain text',
    'dailyActivityLast30': 'Daily activity (last 30 days)',
    'helpReadAnalyze':
        'Analyze: read-only overview of your Rules, Skills, and MCP tools, estimated startup context per installed assistant, and health tips. Click any card to inspect its headings or details.',
    'helpAnalyzeTitle': 'Analyze: covered agents & what is scanned',
    'helpAnalyzeIntro':
        'Analyze inspects your assistant setup read-only (never runs skill scripts or starts MCP servers; env values, HTTP headers, and URL credentials are excluded). Symlinks to user-owned files on data drives are followed; system paths are skipped.',
    'helpAnalyzeSkipped':
        'Not scanned and why: symlinks into system directories or files owned by other users (security), disabled MCP entries, and files exceeding size caps (256 KiB rules/skills, 1 MiB configs, 8 MiB ~/.claude.json).',
    'workEdit': 'Edit entry',
    'workEditTitle': 'Edit journal entry',
    'workEditTitleLabel': 'Title',
    'workEditSummaryLabel': 'Summary',
    'workEditSaved': 'Entry updated.',
    'workDelete': 'Delete entry',
    'workDeleteTitle': 'Delete this entry?',
    'workDeleteBody': 'Permanently delete “{0}”? This cannot be undone.',
    'workDeleteConfirm': 'Delete',
    'workDeleted': 'Entry deleted.',
    'workDeletedWalPending':
        'Entry deleted; WAL truncation did not complete, so deleted data may remain in the WAL until it is truncated or removed.',
    'quickLogInvalidMins': 'Enter a whole number of minutes (0 to 1440).',
    'quickLogEndedNow': 'Ended: Now',
    'quickLogEndedAt': 'Ended: {0}',
    'quickLogPickTime': 'Change time',
    'quickLogUseNow': 'Use now',
    'quickLogFutureTime': 'End time cannot be in the future.',
    'quickLogOutOfRetention':
        'End time is older than your Keep history setting ({0} days).',
    'settingsAnchorGeneral': 'General',
    'settingsAnchorPrivacy': 'Privacy & collection',
    'settingsAnchorTopics': 'Topics & groups',
    'settingsAnchorUpdates': 'Updates',
    'topicsSearchHint': 'Filter topics…',
    'topicsNoMatch': 'No topics match your filter.',
    'tokenSourceMcpAndLogs': 'MCP + Session logs',
    'tokenSourceMcpOnly': 'MCP only',
    'mapActiveStatus': '{0} active',
    'mapActiveOpenToday': 'View in Today',
    'agentActiveNow': 'Active now',
    'mapReceivingData': 'Receiving data',
    'mapReceivingCount': '{0} receiving',
    'mapReportingCount': '{0} reporting',
    'dataJustReceived': 'Just received',
    'dataAgoMin': '{0}m ago',
    'dataAgoHour': '{0}h ago',
    'dataAgoDay': '{0}d ago',
    'agentLastData': 'Last data: {0} · {1}',
    'agentNoDataYet': 'No data received from this agent yet.',
    'historyPickDay': 'Pick day',
    'historyClearDay': 'Clear day filter',
    'historyLoadMore': 'Load more',
    'historyLoadMoreCount': 'Load more ({0} remaining)',
    'taskSpansLabel': 'Task spans',
    'taskSpansHint':
        'Recorded task spans in your time zone. Blank space means no task was recorded, not idle time.',
    'statsBarOpenDayHint': 'Click to view this day in History',
    'tokensCacheReadShort': '{0} cache read',
    'tokensCacheWriteShort': '{0} cache write',
    'tokensReasoningShort': '{0} reasoning',
    'statsTokenCoverage': 'Reported on {0} of {1} tasks',
    'statsTokensCacheExact': 'Cache: {0} read / {1} write',
    'statsTokensReasoningExact': 'Reasoning: {0}',
    'statsMetricTime': 'Time',
    'statsMetricTokens': 'Tokens',
    'statsMetricCost': 'Cost',
    'dailyTokens': 'Daily reported tokens',
    'dailyTokensLast30': 'Daily reported tokens (last 30 days)',
    'dailyCost': 'Daily reported cost',
    'dailyCostLast30': 'Daily reported cost (last 30 days)',
    'statsNoReportedTokens': 'No tokens reported in this period.',
    'statsNoReportedCost': 'No cost reported in this period.',
    'impactToggleTitle': 'Energy & water scenario estimates (opt-in)',
    'impactToggleHint':
        'Show range estimates for datacenter energy and direct/indirect water on covered tasks using a saved factor table. Makes no network requests.',
    'impactCardTitle': 'Scenario estimate (covered usage)',
    'impactSourcesBtn': 'Sources & formula',
    'impactCoverage': 'Estimated from {0} of {1} tasks with reported tokens',
    'impactNoCoveredTokens': 'No reported tokens in this period to estimate.',
    'impactEnergyLabel': 'Energy',
    'impactDirectWaterLabel': 'Direct water (cooling)',
    'impactIndirectWaterLabel': 'Indirect water (power)',
    'impactDisclaimer':
        'Factor table {0} · Excludes tasks without reported tokens; billing labels do not verify where a model ran.',
    'impactCacheCaveat':
        'Note: cache-read and cache-write tokens are shown as reported; if a provider already includes them in input tokens, estimates may double-count.',
    'impactDialogTitle': 'Energy & water factors',
    'impactFormulaTitle': 'Formula',
    'impactFormulaBody':
        'active_tokens = input + output + cache_write + (cache_read × {0}). Reasoning tokens are not added twice. Every estimate is shown as a low–mid–high scenario range.',
    'impactRangesTitle': 'Factors per 1,000 active tokens',
    'impactSourcesTitle': 'Primary sources',
    'impactCopyPrompt': 'Copy research prompt',
    'impactPromptCopied':
        'Static research prompt copied (contains no personal or journal data).',
    'impactUpdateBtn': 'Update factors (JSON)',
    'impactRollbackBtn': 'Rollback',
    'impactResetBtn': 'Reset defaults',
    'impactApplied': 'Updated impact factor table to {0}.',
    'impactRolledBack': 'Restored previous impact factor table ({0}).',
    'impactResetDone': 'Restored built-in impact factor defaults.',
    'impactImportTitle': 'Update impact factors',
    'impactImportHint':
        'Paste a factor JSON table or load a saved JSON file, preview the diff, then apply.',
    'impactFilePathLabel': 'JSON file path (optional)',
    'impactLoadFileBtn': 'Load file',
    'impactJsonLabel': 'Factor table JSON',
    'impactPreviewBtn': 'Preview diff',
    'impactApplyBtn': 'Apply',
    'impactDiffTitle': 'Changes to apply',
    'impactDiffNone': 'No differences from the active factor table.',
    'impactCustomBadge': 'Custom',
    'impactDefaultBadge': 'Built-in',
  };

  /// English plural fallbacks ahead of the next `tools/gen-translations` run.
  static const Map<String, List<String>> _fallbackPluralsEn = {
    'timelineOverlapN': ['+{0} overlap', '+{0} overlaps'],
    'analyzeTipMissingMcp': [
      '1 MCP server points to a missing command',
      '{0} MCP servers point to missing commands',
    ],
    'analyzeTipLargeRules': [
      '1 rules file is over 200 lines — move occasional guides into a Skill',
      '{0} rules files are over 200 lines — move occasional guides into Skills',
    ],
    'analyzeTipLongSkill': [
      '1 skill has a long description (always loaded on every chat)',
      '{0} skills have long descriptions (always loaded on every chat)',
    ],
    'analyzeTipDupSkills': [
      '1 skill name appears in more than one folder',
      '{0} skill names appear in more than one folder',
    ],
    'analyzeTipHeavy': [
      '1 assistant has a heavy startup context',
      '{0} assistants have a heavy startup context',
    ],
    'analyzeLinesN': ['1 line', '{0} lines'],
  };

  String _resolveKey(String key) => _keyAliases[key] ?? key;

  /// Translate a single-form string key in the active language.
  String tr(String key, [List<Object?> args = const []]) {
    final resolved = _resolveKey(key);
    final lang = effectiveLanguage;
    final template =
        aiMonitorTranslations[lang]?[resolved] ??
        aiMonitorTranslations['en']?[resolved] ??
        _fallbackEn[resolved] ??
        key;
    return args.isEmpty ? template : formatTemplate(template, args);
  }

  /// Alias for [tr].
  String t(String key, [List<Object?> args = const []]) => tr(key, args);

  /// Translate a plural string key in the active language (including 3-form Polish CLDR).
  String trn(String key, int n, [List<Object?>? args]) {
    final lang = effectiveLanguage;
    final forms =
        aiMonitorPlurals[lang]?[key] ??
        aiMonitorPlurals['en']?[key] ??
        _fallbackPluralsEn[key];
    if (forms == null || forms.isEmpty) return tr(key, args ?? [n]);
    final abs = n.abs();
    final int index;
    if (forms.length == 1) {
      index = 0;
    } else if (lang == 'pl' && forms.length >= 3) {
      final mod10 = abs % 10;
      final mod100 = abs % 100;
      if (abs == 1) {
        index = 0;
      } else if (mod10 >= 2 && mod10 <= 4 && !(mod100 >= 12 && mod100 <= 14)) {
        index = 1;
      } else {
        index = 2;
      }
    } else {
      index = abs == 1 ? 0 : 1;
    }
    return formatTemplate(forms[index], args ?? [n]);
  }

  String formatDuration(int seconds) {
    if (seconds <= 0) return tr('durM', [0]);
    if (seconds < 60) return tr('durUnder1');
    final mins = seconds ~/ 60;
    final h = mins ~/ 60;
    final m = mins % 60;
    if (h > 0) return tr('durHM', [h, m.toString().padLeft(2, '0')]);
    return tr('durM', [m]);
  }
}
