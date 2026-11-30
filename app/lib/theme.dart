// Design tokens from docs/ui/UI-SPEC.md §1 (measured from Gemini Notebook).
import 'dart:math' as math;

import 'package:flutter/material.dart';

@immutable
class VTokens extends ThemeExtension<VTokens> {
  final Color bg, panel, tonal, text, textStrong, textTitle, textMuted, iconMuted, outline, divider;
  final Color primary, primaryTonal, onPrimaryTonal, link, sourceGuide, unreadDot, success, error, scrim;
  final Color citationBg, citationText;

  /// Chat answers (docs/CHAT_STYLE_PLAN.md): cards one step lighter than the chat, hairlines for table rows,
  /// and the tints used by native visuals (green / blue / red / amber, each a text colour and a cell fill).
  final Color card, cardBorder, hairline;
  final Color green, greenFill, blue, blueFill, red, redFill, amber, amberFill, greyFill;

  const VTokens({
    required this.bg,
    required this.panel,
    required this.tonal,
    required this.text,
    required this.textStrong,
    required this.textTitle,
    required this.textMuted,
    required this.iconMuted,
    required this.outline,
    required this.divider,
    required this.primary,
    required this.primaryTonal,
    required this.onPrimaryTonal,
    required this.link,
    required this.sourceGuide,
    required this.unreadDot,
    required this.success,
    required this.error,
    required this.scrim,
    required this.citationBg,
    required this.citationText,
    required this.card,
    required this.cardBorder,
    required this.hairline,
    required this.green,
    required this.greenFill,
    required this.blue,
    required this.blueFill,
    required this.red,
    required this.redFill,
    required this.amber,
    required this.amberFill,
    required this.greyFill,
  });

  static const dark = VTokens(
    bg: Color(0xFF0F0F0F),
    panel: Color(0xFF1F1F1F),
    tonal: Color(0xFF171717),
    text: Color(0xFFC7C7C7),
    textStrong: Color(0xFFE6E6E6),
    textTitle: Color(0xFFF2F2F2),
    textMuted: Color(0x8CFFFFFF),
    iconMuted: Color(0xFFABABAB),
    outline: Color(0x1FFFFFFF),
    divider: Color(0xFF37383B),
    primary: Color(0xFF4259FF),
    primaryTonal: Color(0xFF1F3B9B),
    onPrimaryTonal: Color(0xFFFFFFFF),
    link: Color(0xFFC3CAFC),
    sourceGuide: Color(0xFF2F334B),
    unreadDot: Color(0xFF3186FF),
    success: Color(0xFF80DA88),
    error: Color(0xFFF2B8B5),
    scrim: Color(0x99000000),
    citationBg: Color(0xFF171717),
    citationText: Color(0xFFABABAB),
    card: Color(0xFF2A2A2A),
    cardBorder: Color(0x26FFFFFF),
    hairline: Color(0x1AFFFFFF),
    green: Color(0xFF34C26B),
    greenFill: Color(0xFF233A2B),
    blue: Color(0xFF6E8BFF),
    blueFill: Color(0xFF263052),
    red: Color(0xFFFF7A70),
    redFill: Color(0xFF452624),
    amber: Color(0xFFF6B74A),
    amberFill: Color(0xFF433520),
    greyFill: Color(0xFF303030),
  );

  static const light = VTokens(
    bg: Color(0xFFFAF9F9),
    panel: Color(0xFFFFFFFF),
    tonal: Color(0xFFF2F0F0),
    text: Color(0xFF303030),
    textStrong: Color(0xFF000000),
    textTitle: Color(0xFF1B1B1C),
    textMuted: Color(0x8C000000),
    iconMuted: Color(0xFF5E5E5E),
    outline: Color(0x14000000),
    divider: Color(0xFFE0E0E0),
    primary: Color(0xFF4259FF),
    primaryTonal: Color(0xFF9DD2FF),
    onPrimaryTonal: Color(0xFF000000),
    link: Color(0xFF3346CC),
    sourceGuide: Color(0xFFE8EAF8),
    unreadDot: Color(0xFF3186FF),
    success: Color(0xFF1E8E3E),
    error: Color(0xFFB3261E),
    scrim: Color(0x52000000),
    citationBg: Color(0xFFF2F0F0),
    citationText: Color(0xFF5E5E5E),
    card: Color(0xFFF7F7F8),
    cardBorder: Color(0x1A000000),
    hairline: Color(0x14000000),
    green: Color(0xFF13804A),
    greenFill: Color(0xFFDDF2E4),
    blue: Color(0xFF2F4BE0),
    blueFill: Color(0xFFE1E7FF),
    red: Color(0xFFC62E24),
    redFill: Color(0xFFFBE1DE),
    amber: Color(0xFF9A5B00),
    amberFill: Color(0xFFFCEBCB),
    greyFill: Color(0xFFECECEC),
  );

  @override
  VTokens copyWith() => this;

  @override
  VTokens lerp(ThemeExtension<VTokens>? other, double t) => t < .5 ? this : (other as VTokens? ?? this);
}

extension VTokensX on BuildContext {
  VTokens get v => Theme.of(this).extension<VTokens>()!;
}

/// Studio output types: label, icon, dark tint, light tint (UI-SPEC §1.4).
enum StudioType {
  audio('Audio Overview', Icons.graphic_eq_rounded, Color(0xFF76A0FF), Color(0xFF2E64DE)),
  slides('Slide Deck', Icons.tablet_rounded, Color(0xFFF872B9), Color(0xFFC43D92)),
  video('Video Overview', Icons.videocam_outlined, Color(0xFF3FDDA0), Color(0xFF0AAC6E)),
  mindmap('Mind Map', Icons.account_tree_outlined, Color(0xFFA47DFF), Color(0xFF6858C7)),
  report('Reports', Icons.auto_awesome_mosaic_outlined, Color(0xFFF872B9), Color(0xFFC43D92)),
  flashcards('Flashcards', Icons.style_outlined, Color(0xFFECDF77), Color(0xFFFF8104)),
  quiz('Quiz', Icons.quiz_outlined, Color(0xFF4DD2E1), Color(0xFF167F9B)),
  infographic('Infographic', Icons.stacked_bar_chart_rounded, Color(0xFFECDF77), Color(0xFFFF8104)),
  table('Data Table', Icons.table_view_outlined, Color(0xFF76A0FF), Color(0xFF2E64DE));

  final String label;
  final IconData icon;
  final Color dark, light;
  const StudioType(this.label, this.icon, this.dark, this.light);
  Color tint(BuildContext c) => Theme.of(c).brightness == Brightness.dark ? dark : light;
}

const _fallbackFonts = ['Google Sans', 'Roboto Flex', 'Roboto', 'Segoe UI'];

TextStyle vText(double size, double height, {FontWeight weight = FontWeight.w400, Color? color}) => TextStyle(
      fontSize: size,
      height: height / size,
      fontWeight: weight,
      color: color,
      fontFamily: 'Google Sans Flex',
      fontFamilyFallback: _fallbackFonts,
    );

/// Material 3 Expressive "emphasized" type (2.0.0): headlines are heavier and set a little tighter, so titles
/// read as titles at a glance.
TextStyle vDisplay(double size, double height, {FontWeight weight = FontWeight.w700, Color? color}) =>
    vText(size, height, weight: weight, color: color).copyWith(letterSpacing: -size * .02);

/// Expressive motion (2.0.0): a spring that overshoots a little for things that move into place, and a fast
/// settle for size and colour changes.
abstract final class VMotion {
  static const spatial = Curves.easeOutBack;
  static const effects = Curves.easeOutCubic;
  static const fast = Duration(milliseconds: 200);
  static const medium = Duration(milliseconds: 350);
  static const slow = Duration(milliseconds: 500);
}

/// A soft scalloped "cookie" shape from the Expressive shape set, as a [ShapeBorder]: n rounded bumps around a circle.
class CookieBorder extends OutlinedBorder {
  final int bumps;
  final double depth; // 0..1 of the radius
  const CookieBorder({this.bumps = 9, this.depth = .07, super.side});

  Path _path(Rect r) {
    final c = r.center, radius = r.shortestSide / 2 / (1 + depth);
    final p = Path();
    const steps = 180;
    for (var i = 0; i <= steps; i++) {
      final t = i / steps * 2 * math.pi;
      final rr = radius * (1 + depth * math.cos(bumps * t));
      final pt = Offset(c.dx + rr * math.cos(t - math.pi / 2), c.dy + rr * math.sin(t - math.pi / 2));
      i == 0 ? p.moveTo(pt.dx, pt.dy) : p.lineTo(pt.dx, pt.dy);
    }
    return p..close();
  }

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) => _path(rect.deflate(side.width));
  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) => _path(rect);
  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    if (side.style == BorderStyle.none) return;
    canvas.drawPath(_path(rect), side.toPaint());
  }

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.all(side.width);
  @override
  ShapeBorder scale(double t) => CookieBorder(bumps: bumps, depth: depth, side: side.scale(t));
  @override
  CookieBorder copyWith({BorderSide? side}) => CookieBorder(bumps: bumps, depth: depth, side: side ?? this.side);
}

/// An icon on a tinted cookie shape that springs in: the Expressive "hero" mark for dialogs, sheets and cards.
class ExpressiveBadge extends StatelessWidget {
  final IconData icon;
  final Color color;
  final double size;
  const ExpressiveBadge({super.key, required this.icon, required this.color, this.size = 56});

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween(begin: .6, end: 1),
        duration: VMotion.slow,
        curve: Curves.elasticOut,
        builder: (context, t, child) => Transform.rotate(angle: (1 - t) * .6, child: Transform.scale(scale: t, child: child)),
        child: Container(
          width: size,
          height: size,
          decoration: ShapeDecoration(color: color.withValues(alpha: .18), shape: const CookieBorder()),
          alignment: Alignment.center,
          child: Icon(icon, color: color, size: size * .46),
        ),
      );
}

/// Expressive buttons morph shape when pressed: a full pill at rest, a squarer rounded rectangle while held.
WidgetStateProperty<OutlinedBorder> _morphing(double pressedRadius) => WidgetStateProperty.resolveWith((states) =>
    RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(states.contains(WidgetState.pressed) ? pressedRadius : 999)));

ThemeData buildTheme(Brightness b) {
  final t = b == Brightness.dark ? VTokens.dark : VTokens.light;
  final dark = b == Brightness.dark;
  // Expressive: a vivid scheme from the brand blue, then the measured Gemini Notebook surfaces on top.
  final seeded = ColorScheme.fromSeed(
      seedColor: t.primary, brightness: b, dynamicSchemeVariant: DynamicSchemeVariant.expressive);
  final scheme = seeded.copyWith(
    primary: t.primary,
    onPrimary: Colors.white,
    surface: t.bg,
    onSurface: t.text,
    surfaceContainer: t.panel,
    surfaceContainerHigh: t.panel,
    surfaceContainerLow: t.tonal,
    outline: t.outline,
    outlineVariant: t.divider,
  );
  final base = ThemeData(useMaterial3: true, colorScheme: scheme, brightness: b);
  final pill = _morphing(14);
  const transitions = PageTransitionsTheme(builders: {
    TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
    TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(),
    TargetPlatform.linux: FadeForwardsPageTransitionsBuilder(),
    TargetPlatform.macOS: FadeForwardsPageTransitionsBuilder(),
  });
  final display = TextStyle(fontWeight: FontWeight.w700, letterSpacing: -.5, color: t.textTitle);
  return base.copyWith(
    scaffoldBackgroundColor: t.bg,
    extensions: [t],
    pageTransitionsTheme: transitions,
    splashFactory: InkSparkle.splashFactory,
    textTheme: base.textTheme
        .apply(
          fontFamily: 'Google Sans Flex',
          fontFamilyFallback: _fallbackFonts,
          bodyColor: t.text,
          displayColor: t.textTitle,
        )
        .copyWith(
          displayLarge: base.textTheme.displayLarge?.merge(display),
          displayMedium: base.textTheme.displayMedium?.merge(display),
          displaySmall: base.textTheme.displaySmall?.merge(display),
          headlineLarge: base.textTheme.headlineLarge?.merge(display),
          headlineMedium: base.textTheme.headlineMedium?.merge(display),
          headlineSmall: base.textTheme.headlineSmall?.merge(display),
          titleLarge: base.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600, color: t.textTitle),
        ),
    dividerColor: t.divider,
    dialogTheme: DialogThemeData(
      backgroundColor: t.bg,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(36)),
      barrierColor: t.scrim,
      titleTextStyle: vDisplay(24, 32, color: t.textTitle),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: t.panel,
      surfaceTintColor: Colors.transparent,
      showDragHandle: true,
      dragHandleColor: t.iconMuted.withValues(alpha: .5),
      dragHandleSize: const Size(36, 5),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(32))),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: t.panel,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      elevation: 6,
    ),
    menuTheme: MenuThemeData(
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(t.panel),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.circular(20))),
      ),
    ),
    cardTheme: CardThemeData(
      color: t.panel,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
    ),
    listTileTheme: ListTileThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      selectedTileColor: t.sourceGuide,
    ),
    chipTheme: ChipThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      side: BorderSide(color: t.outline),
      labelStyle: vText(13, 18, weight: FontWeight.w500, color: t.textStrong),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: t.primaryTonal,
      foregroundColor: t.onPrimaryTonal,
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      extendedTextStyle: vText(16, 22, weight: FontWeight.w600),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: t.panel,
      surfaceTintColor: Colors.transparent,
      indicatorColor: t.primaryTonal,
      indicatorShape: const StadiumBorder(),
      labelTextStyle: WidgetStatePropertyAll(vText(12, 16, weight: FontWeight.w600)),
    ),
    tabBarTheme: TabBarThemeData(
      indicatorSize: TabBarIndicatorSize.label,
      dividerColor: Colors.transparent,
      labelStyle: vText(14, 20, weight: FontWeight.w700),
      unselectedLabelStyle: vText(14, 20, weight: FontWeight.w500),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        shape: _morphing(10),
        backgroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? t.primaryTonal : null),
        foregroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? t.onPrimaryTonal : t.textStrong),
        side: WidgetStatePropertyAll(BorderSide(color: t.outline)),
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbIcon: WidgetStateProperty.resolveWith(
          (s) => Icon(s.contains(WidgetState.selected) ? Icons.check_rounded : Icons.close_rounded, size: 16)),
    ),
    // The 2024 (Expressive) slider and progress indicators: rounded tracks with a gap, a thin handle.
    // ignore: deprecated_member_use
    sliderTheme: const SliderThemeData(year2023: false),
    // ignore: deprecated_member_use
    progressIndicatorTheme: ProgressIndicatorThemeData(year2023: false, color: t.primary),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: t.primary,
        foregroundColor: Colors.white,
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 20),
        textStyle: vText(15, 20, weight: FontWeight.w600),
        animationDuration: VMotion.fast,
      ).copyWith(shape: pill),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: t.textStrong,
        side: BorderSide(color: dark ? t.cardBorder : t.outline.withValues(alpha: .16)),
        minimumSize: const Size(0, 40),
        textStyle: vText(15, 20, weight: FontWeight.w500),
        animationDuration: VMotion.fast,
      ).copyWith(shape: pill),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(foregroundColor: t.textStrong, animationDuration: VMotion.fast)
          .copyWith(shape: pill),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(animationDuration: VMotion.fast).copyWith(shape: _morphing(10)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: false,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: t.outline)),
      enabledBorder:
          OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: t.outline)),
      focusedBorder:
          OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: t.primary, width: 2)),
      hintStyle: TextStyle(color: t.textMuted),
    ),
    checkboxTheme: CheckboxThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
      side: BorderSide(color: t.iconMuted, width: 1.5),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(color: t.textStrong, borderRadius: BorderRadius.circular(10)),
      textStyle: TextStyle(color: t.bg, fontSize: 12),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: t.card,
      contentTextStyle: TextStyle(fontSize: 14, height: 20 / 14, color: t.textStrong),
      actionTextColor: t.primary,
      elevation: 6,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20), side: BorderSide(color: t.cardBorder)),
    ),
  );
}

/// Expressive press feedback: the child squishes a little while held and springs back on release.
class PressSquish extends StatefulWidget {
  final Widget child;
  final double scale;
  const PressSquish({super.key, required this.child, this.scale = .96});

  @override
  State<PressSquish> createState() => _PressSquishState();
}

class _PressSquishState extends State<PressSquish> {
  bool _down = false;

  void _set(bool d) {
    if (_down != d) setState(() => _down = d);
  }

  @override
  Widget build(BuildContext context) => Listener(
        onPointerDown: (_) => _set(true),
        onPointerUp: (_) => _set(false),
        onPointerCancel: (_) => _set(false),
        child: AnimatedScale(
          scale: _down ? widget.scale : 1,
          duration: _down ? VMotion.fast : VMotion.slow,
          curve: _down ? Curves.easeOut : Curves.elasticOut,
          child: widget.child,
        ),
      );
}
