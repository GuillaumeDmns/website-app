/// A value worked out from others, kept while they stay the same: for what a widget built often (a map's overlay while
/// vehicles move on it) would work out each time for the same result. Lists, sets and maps are the same only as the
/// very same object: going through them each time would cost what this saves.
class Kept<T> {
  List<Object?>? _from;
  late T _value;

  T of(List<Object?> from, T Function() make) {
    final before = _from;
    if (before == null || !_same(before, from)) {
      _value = make();
    }
    // An equal object made again (an answer asked again) is the one to compare with from now on
    _from = from;
    return _value;
  }

  static bool _same(List<Object?> a, List<Object?> b) {
    if (a.length != b.length) {
      return false;
    }
    for (var i = 0; i < a.length; i++) {
      final (x, y) = (a[i], b[i]);
      if (!identical(x, y) && (x is Iterable || x is Map || x != y)) {
        return false;
      }
    }
    return true;
  }
}
