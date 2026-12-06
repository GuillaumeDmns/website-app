/// How far off its schedule the real time must put a departure for it to show late or early: 2 min. Closer, the offset
/// is mostly noise, not a delay felt on the platform: a feed's steady offset from the GTFS schedule (the RER A at Gare de
/// Lyon, every train +45 s, even those of midnight) or a few seconds across a minute; Citymapper shows those on time
/// too. Only for what is shown: GO's tracking and the vehicle matching keep the exact offset.
const shownOffset = Duration(minutes: 2);

/// Whether a time [off] its schedule (expected less planned) shows late: from [shownOffset], or as soon as it is later
/// at all when the real time says it is [delayed] (some bus operators do, from a minute; SNCF and RATP never do).
bool showsLate(Duration off, {bool delayed = false}) => off >= shownOffset || (delayed && off > Duration.zero);

/// Whether a time [off] its schedule shows early: from [shownOffset] ahead (the real time has no early status)
bool showsEarly(Duration off) => off <= -shownOffset;

/// The app's one rule for a time moved by the real time, everywhere one is shown (a station's board, a vehicle's stops,
/// the notification of a departure followed, GO): the minutes between the clocks [planned] and [time] print (local
/// time, to the minute), late above 0, early below; 0 when shown on time: less than [shownOffset] off and not
/// [delayed] (the RER A's +45 s, 21:07:41 then 21:08:26, is on time), or both printing the same minute. A delay said
/// in words (`3 min de retard`) says these minutes: what the two clocks shown differ by.
int movedMinutes(DateTime time, DateTime? planned, {bool delayed = false}) {
  if (planned == null) {
    return 0;
  }
  final off = time.difference(planned);
  if (!showsLate(off, delayed: delayed) && !showsEarly(off)) {
    return 0;
  }
  return _printedMinute(time).difference(_printedMinute(planned)).inMinutes;
}

/// The clock to print for [time] planned at [planned]: the planned one on time ([movedMinutes] 0: a few seconds more
/// or less never change it, as a station's board), else [time]
DateTime shownTime(DateTime time, DateTime? planned, {bool delayed = false}) =>
    planned != null && movedMinutes(time, planned, delayed: delayed) == 0 ? planned : time;

/// The minute a clock prints for [time]: its local time without the seconds
DateTime _printedMinute(DateTime time) {
  final local = time.toLocal();
  return local.subtract(Duration(seconds: local.second, milliseconds: local.millisecond, microseconds: local.microsecond));
}
