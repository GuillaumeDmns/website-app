// Browser features used by GO mode: keeping the screen on (Screen Wake Lock API), through JS interop; missing in some
// browsers, then nothing happens.
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/foundation.dart';

@JS('document')
external _Document get _document;

extension type _Document._(JSObject _) implements JSObject {
  external bool get hidden;

  external void addEventListener(String type, JSFunction listener);
}

@JS('navigator')
external JSObject get _navigator;

extension type _WakeLock._(JSObject _) implements JSObject {
  external JSPromise<_WakeLockSentinel> request(String type);
}

extension type _WakeLockSentinel._(JSObject _) implements JSObject {
  external bool get released;

  external JSPromise<JSAny?> release();
}

_WakeLockSentinel? _sentinel;
bool _wanted = false;
bool _listening = false;

Future<void> keepScreenOn(bool on) async {
  _wanted = on;
  if (!_listening) {
    _listening = true;
    // The browser releases the lock when the tab is hidden: take it again when it comes back
    _document.addEventListener(
      'visibilitychange',
      (JSAny _) {
        if (_wanted && !_document.hidden) {
          _request();
        }
      }.toJS,
    );
  }
  if (on) {
    await _request();
  } else {
    final sentinel = _sentinel;
    _sentinel = null;
    if (sentinel != null && !sentinel.released) {
      await sentinel.release().toDart;
    }
  }
}

Future<void> _request() async {
  if (!_navigator.has('wakeLock') || (_sentinel != null && !_sentinel!.released)) {
    return;
  }
  try {
    _sentinel = await (_navigator['wakeLock'] as _WakeLock).request('screen').toDart;
  } catch (e) {
    debugPrint('Wake lock refused: $e');
  }
}

extension type _ShareData._(JSObject _) implements JSObject {
  external factory _ShareData({String title, String text, String url});
}

/// System share sheet of the browser (phones, some desktops); false when there is none or it failed
@JS('location')
external _Location get _location;

extension type _Location._(JSObject _) implements JSObject {
  external void reload();
}

/// Loads the page again: the web app's latest version
void reload() => _location.reload();

Future<bool> share(String title, String url, {String? text}) async {
  if (!_navigator.has('share')) {
    return false;
  }
  try {
    // Without text, no such member: a null one would be shared as "null"
    final data = text == null ? _ShareData(title: title, url: url) : _ShareData(title: title, text: text, url: url);
    await _navigator.callMethod<JSPromise<JSAny?>>('share'.toJS, data).toDart;
    return true;
  } catch (e) {
    // Cancelled by the user counts as done
    return e.toString().contains('AbortError');
  }
}

/// Saves [content] as a file named [fileName] (the browser's download); false when it failed
bool download(String fileName, String content, {String type = 'application/json'}) {
  try {
    final blob = globalContext['Blob'] as JSFunction;
    final file = blob.callAsConstructor<JSObject>([content.toJS].toJS, {'type': type}.jsify());
    final urls = globalContext['URL'] as JSObject;
    final url = urls.callMethod<JSString>('createObjectURL'.toJS, file);
    final link = (globalContext['document'] as JSObject).callMethod<JSObject>('createElement'.toJS, 'a'.toJS);
    link['href'] = url;
    link['download'] = fileName.toJS;
    link.callMethod<JSAny?>('click'.toJS);
    urls.callMethod<JSAny?>('revokeObjectURL'.toJS, url);
    return true;
  } catch (e) {
    debugPrint('Download failed: $e');
    return false;
  }
}
