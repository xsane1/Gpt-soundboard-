import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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
  LinearGradient get frameGradient => const LinearGradient(
    begin: Alignment.topLeft, end: Alignment.bottomRight,
    colors: [Color(0xffefba94), Color(0xff98603f), Color(0xffd59b73), Color(0xff70462f)],
    stops: [0, .36, .66, 1],
  );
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
      border: Border.all(color: selected ? primary : line, width: 1.2),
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
    OutlineInputBorder inputBorder(Color color, {double width = 1.2}) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: color, width: width));
    return copper.copyWith(
      scaffoldBackgroundColor: surface,
      textTheme: copper.textTheme.apply(bodyColor: ink, displayColor: ink),
      dialogTheme: copper.dialogTheme.copyWith(backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22),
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
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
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

Future<T?> showOrchidSheet<T>({required BuildContext context,
    required WidgetBuilder builder, bool useSafeArea = false,
    bool isScrollControlled = false, bool showDragHandle = false}) =>
  showModalBottomSheet<T>(
    context: context, useSafeArea: useSafeArea,
    isScrollControlled: isScrollControlled, showDragHandle: showDragHandle,
    backgroundColor: OrchidPalette.of(context).surface,
    shape: const RoundedRectangleBorder(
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
