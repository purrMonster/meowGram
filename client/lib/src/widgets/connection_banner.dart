import 'dart:async';

import 'package:flutter/material.dart';

/// Says that the chat is not connected, once that has lasted long enough to
/// matter. A short interruption shows nothing and moves nothing.
class ConnectionBanner extends StatefulWidget {
  static const Duration patience = Duration(seconds: 3);

  final bool isConnected;
  final VoidCallback onRetry;

  const ConnectionBanner({
    super.key,
    required this.isConnected,
    required this.onRetry,
  });

  @override
  State<ConnectionBanner> createState() => _ConnectionBannerState();
}

class _ConnectionBannerState extends State<ConnectionBanner> {
  Timer? _wait;
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    _update();
  }

  @override
  void didUpdateWidget(ConnectionBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    _update();
  }

  void _update() {
    if (widget.isConnected) {
      _wait?.cancel();
      _wait = null;
      _visible = false;
    } else {
      _wait ??= Timer(ConnectionBanner.patience, () {
        setState(() => _visible = true);
      });
    }
  }

  @override
  void dispose() {
    _wait?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Semantics(
      liveRegion: true,
      container: true,
      child: Container(
        color: theme.colorScheme.surfaceContainerHigh,
        padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
        child: Row(
          children: [
            Icon(
              Icons.cloud_off_rounded,
              size: 20,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Not connected. You can still read what’s on this device.',
                style: theme.textTheme.bodySmall,
              ),
            ),
            TextButton(onPressed: widget.onRetry, child: const Text('Retry')),
          ],
        ),
      ),
    );
  }
}
