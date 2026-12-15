import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

/// How long a connection waits for the next request: past the app's refreshes (30 s to a minute), under the server's
/// own limit (nginx closes them after 75 s). Dio's 3 s had every refresh open a new one: three round trips and a TLS
/// handshake, the phone's radio awake meanwhile, before the request itself.
const _idleTimeout = Duration(seconds: 65);

/// The app's connections to its backend, kept from a refresh to the next
HttpClientAdapter? keptConnections() => _KeptConnections();

/// Closes the connections nobody uses: called as the app leaves the screen. The system may then freeze it, and the
/// server closes them meanwhile: the first request once back would go on a dead one.
void closeIdleConnections(HttpClientAdapter adapter) {
  if (adapter is _KeptConnections) {
    adapter.closeIdle();
  }
}

class _KeptConnections implements HttpClientAdapter {
  IOHttpClientAdapter _adapter = _open();

  static IOHttpClientAdapter _open() =>
      IOHttpClientAdapter(createHttpClient: () => HttpClient()..idleTimeout = _idleTimeout);

  /// The requests on their way end on the connections they have
  void closeIdle() {
    final previous = _adapter;
    _adapter = _open();
    previous.close();
  }

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    try {
      return await _adapter.fetch(options, requestStream, cancelFuture);
    } on Exception catch (e) {
      // The server closed the connection just as it was used again (not one that couldn't be opened, nor a request
      // given up): the same request on a new one. Reads only: they may be made twice
      final closed = e is HttpException || e is SocketException || (e is DioException && e.error is HttpException);
      if (!closed || options.method != 'GET' || (options.cancelToken?.isCancelled ?? false)) {
        rethrow;
      }
      return _adapter.fetch(options, requestStream, cancelFuture);
    }
  }

  @override
  void close({bool force = false}) => _adapter.close(force: force);
}
