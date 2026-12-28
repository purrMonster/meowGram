import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

/// Runs [body] while holding a lock that every meowGram window on this origin
/// shares: the Home Screen app and browser tabs read the same stored tokens.
///
/// Authelia replaces the refresh token on every refresh and treats a second use
/// of a replaced one as theft, which ends the session. Two windows refreshing
/// at once would do exactly that, so they take turns, and the second finds the
/// new tokens already stored (see `AuthController`). Browsers without Web Locks
/// (older than iOS 15.4) run [body] directly, as before.
Future<T> withRefreshLock<T>(Future<T> Function() body) async {
  final navigator = web.window.navigator as JSObject;
  if (!navigator.has('locks')) return body();
  late T result;
  Future<JSAny?> run() async {
    result = await body();
    return null;
  }

  JSPromise<JSAny?> granted(web.Lock? _) => run().toJS;
  await web.window.navigator.locks
      .request('meowgram-token-refresh', granted.toJS)
      .toDart;
  return result;
}
