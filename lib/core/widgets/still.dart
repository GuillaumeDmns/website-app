import 'package:flutter/widgets.dart';

import '../utils/kept.dart';

/// [child] as it was while what it shows, [look], stays the same: a list of departures is made again every 15 s for its
/// "3 min", most of its rows saying what they said. [look] is everything the child takes from its parent; what it reads
/// itself (the theme, a provider) still reaches it.
class Still extends StatefulWidget {
  const Still({super.key, required this.look, required this.child});

  final List<Object?> look;
  final Widget child;

  @override
  State<Still> createState() => _StillState();
}

class _StillState extends State<Still> {
  final _child = Kept<Widget>();

  @override
  Widget build(BuildContext context) => _child.of(widget.look, () => widget.child);
}
