import 'package:flutter/material.dart';

// Shared palette for secondary pages only. The board/chassis continues to
// use its original theme, pad colors, artwork, and layout.
class OrchidPalette {
  const OrchidPalette();
  // Always use the selected light Orchid palette, even when the current
  // hardware chassis is Carbon Black or Android uses a dark system setting.
  static OrchidPalette of(BuildContext context) => const OrchidPalette();

  Color get primary => const Color(0xff5c4489);
  Color get onPrimary => Colors.white;
  Color get ink => const Color(0xff3a2b51);
  Color get muted => const Color(0xff514360);
  Color get surface => const Color(0xfff6eefb);
  Color get panel => const Color(0xfffbf8fd);
  Color get panelAlt => const Color(0xffeee5f7);
  Color get line => const Color(0xff8e7caa);
  Color get shadow => const Color(0x16634b91);
  LinearGradient get actionGradient => const LinearGradient(
    begin: Alignment.topLeft, end: Alignment.bottomRight,
    colors: [Color(0xff795ba6), Color(0xff604481)],
  );
  LinearGradient get panelGradient => LinearGradient(
    begin: Alignment.topLeft, end: Alignment.bottomRight,
    colors: [panel, panelAlt],
  );

  ThemeData theme(ThemeData base) {
    final light = base.brightness == Brightness.light ? base : ThemeData(
      brightness: Brightness.light, useMaterial3: true, fontFamily: 'Roboto');
    final scheme = ColorScheme.fromSeed(seedColor: const Color(0xff9272c4),
      brightness: Brightness.light).copyWith(
        primary: primary, onPrimary: onPrimary,
        primaryContainer: panelAlt, onPrimaryContainer: ink,
        secondary: primary, surface: surface, onSurface: ink,
        onSurfaceVariant: muted, outline: line, outlineVariant: line,
        surfaceContainerHighest: panelAlt,
      );
    OutlineInputBorder inputBorder(Color color) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: color));
    return light.copyWith(
      colorScheme: scheme,
      scaffoldBackgroundColor: surface,
      textTheme: light.textTheme.apply(bodyColor: ink, displayColor: ink),
      dialogTheme: light.dialogTheme.copyWith(backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22))),
      bottomSheetTheme: light.bottomSheetTheme.copyWith(backgroundColor: surface,
        modalBackgroundColor: surface, surfaceTintColor: Colors.transparent),
      appBarTheme: light.appBarTheme.copyWith(backgroundColor: surface,
        foregroundColor: ink, surfaceTintColor: Colors.transparent),
      inputDecorationTheme: light.inputDecorationTheme.copyWith(
        filled: true, fillColor: panel,
        border: inputBorder(line), enabledBorder: inputBorder(line),
        focusedBorder: inputBorder(primary),
      ),
      filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(
        backgroundColor: primary, foregroundColor: onPrimary,
        minimumSize: const Size(0, 46),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      )),
      outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(
        foregroundColor: primary, backgroundColor: panel,
        side: BorderSide(color: line), minimumSize: const Size(0, 46),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      )),
      textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: primary)),
      sliderTheme: light.sliderTheme.copyWith(activeTrackColor: primary, thumbColor: primary,
        inactiveTrackColor: line, overlayColor: primary.withAlpha(28)),
      dividerColor: line,
    );
  }
}

// Static three-layer tonal mesh: no image assets, animation, or blur filter.
// DecoratedBox does not affect its child's layout or scrolling constraints.
class OrchidSurface extends StatelessWidget {
  const OrchidSurface({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    return DecoratedBox(decoration: const BoxDecoration(gradient: LinearGradient(
      begin: Alignment.topLeft, end: Alignment.bottomRight,
      colors: [Color(0xffe9def7), Color(0xfffbf5fc), Color(0xffe3e4fb)],
    )), child: DecoratedBox(decoration: const BoxDecoration(gradient: RadialGradient(
      center: Alignment(.92, -.95), radius: 1.18,
      colors: [Color(0xaaccb8f0), Color(0x00ccb8f0)],
    )), child: DecoratedBox(decoration: const BoxDecoration(gradient: RadialGradient(
      center: Alignment(-1.15, .85), radius: 1.22,
      colors: [Color(0x70c8c9f3), Color(0x00c8c9f3)],
    )), child: child)));
  }
}

class OrchidRouteTheme extends StatelessWidget {
  const OrchidRouteTheme({super.key, required this.builder});
  final WidgetBuilder builder;
  @override
  Widget build(BuildContext context) => Theme(
    data: OrchidPalette.of(context).theme(Theme.of(context)),
    child: Builder(builder: builder),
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
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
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
  const OrchidPanel({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final p = OrchidPalette.of(context);
    return Padding(padding: const EdgeInsets.symmetric(vertical: 3),
      child: Material(
        color: p.panel,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: p.line)),
        clipBehavior: Clip.antiAlias,
        child: child,
      ));
  }
}
