import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:website_app/core/api/models.dart';
import 'package:website_app/features/search/search_screen.dart';

void main() {
  const user = LatLng(48.9067, 2.2671);
  PlaceResult pharmacy(String name, double meters) => PlaceResult(
        type: PlaceType.poi,
        id: name,
        name: name,
        lat: user.latitude + meters / 111195,
        lon: user.longitude,
        category: 'pharmacy',
      );

  test('the closest of a kind in the order of the distances shown, from where the user is', () {
    const stop = PlaceResult(type: PlaceType.stopArea, id: 'IDFM:1', name: 'Pharmacie (Ennery)', lat: 49.07, lon: 2.1);
    // As the backend sorts them from the position sent to 3 decimals: 480 m before 470 m
    final places = [pharmacy('Sebag', 120), pharmacy('Cigogne', 480), pharmacy('Bécon', 470), stop];
    expect(closestFirst(places, user).map((place) => place.id), ['Sebag', 'Bécon', 'Cigogne', 'IDFM:1']);
    // Without a position, or for any other search, the backend's ranking
    expect(closestFirst(places, null), places);
    const address = PlaceResult(type: PlaceType.address, id: 'a', name: '10 Rue de Rivoli', lat: 48.86, lon: 2.34);
    expect(closestFirst([address, ...places], user).first, address);
  });
}
