import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_exception.dart';
import '../../core/api/api_providers.dart';
import '../../core/api/models.dart';
import '../../core/api/request_retry.dart';
import '../../core/location/location_providers.dart';
import '../../core/telemetry/telemetry.dart';
import '../../core/utils/refresh.dart';
import '../../l10n/l10n.dart';
import 'journey_request.dart';
import 'journey_retime.dart';

/// Journey options for a complete request. "Ma position" is resolved to the current user position.
final journeyPlanProvider = FutureProvider.autoDispose.family<JourneyPlan, JourneyRequest>((ref, request) async {
  Future<String> resolve(JourneyPlace place) async {
    if (!place.isCurrentLocation) {
      return place.stopAreaId ?? '${place.lat},${place.lon}';
    }
    // First fix may still be coming
    final position = ref.read(userLocationProvider).value ??
        await ref.read(userLocationProvider.future).timeout(const Duration(seconds: 8), onTimeout: () => null);
    if (position == null) {
      throw ApiException(currentL10n.locationUnavailableChooseStart);
    }
    return '${position.latitude},${position.longitude}';
  }

  final telemetry = ref.read(telemetryProvider);
  final from = await resolve(request.from!);
  final to = await resolve(request.to!);
  // From the request sent, without waiting for the position
  final watch = Stopwatch()..start();
  final plan = await ref.mobilityApi.journeys(
    from: from,
    to: to,
    datetime: request.datetime,
    arriveBy: request.arriveBy,
    modes: request.modes,
    wheelchair: request.wheelchair,
    walkingSpeed: request.walkingSpeed.apiName,
    bikeShare: request.bikeShare,
  );
  telemetry.timing('journey', watch.elapsed);
  // Its ends named as the user chose them ("Travail", "Ma position"), the options of one way on the same lines
  return plan.copyWith(journeys: [for (final journey in withWayLines(plan.journeys)) request.namesOf(journey)]);
}, retry: neverRetry);

/// Next departures of a ride's line from its boarding stop that stop at its alighting stop, with their arrival there,
/// from the time the traveller gets there (now when null), refreshed while shown, and with the screen off while GO
/// follows a journey: see [rideRefreshPeriod]. Those not
/// shown for a period are outdated, see [currentRides]: the journey detail under GO's page keeps them alive, paused.
final rideOptionsProvider = FutureProvider.autoDispose.family<List<Ride>, RideKey>((ref, key) async {
  ref.refreshEvery(rideRefreshPeriod(key.after, DateTime.now()), reloadWhenHidden: true, whileFollowed: true);
  return ref.mobilityApi.lineRides(key.lineId, from: key.from, to: key.to, after: key.after, limit: 8);
});

/// The departures to show from what [rideOptionsProvider] holds: none while those not shown for a period are asked
/// again, rather than what was known then
List<Ride> currentRides(AsyncValue<List<Ride>>? options) =>
    options == null || options.isReloading ? const [] : options.value ?? const [];

/// How often the departures of a ride are asked again: every 30 s, every 2 min while they start more than 15 min from
/// [now] (GO's connection at the end of a long ride, a journey for later): their real time matters closer, and each
/// request keeps the phone's radio awake for seconds
Duration rideRefreshPeriod(DateTime? after, DateTime now) =>
    after != null && after.difference(now) > const Duration(minutes: 15) ? const Duration(minutes: 2) : const Duration(seconds: 30);

/// Departures of a ride for [retimeJourney], from a widget: watched, so that the journey follows real time. Lists
/// are only asked within the next 12 hours (the API's limit).
RideLookup watchRides(WidgetRef ref, DateTime now) => (key) {
      final after = key.after;
      if (after != null && after.isAfter(now.add(const Duration(hours: 11)))) {
        return null;
      }
      return ref.watch(rideOptionsProvider(key)).value;
    };

/// Where a ride's departures are asked, its other lines' included ([alternativeKeys]): its key and those lines' ids
/// (joined, so that two equal ones are the same provider's)
typedef RideChoicesKey = ({RideKey key, String others});

/// The [RideChoicesKey] of [section] boarded as [key]
RideChoicesKey rideChoicesKey(JourneySection section, RideKey key) =>
    (key: key, others: [for (final other in alternativeKeys(section, key)) other.lineId].join(','));

/// A ride's departures and those of its other lines doing it, as one list ([mergedRides], each with its line): what GO
/// waits for. Its own line's loading and refreshes are the list's; another line still unknown is left out.
final rideChoicesProvider = Provider.autoDispose.family<AsyncValue<List<Ride>>, RideChoicesKey>((ref, of) {
  final key = of.key;
  final others = [
    for (final lineId in of.others.split(','))
      if (lineId.isNotEmpty) (lineId: lineId, from: key.from, to: key.to, after: key.after),
  ];
  // All asked at once, not the others once its own are known
  final own = ref.watch(rideOptionsProvider(key));
  final lists = {for (final other in others) other: ref.watch(rideOptionsProvider(other)).value};
  final merged = mergedRides(key, others, (other) => other == key ? own.value : lists[other]);
  return merged == null ? own : own.whenData((_) => merged);
});

/// The departures of a ride's [plan] from a widget, watched: its line's merged with its other lines' ([planRides]);
/// null while its line's are unknown
List<Ride>? watchPlanRides(WidgetRef ref, RidePlan plan) {
  // All asked at once, not the others once its own are known
  final lists = {for (final key in [plan.key, ...plan.alternatives]) key: ref.watch(rideOptionsProvider(key)).value};
  return planRides(plan, (key) => lists[key]);
}

/// A journey option found again from a detail link (`Routes.journeyDetailOf`): the search run at the option's
/// departure time, then the option with the same lines leaving closest to it. Null when none is found.
final sharedJourneyProvider = FutureProvider.autoDispose.family<JourneyOption?, String>((ref, query) async {
  final params = Uri.splitQueryString(query);
  final departure = DateTime.tryParse(params['dep'] ?? '');
  final request = JourneyRequest.fromQuery(params);
  if (departure == null || !request.isComplete) {
    return null;
  }
  final plan = await ref.watch(journeyPlanProvider(request.copyWith(datetime: () => departure, arriveBy: false)).future);
  final lines = params['lines'] ?? '';
  JourneyOption? best;
  for (final option in plan.journeys) {
    final sameLines = option.rides.map((ride) => ride.line?.id ?? '').join(',') == lines;
    final bestSameLines = best != null && best.rides.map((ride) => ride.line?.id ?? '').join(',') == lines;
    final closer = best == null ||
        option.departure.difference(departure).abs() < best.departure.difference(departure).abs();
    if (best == null || (sameLines && !bestSameLines) || (sameLines == bestSameLines && closer)) {
      best = option;
    }
  }
  return best;
}, retry: neverRetry);

/// Option opened in the detail page (kept here rather than in the URL: it is a snapshot of a search)
class SelectedJourney extends Notifier<JourneyOption?> {
  @override
  JourneyOption? build() => null;

  /// Search the option comes from (its options are reused to recalculate in GO mode)
  JourneyRequest? request;

  void select(JourneyOption journey, JourneyRequest request) {
    this.request = request;
    state = journey;
  }
}

final selectedJourneyProvider = NotifierProvider<SelectedJourney, JourneyOption?>(SelectedJourney.new);
