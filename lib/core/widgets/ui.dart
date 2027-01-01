import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../app/theme.dart';
import '../utils/time_format.dart';
import '../../l10n/l10n.dart';

/// Title of a section of a page, with an optional action on the right ("Tout voir")
class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key, this.trailing, this.padding = const EdgeInsets.fromLTRB(4, 18, 4, 8)});

  final String text;
  final Widget? trailing;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => Padding(
        padding: padding,
        child: Row(
          children: [
            Expanded(child: Semantics(header: true, child: Text(text, style: Theme.of(context).textTheme.titleMedium))),
            ?trailing,
          ],
        ),
      );
}

/// The title of a page (or of a sheet as large as one), a heading for the screen readers, which go from one to the next.
/// [large]: the pages of an object (a line, a stop) and the traffic's
class PageTitle extends StatelessWidget {
  const PageTitle(this.text, {super.key, this.large = false});

  final String text;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final styles = Theme.of(context).textTheme;
    return Semantics(
      header: true,
      // Alone: not one heading with what is beside it (how fresh the traffic is)
      container: true,
      child: large
          ? Text(text, style: styles.headlineSmall, maxLines: 2, overflow: TextOverflow.ellipsis)
          : Text(text, style: styles.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
    );
  }
}

/// White rounded card of the pages (grey background), tappable when [onTap] is given
class AppCard extends StatelessWidget {
  const AppCard({super.key, required this.child, this.onTap, this.onLongPress, this.padding = const EdgeInsets.all(16), this.color, this.border});

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final EdgeInsets padding;
  final Color? color;

  /// Outlines a selected card
  final Color? border;

  @override
  Widget build(BuildContext context) {
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppTheme.radius),
      side: border == null ? BorderSide.none : BorderSide(color: border!, width: 1.5),
    );
    return Card(
      color: color,
      shape: border == null ? null : shape,
      clipBehavior: Clip.antiAlias,
      child: onTap == null && onLongPress == null
          ? Padding(padding: padding, child: child)
          : InkWell(onTap: onTap, onLongPress: onLongPress, onSecondaryTap: onLongPress, child: Padding(padding: padding, child: child)),
    );
  }
}

/// A fixed [height] holding text (a row), grown with the system's text size as its text grows. Not
/// `textScaler.scale(height)`, which grows it as a font of that size: Android 14+ scales fonts nonlinearly, large ones
/// far less than small ones (×1.8: 12 → 21.6, 48 → about 52), and the text overflowed the row
double scaledHeight(BuildContext context, double height) => height * MediaQuery.textScalerOf(context).scale(12) / 12;

/// Little room for the texts: a large text, or a phone narrow for its text size (the system's "display size" enlarged
/// makes a usual phone 340 wide). The names then take a second line rather than being cut (`Château de Vince…`).
bool crampedText(BuildContext context) {
  final scale = MediaQuery.textScalerOf(context).scale(1);
  return scale >= 1.3 || MediaQuery.sizeOf(context).width / scale < 345;
}

/// A fixed [width] holding short text (a column of times), grown like the text it holds, for the same reason as
/// [scaledHeight]: `09:15` was cut in two in a column of 44 scaled as a font of that size
double scaledWidth(BuildContext context, double width) => scaledHeight(context, width);

/// The name of a [SegmentedButton]'s choice, on one line: made smaller where its share of the width is too narrow for
/// it (a small screen, a large text), never cut nor broken within a word ("Normal / e"). All the names of the choice
/// ([among]) keep one size, the longest one's, instead of "Autour de moi" tiny beside "Toutes".
class SegmentLabel extends StatelessWidget {
  const SegmentLabel(this.text, {super.key, required this.among, this.style});

  final String text;

  /// The names of every choice, this one's too
  final Iterable<String> among;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    // As wide as the longest name whatever its own: the same share of the width makes them all as much smaller. In the
    // bolder weight the choice made may have.
    final measured = DefaultTextStyle.of(context).style.merge(style).copyWith(fontWeight: FontWeight.w600);
    var widest = 0.0;
    for (final name in among) {
      final painter = TextPainter(
        text: TextSpan(text: name, style: measured),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      widest = math.max(widest, painter.width.ceilToDouble());
      painter.dispose();
    }
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: ConstrainedBox(
        constraints: BoxConstraints(minWidth: widest),
        child: Text(text, maxLines: 1, softWrap: false, textAlign: TextAlign.center, style: style),
      ),
    );
  }
}

/// Material's minimum touch target, dp
const minTapTarget = 48.0;

/// A small tappable pill (a filter, a saved place) touched on a band [minTapTarget] high, as Material asks, while it
/// keeps its own look: the band above and below it does what the pill does, and the screen reader gets one button the
/// band's size. The pill keeps its ink.
class TapTarget extends StatelessWidget {
  const TapTarget({super.key, required this.child, required this.onTap, this.onLongPress});

  final Widget child;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) => MergeSemantics(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTap: onTap,
          onLongPress: onLongPress,
          onSecondaryTap: onLongPress,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: minTapTarget),
            child: Align(widthFactor: 1, heightFactor: 1, child: child),
          ),
        ),
      );
}

/// Round action with its label below, like the actions of Citymapper's stop pages; [primary] is filled
class RoundAction extends StatelessWidget {
  const RoundAction({super.key, required this.icon, required this.label, required this.onPressed, this.primary = false, this.color});

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool primary;

  /// Icon color of a plain action (a saved favorite's star)
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final colors = context.colors;
    final labelStyle = Theme.of(context).textTheme.labelMedium?.copyWith(color: scheme.onSurface);
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: primary ? scheme.primary : colors.card,
                  shape: BoxShape.circle,
                  border: primary ? null : Border.all(color: colors.controlOutline),
                ),
                child: Icon(icon, size: 22, color: primary ? scheme.onPrimary : color ?? scheme.onSurface),
              ),
              const SizedBox(height: 6),
              // On a second line with a large text ("Fiche horaire" read "Fiche h…"); one word made smaller instead of
              // broken ("Partag / er")
              if (label.contains(' '))
                Text(label, maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: labelStyle)
              else
                FittedBox(fit: BoxFit.scaleDown, child: Text(label, maxLines: 1, softWrap: false, style: labelStyle)),
            ],
          ),
        ),
      ),
    );
  }
}

/// Small colored tag, with an icon or not: real time, a delay, boarding position, last metro, the next stop
class PillTag extends StatelessWidget {
  const PillTag({super.key, this.icon, required this.text, required this.color});

  final IconData? icon;
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(999)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 14, color: color),
              const SizedBox(width: 4),
            ],
            Flexible(child: Text(text, style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600))),
          ],
        ),
      );
}

/// An icon on a round tinted background (place kinds, saved places)
class IconBubble extends StatelessWidget {
  const IconBubble(this.icon, {super.key, this.color, this.size = 40});

  final IconData icon;
  final Color? color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final tint = color ?? Theme.of(context).colorScheme.onSurface;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: color == null ? context.colors.subtle : tint.withValues(alpha: 0.14), shape: BoxShape.circle),
      child: Icon(icon, size: size * 0.5, color: tint),
    );
  }
}

/// A line of a card telling something to watch (last metro, schedule only): icon and text in the warning color
class NoticeLine extends StatelessWidget {
  const NoticeLine({super.key, required this.icon, required this.text, this.color});

  final IconData icon;
  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final tint = color ?? context.colors.warning;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // In the middle of the first line, whatever the text size
        Text.rich(TextSpan(
          style: const TextStyle(fontSize: 13),
          children: [WidgetSpan(alignment: PlaceholderAlignment.middle, child: Icon(icon, size: 16, color: tint))],
        )),
        const SizedBox(width: 6),
        Expanded(child: Text(text, style: TextStyle(color: tint, fontSize: 13, fontWeight: FontWeight.w600))),
      ],
    );
  }
}

/// How long "Annuler" stays offered after a deletion: long enough to read it and change one's mind, short enough not
/// to cover what comes next (GO's button) nor to undo much later what was deleted long ago
const undoSnackBarDuration = Duration(seconds: 5);

/// Says that something was deleted, with "Annuler" to put it back: a deletion is one tap, a slip of the finger must
/// cost one tap too. Gone after [undoSnackBarDuration] (material_ui keeps a snackbar with an action until it is
/// tapped, `SnackBar.persist`: it followed the user from page to page for minutes), and with the page it was shown on
/// ([MobilityApp] clears the messages when the page or the language changes); kept for a screen reader's user, who
/// needs the time to reach its action. Completes once it is gone.
Future<void> showUndoSnackBar(ScaffoldMessengerState messenger, String text, Future<void> Function() undo) {
  messenger.hideCurrentSnackBar();
  return messenger
      .showSnackBar(SnackBar(
        content: Text(text),
        duration: undoSnackBarDuration,
        persist: WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.accessibleNavigation,
        action: SnackBarAction(label: currentL10n.undo, onPressed: undo),
      ))
      .closed;
}

/// How far something is on foot, as the lists say it (a stop around, a Vélib station; audit H6): the walker and
/// `6 min`, the meters read out by a screen reader; in km beyond [walkableMeters]
class WalkingDistance extends StatelessWidget {
  const WalkingDistance({super.key, required this.meters});

  final int meters;

  @override
  Widget build(BuildContext context) {
    final muted = context.colors.muted;
    final style = Theme.of(context).textTheme.bodySmall;
    if (meters > walkableMeters) {
      return Text(formatDistance(meters), style: style);
    }
    return Semantics(
      label: '${context.l10n.minutesOnFoot(walkingMinutes(meters))}, ${formatDistance(meters)}',
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.directions_walk, size: 16, color: muted),
          Text(context.l10n.minutesShort(walkingMinutes(meters)), style: style),
        ],
      ),
    );
  }
}
