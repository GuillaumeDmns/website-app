import 'answers_store.dart';

/// The map of the whole network (its lines' paths, its stations) as the backend gave it last, kept from one start of
/// the app to the next with its `ETag`: shown at once, without network too, and downloaded again only once it has
/// changed, which it does with IDFM's timetables. Everyone's: it stays when an account signs out.
class NetworkAnswers {
  NetworkAnswers(this._store);

  final AnswersStore _store;

  /// Their size: the offline cache's limit is for the small documents of a browser
  static const maxLength = 20000000;

  /// Asked since the app started: once is enough
  final asked = <String>{};

  Future<({String etag, List<Object?> body})?> read(String path) async => switch ((await _store.read(path))?.data) {
        {'etag': final String etag, 'body': final List<Object?> body} => (etag: etag, body: body),
        _ => null,
      };

  Future<void> save(String path, String etag, List<Object?> body) =>
      _store.save({path: (at: DateTime.now(), data: {'etag': etag, 'body': body})});
}
