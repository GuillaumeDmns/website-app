import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import '../../core/api/models.dart';
import '../../core/tracking/fix_likelihood.dart';
import '../../core/tracking/position_fix.dart';
import '../../core/utils/geo.dart';

/// A line this much (log) less likely than the closest one to the fixes is left out
const _leftOut = 5.0;

/// The last fixes looked at: a line left behind where the tracks part is no longer near
const _recent = 24;

/// The lines whose tracks (or streets) the user may be on, from their paths alone, all modes alike: which ones are worth
/// asking the stops and the departures of. Which one it is, and which vehicle, is [OnBoardBelief]'s.
class LineFinder {
  LineFinder(List<LinePaths> network) : _lines = [for (final paths in network) _Line(paths)];

  final List<_Line> _lines;

  /// The lines running where the last of [fixes] are, the likeliest first, at most [count]; none when no line does.
  /// [within]: this far (m) is as good as there (at a station: its platforms go on beyond where the tracks are drawn to)
  List<LineSummary> near(List<PositionFix> fixes, {int count = 8, double within = 0}) {
    final useful = [for (final fix in fixes.skip(math.max(0, fixes.length - _recent))) if (fix.accuracy <= uselessAccuracy) fix];
    if (useful.isEmpty) {
      return const [];
    }
    final scores = <(LineSummary, double)>[];
    for (final line in _lines) {
      var score = 0.0;
      var on = 0;
      DateTime? previous;
      for (final fix in useful) {
        final seen = FixLikelihood(fix);
        final reach = 3 * seen.sigma(trackError, false);
        final off = math.max(0.0, line.distanceTo(fix.position, math.max(1500, reach)) - within);
        if (off <= reach) {
          on++;
        }
        score += fixWeight(fix.at, previous) * math.log(seen.offLine(off));
        previous = fix.at;
      }
      if (on * 2 > useful.length) {
        scores.add((line.summary, score));
      }
    }
    scores.sort((a, b) => b.$2.compareTo(a.$2));
    return [for (final (line, score) in scores.take(count)) if (score >= scores.first.$2 - _leftOut) line];
  }
}

class _Line {
  _Line(LinePaths paths)
      : summary = paths.line,
        _pieces = [for (final path in paths.paths) if (path.length >= 2) _Piece(MeasuredPolyline(shapePoints(path)))];

  final LineSummary summary;
  final List<_Piece> _pieces;

  /// Meters from [position] to the line, [far] when further
  double distanceTo(LatLng position, double far) {
    var best = far;
    for (final piece in _pieces) {
      if (piece.within(position, best)) {
        best = math.min(best, piece.line.project(position)?.distance ?? far);
      }
    }
    return best;
  }
}

/// A stretch of a line and the box around it: most are nowhere near the user
class _Piece {
  _Piece(this.line) {
    for (final point in line.points) {
      _south = math.min(_south, point.latitude);
      _north = math.max(_north, point.latitude);
      _west = math.min(_west, point.longitude);
      _east = math.max(_east, point.longitude);
    }
  }

  final MeasuredPolyline line;
  var _south = 90.0;
  var _north = -90.0;
  var _west = 180.0;
  var _east = -180.0;

  bool within(LatLng position, double meters) {
    final dLat = meters / 111320;
    final dLon = dLat / math.cos(position.latitude * math.pi / 180);
    return position.latitude >= _south - dLat &&
        position.latitude <= _north + dLat &&
        position.longitude >= _west - dLon &&
        position.longitude <= _east + dLon;
  }
}
