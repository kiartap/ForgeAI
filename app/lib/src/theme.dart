/// ForgeAI 桌面端设计系统：对齐 DeepSeek Harness（DSH）的灰白极简体系。
///
/// 与无头网页端（console.html）共享同一套 token：白底、浅灰侧栏、
/// 细边框、28px 圆角输入卡片、墨色主按钮，不使用蓝紫渐变强调色。
library;

import 'package:material_ui/material_ui.dart';

class AppColors {
  static const Color bg = Color(0xFFFFFFFF);
  static const Color bgSubtle = Color(0xFFF9FAFB);
  static const Color bgMuted = Color(0xFFF3F4F6);
  static const Color bgHover = Color(0xFFF1F2F4);
  static const Color bgActive = Color(0xFFE9EAEE);
  static const Color sidebar = Color(0xFFF9FAFB);
  static const Color line = Color(0x14000000);
  static const Color lineStrong = Color(0x1F000000);
  static const Color ink = Color(0xFF151618);
  static const Color ink2 = Color(0xFF3A3D42);
  static const Color ink3 = Color(0xFF61666B);
  static const Color ink4 = Color(0xFF9AA0A6);
  static const Color accent = Color(0xFF151618);
  static const Color accentHover = Color(0xFF2B2B2F);
  static const Color accentSoft = Color(0xFFF1F2F4);
  static const Color accentLine = Color(0x1F000000);
  static const Color ok = Color(0xFF1A8754);
  static const Color okSoft = Color(0xFFEBF6F0);
  static const Color warn = Color(0xFFB07010);
  static const Color warnSoft = Color(0xFFFBF3E6);
  static const Color err = Color(0xFFCA2D2D);
  static const Color errSoft = Color(0xFFFBEBEB);
  static const Color purple = Color(0xFF5B5F66);
  static const Color purpleSoft = Color(0xFFF1F2F4);
  static const Color mono = Color(0xFF282A2E);
}

ThemeData buildAppTheme() {
  final ColorScheme scheme = ColorScheme.fromSeed(
    seedColor: AppColors.ink,
    brightness: Brightness.light,
  ).copyWith(
    primary: AppColors.ink,
    onPrimary: Colors.white,
    surface: AppColors.bg,
    onSurface: AppColors.ink,
    error: AppColors.err,
    outline: AppColors.lineStrong,
    outlineVariant: AppColors.line,
  );

  const TextStyle baseText = TextStyle(
    color: AppColors.ink,
    fontSize: 14,
    height: 1.55,
  );

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: AppColors.bg,
    dividerColor: AppColors.line,
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
    textTheme: const TextTheme(
      bodyLarge: baseText,
      bodyMedium: baseText,
      bodySmall: TextStyle(color: AppColors.ink3, fontSize: 12, height: 1.5),
      titleMedium: TextStyle(
          color: AppColors.ink, fontSize: 15, fontWeight: FontWeight.w600),
      titleSmall: TextStyle(
          color: AppColors.ink, fontSize: 13, fontWeight: FontWeight.w600),
      labelSmall: TextStyle(
          color: AppColors.ink4, fontSize: 11, fontWeight: FontWeight.w500),
    ),
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      filled: true,
      fillColor: AppColors.bg,
      hintStyle: const TextStyle(color: AppColors.ink4, fontSize: 13),
      labelStyle: const TextStyle(color: AppColors.ink3, fontSize: 12.5),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: AppColors.lineStrong),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: AppColors.ink3, width: 1.2),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: AppColors.err),
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: AppColors.ink,
        foregroundColor: Colors.white,
        disabledBackgroundColor: AppColors.bgMuted,
        disabledForegroundColor: AppColors.ink4,
        elevation: 0,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: AppColors.ink2,
        backgroundColor: AppColors.bg,
        side: const BorderSide(color: AppColors.lineStrong),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: AppColors.ink,
        textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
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
      thickness: WidgetStateProperty.all(6),
      radius: const Radius.circular(8),
      thumbColor: WidgetStateProperty.all(const Color(0x24000000)),
    ),
  );
}

/// 灰度品牌渐变（保留兼容，不再是蓝紫）。
const LinearGradient kBrandGradient = LinearGradient(
  begin: Alignment.topLeft,
  end: Alignment.bottomRight,
  colors: <Color>[Color(0xFF1F2023), Color(0xFF3A3C41)],
);
