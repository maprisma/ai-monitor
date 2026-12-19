import 'package:flutter/material.dart';
import 'package:maprisma_ui/settings.dart' show MaprismaStyleExtension;
import 'package:maprisma_ui/skin.dart';
import 'package:maprisma_ui/window_style.dart' show withWindowAlpha;

Color? _hexColor(Map<dynamic, dynamic> colors, String key) {
  final value = colors[key];
  if (value is! String || !RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(value)) {
    return null;
  }
  return Color(0xff000000 | int.parse(value.substring(1), radix: 16));
}

String? _fontFamily(Map<dynamic, dynamic>? fonts, String key) {
  final value = fonts?[key];
  return value is String && value.trim().isNotEmpty ? value.trim() : null;
}

/// Desktop-derived semantic status colors (green running indicator, amber warning).
class MarkColors extends ThemeExtension<MarkColors> {
  const MarkColors({required this.running, required this.warn});

  final Color running;
  final Color warn;

  @override
  MarkColors copyWith({Color? running, Color? warn}) =>
      MarkColors(running: running ?? this.running, warn: warn ?? this.warn);

  @override
  MarkColors lerp(MarkColors? other, double t) => other ?? this;
}

/// Monospace font from the desktop look (`fonts.mono`).
class AppFonts extends ThemeExtension<AppFonts> {
  const AppFonts({this.mono});

  final String? mono;

  @override
  AppFonts copyWith({String? mono}) => AppFonts(mono: mono ?? this.mono);

  @override
  AppFonts lerp(AppFonts? other, double t) => other ?? this;
}

MarkColors markColorsOf(BuildContext context) =>
    Theme.of(context).extension<MarkColors>() ??
    const MarkColors(running: Color(0xff3a944a), warn: Color(0xffd97706));

String monoFontOf(BuildContext context) =>
    Theme.of(context).extension<AppFonts>()?.mono ?? 'monospace';

/// Build a Material 3 theme matching the live COSMIC / KDE Plasma / Hyprland
/// desktop palette, fonts, and corner radius, then apply `~/.config/maprisma/windows.json`
/// transparency via [withWindowAlpha].
ThemeData buildDesktopTheme({
  required Brightness platformBrightness,
  required Map<String, dynamic> look,
  required double windowAlpha,
  String? skin,
}) {
  final colors = look['colors'] is Map ? look['colors'] as Map : const {};
  final fonts = look['fonts'] is Map ? look['fonts'] as Map : null;
  final rawRadius = look['rounding'];
  final radius = (rawRadius is num && rawRadius >= 0 && rawRadius <= 24)
      ? rawRadius.toDouble()
      : 12.0;

  final background = _hexColor(colors, 'background');
  final brightness = background == null
      ? platformBrightness
      : (background.computeLuminance() < 0.5 ? Brightness.dark : Brightness.light);

  final accent = _hexColor(colors, 'accent') ?? const Color(0xff3584e4);
  var scheme = ColorScheme.fromSeed(seedColor: accent, brightness: brightness);

  if (background != null) {
    final foreground = _hexColor(colors, 'foreground') ?? scheme.onSurface;
    Color step(double amount) => Color.lerp(background, foreground, amount)!;
    final muted = _hexColor(colors, 'muted');
    scheme = scheme.copyWith(
      primary: accent,
      onPrimary: accent.computeLuminance() > 0.4 ? Colors.black : Colors.white,
      surface: background,
      onSurface: foreground,
      onSurfaceVariant: muted == null ? step(0.6) : Color.lerp(muted, foreground, 0.35),
      surfaceContainerLowest: step(0.02),
      surfaceContainerLow: step(0.05),
      surfaceContainer: step(0.08),
      surfaceContainerHigh: step(0.11),
      surfaceContainerHighest: step(0.14),
      outlineVariant: step(0.18),
      secondaryContainer: _hexColor(colors, 'selection') ?? step(0.2),
      error: _hexColor(colors, 'red') ?? scheme.error,
    );
  }

  final runningGreen = _hexColor(colors, 'green') ?? const Color(0xff4caf50);
  final warnAmber = _hexColor(colors, 'yellow') ?? const Color(0xfff59e0b);
  final cardShape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius));

  final base = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    fontFamily: _fontFamily(fonts, 'ui'),
    scaffoldBackgroundColor: scheme.surface,
    cardTheme: CardThemeData(
      color: scheme.surfaceContainer,
      elevation: 0,
      shape: cardShape,
      margin: EdgeInsets.zero,
    ),
    extensions: [
      MaprismaStyleExtension(
        radius: radius,
        monoFontFamily: _fontFamily(fonts, 'mono'),
      ),
      MarkColors(running: runningGreen, warn: warnAmber),
      AppFonts(mono: _fontFamily(fonts, 'mono')),
    ],
  );

  return withWindowAlpha(applySkin(base, skin, radius: radius), windowAlpha);
}
