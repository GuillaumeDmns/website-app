import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../utils/colors.dart';

/// Line badge with the IDFM look: round metro, rounded RER/Transilien, framed tram, square bus. A bus replacing a train
/// ([LineSummary.replacement], named `A`, `L` like it) is a bus badge never the train's: white, framed in the train's
/// color, a bus before its name (the audit's S5: Place de Belgique's `A` read as the RER A).
class LineBadge extends StatelessWidget {
  const LineBadge(this.line, {super.key, this.size = 28});

  final LineSummary line;
  final double size;

  @override
  Widget build(BuildContext context) {
    final background = parseHexColor(line.color, Colors.grey.shade600);
    final foreground = parseHexColor(line.textColor, Colors.white);
    final name = line.name ?? '?';
    final textStyle = TextStyle(
      fontWeight: FontWeight.w600,
      fontSize: size * (name.length > 3 ? 0.36 : 0.5),
      height: 1,
      letterSpacing: -0.3,
    );

    if (line.replacement) {
      return _box(
        minWidth: size * 1.3,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(3),
          border: Border.all(color: background, width: size * 0.09),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.directions_bus, size: size * 0.5, color: Colors.black),
            SizedBox(width: size * 0.04),
            Text(name, style: textStyle.copyWith(color: Colors.black)),
          ],
        ),
      );
    }
    return switch (line.mode) {
      TransportMode.metro => _box(
          width: size,
          decoration: BoxDecoration(color: background, shape: BoxShape.circle),
          child: Text(name, style: textStyle.copyWith(color: foreground)),
        ),
      TransportMode.rer || TransportMode.transilien || TransportMode.ter => _box(
          width: size,
          decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(size * 0.25)),
          child: Text(name, style: textStyle.copyWith(color: foreground)),
        ),
      TransportMode.tram => _box(
          minWidth: size,
          decoration: BoxDecoration(
            color: Colors.white,
            border: Border.symmetric(horizontal: BorderSide(color: background, width: size * 0.14)),
          ),
          child: Text(name, style: textStyle.copyWith(color: Colors.black)),
        ),
      TransportMode.bus || TransportMode.noctilien => _box(
          minWidth: size * 1.3,
          decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(3)),
          child: Text(name, style: textStyle.copyWith(color: foreground)),
        ),
    };
  }

  Widget _box({double? width, double? minWidth, required Decoration decoration, required Widget child}) {
    return Semantics(
      label: line.label,
      excludeSemantics: true,
      // Sized to its content: an aligned Container would otherwise take all the width given by a Wrap
      child: IntrinsicWidth(
        child: Container(
          width: width,
          height: size,
          constraints: minWidth == null ? null : BoxConstraints(minWidth: minWidth),
          padding: width == null ? EdgeInsets.symmetric(horizontal: size * 0.15) : null,
          alignment: Alignment.center,
          decoration: decoration,
          child: FittedBox(fit: BoxFit.scaleDown, child: child),
        ),
      ),
    );
  }
}
