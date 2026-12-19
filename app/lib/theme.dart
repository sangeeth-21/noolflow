import 'package:flutter/material.dart';

/// Brand colours sampled from the Noolflow logo.
class Brand {
  static const navy = Color(0xFF011A44);
  static const orange = Color(0xFFFE4302);
  static const orangeSoft = Color(0xFFFFEDE5);
  static const navySoft = Color(0xFFE8ECF4);
  static const background = Color(0xFFF7F8FB);
  static const surface = Colors.white;
  static const border = Color(0xFFE3E6EE);
  static const textMuted = Color(0xFF5B6478);
  static const success = Color(0xFF12A150);
  static const error = Color(0xFFD92D20);

  static const font = 'PlusJakartaSans';
}

ThemeData buildTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: Brand.orange,
    primary: Brand.orange,
    onPrimary: Colors.white,
    secondary: Brand.navy,
    onSecondary: Colors.white,
    surface: Brand.surface,
    onSurface: Brand.navy,
    error: Brand.error,
  );

  final base = ThemeData(useMaterial3: true, colorScheme: scheme, fontFamily: Brand.font);
  final text = base.textTheme.apply(bodyColor: Brand.navy, displayColor: Brand.navy);

  OutlineInputBorder border(Color c, [double w = 1]) => OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: c, width: w),
      );

  return base.copyWith(
    scaffoldBackgroundColor: Brand.background,
    textTheme: text.copyWith(
      headlineMedium: text.headlineMedium?.copyWith(fontWeight: FontWeight.w800, letterSpacing: -0.5),
      titleLarge: text.titleLarge?.copyWith(fontWeight: FontWeight.w700),
      titleMedium: text.titleMedium?.copyWith(fontWeight: FontWeight.w600),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: Brand.background,
      foregroundColor: Brand.navy,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(fontFamily: Brand.font, fontSize: 20, fontWeight: FontWeight.w800, color: Brand.navy),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      labelStyle: const TextStyle(color: Brand.textMuted, fontWeight: FontWeight.w500),
      floatingLabelStyle: const TextStyle(color: Brand.navy, fontWeight: FontWeight.w600),
      prefixIconColor: Brand.textMuted,
      border: border(Brand.border),
      enabledBorder: border(Brand.border),
      focusedBorder: border(Brand.orange, 1.6),
      errorBorder: border(Brand.error),
      focusedErrorBorder: border(Brand.error, 1.6),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: Brand.orange,
        foregroundColor: Colors.white,
        disabledBackgroundColor: Brand.orange.withValues(alpha: 0.5),
        disabledForegroundColor: Colors.white,
        minimumSize: const Size.fromHeight(54),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(fontFamily: Brand.font, fontSize: 16, fontWeight: FontWeight.w700),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: Brand.orange,
        textStyle: const TextStyle(fontFamily: Brand.font, fontWeight: FontWeight.w700),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      height: 68,
      indicatorColor: Brand.orangeSoft,
      indicatorShape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      iconTheme: WidgetStateProperty.resolveWith((s) => IconThemeData(
            color: s.contains(WidgetState.selected) ? Brand.orange : Brand.textMuted,
            size: 24,
          )),
      labelTextStyle: WidgetStateProperty.resolveWith((s) => TextStyle(
            fontFamily: Brand.font,
            fontSize: 12,
            fontWeight: s.contains(WidgetState.selected) ? FontWeight.w700 : FontWeight.w500,
            color: s.contains(WidgetState.selected) ? Brand.navy : Brand.textMuted,
          )),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: Brand.navy,
      contentTextStyle: const TextStyle(fontFamily: Brand.font, color: Colors.white, fontWeight: FontWeight.w500),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
  );
}
