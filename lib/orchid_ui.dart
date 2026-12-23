import 'dart:ui' show ClipOp;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

// Static reflected copper: bright upper edge, darker mid-section and a
// second highlight along the lower/right edge. No blur, layer or animation.
const _copperFrame = LinearGradient(
  begin: Alignment.topLeft, end: Alignment.bottomRight,
  colors: [Color(0xffffdfbd), Color(0xffe6a577), Color(0xff774324),
    Color(0xffca895e), Color(0xfff6c5a0), Color(0xff784528)],
  stops: [0, .18, .43, .65, .82, 1],
);

void _paintCopperEdge(Canvas canvas, Rect rect, BorderRadius radius, BorderSide side) {
  if (rect.isEmpty || side.style == BorderStyle.none || side.width <= 0) return;
  final outer = radius.toRRect(rect);
  final gradient = side.color.a == 1.0 ? _copperFrame : LinearGradient(
    begin: _copperFrame.begin, end: _copperFrame.end,
    colors: _copperFrame.colors.map((c) => c.withValues(alpha: side.color.a)).toList(),
    stops: _copperFrame.stops,
  );
  final paint = Paint()..shader = gradient.createShader(rect);
  if (rect.shortestSide <= side.width * 2) {
    canvas.drawRRect(outer, paint);
  } else {
    canvas.drawDRRect(outer, outer.deflate(side.width), paint);
  }
}

// A regular uniform border with a gradient shader. Box layout and hit targets
// retain their existing sizes, and the border uses no intermediate bitmap.
class OrchidCopperBorder extends Border {
  const OrchidCopperBorder({BorderSide side = const BorderSide(
    color: Color(0xffad7959), width: 1.2)}) : super.fromBorderSide(side);

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection,
      BoxShape shape = BoxShape.rectangle, BorderRadius? borderRadius}) {
    if (shape == BoxShape.circle) {
      final circle = Rect.fromCircle(center: rect.center, radius: rect.shortestSide / 2);
      _paintCopperEdge(canvas, circle, BorderRadius.circular(circle.width / 2), top);
    } else {
      _paintCopperEdge(canvas, rect, borderRadius ?? BorderRadius.zero, top);
    }
  }
}

class OrchidCopperShape extends RoundedRectangleBorder {
  const OrchidCopperShape({super.side, super.borderRadius});

  @override
  OrchidCopperShape copyWith({BorderSide? side, BorderRadiusGeometry? borderRadius}) =>
    OrchidCopperShape(side: side ?? this.side, borderRadius: borderRadius ?? this.borderRadius);

  @override
  OrchidCopperShape scale(double t) => OrchidCopperShape(
    side: side.scale(t), borderRadius: borderRadius * t);

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) =>
    _paintCopperEdge(canvas, rect, borderRadius.resolve(textDirection), side);
}

// Retain the standard floating-label gap in text fields while using the same
// reflected copper edge as the panels. Explicit error borders remain red.
class OrchidCopperInput extends OutlineInputBorder {
  const OrchidCopperInput({
    super.borderSide = const BorderSide(color: Color(0xffad7959), width: 1.2),
    super.borderRadius = const BorderRadius.all(Radius.circular(12)),
    super.gapPadding,
  });

  @override
  OrchidCopperInput copyWith({BorderSide? borderSide, BorderRadius? borderRadius,
      double? gapPadding}) => OrchidCopperInput(
    borderSide: borderSide ?? this.borderSide,
    borderRadius: borderRadius ?? this.borderRadius,
    gapPadding: gapPadding ?? this.gapPadding);

  @override
  OrchidCopperInput scale(double t) => OrchidCopperInput(
    borderSide: borderSide.scale(t), borderRadius: borderRadius * t,
    gapPadding: gapPadding * t);

  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) {
    if (a is OrchidCopperInput) return OrchidCopperInput(
      borderSide: BorderSide.lerp(a.borderSide, borderSide, t),
      borderRadius: BorderRadius.lerp(a.borderRadius, borderRadius, t)!,
      gapPadding: a.gapPadding + (gapPadding - a.gapPadding) * t);
    return super.lerpFrom(a, t);
  }

  @override
  ShapeBorder? lerpTo(ShapeBorder? b, double t) {
    if (b is OrchidCopperInput) return b.lerpFrom(this, t);
    return super.lerpTo(b, t);
  }

  @override
  void paint(Canvas canvas, Rect rect, {double? gapStart, double gapExtent = 0,
      double gapPercentage = 0, TextDirection? textDirection}) {
    canvas.save();
    if (gapStart != null && gapExtent > 0 && gapPercentage > 0) {
      final extent = (gapExtent + gapPadding * 2) * gapPercentage;
      final start = textDirection == TextDirection.rtl
        ? gapStart + gapPadding - extent : gapStart - gapPadding;
      final left = start.clamp(0.0, rect.width).toDouble();
      final right = (start + extent).clamp(0.0, rect.width).toDouble();
      if (right > left) canvas.clipRect(Rect.fromLTRB(rect.left + left,
        rect.top - 1, rect.left + right, rect.top + borderSide.width + 2),
        clipOp: ClipOp.difference);
    }
    _paintCopperEdge(canvas, rect, borderRadius, borderSide);
    canvas.restore();
  }
}

// Shared palette for secondary pages only. The board/chassis continues to
// use its original theme, pad colors, artwork, and layout.
class OrchidPalette {
  const OrchidPalette();
  // The secondary UI is deliberately independent of every hardware skin.
  // Keep the existing class name so all existing routes retain their behavior.
  static OrchidPalette of(BuildContext context) => const OrchidPalette();

  Color get primary => const Color(0xffe6ad83);
  Color get onPrimary => const Color(0xff28180f);
  Color get ink => const Color(0xfff5eee9);
  Color get muted => const Color(0xffc8b7ae);
  Color get surface => const Color(0xff1d1d20);
  Color get panel => const Color(0xff222124);
  Color get panelAlt => const Color(0xff343235);
  Color get line => const Color(0xffad7959);
  Color get shadow => const Color(0xaa08090b);
  LinearGradient get actionGradient => const LinearGradient(
    begin: Alignment.topCenter, end: Alignment.bottomCenter,
    colors: [Color(0xfff4c29e), Color(0xffd99669), Color(0xffe6ad83), Color(0xffb6754f)],
    stops: [0, .30, .54, 1],
  );
  LinearGradient get frameGradient => _copperFrame;
  LinearGradient get panelGradient => const LinearGradient(
    begin: Alignment.topCenter, end: Alignment.bottomCenter,
    colors: [Color(0xff353336), Color(0xff1e1e21)],
  );
  BoxDecoration panelDecoration({double radius = 12, bool selected = false}) =>
    BoxDecoration(
      gradient: selected ? LinearGradient(
        begin: Alignment.topCenter, end: Alignment.bottomCenter,
        colors: [panelAlt, panel]) : panelGradient,
      borderRadius: BorderRadius.circular(radius),
      border: OrchidCopperBorder(side: BorderSide(color: selected ? primary : line, width: 1.2)),
      boxShadow: [BoxShadow(color: shadow, offset: const Offset(0, 2), blurRadius: 2)],
    );

  ThemeData theme(ThemeData base) {
    final scheme = ColorScheme.fromSeed(seedColor: primary,
      brightness: Brightness.dark).copyWith(
        primary: primary, onPrimary: onPrimary,
        primaryContainer: panelAlt, onPrimaryContainer: ink,
        secondary: primary, onSecondary: onPrimary,
        secondaryContainer: panelAlt, onSecondaryContainer: ink,
        surface: surface, onSurface: ink, onSurfaceVariant: muted,
        outline: line, outlineVariant: const Color(0xff685045),
        surfaceContainerLowest: const Color(0xff141416),
        surfaceContainerLow: panel, surfaceContainer: panel,
        surfaceContainerHigh: panelAlt, surfaceContainerHighest: panelAlt,
      );
    final copper = ThemeData(colorScheme: scheme, useMaterial3: true,
      fontFamily: 'Roboto');
    OutlineInputBorder inputBorder(Color color, {double width = 1.2}) => OrchidCopperInput(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: color, width: width));
    return copper.copyWith(
      scaffoldBackgroundColor: surface,
      textTheme: copper.textTheme.apply(bodyColor: ink, displayColor: ink),
      dialogTheme: copper.dialogTheme.copyWith(backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        shape: OrchidCopperShape(borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: line, width: 1.2))),
      bottomSheetTheme: copper.bottomSheetTheme.copyWith(backgroundColor: surface,
        modalBackgroundColor: surface, surfaceTintColor: Colors.transparent,
        dragHandleColor: primary),
      appBarTheme: copper.appBarTheme.copyWith(backgroundColor: surface,
        foregroundColor: ink, surfaceTintColor: Colors.transparent),
      inputDecorationTheme: copper.inputDecorationTheme.copyWith(
        filled: true, fillColor: const Color(0xff171719),
        border: inputBorder(line), enabledBorder: inputBorder(line),
        focusedBorder: inputBorder(primary, width: 1.7),
        errorBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: scheme.error, width: 1.2)),
        focusedErrorBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: scheme.error, width: 1.7)),
        labelStyle: TextStyle(color: muted),
        floatingLabelStyle: TextStyle(color: primary),
      ),
      filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(
        backgroundColor: primary, foregroundColor: onPrimary,
        minimumSize: const Size(0, 46), elevation: 2, shadowColor: shadow,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(fontWeight: FontWeight.w700),
      )),
      outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(
        foregroundColor: primary, backgroundColor: panel,
        side: BorderSide(color: line, width: 1.2), minimumSize: const Size(0, 46),
        shape: OrchidCopperShape(borderRadius: BorderRadius.circular(12)),
      )),
      textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: primary)),
      sliderTheme: copper.sliderTheme.copyWith(activeTrackColor: primary, thumbColor: primary,
        inactiveTrackColor: const Color(0xff5e4a3d), overlayColor: primary.withAlpha(28)),
      dividerColor: const Color(0xff685045),
    );
  }
}

// Static charcoal hardware finish: one gradient, no textures or animation.
class OrchidSurface extends StatelessWidget {
  const OrchidSurface({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: const BoxDecoration(gradient: LinearGradient(
      begin: Alignment.topLeft, end: Alignment.bottomRight,
      colors: [Color(0xff302c2b), Color(0xff1d1d20), Color(0xff111214)],
      stops: [0, .55, 1],
    )), child: child);
}

class OrchidRouteTheme extends StatelessWidget {
  const OrchidRouteTheme({super.key, required this.builder});
  final WidgetBuilder builder;
  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(
    value: const SystemUiOverlayStyle(
      statusBarIconBrightness: Brightness.light,
      statusBarBrightness: Brightness.dark,
      systemNavigationBarIconBrightness: Brightness.light,
      systemNavigationBarContrastEnforced: false,
    ),
    child: Theme(data: OrchidPalette.of(context).theme(Theme.of(context)),
      child: Builder(builder: builder)),
  );
}

Future<T?> showOrchidDialog<T>({required BuildContext context,
    required WidgetBuilder builder, bool barrierDismissible = true}) =>
  showDialog<T>(context: context, barrierDismissible: barrierDismissible,
    builder: (_) => OrchidRouteTheme(builder: builder));

// Major secondary screens share the same full-width copper frame. Use an
// opaque route (not a dimmed modal barrier) so hardware themes never show
// through the edges or system bars, regardless of the selected board skin.
Future<T?> showOrchidPage<T>({required BuildContext context,
    required WidgetBuilder builder}) {
  final reduceMotion = MediaQuery.disableAnimationsOf(context);
  return Navigator.of(context, rootNavigator: true).push<T>(PageRouteBuilder<T>(
    opaque: true,
    transitionDuration: reduceMotion ? Duration.zero : const Duration(milliseconds: 250),
    reverseTransitionDuration: reduceMotion ? Duration.zero : const Duration(milliseconds: 200),
    pageBuilder: (context, animation, secondaryAnimation) => OrchidRouteTheme(
      builder: (context) {
        final palette = OrchidPalette.of(context);
        // Match the Settings bottom sheet, moving only the frame. Keep
        // the opaque background and system bar regions stationary.
        final position = animation
            .drive(CurveTween(curve: Easing.legacyDecelerate))
            .drive(Tween<Offset>(begin: const Offset(0, 1), end: Offset.zero));
        return Scaffold(
          backgroundColor: palette.surface,
          body: OrchidSurface(child: SafeArea(bottom: false,
            child: ClipRect(child: SlideTransition(
              position: position,
              child: SizedBox.expand(child: Material(
                color: palette.surface,
                shape: OrchidCopperShape(
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
                  side: BorderSide(color: palette.line, width: 1.2)),
                clipBehavior: Clip.antiAlias,
                child: OrchidSurface(child: SafeArea(
                  top: false, left: false, right: false,
                  child: Builder(builder: builder),
                )),
              )),
            )),
          )),
        );
      },
    ),
  ));
}

Future<T?> showOrchidSheet<T>({required BuildContext context,
    required WidgetBuilder builder, bool useSafeArea = false,
    bool isScrollControlled = false, bool showDragHandle = false}) =>
  showModalBottomSheet<T>(
    context: context, useSafeArea: useSafeArea,
    isScrollControlled: isScrollControlled, showDragHandle: showDragHandle,
    backgroundColor: OrchidPalette.of(context).surface,
    shape: const OrchidCopperShape(
      borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      side: BorderSide(color: Color(0xffad7959), width: 1.2)),
    clipBehavior: Clip.antiAlias,
    builder: (_) => OrchidRouteTheme(builder: (context) =>
      OrchidSurface(child: builder(context))),
  );

class OrchidAction extends StatelessWidget {
  const OrchidAction({super.key, required this.label, required this.onPressed});
  final String label;
  final VoidCallback? onPressed;
  @override
  Widget build(BuildContext context) {
    final p = OrchidPalette.of(context);
    if (onPressed == null) return FilledButton(onPressed: null, child: Text(label));
    return DecoratedBox(decoration: BoxDecoration(gradient: p.actionGradient,
      border: const OrchidCopperBorder(),
      borderRadius: BorderRadius.circular(12),
      boxShadow: [BoxShadow(color: p.shadow, blurRadius: 7, offset: const Offset(0, 3))]),
      child: FilledButton(style: FilledButton.styleFrom(backgroundColor: Colors.transparent,
        foregroundColor: p.onPrimary, shadowColor: Colors.transparent, elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
        onPressed: onPressed, child: Text(label, style: const TextStyle(fontWeight: FontWeight.w700))));
  }
}

class OrchidPanel extends StatelessWidget {
  const OrchidPanel({super.key, required this.child, this.selected = false,
    this.margin = const EdgeInsets.symmetric(vertical: 3), this.radius = 12});
  final Widget child;
  final bool selected;
  final EdgeInsets margin;
  final double radius;
  @override
  Widget build(BuildContext context) {
    final p = OrchidPalette.of(context);
    return Padding(padding: margin,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: p.frameGradient,
          borderRadius: BorderRadius.circular(radius),
          boxShadow: [BoxShadow(color: p.shadow, offset: const Offset(0, 2), blurRadius: 2)],
        ),
        child: Padding(padding: const EdgeInsets.all(1.2),
          child: Material(
            type: MaterialType.transparency,
            borderRadius: BorderRadius.circular(radius - 1.2),
            clipBehavior: Clip.antiAlias,
            child: Ink(
              decoration: BoxDecoration(
                gradient: selected ? LinearGradient(
                  begin: Alignment.topCenter, end: Alignment.bottomCenter,
                  colors: [p.panelAlt, p.panel]) : p.panelGradient,
                borderRadius: BorderRadius.circular(radius - 1.2),
              ),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}
