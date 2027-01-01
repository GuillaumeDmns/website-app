import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';

import '../../../app/routes.dart';
import '../../../app/theme.dart';
import '../../../core/api/models.dart';
import '../../../core/utils/colors.dart';
import '../../../core/widgets/ui.dart';
import '../../../l10n/l10n.dart';
import '../line_vehicles.dart';

/// Where the lane [lane] is drawn in the rail column: the trunk's, then each branch's a little to the right
double laneX(int lane) => 24 + lane * 20;

/// Width of the rail column for [lanes] lanes side by side
double railWidth(int lanes) => 48 + (lanes - 1).clamp(0, 99) * 20;

/// The line's stroke in the stop list
const _strokeWidth = 6.0;

/// How a row of the stop list draws the line on its left: its stop on [lane], the lanes [passing] by from top to
/// bottom, the lanes coming into the stop from the row's top ([fromTop]: its own lane straight down, another one
/// bending into it) and leaving it to the row's bottom ([toBottom]), in a column [width] wide
class RailSpec {
  const RailSpec({
    required this.color,
    this.lane = 0,
    this.passing = const {},
    this.fromTop = const {0},
    this.toBottom = const {0},
    this.width = 48,
  });

  final Color color;
  final int lane;
  final Set<int> passing;
  final Set<int> fromTop;
  final Set<int> toBottom;
  final double width;

  bool same(RailSpec other) =>
      other.color == color &&
      other.lane == lane &&
      other.width == width &&
      _sameSet(other.passing, passing) &&
      _sameSet(other.fromTop, fromTop) &&
      _sameSet(other.toBottom, toBottom);

  static bool _sameSet(Set<int> a, Set<int> b) => a.length == b.length && a.containsAll(b);
}

class _RailPainter extends CustomPainter {
  const _RailPainter(this.rail);

  final RailSpec rail;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = rail.color
      ..strokeWidth = _strokeWidth
      ..style = PaintingStyle.stroke;
    // Half a pixel past the row's edges: no seam between two rows at a fractional height
    for (final lane in rail.passing) {
      canvas.drawLine(Offset(laneX(lane), -0.5), Offset(laneX(lane), size.height + 0.5), stroke);
    }
    final x = laneX(rail.lane);
    final middle = size.height / 2;
    for (final lane in rail.fromTop) {
      final from = laneX(lane);
      canvas.drawPath(
        lane == rail.lane
            ? (Path()
              ..moveTo(x, -0.5)
              ..lineTo(x, middle))
            : (Path()
              ..moveTo(from, -0.5)
              ..cubicTo(from, size.height * 0.3, x, size.height * 0.2, x, middle)),
        stroke,
      );
    }
    for (final lane in rail.toBottom) {
      final to = laneX(lane);
      canvas.drawPath(
        lane == rail.lane
            ? (Path()
              ..moveTo(x, middle)
              ..lineTo(x, size.height + 0.5))
            : (Path()
              ..moveTo(x, middle)
              ..cubicTo(x, size.height * 0.8, to, size.height * 0.7, to, size.height + 0.5)),
        stroke,
      );
    }
  }

  @override
  bool shouldRepaint(_RailPainter old) => !old.rail.same(rail);
}

/// The rail column of a row: [rail] drawn, and [child] (a stop's dot) on its own lane
class _RailColumn extends StatelessWidget {
  const _RailColumn({required this.rail, this.child});

  final RailSpec rail;
  final Widget? child;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: rail.width,
        child: CustomPaint(
          painter: _RailPainter(rail),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              if (child case final child?)
                Positioned(
                  left: laneX(rail.lane) - 30,
                  width: 60,
                  top: 0,
                  bottom: 0,
                  child: Center(child: child),
                ),
            ],
          ),
        ),
      );
}

/// Stop of the line on its lane; the vehicles standing there are drawn over its dot by the stop list
/// ([LineVehicleMark])
class LineStopTile extends StatelessWidget {
  const LineStopTile({
    super.key,
    required this.stop,
    required this.rail,
    this.terminus = false,
    this.closed = false,
    this.otherWayOnly = false,
    this.origin,
  });

  /// Its height before the text size: room for two vehicles back to back between two stops
  static const height = 52.0;

  /// The line doesn't stop there now (station closed, stop not served)
  final bool closed;

  final StopRef stop;
  final RailSpec rail;

  /// A terminus: a larger dot, its name bold
  final bool terminus;

  /// Both ways, a stop only the other direction serves (a bus taking other streets back)
  final bool otherWayOnly;

  /// The stop the user comes from, what it is called then (`Votre gare`): its dot filled, its name in bold, said so
  final String? origin;

  @override
  Widget build(BuildContext context) {
    final origin = this.origin;
    final big = terminus || origin != null;
    final colors = context.colors;
    final scheme = Theme.of(context).colorScheme;
    final small = Theme.of(context).textTheme.bodySmall;
    // Little room: the name on two lines beside a mark alone, or over what is said of the stop, never cut to a few
    // letters by it (`Mon…` `Non desservi`)
    final cramped = crampedText(context);
    final said = origin ?? (otherWayOnly ? context.l10n.lineOtherWayOnly : null);
    final under = cramped && !closed ? said : null;
    final name = Text(
      stop.name,
      maxLines: cramped && under == null ? 2 : 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontWeight: big ? FontWeight.w600 : FontWeight.w400,
        color: closed ? colors.muted : null,
        decoration: closed ? TextDecoration.lineThrough : null,
      ),
    );
    return InkWell(
      onTap: () => context.push(Routes.stop(stop.id)),
      child: SizedBox(
        // Taller with a larger text size
        height: scaledHeight(context, height),
        child: Row(
          children: [
            _RailColumn(
              rail: rail,
              child: Container(
                width: big ? 16 : 12,
                height: big ? 16 : 12,
                decoration: BoxDecoration(
                  color: origin != null ? rail.color : context.colors.card,
                  shape: BoxShape.circle,
                  border: Border.all(color: rail.color, width: 3),
                ),
              ),
            ),
            Expanded(
              child: under == null
                  ? name
                  : Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        name,
                        Text(
                          under,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: small?.copyWith(color: origin != null ? scheme.primary : colors.muted),
                        ),
                      ],
                    ),
            ),
            if (closed && cramped)
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Tooltip(message: context.l10n.notServed, child: Icon(Icons.block, size: 20, color: scheme.error)),
              )
            else if (closed)
              PillTag(icon: Icons.block, color: scheme.error, text: context.l10n.notServed)
            else if (cramped)
              const SizedBox.shrink()
            else if (origin != null)
              PillTag(text: origin, color: scheme.primary)
            else if (otherWayOnly)
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Text(context.l10n.lineOtherWayOnly, style: small?.copyWith(color: colors.muted)),
              ),
          ],
        ),
      ),
    );
  }
}

/// `3 trains`, `2 bus`, `1 tram`
String vehiclesCount(TransportMode mode, int count) => switch (mode) {
      TransportMode.tram => currentL10n.liveTramsCount(count),
      TransportMode.bus || TransportMode.noctilien => currentL10n.liveBusesCount(count),
      _ => currentL10n.liveTrainsCount(count),
    };

/// Vehicles on the rail of the stop list, never on a row of their own: one capsule with a chevron pointing the way
/// they go (down the list, up when [reverse]), with how many they are on its back half when several run between the
/// same two stops the same way. A white bar across it when they stand at a stop. A tap opens them ([onOpen]).
class LineVehicleMark extends StatelessWidget {
  const LineVehicleMark({
    super.key,
    required this.line,
    required this.vehicles,
    required this.reverse,
    required this.atStop,
    required this.label,
    required this.onOpen,
    this.selected = false,
  });

  final LineSummary line;
  final List<Vehicle> vehicles;

  /// The vehicle the line was opened from is among them: larger, over a halo
  final bool selected;
  final bool reverse;
  final bool atStop;

  /// What a screen reader says of it
  final String label;
  final ValueChanged<List<Vehicle>> onOpen;

  /// What it shows and opens, but where it stands: the same from a second to the next, it only moved
  String get look => '${vehicles.map((vehicle) => vehicle.id).join(',')}|$label|$atStop|$reverse|$selected';

  /// Smaller than on the map: two fit back to back between two stops (a row's height)
  static const scale = 0.7;

  /// Its length along the rail, its white ring included
  static const length = 37 * scale;

  /// Its box, square
  static double get size => VehicleCapsule.boxSize(scale: scale);

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: label,
        excludeSemantics: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onOpen(vehicles),
          child: _KeyboardFocus(
            onActivate: () => onOpen(vehicles),
            child: Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.center,
              children: [
                // Its square box drawn whole in a tap area as long as the capsule
                OverflowBox(
                  maxWidth: size,
                  maxHeight: size,
                  child: Transform.rotate(
                    angle: reverse ? 0 : math.pi,
                    child: VehicleCapsule(line: line, atStop: atStop, scale: scale, arrow: true, selected: selected),
                  ),
                ),
                // On its back half, the chevron on the front one
                if (vehicles.length > 1)
                  Transform.translate(
                    offset: Offset(0, (reverse ? 1 : -1) * 3.5),
                    child: Text(
                      '${vehicles.length}',
                      textScaler: TextScaler.noScaling,
                      style: TextStyle(
                        color: markOn(parseHexColor(line.color, Colors.grey.shade700)),
                        fontSize: 9,
                        fontWeight: FontWeight.w600,
                        height: 1,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
}

/// What a keyboard reaches with Tab and opens with Enter or Space (web, desktop), ringed while it is there
class _KeyboardFocus extends StatefulWidget {
  const _KeyboardFocus({required this.onActivate, required this.child});

  final VoidCallback onActivate;
  final Widget child;

  @override
  State<_KeyboardFocus> createState() => _KeyboardFocusState();
}

class _KeyboardFocusState extends State<_KeyboardFocus> {
  bool _shown = false;

  @override
  Widget build(BuildContext context) => FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        onShowFocusHighlight: (shown) => setState(() => _shown = shown),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) {
            widget.onActivate();
            return null;
          }),
          // Enter in a browser, where Flutter keeps the other one for Space
          ButtonActivateIntent: CallbackAction<ButtonActivateIntent>(onInvoke: (_) {
            widget.onActivate();
            return null;
          }),
        },
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: _shown
              ? BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Theme.of(context).colorScheme.onSurface, width: 2),
                )
              : const BoxDecoration(),
          child: widget.child,
        ),
      );
}
