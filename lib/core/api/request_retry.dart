import 'package:flutter_riverpod/misc.dart';

import 'api_exception.dart';

/// When a provider that failed for the [count]th time (from 0) reads again on its own, null when it doesn't (the
/// `retry` of the app's `ProviderScope`; Riverpod's own reads again 10 times in 38 s, whatever the error). Never an
/// answer of the backend: asking again a stop it doesn't know or a limit reached changes nothing, and wears the quotas
/// (each journey search counts). Without an answer, or while the server restarts (nginx's 503, without a `code`), a
/// few times further and further apart; then the page's "Réessayer", or the network back (`CancellableApi`).
Duration? retryRequest(int count, Object error) => switch (error) {
      Error() || ProviderException() => null,
      ApiException(:final statusCode?, :final code) when statusCode != 503 || code != null => null,
      _ => count < _waits.length ? _waits[count] : null,
    };

const _waits = [Duration(seconds: 1), Duration(seconds: 5), Duration(seconds: 15)];

/// The `retry` of what only a gesture asks: a journey search, each one counted by the backend
Duration? neverRetry(int count, Object error) => null;
