import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Whether someone seems to be in front of the app, from when it was last touched
enum Attention {
  /// Touched, clicked, hovered or typed in lately
  here,

  /// Not for a while: what it shows is kept up to date, less often
  elsewhere,

  /// Not for an hour (a window left open on a computer): nothing is asked any more, until it is touched again
  gone,
}

/// How the app is attended to. A phone's screen turns off by itself; a computer's window or a browser's tab left open
/// asked the real time all night for nobody: one line left open took as much of the day's vehicle quota as everyone
/// else together (12 December 2026). The first touch or move of the mouse has what is outdated fetched at once.
class AppAttention extends Notifier<Attention> {
  static const elsewhereAfter = Duration(minutes: 15);
  static const goneAfter = Duration(hours: 1);

  Timer? _timer;
  bool _touched = false;

  @override
  Attention build() {
    final router = GestureBinding.instance.pointerRouter..addGlobalRoute(_onPointer);
    HardwareKeyboard.instance.addHandler(_onKey);
    // Back on screen (the phone unlocked, the tab shown again): someone is there
    final lifecycle = AppLifecycleListener(onResume: touch);
    ref.onDispose(() {
      router.removeGlobalRoute(_onPointer);
      HardwareKeyboard.instance.removeHandler(_onKey);
      lifecycle.dispose();
      _timer?.cancel();
    });
    _wait(elsewhereAfter, Attention.elsewhere);
    return Attention.here;
  }

  void _onPointer(PointerEvent event) => touch();

  bool _onKey(KeyEvent event) {
    touch();
    return false;
  }

  /// Someone is there. Called at each event of the pointer: a flag, the timer looking at it when it ends
  void touch() {
    _touched = true;
    if (state != Attention.here) {
      _wait(elsewhereAfter, Attention.elsewhere);
      state = Attention.here;
    }
  }

  void _wait(Duration duration, Attention next) {
    _touched = false;
    _timer?.cancel();
    _timer = Timer(duration, () {
      if (_touched) {
        _wait(elsewhereAfter, Attention.elsewhere);
        return;
      }
      state = next;
      if (next == Attention.elsewhere) {
        _wait(goneAfter - elsewhereAfter, Attention.gone);
      }
    });
  }
}

final appAttentionProvider = NotifierProvider<AppAttention, Attention>(AppAttention.new);
