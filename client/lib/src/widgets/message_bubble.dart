import 'dart:math';

import 'package:flutter/material.dart';
import 'package:meowgram_client/src/media/media_service.dart';
import 'package:meowgram_client/src/models/chat_message.dart';
import 'package:meowgram_client/src/theme/app_theme.dart';
import 'package:meowgram_client/src/widgets/media_tile.dart';

/// One entry of the timeline: a message, a notice such as someone joining, or
/// an error from the server.
class MessageBubble extends StatelessWidget {
  final ChatMessage message;
  final String? currentSub;

  /// Loads photos and videos. Without it they appear as text.
  final MediaService? media;

  /// Whether this is the first or last of several messages one person sent in
  /// a row. Only the first carries the name.
  final bool startsRun;
  final bool endsRun;

  const MessageBubble({
    super.key,
    required this.message,
    this.currentSub,
    this.media,
    this.startsRun = true,
    this.endsRun = true,
  });

  @override
  Widget build(BuildContext context) {
    if (message.isSystem || message.isError) return _notice(context);

    final text = Theme.of(context).textTheme;
    final chat = ChatColors.of(context);
    final colors = Theme.of(context).colorScheme;
    final isSelf = message.isFromSelf(currentSub);
    final name = isSelf
        ? 'You'
        : (message.username != null && message.username!.isNotEmpty
            ? '@${message.username}'
            : (message.senderId != null ? '@${message.senderId}' : 'Guest'));
    final shared = media == null ? null : message.media;
    final words = shared?.caption ?? message.textContent;
    final foreground = isSelf ? chat.onOwnBubble : colors.onSurface;

    const round = Radius.circular(Corners.bubble);
    final tail = endsRun ? const Radius.circular(5) : round;

    return Align(
      alignment: isSelf ? Alignment.centerRight : Alignment.centerLeft,
      child: Padding(
        padding: EdgeInsets.only(top: startsRun ? 10 : 2),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: min(MediaQuery.sizeOf(context).width * 0.8, 520),
          ),
          child: Column(
            crossAxisAlignment:
                isSelf ? CrossAxisAlignment.end : CrossAxisAlignment.start,
            children: [
              if (!isSelf && startsRun)
                Padding(
                  padding: const EdgeInsets.only(left: 12, bottom: 4),
                  child: Text(
                    message.senderKind == 'bot' ? '$name · Bot' : name,
                    style: text.labelMedium!.copyWith(
                      fontWeight: FontWeight.w600,
                      color: colors.primary,
                    ),
                  ),
                ),
              Container(
                padding: shared != null
                    ? const EdgeInsets.fromLTRB(4, 4, 4, 8)
                    : const EdgeInsets.fromLTRB(14, 9, 14, 8),
                decoration: BoxDecoration(
                  color: isSelf ? chat.ownBubble : chat.peerBubble,
                  borderRadius: BorderRadius.only(
                    topLeft: round,
                    topRight: round,
                    bottomLeft: isSelf ? round : tail,
                    bottomRight: isSelf ? tail : round,
                  ),
                ),
                child: Column(
                  crossAxisAlignment:
                      isSelf ? CrossAxisAlignment.end : CrossAxisAlignment.start,
                  children: [
                    if (shared != null) ...[
                      MediaTile(message: message, media: media!, sender: name),
                      if (words.isNotEmpty) const SizedBox(height: 8),
                    ],
                    if (words.isNotEmpty)
                      Padding(
                        padding: _besidePicture(shared != null),
                        // Selectable, and read aloud by screen readers.
                        child: SelectionArea(
                          child: Text(
                            words,
                            style: text.bodyLarge!.copyWith(color: foreground),
                          ),
                        ),
                      ),
                    const SizedBox(height: 2),
                    Padding(
                      padding: _besidePicture(shared != null),
                      child: Text(
                        message.formattedTime,
                        style: text.labelSmall!.copyWith(
                          color: isSelf
                              ? chat.ownBubbleMuted
                              : colors.onSurfaceVariant,
                          fontFeatures: AppTheme.tabular,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Text under a picture keeps clear of the bubble's corners.
  static EdgeInsets _besidePicture(bool hasPicture) =>
      EdgeInsets.symmetric(horizontal: hasPicture ? 10 : 0);

  Widget _notice(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final error = message.isError;
    return Center(
      child: Container(
        margin: const EdgeInsets.fromLTRB(24, 12, 24, 4),
        padding: error
            ? const EdgeInsets.symmetric(horizontal: 14, vertical: 10)
            : EdgeInsets.zero,
        decoration: error
            ? BoxDecoration(
                color: colors.errorContainer,
                borderRadius: BorderRadius.circular(Corners.control),
              )
            : null,
        child: Text(
          message.textContent,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall!.copyWith(
            color: error ? colors.onErrorContainer : colors.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
