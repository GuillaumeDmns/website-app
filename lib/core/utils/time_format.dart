import 'dart:math' as math;

import 'package:intl/intl.dart';

import '../../l10n/l10n.dart';
import '../api/models.dart';
import 'paris_time.dart';

/// `08:05`, the time of Paris wherever the device is ([parisTime])
String formatClock(DateTime time) {
  final clock = parisTime(time);
  return '${clock.hour.toString().padLeft(2, '0')}:${clock.minute.toString().padLeft(2, '0')}';
}

/// Short label of a departure as shown in lists, on the app's one scale of nearness: `À quai` (`À l'arrêt` for a bus,
/// or when [mode] is unknown) standing there or due within 30 s, `En approche` within the minute, then `3 min`, `14:52`
/// from an hour; `Supprimé`. Within a sentence, [inSentence] lowers it (`puis à quai et 10 min`).
String departureLabel(Departure departure, DateTime now, {TransportMode? mode}) {
  final l10n = currentL10n;
  if (departure.cancelled) {
    return l10n.departureCancelled;
  }
  final seconds = departure.time.difference(now).inSeconds;
  if (departure.atStop == true || seconds <= 30) {
    return mode?.hasPlatforms ?? false ? l10n.departureAtPlatform : l10n.departureAtStop;
  }
  final minutes = seconds ~/ 60;
  if (minutes < 1) {
    return l10n.departureApproaching;
  }
  if (minutes < 60) {
    return l10n.minutesShort(minutes);
  }
  return formatClock(departure.time);
}

/// [label] of [departureLabel] within a sentence: `à quai`, `en approche` (the times and minutes as they are)
String inSentence(String label) =>
    label.isNotEmpty && label[0] != label[0].toLowerCase() && !RegExp(r'^\d').hasMatch(label)
        ? '${label[0].toLowerCase()}${label.substring(1)}'
        : label;

/// `250 m`, `1,2 km` (`1.2 km` in English)
/// Minutes on foot for [meters] (about 80 m a minute)
int walkingMinutes(int meters) => (meters / 80).ceil().clamp(1, 999);

/// Beyond this, a place is too far to walk: its distance said in km
const walkableMeters = 2000;

/// How far a place is from the user, said the same everywhere (audit H6): in minutes on foot (`6 min à pied`), the
/// meters for a screen reader; in km beyond [walkableMeters]
String walkingDistance(int meters) =>
    meters <= walkableMeters ? currentL10n.minutesOnFoot(walkingMinutes(meters)) : formatDistance(meters);

String formatDistance(int meters) =>
    meters < 1000 ? '$meters\u00a0m' : '${NumberFormat('0.0', currentL10n.localeName).format(meters / 1000)}\u00a0km';

/// `12 min`, `1 h 05` (non-breaking spaces: never split across lines)
String formatDuration(int seconds) {
  final minutes = (seconds / 60).round();
  if (minutes < 60) {
    return '$minutes\u00a0min';
  }
  return '${minutes ~/ 60}\u00a0h\u00a0${(minutes % 60).toString().padLeft(2, '0')}';
}

/// `Partez maintenant`, `Partez dans 12 min`: when to leave, [leaveIn] from now
String leaveInLabel(Duration leaveIn) =>
    leaveIn.inMinutes <= 0 ? currentL10n.leaveNowShort : currentL10n.leaveIn(formatDuration(leaveIn.inSeconds));

/// A journey leaving at [departure] can no longer be taken from [now]: a search for a time already passed, a list
/// left open. Only for a journey with departures to catch ([timed]): a walk or a Vélib ride leaves any time.
bool departureGone(DateTime departure, DateTime now, {bool timed = true}) =>
    timed && departure.isBefore(now.subtract(const Duration(minutes: 1)));

/// When to leave for a journey leaving at [departure] ([leaveInLabel]); once gone ([departureGone]), its time alone,
/// `Départ à 18:22`: never "Partez maintenant" for a journey that left already
String leaveLabel(DateTime departure, DateTime now, {bool timed = true}) => departureGone(departure, now, timed: timed)
    ? currentL10n.departureAtTime(formatClock(departure))
    : leaveInLabel(departure.difference(now));

/// Whole minutes left before [duration] is over, as the departure lists count them: rounded down, at least 1, and 0
/// ("now") within 30 s
int minutesLeft(Duration duration) => duration.inSeconds <= 30 ? 0 : math.max(1, duration.inSeconds ~/ 60);

extension RoundedMinutes on Duration {
  /// The nearest whole minute: a delay, a gap between two departures
  int get roundedMinutes => (inSeconds / 60).round();
}

/// `2,55 €` (`€2.55` in English)
String formatFare(int cents) =>
    NumberFormat.currency(locale: currentL10n.localeName, symbol: '€', decimalDigits: 2).format(cents / 100);

/// The day of [time] on the calendar (an instant's: of its [parisTime]), at midnight UTC: a day more is then always 24 h
/// more, the days the clocks change too (23 or 25 h long)
DateTime dayOf(DateTime time) => DateTime.utc(time.year, time.month, time.day);

/// The hour a clock shows in Paris at [time], counted from the service day [day] ([dayOf]): after midnight they go on (24, 25…)
int serviceHour(DateTime time, DateTime day) {
  final clock = parisTime(time);
  return dayOf(clock).difference(day).inDays * 24 + clock.hour;
}

/// `sam. 3 oct.` (`Sat, Oct 3`), or `aujourd'hui` / `demain`: the day it is in Paris
String formatDay(DateTime time, DateTime now) {
  final clock = parisTime(time);
  return switch (dayOf(clock).difference(dayOf(parisTime(now))).inDays) {
    0 => currentL10n.today,
    1 => currentL10n.tomorrow,
    _ => DateFormat.MMMEd(currentL10n.localeName).format(clock),
  };
}

/// `11 oct. 2026` (`Oct 11, 2026`), in Paris
String formatShortDate(DateTime time) => DateFormat.yMMMd(currentL10n.localeName).format(parisTime(time));
