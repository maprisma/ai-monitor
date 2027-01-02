import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:maprisma_core_kit/desktop.dart'
    show
        WindowSizeKeeper,
        parseWindowSize,
        readDesktopLook,
        tiledByMaprismaTiling;
import 'package:maprisma_core_kit/screenshot.dart'
    show
        homeShort,
        saveScreenshot,
        saveScreenshotNote,
        screenshotFolder,
        screenshotNoteLimit;
import 'package:maprisma_ui/settings.dart' show TrayStrings, WindowsTrayClient;
import 'package:maprisma_ui/skin.dart';
import 'package:maprisma_ui/update.dart';
import 'package:maprisma_ui/window.dart' show EscFallback;
import 'package:maprisma_ui/window_style.dart' show WindowStyleWatcher;
import 'package:path/path.dart' as p;

import 'app_state.dart';
import 'desktop_look.dart';
import 'i18n.dart';
import 'pages/analyze_page.dart';
import 'pages/help_page.dart';
import 'pages/history_page.dart';
import 'pages/map_page.dart';
import 'pages/settings_page.dart';
import 'pages/stats_page.dart';
import 'pages/today_page.dart';
import 'theme.dart';
import 'widgets/quick_note_dialog.dart';
import 'window.dart';

/// Root Maprisma AI Monitor desktop application.
///
/// Integrates COSMIC, KDE Plasma, and Hyprland desktop look (`readDesktopLook`),
/// `~/.config/maprisma/windows.json` transparency (`WindowStyleWatcher`),
/// `WindowSizeKeeper` (respecting KDE KWin tiling & Hyprland state quirks),
/// `EscFallback` (Rule 5a), F12 private PNG screenshots, and lifecycle gating.
class AiMonitorApp extends StatefulWidget {
  const AiMonitorApp({
    super.key,
    required this.state,
    this.followWindowStyle = true,
    this.followDesktopLook = true,
    this.enableWindowKeepers = true,
    this.screenshots,
    this.updater,
    this.startUpdater = false,
  });

  final AppState state;
  final bool followWindowStyle;
  final bool followDesktopLook;
  final bool enableWindowKeepers;

  /// Optional folder override for F12 screenshots (used in tests).
  final String? screenshots;

  final Updater? updater;
  final bool startUpdater;

  @override
  State<AiMonitorApp> createState() => _AiMonitorAppState();
}

class _AiMonitorAppState extends State<AiMonitorApp> with WidgetsBindingObserver {
  final GlobalKey _shotKey = GlobalKey();
  final GlobalKey<NavigatorState> _navigator = GlobalKey<NavigatorState>();
  final GlobalKey<ScaffoldMessengerState> _messenger = GlobalKey<ScaffoldMessengerState>();
  late final EscFallback _esc;
  late final Updater _updater;
  late final bool _ownsUpdater;
  WindowStyleWatcher? _windowStyle;
  GlobalSkinWatcher? _globalSkin;
  WindowSizeKeeper? _sizeKeeper;
  Timer? _lookTimer;
  Map<String, dynamic> _desktopLook = const {};
  bool? _lastDarkTitlebar;
  bool _shooting = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_f12);

    _esc = EscFallback(
      onClose: AppWindow.hide,
      sidePage: () => widget.state.hasSidePage,
      onBack: () => widget.state.goBack(),
    )..attach();

    if (Platform.isWindows) {
      final ts = TrayStrings(widget.state.i18n.effectiveLanguage);
      unawaited(
        WindowsTrayClient.defaultClient.setLabels(
          open: '${ts.tr('Open')} – Maprisma AI Journal',
          quit: ts.tr('Quit'),
        ),
      );
    }

    _ownsUpdater = widget.updater == null;
    _updater = widget.updater ??
        Updater(
          UpdateApp(
            id: 'ai-monitor',
            repo: 'maprisma/ai-monitor',
            assetPrefix: 'Maprisma-AI-Journal',
            version: _readInstalledAppVersion(),
          ),
          language: widget.state.i18n.effectiveLanguage,
        );
    if (widget.startUpdater && !Platform.environment.containsKey('FLUTTER_TEST')) {
      unawaited(_updater.start());
    }

    if (widget.followWindowStyle) {
      _windowStyle = WindowStyleWatcher();
      _globalSkin = GlobalSkinWatcher();
    }
    if (widget.followDesktopLook) {
      _refreshDesktopLook();
      _lookTimer = Timer.periodic(
        const Duration(seconds: 3),
        (_) => _refreshDesktopLook(),
      );
    }
    if (widget.enableWindowKeepers) {
      _initWindowSizeKeeper();
    }
  }

  static String _readInstalledAppVersion({String fallback = '0.3.13'}) {
    if (Platform.isLinux) return readInstalledAppVersion(fallback: '0.0.0-dev');
    try {
      final exeDir = File(Platform.resolvedExecutable).parent.path;
      final file = File(p.join(exeDir, 'data', 'flutter_assets', 'version.json'));
      if (file.existsSync()) {
        final decoded = jsonDecode(file.readAsStringSync());
        if (decoded is Map) {
          final raw = decoded['version'];
          if (raw is String && raw.trim().isNotEmpty) {
            return raw.trim().split('+').first;
          }
        }
      }
    } on Object {
      // Fall back to compile-time fallback (e.g. under flutter_tester).
    }
    return fallback;
  }

  void _initWindowSizeKeeper() {
    final prefs = AppUiPrefs.read();
    final saved = parseWindowSize(prefs['window_size']);
    if (saved != null && !tiledByMaprismaTiling(appId)) {
      AppWindow.resize(saved.$1, saved.$2);
    }
    _sizeKeeper = WindowSizeKeeper(
      geometry: AppWindow.geometry,
      saved: saved,
      tiled: () => tiledByMaprismaTiling(appId),
      save: (width, height) async {
        AppUiPrefs.update((p) => p['window_size'] = [width, height]);
      },
    );
  }

  Future<void> _refreshDesktopLook() async {
    try {
      final look = await readDesktopLook();
      // Every 3 s: rebuild the whole app only when the look changed.
      if (!mounted || sameDesktopLook(_desktopLook, look)) return;
      setState(() => _desktopLook = look);
    } on Object {
      // Fall back cleanly to platform theme on generic desktops.
    }
  }

  void _syncTitlebar(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    if (_lastDarkTitlebar == dark) return;
    _lastDarkTitlebar = dark;
    AppWindow.titlebar(dark);
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    _sizeKeeper?.resized();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    // Keep live DB polling and the running clock active while the window is
    // visible (resumed or inactive), but scan agent configs only when focused.
    final visible = state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
    final focused = state == AppLifecycleState.resumed;
    widget.state.setWindowState(visible: visible, focused: focused);
    if (!visible) {
      _sizeKeeper?.flush();
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_f12);
    _sizeKeeper?.flush();
    _sizeKeeper?.dispose();
    _lookTimer?.cancel();
    _windowStyle?.dispose();
    _globalSkin?.dispose();
    if (_ownsUpdater) {
      _updater.dispose();
    }
    _esc.detach();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  bool _f12(KeyEvent event) {
    if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.f12) {
      return false;
    }
    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed ||
        keys.isShiftPressed ||
        keys.isAltPressed ||
        keys.isMetaPressed) {
      return false;
    }
    if (!widget.state.screenshotKey) return false;
    unawaited(takeScreenshot());
    return true;
  }

  void _toast(String text) {
    _messenger.currentState?.showSnackBar(SnackBar(content: Text(text)));
  }

  static String _why(Object error) => switch (error) {
    FileSystemException(:final osError?) => osError.message,
    FileSystemException(:final message) => message,
    _ => '$error',
  };

  Future<void> takeScreenshot() async {
    if (_shooting) return;
    _shooting = true;
    final i18n = widget.state.i18n;
    String path;
    try {
      final boundary = _shotKey.currentContext?.findRenderObject();
      if (boundary is! RenderRepaintBoundary ||
          !boundary.hasSize ||
          boundary.size.isEmpty) {
        throw StateError('empty');
      }
      final image = await boundary.toImage(
        pixelRatio: View.of(context).devicePixelRatio,
      );
      final ByteData? png;
      try {
        png = await image.toByteData(format: ui.ImageByteFormat.png);
      } finally {
        image.dispose();
      }
      if (png == null) throw StateError('empty');
      path = saveScreenshot(
        widget.screenshots ?? screenshotFolder(appName: appDisplayName),
        png.buffer.asUint8List(),
        filePrefix: 'maprisma-ai-monitor',
      );
    } on Object catch (e) {
      _shooting = false;
      if (mounted) _toast(i18n.tr('shotFailed', [_why(e)]));
      return;
    }
    try {
      final where = _navigator.currentContext;
      if (where != null && where.mounted) {
        final note = await showDialog<String>(
          context: where,
          builder: (_) => ScreenshotNoteDialog(path: path, i18n: i18n),
        );
        try {
          saveScreenshotNote(path, note ?? '');
        } on Object catch (e) {
          if (mounted) _toast(i18n.tr('shotNoteFailed', [_why(e)]));
        }
      }
    } finally {
      _shooting = false;
    }
  }

  Widget _buildMaterialApp(double alpha) {
    final effectiveSkin = resolveAppSkin(
      widget.state.skinSetting,
      globalSkin: _globalSkin?.value ??
          (widget.followWindowStyle ? null : 'native'),
    );
    final lightTheme = buildDesktopTheme(
      platformBrightness: Brightness.light,
      look: _desktopLook,
      windowAlpha: alpha,
      skin: effectiveSkin,
    );
    final darkTheme = buildDesktopTheme(
      platformBrightness: Brightness.dark,
      look: _desktopLook,
      windowAlpha: alpha,
      skin: effectiveSkin,
    );
    final hasDesktopBg =
        _desktopLook['colors'] is Map &&
        (_desktopLook['colors'] as Map)['background'] is String;
    final activeTheme = hasDesktopBg ? lightTheme : null;
    if (hasDesktopBg) {
      _syncTitlebar(lightTheme.brightness);
    }

    return MaterialApp(
      title: appDisplayName,
      debugShowCheckedModeBanner: false,
      navigatorKey: _navigator,
      scaffoldMessengerKey: _messenger,
      theme: activeTheme ?? lightTheme,
      darkTheme: activeTheme ?? darkTheme,
      themeMode: hasDesktopBg ? ThemeMode.light : ThemeMode.system,
      navigatorObservers: [_esc],
      builder: (context, child) {
        if (!hasDesktopBg) {
          _syncTitlebar(Theme.of(context).brightness);
        }
        return RepaintBoundary(
          key: _shotKey,
          child: _esc.wrap(child ?? const SizedBox.shrink()),
        );
      },
      home: AiMonitorShell(state: widget.state, updater: _updater),
    );
  }

  @override
  Widget build(BuildContext context) {
    final listenables = <Listenable>[
      widget.state,
      ?_windowStyle,
      ?_globalSkin,
    ];
    return ListenableBuilder(
      listenable: Listenable.merge(listenables),
      builder: (context, _) => _buildMaterialApp(_windowStyle?.value ?? 1.0),
    );
  }
}

/// Main shell with top tab bar (Map, Today, History, Stats, Analyze), Refresh,
/// Help (ⓘ), Settings (⚙), and keyboard shortcuts (`1`–`5`, `?`, `Backspace`, `F12`).
class AiMonitorShell extends StatefulWidget {
  const AiMonitorShell({
    super.key,
    required this.state,
    this.onScreenshot,
    this.updater,
  });

  final AppState state;
  final VoidCallback? onScreenshot;
  final Updater? updater;

  @override
  State<AiMonitorShell> createState() => _AiMonitorShellState();
}

class _AiMonitorShellState extends State<AiMonitorShell> {
  final FocusNode _keyFocus = FocusNode();

  @override
  void dispose() {
    _keyFocus.dispose();
    super.dispose();
  }

  bool _isTypingInTextField() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    if (ctx.widget is EditableText) return true;
    return ctx.findAncestorStateOfType<EditableTextState>() != null;
  }

  KeyEventResult _handleKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (_isTypingInTextField()) return KeyEventResult.ignored;
    if (ModalRoute.of(context)?.isCurrent == false) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.backspace) {
      if (widget.state.goBack()) return KeyEventResult.handled;
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    if ((keys.isControlPressed || keys.isMetaPressed) &&
        !keys.isAltPressed &&
        event.logicalKey == LogicalKeyboardKey.keyK) {
      widget.state.focusHistorySearch();
      return KeyEventResult.handled;
    }
    final char = event.character;
    if (char == '?') {
      if (widget.state.helpOpen) {
        widget.state.goBack();
      } else {
        widget.state.openHelp();
      }
      return KeyEventResult.handled;
    }
    if (!keys.isControlPressed &&
        !keys.isAltPressed &&
        !keys.isMetaPressed &&
        !widget.state.settingsOpen &&
        !widget.state.helpOpen) {
      if (char == 'n') {
        unawaited(openQuickNoteDialog(context, widget.state));
        return KeyEventResult.handled;
      }
      switch (char) {
        case '1':
          widget.state.setTab(MonitorTab.map);
          return KeyEventResult.handled;
        case '2':
          widget.state.setTab(MonitorTab.today);
          return KeyEventResult.handled;
        case '3':
          widget.state.setTab(MonitorTab.history);
          return KeyEventResult.handled;
        case '4':
          widget.state.setTab(MonitorTab.stats);
          return KeyEventResult.handled;
        case '5':
          widget.state.setTab(MonitorTab.analyze);
          return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.state,
      builder: (context, _) {
        final s = widget.state;
        final i18n = s.i18n;
        final scheme = Theme.of(context).colorScheme;
        final runningGreen = markColorsOf(context).running;

        Widget body;
        if (s.settingsOpen) {
          body = MonitorSettingsPage(state: s, updater: widget.updater);
        } else if (s.helpOpen) {
          body = MonitorHelpPage(state: s);
        } else {
          body = switch (s.tab) {
            MonitorTab.map => MapPage(state: s),
            MonitorTab.today => TodayPage(state: s),
            MonitorTab.history => HistoryPage(state: s),
            MonitorTab.stats => StatsPage(state: s),
            MonitorTab.analyze => AnalyzePage(state: s),
          };
        }

        final screenWidth = MediaQuery.sizeOf(context).width;
        final narrowHeader = screenWidth < 760;
        final statusDot = Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: s.isReceivingData ? runningGreen : scheme.outlineVariant,
          ),
        );
        final tabButton = SegmentedButton<MonitorTab>(
          showSelectedIcon: false,
          style: ButtonStyle(
            visualDensity: VisualDensity.compact,
            padding: narrowHeader
                ? const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 8))
                : null,
          ),
          segments: [
            ButtonSegment(value: MonitorTab.map, label: Text(i18n.tr('tabMap'))),
            ButtonSegment(value: MonitorTab.today, label: Text(i18n.tr('tabToday'))),
            ButtonSegment(value: MonitorTab.history, label: Text(i18n.tr('tabHistory'))),
            ButtonSegment(value: MonitorTab.stats, label: Text(i18n.tr('tabStats'))),
            ButtonSegment(value: MonitorTab.analyze, label: Text(i18n.tr('tabAnalyze'))),
          ],
          selected: {s.tab},
          onSelectionChanged: (sel) => s.setTab(sel.first),
        );
        final actionButtons = <Widget>[
          if (widget.updater != null) ...[
            UpdateHeaderButton(
              updater: widget.updater!,
              onOpenSettings: s.openSettings,
              language: i18n.effectiveLanguage,
            ),
            const SizedBox(width: 4),
          ],
          IconButton(
            key: const ValueKey('shell-quick-note-btn'),
            tooltip: '${i18n.tr('quickLogBtn')} (n)',
            onPressed: () => openQuickNoteDialog(context, s),
            icon: const Icon(Icons.note_add_outlined, size: 18),
          ),
          IconButton(
            tooltip: i18n.tr('refresh'),
            onPressed: s.refreshAll,
            icon: const Icon(Icons.refresh, size: 18),
          ),
          IconButton(
            tooltip: i18n.tr('help'),
            onPressed: s.helpOpen ? s.goBack : s.openHelp,
            icon: Icon(
              s.helpOpen ? Icons.info : Icons.info_outline,
              size: 18,
            ),
          ),
          IconButton(
            tooltip: i18n.tr('settings'),
            onPressed: s.settingsOpen ? s.goBack : s.openSettings,
            icon: Icon(
              s.settingsOpen ? Icons.settings : Icons.settings_outlined,
              size: 18,
            ),
          ),
        ];

        return Focus(
          focusNode: _keyFocus,
          autofocus: true,
          onKeyEvent: _handleKey,
          child: Scaffold(
            body: Column(
              children: [
                Material(
                  color: scheme.surfaceContainerLow,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    child: narrowHeader
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  statusDot,
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      appDisplayName,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                  ...actionButtons,
                                ],
                              ),
                              const SizedBox(height: 6),
                              SizedBox(
                                key: const ValueKey('narrow-nav-row'),
                                width: double.infinity,
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: Alignment.centerLeft,
                                  child: tabButton,
                                ),
                              ),
                            ],
                          )
                        : Row(
                            children: [
                              statusDot,
                              const SizedBox(width: 8),
                              Text(
                                appDisplayName,
                                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: tabButton,
                                ),
                              ),
                              const SizedBox(width: 8),
                              ...actionButtons,
                            ],
                          ),
                  ),
                ),
                const Divider(height: 1),
                if (s.storeError != null)
                  Container(
                    width: double.infinity,
                    color: scheme.errorContainer,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    child: Text(
                      s.storeError!,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onErrorContainer,
                      ),
                    ),
                  ),
                Expanded(child: body),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// "Screenshot saved": shows the saved path and an optional note field (Done, Enter, Esc keep the text).
class ScreenshotNoteDialog extends StatefulWidget {
  const ScreenshotNoteDialog({super.key, required this.path, required this.i18n});

  final String path;
  final AiMonitorI18n i18n;

  @override
  State<ScreenshotNoteDialog> createState() => _ScreenshotNoteDialogState();
}

class _ScreenshotNoteDialogState extends State<ScreenshotNoteDialog> {
  final _note = TextEditingController();

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  void _done() => Navigator.pop(context, _note.text);

  @override
  Widget build(BuildContext context) => PopScope<String>(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _done();
    },
    child: AlertDialog(
      title: Text(widget.i18n.tr('shotSaved')),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText(widget.i18n.tr('shotSavedAs', [homeShort(widget.path)])),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('screenshot-note'),
              controller: _note,
              autofocus: true,
              maxLength: screenshotNoteLimit,
              decoration: InputDecoration(
                hintText: widget.i18n.tr('shotNote'),
                counterText: '',
              ),
              onSubmitted: (_) => _done(),
            ),
          ],
        ),
      ),
      actions: [
        FilledButton(onPressed: _done, child: Text(widget.i18n.tr('shotDone'))),
      ],
    ),
  );
}
