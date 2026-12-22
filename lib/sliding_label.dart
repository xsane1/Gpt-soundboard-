import 'package:flutter/material.dart';

// Animate only overflowing labels. Text is clipped to its own display area.
class SlidingLabel extends StatelessWidget {
  const SlidingLabel({super.key, required this.text, required this.style});
  final String text;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      final width = painter.width;
      final height = painter.height;
      painter.dispose();
      final overflow = width - constraints.maxWidth;
      if (overflow <= .5 || MediaQuery.disableAnimationsOf(context)) {
        return Text(text, style: style, maxLines: 1,
          softWrap: false, overflow: TextOverflow.ellipsis);
      }
      return _MovingLabel(
        text: text, style: style, textWidth: width,
        height: height, overflow: overflow,
      );
    });
  }
}

class _MovingLabel extends StatefulWidget {
  const _MovingLabel({required this.text, required this.style,
    required this.textWidth, required this.height, required this.overflow});
  final String text;
  final TextStyle style;
  final double textWidth;
  final double height;
  final double overflow;

  @override
  State<_MovingLabel> createState() => _MovingLabelState();
}

class _MovingLabelState extends State<_MovingLabel>
    with SingleTickerProviderStateMixin {
  late final AnimationController controller;
  double get travelMs => (widget.overflow / 23 * 1000).clamp(450.0, 180000.0).toDouble();
  double get cycleMs => 2000 + travelMs * 2;

  @override
  void initState() {
    super.initState();
    controller = AnimationController(vsync: this);
    restart();
  }

  void restart() {
    controller.duration = Duration(milliseconds: cycleMs.round());
    controller.value = 0;
    controller.repeat();
  }

  @override
  void didUpdateWidget(covariant _MovingLabel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text ||
        (oldWidget.overflow - widget.overflow).abs() > .5) restart();
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: widget.text,
      child: ExcludeSemantics(
        child: SizedBox(
          height: widget.height,
          width: double.infinity,
          child: ClipRect(
            child: AnimatedBuilder(
              animation: controller,
              child: Text(widget.text, style: widget.style,
                maxLines: 1, softWrap: false),
              builder: (context, child) {
                final t = controller.value * cycleMs;
                final double fraction;
                if (t < 1000) {
                  fraction = 0;
                } else if (t < 1000 + travelMs) {
                  fraction = (t - 1000) / travelMs;
                } else if (t < 2000 + travelMs) {
                  fraction = 1;
                } else {
                  fraction = 1 - (t - 2000 - travelMs) / travelMs;
                }
                return Stack(clipBehavior: Clip.hardEdge, children: [
                  Positioned(
                    left: -widget.overflow * fraction.clamp(0.0, 1.0).toDouble(),
                    top: 0,
                    width: widget.textWidth + 1,
                    child: child!,
                  ),
                ]);
              },
            ),
          ),
        ),
      ),
    );
  }
}

