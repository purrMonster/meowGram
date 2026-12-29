import 'dart:math';

import 'package:flutter/material.dart';
import 'package:meowgram_client/src/media/media_service.dart';
import 'package:meowgram_client/src/models/chat_message.dart';
import 'package:meowgram_client/src/models/conversation.dart';
import 'package:meowgram_client/src/theme/app_theme.dart';
import 'package:meowgram_client/src/theme/cats.dart';
import 'package:meowgram_client/src/widgets/cat.dart';
import 'package:meowgram_client/src/widgets/media_tile.dart';

/// One entry of the timeline: a message, a notice such as someone joining, or
/// an error from the server.
class MessageBubble extends StatelessWidget {
  final ChatMessage message;
  final String? currentSub;

  /// Loads photos and videos. Without it they appear as text.
  final MediaService? media;

  /// Whether this is the first or last of several messages one person sent in
  /// a row. The first has ears, and the last has the name and time below it.
  final bool startsRun;
  final bool endsRun;

  /// Off in a chat of two, where the name says nothing new.
  final bool showName;

  const MessageBubble({
    super.key,
    required this.message,
    this.currentSub,
    this.media,
    this.startsRun = true,
    this.endsRun = true,
    this.showName = true,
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
        : [message.username, message.senderId]
            .firstWhere((n) => n != null && n.isNotEmpty, orElse: () => 'Guest')!;
    final shared = media == null ? null : message.media;
    final words = shared?.caption ?? message.textContent;
    final foreground = isSelf ? chat.onOwnBubble : colors.onSurface;
    final color = isSelf
        ? chat.ownBubble
        : CatCoats.of(
            context,
            Principal(
              kind: message.senderKind,
              id: message.senderId ?? '',
              label: name,
            ),
          ).bubbleFor(colors.brightness);

    const round = Radius.circular(Corners.bubble);
    final tail = endsRun ? const Radius.circular(Corners.tail) : round;
    final below = [
      if (!isSelf && showName) ...[name, if (message.senderKind == 'bot') 'Bot'],
      message.formattedTime,
    ].join(' · ');

    return Align(
      alignment: isSelf ? Alignment.centerRight : Alignment.centerLeft,
      child: Padding(
        // Room for the ears.
        padding: EdgeInsets.only(top: startsRun ? 18 : 3),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: 84,
            maxWidth: min(MediaQuery.sizeOf(context).width * 0.78, 480),
          ),
          child: Column(
            crossAxisAlignment:
                isSelf ? CrossAxisAlignment.end : CrossAxisAlignment.start,
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  if (startsRun)
                    Positioned(
                      top: -13,
                      left: isSelf ? null : 12,
                      right: isSelf ? 12 : null,
                      child: CatEars(color: color, inner: chat.innerEar),
                    ),
                  Container(
                    constraints: const BoxConstraints(minWidth: 84),
                    padding: shared != null
                        ? EdgeInsets.fromLTRB(4, 4, 4, words.isEmpty ? 4 : 9)
                        : const EdgeInsets.symmetric(
                            horizontal: 15,
                            vertical: 9,
                          ),
                    decoration: BoxDecoration(
                      color: color,
                      borderRadius: BorderRadius.only(
                        topLeft: round,
                        topRight: round,
                        bottomLeft: isSelf ? round : tail,
                        bottomRight: isSelf ? tail : round,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (shared != null) ...[
                          MediaTile(
                            message: message,
                            media: media!,
                            sender: name,
                          ),
                          if (words.isNotEmpty) const SizedBox(height: 8),
                        ],
                        if (words.isNotEmpty)
                          Padding(
                            padding: _besidePicture(shared != null),
                            // Selectable, and read aloud by screen readers.
                            child: SelectionArea(
                              child: Text(
                                words,
                                style: text.bodyLarge!
                                    .copyWith(color: foreground),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              if (endsRun)
                Padding(
                  padding: const EdgeInsets.fromLTRB(6, 4, 6, 0),
                  child: Text(
                    below,
                    style: text.labelSmall!
                        .copyWith(color: colors.onSurfaceVariant),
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
        margin: const EdgeInsets.fromLTRB(24, 16, 24, 0),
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
