import 'package:flutter/material.dart';
import 'package:meowgram_client/src/services/chat_websocket_service.dart';

class ConnectionBadge extends StatelessWidget {
  final SocketStatus status;

  /// Only the icon, with the label as its tooltip.
  final bool compact;

  const ConnectionBadge({
    super.key,
    required this.status,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final (color, label, icon) = switch (status) {
      SocketStatus.connected => (
          Colors.greenAccent.shade700,
          'Connected',
          Icons.check_circle_rounded,
        ),
      SocketStatus.connecting => (
          Colors.amber.shade700,
          'Connecting...',
          Icons.sync_rounded,
        ),
      SocketStatus.error => (
          Colors.redAccent.shade700,
          'Connection Error',
          Icons.error_outline_rounded,
        ),
      SocketStatus.forbidden => (
          Colors.grey.shade600,
          'No access',
          Icons.block_rounded,
        ),
      SocketStatus.disconnected => (
          Colors.grey.shade600,
          'Disconnected',
          Icons.pause_circle_outline_rounded,
        ),
    };

    if (compact) {
      return Tooltip(message: label, child: Icon(icon, size: 18, color: color));
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withValues(alpha: 0.35), width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: color,
                fontSize: 12,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.2,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
