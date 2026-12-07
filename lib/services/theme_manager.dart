import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ThemeManager extends ChangeNotifier {
  static final ThemeManager instance = ThemeManager._internal();
  ThemeManager._internal() {
    _loadThemePreference();
  }

  ThemeMode _themeMode = ThemeMode.dark;
  ThemeMode get themeMode => _themeMode;
  bool get isDarkMode => _themeMode == ThemeMode.dark;

  bool _isDynamicBackgroundEnabled = true;
  bool get isDynamicBackgroundEnabled => _isDynamicBackgroundEnabled;

  bool _isAmbientMode = false;
  bool get isAmbientMode => _isAmbientMode;

  static SystemUiOverlayStyle overlayStyleFor(bool isDark) {
    return SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      systemNavigationBarContrastEnforced: false,
    );
  }

  Future<void> _loadThemePreference() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final isDark = prefs.getBool('is_dark_theme') ?? true;
      _themeMode = isDark ? ThemeMode.dark : ThemeMode.light;
      _isDynamicBackgroundEnabled = prefs.getBool('is_dynamic_bg_enabled') ?? true;
      _isAmbientMode = prefs.getBool('is_ambient_mode') ?? false;
      SystemChrome.setSystemUIOverlayStyle(overlayStyleFor(isDark));
      notifyListeners();
    } catch (_) {}
  }

  Future<void> setAmbientMode(bool value) async {
    _isAmbientMode = value;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('is_ambient_mode', value);
    } catch (_) {}
  }

  Future<void> toggleTheme() async {
    _themeMode = isDarkMode ? ThemeMode.light : ThemeMode.dark;
    SystemChrome.setSystemUIOverlayStyle(overlayStyleFor(isDarkMode));
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('is_dark_theme', isDarkMode);
    } catch (_) {}
  }

  Future<void> toggleDynamicBackground() async {
    _isDynamicBackgroundEnabled = !_isDynamicBackgroundEnabled;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('is_dynamic_bg_enabled', _isDynamicBackgroundEnabled);
    } catch (_) {}
  }

  // ── Aurora Atmosphere & Frosted Glass Tokens (Stitch Spec) ───────────
  static const Color accentCyan         = Color(0xFF06B6D4); // Stitch Aurora Cyan (rgb(6, 182, 212))
  static const Color accentCyanNeon     = Color(0xFF22D3EE); // Stitch Aurora Neon (rgb(34, 211, 238))
  static const Color accentTeal         = Color(0xFF14B8A6); // Stitch Teal Bloom
  static const Color accentBlue         = Color(0xFF0EA5E9); // Sky / Electric Blue
  static const Color accentElectricBlue = Color(0xFF0072FF); // Deep Electric Blue
  static const Color accentRed          = Color(0xFFD9535F); // Soft Muted Distress Red (fallback)
  static const Color accentRedLight     = Color(0xFFC25B63); // Calm Dusty Red for Light Mode
  static const Color accentRedDark      = Color(0xFFE05263); // Soft Rich Red for Dark Mode
  static const Color dullBlueLight      = Color(0xFF6B9AC4); // Calm Dull Blue for Light Mode
  static const Color dullBlueDark       = Color(0xFF5682B1); // Calm Dull Blue for Dark Mode
  static const Color accentGreen        = Color(0xFF10B981); // Emerald Bloom (rgb(16, 185, 129))
  static const Color accentAmber        = Color(0xFFFF5E3A); // Distress Orange / Flame
  static const Color accentSlate        = Color(0xFF64748B); // Slate Muted

  /// Eye-friendly muted red: noticeably duller/softer in Light Mode, rich & easy on eyes in Dark Mode
  static Color mutedRed(bool isDark) => isDark ? accentRedDark : accentRedLight;

  /// Calm dull steel-blue used for Scan Contact QR and Unknown Contact UI
  static Color dullBlue(bool isDark) => isDark ? dullBlueDark : dullBlueLight;

  // Light Mode Colors
  static const Color lightBg          = Color(0xFFF8FAFC);
  static const Color lightSurface     = Color(0xFFFFFFFF);
  static const Color lightSurfaceAlt  = Color(0xFFF1F5F9);
  static const Color lightBorder      = Color(0xFFE2E8F0);
  static const Color lightText        = Color(0xFF0F172A);
  static const Color lightTextMuted   = Color(0xFF64748B);

  // Dark Mode Colors (Refined Neutral Charcoal-Slate Hierarchy)
  static const Color darkBg           = Color(0xFF0A0D12); // Base Neutral Charcoal-Obsidian
  static const Color darkSurface      = Color(0xFF141920); // Level 1 Card / Input Surface
  static const Color darkSurfaceAlt   = Color(0xFF1E2631); // Level 2 Selected / Elevated Surface
  static const Color darkBorder       = Color(0xFF232B36); // Crisp 1px Neutral Card Border
  static const Color darkBorderActive = Color(0xFF344052); // Elevated 1px Active Border
  static const Color darkBorderSheen  = Color(0x4006B6D4); // Cyan Frosted Sheen (Ambient Mode)
  static const Color darkText         = Color(0xFFF1F5F9); // Calm High-Contrast Off-White
  static const Color darkTextMuted    = Color(0xFF94A3B8); // Refined Contrast Slate Text
  static const Color darkAccentBlue   = Color(0xFF38BDF8); // Calm Unified Dark Accent Blue

  /// Unified accent color for icons/highlights in Dark Mode (cyan only when Ambient Mode is ON)
  static Color darkAccent() => instance.isAmbientMode ? const Color(0xFF00F2FE) : darkAccentBlue;

  /// Centralized Sherika display typography used strictly for tab names and 'flare' headers/splash title.
  /// Uses FontWeight.w400 so Skia renders the native ExtraBold glyph outlines of sherika-extrabold.otf
  /// crisply without synthetic double-bolding.
  static TextStyle displayHeadingStyle({
    required double fontSize,
    FontWeight fontWeight = FontWeight.w700,
    double? letterSpacing,
    Color? color,
  }) {
    return TextStyle(
      fontFamily: 'Sherika',
      fontSize: fontSize,
      fontWeight: FontWeight.w400,
      letterSpacing: letterSpacing,
      color: color,
    );
  }

  /// Unified hairline border for Dark Mode (cyan tint only when Ambient Mode is ON)
  static Color darkHairline({bool elevated = false}) {
    if (instance.isAmbientMode) {
      return elevated ? const Color(0x4000F2FE) : const Color(0x2800F2FE);
    }
    return elevated ? darkBorderActive : darkBorder;
  }

  // Dark Theme
  static ThemeData get darkTheme => instance.getDarkTheme();

  ThemeData getDarkTheme() {
    final bg = _isAmbientMode ? const Color(0xFF071018) : darkBg;
    final surface = _isAmbientMode ? const Color(0xFF0D1929) : darkSurface;
    final surfaceAlt = _isAmbientMode ? const Color(0xFF142438) : darkSurfaceAlt;
    final border = _isAmbientMode ? const Color(0x2800F2FE) : darkBorder;
    final primary = _isAmbientMode ? const Color(0xFF00F2FE) : darkAccentBlue;

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      scaffoldBackgroundColor: bg,
      cardColor: surface,
      colorScheme: ColorScheme.dark(
        primary: primary,
        secondary: accentRedDark,
        surface: surface,
        surfaceContainerHighest: surfaceAlt,
        onSurface: darkText,
        outline: border,
      ),
      cardTheme: CardThemeData(
        color: surface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: border, width: 1),
        ),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        iconTheme: const IconThemeData(color: darkText),
        systemOverlayStyle: overlayStyleFor(true),
      ),
      textTheme: GoogleFonts.outfitTextTheme(ThemeData.dark().textTheme).apply(
        bodyColor: darkText,
        displayColor: darkText,
      ),
      dividerColor: border,
    );
  }

  // Light Theme (Clean Crisp Glass)
  static ThemeData get lightTheme {
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      scaffoldBackgroundColor: lightBg,
      cardColor: lightSurface,
      colorScheme: const ColorScheme.light(
        primary: accentBlue,
        secondary: accentRedLight,
        surface: lightSurface,
        surfaceContainerHighest: lightSurfaceAlt,
        onSurface: lightText,
        outline: lightBorder,
      ),
      cardTheme: CardThemeData(
        color: lightSurface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: lightBorder, width: 1),
        ),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        iconTheme: const IconThemeData(color: lightText),
        systemOverlayStyle: overlayStyleFor(false),
      ),
      textTheme: GoogleFonts.outfitTextTheme(ThemeData.light().textTheme).apply(
        bodyColor: lightText,
        displayColor: lightText,
      ),
      dividerColor: lightBorder,
    );
  }
}
