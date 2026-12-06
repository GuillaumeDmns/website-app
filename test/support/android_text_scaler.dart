import 'package:flutter/widgets.dart';

/// Android 14+'s nonlinear font scaling at ×1.8 (`FontScaleConverterFactory`): small text grows by 1.8, large text by
/// less and less (100 sp not at all). Flutter asks the system for each size (`PlatformDispatcher.scaleFontSize`), so a
/// height scaled as if it were a font size (48) grows far less than the text in it. The tests' own scaler is linear.
class AndroidTextScaler extends TextScaler {
  const AndroidTextScaler();

  static const _sizes = [0.0, 8.0, 10.0, 12.0, 14.0, 18.0, 20.0, 24.0, 30.0, 100.0];
  static const _scaled = [0.0, 14.4, 18.0, 21.6, 24.4, 27.6, 30.8, 32.8, 34.8, 100.0];

  @override
  double scale(double fontSize) {
    if (fontSize >= _sizes.last) {
      return fontSize;
    }
    var i = 1;
    while (_sizes[i] < fontSize) {
      i++;
    }
    final t = (fontSize - _sizes[i - 1]) / (_sizes[i] - _sizes[i - 1]);
    return _scaled[i - 1] + (_scaled[i] - _scaled[i - 1]) * t;
  }

  @override
  double get textScaleFactor => 1.8;

  @override
  bool operator ==(Object other) => other is AndroidTextScaler;

  @override
  int get hashCode => (AndroidTextScaler).hashCode;
}
