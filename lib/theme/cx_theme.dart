import 'dart:ui';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';

@immutable
class CxColors extends ThemeExtension<CxColors> {
  const CxColors({
    required this.glassSidebar,
    required this.glassTopbar,
    required this.glassContent,
    required this.glassCard,
    required this.glassCardHover,
    required this.glassSubtle,
    required this.borderSoft,
    required this.borderStrong,
    required this.text1,
    required this.text2,
    required this.text3,
    required this.accent,
    required this.accent2,
    required this.accentSoft,
    required this.accentGlow,
    required this.chartDown,
    required this.chartUp,
    required this.good,
    required this.goodGlow,
    required this.warn,
    required this.bad,
    required this.codeBg,
    required this.codeFg,
    required this.isDark,
  });

  final Color glassSidebar;
  final Color glassTopbar;
  final Color glassContent;
  final Color glassCard;
  final Color glassCardHover;
  final Color glassSubtle;
  final Color borderSoft;
  final Color borderStrong;
  final Color text1;
  final Color text2;
  final Color text3;
  final Color accent;
  final Color accent2;
  final Color accentSoft;
  final Color accentGlow;
  final Color chartDown;
  final Color chartUp;
  final Color good;
  final Color goodGlow;
  final Color warn;
  final Color bad;
  final Color codeBg;
  final Color codeFg;
  final bool isDark;

  ({Color background, Color foreground}) get disabledButtonColors => isDark
      ? (
          background: const Color.fromRGBO(118, 118, 128, 0.24),
          foreground: const Color.fromRGBO(235, 235, 245, 0.30),
        )
      : (
          background: const Color.fromRGBO(118, 118, 128, 0.12),
          foreground: const Color.fromRGBO(60, 60, 67, 0.30),
        );

  static const CxColors light = CxColors(
    glassSidebar: Color.fromRGBO(255, 255, 255, 0.64),
    glassTopbar: Color.fromRGBO(255, 255, 255, 0.76),
    glassContent: Color.fromRGBO(248, 250, 253, 0.86),
    glassCard: Color.fromRGBO(255, 255, 255, 0.90),
    glassCardHover: Color(0xFFFFFFFF),
    glassSubtle: Color.fromRGBO(15, 23, 42, 0.045),
    borderSoft: Color.fromRGBO(15, 23, 42, 0.075),
    borderStrong: Color.fromRGBO(15, 23, 42, 0.14),
    text1: Color(0xFF0F172A),
    text2: Color(0xFF334155),
    text3: Color(0xFF5B6678),
    accent: Color(0xFF007AFF),
    accent2: Color(0xFF38BDF8),
    accentSoft: Color.fromRGBO(0, 122, 255, 0.10),
    accentGlow: Color.fromRGBO(0, 122, 255, 0.28),
    chartDown: Color(0xFF007AFF),
    chartUp: Color(0xFF34C759),
    good: Color(0xFF10B981),
    goodGlow: Color.fromRGBO(16, 185, 129, 0.30),
    warn: Color(0xFFF59E0B),
    bad: Color(0xFFEF4444),
    codeBg: Color(0xFF11141C),
    codeFg: Color(0xFFE2E8F0),
    isDark: false,
  );

  static const CxColors dark = CxColors(
    glassSidebar: Color.fromRGBO(20, 22, 28, 0.72),
    glassTopbar: Color.fromRGBO(20, 22, 28, 0.78),
    glassContent: Color.fromRGBO(14, 16, 21, 0.86),
    glassCard: Color.fromRGBO(28, 31, 39, 0.82),
    glassCardHover: Color.fromRGBO(36, 40, 50, 0.92),
    glassSubtle: Color.fromRGBO(255, 255, 255, 0.06),
    borderSoft: Color.fromRGBO(255, 255, 255, 0.08),
    borderStrong: Color.fromRGBO(255, 255, 255, 0.16),
    text1: Color(0xFFF8FAFC),
    text2: Color(0xFFCBD5E1),
    text3: Color(0xFF8B9BB0),
    accent: Color(0xFF0A84FF),
    accent2: Color(0xFF38BDF8),
    accentSoft: Color.fromRGBO(10, 132, 255, 0.18),
    accentGlow: Color.fromRGBO(10, 132, 255, 0.36),
    chartDown: Color(0xFF0A84FF),
    chartUp: Color(0xFF30D158),
    good: Color(0xFF34D399),
    goodGlow: Color.fromRGBO(52, 211, 153, 0.36),
    warn: Color(0xFFFBBF24),
    bad: Color(0xFFF87171),
    codeBg: Color(0xFF0A0C10),
    codeFg: Color(0xFFE2E8F0),
    isDark: true,
  );

  @override
  CxColors copyWith() => this;

  @override
  CxColors lerp(ThemeExtension<CxColors>? other, double t) {
    if (other is! CxColors) return this;
    return t < 0.5 ? this : other;
  }
}

class _CxFonts {
  const _CxFonts(
    this.sans,
    this.fallback, {
    this.mono = 'JetBrainsMono',
    this.monoFallback = _mono,
  });

  final String sans;
  final List<String> fallback;
  final String mono;
  final List<String> monoFallback;

  static const _cjk = ['Noto Sans CJK SC', 'Noto Sans SC', 'sans-serif'];
  static const _mono = ['Cascadia Mono', 'Consolas', 'monospace', ..._cjk];
  static const _windows = ['Microsoft YaHei UI', 'Microsoft YaHei'];
  static const _apple = ['PingFang SC', 'Hiragino Sans GB'];

  static _CxFonts forPlatform(TargetPlatform platform) {
    // CanvasKit can use bundled fonts, not the browser's CSS font stack.
    if (kIsWeb) {
      return const _CxFonts(
        'Inter',
        ['Droid Sans Fallback', ..._cjk],
        monoFallback: ['Droid Sans Fallback', ..._mono],
      );
    }
    return switch (platform) {
      TargetPlatform.windows => const _CxFonts(
        'Segoe UI',
        [..._windows, 'Inter', ..._cjk],
        monoFallback: [
          'Cascadia Mono',
          'Consolas',
          ..._windows,
          'monospace',
          ..._cjk,
        ],
      ),
      TargetPlatform.macOS || TargetPlatform.iOS => const _CxFonts(
        'CupertinoSystemText',
        [..._apple, 'Inter', ..._cjk],
        mono: 'SF Mono',
        monoFallback: ['JetBrainsMono', ..._apple, ..._mono],
      ),
      TargetPlatform.android => const _CxFonts('Roboto', _cjk),
      _ => const _CxFonts('Inter', _cjk),
    };
  }
}

/// Only the phone layout adds extra size on top of the requested font size.
const double mobileFontScale = 1.1;

extension CxContext on BuildContext {
  /// The keyboard changes the available height, not the window size.
  bool get compactWindow => MediaQuery.sizeOf(this).shortestSide < 600;

  bool get isPhoneLayout =>
      !kIsWeb &&
      Theme.of(this).platform == TargetPlatform.android &&
      compactWindow;

  CxColors get cx => Theme.of(this).extension<CxColors>() ?? CxColors.light;

  TextStyle text({
    double size = 12,
    FontWeight weight = FontWeight.w400,
    Color? color,
    bool mono = false,
    double? height,
    double? letterSpacing,
  }) {
    final theme = Theme.of(this);
    final fonts = _CxFonts.forPlatform(theme.platform);
    final fontSize = isPhoneLayout
        ? (size * mobileFontScale).roundToDouble()
        : size;
    return TextStyle(
      fontFamily: mono ? fonts.mono : fonts.sans,
      fontFamilyFallback: mono ? fonts.monoFallback : fonts.fallback,
      fontFeatures: mono ? const [FontFeature.tabularFigures()] : null,
      fontSize: fontSize,
      fontWeight: weight,
      color: color ?? cx.text1,
      height: height,
      letterSpacing: letterSpacing,
      decoration: TextDecoration.none,
    );
  }
}

/// Code surfaces stay dark in both themes, so their scrollbar keeps the
/// mockup's translucent white thumb regardless of the app palette.
ScrollbarThemeData codeScrollbarTheme() => ScrollbarThemeData(
  thumbVisibility: const WidgetStatePropertyAll(true),
  thickness: const WidgetStatePropertyAll(6),
  radius: const Radius.circular(999),
  thumbColor: WidgetStateProperty.resolveWith(
    (states) => Colors.white.withValues(
      alpha:
          states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.dragged)
          ? 0.34
          : 0.22,
    ),
  ),
  trackColor: const WidgetStatePropertyAll(Colors.transparent),
  crossAxisMargin: 0,
);

ThemeData buildCxTheme({required bool dark}) {
  final colors = dark ? CxColors.dark : CxColors.light;
  final fonts = _CxFonts.forPlatform(defaultTargetPlatform);
  final base = ThemeData(
    useMaterial3: true,
    brightness: dark ? Brightness.dark : Brightness.light,
    scaffoldBackgroundColor: Colors.transparent,
    canvasColor: Colors.transparent,
    splashFactory: NoSplash.splashFactory,
    splashColor: Colors.transparent,
    focusColor: Colors.transparent,
    highlightColor: Colors.transparent,
    hoverColor: Colors.transparent,
    fontFamily: fonts.sans,
    fontFamilyFallback: fonts.fallback,
    colorScheme:
        ColorScheme.fromSeed(
          seedColor: colors.accent,
          brightness: dark ? Brightness.dark : Brightness.light,
        ).copyWith(
          primary: colors.accent,
          surface: colors.glassCard,
          onSurface: colors.text1,
          outline: colors.borderSoft,
        ),
  );
  return base.copyWith(
    extensions: [colors],
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: colors.accent,
      selectionColor: colors.accent.withValues(alpha: 0.25),
      selectionHandleColor: colors.accent,
    ),
    scrollbarTheme: ScrollbarThemeData(
      thickness: WidgetStateProperty.all(5),
      radius: const Radius.circular(999),
      thumbColor: WidgetStateProperty.all(colors.borderStrong),
      crossAxisMargin: 0,
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: colors.text1,
        borderRadius: BorderRadius.circular(8),
      ),
      textStyle: TextStyle(
        color: colors.glassCardHover,
        fontSize: 11,
        fontFamily: fonts.sans,
        fontFamilyFallback: fonts.fallback,
      ),
      waitDuration: const Duration(milliseconds: 450),
    ),
  );
}

/// Luminous mesh background matching the Clash-X design language.
class MeshBackground extends StatelessWidget {
  const MeshBackground({super.key, required this.dark, required this.child});

  final bool dark;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: CustomPaint(painter: _MeshPainter(dark: dark)),
        ),
        child,
      ],
    );
  }
}

class _MeshPainter extends CustomPainter {
  _MeshPainter({required this.dark});

  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final base = Paint()
      ..shader = LinearGradient(
        begin: dark ? Alignment.topLeft : Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: dark
            ? const [Color(0xFF06080E), Color(0xFF0A0E18), Color(0xFF070E14)]
            : const [Color(0xFFEEF4FF), Color(0xFFF5F7FB), Color(0xFFEDF5F4)],
        stops: const [0.0, 0.52, 1.0],
      ).createShader(rect);
    canvas.drawRect(rect, base);

    final blobs = dark
        ? [
            (const Offset(0.12, 0.20), const Color(0x470EA5E9)),
            (const Offset(0.86, 0.18), const Color(0x429F67EA)),
            (const Offset(0.54, 0.88), const Color(0x2E10B981)),
          ]
        : [
            (const Offset(0.12, 0.18), const Color(0x5738BDF8)),
            (const Offset(0.88, 0.16), const Color(0x47818CF8)),
            (const Offset(0.58, 0.88), const Color(0x3834D399)),
          ];
    for (final blob in blobs) {
      final center = Offset(size.width * blob.$1.dx, size.height * blob.$1.dy);
      final dx = (blob.$1.dx > 0.5 ? blob.$1.dx : 1 - blob.$1.dx) * size.width;
      final dy = (blob.$1.dy > 0.5 ? blob.$1.dy : 1 - blob.$1.dy) * size.height;
      final radius = Offset(dx, dy).distance * 0.62;
      final paint = Paint()
        ..shader = RadialGradient(
          colors: [blob.$2, blob.$2.withValues(alpha: 0)],
        ).createShader(Rect.fromCircle(center: center, radius: radius));
      canvas.drawCircle(center, radius, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _MeshPainter oldDelegate) =>
      oldDelegate.dark != dark;
}

/// Frosted layer used for the sidebar, content pane and top bars.
class GlassBlur extends StatelessWidget {
  const GlassBlur({
    super.key,
    required this.color,
    this.blur = 22,
    this.child,
    this.borderRadius,
  });

  final Color color;
  final double blur;
  final Widget? child;
  final BorderRadius? borderRadius;

  @override
  Widget build(BuildContext context) {
    final content = Container(color: color, child: child);
    final blurred = ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: content,
      ),
    );
    if (borderRadius == null) return blurred;
    return ClipRRect(borderRadius: borderRadius!, child: blurred);
  }
}
