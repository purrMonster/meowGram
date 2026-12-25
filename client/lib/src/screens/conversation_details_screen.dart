import 'dart:async';

import 'package:flutter/material.dart';
import 'package:meowgram_client/src/models/conversation.dart';
import 'package:meowgram_client/src/services/conversation_api.dart';
import 'package:meowgram_client/src/services/conversations_controller.dart';
import 'package:meowgram_client/src/widgets/people_picker.dart';

/// Mute for any conversation; name, members and leaving for a group. Every
/// member may change a group.
class ConversationDetailsScreen extends StatefulWidget {
  final ConversationsController conversations;
  final String? channelId;
  final String? currentSub;

  const ConversationDetailsScreen({
    super.key,
    required this.conversations,
    required this.channelId,
    this.currentSub,
  });

  @override
  State<ConversationDetailsScreen> createState() =>
      _ConversationDetailsScreenState();
}

class _ConversationDetailsScreenState extends State<ConversationDetailsScreen> {
  ConversationsController get _conversations => widget.conversations;

  late final TextEditingController _name =
      TextEditingController(text: _conversation?.name ?? '');
  List<Principal>? _members;
  String? _error;
  bool _busy = false;

  /// Null once the group is no longer listed.
  Conversation? get _conversation => _conversations.conversations
      .where((c) => c.channelId == widget.channelId)
      .firstOrNull;

  @override
  void initState() {
    super.initState();
    if (widget.channelId != null) unawaited(_loadMembers());
  }

  Future<void> _loadMembers() async {
    try {
      final members = await _conversations.api.members(widget.channelId!);
      if (!mounted) return;
      setState(() {
        _members = members;
        _error = null;
      });
    } on ConversationException catch (e) {
      if (mounted) setState(() => _error = e.message);
      if (e.isForbidden) unawaited(_conversations.refresh());
    }
  }

  /// One change at a time; the members shown are re-read afterwards.
  Future<bool> _run(Future<void> Function() request) async {
    setState(() => _busy = true);
    final done = await tryConversationRequest(context, request);
    if (!mounted) return done;
    setState(() => _busy = false);
    return done;
  }

  Future<void> _rename() async {
    FocusScope.of(context).unfocus();
    await _run(() => _conversations.rename(widget.channelId!, _name.text));
  }

  Future<void> _add() async {
    final members = {...?_members};
    final person = await Navigator.of(context).push(
      MaterialPageRoute<Principal>(
        builder: (context) => Scaffold(
          appBar: AppBar(title: const Text('Add to group')),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: PeoplePicker(
                  api: _conversations.api,
                  exclude: members.contains,
                  onTap: (person) => Navigator.of(context).pop(person),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (person == null || !mounted) return;
    final add = await _confirm(
      'Add ${person.displayName}?',
      'They will be able to read everything already said in this group.',
      'Add',
    );
    if (!add) return;
    await _run(() => _conversations.addMember(widget.channelId!, person));
    if (mounted) await _loadMembers();
  }

  Future<void> _remove(Principal person) async {
    if (!await _confirm(
      'Remove ${person.displayName}?',
      'They lose access at once. Messages already on their devices can’t be '
          'taken back.',
      'Remove',
    )) {
      return;
    }
    await _run(() => _conversations.removeMember(widget.channelId!, person));
    if (mounted) await _loadMembers();
  }

  Future<void> _leave() async {
    final lastPerson = _members?.where((m) => !m.isBot).length == 1;
    if (!await _confirm(
      'Leave this group?',
      lastPerson
          ? 'You are the last person in it. Nobody will be able to open it '
              'again.'
          : 'Only a member can add you back.',
      'Leave',
    )) {
      return;
    }
    final left = await _run(() => _conversations.leave(widget.channelId!));
    if (left && mounted) Navigator.of(context).pop();
  }

  Future<bool> _confirm(String title, String text, String action) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(action),
          ),
        ],
      ),
    );
    return (confirmed ?? false) && mounted;
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _conversations,
      builder: (context, _) {
        final conversation = _conversation;
        return Scaffold(
          appBar: AppBar(
            title: Text(
              conversation == null
                  ? 'Group'
                  : conversation.title(widget.currentSub),
            ),
          ),
          body: SafeArea(
            bottom: false,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: conversation == null
                    ? const Text('You’re no longer in this group.')
                    : _buildSettings(conversation),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSettings(Conversation conversation) {
    final colors = Theme.of(context).colorScheme;
    return ListView(
      padding: EdgeInsets.only(
        top: 12,
        bottom: 12 + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        SwitchListTile(
          secondary: const Icon(Icons.notifications_off_outlined),
          title: const Text('Mute alerts'),
          subtitle: const Text('Unread messages are still counted.'),
          value: conversation.muted,
          onChanged: _busy
              ? null
              : (muted) => _run(
                    () => _conversations.setMuted(widget.channelId, muted),
                  ),
        ),
        if (!conversation.isLounge) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
            child: ValueListenableBuilder(
              valueListenable: _name,
              builder: (context, value, _) {
                final changed =
                    value.text.trim() != (conversation.name ?? '');
                return TextField(
                  controller: _name,
                  maxLength: ConversationApi.maxNameLength,
                  decoration: InputDecoration(
                    labelText: 'Group name',
                    helperText: 'Leave empty to show the members instead.',
                    counterText: '',
                    suffixIcon: changed
                        ? IconButton(
                            icon: const Icon(Icons.check_rounded),
                            tooltip: 'Save name',
                            onPressed: _busy ? null : _rename,
                          )
                        : null,
                  ),
                  onSubmitted: (_) {
                    if (changed && !_busy) _rename();
                  },
                );
              },
            ),
          ),
          ListTile(
            title: Text(
              'Members',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            trailing: TextButton.icon(
              icon: const Icon(Icons.person_add_alt_rounded, size: 20),
              label: const Text('Add'),
              onPressed: _busy || _members == null ? null : _add,
            ),
          ),
          if (_error != null)
            ListTile(
              title: Text(_error!),
              trailing: TextButton(
                onPressed: _loadMembers,
                child: const Text('Retry'),
              ),
            )
          else if (_members == null)
            const Center(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: CircularProgressIndicator(),
              ),
            )
          else
            for (final person in _members!)
              ListTile(
                leading: PrincipalAvatar(person),
                title: Text(
                  person.isSelf(widget.currentSub)
                      ? '${person.displayName} (you)'
                      : person.displayName,
                ),
                trailing: person.isSelf(widget.currentSub)
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.person_remove_outlined),
                        tooltip: 'Remove ${person.displayName}',
                        onPressed: _busy ? null : () => _remove(person),
                      ),
              ),
          const Divider(height: 25),
          ListTile(
            leading: Icon(Icons.logout_rounded, color: colors.error),
            title: Text(
              'Leave group',
              style: Theme.of(context)
                  .textTheme
                  .bodyLarge!
                  .copyWith(color: colors.error),
            ),
            onTap: _busy ? null : _leave,
          ),
        ],
      ],
    );
  }
}
