import 'package:flutter/material.dart';

/// CapCut-inspired dark theme design tokens for Clip Editor.
class EditorTheme {
  EditorTheme._();

  // Background surfaces
  static const Color background = Color(0xFF1E2025);
  static const Color panelSurface = Color(0xFF25282D);
  static const Color secondarySurface = Color(0xFF30343B);
  static const Color surfaceHover = Color(0xFF383C44);
  static const Color surfaceActive = Color(0xFF40454E);

  // Borders & Dividers
  static const Color border = Color(0xFF3B4048);
  static const Color borderLight = Color(0xFF4A505A);

  // Typography
  static const Color textPrimary = Color(0xFFF1F3F5);
  static const Color textSecondary = Color(0xFFA5ABB4);
  static const Color textMuted = Color(0xFF717882);

  // Accents
  static const Color accent = Color(0xFF35BFCB); // CapCut cyan
  static const Color accentHover = Color(0xFF42CFDB);
  static const Color accentSubtle = Color(0x1F35BFCB);

  // Functional status colors
  static const Color success = Color(0xFF4EBE7B);
  static const Color warning = Color(0xFFE5A93C);
  static const Color danger = Color(0xFFE05353);

  /// Creates a unified dark [ThemeData] matching CapCut editor styling.
  static ThemeData get darkTheme {
    return ThemeData.dark().copyWith(
      scaffoldBackgroundColor: background,
      colorScheme: const ColorScheme.dark(
        surface: panelSurface,
        primary: accent,
        secondary: accent,
        onSurface: textPrimary,
        onPrimary: Color(0xFF121417),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: panelSurface,
        foregroundColor: textPrimary,
        elevation: 0,
        titleTextStyle: TextStyle(
          color: textPrimary,
          fontSize: 14,
          fontWeight: FontWeight.w600,
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: border,
        thickness: 1,
        space: 1,
      ),
      iconTheme: const IconThemeData(
        color: textSecondary,
        size: 18,
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: const Color(0xFF1A1C20),
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: border),
        ),
        textStyle: const TextStyle(color: textPrimary, fontSize: 11),
      ),
    );
  }
}

/// Centralized layout and dimension tokens for the timeline editor.
class TimelineTheme {
  TimelineTheme._();

  /// Standard track header width across ruler, tracks, and playhead.
  static const double trackHeaderWidth = 130.0;

  /// Default base horizontal scale (unzoomed pixels per second).
  static const double defaultPixelsPerSecond = 100.0;

  /// Default vertical height for each timeline track.
  static const double trackHeight = 60.0;

  /// Vertical height of the timeline ruler.
  static const double rulerHeight = 30.0;

  /// Height of the persistent horizontal scrollbar.
  static const double scrollbarHeight = 14.0;

  /// Canonical accent color for each timeline track/clip type.
  static Color trackColor(String trackType) {
    switch (trackType) {
      case 'audio':
        return const Color(0xFF2AA889);
      case 'caption':
        return const Color(0xFF8B5CF6);
      case 'text':
        return const Color(0xFFE07A38);
      case 'video':
      default:
        return const Color(0xFF3A7BD5);
    }
  }
}
