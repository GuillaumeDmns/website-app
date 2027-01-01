import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../../app/theme.dart';
import '../../../core/utils/paris_time.dart';
import '../../../core/utils/time_format.dart';
import '../../../core/widgets/day_chips.dart';
import '../../../core/widgets/ui.dart';
import '../../../l10n/l10n.dart';
import '../journey_request.dart';

enum _When { now, leaveAt, arriveBy }

/// "Quand partir ?" (design 2e2): now, leave at or arrive by, then a day and a time in one sheet, applied with one
/// button. Returns the search moved to that time, or null when dismissed.
Future<JourneyRequest?> showJourneyTimeSheet(BuildContext context, JourneyRequest request) => showModalBottomSheet<JourneyRequest>(
      context: context,
      // Above the whole app, not inside the panel or the bottom sheet
      useRootNavigator: true,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 560),
      backgroundColor: context.colors.card,
      builder: (context) => _TimeSheet(request: request),
    );

class _TimeSheet extends StatefulWidget {
  const _TimeSheet({required this.request});

  final JourneyRequest request;

  @override
  State<_TimeSheet> createState() => _TimeSheetState();
}

class _TimeSheetState extends State<_TimeSheet> {
  /// A row of the wheels, higher with a large text: its figures stay within the band
  double get _itemExtent => math.max(40, MediaQuery.textScalerOf(context).scale(24) * 1.4);
  static const _diameterRatio = 1.6;

  late _When _when = widget.request.datetime == null
      ? _When.now
      : widget.request.arriveBy
          ? _When.arriveBy
          : _When.leaveAt;

  /// The day chosen ([dayOf]) and the time on it, a clock's in Paris
  late DateTime _day;
  late int _hour;
  late int _minute;
  late FixedExtentScrollController _hours;
  late FixedExtentScrollController _minutes;

  @override
  void initState() {
    super.initState();
    // A time already chosen, else now; to the minute (a train leaves at 8:07)
    final initial = parisTime(widget.request.datetime ?? DateTime.now());
    _day = dayOf(initial);
    _hour = initial.hour;
    _minute = initial.minute;
    _hours = FixedExtentScrollController(initialItem: _hour);
    _minutes = FixedExtentScrollController(initialItem: _minute);
  }

  /// What a wheel was scrolled by since its last step (a trackpad sends many small moves)
  final _scrolled = <FixedExtentScrollController, double>{};

  /// One row per notch of a mouse wheel, whatever its size (100 px in Chrome: the wheel left alone moved two or
  /// three rows), or per row's height scrolled on a trackpad
  void _wheelStep(FixedExtentScrollController controller, PointerSignalEvent event) {
    if (event is! PointerScrollEvent || event.scrollDelta.dy == 0) {
      return;
    }
    GestureBinding.instance.pointerSignalResolver.register(event, (event) {
      final dy = (event as PointerScrollEvent).scrollDelta.dy;
      final before = _scrolled[controller] ?? 0;
      // Turned the other way: from there
      final scrolled = (before.sign == dy.sign ? before : 0) + dy;
      if (scrolled.abs() < _itemExtent && dy.abs() < _itemExtent) {
        _scrolled[controller] = scrolled;
        return;
      }
      _scrolled[controller] = 0;
      controller.jumpToItem(controller.selectedItem + dy.sign.toInt());
    });
  }

  /// A phone in landscape: three rows of the wheel instead of five, and no title (its three choices say it)
  bool get _short => MediaQuery.sizeOf(context).height < 480;

  double get _wheelHeight => _itemExtent * (_short ? 3 : 5);

  /// The row under a click, [dy] from the wheel's top: the rows away from the band are drawn closer together on the
  /// cylinder, at its radius × sin(their angle)
  void _pickRow(FixedExtentScrollController controller, double dy) {
    final height = _wheelHeight;
    final radius = height * _diameterRatio / 2;
    final angle = math.asin(((dy - height / 2) / radius).clamp(-1.0, 1.0));
    final rows = (angle * radius / _itemExtent).round();
    if (rows != 0) {
      controller.animateToItem(controller.selectedItem + rows, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
    }
  }

  /// The first digit typed on a wheel, until the second or a second later
  ({FixedExtentScrollController wheel, int digit})? _firstDigit;
  Timer? _digitWait;

  /// A digit typed on a wheel of [count] rows: two make its value, one alone does when no other could follow (7 h,
  /// 7 min), then the focus goes on to the next wheel, `1847` being 18:47. A second digit past the last row is a first
  /// one again.
  void _type(FixedExtentScrollController controller, int count, int digit, {required bool goesOn}) {
    final first = _firstDigit;
    final both = first?.wheel == controller ? first!.digit * 10 + digit : null;
    final value = both != null && both < count ? both : digit;
    // The closest row of that value: the wheel loops
    final rows = (value - controller.selectedItem) % count;
    controller.jumpToItem(controller.selectedItem + (rows > count / 2 ? rows - count : rows));
    _digitWait?.cancel();
    final whole = value == both || digit * 10 >= count;
    _firstDigit = whole ? null : (wheel: controller, digit: digit);
    if (!whole) {
      _digitWait = Timer(const Duration(seconds: 1), () => _firstDigit = null);
    } else if (goesOn) {
      FocusManager.instance.primaryFocus?.nextFocus();
    }
  }

  /// Shows [time] on the day chips and the wheels
  void _show(DateTime time) {
    final clock = parisTime(time);
    _day = dayOf(clock);
    _hour = clock.hour;
    _minute = clock.minute;
    // New wheels' positions: the old controllers are let go once the wheels have taken the new ones
    final (hours, minutes) = (_hours, _minutes);
    _hours = FixedExtentScrollController(initialItem: _hour);
    _minutes = FixedExtentScrollController(initialItem: _minute);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      hours.dispose();
      minutes.dispose();
    });
  }

  /// Now, leave at or arrive by. "Arriver à" from now proposes half an hour from now: arriving now, every option
  /// would say "Partez maintenant" and none could be made
  void _choose(_When choice) => setState(() {
        if (choice == _When.arriveBy && _when != _When.arriveBy && !_chosen.isAfter(DateTime.now().add(const Duration(minutes: 1)))) {
          _show(DateTime.now().add(const Duration(minutes: 30)));
        }
        _when = choice;
      });

  @override
  void dispose() {
    _digitWait?.cancel();
    _hours.dispose();
    _minutes.dispose();
    super.dispose();
  }

  DateTime get _today => dayOf(parisTime(DateTime.now()));

  DateTime get _chosen => parisInstant(_day.year, _day.month, _day.day, _hour, _minute);

  String _dayWords(BuildContext context) {
    final days = _day.difference(_today).inDays;
    return switch (days) {
      0 => context.l10n.today,
      1 => context.l10n.tomorrow,
      _ => DateFormat.MMMEd(context.l10n.localeName).format(_day),
    };
  }

  /// A time already passed is now ([JourneyRequest.withoutPastTime]): its journeys couldn't be taken
  void _apply() {
    HapticFeedback.lightImpact();
    Navigator.pop(
      context,
      (_when == _When.now
              ? widget.request.copyWith(datetime: () => null, arriveBy: false)
              : widget.request.copyWith(datetime: () => _chosen, arriveBy: _when == _When.arriveBy))
          .withoutPastTime(DateTime.now()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = context.colors;
    final timed = _when != _When.now;

    Widget wheel({required FixedExtentScrollController controller, required int count, required int selected,
        required String Function(int) label, required ValueChanged<int> onChanged, required String semantics}) {
      void turn(int rows) => controller.animateToItem(controller.selectedItem + rows,
          duration: const Duration(milliseconds: 120), curve: Curves.easeOut);
      final style = theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w500, fontFeatures: const [FontFeature.tabularFigures()]);
      return SizedBox(
        width: math.max(64, MediaQuery.textScalerOf(context).scale(24) * 1.6),
        // One control for a screen reader, its value said and changed by a swipe, not a list of numbers; with a
        // keyboard, the arrows turn it the way they point
        child: Semantics(
          container: true,
          excludeSemantics: true,
          label: semantics,
          value: label(selected),
          increasedValue: label((selected + 1) % count),
          decreasedValue: label((selected - 1) % count),
          onIncrease: () => turn(1),
          onDecrease: () => turn(-1),
          child: _Focused(
            radius: 12,
            keys: {
              const SingleActivator(LogicalKeyboardKey.arrowDown): () => turn(1),
              const SingleActivator(LogicalKeyboardKey.arrowUp): () => turn(-1),
              // The digits themselves, whatever the keys typing them (Shift on a French keyboard, the numeric pad)
              for (var digit = 0; digit < 10; digit++)
                CharacterActivator('$digit'): () => _type(controller, count, digit, goesOn: controller == _hours),
            },
            // With a mouse too (desktop, web): Flutter drags scroll views with touch and trackpads only; a click picks
            // the row clicked
            child: ScrollConfiguration(
              behavior: ScrollConfiguration.of(context).copyWith(dragDevices: PointerDeviceKind.values.toSet()),
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTapUp: (details) => _pickRow(controller, details.localPosition.dy),
                  child: ListWheelScrollView.useDelegate(
                    controller: controller,
                    itemExtent: _itemExtent,
                    diameterRatio: _diameterRatio,
                    overAndUnderCenterOpacity: 0.35,
                    physics: const FixedExtentScrollPhysics(),
                    onSelectedItemChanged: (index) {
                      HapticFeedback.selectionClick();
                      onChanged(index);
                    },
                    childDelegate: ListWheelChildLoopingListDelegate(
                      children: [
                        for (var i = 0; i < count; i++)
                          // Taken before the scroll view's own handling: one row per notch of a mouse wheel
                          Listener(
                            onPointerSignal: (event) => _wheelStep(controller, event),
                            child: Center(child: Text(label(i), style: style)),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Scrolled when it doesn't fit (landscape, large text): its button always within reach
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                  if (!_short)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 14),
                      child: Semantics(header: true, child: Text(context.l10n.timeSheetTitle, style: theme.textTheme.titleLarge?.copyWith(fontSize: 20))),
                    ),
                  // Now, leave at, arrive by
                  Container(
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(color: colors.subtle, borderRadius: BorderRadius.circular(12)),
                    child: Row(
                      children: [
                        for (final (choice, label) in [
                          (_When.now, context.l10n.timeNow),
                          (_When.leaveAt, context.l10n.timeLeaveAt),
                          (_When.arriveBy, context.l10n.timeArriveBy),
                        ])
                          Expanded(
                            child: Semantics(
                              button: true,
                              selected: _when == choice,
                              child: _Focused(
                                radius: 10,
                                keys: {
                                  const SingleActivator(LogicalKeyboardKey.enter): () => _choose(choice),
                                  const SingleActivator(LogicalKeyboardKey.space): () => _choose(choice),
                                },
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () => _choose(choice),
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 150),
                                    constraints: BoxConstraints(minHeight: MediaQuery.textScalerOf(context).scale(14) + 24),
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                      color: _when == choice ? colors.card : Colors.transparent,
                                      borderRadius: BorderRadius.circular(10),
                                      boxShadow: _when == choice ? const [BoxShadow(color: Color(0x24000000), blurRadius: 3, offset: Offset(0, 1))] : null,
                                    ),
                                    child: SegmentLabel(
                                      label,
                                      among: [context.l10n.timeNow, context.l10n.timeLeaveAt, context.l10n.timeArriveBy],
                                      style: theme.textTheme.labelLarge?.copyWith(
                                        fontSize: 14,
                                        fontWeight: _when == choice ? FontWeight.w600 : FontWeight.w500,
                                        color: _when == choice ? null : colors.muted,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (timed) ...[
                    const SizedBox(height: 8),
                    DayChips(day: _day, today: _today, onChanged: (day) => setState(() => _day = day)),
                    const SizedBox(height: 8),
                    SizedBox(
                      height: _wheelHeight,
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          // The band of the time chosen
                          Container(
                            height: _itemExtent,
                            decoration: BoxDecoration(color: colors.subtle, borderRadius: BorderRadius.circular(12)),
                          ),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              wheel(
                                controller: _hours,
                                count: 24,
                                selected: _hour,
                                label: (i) => i.toString().padLeft(2, '0'),
                                onChanged: (i) => setState(() => _hour = i),
                                semantics: context.l10n.timeHours,
                              ),
                              Text(':', style: theme.textTheme.headlineSmall),
                              wheel(
                                controller: _minutes,
                                count: 60,
                                selected: _minute,
                                label: (i) => i.toString().padLeft(2, '0'),
                                onChanged: (i) => setState(() => _minute = i),
                                semantics: context.l10n.timeMinutes,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      (_when == _When.arriveBy ? context.l10n.timeSummaryArrive : context.l10n.timeSummaryLeave)(
                          formatClock(_chosen.toUtc()), _dayWords(context)),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(fontSize: 14, color: colors.muted),
                    ),
                  ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            FilledButton(onPressed: _apply, child: Text(context.l10n.apply)),
          ],
        ),
      ),
    );
  }
}

/// [child] reached with the Tab key, outlined while it is, [keys] acting on it (desktop, web)
class _Focused extends StatefulWidget {
  const _Focused({required this.keys, required this.radius, required this.child});

  final Map<ShortcutActivator, VoidCallback> keys;
  final double radius;
  final Widget child;

  @override
  State<_Focused> createState() => _FocusedState();
}

class _FocusedState extends State<_Focused> {
  bool _outlined = false;

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
        bindings: widget.keys,
        child: FocusableActionDetector(
          onShowFocusHighlight: (outlined) => setState(() => _outlined = outlined),
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(widget.radius),
              border: _outlined ? Border.all(color: Theme.of(context).colorScheme.primary, width: 2) : null,
            ),
            child: widget.child,
          ),
        ),
      );
}
