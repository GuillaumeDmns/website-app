import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/features/home/home_screen.dart';

import '../../support/samples.dart';

void main() {
  test('the map opens on the user and the three stops closest to them, closest first', () {
    const user = LatLng(48.86, 2.35);
    final around = [
      for (final stop in [chatelet, gareDeLyon, nation, chatelet.copyWith(id: 'IDFM:4', lat: 48.9)])
        StopDepartures(stop: stop, realtimeAvailable: true),
    ];
    expect(openingView(user, around), [
      user,
      const LatLng(48.8584, 2.3470),
      const LatLng(48.8443, 2.3730),
      const LatLng(48.8484, 2.3959),
    ]);
    // Without a position, or a stop around: nothing to open on
    expect(openingView(null, around), isEmpty);
    expect(openingView(user, const []), isEmpty);
  });
}
