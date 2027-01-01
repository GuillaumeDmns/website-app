import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

/// A row wider than its page, scrolled sideways: with a mouse too (web, desktop), which Flutter doesn't let drag a
/// scroll view, so that what is past the edge could only be reached with Shift and the wheel
class SidewaysScroll extends StatelessWidget {
  const SidewaysScroll({super.key, required this.child, this.clipBehavior = Clip.hardEdge});

  final Widget child;
  final Clip clipBehavior;

  @override
  Widget build(BuildContext context) => _DraggedByAll(
        child: SingleChildScrollView(scrollDirection: Axis.horizontal, clipBehavior: clipBehavior, child: child),
      );
}

/// [SidewaysScroll] of many [children], built as they come on screen
class SidewaysList extends StatelessWidget {
  const SidewaysList({super.key, required this.children, this.padding});

  final List<Widget> children;
  final EdgeInsets? padding;

  @override
  Widget build(BuildContext context) => _DraggedByAll(
        child: ListView(scrollDirection: Axis.horizontal, padding: padding, children: children),
      );
}

class _DraggedByAll extends StatelessWidget {
  const _DraggedByAll({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(dragDevices: PointerDeviceKind.values.toSet()),
        child: child,
      );
}
