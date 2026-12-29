import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../../core/api/models.dart';
import '../../core/tracking/position_fix.dart';
import '../../core/utils/geo.dart';
import 'line_finder.dart';
import 'line_way.dart';
import 'on_board_belief.dart';

/// The modes the vehicles are looked for of (decided on 20 December 2026: trains, RER and trams first). The engine takes
/// any: the metro and the buses wait for real trips to check them on. The metro's lines are still weighed, so that a
/// user in the metro isn't said to be in the RER beside it.
const onBoardModes = {TransportMode.rer, TransportMode.transilien, TransportMode.ter, TransportMode.tram};

/// The user pressed "Je suis à bord": they most likely are
const _prior = 0.9;

/// Their vehicles asked of the likeliest lines only, and all along only once the user moved: each line's are a request
/// (served from the backend's one request for the whole network in production), and hypotheses the phone weighs at each fix
const _linesAsked = 3;

/// Their stops asked (GTFS) of a few more: the metro's count against the trains
const _linesWeighed = 6;

/// A guess under this is not worth showing, nor more than this many
const _shownFrom = 0.03;
const _shownAtMost = 4;

/// Still, only a vehicle likely standing right here: the others are passing by, or the user is waiting for one
const _shownStill = 0.2;

/// A guess takes the first place of the list only this many times likelier than the one there: rows swapping under the
/// finger at each fix would have the wrong one chosen
const _takesOver = 1.5;

/// Without a speed (underground, the network's positions): this far (m) beyond what the fixes may be off, within a minute
const _movedMeters = 150.0;
const _movedWithin = Duration(minutes: 1);

/// Back to still: likely on foot, and not seen going fast for this long (a train stands at a station less)
const _stoppedAfter = Duration(minutes: 1);

/// Still, what was seen longer ago says nothing more: the user may get on at any moment. Two searches go on side by side,
/// the second started when the first has seen half of it, which it takes over from once the first has seen all of it: the
/// one shown has seen the last 15 to 30 s, and nothing is ever worked out again from the fixes kept
const _stillWindow = Duration(seconds: 30);

/// Still, the vehicles are asked again this often only: enough to know those standing here (they say when they leave)
const _askedStill = Duration(minutes: 2);

/// Still at a station, its lines' tracks are within this (m): its platforms go on beyond them
const _atStation = 150.0;

/// Nothing found this long after the user started moving: said, with the lines around to choose from. Sooner with a good
/// enough GPS ([_goodFixes] of them under [_goodAccuracy] m): more of them wouldn't say more
const _givenUpAfter = Duration(minutes: 2);
const _givenUpSoon = Duration(seconds: 30);
const _goodFixes = 5;
const _goodAccuracy = 100.0;

/// What the search has come to
enum OnBoardStage {
  /// No position good enough yet
  locating,

  /// Not moving (at the platform, at home) or on foot
  still,

  /// Moving, no vehicle to show yet
  searching,

  /// Vehicles to choose from, or the one the user is surely in
  found,

  /// On a line of a mode not looked for yet (the metro)
  unsupported,

  /// Moving for a while, no vehicle fits
  notFound,
}

/// Where the search of the vehicle the user is in stands
@immutable
class OnBoardSearch {
  const OnBoardSearch({
    this.stage = OnBoardStage.locating,
    this.position,
    this.imprecise = false,
    this.lines = const [],
    this.guesses = const [],
    this.sure = false,
    this.moving = false,
  });

  final OnBoardStage stage;

  /// Where the user is, by the last fix good enough
  final LatLng? position;

  /// The device only gives positions too rough to tell anything (the approximate location allowed)
  final bool imprecise;

  /// The lines looked at around, the likeliest first
  final List<LineSummary> lines;

  /// The vehicles the user may be in, in the order shown; one without its [OnBoardGuess.vehicle] is only known by its
  /// line and direction (its vehicles aren't followed in real time)
  final List<OnBoardGuess> guesses;

  /// The first of [guesses] surely is theirs
  final bool sure;

  /// The user was seen moving; else [guesses] are the vehicles standing where they are
  final bool moving;
}

/// Looks for the vehicle the user is in, from the device's positions and what the server says of the lines around: pure,
/// the app's side being `OnBoardSearchController`, the tests' `seekOnBoard`.
///
/// While they are still, only the last 15 to 30 s count: the vehicles standing where they are, if any. It starts for good
/// as they start moving: what was seen before says nothing of which vehicle they got on, and minutes of it had them on foot
/// whatever came next (a ride of 12 December played again on a phone: still "waiting" seven minutes after the train left).
class OnBoardSeeker {
  /// The network's lines, once known
  LineFinder? finder;

  var _belief = OnBoardBelief.start(prior: _prior);

  /// Still, the search that takes over from [_belief] once it has seen the whole [_stillWindow]
  OnBoardBelief? _younger;
  final _reader = FixReader();

  /// The fixes of the last minute, moving or not
  final _recent = <PositionFix>[];
  double _accuracy = 0;

  /// When the user was seen starting to move; null while still
  DateTime? _movedAt;
  DateTime? _fastAt;
  List<LineSummary> _near = const [];
  List<LineWay> _ways = const [];
  List<GivenVehicles> _given = const [];

  OnBoardSearch get search => _search;
  var _search = const OnBoardSearch();

  @visibleForTesting
  OnBoardBelief get belief => _belief;

  /// The lines whose stops are worth knowing: around the user, still or not (GTFS: nothing but a request)
  Set<String> get linesWanted => {for (final line in _weighed) line.id};

  /// The lines whose vehicles are, of the likeliest ones: all along while moving, now and then while still
  Set<String> vehiclesWanted(DateTime now) => {
        for (final line in _weighed.where((line) => onBoardModes.contains(line.mode)).take(_linesAsked))
          if (_movedAt != null || !_given.any((given) => given.lineId == line.id && now.difference(given.fetchedAt) < _askedStill)) line.id,
      };

  List<LineSummary> get _weighed => [
        ..._near.where((line) => onBoardModes.contains(line.mode)),
        ..._near.where((line) => !onBoardModes.contains(line.mode)),
      ].take(_linesWeighed).toList();

  /// What the server said of them: the same lists again when nothing is new
  void know(DateTime now, {required List<LineWay> ways, required List<GivenVehicles> vehicles}) {
    if (listEquals(ways, _ways) && listEquals(vehicles, _given)) {
      return;
    }
    _ways = ways;
    _given = vehicles;
    tick(now);
  }

  void fix(Position position, DateTime now) {
    _accuracy = position.accuracy;
    final fix = _reader.read(position);
    if (fix.accuracy <= uselessAccuracy && (_recent.isEmpty || fix.at.isAfter(_recent.last.at))) {
      _recent.add(fix);
      _recent.removeWhere((other) => fix.at.difference(other.at) > _movedWithin);
      final fast = (fix.speed ?? 0) >= vehicleSpeed;
      if (_movedAt != null && !(fast && _belief.onFoot > 0.5)) {
        _belief = _belief.next(now, fix: fix, ways: _ways, vehicles: _given);
      } else if (!_startIfMoving(now)) {
        _still(fix, now);
      }
      if (fast) {
        _fastAt = fix.at;
      }
      _near = (_movedAt == null ? finder?.near(_recent, within: _atStation) : finder?.near(_belief.fixes)) ?? const [];
    }
    tick(now);
  }

  /// The clock: the vehicles run on, and the search with them
  void tick(DateTime now) {
    // Running the vehicles on changes no probability: only what the server said anew is taken in, the fixes do the rest
    if (_belief.fixes.isNotEmpty && !_belief.knows(_ways, _given)) {
      _belief = _belief.next(now, ways: _ways, vehicles: _given);
    }
    final younger = _younger;
    if (younger != null && !younger.knows(_ways, _given)) {
      _younger = younger.next(now, ways: _ways, vehicles: _given);
    }
    final fastAt = _fastAt;
    if (_movedAt != null && _belief.onFoot > 0.9 && (fastAt == null || now.difference(fastAt) > _stoppedAfter)) {
      // Still again: from the last half minute
      _movedAt = null;
      _seen(_recent.where((fix) => _recent.last.at.difference(fix.at) <= _stillWindow), now);
    }
    final guesses = _shown(_search.guesses);
    _search = OnBoardSearch(
      stage: _stage(now, guesses),
      position: _recent.lastOrNull?.position ?? _search.position,
      imprecise: _recent.isEmpty && _accuracy > uselessAccuracy,
      lines: [for (final line in _near) if (onBoardModes.contains(line.mode)) line],
      guesses: guesses,
      sure: _movedAt != null && _belief.sure != null && _same(_belief.sure!, guesses.firstOrNull),
      moving: _movedAt != null,
    );
  }

  /// The user starts moving: the search from the first fix that shows it. False when they don't
  bool _startIfMoving(DateTime now) {
    final last = _recent.last;
    var from = -1;
    if ((last.speed ?? 0) >= vehicleSpeed) {
      from = _recent.length - 1;
      while (from > 0 && (_recent[from - 1].speed ?? 0) >= vehicleSpeed) {
        from--;
      }
    } else if (last.speed == null) {
      from = _recent.lastIndexWhere((fix) =>
          metersBetween(fix.position, last.position) > _movedMeters + (fix.accuracy > last.accuracy ? fix.accuracy : last.accuracy));
    }
    if (from < 0) {
      return false;
    }
    _movedAt = now;
    _fastAt = last.at;
    _seen(_recent.sublist(from), now);
    return true;
  }

  /// Still, [fix] taken in by the search shown and the one that takes over from it
  void _still(PositionFix fix, DateTime now) {
    _belief = _belief.next(now, fix: fix, ways: _ways, vehicles: _given);
    final seen = fix.at.difference(_belief.fixes.first.at);
    if (seen >= _stillWindow ~/ 2) {
      _younger = (_younger ?? _belief.anew()).next(now, fix: fix, ways: _ways, vehicles: _given);
    }
    if (seen >= _stillWindow && _younger != null) {
      _belief = _younger!;
      _younger = null;
    }
  }

  /// The search anew, from [fixes] alone
  void _seen(Iterable<PositionFix> fixes, DateTime now) {
    _younger = null;
    _belief = _belief.anew();
    for (final fix in fixes) {
      _belief = _belief.next(fix.at, fix: fix, ways: _ways, vehicles: _given);
    }
    _belief = _belief.next(now, ways: _ways, vehicles: _given);
  }

  OnBoardStage _stage(DateTime now, List<OnBoardGuess> guesses) {
    if (_recent.isEmpty && _search.position == null) {
      return OnBoardStage.locating;
    }
    final movedAt = _movedAt;
    if (movedAt == null) {
      return guesses.isEmpty ? OnBoardStage.still : OnBoardStage.found;
    }
    final first = _belief.lines.where((line) => line.probability >= 0.5).firstOrNull?.way.line.mode;
    if (_near.isNotEmpty && (_near.every((line) => !onBoardModes.contains(line.mode)) || first != null && !onBoardModes.contains(first))) {
      return OnBoardStage.unsupported;
    }
    if (guesses.isNotEmpty) {
      return OnBoardStage.found;
    }
    final enough = _belief.fixes.where((fix) => fix.accuracy <= _goodAccuracy).length >= _goodFixes && _given.isNotEmpty;
    return now.difference(movedAt) > (enough ? _givenUpSoon : _givenUpAfter) ? OnBoardStage.notFound : OnBoardStage.searching;
  }

  /// The guesses worth showing, in the order they were [before] but for one much likelier than the first
  List<OnBoardGuess> _shown(List<OnBoardGuess> before) {
    final known = {for (final line in _given) if (line.vehicles.isNotEmpty) line.lineId};
    final worth = [
      for (final guess in _belief.guesses)
        if (onBoardModes.contains(guess.way.line.mode) && guess.probability >= (_movedAt == null ? _shownStill : _shownFrom))
          // Only its line known: shown once its vehicles were asked and none came (not followed in real time), when likely
          if (guess.vehicle != null && (_movedAt != null || !guess.waiting) ||
              _movedAt != null && guess.probability >= 0.25 && !known.contains(guess.way.line.id) && _given.any((line) => line.lineId == guess.way.line.id))
            guess,
    ].take(_shownAtMost).toList();
    final ordered = [
      for (final old in before) ?worth.where((guess) => _same(guess, old)).firstOrNull,
      for (final guess in worth) if (!before.any((old) => _same(guess, old))) guess,
    ];
    final best = worth.firstOrNull;
    if (best != null && !identical(best, ordered.first) && (_belief.sure != null || best.probability >= _takesOver * ordered.first.probability)) {
      ordered
        ..remove(best)
        ..insert(0, best);
    }
    return ordered;
  }

  static bool _same(OnBoardGuess a, OnBoardGuess? b) =>
      b != null && a.way.line.id == b.way.line.id && a.vehicle?.id == b.vehicle?.id && (a.vehicle != null || a.way.direction == b.way.direction);
}
