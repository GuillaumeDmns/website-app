import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import '../api/models.dart';

const _earthRadius = 6371000.0;

/// Great-circle distance in meters
double metersBetween(LatLng a, LatLng b) {
  final dLat = _radians(b.latitude - a.latitude);
  final dLon = _radians(b.longitude - a.longitude);
  final h = math.pow(math.sin(dLat / 2), 2) +
      math.cos(_radians(a.latitude)) * math.cos(_radians(b.latitude)) * math.pow(math.sin(dLon / 2), 2);
  return 2 * _earthRadius * math.asin(math.min(1, math.sqrt(h)));
}

double _radians(double degrees) => degrees * math.pi / 180;

/// The position of an address (`?lat=48.86&lon=2.34`), null when it is missing, can't be read or is nowhere on Earth
LatLng? positionOf(String? lat, String? lon) {
  final (y, x) = (double.tryParse(lat ?? ''), double.tryParse(lon ?? ''));
  // Written so that NaN is refused too
  return y != null && x != null && y.abs() <= 90 && x.abs() <= 180 ? LatLng(y, x) : null;
}

/// Direction from [a] to [b], in degrees clockwise from north (0 to 360)
double bearingBetween(LatLng a, LatLng b) {
  final lat1 = _radians(a.latitude);
  final lat2 = _radians(b.latitude);
  final dLon = _radians(b.longitude - a.longitude);
  final y = math.sin(dLon) * math.cos(lat2);
  final x = math.cos(lat1) * math.sin(lat2) - math.sin(lat1) * math.cos(lat2) * math.cos(dLon);
  return (math.atan2(y, x) * 180 / math.pi + 360) % 360;
}

/// Points of a shape as the API sends it: `[lon, lat]` pairs
List<LatLng> shapePoints(List<List<double>> shape) => [for (final point in shape) LatLng(point[1], point[0])];

/// Path of a journey section: its shape, else a straight line from where it starts to where it ends
List<LatLng> sectionPath(JourneySection section) => section.shape.length >= 2
    ? shapePoints(section.shape)
    : [
        if (section.from != null) LatLng(section.from!.lat, section.from!.lon),
        if (section.to != null) LatLng(section.to!.lat, section.to!.lon),
      ];

/// Where a point falls on a [MeasuredPolyline]
class PolylineProjection {
  const PolylineProjection({required this.point, required this.along, required this.distance});

  /// Closest point of the line
  final LatLng point;

  /// Meters from the start of the line to [point]
  final double along;

  /// Meters from the projected point to the line
  final double distance;
}

/// Polyline with the distance from its start to each point, to project positions on it and cut it.
class MeasuredPolyline {
  MeasuredPolyline(List<LatLng> points)
      : points = points.isEmpty ? const [] : points,
        cumulative = _cumulative(points);

  final List<LatLng> points;

  /// Meters from the start to each point
  final List<double> cumulative;

  double get length => cumulative.isEmpty ? 0 : cumulative.last;

  bool get isEmpty => points.isEmpty;

  static List<double> _cumulative(List<LatLng> points) {
    final result = <double>[];
    var total = 0.0;
    for (var i = 0; i < points.length; i++) {
      if (i > 0) {
        total += metersBetween(points[i - 1], points[i]);
      }
      result.add(total);
    }
    return result;
  }

  /// Closest point of the line to [position], only looking at the part after [minAlong] meters (so that a line
  /// passing twice near the same place does not send the progress back).
  PolylineProjection? project(LatLng position, {double minAlong = 0}) {
    if (points.isEmpty) {
      return null;
    }
    if (points.length == 1) {
      return PolylineProjection(point: points.first, along: 0, distance: metersBetween(position, points.first));
    }

    // Local flat projection around the position: precise enough at city scale
    final cosLat = math.cos(_radians(position.latitude));
    double x(LatLng p) => _radians(p.longitude - position.longitude) * cosLat * _earthRadius;
    double y(LatLng p) => _radians(p.latitude - position.latitude) * _earthRadius;

    PolylineProjection? best;
    for (var i = 0; i < points.length - 1; i++) {
      if (cumulative[i + 1] < minAlong) {
        continue;
      }
      final ax = x(points[i]), ay = y(points[i]);
      final bx = x(points[i + 1]), by = y(points[i + 1]);
      final dx = bx - ax, dy = by - ay;
      final lengthSquared = dx * dx + dy * dy;
      var t = lengthSquared == 0 ? 0.0 : ((-ax) * dx + (-ay) * dy) / lengthSquared;
      t = t.clamp(0.0, 1.0);
      final px = ax + t * dx, py = ay + t * dy;
      final distance = math.sqrt(px * px + py * py);
      if (best == null || distance < best.distance) {
        final along = cumulative[i] + t * (cumulative[i + 1] - cumulative[i]);
        best = PolylineProjection(
          point: LatLng(
            points[i].latitude + t * (points[i + 1].latitude - points[i].latitude),
            points[i].longitude + t * (points[i + 1].longitude - points[i].longitude),
          ),
          along: along,
          distance: distance,
        );
      }
    }
    return best;
  }

  /// Point [along] meters from the start
  LatLng pointAt(double along) {
    if (points.length < 2 || along <= 0) {
      return points.first;
    }
    for (var i = 1; i < points.length; i++) {
      if (cumulative[i] >= along) {
        final segment = cumulative[i] - cumulative[i - 1];
        final t = segment == 0 ? 0.0 : (along - cumulative[i - 1]) / segment;
        return LatLng(
          points[i - 1].latitude + t * (points[i].latitude - points[i - 1].latitude),
          points[i - 1].longitude + t * (points[i].longitude - points[i - 1].longitude),
        );
      }
    }
    return points.last;
  }

  /// The line cut at [along] meters: the part before and the part after
  (List<LatLng>, List<LatLng>) split(double along) {
    if (points.length < 2 || along <= 0) {
      return (const [], points);
    }
    if (along >= length) {
      return (points, const []);
    }
    final cut = pointAt(along);
    final index = cumulative.indexWhere((distance) => distance >= along);
    return ([...points.sublist(0, index), cut], [cut, ...points.sublist(index)]);
  }
}

/// A circle of [meters] around [center] as a closed line of [count] points (a search's radius drawn on the map)
List<LatLng> circlePoints(LatLng center, double meters, {int count = 64}) {
  const earth = 6371008.8;
  final lat = _radians(center.latitude);
  final lon = _radians(center.longitude);
  final angle = meters / earth;
  return [
    for (var i = 0; i <= count; i++)
      () {
        final bearing = 2 * math.pi * i / count;
        final pointLat = math.asin(math.sin(lat) * math.cos(angle) + math.cos(lat) * math.sin(angle) * math.cos(bearing));
        final pointLon = lon +
            math.atan2(math.sin(bearing) * math.sin(angle) * math.cos(lat), math.cos(angle) - math.sin(lat) * math.sin(pointLat));
        return LatLng(pointLat * 180 / math.pi, pointLon * 180 / math.pi);
      }(),
  ];
}
