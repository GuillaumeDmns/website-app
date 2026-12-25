import 'package:website_app/core/api/models.dart';
import 'package:website_app/core/utils/paris_time.dart';

import 'fake_backend.dart';
import 'samples.dart';

/// A [FakeBackend] answering the app's usual requests around Châtelet, times relative to now (like the backend's
/// integration tests: Châtelet, Gare de Lyon, Nation; métro 1, RER A, bus 38)
FakeBackend standardBackend() {
  final backend = FakeBackend();
  backend.get('/api/health', {'status': 'UP', 'version': '0.6.0'});
  DateTime inMinutes(int minutes) => DateTime.now().toUtc().add(Duration(minutes: minutes));

  StopDepartures chateletDepartures() => StopDepartures(
        stop: chatelet.copyWith(distance: 40),
        realtimeAvailable: true,
        lines: [
          LineDepartures(line: metro1, destination: 'Nation', departures: [
            departure(inMinutes(3), aimed: inMinutes(2)),
            departure(inMinutes(9)),
          ]),
          LineDepartures(line: rerA, destination: 'Fontenay-sous-Bois', departures: [
            departure(inMinutes(5), mission: 'UPAC', trainNumber: '154101').copyWith(platform: 'A'),
          ]),
          LineDepartures(line: bus38, destination: 'Gare de Lyon', departures: [
            departure(inMinutes(12), realtime: false),
          ]),
        ],
      );

  backend.post('/api/auth/guest', {'jwt': 'guest-token', 'expiresIn': 2592000});
  backend.post('/api/auth/google', {'jwt': 'google-access-token', 'refreshToken': 'google-refresh-token', 'expiresIn': 3600});
  backend.post('/api/token/refresh', {'jwt': 'access-token', 'refreshToken': 'next-refresh-token', 'expiresIn': 3600});

  backend.on('GET', '/api/v2/nearby/departures', (_) => FakeResponse([chateletDepartures().toJson()]));
  backend.on('GET', '/api/v2/stops', (_) => FakeResponse([chatelet.toJson(), gareDeLyon.toJson()]));
  // The network's stations, with their guided lines only
  backend.get('/api/v2/stations', [
    chatelet.copyWith(lines: [metro1, rerA]).toJson(),
    gareDeLyon.toJson(),
    nation.toJson(),
  ]);
  // The network under the home map's stops: métro 1 and RER A from Châtelet, bus 38 close up
  backend.get('/api/v2/line-paths', [
    const LinePaths(line: metro1, paths: [[[2.347, 48.8584], [2.373, 48.8443], [2.3959, 48.8484]]]).toJson(),
    const LinePaths(line: rerA, paths: [[[2.347, 48.8584], [2.373, 48.8443]], [[2.373, 48.8443], [2.4334, 48.8474]]]).toJson(),
  ]);
  backend.get('/api/v2/line-paths/bus', [
    const LinePaths(line: bus38, paths: [[[2.347, 48.8584], [2.36, 48.85]]]).toJson(),
  ]);
  backend.on('GET', '/api/v2/stops/IDFM:70001/departures', (_) => FakeResponse(chateletDepartures().toJson()));
  backend.get('/api/v2/stops/IDFM:70001', const StopAreaDetail(
    id: 'IDFM:70001',
    name: 'Châtelet',
    lat: 48.8584,
    lon: 2.3470,
    lines: [metro1, rerA, bus38],
    quays: [
      Quay(id: 'IDFM:1001', name: 'Châtelet', lat: 48.8585, lon: 2.3471, lineIds: ['C01371']),
      Quay(id: 'IDFM:1002', name: 'Châtelet', lat: 48.8585, lon: 2.3471, platformCode: 'A', lineIds: ['C01742']),
    ],
    connections: [Connection(id: 'IDFM:70007', name: 'Les Halles', minTransferSeconds: 240)],
  ).toJson());
  backend.get('/api/v2/stops/IDFM:70001/disruptions', [elevatorOutage.toJson()]);
  backend.get('/api/v2/lines/C01371', LineDetail(line: metro1, directions: [
    LineDirection(directionId: 0, branches: [
      LineBranch(headsign: 'Nation', tripCount: 120, stops: [
        for (final stop in [chatelet, gareDeLyon, nation]) StopRef(id: stop.id, name: stop.name, lat: stop.lat, lon: stop.lon),
      ]),
    ]),
    LineDirection(directionId: 1, branches: [
      LineBranch(headsign: 'Châtelet', tripCount: 120, stops: [
        for (final stop in [nation, gareDeLyon, chatelet]) StopRef(id: stop.id, name: stop.name, lat: stop.lat, lon: stop.lon),
      ]),
    ]),
  ]).toJson());
  backend.get('/api/v2/lines/C01371/vehicles', []);
  backend.get('/api/v2/lines/C01371/disruptions', [metroStopped.toJson()]);
  // Today's service: from 3 hours ago, the last departure in 40 min (towards Nation), every 4 to 6 min meanwhile
  ServiceDirection serviceTowards(String name, {StopRef? at, int? direction, int lastIn = 40}) => ServiceDirection(
        name: name,
        direction: direction,
        at: at,
        first: inMinutes(-180),
        last: inMinutes(lastIn),
        frequencies: [
          Frequency(period: ServicePeriod.daytime, start: inMinutes(-180), end: inMinutes(lastIn), departures: 40, minMinutes: 4, maxMinutes: 6),
        ],
      );
  backend.get('/api/v2/stops/IDFM:70001/service-hours', StopServiceHours(stop: chatelet, date: serviceDayAt(DateTime.now()), lines: [
    LineServiceHours(line: metro1, date: serviceDayAt(DateTime.now()), directions: [serviceTowards('Nation')]),
    LineServiceHours(line: rerA, date: serviceDayAt(DateTime.now()), directions: [serviceTowards('Fontenay-sous-Bois', lastIn: 300)]),
  ]).toJson());
  backend.get('/api/v2/lines/C01371/service-hours', LineServiceHours(line: metro1, date: serviceDayAt(DateTime.now()), directions: [
    serviceTowards('Nation', direction: 0, at: StopRef(id: chatelet.id, name: chatelet.name, lat: chatelet.lat, lon: chatelet.lon)),
    serviceTowards('Châtelet', direction: 1, lastIn: 300),
  ]).toJson());
  // Nothing required, nothing switched off, no message
  backend.get('/api/v2/app-config', const RemoteConfig().toJson());
  backend.get('/api/v2/traffic', [
    LineTraffic(line: metro1, severity: DisruptionSeverity.blocking, titles: [metroStopped.title!]).toJson(),
    // A station in works, nothing else
    const LineTraffic(line: rerA, works: true).toJson(),
    const LineTraffic(line: bus38, severity: DisruptionSeverity.disrupted, titles: ['Bus 38 : manifestation']).toJson(),
  ]);
  backend.on('GET', '/api/v2/search', (request) => FakeResponse(SearchResult(
        lines: '${request.queryParameters['q']}'.toLowerCase() == '1' ? [metro1] : [],
        places: [
          PlaceResult(type: PlaceType.stopArea, id: chatelet.id, name: 'Châtelet (Paris)', lat: chatelet.lat, lon: chatelet.lon, lines: chatelet.lines),
          const PlaceResult(type: PlaceType.address, id: '2.3418;48.8598', name: '10 Rue de Rivoli (Paris)', lat: 48.8598, lon: 2.3418),
          const PlaceResult(
            type: PlaceType.poi,
            id: 'osm:N4001',
            name: 'Pharmacie des Halles (Paris 1er)',
            lat: 48.8597,
            lon: 2.3470,
            address: 'Boulevard de Sébastopol',
            category: 'pharmacy',
          ),
        ],
      ).toJson()));
  backend.on('GET', '/api/v2/journeys', (_) {
    final start = inMinutes(2);
    final metro = transit(start.add(const Duration(minutes: 5)), 480, to: gareDeLyon);
    return FakeResponse(JourneyPlan(journeys: [
      journey([walk(start, 300), metro]).copyWith(type: 'best', fare: 215),
      journey([walk(start, 240), transit(start.add(const Duration(minutes: 4)), 600, line: rerA, to: gareDeLyon)]).copyWith(type: 'rapid'),
    ]).toJson());
  });
  // "Bus 38 : arrêt Châtelet non desservi", like the backend's tests
  backend.on('GET', '/api/v2/lines/*/closed-stops',
      (request) => FakeResponse(Uri.decodeFull(request.uri.path).contains('C02000') ? ['IDFM:70001'] : <String>[]));
  backend.on('GET', '/api/v2/stops/*/closed-lines',
      (request) => FakeResponse(Uri.decodeFull(request.uri.path).contains('IDFM:70001') ? ['C02000'] : <String>[]));
  // No departure measured leaving a stop (the backend's network snapshot)
  backend.get('/api/v2/lines/*/departed', const []);
  backend.on('GET', '/api/v2/lines/*/rides', (_) => FakeResponse([
        for (final minutes in [7, 12, 17]) ride(inMinutes(minutes)).toJson(),
      ]));
  // The last ride tonight in 40 min, the first tomorrow morning
  backend.on('GET', '/api/v2/lines/*/rides/span', (_) => FakeResponse(RideSpan(
        first: ScheduledRide(departure: inMinutes(-600), arrival: inMinutes(-592)),
        last: ScheduledRide(departure: inMinutes(40), arrival: inMinutes(48)),
        next: ScheduledRide(departure: inMinutes(400), arrival: inMinutes(408)),
      ).toJson()));
  backend.get('/api/v2/bikes/nearby', [
    const BikeStation(id: '1', name: 'Châtelet - Rivoli', lat: 48.8590, lon: 2.3480, capacity: 30, mechanical: 5, electric: 3, docks: 10, distance: 99)
        .toJson(),
  ]);
  backend.get('/api/v2/bikes/stations', []);
  backend.get('/api/v2/me/favorites', []);
  backend.get('/api/v2/me', const Account(email: 'ada@example.com', firstName: 'Ada', role: 'ROLE_USER', google: true).toJson());
  return backend;
}

const metroStopped = Disruption(
  id: 'metro-1-stopped',
  severity: DisruptionSeverity.blocking,
  category: DisruptionCategory.traffic,
  title: 'Métro 1 : trafic interrompu',
  message: 'Trafic interrompu entre Châtelet et Nation.',
  active: true,
  lineIds: ['C01371'],
  sections: [DisruptionSection(lineId: 'C01371', fromId: 'IDFM:70001', fromName: 'Châtelet', toId: 'IDFM:70003', toName: 'Nation')],
);

const elevatorOutage = Disruption(
  id: 'chatelet-elevator',
  severity: DisruptionSeverity.info,
  category: DisruptionCategory.elevator,
  title: 'Ascenseur hors service : Ligne M1 direction Nation',
  message: 'Niveau 0 : sortie 2, rue de Rivoli',
  active: true,
);
