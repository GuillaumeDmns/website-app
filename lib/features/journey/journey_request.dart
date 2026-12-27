import 'package:flutter/foundation.dart';

import '../../core/api/models.dart';
import '../../core/utils/geo.dart';
import '../../core/utils/mode_kind.dart';
import '../../l10n/l10n.dart';

/// Start or end of a journey: the user position, a stop area or a point.
@immutable
class JourneyPlace {
  const JourneyPlace._({this._name = '', this.lat, this.lon, this.stopAreaId, this.isCurrentLocation = false});

  const JourneyPlace.currentLocation() : this._(isCurrentLocation: true);

  const JourneyPlace.point({required String name, required double lat, required double lon})
      : this._(name: name, lat: lat, lon: lon);

  const JourneyPlace.stopArea({required String name, required String id, double? lat, double? lon})
      : this._(name: name, stopAreaId: id, lat: lat, lon: lon);

  factory JourneyPlace.fromPlace(PlaceResult place) => place.type == PlaceType.stopArea
      ? JourneyPlace.stopArea(name: place.name, id: place.id, lat: place.lat, lon: place.lon)
      : JourneyPlace.point(name: place.name, lat: place.lat, lon: place.lon);

  final String _name;
  final double? lat;
  final double? lon;
  final String? stopAreaId;
  final bool isCurrentLocation;

  /// Shown to the user ("Ma position" in the app's language for the user position)
  String get name => isCurrentLocation ? currentL10n.myLocation : _name;

  /// Value of the `from` / `to` URL parameter: `here`, a stop area id or `lat,lon`
  String get param => isCurrentLocation ? 'here' : stopAreaId ?? '${lat!.toStringAsFixed(6)},${lon!.toStringAsFixed(6)}';

  /// Parses [param] (see above); [name] is shown to the user
  static JourneyPlace? parse(String? param, String? name) {
    if (param == null || param.isEmpty) {
      return null;
    }
    if (param == 'here') {
      return const JourneyPlace.currentLocation();
    }
    if (param.startsWith('IDFM:')) {
      return JourneyPlace.stopArea(name: name ?? param, id: param);
    }
    final parts = param.split(',');
    final position = parts.length == 2 ? positionOf(parts[0], parts[1]) : null;
    return position == null
        ? null
        : JourneyPlace.point(name: name ?? currentL10n.pointOnMap, lat: position.latitude, lon: position.longitude);
  }

  @override
  bool operator ==(Object other) => other is JourneyPlace && other.param == param;

  @override
  int get hashCode => param.hashCode;
}

enum WalkingSpeed {
  slow,
  normal,
  fast;

  String get label => switch (this) {
        slow => currentL10n.walkingSlow,
        normal => currentL10n.walkingNormal,
        fast => currentL10n.walkingFast,
      };

  String get apiName => name.toUpperCase();

  /// The pace Navitia plans the walks at (the backend's `WalkingSpeed`; Navitia's default for normal)
  double get metersPerSecond => switch (this) {
        slow => 0.9,
        normal => 1.12,
        fast => 1.5,
      };
}

/// Everything that defines a journey search; it is kept in the URL so that results can be shared or reloaded.
@immutable
class JourneyRequest {
  const JourneyRequest({
    this.from,
    this.to,
    this.datetime,
    this.arriveBy = false,
    this.modes = const {},
    this.wheelchair = false,
    this.walkingSpeed = WalkingSpeed.normal,
    this.bikeShare = false,
  });

  final JourneyPlace? from;
  final JourneyPlace? to;

  /// Null: leave now
  final DateTime? datetime;
  final bool arriveBy;

  /// Allowed modes, all when empty
  final Set<TransportMode> modes;
  final bool wheelchair;
  final WalkingSpeed walkingSpeed;

  /// A Vélib option is added to the results
  final bool bikeShare;

  bool get isComplete => from != null && to != null;

  /// This search with a time already passed back to now: an arrival or a departure that can't be made any more
  /// (a time chosen a while ago, kept when the destination changes; a link opened later) gives only journeys that
  /// can't be taken. A minute's grace: the time is chosen to the minute.
  JourneyRequest withoutPastTime(DateTime now) =>
      datetime != null && datetime!.isBefore(now.subtract(const Duration(minutes: 1)))
          ? copyWith(datetime: () => null, arriveBy: false)
          : this;

  /// The kinds the user chooses from, as on the map ([ModeKind.transit]: RER and Transilien are one, TER with them,
  /// Noctilien with the buses)
  static const choosableKinds = ModeKind.transit;

  /// Journeys may use [kind] (every kind without a choice)
  bool allows(ModeKind kind) => modes.isEmpty || kind.modes.any(modes.contains);

  /// [kind] is left out of the journeys (never without a choice)
  bool avoids(ModeKind kind) => !allows(kind);

  /// How many of the [choosableKinds] journeys may use
  int get allowedCount => choosableKinds.where(allows).length;

  /// [kind] allowed or not; never none, and all of them is no choice
  JourneyRequest withKind(ModeKind kind, bool allowed) => withKinds({
        for (final choosable in choosableKinds)
          if (choosable == kind ? allowed : allows(choosable)) choosable,
      });

  /// Journeys using [kinds] only; never none (unchanged then), and all of them is no choice
  JourneyRequest withKinds(Set<ModeKind> kinds) {
    if (kinds.isEmpty) {
      return this;
    }
    return copyWith(
      modes: choosableKinds.every(kinds.contains) ? <TransportMode>{} : {for (final kind in kinds) ...kind.modes},
    );
  }

  JourneyRequest copyWith({
    JourneyPlace? from,
    JourneyPlace? to,
    DateTime? Function()? datetime,
    bool? arriveBy,
    Set<TransportMode>? modes,
    bool? wheelchair,
    WalkingSpeed? walkingSpeed,
    bool? bikeShare,
  }) =>
      JourneyRequest(
        from: from ?? this.from,
        to: to ?? this.to,
        datetime: datetime != null ? datetime() : this.datetime,
        arriveBy: arriveBy ?? this.arriveBy,
        modes: modes ?? this.modes,
        wheelchair: wheelchair ?? this.wheelchair,
        walkingSpeed: walkingSpeed ?? this.walkingSpeed,
        bikeShare: bikeShare ?? this.bikeShare,
      );

  /// [journey] with its ends named as the user chose them ([JourneyPlace.name]): "Travail", not the address Navitia
  /// gives its point ("20 Rue des Mathurins"), "Ma position", not Navitia's "Position"; a stop keeps the planner's
  /// name, which is its own. Every journey of a search goes through it ([journeyPlanProvider]).
  JourneyOption namesOf(JourneyOption journey) {
    final sections = [...journey.sections];
    JourneyPoint? named(JourneyPoint? point, JourneyPlace? place) =>
        // A stop stays itself: chosen as such, or where a journey from "Ma position" starts right at a station
        point == null || point.stopAreaId != null || place == null || place.stopAreaId != null || place.name.isEmpty
            ? point
            : point.copyWith(name: place.name);
    if (sections.isNotEmpty) {
      sections.first = sections.first.copyWith(from: named(sections.first.from, from));
      sections.last = sections.last.copyWith(to: named(sections.last.to, to));
    }
    return journey.copyWith(sections: sections);
  }

  /// For a link to [journey]: "Ma position" becomes where the journey starts or ends, which is what the
  /// recipient needs (their own position would give another journey), named a point on the map: the recipient isn't there
  JourneyRequest forSharing(JourneyOption journey) {
    JourneyPlace fixed(JourneyPlace? place, JourneyPoint? point) => place != null && place.isCurrentLocation && point != null
        ? JourneyPlace.point(
            name: point.name == currentL10n.myLocation ? currentL10n.pointOnMap : point.name,
            lat: point.lat,
            lon: point.lon,
          )
        : place ?? const JourneyPlace.currentLocation();
    return copyWith(
      from: fixed(from, journey.sections.firstOrNull?.from),
      to: fixed(to, journey.sections.lastOrNull?.to),
    );
  }

  JourneyRequest swapped() => JourneyRequest(
        from: to,
        to: from,
        datetime: datetime,
        arriveBy: arriveBy,
        modes: modes,
        wheelchair: wheelchair,
        walkingSpeed: walkingSpeed,
        bikeShare: bikeShare,
      );

  Map<String, String> toQuery() => {
        if (from != null) 'from': from!.param,
        if (from != null && !from!.isCurrentLocation) 'fromName': from!.name,
        if (to != null) 'to': to!.param,
        if (to != null && !to!.isCurrentLocation) 'toName': to!.name,
        if (datetime != null) 'at': datetime!.toUtc().toIso8601String(),
        if (arriveBy) 'arriveBy': '1',
        if (modes.isNotEmpty) 'modes': modes.map((mode) => mode.apiName).join(','),
        if (wheelchair) 'wheelchair': '1',
        if (walkingSpeed != WalkingSpeed.normal) 'walk': walkingSpeed.apiName,
        if (bikeShare) 'velib': '1',
      };

  factory JourneyRequest.fromQuery(Map<String, String> query) => JourneyRequest(
        from: JourneyPlace.parse(query['from'], query['fromName']),
        to: JourneyPlace.parse(query['to'], query['toName']),
        datetime: DateTime.tryParse(query['at'] ?? ''),
        arriveBy: query['arriveBy'] == '1',
        modes: {
          for (final name in (query['modes'] ?? '').split(','))
            ...TransportMode.values.where((mode) => mode.apiName == name),
        },
        wheelchair: query['wheelchair'] == '1',
        walkingSpeed: WalkingSpeed.values.firstWhere((speed) => speed.apiName == query['walk'], orElse: () => WalkingSpeed.normal),
        bikeShare: query['velib'] == '1',
      );

  @override
  bool operator ==(Object other) => other is JourneyRequest && mapEquals(other.toQuery(), toQuery());

  @override
  int get hashCode => Object.hashAllUnordered(toQuery().entries.map((e) => '${e.key}=${e.value}'));
}
