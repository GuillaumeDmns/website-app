import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../platform/app_attention.dart';
import '../platform/app_shown.dart';
import 'refresh_beat.dart';
import 'wall_clock.dart';

/// Whether something follows real-time data with the app off screen: GO, whose foreground service keeps the app
/// running with the screen off. Only the providers asking for it ([RefreshEvery.refreshEvery]'s `whileFollowed`) go on
/// then.
class FollowedOffScreen extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool followed) => state = followed;
}

final followedOffScreenProvider = NotifierProvider<FollowedOffScreen, bool>(FollowedOffScreen.new);

/// [appAttentionProvider], for the real time: a journey followed is looked at without a touch, for as long as it takes
final attendedProvider = Provider<Attention>(
  (ref) => ref.watch(followedOffScreenProvider) ? Attention.here : ref.watch(appAttentionProvider),
);

/// The refreshes planned, by the provider they are for: what the backend says of an answer (`max-age`) moves its
/// provider's ([RefreshEvery.freshFor])
final _refreshes = Expando<_Refresh>();

extension RefreshEvery on Ref {
  /// Fetches the provider again after [period], while it is used (Riverpod pauses providers that aren't shown) and the
  /// app is on screen ([appShownProvider]): with the screen off, in the background, in a hidden browser tab or a
  /// minimized window, nobody sees it, and each fetch costs battery and the backend's quotas (GO's service keeps the
  /// app running for a whole journey). A period ending off screen is fetched once the app is back. With
  /// [whileFollowed], it goes on off screen while [followedOffScreenProvider] says so (the departures GO follows).
  /// With [reloadWhenHidden], a period ending while it is paused or off screen makes the next fetch a reload
  /// ([AsyncValue.isReloading], its value kept meanwhile): what it holds by then is outdated, for its readers not to
  /// show.
  ///
  /// When the backend says how long its answer is the latest ([freshFor]), the provider is fetched again right then,
  /// whatever the [period]: as its source has something new, not up to a period later, nor for the same answer again.
  /// The refreshes due about the same time go together ([RefreshBeat]): each one alone would wake a phone's radio. They
  /// come less often for a window nobody has touched for a while, then no more ([attendedProvider]).
  void refreshEvery(Duration period, {bool reloadWhenHidden = false, bool whileFollowed = false}) {
    final refresh = _Refresh(this, period, reloadWhenHidden: reloadWhenHidden, whileFollowed: whileFollowed);
    _refreshes[this] = refresh;
    refresh.plan(period);
    onDispose(refresh.cancel);
    listen(appShownProvider, (_, _) => refresh.back());
    listen(attendedProvider, (_, _) => refresh.back());
    if (whileFollowed) {
      listen(followedOffScreenProvider, (_, _) => refresh.catchUp());
    }
  }

  /// What the provider just fetched is the latest for [maxAge], the backend says
  void freshFor(Duration maxAge) => _refreshes[this]?.freshFor(maxAge);
}

class _Refresh {
  _Refresh(this._ref, this._period, {required this.reloadWhenHidden, required this.whileFollowed});

  final Ref _ref;
  final Duration _period;
  final bool reloadWhenHidden;
  final bool whileFollowed;

  /// Never sooner, whatever the backend says, nor later than this when it only renews its answer rarely (its quota
  /// going fast): it forgets a line nobody asks for
  static const _shortest = Duration(seconds: 3);
  static const _longest = Duration(seconds: 90);

  /// Periods from which the backend's answers are renewed many times meanwhile, on purpose (a journey for later)
  static const _slow = Duration(minutes: 2);

  /// Asked once the new answer is there, not just before
  static const _margin = Duration(milliseconds: 300);

  /// How much less often for a window nobody has touched for a while
  static const _elsewhere = 3;

  PlannedRefresh? _planned;

  /// When it was planned, and for how much later were someone there
  DateTime? _plannedAt;
  Duration _plannedFor = Duration.zero;

  /// A refresh came due while nobody could see it
  bool _due = false;

  bool _gone = false;

  bool get _followed => whileFollowed && _ref.read(followedOffScreenProvider);

  bool get _seen => _followed || (_ref.read(appShownProvider) && _ref.read(attendedProvider) != Attention.gone);

  void plan(Duration due) {
    if (_gone) {
      return;
    }
    _planned?.cancel();
    _plannedAt = _ref.read(wallClockProvider)();
    _plannedFor = due;
    final wait = !_followed && _ref.read(attendedProvider) == Attention.elsewhere ? due * _elsewhere : due;
    // Departures and vehicles go within seconds of their time; what matters less to the minute (the traffic, the
    // Vélib stations) waits for them when they are about to go: never the radio awake for it alone
    final flex = _period < const Duration(seconds: 45) ? _shortFlex : _longFlex;
    _planned = _ref.read(refreshBeatProvider).plan(wait, flex: flex, run: _run);
  }

  static const _shortFlex = Duration(seconds: 4);

  /// Longer than the departures' own rhythm (31 s): there is always one of theirs in it
  static const _longFlex = Duration(seconds: 32);

  void freshFor(Duration maxAge) {
    final renewed = maxAge + _margin;
    if (_period >= _slow) {
      if (renewed > _period) {
        plan(renewed);
      }
      return;
    }
    plan(renewed < _shortest ? _shortest : renewed > _longest ? _longest : renewed);
  }

  void _run() {
    _planned = null;
    if (_gone) {
      return;
    }
    if (_seen) {
      _ref.invalidateSelf(asReload: reloadWhenHidden && _ref.isPaused);
    } else {
      _due = true;
    }
  }

  /// On screen again, or someone in front of it again: what would have come by now comes at once, the rest at its time.
  /// The phone's timers stood still while it slept: the one planned knows nothing of it.
  void back() {
    catchUp();
    final plannedAt = _plannedAt;
    if (_planned == null || plannedAt == null || !_seen || _ref.read(attendedProvider) != Attention.here) {
      return;
    }
    final left = plannedAt.add(_plannedFor).difference(_ref.read(wallClockProvider)());
    if (left <= Duration.zero) {
      _planned?.cancel();
      _planned = null;
      _ref.invalidateSelf(asReload: reloadWhenHidden);
    } else if (left < _plannedFor) {
      // Still what it was planned for, from then: less often for a while, or asleep
      _replan(left);
    }
  }

  void _replan(Duration left) {
    final (at, planned) = (_plannedAt, _plannedFor);
    plan(left);
    _plannedAt = at;
    _plannedFor = planned;
  }

  void catchUp() {
    if (_due && _seen) {
      _due = false;
      _ref.invalidateSelf(asReload: reloadWhenHidden);
    }
  }

  void cancel() {
    _gone = true;
    _planned?.cancel();
    _planned = null;
  }
}

/// The time now, then every [period] while the app is on screen ([shown]): off screen nothing is drawn, and a clock
/// would wake the app for nothing. Back on screen, the provider watching [appShownProvider] starts it again, from now.
Stream<DateTime> clockEvery(Duration period, {required bool shown}) async* {
  yield DateTime.now();
  if (shown) {
    yield* Stream.periodic(period, (_) => DateTime.now());
  }
}
