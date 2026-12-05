import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';
import 'package:website_app/core/map/map_view.dart';
import 'package:website_app/features/home/line_paths.dart';

void main() {
  MapView view(LatLng center, double zoom, {Size size = const Size(412, 915)}) =>
      mapViewOf(center, zoom, size, tileSize: 512);

  test('the buses asked for close up only, a box snapped to the grid around the part shown', () {
    const center = LatLng(48.8584, 2.347);
    expect(busPathsQuery(null), isNull);
    expect(busPathsQuery(view(center, 14)), isNull);

    final box = busPathsQuery(view(center, 16))!;
    // On the grid, around the middle, small enough for the backend
    for (final side in [box.minLat, box.minLon, box.maxLat, box.maxLon]) {
      expect((side / 0.02 - (side / 0.02).round()).abs(), lessThan(1e-6));
    }
    expect(box.minLat, lessThan(center.latitude));
    expect(box.maxLat, greaterThan(center.latitude));
    expect(box.minLon, lessThan(center.longitude));
    expect(box.maxLon, greaterThan(center.longitude));
    expect(box.maxLat - box.minLat, lessThanOrEqualTo(0.1 + 1e-9));
    // A small move: the same box
    expect(busPathsQuery(view(const LatLng(48.8586, 2.3472), 16)), box);
  });

  test('no bus on a screen too wide for the backend\'s box', () {
    expect(busPathsQuery(view(const LatLng(48.8584, 2.347), 15.5, size: const Size(7680, 4320))), isNull);
  });
}
