import 'package:flutter/material.dart';
import 'package:meowgram_client/src/config/server_config_controller.dart';
import 'package:meowgram_client/src/widgets/welcome_layout.dart';

/// First launch of a published mobile or desktop build: which meowGram server
/// to use. The router leaves this screen once the server has answered.
class ServerSetupScreen extends StatefulWidget {
  final ServerConfigController serverConfig;

  const ServerSetupScreen({super.key, required this.serverConfig});

  @override
  State<ServerSetupScreen> createState() => _ServerSetupScreenState();
}

class _ServerSetupScreenState extends State<ServerSetupScreen> {
  final _address = TextEditingController();

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    if (widget.serverConfig.isLoading) return;
    await widget.serverConfig.connect(_address.text);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return WelcomeLayout(
      title: 'Connect to your lounge',
      subtitle: 'Enter the address of your household’s meowGram server.',
      children: [
        ListenableBuilder(
          listenable: widget.serverConfig,
          builder: (context, _) {
            final loading = widget.serverConfig.isLoading;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 4),
                TextField(
                  key: const Key('server-address'),
                  controller: _address,
                  enabled: !loading,
                  autofocus: true,
                  autocorrect: false,
                  autofillHints: const [AutofillHints.url],
                  keyboardType: TextInputType.url,
                  textInputAction: TextInputAction.go,
                  onSubmitted: (_) => _connect(),
                  decoration: InputDecoration(
                    labelText: 'Server address',
                    hintText: 'meow.example.home.arpa',
                    errorText: widget.serverConfig.error,
                  ),
                ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: loading ? null : _connect,
                  child: Text(loading ? 'Connecting…' : 'Continue'),
                ),
                const SizedBox(height: 16),
                Text(
                  'You can change this later on the sign-in screen.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall!
                      .copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}
