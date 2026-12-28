import 'package:flutter/foundation.dart';
import 'package:home_widget/home_widget.dart';

import '../../app/routes.dart';
import '../../core/api/api_exception.dart';
import '../../core/api/mobility_api.dart';
import '../../core/api/models.dart';
import '../../core/utils/time_format.dart';
import '../../l10n/l10n.dart';
import '../journey/journey_request.dart';
import '../lines/line_screen.dart' show plainName;

/// Android's home screen widgets (`NextDepartures.kt`): each one shows the next departures of the stop its user chose
/// for it (`WidgetSetupScreen`), all its lines or the ones kept. What a widget reads is kept per widget id, as strings,
/// by home_widget: `w<id>_stop_id`, `w<id>_stop_name`, `w<id>_filter` (the ids of the lines kept, one per line of text;
/// none: every line), `w<id>_directions` (a line's direction kept, [WidgetDirection.encode], one per line of text; none:
/// both ways), `w<id>_rows` ([androidWidgetRows]), `w<id>_message` (shown without rows), `w<id>_stale` (shown
/// once its rows have all left, the data too old: when they date from, the message refreshing them on a tap),
/// `w<id>_gone` (`once` then `yes`: its stop unknown to the server, [_goneContent]) and
/// `w<id>_updated` (when, as shown in its header) with `w<id>_updated_at` (the same in ms since the epoch: the widget says
/// older data as such, "Données de 18:12", without the real-time color). The widget draws itself again as its departures leave, and says
/// how long until them within the hour when it can be drawn every minute (`NextDepartures.kt`); it is fetched again
/// every 15 min while the screen is on (`WidgetRefreshWorker.kt`) and when the app's home page shows.
const _qualifiedName = 'com.guillaumedamiens.app.NextDepartures';

/// Rows written at most (the widget shows the ones its height has room for) and departures per row (the widget drops
/// the ones that left since)
const androidWidgetMaxRows = 8;
const _timesPerRow = 5;

String _key(int widgetId, String name) => 'w${widgetId}_$name';

/// What the user chose for a widget
@immutable
class WidgetChoice {
  const WidgetChoice({required this.stopId, required this.stopName, this.lines, this.directions = const {}, this.gone = false});

  final String stopId;
  final String stopName;

  /// The ids of the lines shown (a big station has dozens of destinations: choosing among them was a long list); null:
  /// all of them
  final Set<String>? lines;

  /// Per line id, the one direction shown (audit W1: Bécon's five destinations of the L); a line without one: both ways
  final Map<String, WidgetDirection> directions;

  /// Its stop no longer exists ([_goneContent])
  final bool gone;
}

/// A line's direction a widget keeps: its id in the line's detail and the names of the stops it goes to from the
/// widget's stop, which a departure's destination is one of (its terminus, or a stop where a short train ends)
@immutable
class WidgetDirection {
  const WidgetDirection({required this.id, required this.towards});

  final int id;
  final List<String> towards;

  /// Whether a departure to [destination] goes this way: named after one of its stops, the one starting with the
  /// other's words ("La Défense (voie Perronet Nord)")
  bool goesTo(String destination) {
    final plain = plainName(destination);
    return plain.isNotEmpty &&
        towards.map(plainName).any((name) => name.isNotEmpty && (name == plain || plain.startsWith('$name ') || name.startsWith('$plain ')));
  }

  /// `C01740|1|Clichy - Levallois;Paris Saint-Lazare`
  String encode(String lineId) => '$lineId|$id|${towards.map((name) => name.replaceAll(RegExp(r'[|;\n]'), ' ')).join(';')}';

  static MapEntry<String, WidgetDirection>? decode(String text) {
    final parts = text.split('|');
    final id = parts.length == 3 ? int.tryParse(parts[1]) : null;
    return id == null ? null : MapEntry(parts[0], WidgetDirection(id: id, towards: parts[2].split(';')));
  }
}

/// What a widget shows of a stop's departures: those of [lines] (null: all of them) in the [directions] kept, without
/// the cancelled ones, the soonest first
List<({LineDepartures line, List<Departure> upcoming})> widgetDepartures(StopDepartures departures,
        {Set<String>? lines, Map<String, WidgetDirection> directions = const {}}) =>
    [
      for (final line in departures.lines)
        if ((lines == null || lines.contains(line.line.id)) && (directions[line.line.id]?.goesTo(line.destination) ?? true))
          if (line.departures.where((departure) => !departure.cancelled).toList() case final upcoming when upcoming.isNotEmpty)
            (line: line, upcoming: upcoming),
    ]..sort((a, b) => a.upcoming.first.time.compareTo(b.upcoming.first.time));

/// The widget's rows: one per line and direction (of [lines] when given), the soonest first, at most
/// [androidWidgetMaxRows], one per line of text, each `line|background|text color|mode|destination|times`, `times`
/// being the next departures as `seconds since the epoch:state` joined by commas (`state`: `l` real time, `d` late,
/// `s` scheduled). The widget makes the time left or the clock time out of them when it is drawn.
@visibleForTesting
String androidWidgetRows(StopDepartures departures, {Set<String>? lines, Map<String, WidgetDirection> directions = const {}}) {
  String field(String? value) => (value ?? '').replaceAll('|', '/').replaceAll('\n', ' ');
  return widgetDepartures(departures, lines: lines, directions: directions).take(androidWidgetMaxRows).map((group) {
    return [
      field(group.line.line.name),
      field(group.line.line.color),
      field(group.line.line.textColor),
      widgetBadge(group.line.line),
      field(group.line.destination),
      [
        for (final departure in group.upcoming.take(_timesPerRow))
          '${departure.time.millisecondsSinceEpoch ~/ 1000}:${departure.late ? 'd' : (departure.realtime ? 'l' : 's')}',
      ].join(','),
    ].join('|');
  }).map((row) => '$row\n').join();
}

/// The ids of the widgets on the home screen
Future<List<int>> _widgetIds() async => [
      for (final widget in await HomeWidget.getInstalledWidgets())
        if (widget.androidClassName == _qualifiedName) ?widget.androidWidgetId,
    ];

Future<void> _save(int widgetId, Map<String, String?> data) => Future.wait([
      for (final entry in data.entries) HomeWidget.saveWidgetData<String>(_key(widgetId, entry.key), entry.value),
    ]);

/// The departures were just fetched: the widget doesn't ask for them again as the screen comes on (`NextDepartures.kt`)
Future<void> _fetched(DateTime now) =>
    HomeWidget.saveWidgetData<String>('widgets_fetched_at', '${now.millisecondsSinceEpoch}');

/// The badge the Android widgets draw [line] with (`WidgetLayout.setBadge`): its mode's, else the one of the buses
/// replacing a train, which share its name and color
String widgetBadge(LineSummary line) => line.replacement ? replacementBadge : line.mode.name;

const replacementBadge = 'replacement';

/// Draws the widgets again, a refresh their user asked for being answered (`widgets_tapped_at`: "Actualisation…")
Future<void> _redraw() async {
  await HomeWidget.saveWidgetData<String>('widgets_tapped_at', null);
  await HomeWidget.updateWidget(qualifiedAndroidName: _qualifiedName);
}

Future<WidgetChoice?> readWidgetChoice(int widgetId) async {
  final stopId = await HomeWidget.getWidgetData<String>(_key(widgetId, 'stop_id'));
  if (stopId == null) {
    return null;
  }
  final filter = await HomeWidget.getWidgetData<String>(_key(widgetId, 'filter'));
  final directions = await HomeWidget.getWidgetData<String>(_key(widgetId, 'directions'));
  return WidgetChoice(
    stopId: stopId,
    stopName: await HomeWidget.getWidgetData<String>(_key(widgetId, 'stop_name')) ?? '',
    lines: filter == null || filter.isEmpty ? null : filter.split('\n').toSet(),
    directions: Map.fromEntries((directions ?? '').split('\n').map(WidgetDirection.decode).nonNulls),
    gone: await HomeWidget.getWidgetData<String>(_key(widgetId, 'gone')) == 'yes',
  );
}

/// Keeps [choice] for the widget and shows [departures] (the stop's, just fetched; [keptAt], when they date from if
/// they were kept for offline) on it
Future<void> saveWidgetChoice(int widgetId, WidgetChoice choice, StopDepartures departures, {DateTime? keptAt}) async {
  try {
    await _save(widgetId, {
      'stop_id': choice.stopId,
      'stop_name': choice.stopName,
      'filter': choice.lines?.join('\n'),
      'directions': choice.directions.isEmpty
          ? null
          : choice.directions.entries.map((entry) => entry.value.encode(entry.key)).join('\n'),
      ...widgetContent(departures, keptAt ?? DateTime.now(), lines: choice.lines, directions: choice.directions),
    });
    if (keptAt == null) {
      await _fetched(DateTime.now());
    }
    await _redraw();
  } catch (e) {
    debugPrint('Home widget choice failed: $e');
  }
}

/// What a widget shows of [departures]: its rows, else why there is none, and when they were fetched
@visibleForTesting
Map<String, String?> widgetContent(StopDepartures departures, DateTime now,
    {Set<String>? lines, Map<String, WidgetDirection> directions = const {}}) {
  final rows = androidWidgetRows(departures, lines: lines, directions: directions);
  return {
    'rows': rows.isEmpty ? null : rows,
    'message': rows.isEmpty ? currentL10n.widgetNoDeparture : null,
    // Its departures all left and nothing newer came (the phone asleep, the refresh held back by the system): not
    // "Aucun départ prochainement", which it said 11 hours later
    'stale': rows.isEmpty ? null : currentL10n.widgetStale(formatClock(now)),
    'updated': formatClock(now),
    'updated_at': '${now.millisecondsSinceEpoch}',
    // Its departures still to come, but fetched long ago: said as such in its header
    'old': currentL10n.dataFrom(formatClock(now)),
    // The stop answers (again)
    'gone': null,
  };
}

/// What a widget shows once the server said it doesn't know its stop: the first time, that it failed (an import of the
/// GTFS may be under way), then that the stop no longer exists, a tap choosing another one (`NextDepartures.kt`). The
/// stop chosen is kept: its departures come back with it.
Future<Map<String, String?>> _goneContent(int widgetId, String failed) async {
  if (await HomeWidget.getWidgetData<String>(_key(widgetId, 'gone')) == null) {
    return {'gone': 'once', 'updated': failed};
  }
  return {
    'gone': 'yes',
    'message': currentL10n.widgetStopGone,
    for (final key in ['rows', 'stale', 'updated', 'updated_at', 'old']) key: null,
  };
}

/// Fetches the departures of every widget's stop (one request per stop) and draws the widgets again. A stop that
/// can't be fetched keeps its departures, its widgets saying so.
Future<void> refreshAndroidWidgets(MobilityApi api) async {
  try {
    final choices = {
      for (final id in await _widgetIds())
        id: ?await readWidgetChoice(id),
    };
    if (choices.isEmpty) {
      return;
    }
    final fetched = <String, StopDepartures?>{};
    final gone = <String>{};
    for (final stopId in {for (final choice in choices.values) choice.stopId}) {
      try {
        fetched[stopId] = await api.stopDepartures(stopId, limit: _timesPerRow);
      } catch (e) {
        debugPrint('Home widget refresh of $stopId failed: $e');
        fetched[stopId] = null;
        if (e is ApiException && e.isNotFound) {
          gone.add(stopId);
        }
      }
    }
    final now = DateTime.now();
    final failed = currentL10n.widgetFailedAt(formatClock(now));
    for (final id in choices.keys) {
      // As chosen now: the fetch lasts, and the widget may have been given another stop meanwhile (whose departures came
      // with it), other lines, or been taken away
      final choice = await readWidgetChoice(id);
      if (choice == null || !fetched.containsKey(choice.stopId)) {
        continue;
      }
      await _save(id, switch (fetched[choice.stopId]) {
        final departures? => widgetContent(departures, now, lines: choice.lines, directions: choice.directions),
        null when gone.contains(choice.stopId) => await _goneContent(id, failed),
        null => {'updated': failed},
      });
    }
    // A stop no longer known is an answer too: not asked again each time the screen comes on
    if (gone.isNotEmpty || fetched.values.any((departures) => departures != null)) {
      await _fetched(now);
    }
    await _redraw();
  } catch (e) {
    debugPrint('Home widget refresh failed: $e');
  }
}

/// Nothing could be fetched: the widgets say so, with the departures they had
Future<void> failAndroidWidgets() async {
  try {
    final failed = currentL10n.widgetFailedAt(formatClock(DateTime.now()));
    for (final id in await _widgetIds()) {
      if (await readWidgetChoice(id) != null) {
        await _save(id, {'updated': failed});
      }
    }
    await _redraw();
  } catch (e) {
    debugPrint('Home widget update failed: $e');
  }
}

/// What the app opens when the system starts it with [uri], as a location of the app; null for anything else:
/// - a home screen widget (`guillaumedamiens://stop?id=IDFM:71264`: its stop; `guillaumedamiens://widget?id=12`:
///   choosing its stop; the "Mes lignes" widget: `guillaumedamiens://line?id=C01371`, its line, and
///   `guillaumedamiens://traffic`, the traffic page);
/// - a place another app hands over (`geo:48.8606,2.3376?q=Louvre`, an address of the calendar or the contacts, "open
///   with" of a maps app): the journeys to it from here, or the search of its text when it has no position.
String? widgetLaunchLocation(Uri? uri) {
  if (uri == null) {
    return null;
  }
  if (uri.scheme == 'geo') {
    return _geoLocation(uri);
  }
  final id = uri.queryParameters['id'];
  return switch (uri.host) {
    'stop' when id != null && id.isNotEmpty => '/stops/${Uri.encodeComponent(id)}',
    'widget' when id != null && int.tryParse(id) != null => '/widget/$id',
    'line' when id != null && id.isNotEmpty => Routes.line(id),
    'traffic' => Routes.traffic,
    _ => null,
  };
}

/// Marks a link of the app opened from the launcher (a shortcut): see [launchLink]
const launchParameter = 'launch';

/// The link a launcher shortcut opens for [location], a location of the app (`/traffic`, `/journey?…`):
/// `guillaumedamiens://app/traffic?launch=1`. Android gives Flutter's router the path and the query of the link an
/// activity is started with, not its scheme nor its host: the location itself then, marked so that the router opens it
/// over the home page ([withoutLaunch]).
String launchLink(String location) =>
    Uri.parse(launchLocation(location)).replace(scheme: 'guillaumedamiens', host: 'app').toString();

/// [location] marked as asked for from outside the app: the router opens it over the home page, once the session is
/// known
String launchLocation(String location) {
  final uri = Uri.parse(location);
  return Uri(path: uri.path, queryParameters: {...uri.queryParameters, launchParameter: '1'}).toString();
}

/// The location of the app a [launchLink] stands for, as the router gets it
String withoutLaunch(Uri uri) {
  final query = {...uri.queryParameters}..remove(launchParameter);
  return Uri(path: uri.path.isEmpty ? '/' : uri.path, queryParameters: query.isEmpty ? null : query).toString();
}

/// The journeys to [place] from here
String journeyTo(JourneyPlace place) => Routes.journey(JourneyRequest(from: const JourneyPlace.currentLocation(), to: place));

final _geoPoint = RegExp(r'^\s*(-?\d+(?:\.\d+)?)\s*,\s*(-?\d+(?:\.\d+)?)');
final _geoLabel = RegExp(r'\(([^)]*)\)\s*$');

/// `geo:lat,lon`, `geo:lat,lon?q=name`, `geo:0,0?q=lat,lon(name)` or `geo:0,0?q=an address` (RFC 5870 and Android's
/// own forms)
String? _geoLocation(Uri uri) {
  // geo: is not hierarchical: everything after the scheme, without Dart's own reading of it
  // (the router gives `geo:/48.86,2.33`)
  final text = uri.toString().substring('geo:'.length).replaceFirst(RegExp('^/+'), '');
  final mark = text.indexOf('?');
  final coordinates = (mark < 0 ? text : text.substring(0, mark)).split(';').first;
  String? query;
  for (final part in mark < 0 ? const <String>[] : text.substring(mark + 1).split('&')) {
    if (part.startsWith('q=')) {
      try {
        query = Uri.decodeQueryComponent(part.substring(2)).trim();
      } catch (_) {
        query = null;
      }
    }
  }
  (double, double)? point(String? value) {
    final match = value == null ? null : _geoPoint.firstMatch(value);
    final lat = double.tryParse(match?.group(1) ?? '');
    final lon = double.tryParse(match?.group(2) ?? '');
    // 0,0 stands for "no position, see the query"
    return lat == null || lon == null || (lat == 0 && lon == 0) || lat.abs() > 90 || lon.abs() > 180 ? null : (lat, lon);
  }

  final inQuery = point(query);
  final position = point(coordinates) ?? inQuery;
  if (position != null) {
    final label = query == null ? null : (_geoLabel.firstMatch(query)?.group(1)?.trim() ?? (inQuery == null ? query : null));
    return journeyTo(JourneyPlace.point(
      name: label == null || label.isEmpty ? currentL10n.pointOnMap : label,
      lat: position.$1,
      lon: position.$2,
    ));
  }
  return query == null || query.isEmpty ? null : Uri(path: Routes.search, queryParameters: {'q': query}).toString();
}
