import 'package:flutter/material.dart';

/// Bottom message composition bar with software keyboard awareness.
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
    // SafeArea already leaves out the home indicator while the keyboard is up.
    return ColoredBox(
      color: colors.surface,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (widget.onAttach != null)
                IconButton(
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  tooltip: 'Share photos or videos',
                  color: colors.primary,
                  onPressed: widget.onAttach,
                ),
              const SizedBox(width: 4),
              Expanded(
                child: TextField(
                  controller: _controller,
                  focusNode: _focusNode,
                  autofocus: widget.autofocus,
                  minLines: 1,
                  maxLines: 5,
                  textCapitalization: TextCapitalization.sentences,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _submit(),
                  style: theme.textTheme.bodyLarge,
                  decoration: InputDecoration(
                    hintText: widget.isConnected
                        ? 'Message ${widget.place}'
                        : 'Not connected. Drafts are kept.',
                    hintMaxLines: 1,
                    filled: true,
                    fillColor: colors.surfaceContainer,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 13,
                    ),
                    border: _outline(Colors.transparent),
                    enabledBorder: _outline(Colors.transparent),
                    focusedBorder: _outline(colors.primary),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(
                icon: const Icon(Icons.send_rounded, size: 22),
                tooltip: widget.isConnected ? 'Send message' : 'Reconnecting…',
                onPressed: _canSend && widget.isConnected ? _submit : null,
                style: IconButton.styleFrom(
                  disabledBackgroundColor: colors.surfaceContainer,
                  disabledForegroundColor: colors.outline,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static OutlineInputBorder _outline(Color color) => OutlineInputBorder(
        borderRadius: BorderRadius.circular(24),
        borderSide: BorderSide(color: color, width: 1.5),
      );
}
