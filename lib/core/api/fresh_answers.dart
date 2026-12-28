import 'package:dio/dio.dart';

/// How long the server says [response] is the latest there is (`Cache-Control: private, max-age=31`), null when it
/// doesn't
Duration? maxAgeOf(Response<dynamic> response) {
  final match = _maxAge.firstMatch(response.headers.value('cache-control') ?? '');
  final seconds = match == null ? 0 : int.parse(match.group(1)!);
  return seconds == 0 ? null : Duration(seconds: seconds);
}

final _maxAge = RegExp(r'max-age=(\d{1,7})');

/// The answers the server says are still the latest ([maxAgeOf]) given again without asking it, as a browser does on
/// the web: a page opened again (a stop, its line, back, the stop again) shows at once, without waking the phone's
/// radio for the same answer. In memory only, never an account's (those come without `max-age`).
class FreshAnswers extends Interceptor {
  FreshAnswers({DateTime Function()? now, this.offline}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;

  /// Whether the server is known to be out of reach: where a vehicle is, is then asked again, never given from here
  /// ("Réessayer" finds out that the server is back)
  final bool Function()? offline;

  static final _whereVehiclesAre = RegExp(r'^/api/v2/lines/[^/]+/(vehicles|run)$');

  /// Answers kept, the oldest given up past it
  static const _maxEntries = 60;

  /// Asked once while the app runs and large, or anew at each move of the map: kept for nothing
  static final _excluded = RegExp(r'^/api/v2/(stations|line-paths|line-paths/bus|stops|nearby)$');

  final _answers = <String, ({Object data, DateTime at, DateTime until})>{};

  static bool _kept(RequestOptions options) =>
      options.method == 'GET' && options.path.startsWith('/api/v2/') && !_excluded.hasMatch(options.path);

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    final asked = _whereVehiclesAre.hasMatch(options.path) && (offline?.call() ?? false);
    final answer = _kept(options) && !asked ? _answers[options.uri.toString()] : null;
    final now = _now();
    // (the device's time set back meanwhile: asked)
    if (answer == null || !now.isBefore(answer.until) || now.isBefore(answer.at)) {
      return handler.next(options);
    }
    final left = answer.until.difference(now);
    handler.resolve(Response<dynamic>(
      requestOptions: options,
      data: answer.data,
      statusCode: 200,
      headers: Headers.fromMap({
        // Rounded up, as the server does
        'cache-control': ['private, max-age=${(left.inMilliseconds / 1000).ceil()}'],
      }),
    ));
  }

  @override
  void onResponse(Response<dynamic> response, ResponseInterceptorHandler handler) {
    final data = response.data;
    final options = response.requestOptions;
    if (data != null && response.statusCode == 200 && _kept(options)) {
      final key = options.uri.toString();
      _answers.remove(key);
      if (maxAgeOf(response) case final maxAge?) {
        final now = _now();
        _answers[key] = (data: data, at: now, until: now.add(maxAge));
        while (_answers.length > _maxEntries) {
          _answers.remove(_answers.keys.first);
        }
      }
    }
    handler.next(response);
  }
}
