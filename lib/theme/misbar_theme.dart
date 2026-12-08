import 'package:material_ui/material_ui.dart';

const String kMisbarAppVersion = 'v1.0.0';
const String kMisbarDevName = 'حسام حسن مجرشي';
const String kMisbarDevEmail = 'Hossam.Majrashi@gmail.com';
const String kMisbarDevWebsite = 'https://hossam-majrashi.github.io/Works/';

enum MisbarThemeMode { dark, softDay }

class MisbarPalette {
  const MisbarPalette({
    required this.isDark,
    required this.bgCanvas,
    required this.bgSurface,
    required this.bgElevated,
    required this.bgTerminal,
    required this.borderSubtle,
    required this.borderStrong,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.accent,
    required this.accentBg,
    required this.accentText,
    required this.success,
    required this.successBg,
    required this.warning,
    required this.warningBg,
    required this.danger,
    required this.dangerBg,
    required this.info,
    required this.infoBg,
  });

  final bool isDark;
  final Color bgCanvas;
  final Color bgSurface;
  final Color bgElevated;
  final Color bgTerminal;
  final Color borderSubtle;
  final Color borderStrong;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color accent;
  final Color accentBg;
  final Color accentText;
  final Color success;
  final Color successBg;
  final Color warning;
  final Color warningBg;
  final Color danger;
  final Color dangerBg;
  final Color info;
  final Color infoBg;

  static const dark = MisbarPalette(
    isDark: true,
    bgCanvas: Color(0xFF0B0F17),
    bgSurface: Color(0xFF131A26),
    bgElevated: Color(0xFF1B2434),
    bgTerminal: Color(0xFF070A10),
    borderSubtle: Color(0xFF263248),
    borderStrong: Color(0xFF364663),
    textPrimary: Color(0xFFF1F5F9),
    textSecondary: Color(0xFF94A3B8),
    textMuted: Color(0xFF64748B),
    accent: Color(0xFF2DD4BF),
    accentBg: Color(0xFF0F2E2C),
    accentText: Color(0xFF06201E),
    success: Color(0xFF22C55E),
    successBg: Color(0xFF0D2B1B),
    warning: Color(0xFFF59E0B),
    warningBg: Color(0xFF2E210A),
    danger: Color(0xFFEF4444),
    dangerBg: Color(0xFF311015),
    info: Color(0xFF38BDF8),
    infoBg: Color(0xFF0C2538),
  );

  /// Comfortable low-glare slate-stone day palette (no harsh pure white).
  static const softDay = MisbarPalette(
    isDark: false,
    bgCanvas: Color(0xFFE6EAF0),
    bgSurface: Color(0xFFDCE1E9),
    bgElevated: Color(0xFFEFF2F6),
    bgTerminal: Color(0xFF111827),
    borderSubtle: Color(0xFFC4CCD8),
    borderStrong: Color(0xFF9BA8BC),
    textPrimary: Color(0xFF1E293B),
    textSecondary: Color(0xFF475569),
    textMuted: Color(0xFF64748B),
    accent: Color(0xFF0F766E),
    accentBg: Color(0xFFCCFBF1),
    accentText: Color(0xFFFFFFFF),
    success: Color(0xFF15803D),
    successBg: Color(0xFFDCFCE7),
    warning: Color(0xFFB45309),
    warningBg: Color(0xFFFEF3C7),
    danger: Color(0xFFB91C1C),
    dangerBg: Color(0xFFFEE2E2),
    info: Color(0xFF0369A1),
    infoBg: Color(0xFFE0F2FE),
  );

  static MisbarPalette of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<MisbarThemeScope>();
    return scope?.palette ?? dark;
  }
}

class MisbarThemeScope extends InheritedWidget {
  const MisbarThemeScope({
    super.key,
    required this.palette,
    required super.child,
  });

  final MisbarPalette palette;

  @override
  bool updateShouldNotify(MisbarThemeScope oldWidget) =>
      palette.isDark != oldWidget.palette.isDark;
}

ThemeData buildMisbarTheme(MisbarPalette p) {
  final base = p.isDark ? ThemeData.dark() : ThemeData.light();
  return base.copyWith(
    scaffoldBackgroundColor: p.bgCanvas,
    colorScheme: ColorScheme(
      brightness: p.isDark ? Brightness.dark : Brightness.light,
      primary: p.accent,
      onPrimary: p.accentText,
      secondary: p.info,
      onSecondary: p.accentText,
      error: p.danger,
      onError: const Color(0xFFFFFFFF),
      surface: p.bgSurface,
      onSurface: p.textPrimary,
    ),
    cardColor: p.bgSurface,
    dividerColor: p.borderSubtle,
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: p.isDark ? p.bgTerminal : p.bgElevated,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: p.borderStrong),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: p.borderSubtle),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: p.accent),
      ),
      hintStyle: TextStyle(color: p.textMuted, fontSize: 13),
    ),
  );
}

String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}
