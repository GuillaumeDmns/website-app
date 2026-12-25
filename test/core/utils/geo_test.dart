import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:website_app/core/utils/geo.dart';

void main() {
  test('reads the position of an address, and only a position', () {
    expect(positionOf('48.86', '2.34'), const LatLng(48.86, 2.34));
    for (final (lat, lon) in [(null, '2'), ('abc', '2'), ('200', '2'), ('48', '500'), ('NaN', '2'), ('', '')]) {
      expect(positionOf(lat, lon), isNull, reason: '$lat,$lon');
    }
  });

  const chatelet = LatLng(48.8584, 2.3470);
  const gareDeLyon = LatLng(48.8443, 2.3730);
  const nation = LatLng(48.8484, 2.3959);

  test('measures distances', () {
    expect(metersBetween(chatelet, gareDeLyon), closeTo(2440, 30));
    expect(metersBetween(chatelet, chatelet), 0);
  });

  group('MeasuredPolyline', () {
    final line = MeasuredPolyline([chatelet, gareDeLyon, nation]);

    test('knows its length and the distance to each point', () {
      expect(line.cumulative.first, 0);
      expect(line.length, closeTo(metersBetween(chatelet, gareDeLyon) + metersBetween(gareDeLyon, nation), 0.01));
    });

    test('projects a position on the line', () {
      final halfway = LatLng((chatelet.latitude + gareDeLyon.latitude) / 2, (chatelet.longitude + gareDeLyon.longitude) / 2);
      final projection = line.project(halfway)!;

      expect(projection.distance, lessThan(1));
      expect(projection.along, closeTo(line.cumulative[1] / 2, 5));
    });

    test('only looks ahead of a minimum distance', () {
      // Near Châtelet, but the progress is already past Gare de Lyon
      final projection = line.project(chatelet, minAlong: line.cumulative[1] + 10)!;

      expect(projection.along, greaterThanOrEqualTo(line.cumulative[1]));
    });

    test('finds points along the line and cuts it', () {
      expect(line.pointAt(0), chatelet);
      expect(line.pointAt(line.cumulative[1]), gareDeLyon);
      expect(line.pointAt(line.length + 100), nation);

      final (before, after) = line.split(line.cumulative[1] / 2);
      expect(before.first, chatelet);
      expect(after.last, nation);
      expect(before.last, after.first);
    });

    test('handles empty and single-point lines', () {
      expect(MeasuredPolyline(const []).project(chatelet), isNull);
      expect(MeasuredPolyline(const []).length, 0);
      expect(MeasuredPolyline(const [chatelet]).project(gareDeLyon)!.along, 0);
    });
  });

  test('bearings go clockwise from north', () {
    const here = LatLng(48.8584, 2.3470);
    expect(bearingBetween(here, const LatLng(48.8684, 2.3470)), closeTo(0, 0.1));
    expect(bearingBetween(here, const LatLng(48.8584, 2.3570)), closeTo(90, 0.1));
    expect(bearingBetween(here, const LatLng(48.8484, 2.3470)), closeTo(180, 0.1));
    expect(bearingBetween(here, const LatLng(48.8584, 2.3370)), closeTo(270, 0.1));
  });

  test('a circle drawn around a point: every point that far from it, the line closed', () {
    const here = LatLng(48.8584, 2.3470);
    final circle = circlePoints(here, 500);
    expect(circle, hasLength(65));
    expect(circle.first, circle.last);
    for (final point in circle) {
      expect(metersBetween(here, point), closeTo(500, 1));
    }
  });
}
