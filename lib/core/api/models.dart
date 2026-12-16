import 'package:freezed_annotation/freezed_annotation.dart';

import '../../l10n/l10n.dart';
import '../utils/punctuality.dart';

part 'models.freezed.dart';
part 'models.g.dart';

/// Models of the backend mobility API (`/api/v2`) and auth endpoints.

enum TransportMode {
  @JsonValue('METRO')
  metro,
  @JsonValue('RER')
  rer,
  @JsonValue('TRANSILIEN')
  transilien,
  @JsonValue('TER')
  ter,
  @JsonValue('TRAM')
  tram,
  @JsonValue('BUS')
  bus,
  @JsonValue('NOCTILIEN')
  noctilien;

  /// Value used by the API (`METRO`…)
  String get apiName => name.toUpperCase();

  /// Trains, where the platform ("voie") is announced late and may change
  bool get isRail => this == rer || this == transilien || this == ter;

  /// Runs underground in places (the metro, the RER through Paris): there the network's positions stick at the station
  /// the train left, a rough one staying put is no sign the user is still there (`positionSince`); elsewhere it is
  bool get runsUnderground => this == metro || this == rer;

  /// Stops at platforms ("à quai"); buses stop at the curb ("à l'arrêt")
  bool get hasPlatforms => this != bus && this != noctilien;

  String get label => switch (this) {
        metro => currentL10n.modeMetro,
        rer => 'RER',
        transilien => 'Transilien',
        ter => 'TER',
        tram => 'Tram',
        bus => 'Bus',
        noctilien => 'Noctilien',
      };
}

@freezed
abstract class AuthTokens with _$AuthTokens {
  const factory AuthTokens({
    required String jwt,
    String? refreshToken,

    /// Access token lifetime in seconds
    int? expiresIn,
  }) = _AuthTokens;

  factory AuthTokens.fromJson(Map<String, dynamic> json) => _$AuthTokensFromJson(json);
}

/// A Google sign-in started for a desktop app (`POST /api/auth/google/desktop`)
@freezed
abstract class DesktopSignInStart with _$DesktopSignInStart {
  const factory DesktopSignInStart({
    /// Google's page, opened in the system browser
    required String authorizationUrl,

    /// Comes back to the app's port with the one-time code
    required String state,

    /// This sign-in's secret, sent back with the one-time code: the browser never sees it
    required String verifier,
  }) = _DesktopSignInStart;

  factory DesktopSignInStart.fromJson(Map<String, dynamic> json) => _$DesktopSignInStartFromJson(json);
}

@freezed
abstract class LineSummary with _$LineSummary {
  const factory LineSummary({
    /// IDFM line id, e.g. `C01371`; empty for a journey's line the GTFS doesn't know (the backend sends null)
    @JsonKey(defaultValue: '') required String id,
    String? name,
    String? longName,
    @JsonKey(unknownEnumValue: TransportMode.bus) required TransportMode mode,

    /// Hex colors without `#`
    String? color,
    String? textColor,

    /// Buses replacing a train, metro or tram line during works: a line of their own wearing its badge
    @Default(false) bool replacement,
  }) = _LineSummary;

  const LineSummary._();

  /// `Métro 1`, `RER A`, `Bus 38`, `Bus de remplacement L`
  String get label => replacement ? currentL10n.replacementBusLine(name ?? '').trim() : '${mode.label} ${name ?? ''}'.trim();

  factory LineSummary.fromJson(Map<String, dynamic> json) => _$LineSummaryFromJson(json);
}

@freezed
abstract class StopAreaSummary with _$StopAreaSummary {
  const factory StopAreaSummary({
    /// Stop area id, e.g. `IDFM:71264`
    required String id,
    required String name,
    required double lat,
    required double lon,

    /// Meters from the requested position (nearby results only)
    int? distance,
    @Default([]) List<LineSummary> lines,
  }) = _StopAreaSummary;

  factory StopAreaSummary.fromJson(Map<String, dynamic> json) => _$StopAreaSummaryFromJson(json);
}

/// What the real time says of a departure (`Departure.status`), the same whatever the operator
enum DepartureStatus {
  onTime,
  early,
  delayed,

  /// The vehicle won't stop
  cancelled,

  /// It passed without stopping
  missed,

  /// At the stop
  arrived,

  /// Gone: still listed by the backend a minute, for GO
  departed,

  /// On demand, not booked yet
  notExpected,
}

/// Length of a train, when the real time says (`VehicleFeatureRef`)
enum TrainLength { short, long }

@freezed
abstract class Departure with _$Departure {
  const factory Departure({
    /// Expected time when real time, scheduled otherwise
    required DateTime time,
    DateTime? aimedTime,
    required bool realtime,
    @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue) DepartureStatus? status,
    String? platform,
    bool? atStop,

    /// SNCF mission code (`POPI`)
    String? mission,

    /// SNCF train number
    String? trainNumber,
    @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue) TrainLength? trainLength,

    /// The real time's note about this stop (stop moved, …), in French
    String? note,
  }) = _Departure;

  const Departure._();

  /// It won't take anyone here: cancelled, or passed without stopping
  bool get cancelled => status == DepartureStatus.cancelled || status == DepartureStatus.missed;

  /// The real time says it left
  bool get departed => status == DepartureStatus.departed;

  bool get delayed => status == DepartureStatus.delayed;

  /// A short train: it stops along part of the platform only
  bool get shortTrain => trainLength == TrainLength.short;

  /// Shown late (`DepartureTime` in the delay's color, the home screen widget): said [delayed] by the real time, or at
  /// least [shownOffset] after [aimedTime]: SNCF and RATP never say a train is delayed, even 13 min late
  bool get late => delayed || (aimedTime != null && showsLate(time.difference(aimedTime!)));

  factory Departure.fromJson(Map<String, dynamic> json) => _$DepartureFromJson(json);
}

@freezed
abstract class LineDepartures with _$LineDepartures {
  const factory LineDepartures({
    required LineSummary line,
    required String destination,
    @Default([]) List<Departure> departures,
  }) = _LineDepartures;

  factory LineDepartures.fromJson(Map<String, dynamic> json) => _$LineDeparturesFromJson(json);
}

/// How a ride's arrival is known
enum ArrivalSource {
  /// The vehicle's real-time calls
  realtime,

  /// Its scheduled trip, shifted by its delay
  scheduled,

  /// The line's usual ride time
  typical,
}

/// A departure of a line from a stop, with its arrival at a further stop (`/lines/{id}/rides`)
@freezed
abstract class Ride with _$Ride {
  const factory Ride({
    required Departure departure,
    required String destination,
    DateTime? arrivalAt,
    @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue) ArrivalSource? arrivalSource,

    /// Where it stops from the boarding stop to the alighting one, both included, from its scheduled trip (a direct
    /// train skips some); empty when its trip isn't known
    @Default([]) List<JourneyStop> stops,

    /// Platform it arrives at at the alighting stop, when its real time there says
    String? arrivalPlatform,

    /// Its line, in the departures of a ride merged with those of its other lines ([JourneySection.alternatives]); set
    /// by the app, null in a list of one line
    @JsonKey(includeFromJson: false, includeToJson: false) String? lineId,
  }) = _Ride;

  factory Ride.fromJson(Map<String, dynamic> json) => _$RideFromJson(json);
}

/// A vehicle of a line the real time measured leaving a stop (`/lines/{id}/departed`, IDFM's new real time)
@freezed
abstract class DepartedRide with _$DepartedRide {
  const factory DepartedRide({
    /// SNCF train number, when given
    String? trainNumber,

    /// Its scheduled departure there: tells it apart without a number
    DateTime? aimedTime,

    /// When it left, as measured
    required DateTime leftAt,
    String? destination,
  }) = _DepartedRide;

  factory DepartedRide.fromJson(Map<String, dynamic> json) => _$DepartedRideFromJson(json);
}

/// A scheduled trip of a line from a stop to a further one (GTFS)
@freezed
abstract class ScheduledRide with _$ScheduledRide {
  const factory ScheduledRide({
    required DateTime departure,
    required DateTime arrival,
    String? destination,
    String? mission,
  }) = _ScheduledRide;

  factory ScheduledRide.fromJson(Map<String, dynamic> json) => _$ScheduledRideFromJson(json);
}

/// First and last scheduled rides between two stops of a line over the service day running now, and the first of
/// the next one (`/lines/{id}/rides/span`)
@freezed
abstract class RideSpan with _$RideSpan {
  const factory RideSpan({
    ScheduledRide? first,
    ScheduledRide? last,

    /// First ride of the following service day
    ScheduledRide? next,
  }) = _RideSpan;

  factory RideSpan.fromJson(Map<String, dynamic> json) => _$RideSpanFromJson(json);
}

@freezed
abstract class StopDepartures with _$StopDepartures {
  const factory StopDepartures({
    required StopAreaSummary stop,

    /// False when the real-time feed could not be reached (scheduled departures only)
    required bool realtimeAvailable,
    @Default([]) List<LineDepartures> lines,
  }) = _StopDepartures;

  const StopDepartures._();

  /// Without the departures the real time says are gone (listed a minute more by the backend, for GO)
  StopDepartures withoutDeparted() => lines.any((line) => line.departures.any((departure) => departure.departed))
      ? copyWith(lines: [
          for (final line in lines) line.copyWith(departures: line.departures.where((departure) => !departure.departed).toList()),
        ])
      : this;

  factory StopDepartures.fromJson(Map<String, dynamic> json) => _$StopDeparturesFromJson(json);
}

@freezed
abstract class Quay with _$Quay {
  const factory Quay({
    required String id,
    required String name,
    required double lat,
    required double lon,
    String? platformCode,

    /// 0 unknown, 1 accessible, 2 not accessible
    int? wheelchairBoarding,
    @Default([]) List<String> lineIds,
  }) = _Quay;

  factory Quay.fromJson(Map<String, dynamic> json) => _$QuayFromJson(json);
}

@freezed
abstract class Connection with _$Connection {
  const factory Connection({
    required String id,
    required String name,
    int? minTransferSeconds,

    /// Its lines: what one finds there (none from a backend that doesn't say)
    @Default([]) List<LineSummary> lines,
  }) = _Connection;

  factory Connection.fromJson(Map<String, dynamic> json) => _$ConnectionFromJson(json);
}

@freezed
abstract class StopAreaDetail with _$StopAreaDetail {
  const factory StopAreaDetail({
    required String id,
    required String name,
    required double lat,
    required double lon,

    /// 1 every quay accessible, 2 none, 0 otherwise or unknown
    @Default(0) int wheelchairBoarding,
    @Default([]) List<LineSummary> lines,
    @Default([]) List<Quay> quays,
    @Default([]) List<Connection> connections,

    /// Ways in and out, by number (none for most stops outside stations)
    @Default([]) List<StationEntrance> entrances,
  }) = _StopAreaDetail;

  factory StopAreaDetail.fromJson(Map<String, dynamic> json) => _$StopAreaDetailFromJson(json);
}

/// A way in and out of a station (GTFS entrance)
@freezed
abstract class StationEntrance with _$StationEntrance {
  const factory StationEntrance({
    required String id,

    /// Its number on the signs (`7`), when it has one
    String? code,

    /// The street or place it opens on (`r. de Presbourg`)
    required String name,
    required double lat,
    required double lon,

    /// 0 unknown, 1 step-free, 2 not
    int? wheelchairBoarding,
  }) = _StationEntrance;

  factory StationEntrance.fromJson(Map<String, dynamic> json) => _$StationEntranceFromJson(json);
}

@freezed
abstract class StopRef with _$StopRef {
  const factory StopRef({
    required String id,
    required String name,
    required double lat,
    required double lon,
  }) = _StopRef;

  factory StopRef.fromJson(Map<String, dynamic> json) => _$StopRefFromJson(json);
}

@freezed
abstract class LineBranch with _$LineBranch {
  const factory LineBranch({
    required String headsign,
    required int tripCount,
    @Default([]) List<StopRef> stops,

    /// `[lon, lat]` points of the drawn path
    @Default([]) List<List<double>> shape,
  }) = _LineBranch;

  factory LineBranch.fromJson(Map<String, dynamic> json) => _$LineBranchFromJson(json);
}

/// What the map draws of a line: its paths, each once whatever the ways and branches running on it (the metro, trains,
/// trams and cable car from IDFM's traces of the rail network where they fit, the buses from their GTFS shapes)
@freezed
abstract class LinePaths with _$LinePaths {
  const factory LinePaths({
    required LineSummary line,

    /// Each a list of `[lon, lat]` points
    @Default([]) List<List<List<double>>> paths,

    /// One per path: how far the map draws it from where it runs, in line widths to the right of its way, so that the
    /// lines sharing a stretch (the RER B and D from Gare du Nord to Châtelet) are drawn side by side; 0 for a line alone
    /// there, none from a backend before December 2026
    @Default([]) List<double> offsets,
  }) = _LinePaths;

  factory LinePaths.fromJson(Map<String, dynamic> json) => _$LinePathsFromJson(json);
}

@freezed
abstract class LineDirection with _$LineDirection {
  const factory LineDirection({
    required int directionId,

    /// Most frequent first
    @Default([]) List<LineBranch> branches,
  }) = _LineDirection;

  factory LineDirection.fromJson(Map<String, dynamic> json) => _$LineDirectionFromJson(json);
}

@freezed
abstract class LineDetail with _$LineDetail {
  const factory LineDetail({
    required LineSummary line,
    @Default([]) List<LineDirection> directions,
  }) = _LineDetail;

  factory LineDetail.fromJson(Map<String, dynamic> json) => _$LineDetailFromJson(json);
}

enum PlaceType {
  @JsonValue('STOP_AREA')
  stopArea,
  @JsonValue('ADDRESS')
  address,
  @JsonValue('POI')
  poi,
}

@freezed
abstract class PlaceResult with _$PlaceResult {
  const factory PlaceResult({
    @JsonKey(unknownEnumValue: PlaceType.poi) required PlaceType type,

    /// Stop area id for stop areas, else the source's (`address:…`, `poi:…` from the IGN, `osm:N123` from OpenStreetMap, Navitia's)
    required String id,

    /// With the town, e.g. `Mairie de Montreuil (Montreuil)`
    required String name,
    required double lat,
    required double lon,
    @Default([]) List<LineSummary> lines,

    /// A place's street and number (`1-7 Rue Pierre Lescot`), from OpenStreetMap
    String? address,

    /// A place's kind: OpenStreetMap's tag value (`pharmacy`, `bakery`, `cinema`…)
    String? category,
  }) = _PlaceResult;

  factory PlaceResult.fromJson(Map<String, dynamic> json) => _$PlaceResultFromJson(json);
}

@freezed
abstract class SearchResult with _$SearchResult {
  const factory SearchResult({
    @Default([]) List<LineSummary> lines,
    @Default([]) List<PlaceResult> places,
  }) = _SearchResult;

  factory SearchResult.fromJson(Map<String, dynamic> json) => _$SearchResultFromJson(json);
}

@freezed
abstract class JourneyPoint with _$JourneyPoint {
  const factory JourneyPoint({
    required String name,
    required double lat,
    required double lon,

    /// Set when the point is a stop
    String? stopAreaId,
  }) = _JourneyPoint;

  factory JourneyPoint.fromJson(Map<String, dynamic> json) => _$JourneyPointFromJson(json);
}

@freezed
abstract class JourneyStop with _$JourneyStop {
  const factory JourneyStop({
    required String name,
    required double lat,
    required double lon,
    DateTime? time,
  }) = _JourneyStop;

  factory JourneyStop.fromJson(Map<String, dynamic> json) => _$JourneyStopFromJson(json);
}

@freezed
abstract class WalkStep with _$WalkStep {
  const factory WalkStep({
    required String instruction,

    /// Meters
    @Default(0) int length,

    /// Seconds
    @Default(0) int duration,

    /// Turn at its start, in degrees: 0 straight on, negative to the left, positive to the right
    @Default(0) int direction,

    /// Meters from the start of the section where it starts
    @Default(0) int offset,

    /// Street, when given
    String? name,
  }) = _WalkStep;

  factory WalkStep.fromJson(Map<String, dynamic> json) => _$WalkStepFromJson(json);
}

enum SectionKind {
  @JsonValue('WALK')
  walk,
  @JsonValue('TRANSIT')
  transit,
  @JsonValue('TRANSFER')
  transfer,
  @JsonValue('WAIT')
  wait,
  @JsonValue('BIKE')
  bike,
  @JsonValue('CAR')
  car,
  @JsonValue('OTHER')
  other,
}

@freezed
abstract class JourneySection with _$JourneySection {
  const factory JourneySection({
    @JsonKey(unknownEnumValue: SectionKind.other) required SectionKind kind,
    required DateTime departure,
    required DateTime arrival,

    /// Seconds
    required int duration,
    JourneyPoint? from,
    JourneyPoint? to,
    LineSummary? line,
    String? headsign,

    /// `front`, `middle`, `back`
    @Default([]) List<String> boardingPositions,

    /// Served stops, boarding and alighting included
    @Default([]) List<JourneyStop> stops,
    @Default([]) List<WalkStep> steps,
    bool? realtime,

    /// Seconds late (real time only)
    int? delay,

    /// Meters
    int? length,

    /// `[lon, lat]` points
    @Default([]) List<List<double>> shape,

    /// Ways in and out of stations the walk goes through, in walking order: the ones Navitia's path takes (their ids
    /// are the GTFS entrances' of the stations' pages)
    @Default([]) List<StationEntrance> accesses,

    /// Other lines doing the same ride (the RER A's ride from Sartrouville to Poissy: the J), worked out by the backend
    /// from the GTFS: Navitia plans each ride on one line only
    @Default([]) List<LineSummary> alternatives,
  }) = _JourneySection;

  factory JourneySection.fromJson(Map<String, dynamic> json) => _$JourneySectionFromJson(json);
}

@freezed
abstract class JourneyOption with _$JourneyOption {
  const factory JourneyOption({
    /// Navitia classification: `best`, `rapid`, `comfort`, `less_fallback_walk`, `non_pt_walk`…
    String? type,
    @Default([]) List<String> tags,
    required DateTime departure,
    required DateTime arrival,

    /// Seconds
    required int duration,
    @Default(0) int transfers,
    int? walkingDuration,
    int? walkingDistance,

    /// Grams per passenger
    double? co2,

    /// Euro cents
    int? fare,
    @Default([]) List<JourneySection> sections,
  }) = _JourneyOption;

  const JourneyOption._();

  /// Public transport sections
  List<JourneySection> get rides => sections.where((section) => section.kind == SectionKind.transit).toList();

  factory JourneyOption.fromJson(Map<String, dynamic> json) => _$JourneyOptionFromJson(json);
}

@freezed
abstract class PageCursor with _$PageCursor {
  const factory PageCursor({required DateTime datetime, required bool arriveBy}) = _PageCursor;

  factory PageCursor.fromJson(Map<String, dynamic> json) => _$PageCursorFromJson(json);
}

@freezed
abstract class JourneyPlan with _$JourneyPlan {
  const factory JourneyPlan({
    @Default([]) List<JourneyOption> journeys,
    PageCursor? earlier,
    PageCursor? later,
  }) = _JourneyPlan;

  factory JourneyPlan.fromJson(Map<String, dynamic> json) => _$JourneyPlanFromJson(json);
}

enum FavoriteKind {
  @JsonValue('HOME')
  home,
  @JsonValue('WORK')
  work,
  @JsonValue('PLACE')
  place,
  @JsonValue('STOP')
  stop,
  @JsonValue('LINE')
  line;

  String get apiName => name.toUpperCase();
}

@freezed
abstract class Favorite with _$Favorite {
  const factory Favorite({
    required int id,
    @JsonKey(unknownEnumValue: FavoriteKind.place) required FavoriteKind kind,

    /// Address, place or stop name; null for lines
    String? label,
    double? lat,
    double? lon,

    /// Stop favorites, and places that are stop areas
    String? stopAreaId,

    /// Stop area with its lines (stop favorites)
    StopAreaSummary? stop,

    /// Line favorites
    LineSummary? line,
  }) = _Favorite;

  factory Favorite.fromJson(Map<String, dynamic> json) => _$FavoriteFromJson(json);
}

enum DisruptionSeverity {
  @JsonValue('INFO')
  info,
  @JsonValue('DISRUPTED')
  disrupted,
  @JsonValue('BLOCKING')
  blocking,
}

enum DisruptionCategory {
  @JsonValue('TRAFFIC')
  traffic,
  @JsonValue('WORKS')
  works,
  @JsonValue('ELEVATOR')
  elevator,
}

@freezed
abstract class Disruption with _$Disruption {
  const factory Disruption({
    required String id,
    @JsonKey(unknownEnumValue: DisruptionSeverity.info) required DisruptionSeverity severity,
    @JsonKey(unknownEnumValue: DisruptionCategory.traffic) required DisruptionCategory category,
    String? title,

    /// Plain text, paragraphs separated by blank lines
    String? message,
    String? cause,

    /// Current period, or the next one when not active
    DateTime? start,
    DateTime? end,

    /// False for an upcoming disruption
    required bool active,
    DateTime? updatedAt,

    /// Impacted lines, empty for a stop-only disruption (elevator…)
    @Default([]) List<String> lineIds,

    /// Parts of lines impacted, when IDFM says
    @Default([]) List<DisruptionSection> sections,

    /// On a stop area's disruptions: whether it touches that stop (its quays, an elevator, its line's whole length or a
    /// section holding it), false for one of its lines' elsewhere (folded on its page); null elsewhere, or from a
    /// backend that doesn't say
    bool? here,
  }) = _Disruption;

  factory Disruption.fromJson(Map<String, dynamic> json) => _$DisruptionFromJson(json);
}

/// Part of a line between two stop areas, named as in the GTFS
@freezed
abstract class DisruptionSection with _$DisruptionSection {
  const factory DisruptionSection({
    required String lineId,
    String? fromId,
    String? fromName,
    String? toId,
    String? toName,
  }) = _DisruptionSection;

  factory DisruptionSection.fromJson(Map<String, dynamic> json) => _$DisruptionSectionFromJson(json);
}

@freezed
abstract class LineTraffic with _$LineTraffic {
  const factory LineTraffic({
    required LineSummary line,

    /// Worst active disruption, null when the traffic is normal
    @JsonKey(unknownEnumValue: DisruptionSeverity.info) DisruptionSeverity? severity,

    /// Titles of the active disruptions, worst first
    @Default([]) List<String> titles,

    /// Works going on now on the line or at its stops, nothing else worse than an information: a works sign on its badge
    @Default(false) bool works,
  }) = _LineTraffic;

  factory LineTraffic.fromJson(Map<String, dynamic> json) => _$LineTrafficFromJson(json);
}

/// Vehicle of a line between two stops of one of its branches (directions/branches of [LineDetail])
@freezed
abstract class Vehicle with _$Vehicle {
  const factory Vehicle({
    required String id,

    /// Mission code or train number, when given (RER, Transilien)
    String? name,
    String? destination,
    required int direction,
    required int branch,

    /// Stop area just left, null when waiting at the first stop of the branch
    String? fromStopId,
    required String toStopId,
    String? toStopName,

    /// 0 (just left) to 1 (at the next stop), when fetched
    required double progress,
    required DateTime expectedAt,
    int? delaySeconds,

    /// Next stops with their times, from the next one (as far as the real time goes)
    @Default([]) List<VehicleCall> calls,

    /// Missing from the latest real time: kept a minute or two by the backend, moved along from where it was last seen
    @Default(false) bool stale,

    /// When it left [fromStopId], as measured by the real time; null when not measured
    DateTime? leftAt,
    @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue) TrainLength? trainLength,
  }) = _Vehicle;

  factory Vehicle.fromJson(Map<String, dynamic> json) => _$VehicleFromJson(json);
}

/// A next stop of a vehicle
@freezed
abstract class VehicleCall with _$VehicleCall {
  const factory VehicleCall({
    required String stopId,
    String? stopName,

    /// Arrival (its departure where the trip starts)
    required DateTime expectedAt,

    /// Departure when the real time gives one later than the arrival (a train standing there), else null
    DateTime? departureAt,
    int? delaySeconds,
    String? platform,

    /// A stop the real time doesn't give yet, its time estimated from the line's usual rides
    @Default(false) bool estimated,
  }) = _VehicleCall;

  factory VehicleCall.fromJson(Map<String, dynamic> json) => _$VehicleCallFromJson(json);
}

/// A stop a vehicle already served (or passed, as far as its expected times say)
@freezed
abstract class PastCall with _$PastCall {
  const factory PastCall({
    required String stopId,
    String? stopName,

    /// When it arrived: measured when [measured], else expected; null when not given (its first stop)
    DateTime? arrival,

    /// When it left, likewise; null when not given
    DateTime? departure,
    DateTime? aimedArrival,
    DateTime? aimedDeparture,

    /// Its times were measured by the real time, not only expected
    @Default(false) bool measured,

    /// Its departure (else arrival) less the scheduled one, when both are known
    int? delaySeconds,
    String? platform,
  }) = _PastCall;

  const PastCall._();

  /// When it was there: its departure, else its arrival
  DateTime? get time => departure ?? arrival;

  factory PastCall.fromJson(Map<String, dynamic> json) => _$PastCallFromJson(json);
}

/// A vehicle journey of a line, whole (`/lines/{id}/run`): the stops it served with their measured times, then its
/// next ones
@freezed
abstract class VehicleRun with _$VehicleRun {
  const factory VehicleRun({
    required String id,

    /// Mission code or train number, when given
    String? name,
    String? trainNumber,
    String? destination,
    @JsonKey(unknownEnumValue: JsonKey.nullForUndefinedEnumValue) TrainLength? trainLength,

    /// Where it is on the line, null when the backend doesn't place it (not left yet)
    Vehicle? vehicle,

    /// The stops it served, the first one first (empty when the real time doesn't give them: RATP)
    @Default([]) List<PastCall> past,

    /// Its next stops, from the next one
    @Default([]) List<VehicleCall> next,
  }) = _VehicleRun;

  factory VehicleRun.fromJson(Map<String, dynamic> json) => _$VehicleRunFromJson(json);
}

/// Scheduled departures of a line from a stop area over a service day (`/stops/{id}/timetable`)
@freezed
abstract class Timetable with _$Timetable {
  const factory Timetable({
    required StopAreaSummary stop,
    required LineSummary line,

    /// Service day: departures after midnight belong to the day before
    required DateTime date,
    @Default([]) List<TimetableDirection> directions,
  }) = _Timetable;

  factory Timetable.fromJson(Map<String, dynamic> json) => _$TimetableFromJson(json);
}

@freezed
abstract class TimetableDirection with _$TimetableDirection {
  const factory TimetableDirection({
    /// Main destinations, most served first
    required String name,
    @Default([]) List<TimetableEntry> departures,
  }) = _TimetableDirection;

  factory TimetableDirection.fromJson(Map<String, dynamic> json) => _$TimetableDirectionFromJson(json);
}

@freezed
abstract class TimetableEntry with _$TimetableEntry {
  const factory TimetableEntry({
    required DateTime time,
    required String destination,

    /// SNCF mission code
    String? mission,
  }) = _TimetableEntry;

  factory TimetableEntry.fromJson(Map<String, dynamic> json) => _$TimetableEntryFromJson(json);
}

/// A Vélib station with its availability
/// Periods of a service day over which a frequency is told (Paris time)
enum ServicePeriod {
  /// Before 7:00
  @JsonValue('EARLY_MORNING')
  earlyMorning,

  /// 7:00 to 10:00
  @JsonValue('MORNING_PEAK')
  morningPeak,

  /// 10:00 to 16:00
  @JsonValue('DAYTIME')
  daytime,

  /// 16:00 to 20:00
  @JsonValue('EVENING_PEAK')
  eveningPeak,

  /// 20:00 to midnight
  @JsonValue('EVENING')
  evening,

  /// After midnight, on the same service day
  @JsonValue('NIGHT')
  night,
}

/// How often a direction leaves over a period of the day, from the schedule
@freezed
abstract class Frequency with _$Frequency {
  const factory Frequency({
    @JsonKey(unknownEnumValue: ServicePeriod.daytime) required ServicePeriod period,

    /// The first departure for the first period of the day
    required DateTime start,

    /// The last departure for the last period of the day
    required DateTime end,
    required int departures,

    /// Usual minutes between two departures; null with a single departure
    int? minMinutes,
    int? maxMinutes,
  }) = _Frequency;

  factory Frequency.fromJson(Map<String, dynamic> json) => _$FrequencyFromJson(json);
}

/// First and last scheduled departures of a direction over a service day, and its frequency per period
@freezed
abstract class ServiceDirection with _$ServiceDirection {
  const factory ServiceDirection({
    /// Main destinations, most served first
    required String name,

    /// For a line, index of the direction in its detail; null at a stop area
    int? direction,

    /// Where a line's departures are counted (its busiest stop of the direction); null at a stop area
    StopRef? at,
    required DateTime first,
    required DateTime last,
    @Default([]) List<Frequency> frequencies,
  }) = _ServiceDirection;

  const ServiceDirection._();

  /// Frequency of the period running at [now], null outside the service
  Frequency? frequencyAt(DateTime now) =>
      frequencies.where((frequency) => !now.isBefore(frequency.start) && now.isBefore(frequency.end)).firstOrNull;

  factory ServiceDirection.fromJson(Map<String, dynamic> json) => _$ServiceDirectionFromJson(json);
}

/// Service hours of a line (at a stop area or along the line) over a service day, per direction
@freezed
abstract class LineServiceHours with _$LineServiceHours {
  const factory LineServiceHours({
    required LineSummary line,

    /// Service day (departures after midnight belong to the day before)
    required DateTime date,
    @Default([]) List<ServiceDirection> directions,
  }) = _LineServiceHours;

  factory LineServiceHours.fromJson(Map<String, dynamic> json) => _$LineServiceHoursFromJson(json);
}

/// Service hours of the lines leaving a stop area over a service day
@freezed
abstract class StopServiceHours with _$StopServiceHours {
  const factory StopServiceHours({
    required StopAreaSummary stop,
    required DateTime date,
    @Default([]) List<LineServiceHours> lines,
  }) = _StopServiceHours;

  factory StopServiceHours.fromJson(Map<String, dynamic> json) => _$StopServiceHoursFromJson(json);
}

@freezed
abstract class BikeStation with _$BikeStation {
  const factory BikeStation({
    required String id,
    String? code,
    required String name,
    required double lat,
    required double lon,
    @Default(0) int capacity,
    @Default(0) int mechanical,
    @Default(0) int electric,

    /// Free docks
    @Default(0) int docks,
    @Default(true) bool renting,
    @Default(true) bool returning,

    /// Meters, when asked around a position
    int? distance,
    DateTime? reportedAt,
  }) = _BikeStation;

  const BikeStation._();

  int get bikes => mechanical + electric;

  factory BikeStation.fromJson(Map<String, dynamic> json) => _$BikeStationFromJson(json);
}

/// What the backend tells the apps at start-up (`/api/v2/app-config`): a published app can't be taken back
@freezed
abstract class RemoteConfig with _$RemoteConfig {
  const factory RemoteConfig({
    /// Oldest supported version per platform (`android`, `web`…), `X.Y.Z`
    @Default({}) Map<String, String> minVersions,

    /// Features switched off (`vehicles`…)
    @Default([]) List<String> disabledFeatures,

    /// Message for the home page per language (`fr`, `en`)
    @Default({}) Map<String, String> notice,
  }) = _RemoteConfig;

  factory RemoteConfig.fromJson(Map<String, dynamic> json) => _$RemoteConfigFromJson(json);
}

/// The signed-in user's account (`/api/v2/me`)
@freezed
abstract class Account with _$Account {
  const factory Account({
    String? email,

    /// First name given by Google, null for a password account
    String? firstName,
    required String role,
    @Default(false) bool google,
    DateTime? createdAt,
  }) = _Account;

  factory Account.fromJson(Map<String, dynamic> json) => _$AccountFromJson(json);
}

/// A personal API token of an admin (Bruno, scripts), without its value
@freezed
abstract class ApiToken with _$ApiToken {
  const factory ApiToken({
    required int id,
    required String name,
    required DateTime createdAt,
    required DateTime expiresAt,
    DateTime? lastUsedAt,
  }) = _ApiToken;

  factory ApiToken.fromJson(Map<String, dynamic> json) => _$ApiTokenFromJson(json);
}

/// A token just created, with its value (only given this once)
@freezed
abstract class NewApiToken with _$NewApiToken {
  const factory NewApiToken({required ApiToken apiToken, required String token}) = _NewApiToken;

  factory NewApiToken.fromJson(Map<String, dynamic> json) => _$NewApiTokenFromJson(json);
}
