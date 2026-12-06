import 'dart:math' as math;

/// OpenFreeMap's Liberty style (free, no key, OpenStreetMap data), in dark mode too: its dark style (Fiord) showed too
/// little of the streets. Drawn by MapLibre on every platform, restyled once loaded ([restyledBaseLayer]).
const baseMapStyleUrl = 'https://tiles.openfreemap.org/styles/liberty';

/// Layers of the style taken out once it is loaded: its points of interest (shops, restaurants… by importance) and
/// its stations, which the app's own stop pins show better; streets, places and the 3D buildings stay
const hiddenStyleLayers = ['poi_r1', 'poi_r7', 'poi_r20', 'poi_transit'];

/// How much of its saturation a color of the base map keeps: the lines' colors are the only colors on the map (yellow
/// and orange main roads read as the metro 1 or the bus 275). Water and greenery keep a hint, to tell them apart.
const _keptSaturation = 0.0;
const _keptNatureSaturation = 0.2;

/// The background a little darker than Liberty's, so that the white roads show on it
const _backgroundLightness = 0.94;

/// The paint properties holding a color
const _colorProperties = {
  'background-color',
  'fill-color',
  'fill-outline-color',
  'fill-extrusion-color',
  'line-color',
  'text-color',
  'text-halo-color',
  'icon-color',
  'circle-color',
  'circle-stroke-color',
};

/// Liberty's layer [json] as the app draws it, or null when it is drawn as it is (it is applied with
/// `StyleLayer.updateFrom`, which only sends what changed):
/// - its colors desaturated: grey everywhere, a hint of blue and green left to the water and greenery;
/// - the roads white, their casings grey (light for streets, darker for main roads, as their colors were light or
///   dark): the colors of the roads were those of lines;
/// - the shields of road numbers without the railways' references (`L070`, `L072` near Bécon looked like badges of the
///   line L).
Map<String, Object?>? restyledBaseLayer(Map<String, Object?> json) {
  final id = json['id'];
  if (id is! String) {
    return null;
  }
  var changed = false;
  final restyled = {...json};
  if (json['paint'] case final Map<String, Object?> paint) {
    final rule = _colorRule(id, json['source-layer'] as String?);
    final next = {
      for (final MapEntry(:key, :value) in paint.entries)
        key: _colorProperties.contains(key) ? _mapColors(value, rule) : value,
    };
    if (!_jsonEquals(next, paint)) {
      restyled['paint'] = next;
      changed = true;
    }
  }
  if (_isShield(id)) {
    final filter = json['filter'];
    const noRail = ['!', ['match', ['get', 'class'], ['rail', 'transit'], true, false]];
    restyled['filter'] = filter == null ? noRail : ['all', filter, noRail];
    changed = true;
  }
  return changed ? restyled : null;
}

bool _isShield(String id) => id.startsWith('highway-shield') || id.startsWith('road_shield');

typedef _ColorRule = _Hsla Function(_Hsla color);

/// What a layer's colors become
_ColorRule _colorRule(String id, String? sourceLayer) {
  if (id == 'background') {
    return (color) => color.withSaturation(0).withLightness(_backgroundLightness);
  }
  final isRoad = sourceLayer == 'transportation' &&
      !id.contains('rail') &&
      !id.startsWith('aeroway') &&
      !id.contains('arrow') &&
      !id.contains('pattern');
  if (isRoad) {
    // The casings grey, as light as they were; the roads white
    return id.contains('casing') ? (color) => color.withSaturation(0) : (color) => color.withSaturation(0).withLightness(1);
  }
  final isNature = sourceLayer == 'water' ||
      sourceLayer == 'waterway' ||
      sourceLayer == 'park' ||
      sourceLayer == 'landcover' ||
      (sourceLayer == 'landuse' && id != 'landuse_residential');
  final kept = isNature ? _keptNatureSaturation : _keptSaturation;
  return (color) => color.withSaturation(color.s * kept);
}

/// [value] (a color, or an expression with colors in it) with each color changed by [rule]
Object? _mapColors(Object? value, _ColorRule rule) => switch (value) {
  final String text => switch (_Hsla.parse(text)) {
    // Already as the rule wants it (the rails' grey): kept as written
    final color? => rule(color) == color ? text : rule(color).css,
    null => text,
  },
  final List<Object?> list => [for (final item in list) _mapColors(item, rule)],
  final Map<String, Object?> map => {for (final MapEntry(:key, :value) in map.entries) key: _mapColors(value, rule)},
  _ => value,
};

bool _jsonEquals(Object? a, Object? b) => switch ((a, b)) {
  (final List<Object?> a, final List<Object?> b) =>
    a.length == b.length && [for (var i = 0; i < a.length; i++) _jsonEquals(a[i], b[i])].every((same) => same),
  (final Map<String, Object?> a, final Map<String, Object?> b) =>
    a.length == b.length && a.keys.every((key) => b.containsKey(key) && _jsonEquals(a[key], b[key])),
  _ => a == b,
};

/// A color of the style spec, in hue (degrees), saturation, lightness and alpha (0 to 1)
class _Hsla {
  const _Hsla(this.h, this.s, this.l, this.a);

  final double h, s, l, a;

  @override
  bool operator ==(Object other) => other is _Hsla && other.h == h && other.s == s && other.l == l && other.a == a;

  @override
  int get hashCode => Object.hash(h, s, l, a);

  _Hsla withSaturation(double value) => _Hsla(h, value.clamp(0, 1), l, a);
  _Hsla withLightness(double value) => _Hsla(h, s, value.clamp(0, 1), a);

  String get css {
    String percent(double value) => '${(value * 100).toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '')}%';
    final alpha = (a * 1000).roundToDouble() / 1000;
    return 'hsla(${s == 0 ? 0 : h.round()},${percent(s)},${percent(l)},${alpha == alpha.roundToDouble() ? alpha.round() : alpha})';
  }

  static final _hex = RegExp(r'^#([0-9a-fA-F]{3,4}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$');
  static final _function = RegExp(r'^(rgba?|hsla?)\(\s*([^)]*)\)$');

  /// A CSS color as the style spec writes them (`#fea`, `#e9ac77`, `rgba(95, 208, 100, 1)`, `hsl(35,8%,85%)`), or
  /// null for any other string (a property name, an expression's operator, a color's name)
  static _Hsla? parse(String text) {
    final value = text.trim();
    if (_hex.firstMatch(value) case final match?) {
      var digits = match.group(1)!;
      if (digits.length <= 4) {
        digits = [for (final digit in digits.split('')) '$digit$digit'].join();
      }
      int channel(int index) => int.parse(digits.substring(index * 2, index * 2 + 2), radix: 16);
      return _fromRgb(channel(0), channel(1), channel(2), digits.length == 8 ? channel(3) / 255 : 1);
    }
    if (_function.firstMatch(value) case final match?) {
      final parts = match.group(2)!.split(RegExp(r'[\s,/]+')).where((part) => part.isNotEmpty).toList();
      if (parts.length < 3) {
        return null;
      }
      double? number(String part) => double.tryParse(part.replaceAll('%', '').replaceAll('deg', ''));
      final numbers = [for (final part in parts) number(part)];
      if (numbers.any((number) => number == null)) {
        return null;
      }
      final alpha = numbers.length > 3 ? (parts[3].endsWith('%') ? numbers[3]! / 100 : numbers[3]!) : 1.0;
      if (match.group(1)!.startsWith('rgb')) {
        return _fromRgb(numbers[0]!.round(), numbers[1]!.round(), numbers[2]!.round(), alpha);
      }
      return _Hsla(numbers[0]! % 360, numbers[1]! / 100, numbers[2]! / 100, alpha);
    }
    return null;
  }

  static _Hsla _fromRgb(int red, int green, int blue, double alpha) {
    final r = red / 255, g = green / 255, b = blue / 255;
    final high = math.max(r, math.max(g, b)), low = math.min(r, math.min(g, b));
    final l = (high + low) / 2;
    if (high == low) {
      return _Hsla(0, 0, l, alpha);
    }
    final d = high - low;
    final s = l > 0.5 ? d / (2 - high - low) : d / (high + low);
    final h = high == r
        ? (g - b) / d + (g < b ? 6 : 0)
        : high == g
            ? (b - r) / d + 2
            : (r - g) / d + 4;
    return _Hsla(h * 60, s, l, alpha);
  }
}
