import '../core/api/models.dart';
import '../core/config.dart';
import '../features/journey/journey_request.dart';

/// Route paths. Real URLs on the web: `/stops/IDFM:71264`, `/lines/C01371`.
abstract final class Routes {
  static const splash = '/splash';
  static const login = '/login';
  static const home = '/';
  static const search = '/search';
  static const aroundPath = '/around';
  static const journeyPath = '/journey';
  static const journeyDetail = '/journey/detail';
  static const traffic = '/traffic';
  static const go = '/go';
  static const welcome = '/welcome';
  static const about = '/about';
  static const settings = '/settings';
  static const privacy = '/privacy';
  static const account = '/account';
  static const favorites = '/favorites';
  static const homeEdit = '/home-blocks';

  /// The legal notice and the account deletion's steps as plain web pages (`web/legal/`, written by
  /// `tool/legal_pages.dart`): the addresses given to the Play Store, readable without JavaScript. The Android app,
  /// which opens app.guillaumedamiens.com's links, shows its own page for them.
  static const legalPrivacyPage = '/legal/privacy.html';
  static const legalAccountDeletionPage = '/legal/delete-account.html';

  /// Sign-in page, back to [from] (a location of the app) once signed in
  static String signIn(String from) => Uri(path: login, queryParameters: {'from': from}).toString();

  /// The journey search of [request]; [save]: opened to choose a daily trip ("Enregistrer le trajet", "Ajouter un
  /// trajet"), each option offering "Choisir ce trajet"
  static String journey(JourneyRequest request, {bool save = false}) =>
      Uri(path: journeyPath, queryParameters: {...request.toQuery(), if (save) 'save': '1'}).toString();

  /// Detail of [option], found again from the search when the page is reloaded or opened from a link: the search,
  /// the departure time and the lines taken
  static String journeyDetailOf(JourneyRequest request, JourneyOption option) => Uri(
        path: journeyDetail,
        queryParameters: {
          ...request.toQuery(),
          'dep': option.departure.toUtc().toIso8601String(),
          'lines': option.rides.map((ride) => ride.line?.id ?? '').join(','),
        },
      ).toString();

  /// Link to [location] (a path of the app) on the web app
  static String webLink(String location) => '${AppConfig.webAppUrl}$location';

  /// Search used to choose a journey start or end; pops a `JourneyPlace`
  static String pickPlace(String title, {bool allowCurrentLocation = true}) => Uri(
        path: search,
        queryParameters: {'pick': title, if (!allowCurrentLocation) 'here': '0'},
      ).toString();

  static String stop(String stopAreaId) => '/stops/${Uri.encodeComponent(stopAreaId)}';

  /// Scheduled timetable of a stop area: [lineId] (the first line of the stop when null) on [date] (today when null),
  /// opened [towards] a direction of the line, one of its destinations or several (`A / B`): its first one when null
  static String timetable(String stopAreaId, {String? lineId, DateTime? date, String? towards}) => Uri(
        path: '/stops/${Uri.encodeComponent(stopAreaId)}/timetable',
        queryParameters: {
          'line': ?lineId,
          if (date != null)
            'date': '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}',
          'to': ?towards,
        },
      ).toString();

  /// Choosing what Android's home screen widget [widgetId] shows; [configure]: Android's setup of a widget being placed
  static String widgetSetup(int widgetId, {bool configure = false}) =>
      Uri(path: '/widget/$widgetId', queryParameters: configure ? {'configure': '1'} : null).toString();

  /// A line's page, opened with where the user comes from: [at] the stop they left (its timetable there), [direction]
  /// the GTFS direction it opens filtered on, else [towards] a destination of it; [vehicle] the vehicle whose sheet is
  /// open, or [follow]ed on the map. The line page keeps the last two in its address while they are open, so that going
  /// back to it opens them again.
  static String line(String lineId, {String? at, int? direction, String? towards, String? vehicle, bool follow = false}) {
    final query = {
      'at': ?at,
      if (direction != null) 'dir': '$direction',
      'to': ?towards,
      'vehicle': ?vehicle,
      if (follow && vehicle != null) 'follow': '1',
    };
    return Uri(path: '/lines/${Uri.encodeComponent(lineId)}', queryParameters: query.isEmpty ? null : query).toString();
  }

  /// A vehicle's page ([VehicleScreen]): a vehicle of the line ([vehicle], its id), else the departure from [at] by its
  /// [trainNumber], else by its scheduled time there ([aimed]); [at] the stop the user comes from, [towards] the
  /// departure's destination until its journey is found; [follow]ed on the map. The page keeps [follow] in its address
  /// while it is, so that going back to it follows again. [aboard]: the user said they are in it ("Je suis à bord"), and
  /// may be told when to get off.
  static String vehicle(
    String lineId, {
    String? vehicle,
    String? at,
    String? trainNumber,
    DateTime? aimed,
    String? towards,
    bool follow = false,
    bool aboard = false,
  }) {
    final query = {
      'vehicle': ?vehicle,
      'at': ?at,
      'train': ?trainNumber,
      if (aimed != null) 'aimed': aimed.toUtc().toIso8601String(),
      'to': ?towards,
      if (follow) 'follow': '1',
      if (aboard) 'aboard': '1',
    };
    return Uri(path: '$vehiclesPath/${Uri.encodeComponent(lineId)}', queryParameters: query.isEmpty ? null : query).toString();
  }

  static const vehiclesPath = '/vehicles';

  /// "Je suis à bord" ([OnBoardScreen]): which vehicle the user is in, without a journey
  static const onBoard = '/on-board';

  /// A Vélib station's page; its place and name in the address, so that it opens from a link (its live counts asked
  /// around that place)
  static String bikeStation(BikeStation station) => Uri(
        path: '$bikesPath/${Uri.encodeComponent(station.id)}',
        queryParameters: {'lat': '${station.lat}', 'lon': '${station.lon}', 'name': station.name},
      ).toString();

  static const bikesPath = '/bikes';

  /// A place's page: a point of the map (its long press), to about 1 m (the same point gives the same address), or a
  /// place found by the search, with its [name] and what the search said of it ([address], [category])
  static String place(double lat, double lon, {String? name, String? address, String? category}) => Uri(
        path: placePath,
        queryParameters: {
          'lat': lat.toStringAsFixed(5),
          'lon': lon.toStringAsFixed(5),
          'name': ?name,
          'address': ?address,
          'category': ?category,
        },
      ).toString();

  static const placePath = '/place';

  static String around(double lat, double lon, String name) =>
      Uri(path: aroundPath, queryParameters: {'lat': '$lat', 'lon': '$lon', 'name': name}).toString();
}
