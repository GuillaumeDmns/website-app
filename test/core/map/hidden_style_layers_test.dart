import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/map/base_map_style.dart';

void main() {
  test('the base map loses its points of interest and stations, not its streets, places nor 3D buildings', () {
    // Layer ids of OpenFreeMap's Liberty style
    expect(hiddenStyleLayers, containsAll(['poi_r1', 'poi_r7', 'poi_r20', 'poi_transit']));
    expect(hiddenStyleLayers.every((id) => id.startsWith('poi_')), isTrue);
    expect(hiddenStyleLayers, isNot(contains('building-3d')));
  });

  group('restyledBaseLayer (Liberty desaturated: the color is the lines\')', () {
    // Layers as Liberty writes them
    Map<String, Object?> line(String id, Object? color, {String sourceLayer = 'transportation'}) => {
          'id': id,
          'type': 'line',
          'source': 'openmaptiles',
          'source-layer': sourceLayer,
          'filter': ['==', ['get', 'class'], 'primary'],
          'paint': {'line-color': color, 'line-width': 2},
        };
    Object? paint(Map<String, Object?>? layer, String property) => (layer!['paint']! as Map)[property];

    test('the roads white, their casings grey as light as they were', () {
      expect(paint(restyledBaseLayer(line('road_trunk_primary', '#fea')), 'line-color'), 'hsla(0,0%,100%,1)');
      // Already white: as it is
      expect(restyledBaseLayer(line('road_minor', '#fff')), isNull);
      expect(paint(restyledBaseLayer(line('bridge_motorway', '#fc8')), 'line-color'), 'hsla(0,0%,100%,1)');
      // An orange casing of a main road (#e9ac77) a mid grey, a street's (#cfcdca) a light one
      final main = paint(restyledBaseLayer(line('road_trunk_primary_casing', '#e9ac77')), 'line-color');
      final street = paint(restyledBaseLayer(line('road_minor_casing', '#cfcdca')), 'line-color');
      expect(main, 'hsla(0,0%,69%,1)');
      expect(street, 'hsla(0,0%,80.2%,1)');
    });

    test('colors inside expressions too, the expression kept', () {
      final motorway = restyledBaseLayer(line('road_motorway', [
        'interpolate', ['linear'], ['zoom'], 5, 'hsl(26,87%,62%)', 6, '#fc8',
      ]));
      expect(paint(motorway, 'line-color'), [
        'interpolate', ['linear'], ['zoom'], 5, 'hsla(0,0%,100%,1)', 6, 'hsla(0,0%,100%,1)',
      ]);
      expect(paint(motorway, 'line-width'), 2);
      expect(motorway!['filter'], ['==', ['get', 'class'], 'primary']);
    });

    test('the rails stay as they are: already grey', () {
      expect(restyledBaseLayer(line('road_major_rail', '#bbb')), isNull);
    });

    test('buildings and labels grey, kept; water and parks with a hint of their color', () {
      final building = restyledBaseLayer({
        'id': 'building-3d',
        'type': 'fill-extrusion',
        'source-layer': 'building',
        'paint': {'fill-extrusion-color': 'hsl(35,8%,85%)', 'fill-extrusion-opacity': 0.6},
      });
      expect(paint(building, 'fill-extrusion-color'), 'hsla(0,0%,85%,1)');
      final water = restyledBaseLayer({
        'id': 'water',
        'type': 'fill',
        'source-layer': 'water',
        'paint': {'fill-color': 'rgb(158,189,255)'},
      });
      // A fifth of its saturation
      expect(paint(water, 'fill-color'), 'hsla(221,20%,81%,1)');
      final label = restyledBaseLayer({
        'id': 'water_name_line_label',
        'type': 'symbol',
        'source-layer': 'water_name',
        'layout': {'text-field': ['get', 'name']},
        'paint': {'text-color': '#495e91', 'text-halo-color': 'rgba(255,255,255,0.7)'},
      });
      expect(paint(label, 'text-color'), 'hsla(0,0%,42.7%,1)');
      expect(paint(label, 'text-halo-color'), 'rgba(255,255,255,0.7)');
      expect((label!['layout']! as Map)['text-field'], ['get', 'name']);
    });

    test('the background a light grey under the white roads', () {
      final background = restyledBaseLayer({
        'id': 'background',
        'type': 'background',
        'paint': {'background-color': '#f8f4f0'},
      });
      expect(paint(background, 'background-color'), 'hsla(0,0%,94%,1)');
    });

    test('the road numbers without the railways\' references (L070 looked like a badge of the line L)', () {
      final filter = ['<=', ['get', 'ref_length'], 6];
      final shield = restyledBaseLayer({
        'id': 'highway-shield-non-us',
        'type': 'symbol',
        'source-layer': 'transportation_name',
        'filter': filter,
        'layout': {'text-field': ['to-string', ['get', 'ref']]},
      });
      expect(shield!['filter'], [
        'all',
        filter,
        ['!', ['match', ['get', 'class'], ['rail', 'transit'], true, false]],
      ]);
    });

    test('a layer without color nor shield is left alone', () {
      expect(restyledBaseLayer({'id': 'natural_earth', 'type': 'raster', 'paint': {'raster-opacity': 0.6}}), isNull);
    });
  });
}
