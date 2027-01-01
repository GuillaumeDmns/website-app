import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:website_app/core/map/map_overlay.dart';
import 'package:website_app/core/platform/reduced_motion.dart';

/// The map of a device asking for less motion (its camera can't run in the tests: MapLibre needs a GPU)
void main() {
  const here = LatLng(48.8584, 2.3470);
  // Along a street: 0.0001 degree of latitude is 11 m
  LatLng ahead(double meters) => LatLng(here.latitude + meters / 111320, here.longitude);

  test('on foot, the user is followed from above, north up, whatever the phone points at', () {
    const inHand = MapFollow(position: here, bearing: 90, compass: true, pitch: MapFollow.firstPersonPitch, user: true);
    final steady = inHand.steady;
    expect((steady.bearing, steady.pitch, steady.compass, steady.overhead, steady.user), (0, 0, false, true, true));
    expect((FollowHeading()..device = 120).apply(steady).bearing, 0);

    // In a vehicle it is already so
    const vehicle = MapFollow.overhead(here, user: true);
    expect(identical(vehicle.steady, vehicle), isTrue);
  });

  test('the camera goes to the user once they are well off its middle, sooner or later as the map is close', () {
    final walk = const MapFollow(position: here, bearing: 0).steady;
    expect(walk.farFrom(walk.withPosition(ahead(10))), isFalse);
    expect(walk.farFrom(walk.withPosition(ahead(30))), isTrue);
    const ride = MapFollow.overhead(here);
    expect(ride.farFrom(ride.withPosition(ahead(30))), isFalse);
    expect(ride.farFrom(ride.withPosition(ahead(120))), isTrue);
    // Another way of following: at once
    expect(walk.farFrom(ride), isTrue);
  });

  testWidgets("Android's and iOS's own settings are both read", (tester) async {
    late bool reduced;
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    for (final (features, expected) in [
      (const FakeAccessibilityFeatures(), false),
      (const FakeAccessibilityFeatures(disableAnimations: true), true),
      (const FakeAccessibilityFeatures(reduceMotion: true), true),
    ]) {
      tester.platformDispatcher.accessibilityFeaturesTestValue = features;
      await tester.pumpWidget(Builder(key: UniqueKey(), builder: (context) {
        reduced = reducedMotion(context);
        return const SizedBox();
      }));
      expect(reduced, expected);
    }
  });
}
