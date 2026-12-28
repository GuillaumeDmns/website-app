import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../offline/offline_cache.dart';
import '../storage/network_answers.dart';
import 'api_exception.dart';
import 'fresh_answers.dart';
import 'models.dart';

/// Backend mobility endpoints (`/api/v2`).
class MobilityApi {
  MobilityApi(this._dio, {this.cancelToken, this.onFresh, this.onUnreachable, this.network, this.onChanged});

  final Dio _dio;

  /// Gives up the reads still on their way once cancelled
  final CancelToken? cancelToken;

  /// Told how long each answer read is the latest there is, when the server says it
  final void Function(Duration maxAge)? onFresh;

  /// Told of a read the server couldn't be reached for (not a journey search, which only goes on a gesture)
  final void Function()? onUnreachable;

  /// The map of the network kept on the device, null where there is no such place (the web)
  final NetworkAnswers? network;

  /// Told that a part of the map of the network given as kept has changed since: to be read again
  final void Function()? onChanged;

  /// The same API whose reads (GET) are given up when [cancelToken] is cancelled: those of a page left, of a text
  /// typed further, of a part of the map moved away from. What changes something on the server always goes through.
  MobilityApi cancelledWith(CancelToken cancelToken, {void Function(Duration maxAge)? onFresh, void Function()? onUnreachable, void Function()? onChanged}) =>
      MobilityApi(_dio, cancelToken: cancelToken, onFresh: onFresh, onUnreachable: onUnreachable, network: network, onChanged: onChanged);

  ApiException _failure(DioException error) {
    if (error.response == null && error.type != DioExceptionType.cancel && error.requestOptions.path != _journeys) {
      onUnreachable?.call();
    }
    return ApiException.fromDio(error);
  }

  static const _journeys = '/api/v2/journeys';

  void _freshness(Response<dynamic> response) {
    if (maxAgeOf(response) case final maxAge?) {
      onFresh?.call(maxAge);
    }
  }

  Future<List<StopDepartures>> nearbyDepartures(double lat, double lon, {int radius = 500, int maxStops = 5, int limit = 3}) =>
      _getList('/api/v2/nearby/departures', (json) => StopDepartures.fromJson(json).withoutDeparted(),
          {'lat': lat, 'lon': lon, 'radius': radius, 'maxStops': maxStops, 'limit': limit});

  /// Stop areas inside a box with their lines, the closest to its middle when it has more than [limit]: the map's
  Future<List<StopAreaSummary>> stopsInBox(double minLat, double minLon, double maxLat, double maxLon, {int limit = 500}) =>
      _getList('/api/v2/stops', StopAreaSummary.fromJson,
          {'minLat': minLat, 'minLon': minLon, 'maxLat': maxLat, 'maxLon': maxLon, 'limit': limit});

  /// The paths of every metro, RER, train, tram and cable car line: the network under the map's stops
  Future<List<LinePaths>> guidedLinePaths() => _getNetwork('/api/v2/line-paths', LinePaths.fromJson);

  /// Every station of the metro, RER, train, tram and cable car lines, with those lines only (GTFS)
  Future<List<StopAreaSummary>> stations() => _getNetwork('/api/v2/stations', StopAreaSummary.fromJson);

  /// The paths of the bus lines crossing a box (at most 0.1° a side), cut to it
  Future<List<LinePaths>> busLinePaths(double minLat, double minLon, double maxLat, double maxLon) =>
      _getList('/api/v2/line-paths/bus', LinePaths.fromJson, {'minLat': minLat, 'minLon': minLon, 'maxLat': maxLat, 'maxLon': maxLon});

  Future<StopAreaDetail> stopArea(String stopAreaId) =>
      _get('/api/v2/stops/${Uri.encodeComponent(stopAreaId)}', StopAreaDetail.fromJson);

  Future<StopDepartures> stopDepartures(String stopAreaId, {String? lineId, int limit = 3}) =>
      _get('/api/v2/stops/${Uri.encodeComponent(stopAreaId)}/departures', (json) => StopDepartures.fromJson(json).withoutDeparted(),
          {'lineId': ?lineId, 'limit': limit});

  Future<LineDetail> line(String lineId) => _get('/api/v2/lines/${Uri.encodeComponent(lineId)}', LineDetail.fromJson);

  /// Next departures of a line from [from] stopping at [to], with their arrival there
  /// ([after]: from then on, e.g. arrival at a connection, instead of now)
  Future<List<Ride>> lineRides(String lineId, {required String from, required String to, DateTime? after, int limit = 6}) =>
      _getList('/api/v2/lines/${Uri.encodeComponent(lineId)}/rides', Ride.fromJson,
          {'from': from, 'to': to, 'after': ?after?.toUtc().toIso8601String(), 'limit': limit});

  /// Vehicles of a line measured leaving [from] in the last half hour, the last one first (empty without the
  /// backend's network snapshot)
  Future<List<DepartedRide>> lineDeparted(String lineId, {required String from}) =>
      _getList('/api/v2/lines/${Uri.encodeComponent(lineId)}/departed', DepartedRide.fromJson, {'from': from});

  /// First and last scheduled rides of a line from [from] to [to] tonight, and the first of the next service day
  Future<RideSpan> lineRideSpan(String lineId, {required String from, required String to}) =>
      _get('/api/v2/lines/${Uri.encodeComponent(lineId)}/rides/span', RideSpan.fromJson, {'from': from, 'to': to});

  /// Vehicles of a line, estimated from real time (empty without real time)
  Future<List<Vehicle>> lineVehicles(String lineId) =>
      _getList('/api/v2/lines/${Uri.encodeComponent(lineId)}/vehicles', Vehicle.fromJson);

  /// A journey of a line, whole: by [vehicle] (an id of [lineVehicles]), else a departure from [stop] by its
  /// [trainNumber], else by its scheduled time there ([aimed]); null when the real time doesn't have it
  Future<VehicleRun?> lineRun(String lineId, {String? vehicle, String? stop, String? trainNumber, DateTime? aimed}) async {
    try {
      return await _get('/api/v2/lines/${Uri.encodeComponent(lineId)}/run', VehicleRun.fromJson, {
        'vehicle': ?vehicle,
        'stop': ?stop,
        'trainNumber': ?trainNumber,
        'aimed': ?aimed?.toUtc().toIso8601String(),
      });
    } on ApiException catch (e) {
      if (e.isNotFound) {
        return null;
      }
      rethrow;
    }
  }

  Future<List<Disruption>> lineDisruptions(String lineId) =>
      _getList('/api/v2/lines/${Uri.encodeComponent(lineId)}/disruptions', Disruption.fromJson);

  Future<List<Disruption>> stopDisruptions(String stopAreaId) =>
      _getList('/api/v2/stops/${Uri.encodeComponent(stopAreaId)}/disruptions', Disruption.fromJson);

  /// Stop areas the line doesn't serve now (station closed, stops not served)
  Future<List<String>> lineClosedStops(String lineId) => _getStrings('/api/v2/lines/${Uri.encodeComponent(lineId)}/closed-stops');

  /// Lines that don't stop at the stop area now
  Future<List<String>> stopClosedLines(String stopAreaId) =>
      _getStrings('/api/v2/stops/${Uri.encodeComponent(stopAreaId)}/closed-lines');

  /// Metro, RER, Transilien and tram lines, and every other disrupted line
  Future<List<LineTraffic>> traffic() => _getList('/api/v2/traffic', LineTraffic.fromJson);

  /// [from] / [to]: `lat,lon` or a stop area id. [modes]: allowed modes, all when empty.
  Future<JourneyPlan> journeys({
    required String from,
    required String to,
    DateTime? datetime,
    bool arriveBy = false,
    Set<TransportMode> modes = const {},
    bool wheelchair = false,
    String walkingSpeed = 'NORMAL',
    bool bikeShare = false,
  }) =>
      _get(_journeys, JourneyPlan.fromJson, {
        'from': from,
        'to': to,
        if (datetime != null) 'datetime': datetime.toUtc().toIso8601String(),
        'arriveBy': arriveBy,
        if (modes.isNotEmpty) 'modes': modes.map((mode) => mode.apiName).join(','),
        'wheelchair': wheelchair,
        'walkingSpeed': walkingSpeed,
        if (bikeShare) 'bikeShare': true,
      });

  /// The walking path alone from [from] to [to] (`lat,lon` or a stop area id), leaving now, as a journey of one walk:
  /// GO's walk again for a user off it; null when there is none
  Future<JourneyOption?> walk({required String from, required String to, String walkingSpeed = 'NORMAL'}) async {
    try {
      return await _get('/api/v2/journeys/walk', JourneyOption.fromJson, {'from': from, 'to': to, 'walkingSpeed': walkingSpeed});
    } on ApiException catch (e) {
      if (e.isNotFound) {
        return null;
      }
      rethrow;
    }
  }

  /// Scheduled departures of [lineId] from [stopAreaId] over the service day [date] (the one running now when null), up
  /// to the last one of the night, as [stopServiceHours]
  Future<Timetable> timetable(String stopAreaId, String lineId, {DateTime? date}) =>
      _get('/api/v2/stops/${Uri.encodeComponent(stopAreaId)}/timetable', Timetable.fromJson, {
        'lineId': lineId,
        if (date != null)
          'date': '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}',
        'serviceDay': true,
      });

  /// First and last departures of the lines of [stopAreaId] over the service day [date] (the one running now when null),
  /// and their frequency
  Future<StopServiceHours> stopServiceHours(String stopAreaId, {DateTime? date}) =>
      _get('/api/v2/stops/${Uri.encodeComponent(stopAreaId)}/service-hours', StopServiceHours.fromJson, {
        if (date != null)
          'date': '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}',
      });

  /// First and last departures of each direction of [lineId] over the service day running now, and its frequency
  Future<LineServiceHours> lineServiceHours(String lineId) =>
      _get('/api/v2/lines/${Uri.encodeComponent(lineId)}/service-hours', LineServiceHours.fromJson);

  /// Vélib stations around a position, closest first
  Future<List<BikeStation>> bikesNearby(double lat, double lon, {int radius = 500, int limit = 5}) =>
      _getList('/api/v2/bikes/nearby', BikeStation.fromJson, {'lat': lat, 'lon': lon, 'radius': radius, 'limit': limit});

  /// [lat], [lon]: where the user is (about 100 m is enough), to find what is close first
  Future<SearchResult> search(String query, {int limit = 10, double? lat, double? lon}) =>
      _get('/api/v2/search', SearchResult.fromJson, {
        'q': query,
        'limit': limit,
        if (lat != null && lon != null) ...{'lat': lat.toStringAsFixed(3), 'lon': lon.toStringAsFixed(3)},
      });

  /// The position named after its closest address, null when there is none
  Future<PlaceResult?> reverse(double lat, double lon) async {
    try {
      return await _get('/api/v2/places/reverse', PlaceResult.fromJson, {'lat': lat.toStringAsFixed(5), 'lon': lon.toStringAsFixed(5)});
    } on ApiException catch (e) {
      if (e.isNotFound) {
        return null;
      }
      rethrow;
    }
  }

  Future<List<Favorite>> favorites() => _getList('/api/v2/me/favorites', Favorite.fromJson);

  /// [body]: `kind` plus `label`/`lat`/`lon`/`stopAreaId` for places, `stopAreaId` for stops, `lineId` for lines
  /// The app's own counts (features, errors, timings: `Telemetry`), without any identifier
  Future<void> sendTelemetry(Map<String, dynamic> batch) async {
    try {
      await _dio.post<void>('/api/v2/telemetry', data: batch);
    } on DioException catch (e) {
      throw ApiException.fromDio(e);
    }
  }

  Future<Favorite> addFavorite(Map<String, dynamic> body) async {
    try {
      final response = await _dio.post<Map<String, dynamic>>('/api/v2/me/favorites', data: body);
      return Favorite.fromJson(response.data!);
    } on DioException catch (e) {
      throw ApiException.fromDio(e);
    }
  }

  /// Renames or moves the saved place [id] (home, work, place): [body] its `label`, `lat`, `lon` and `stopAreaId`; it
  /// keeps its id
  Future<Favorite> updateFavorite(int id, Map<String, dynamic> body) async {
    try {
      final response = await _dio.put<Map<String, dynamic>>('/api/v2/me/favorites/$id', data: body);
      return Favorite.fromJson(response.data!);
    } on DioException catch (e) {
      throw ApiException.fromDio(e);
    }
  }

  Future<void> deleteFavorite(int id) async {
    try {
      await _dio.delete<void>('/api/v2/me/favorites/$id');
    } on DioException catch (e) {
      throw ApiException.fromDio(e);
    }
  }

  Future<Account> account() => _get('/api/v2/me', Account.fromJson);

  /// Everything the server keeps about the account (GDPR), as indented JSON
  Future<String> exportAccount() async {
    try {
      final response = await _dio.get<Object>('/api/v2/me/export');
      return const JsonEncoder.withIndent('  ').convert(response.data);
    } on DioException catch (e) {
      throw ApiException.fromDio(e);
    }
  }

  /// Deletes the account for good, with its favorites and sessions
  Future<void> deleteAccount() async {
    try {
      await _dio.delete<void>('/api/v2/me');
    } on DioException catch (e) {
      throw ApiException.fromDio(e);
    }
  }

  /// Personal API tokens of the signed-in admin
  Future<List<ApiToken>> apiTokens() => _getList('/api/v2/me/api-tokens', ApiToken.fromJson);

  Future<NewApiToken> createApiToken(String name) async {
    try {
      final response = await _dio.post<Map<String, dynamic>>('/api/v2/me/api-tokens', data: {'name': name});
      return NewApiToken.fromJson(response.data!);
    } on DioException catch (e) {
      throw ApiException.fromDio(e);
    }
  }

  Future<void> deleteApiToken(int id) async {
    try {
      await _dio.delete<void>('/api/v2/me/api-tokens/$id');
    } on DioException catch (e) {
      throw ApiException.fromDio(e);
    }
  }

  Future<T> _get<T>(String path, T Function(Map<String, dynamic>) fromJson, [Map<String, dynamic>? query]) async {
    try {
      final response = await _dio.get<Map<String, dynamic>>(path, queryParameters: query, cancelToken: cancelToken);
      _freshness(response);
      return fromJson(response.data!);
    } on DioException catch (e) {
      throw _failure(e);
    }
  }

  /// A part of the map of the network: as kept from an earlier start of the app, at once, and asked again behind it
  /// ([onChanged] when it isn't the latest any more), else from the backend
  Future<List<T>> _getNetwork<T>(String path, T Function(Map<String, dynamic>) fromJson) async {
    final network = this.network;
    if (network == null) {
      return _getList(path, fromJson);
    }
    if (await network.read(path) case (:final etag, :final body)) {
      try {
        final kept = await _parseApart(body, fromJson);
        if (network.asked.add(path)) {
          unawaited(_askNetwork(network, path, etag: etag).then((changed) => changed == null ? null : onChanged?.call(), onError: (Object _) {
            // Without network: the next start asks
          }));
        }
        return kept;
      } catch (e) {
        debugPrint('$path kept but not read: $e');
      }
    }
    network.asked.add(path);
    try {
      return _parse((await _askNetwork(network, path))!, fromJson);
    } on DioException catch (e) {
      network.asked.remove(path);
      throw _failure(e);
    }
  }

  static List<T> _parse<T>(List<Object?> body, T Function(Map<String, dynamic>) fromJson) =>
      [for (final item in body) fromJson(item! as Map<String, dynamic>)];

  /// Off the screen's thread: the app is starting. (Static: what is sent there must hold nothing of the API.)
  static Future<List<T>> _parseApart<T>(List<Object?> body, T Function(Map<String, dynamic>) fromJson) =>
      compute((body) => _parse(body, fromJson), body);

  /// The backend's latest [path], kept; null when it still is the one of [etag] (304, without a body). Not given up with
  /// the provider: it is for the next start too.
  Future<List<Object?>?> _askNetwork(NetworkAnswers network, String path, {String? etag}) async {
    final response = await _dio.get<Object?>(
      path,
      options: Options(
        headers: {'If-None-Match': ?etag},
        extra: {OfflineCacheInterceptor.keptApart: true},
        validateStatus: (status) => status == 200 || status == 304 && etag != null,
      ),
    );
    final body = response.data;
    if (response.statusCode == 304 || body is! List<Object?>) {
      return null;
    }
    if (response.headers.value('etag') case final latest?) {
      await network.save(path, latest, body);
    }
    return body;
  }

  Future<List<String>> _getStrings(String path) async {
    try {
      final response = await _dio.get<List<dynamic>>(path, cancelToken: cancelToken);
      _freshness(response);
      return response.data!.cast<String>();
    } on DioException catch (e) {
      throw _failure(e);
    }
  }

  Future<List<T>> _getList<T>(String path, T Function(Map<String, dynamic>) fromJson, [Map<String, dynamic>? query]) async {
    try {
      final response = await _dio.get<List<dynamic>>(path, queryParameters: query, cancelToken: cancelToken);
      _freshness(response);
      return response.data!.map((item) => fromJson(item as Map<String, dynamic>)).toList();
    } on DioException catch (e) {
      throw _failure(e);
    }
  }
}
