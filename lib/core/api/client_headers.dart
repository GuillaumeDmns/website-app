import 'package:dio/dio.dart';

import '../config.dart';

/// Adds [AppConfig.clientHeaders] to each request as it leaves: what they say can change while the app runs (the
/// statistics turned off on the privacy page)
class ClientHeaders extends Interceptor {
  const ClientHeaders();

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    options.headers.addAll(AppConfig.clientHeaders);
    handler.next(options);
  }
}
