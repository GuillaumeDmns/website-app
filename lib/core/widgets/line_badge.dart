import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../../app/theme.dart';
import '../../l10n/l10n.dart';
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
          round: true,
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

  Widget _box({double? width, double? minWidth, bool round = false, required Decoration decoration, required Widget child}) {
    return Semantics(
      label: line.label,
      excludeSemantics: true,
      // Sized to its content: an aligned Container would otherwise take all the width given by a Wrap
      child: IntrinsicWidth(
        child: Container(
          width: width,
          height: size,
          constraints: minWidth == null ? null : BoxConstraints(minWidth: minWidth),
          // A large text fills its box, then shrinks to it: kept off the edges, within the metro's circle
          padding: width == null
              ? EdgeInsets.symmetric(horizontal: size * 0.15, vertical: size * 0.08)
              : EdgeInsets.all(size * (round ? 0.16 : 0.1)),
          alignment: Alignment.center,
          decoration: decoration,
          child: FittedBox(fit: BoxFit.scaleDown, child: child),
        ),
      ),
    );
  }
}

/// A ride's line and its other lines doing the same ride, joined like Citymapper's `A / J`: any of them will do. At most
/// [max] badges, then `+n`. Read as "RER A ou Transilien J".
class LineBadges extends StatelessWidget {
  const LineBadges(this.lines, {super.key, this.size = 28, this.max = 3, this.onTap, this.first});

  /// The line taken first
  final List<LineSummary> lines;
  final double size;
  final int max;

  /// Opens a line; the badges are not tappable without it
  final ValueChanged<LineSummary>? onTap;

  /// Wraps the first badge (its disruption's mark)
  final Widget Function(Widget badge)? first;

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    final shown = lines.take(max).toList();
    final more = lines.length - shown.length;
    final children = <Widget>[];
    for (final (index, line) in shown.indexed) {
      if (index > 0) {
        children.add(Padding(
          padding: EdgeInsets.symmetric(horizontal: size * 0.08),
          child: Text('/', style: TextStyle(fontSize: size * 0.6, height: 1, color: muted)),
        ));
      }
      Widget badge = LineBadge(line, size: size);
      if (onTap != null && line.id.isNotEmpty) {
        badge = InkWell(onTap: () => onTap!(line), child: badge);
      }
      children.add(index == 0 && first != null ? first!(badge) : badge);
    }
    if (more > 0) {
      children.add(Padding(
        padding: EdgeInsets.only(left: size * 0.15),
        child: Text('+$more', style: TextStyle(fontSize: size * 0.45, fontWeight: FontWeight.w600, color: muted)),
      ));
    }
    if (children.length == 1) {
      return children.single;
    }
    return Semantics(
      label: lines.map((line) => line.label).join(' ${context.l10n.or} '),
      excludeSemantics: onTap == null,
      child: Row(mainAxisSize: MainAxisSize.min, children: children),
    );
  }
}

/// The lines of a stop in a list, the first [shown], then how many more (La Défense has seventeen)
List<Widget> stopLineBadges(BuildContext context, List<LineSummary> lines, {double size = 18, int shown = 12}) => [
      for (final line in lines.take(shown)) LineBadge(line, size: size),
      if (lines.length > shown)
        Text('+${lines.length - shown}', style: Theme.of(context).textTheme.bodySmall?.copyWith(color: context.colors.muted)),
    ];
