import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:meowgram_client/src/models/conversation.dart';
import 'package:meowgram_client/src/services/conversation_api.dart';
import 'package:meowgram_client/src/services/conversations_controller.dart';
import 'package:meowgram_client/src/theme/cats.dart';
import 'package:meowgram_client/src/widgets/cat.dart';
import 'package:meowgram_client/src/widgets/glass.dart';
import 'package:meowgram_client/src/widgets/people_picker.dart';
import 'package:meowgram_client/src/widgets/scrolling.dart';

/// Mute and light for any conversation; name, members and leaving for a group. Every
/// member may change a group.
class ConversationDetailsScreen extends StatefulWidget {
  final ConversationsController conversations;
  final String? channelId;
  final String? currentSub;

  /// Called after leaving the group.
  final VoidCallback? onLeft;

  const ConversationDetailsScreen({
    super.key,
    required this.conversations,
    required this.channelId,
    this.currentSub,
    this.onLeft,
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
    // Or the keyboard comes back with every change.
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _busy = true);
    final done = await tryConversationRequest(context, request);
    if (!mounted) return done;
    setState(() => _busy = false);
    return done;
  }

  Future<void> _rename() async {
    await _run(() => _conversations.rename(widget.channelId!, _name.text));
  }

  Future<void> _add() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final members = {...?_members};
    final person = await Navigator.of(context).push(
      MaterialPageRoute<Principal>(
        builder: (context) => CatCoats(
          book: _conversations.coats,
          child: LitPage(
            title: 'Add to group',
            body: Center(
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
    if (!left) return;
    widget.onLeft?.call();
    if (mounted) Navigator.of(context).pop();
  }

  Future<bool> _confirm(String title, String text, String action) async {
    FocusManager.instance.primaryFocus?.unfocus();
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
        final coats = _conversations.coats;
        return CatCoats(
          book: coats,
          child: LitPage(
            light: conversation == null
                ? ChatLight.home
                : _conversations
                    .lightOf(widget.channelId)
                    .resolve(conversation, widget.currentSub, coats),
            body: conversation == null
                ? const Center(child: Text('You’re no longer in this group.'))
                : _buildSettings(conversation),
          ),
        );
      },
    );
  }

  Widget _buildSettings(Conversation conversation) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final edge = MediaQuery.viewPaddingOf(context);
    return PageScrollbar(
      child: ListView(
        primary: true,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: EdgeInsets.fromLTRB(
          16 + edge.left,
          0,
          16 + edge.right,
          bottomPadding(context) + MediaQuery.viewInsetsOf(context).bottom,
        ),
        children: [
          for (final part in [
            _buildFaces(conversation),
            const SizedBox(height: 8),
            Text(
              conversation.title(widget.currentSub),
              textAlign: TextAlign.center,
              style: theme.textTheme.headlineMedium,
            ),
            const SizedBox(height: 20),
            GroupedCard(
              children: [
                if (!conversation.isLounge) _buildName(conversation),
                SwitchListTile.adaptive(
                  title: const Text('Mute alerts'),
                  subtitle: const Text('Unread messages are still counted.'),
                  value: conversation.muted,
                  onChanged: _busy
                      ? null
                      : (muted) => _run(
                            () => _conversations.setMuted(
                              widget.channelId,
                              muted,
                            ),
                          ),
                ),
                _LightPicker(
                  selected: _conversations.lightOf(widget.channelId),
                  own: ChatLight.cats.resolve(
                    conversation,
                    widget.currentSub,
                    _conversations.coats,
                  ),
                  isLounge: conversation.isLounge,
                  onSelected: (light) =>
                      _conversations.setLight(widget.channelId, light),
                ),
              ],
            ),
            if (!conversation.isLounge) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
                child: Semantics(
                  header: true,
                  child: Text(
                    switch (_members?.length ?? conversation.memberCount) {
                      1 => '1 member',
                      final count => '$count members',
                    },
                    style: theme.textTheme.titleSmall!
                        .copyWith(color: colors.onSurfaceVariant),
                  ),
                ),
              ),
              GroupedCard(children: _buildMembers()),
              const SizedBox(height: 20),
              GroupedCard(
                children: [
                  ListTile(
                    title: Text(
                      'Leave group',
                      style: theme.textTheme.bodyLarge!
                          .copyWith(color: colors.error),
                    ),
                    onTap: _busy ? null : _leave,
                  ),
                ],
              ),
            ],
          ])
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: SizedBox(width: double.infinity, child: part),
              ),
            ),
        ],
      ),
    );
  }

  /// Up to three members side by side, the person themselves in the middle.
  Widget _buildFaces(Conversation conversation) {
    final all = _members ?? conversation.members;
    final me = all.where((m) => m.isSelf(widget.currentSub)).take(1);
    final others = all.where((m) => !m.isSelf(widget.currentSub));
    return ExcludeSemantics(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (final cat in [...others.take(1), ...me, ...others.skip(1).take(1)])
            CatOf(cat, size: cat.isSelf(widget.currentSub) ? 84 : 70),
          if (all.isEmpty)
            CatOf(
              Principal(kind: 'human', id: widget.currentSub ?? ''),
              size: 84,
            ),
        ],
      ),
    );
  }

  Widget _buildName(Conversation conversation) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 8, 10),
        child: ValueListenableBuilder(
          valueListenable: _name,
          builder: (context, value, _) {
            final changed = value.text.trim() != (conversation.name ?? '');
            return TextField(
              controller: _name,
              maxLength: ConversationApi.maxNameLength,
              textCapitalization: TextCapitalization.sentences,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                labelText: 'Group name',
                helperText: 'Leave empty to show the members instead.',
                counterText: '',
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(vertical: 6),
                suffixIcon: changed
                    ? IconButton(
                        icon: const Icon(Icons.check_rounded),
                        tooltip: 'Save name',
                        color: Theme.of(context).colorScheme.primary,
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
      );

  List<Widget> _buildMembers() {
    final accent = Theme.of(context).colorScheme.primary;
    if (_error != null) {
      return [
        ListTile(
          title: Text(_error!),
          trailing: TextButton(
            onPressed: _loadMembers,
            child: const Text('Retry'),
          ),
        ),
      ];
    }
    if (_members == null) {
      return const [
        Center(
          child: Padding(
            padding: EdgeInsets.all(16),
            child: CircularProgressIndicator(),
          ),
        ),
      ];
    }
    return [
      for (final person in _members!)
        ListTile(
          leading: CatOf(person, size: 36),
          title: Text(
            person.isSelf(widget.currentSub)
                ? '${person.displayName} (you)'
                : person.displayName,
          ),
          contentPadding: const EdgeInsets.only(left: 16, right: 8),
          trailing: person.isSelf(widget.currentSub)
              ? null
              : IconButton(
                  icon: const Icon(Icons.person_remove_outlined),
                  tooltip: 'Remove ${person.displayName}',
                  onPressed: _busy ? null : () => _remove(person),
                ),
        ),
      ListTile(
        leading: SizedBox(
          width: 36,
          child: Icon(Icons.person_add_alt_rounded, color: accent),
        ),
        title: Text('Add someone', style: TextStyle(color: accent)),
        onTap: _busy ? null : _add,
      ),
    ];
  }
}

/// The colours behind the messages. Only this device changes.
class _LightPicker extends StatelessWidget {
  final ChatLight selected;

  /// What [ChatLight.cats] looks like here.
  final (Color, Color) own;
  final bool isLounge;
  final ValueChanged<ChatLight> onSelected;

  const _LightPicker({
    required this.selected,
    required this.own,
    required this.isLounge,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 10, 6),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text('Light', style: theme.listTileTheme.titleTextStyle),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final light in ChatLight.values)
                _swatch(
                  context,
                  light,
                  isLounge && light == ChatLight.cats
                      ? 'The lounge’s own'
                      : light.label,
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _swatch(BuildContext context, ChatLight light, String label) {
    final (from, to) = light.colors ?? own;
    final isSelected = light == selected;
    return Semantics(
      button: true,
      selected: isSelected,
      label: label,
      child: Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: InkResponse(
          radius: 26,
          onTap: () {
            HapticFeedback.selectionClick();
            onSelected(light);
          },
          child: Container(
            width: 48,
            height: 48,
            padding: const EdgeInsets.all(5),
            decoration: ShapeDecoration(
              shape: CircleBorder(
                side: isSelected
                    ? BorderSide(
                        color: Theme.of(context).colorScheme.primary,
                        width: 3,
                      )
                    : BorderSide.none,
              ),
            ),
            child: Center(
              child: Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [from, to],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
