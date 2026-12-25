/// The clock of Paris, the network's, whatever the device's: its times are those of the station's boards, shown to a
/// visitor preparing a trip from London as to someone on the platform. No time zone database: the European rule, an
/// hour ahead of UTC in winter and two in summer, from the last Sunday of March to the last one of October, both at
/// 1:00 UTC.
library;

/// What a clock in Paris shows at [instant], as the fields of a UTC date: only to read its day and hour or to print it
/// (`DateFormat`), never an instant to compare or to send
DateTime parisTime(DateTime instant) {
  final utc = instant.toUtc();
  return utc.add(_offsetAt(utc));
}

/// The instant a clock in Paris shows this time (UTC). In October the hour shown twice is the first one; in March the
/// one skipped is an hour later (2:30 is 3:30), as the device's own clock does.
DateTime parisInstant(int year, int month, int day, [int hour = 0, int minute = 0]) {
  final clock = DateTime.utc(year, month, day, hour, minute);
  final summer = clock.subtract(_summer);
  return _offsetAt(summer) == _summer ? summer : clock.subtract(_winter);
}

/// The service day running at [instant] (midnight UTC, like `dayOf`): the day before's until 3:00, as the backend counts
DateTime serviceDayAt(DateTime instant) {
  final clock = parisTime(instant).subtract(const Duration(hours: _serviceDayStart));
  return DateTime.utc(clock.year, clock.month, clock.day);
}

/// When the service day running at [instant] gives way to the next one
DateTime nextServiceDayAfter(DateTime instant) {
  final day = serviceDayAt(instant);
  return parisInstant(day.year, day.month, day.day + 1, _serviceDayStart);
}

const _serviceDayStart = 3;

const _winter = Duration(hours: 1);
const _summer = Duration(hours: 2);

Duration _offsetAt(DateTime utc) => switch (utc.month) {
      > DateTime.march && < DateTime.october => _summer,
      DateTime.march => utc.isBefore(_change(utc)) ? _winter : _summer,
      DateTime.october => utc.isBefore(_change(utc)) ? _summer : _winter,
      _ => _winter,
    };

/// When the clocks change in the month of [utc], March or October: its last Sunday (both have 31 days), 1:00 UTC
DateTime _change(DateTime utc) {
  final last = DateTime.utc(utc.year, utc.month, 31, 1);
  return last.subtract(Duration(days: last.weekday % DateTime.sunday));
}
