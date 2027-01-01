import 'package:material_ui/material_ui.dart';

import '../../../app/theme.dart';
import '../../../core/widgets/ui.dart';

/// Row of the journey detail's timeline: time on the left, a vertical line (solid or dotted) with an optional stop dot, content
class TimelineRow extends StatelessWidget {
  const TimelineRow({super.key, 
    required this.color,
    required this.child,
    this.time,
    this.clock,
    this.dot = false,
    this.stopDot = false,
    this.dotted = false,
    this.isLast = false,
  });

  final Color color;
  final Widget child;
  final String? time;

  /// In place of [time]: a time the real time moved ([RetimedClock], stacked)
  final Widget? clock;
  final bool dot;

  /// A stop the vehicle passes: a small dot on the line, which goes on
  final bool stopDot;
  final bool dotted;
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final timeWidth = scaledWidth(context, 44);
    // As high as its content once laid out, the line drawn beside it over that height: never an IntrinsicHeight, which
    // takes a ListTile for lower than it is (its title measured as if it had the whole width), the walking
    // instructions then running over the next stop
    return Stack(
      children: [
        Positioned(
          left: timeWidth,
          top: 0,
          bottom: 0,
          width: 24,
          child: Stack(
            alignment: Alignment.topCenter,
            children: [
              if (!(dot && isLast))
                Positioned.fill(
                  top: dot ? 8 : 0,
                  child: Center(
                    child: dotted ? _DottedLine(color: color) : Container(width: 5, color: color),
                  ),
                ),
              if (stopDot)
                Container(
                  margin: const EdgeInsets.only(top: 5),
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surface,
                    shape: BoxShape.circle,
                    border: Border.all(color: color, width: 2),
                  ),
                ),
              if (dot)
                Container(
                  margin: const EdgeInsets.only(top: 1),
                  width: 16,
                  height: 16,
                  decoration: BoxDecoration(
                    // Where the journey ends: filled
                    color: isLast ? color : context.colors.card,
                    shape: BoxShape.circle,
                    border: Border.all(color: color, width: 3),
                  ),
                ),
            ],
          ),
        ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              // Room for "09:15" at the user's text size
              width: timeWidth,
              child: time == null && clock == null
                  ? null
                  : Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: DefaultTextStyle.merge(
                        style: theme.textTheme.titleSmall?.copyWith(fontSize: 13, fontFeatures: const [FontFeature.tabularFigures()]),
                        child: clock ?? Text(time!),
                      ),
                    ),
            ),
            // The line's column, at least as high as its dot
            SizedBox(width: 32, height: dot ? 17 : null),
            Expanded(
              child: Padding(padding: const EdgeInsets.only(bottom: 4), child: child),
            ),
          ],
        ),
      ],
    );
  }
}

/// Vertical dotted line (walking); painted over the height of its row
class _DottedLine extends StatelessWidget {
  const _DottedLine({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) => CustomPaint(size: const Size(4, double.infinity), painter: _DotsPainter(color));
}

class _DotsPainter extends CustomPainter {
  _DotsPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    for (var y = 2.0; y < size.height; y += 8) {
      canvas.drawCircle(Offset(size.width / 2, y), 2, paint);
    }
  }

  @override
  bool shouldRepaint(_DotsPainter oldDelegate) => oldDelegate.color != color;
}
