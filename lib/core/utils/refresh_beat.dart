import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// One refresh waiting in a [RefreshBeat]
class PlannedRefresh {
  PlannedRefresh._(this._beat, this.due, this.flex, this._run);

  final RefreshBeat _beat;
  final void Function() _run;

  /// When there is something new to ask (on the beat's clock), and how long it may wait for others
  final Duration due;
  final Duration flex;

  Duration get _latest => due + flex;

  void cancel() => _beat._cancel(this);
}

/// The app's periodic refreshes, made together: each request keeps a phone's radio awake for seconds after its answer,
/// so five of them a few seconds apart cost about five times the battery of five at once. A refresh is due at a time
/// and may wait a little for the others ([PlannedRefresh.flex]): those due meanwhile go together, at the last of their
/// times; alone, it goes when it is due.
class RefreshBeat {
  /// [elapsed]: a clock that only goes forward, whatever happens to the device's time
  RefreshBeat({Duration Function()? elapsed}) : _elapsed = elapsed ?? _stopwatch();

  static Duration Function() _stopwatch() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  final Duration Function() _elapsed;
  final _planned = <PlannedRefresh>{};
  Timer? _timer;
  Duration? _next;

  /// Refreshes waiting (for the tests)
  int get waiting => _planned.length;

  PlannedRefresh plan(Duration due, {required Duration flex, required void Function() run}) {
    final refresh = PlannedRefresh._(this, _elapsed() + due, flex, run);
    _planned.add(refresh);
    _schedule();
    return refresh;
  }

  void _cancel(PlannedRefresh refresh) {
    if (_planned.remove(refresh)) {
      _schedule();
    }
  }

  /// The last time due of those that can go with the first one that can't wait any longer
  Duration? _beatTime() {
    if (_planned.isEmpty) {
      return null;
    }
    final latest = _planned.map((refresh) => refresh._latest).reduce((a, b) => a < b ? a : b);
    return _planned.map((refresh) => refresh.due).where((due) => due <= latest).reduce((a, b) => a > b ? a : b);
  }

  void _schedule() {
    final next = _beatTime();
    if (next == _next && _timer != null) {
      return;
    }
    _timer?.cancel();
    _timer = null;
    _next = next;
    if (next != null) {
      final wait = next - _elapsed();
      _timer = Timer(wait.isNegative ? Duration.zero : wait, _go);
    }
  }

  void _go() {
    _timer = null;
    final beat = _next;
    _next = null;
    if (beat == null) {
      return;
    }
    final together = [for (final refresh in _planned) if (refresh.due <= beat) refresh];
    _planned.removeAll(together);
    for (final refresh in together) {
      refresh._run();
    }
    _schedule();
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
    _planned.clear();
  }
}

/// The app's beat (the tests give it their own clock)
final refreshBeatProvider = Provider<RefreshBeat>((ref) {
  final beat = RefreshBeat();
  ref.onDispose(beat.dispose);
  return beat;
});
