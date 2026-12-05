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

  String _resolveKey(String key) => _keyAliases[key] ?? key;

  /// Translate a single-form string key in the active language.
  String tr(String key, [List<Object?> args = const []]) {
    final resolved = _resolveKey(key);
    final lang = effectiveLanguage;
    final template =
        aiMonitorTranslations[lang]?[resolved] ??
        aiMonitorTranslations['en']?[resolved] ??
        key;
    return args.isEmpty ? template : formatTemplate(template, args);
  }

  /// Translate a plural string key in the active language (including 3-form Polish CLDR).
  String trn(String key, int n, [List<Object?>? args]) {
    final lang = effectiveLanguage;
    final forms =
        aiMonitorPlurals[lang]?[key] ?? aiMonitorPlurals['en']?[key];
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
