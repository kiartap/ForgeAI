/// ForgeAI 桌面端设计系统：浅色、白灰分层、墨蓝主色。
///
/// 与网页控制台（console.html）使用同一套色板与圆角规范，保证两端观感一致。
library;

import 'package:material_ui/material_ui.dart';

class AppColors {
  static const Color bg = Color(0xFFFFFFFF);
  static const Color bgSubtle = Color(0xFFF7F8FA);
  static const Color bgMuted = Color(0xFFF1F3F6);
  static const Color bgHover = Color(0xFFEEF1F5);
  static const Color bgActive = Color(0xFFE7ECF5);
  static const Color sidebar = Color(0xFFFAFBFC);
  static const Color line = Color(0xFFE6E9EE);
  static const Color lineStrong = Color(0xFFD5DAE2);
  static const Color ink = Color(0xFF111827);
  static const Color ink2 = Color(0xFF374151);
  static const Color ink3 = Color(0xFF6B7280);
  static const Color ink4 = Color(0xFF9CA3AF);
  static const Color accent = Color(0xFF2F54EB);
  static const Color accentHover = Color(0xFF2444C9);
  static const Color accentSoft = Color(0xFFEEF2FF);
  static const Color accentLine = Color(0xFFD6DEFC);
  static const Color ok = Color(0xFF15803D);
  static const Color okSoft = Color(0xFFE8F7EE);
  static const Color warn = Color(0xFFB45309);
  static const Color warnSoft = Color(0xFFFEF4E6);
  static const Color err = Color(0xFFDC2626);
  static const Color errSoft = Color(0xFFFDECEC);
  static const Color purple = Color(0xFF6D4AFF);
  static const Color purpleSoft = Color(0xFFF1EEFF);
  static const Color mono = Color(0xFF334155);
}

ThemeData buildAppTheme() {
  final ColorScheme scheme = ColorScheme.fromSeed(
    seedColor: AppColors.accent,
    brightness: Brightness.light,
  ).copyWith(
    primary: AppColors.accent,
    onPrimary: Colors.white,
    surface: AppColors.bg,
    onSurface: AppColors.ink,
    error: AppColors.err,
    outline: AppColors.lineStrong,
    outlineVariant: AppColors.line,
  );

  const TextStyle baseText = TextStyle(
    color: AppColors.ink,
    fontSize: 13.5,
    height: 1.5,
  );

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: AppColors.bg,
    dividerColor: AppColors.line,
    splashFactory: InkSparkle.splashFactory,
    textTheme: const TextTheme(
      bodyLarge: baseText,
      bodyMedium: baseText,
      bodySmall: TextStyle(color: AppColors.ink3, fontSize: 12, height: 1.45),
      titleMedium: TextStyle(
          color: AppColors.ink, fontSize: 15, fontWeight: FontWeight.w600),
      titleSmall: TextStyle(
          color: AppColors.ink, fontSize: 13, fontWeight: FontWeight.w600),
      labelSmall: TextStyle(
          color: AppColors.ink4, fontSize: 11, fontWeight: FontWeight.w600),
    ),
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      filled: true,
      fillColor: AppColors.bg,
      hintStyle: const TextStyle(color: AppColors.ink4, fontSize: 13),
      labelStyle: const TextStyle(color: AppColors.ink3, fontSize: 12.5),
      contentPadding:
          const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(9),
        borderSide: const BorderSide(color: AppColors.lineStrong),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(9),
        borderSide: const BorderSide(color: AppColors.accent, width: 1.4),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(9),
        borderSide: const BorderSide(color: AppColors.err),
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: AppColors.accent,
        foregroundColor: Colors.white,
        disabledBackgroundColor: AppColors.bgMuted,
        disabledForegroundColor: AppColors.ink4,
        elevation: 0,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(9),
        ),
        textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: AppColors.ink2,
        backgroundColor: AppColors.bg,
        side: const BorderSide(color: AppColors.lineStrong),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(9),
        ),
        textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: AppColors.accent,
        textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
      ),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: AppColors.ink,
        borderRadius: BorderRadius.circular(7),
      ),
      textStyle: const TextStyle(color: Colors.white, fontSize: 11.5),
      waitDuration: const Duration(milliseconds: 400),
    ),
    scrollbarTheme: ScrollbarThemeData(
      thickness: WidgetStateProperty.all(7),
      radius: const Radius.circular(8),
      thumbColor: WidgetStateProperty.all(const Color(0xFFDDE1E8)),
    ),
  );
}

/// 渐变品牌色（Logo 磁贴等）。
const LinearGradient kBrandGradient = LinearGradient(
  begin: Alignment.topLeft,
  end: Alignment.bottomRight,
  colors: <Color>[Color(0xFF2F54EB), Color(0xFF6D4AFF)],
);