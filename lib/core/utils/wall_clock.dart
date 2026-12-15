import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The device's time, to tell how old something is. Not a timer nor a stopwatch: they stand still while a phone sleeps,
/// where data go on ageing. The tests give it theirs.
final wallClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);
