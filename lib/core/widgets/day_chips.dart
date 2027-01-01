import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';

import '../../app/theme.dart';
import '../../l10n/l10n.dart';
import 'ui.dart';

/// The app's one way to choose a day: "Aujourd'hui", "Demain", then "Autre date" opening the calendar (the day chosen
/// there named in its place): the journey's time sheet and a stop's timetable
class DayChips extends StatelessWidget {
  const DayChips({super.key, required this.day, required this.today, required this.onChanged, this.daysAhead = 30});

  /// The day chosen and today (`dayOf`), as [onChanged] gives them
  final DateTime day;
  final DateTime today;
  final ValueChanged<DateTime> onChanged;

  /// How far the calendar goes
  final int daysAhead;

  Future<void> _otherDate(BuildContext context) async {
    final date = await showDatePicker(
      context: context,
      initialDate: day,
      currentDate: today,
      firstDate: today.subtract(const Duration(days: 1)),
      lastDate: today.add(Duration(days: daysAhead)),
    );
    if (date != null) {
      onChanged(DateTime.utc(date.year, date.month, date.day));
    }
  }

  @override
  Widget build(BuildContext context) {
    final days = day.difference(today).inDays;
    return Wrap(
      spacing: 8,
      // Each chip's touch band has its own room above and below it, but with a large text, which fills it
      runSpacing: scaledHeight(context, 36) > minTapTarget ? 6 : 0,
      children: [
        _DayChip(label: context.l10n.timeTodayCapital, selected: days == 0, onTap: () => onChanged(today)),
        _DayChip(
          label: context.l10n.timeTomorrowCapital,
          selected: days == 1,
          onTap: () => onChanged(today.add(const Duration(days: 1))),
        ),
        _DayChip(
          label: days > 1 || days < 0 ? DateFormat.MMMEd(context.l10n.localeName).format(day) : context.l10n.otherDate,
          selected: days > 1 || days < 0,
          icon: Icons.calendar_today,
          onTap: () => _otherDate(context),
        ),
      ],
    );
  }
}

class _DayChip extends StatelessWidget {
  const _DayChip({required this.label, required this.selected, required this.onTap, this.icon});

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return TapTarget(
      onTap: onTap,
      child: Semantics(
        button: true,
        selected: selected,
        child: Material(
          color: selected ? theme.colorScheme.primary.withValues(alpha: theme.brightness == Brightness.light ? 0.14 : 0.24) : Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: selected ? theme.colorScheme.primary : context.colors.controlOutline),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) ...[Icon(icon, size: 16), const SizedBox(width: 6)],
                  Text(
                    label,
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontSize: 14,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
