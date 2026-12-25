import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:meowgram_client/src/auth/auth_controller.dart';
import 'package:meowgram_client/src/auth/auth_state.dart';
import 'package:meowgram_client/src/config/app_config.dart';
import 'package:meowgram_client/src/config/server_config_controller.dart';
import 'package:meowgram_client/src/theme/app_theme.dart';
import 'package:meowgram_client/src/widgets/welcome_layout.dart';

class LoginScreen extends StatelessWidget {
  final AuthController authController;

  /// Present in builds that learn their server at runtime (runbook §10.11).
  final ServerConfigController? serverConfig;

  const LoginScreen({
    super.key,
    required this.authController,
    this.serverConfig,
  });

  /// A published build signs in only once it knows the server's issuer.
  Future<void> _login() async {
    final server = serverConfig;
    if (server != null && !server.isReady && !await server.refresh()) return;
    await authController.loginWithPurrBrews();
  }

  /// Native published builds can switch servers. Logging out first clears the
  /// old server's cached messages and notifications.
  Future<void> _changeServer() async {
    await authController.logout();
    await serverConfig?.forget();
  }

  @override
  Widget build(BuildContext context) {
    final server = serverConfig;
    return WelcomeLayout(
      title: 'meowGram',
      subtitle: 'The cat lounge for your household',
      children: [
        ListenableBuilder(
          listenable: server == null
              ? authController
              : Listenable.merge([authController, server]),
          builder: (context, _) => _panel(context),
        ),
      ],
    );
  }

  Widget _panel(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final server = serverConfig;
    final signInFailed = authController.status == AuthStatus.error;
    final error = signInFailed
        ? authController.lastError ?? 'Signing in didn’t work. Try again.'
        : server != null && !server.isReady
            ? server.error
            : null;
    final busy = authController.status == AuthStatus.authenticating ||
        (server?.isLoading ?? false);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (error != null) ...[
          Semantics(
            liveRegion: true,
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: colors.errorContainer,
                borderRadius: BorderRadius.circular(Corners.control),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.error_outline_rounded,
                    color: colors.onErrorContainer,
                    size: 20,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      error,
                      style: theme.textTheme.bodyMedium!
                          .copyWith(color: colors.onErrorContainer),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
        ],
        if (busy) ...[
          const Center(
            child: Padding(
              padding: EdgeInsets.all(8),
              child: SizedBox.square(
                dimension: 28,
                child: CircularProgressIndicator(strokeWidth: 3),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Waiting for purrBrews',
            textAlign: TextAlign.center,
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: 4),
          Text(
            'Finish signing in on the page that opened.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium!
                .copyWith(color: colors.onSurfaceVariant),
          ),
          const SizedBox(height: 8),
        ] else ...[
          FilledButton(
            onPressed: _login,
            child: const Text('Login with purrBrews'),
          ),
          if (server != null && !kIsWeb && !AppConfig.hasBuiltInServer) ...[
            const SizedBox(height: 8),
            TextButton(
              onPressed: _changeServer,
              child: const Text('Change server'),
            ),
          ],
        ],
        const SizedBox(height: 8),
        // For finding out why signing in fails, not for every day.
        Theme(
          data: theme.copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            title: Text(
              'Server details',
              style: theme.textTheme.labelMedium!
                  .copyWith(color: colors.onSurfaceVariant),
            ),
            tilePadding: const EdgeInsets.symmetric(horizontal: 8),
            childrenPadding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
            children: [
              _Detail(label: 'Server', value: AppConfig.apiBaseUrl),
              _Detail(label: 'Sign-in', value: AppConfig.autheliaIssuerUrl),
              _Detail(label: 'Client ID', value: AppConfig.autheliaClientId),
              _Detail(label: 'Returns to', value: AppConfig.authRedirectUri),
              const _Detail(label: 'Build', value: AppConfig.environment),
            ],
          ),
        ),
      ],
    );
  }
}

class _Detail extends StatelessWidget {
  final String label;
  final String value;

  const _Detail({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 88,
            child: Text(
              label,
              style: theme.textTheme.bodySmall!
                  .copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
          Expanded(child: Text(value, style: theme.textTheme.bodySmall)),
        ],
      ),
    );
  }
}
