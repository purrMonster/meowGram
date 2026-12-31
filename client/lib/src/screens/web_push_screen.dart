import 'dart:async';

import 'package:flutter/material.dart';
import 'package:meowgram_client/src/push/web_push_controller.dart';
import 'package:meowgram_client/src/widgets/glass.dart';
import 'package:meowgram_client/src/widgets/scrolling.dart';

/// Turns notifications on for this browser or Home Screen app.
class WebPushScreen extends StatelessWidget {
  final WebPushController controller;

  /// Opens the ntfy steps, when the server offers ntfy too.
  final VoidCallback? onUseNtfy;

  const WebPushScreen({super.key, required this.controller, this.onUseNtfy});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = theme.textTheme;
    final muted =
        text.bodyMedium!.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return LitPage(
      title: 'Alerts',
      body: SafeArea(
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: ListenableBuilder(
              listenable: controller,
              builder: (context, _) => ListView(
                padding: EdgeInsets.fromLTRB(
                  20,
                  24,
                  20,
                  bottomPadding(context, minimum: 32),
                ),
                children: [
                  Text(
                    'Get a notification on this device when someone writes to '
                    'you and you haven’t read it. It shows who wrote and the '
                    'start of the message, also on the lock screen. Tapping '
                    'it opens the chat.',
                    style: text.bodyLarge,
                  ),
                  const SizedBox(height: 28),
                  ..._body(context, text, muted),
                  if (onUseNtfy != null) ...[
                    const SizedBox(height: 40),
                    Text('Another way', style: text.titleMedium),
                    const SizedBox(height: 4),
                    Text(
                      'The free ntfy app brings alerts to a phone without '
                      'meowGram on its Home Screen.',
                      style: muted,
                    ),
                    const SizedBox(height: 12),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton(
                        onPressed: onUseNtfy,
                        child: const Text('Set up ntfy instead'),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _body(BuildContext context, TextTheme text, TextStyle muted) {
    final error = controller.error;
    final status = switch (controller.state) {
      WebPushState.unsupported => [
          Text('This browser can’t show notifications from meowGram.',
              style: text.bodyLarge),
        ],
      WebPushState.homeScreenFirst => [
          Text('Add meowGram to your Home Screen first',
              style: text.titleMedium),
          const SizedBox(height: 4),
          Text(
            'On an iPhone or iPad, notifications work only in the Home Screen '
            'app. In Safari, tap Share, then Add to Home Screen. Open meowGram '
            'from there and come back here.',
            style: muted,
          ),
        ],
      WebPushState.blocked => [
          Text('Notifications are blocked', style: text.titleMedium),
          const SizedBox(height: 4),
          Text(
            'Allow notifications for meowGram in your device’s or browser’s '
            'settings, then come back here.',
            style: muted,
          ),
        ],
      WebPushState.off || WebPushState.working => [
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton(
              onPressed: controller.state == WebPushState.working
                  ? null
                  : () => unawaited(controller.turnOn()),
              child: Text(controller.state == WebPushState.working
                  ? 'Turning on…'
                  : 'Turn on notifications'),
            ),
          ),
          const SizedBox(height: 8),
          Text('Your device will ask you to allow them.', style: muted),
        ],
      WebPushState.on => [
          Row(children: [
            Icon(Icons.notifications_active_outlined,
                color: Theme.of(context).colorScheme.primary),
            const SizedBox(width: 12),
            Expanded(
              child: Text('Notifications are on for this device.',
                  style: text.bodyLarge),
            ),
          ]),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(
              onPressed: () => unawaited(controller.turnOff()),
              child: const Text('Turn off'),
            ),
          ),
          const SizedBox(height: 8),
          Text('To silence one chat, open its settings and mute it.',
              style: muted),
        ],
    };
    return [
      ...status,
      if (error != null) ...[
        const SizedBox(height: 12),
        Semantics(
          liveRegion: true,
          child: Text(
            error,
            style: text.bodyMedium!
                .copyWith(color: Theme.of(context).colorScheme.error),
          ),
        ),
      ],
    ];
  }
}
