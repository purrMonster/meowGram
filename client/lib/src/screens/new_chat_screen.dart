import 'package:flutter/material.dart';
import 'package:meowgram_client/src/models/conversation.dart';
import 'package:meowgram_client/src/services/conversation_api.dart';
import 'package:meowgram_client/src/services/conversations_controller.dart';
import 'package:meowgram_client/src/theme/app_theme.dart';
import 'package:meowgram_client/src/widgets/people_picker.dart';

/// Picks people and bots, and starts a chat with them.
///
/// Without a name this reopens the existing chat with exactly the same people.
/// With a name it always makes a new group.
class NewChatScreen extends StatefulWidget {
  final ConversationsController conversations;
  final String? currentSub;

  const NewChatScreen({
    super.key,
    required this.conversations,
    this.currentSub,
  });

  @override
  State<NewChatScreen> createState() => _NewChatScreenState();
}

class _NewChatScreenState extends State<NewChatScreen> {
  final TextEditingController _name = TextEditingController();
  final Set<Principal> _selected = {};
  bool _busy = false;

  bool get _isNamed => _name.text.trim().isNotEmpty;

  Future<void> _start() async {
    setState(() => _busy = true);
    final started = await tryConversationRequest(
      context,
      () => widget.conversations.startChat(
        _selected.toList(),
        name: _name.text,
      ),
    );
    if (!mounted) return;
    if (started) {
      Navigator.of(context).pop();
    } else {
      setState(() => _busy = false);
    }
  }

  void _toggle(Principal person) => setState(() {
        if (!_selected.remove(person)) _selected.add(person);
      });

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final chat = ChatColors.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('New chat'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton(
              onPressed: _selected.isEmpty || _busy ? null : _start,
              // The usual button colour is too close to the bar's.
              style: FilledButton.styleFrom(
                backgroundColor: chat.onHeader,
                foregroundColor: chat.header,
                disabledBackgroundColor: chat.onHeader.withValues(alpha: 0.12),
                disabledForegroundColor: chat.onHeaderMuted,
                minimumSize: const Size(48, 44),
              ),
              child: Text(_isNamed ? 'Create group' : 'Start chat'),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                  child: TextField(
                    controller: _name,
                    maxLength: ConversationApi.maxNameLength,
                    decoration: const InputDecoration(
                      labelText: 'Group name (optional)',
                      helperText:
                          'Without a name, you go back to your existing chat with the same people.',
                      helperMaxLines: 2,
                      counterText: '',
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                if (_selected.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Wrap(
                        spacing: 8,
                        children: [
                          for (final person in _selected)
                            InputChip(
                              label: Text(person.displayName),
                              onDeleted: () => _toggle(person),
                            ),
                        ],
                      ),
                    ),
                  ),
                Expanded(
                  child: PeoplePicker(
                    api: widget.conversations.api,
                    selected: _selected,
                    exclude: (p) => p.isSelf(widget.currentSub),
                    onTap: _toggle,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
