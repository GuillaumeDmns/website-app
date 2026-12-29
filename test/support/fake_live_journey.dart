import 'dart:ui';

import 'package:website_app/core/platform/live_journey.dart';

/// The system's notification of the tests: what it was given, "Terminer" / "Arrêter" tapped on demand
class FakeLiveJourney implements LiveJourney {
  final updates = <LiveJourneyUpdate>[];
  final departures = <LiveDeparture>[];
  int stops = 0;

  /// Every alert that rang, and the one still there ([stop] takes it away unless told to keep it)
  final alerts = <String>[];
  String? alertShown;
  VoidCallback? _stop;

  void tapStop() => _stop?.call();

  @override
  Future<void> followDeparture(LiveDeparture departure) async => departures.add(departure);

  @override
  Future<void> update(LiveJourneyUpdate update) async => updates.add(update);

  @override
  Future<void> alert(String title, String? body) async {
    alerts.add(title);
    alertShown = title;
  }

  @override
  Future<void> prepare() async {}

  @override
  Future<void> stop({bool keepAlert = false}) async {
    stops++;
    if (!keepAlert) {
      alertShown = null;
    }
  }

  @override
  Future<void> keepScreenOn(bool on) async => screenOn = on;

  /// The screen is kept on
  bool screenOn = false;

  @override
  void onStop(VoidCallback stop) => _stop = stop;

  @override
  Future<bool> stopRequested() async => false;
}
