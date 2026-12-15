@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:website_app/core/api/connections_io.dart';

void main() {
  /// A server answering each request on the connection it comes on, [closing] the connection instead of answering when
  /// it says so (by connection, then by request on it); gives the connections opened
  Future<(Dio, HttpClientAdapter, List<int> Function())> server({bool Function(int connection, int request)? closing}) async {
    final requests = <int>[];
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(socket.close);
    socket.listen((client) {
      final connection = requests.length;
      requests.add(0);
      client.listen((_) {
        final request = requests[connection]++;
        if (closing?.call(connection, request) ?? false) {
          client.destroy();
          return;
        }
        const body = '{"ok":true}';
        client.add(utf8.encode('HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: ${body.length}\r\n\r\n$body'));
      }, onError: (_) {});
    });
    final connections = keptConnections()!;
    addTearDown(connections.close);
    final dio = Dio(BaseOptions(baseUrl: 'http://127.0.0.1:${socket.port}'))..httpClientAdapter = connections;
    return (dio, connections, () => requests);
  }

  // Real connections: not the widget tests' HTTP client, which answers 400 to everything
  setUp(() => HttpOverrides.global = null);

  test('a refresh goes on the connection of the one before', () async {
    final (dio, _, connections) = await server();
    await dio.get<Object>('/a');
    // Dio's own closes it after 3 s
    await Future<void>.delayed(const Duration(milliseconds: 3500));
    await dio.get<Object>('/b');
    expect(connections(), [2]);
  });

  test('a connection the server closed as it was used again: the read is made on a new one', () async {
    final (dio, _, connections) = await server(closing: (connection, request) => connection == 0 && request == 1);
    await dio.get<Object>('/a');
    final response = await dio.get<Object>('/b');
    expect(response.data, {'ok': true});
    expect(connections(), [2, 1]);
  });

  test('what changes something is never sent twice', () async {
    final (dio, _, connections) = await server(closing: (connection, request) => connection == 0 && request == 1);
    await dio.get<Object>('/a');
    await expectLater(dio.post<Object>('/b'), throwsA(isA<DioException>()));
    expect(connections(), [2]);
  });

  test('the app off screen: the idle connections are closed, the next request opens one', () async {
    final (dio, adapter, connections) = await server();
    await dio.get<Object>('/a');
    closeIdleConnections(adapter);
    await dio.get<Object>('/b');
    expect(connections(), [1, 1]);
  });
}
