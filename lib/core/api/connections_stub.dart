import 'package:dio/dio.dart';

/// The browser's own connections (see `connections_io.dart`)
HttpClientAdapter? keptConnections() => null;

void closeIdleConnections(HttpClientAdapter adapter) {}
