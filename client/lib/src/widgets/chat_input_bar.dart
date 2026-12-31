import 'package:flutter/material.dart';
import 'package:meowgram_client/src/widgets/glass.dart';

/// The box to write in, floating over the messages.
///
/// Sending clears the box and keeps the cursor in it.
class ChatInputBar extends StatefulWidget {
  final ValueChanged<String> onSendMessage;
  final bool isConnected;
  final VoidCallback? onSendPressed;

  /// Holds the text, for callers that keep drafts. The caller disposes it.
  final TextEditingController? controller;

  /// Puts the cursor in the box when the chat opens. For screens with a real
  /// keyboard only: on a phone it would cover the chat with the software one.
  final bool autofocus;

  /// Opens the choice of photos and videos; null hides the button.
  final VoidCallback? onAttach;

  /// Who the message goes to, for the hint.
  final String place;

  const ChatInputBar({
    super.key,
    required this.onSendMessage,
    this.isConnected = true,
    this.onSendPressed,
    this.controller,
    this.place = 'the lounge',
    this.autofocus = false,
    this.onAttach,
  });

  @override
  State<ChatInputBar> createState() => _ChatInputBarState();
}

class _ChatInputBarState extends State<ChatInputBar> {
  late final TextEditingController _controller =
      widget.controller ?? TextEditingController();
  final FocusNode _focusNode = FocusNode();
  bool _canSend = false;

  @override
  void initState() {
    super.initState();
    _canSend = _controller.text.trim().isNotEmpty;
    _controller.addListener(_onTextChanged);
  }

  void _onTextChanged() {
    final hasText = _controller.text.trim().isNotEmpty;
    if (hasText != _canSend) {
      setState(() {
        _canSend = hasText;
      });
    }
  }

  void _submit() {
    final text = _controller.text.trim();
    if (text.isEmpty || !widget.isConnected) return;

    widget.onSendMessage(text);
    _controller.clear();
    widget.onSendPressed?.call();

    // Ready for the next message.
    _focusNode.requestFocus();
  }

  @override
  void dispose() {
    _controller.removeListener(_onTextChanged);
    if (widget.controller == null) _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return GlassPanel(
      radius: 28,
      child: Padding(
        padding: const EdgeInsets.all(5),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (widget.onAttach != null)
              IconButton(
                icon: const Icon(Icons.image_outlined),
                tooltip: 'Share photos or videos',
                color: colors.primary,
                onPressed: widget.onAttach,
                style: _small,
              )
            else
              const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: _controller,
                focusNode: _focusNode,
                autofocus: widget.autofocus,
                minLines: 1,
                maxLines: 5,
                // Blinks without fading. The fade iPhones have draws a new
                // frame all the time while the box is open, and in a browser
                // each one is the whole page.
                cursorOpacityAnimates: false,
                textCapitalization: TextCapitalization.sentences,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _submit(),
                style: theme.textTheme.bodyLarge,
                decoration: InputDecoration(
                  hintText: widget.isConnected
                      ? 'Message ${widget.place}'
                      : 'Not connected. Drafts are kept.',
                  hintMaxLines: 1,
                  isDense: true,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 11),
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                ),
              ),
            ),
            const SizedBox(width: 6),
            IconButton.filled(
              icon: const Icon(Icons.arrow_upward_rounded),
              tooltip: widget.isConnected ? 'Send message' : 'Reconnecting…',
              onPressed: _canSend && widget.isConnected ? _submit : null,
              style: _small.copyWith(
                backgroundColor: WidgetStateProperty.resolveWith(
                  (states) => states.contains(WidgetState.disabled)
                      ? colors.primary.withValues(alpha: 0.16)
                      : colors.primary,
                ),
                foregroundColor: WidgetStateProperty.resolveWith(
                  (states) => states.contains(WidgetState.disabled)
                      ? colors.onSurfaceVariant
                      : colors.onPrimary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static final ButtonStyle _small = IconButton.styleFrom(
    minimumSize: const Size(44, 44),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  );
}
