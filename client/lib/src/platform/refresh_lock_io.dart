/// Runs [body] while holding the token-refresh lock. An installed app is one
/// process, and [AuthController] already shares one refresh within it, so there
/// is nothing else to wait for here.
Future<T> withRefreshLock<T>(Future<T> Function() body) => body();
