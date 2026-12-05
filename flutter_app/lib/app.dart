import 'dart:async';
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
import 'package:maprisma_core_kit/files.dart' show PrivateFolder;
import 'package:maprisma_core_kit/screenshot.dart'
    show freeScreenshotName, screenshotFolder, screenshotStamp;
import 'package:maprisma_ui/window.dart' show EscFallback;
import 'package:maprisma_ui/window_style.dart' show WindowStyleWatcher;

import 'app_state.dart';
import 'pages/help_page.dart';
import 'pages/history_page.dart';
import 'pages/map_page.dart';
import 'pages/settings_page.dart';
import 'pages/stats_page.dart';
import 'pages/today_page.dart';
import 'theme.dart';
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
  });

  final AppState state;
  final bool followWindowStyle;
  final bool followDesktopLook;
  final bool enableWindowKeepers;

  @override
  State<AiMonitorApp> createState() => _AiMonitorAppState();
}

class _AiMonitorAppState extends State<AiMonitorApp> with WidgetsBindingObserver {
  final GlobalKey _shotKey = GlobalKey();
  late final EscFallback _esc;
  WindowStyleWatcher? _windowStyle;
  WindowSizeKeeper? _sizeKeeper;
  Timer? _lookTimer;
  Map<String, dynamic> _desktopLook = const {};
  bool? _lastDarkTitlebar;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _esc = EscFallback(
      onClose: AppWindow.hide,
      sidePage: () => widget.state.hasSidePage,
      onBack: () => widget.state.goBack(),
    )..attach();

    if (widget.followWindowStyle) {
      _windowStyle = WindowStyleWatcher();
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
      if (!mounted) return;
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
    _sizeKeeper?.flush();
    _sizeKeeper?.dispose();
    _lookTimer?.cancel();
    _windowStyle?.dispose();
    _esc.detach();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _captureF12Screenshot() async {
    try {
      final boundary =
          _shotKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return;
      final image = await boundary.toImage(pixelRatio: 1.0);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      if (data == null) return;
      final dirPath = screenshotFolder(appName: 'Maprisma AI Monitor');
      final folder = PrivateFolder.open(dirPath);
      try {
        folder.restrictToOwner();
        final name = freeScreenshotName(
          folder,
          screenshotStamp(DateTime.now()),
          filePrefix: 'ai-monitor',
        );
        folder.writeNew(name, data.buffer.asUint8List());
      } finally {
        folder.close();
      }
    } on Object {
      // Screenshot capture is best-effort.
    }
  }

  Widget _buildMaterialApp(double alpha) {
    final lightTheme = buildDesktopTheme(
      platformBrightness: Brightness.light,
      look: _desktopLook,
      windowAlpha: alpha,
    );
    final darkTheme = buildDesktopTheme(
      platformBrightness: Brightness.dark,
      look: _desktopLook,
      windowAlpha: alpha,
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
      theme: activeTheme ?? lightTheme,
      darkTheme: activeTheme ?? darkTheme,
      themeMode: hasDesktopBg ? ThemeMode.light : ThemeMode.system,
      navigatorObservers: [_esc],
      builder: (context, child) {
        if (!hasDesktopBg) {
          _syncTitlebar(Theme.of(context).brightness);
        }
        return _esc.wrap(
          RepaintBoundary(
            key: _shotKey,
            child: child ?? const SizedBox.shrink(),
          ),
        );
      },
      home: AiMonitorShell(
        state: widget.state,
        onScreenshot: _captureF12Screenshot,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final watcher = _windowStyle;
    if (watcher == null) {
      return _buildMaterialApp(1.0);
    }
    return ValueListenableBuilder<double>(
      valueListenable: watcher,
      builder: (context, alpha, _) => _buildMaterialApp(alpha),
    );
  }
}

/// Main shell with top tab bar (Map, Today, History, Stats), Refresh, Help (ⓘ),
/// Settings (⚙), and keyboard shortcuts (`1`–`4`, `?`, `Backspace`, `F12`).
class AiMonitorShell extends StatefulWidget {
  const AiMonitorShell({
    super.key,
    required this.state,
    this.onScreenshot,
  });

  final AppState state;
  final VoidCallback? onScreenshot;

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
    if (event.logicalKey == LogicalKeyboardKey.f12) {
      widget.onScreenshot?.call();
      return KeyEventResult.handled;
    }
    if (_isTypingInTextField()) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.backspace) {
      if (widget.state.goBack()) return KeyEventResult.handled;
      return KeyEventResult.ignored;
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
    if (!widget.state.settingsOpen && !widget.state.helpOpen) {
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
          body = MonitorSettingsPage(state: s);
        } else if (s.helpOpen) {
          body = MonitorHelpPage(state: s);
        } else {
          body = switch (s.tab) {
            MonitorTab.map => MapPage(state: s),
            MonitorTab.today => TodayPage(state: s),
            MonitorTab.history => HistoryPage(state: s),
            MonitorTab.stats => StatsPage(state: s),
          };
        }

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
                    child: Row(
                      children: [
                        Container(
                          width: 10,
                          height: 10,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: s.liveWorks.isNotEmpty
                                ? runningGreen
                                : scheme.outlineVariant,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: SegmentedButton<MonitorTab>(
                              showSelectedIcon: false,
                              segments: [
                                ButtonSegment(value: MonitorTab.map, label: Text(i18n.tr('tabMap'))),
                                ButtonSegment(value: MonitorTab.today, label: Text(i18n.tr('tabToday'))),
                                ButtonSegment(value: MonitorTab.history, label: Text(i18n.tr('tabHistory'))),
                                ButtonSegment(value: MonitorTab.stats, label: Text(i18n.tr('tabStats'))),
                              ],
                              selected: {s.tab},
                              onSelectionChanged: (sel) => s.setTab(sel.first),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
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
