import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:meowgram_client/src/auth/auth_controller.dart';
import 'package:meowgram_client/src/bloc/chat_bloc.dart';
import 'package:meowgram_client/src/models/conversation.dart';
import 'package:meowgram_client/src/services/chat_websocket_service.dart';
import 'package:meowgram_client/src/theme/app_theme.dart';
import 'package:meowgram_client/src/theme/cats.dart';
import 'package:meowgram_client/src/util/dates.dart';
import 'package:meowgram_client/src/widgets/cat.dart';
import 'package:meowgram_client/src/widgets/glass.dart';
import 'package:meowgram_client/src/widgets/scrolling.dart';

/// Every conversation with its last message: the lounge as a card, then the
/// others. A glass column beside the chat on wide screens, and the first screen
/// on phones ([isPage]).
class Sidebar extends StatelessWidget {
  static const double width = 360;

  final AuthController authController;
  final List<Conversation> conversations;
  final String? selectedChannel;
  final ValueChanged<String?>? onSelected;

  /// Null hides the button (the server has no groups).
  final VoidCallback? onNewChat;

  /// Null hides the button (the server sends no alerts).
  final VoidCallback? onAlerts;

  /// Null hides the button (not an Apple device, or no photos on the server).
  final VoidCallback? onShareMenu;

  /// The list and badges are from before the connection was lost.
  final bool isStale;
  final VoidCallback? onLogoutPressed;

  /// Who is in the lounge. Taken from the [ChatBloc] while it is on the lounge.
  final List<UserPresence>? activeUsers;

  /// The newest message of a conversation.
  final ChatMessage? Function(String? channelId)? latest;
  final bool isPage;

  const Sidebar({
    super.key,
    required this.authController,
    this.conversations = const [Conversation()],
    this.selectedChannel,
    this.onSelected,
    this.onNewChat,
    this.onAlerts,
    this.onShareMenu,
    this.isStale = false,
    this.onLogoutPressed,
    this.activeUsers,
    this.latest,
    this.isPage = false,
  });

  String get _username => authController.userProfile?.username ?? 'Whiskers';
  String get _sub => authController.userProfile?.sub ?? '';
  Principal get _me => Principal(kind: 'human', id: _sub, label: _username);

  void _signOut() => (onLogoutPressed ?? authController.logout)();

  /// Null when it isn't known, because another conversation is connected.
  List<UserPresence>? _here(BuildContext context) {
    if (activeUsers != null) return activeUsers;
    if (selectedChannel != null) return null;
    try {
      final state = context.watch<ChatBloc>().state;
      return state.isConnected && !state.isPresenceLoading
          ? state.activeUsers
          : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) =>
      isPage ? _page(context) : _panel(context);

  Widget _page(BuildContext context) {
    final inset = MediaQuery.viewPaddingOf(context);
    return AmbientLight(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: Stack(
          children: [
            _list(
              context,
              EdgeInsets.only(
                top: inset.top,
                // The last row can be scrolled clear of the button.
                bottom: bottomPadding(context) + 80,
              ),
            ),
            const TopFade(),
          ],
        ),
        floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
        floatingActionButton: onNewChat == null
            ? null
            : GlassPanel(
                radius: 32,
                child: Tooltip(
                  message: 'New chat',
                  child: InkWell(
                    onTap: onNewChat,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 22, 16),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.add_rounded,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              'New chat',
                              style: Theme.of(context).textTheme.labelLarge,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
      ),
    );
  }

  Widget _panel(BuildContext context) {
    return SafeArea(
      minimum: const EdgeInsets.all(14),
      right: false,
      child: SizedBox(
        width: width,
        child: GlassPanel(
          radius: 28,
          child: Column(
            children: [
              Expanded(
                // The chat beside it scrolls on its own.
                child: _OwnScroll(
                  child: _list(
                    context,
                    const EdgeInsets.fromLTRB(8, 12, 8, 12),
                  ),
                ),
              ),
              Divider(color: ChatColors.of(context).line),
              _account(context),
            ],
          ),
        ),
      ),
    );
  }

  Widget _list(BuildContext context, EdgeInsets padding) {
    final theme = Theme.of(context);
    final groups = conversations.where((c) => !c.isLounge).toList();
    final lounge = conversations.where((c) => c.isLounge).firstOrNull ??
        const Conversation();
    final last = latest?.call(null);
    final here = _here(context);
    return PageScrollbar(
      child: ListView(
        primary: true,
        padding: padding,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(isPage ? 16 : 12, 4, 8, 0),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 56),
              child: Row(
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        'Chats',
                        style: isPage
                            ? theme.textTheme.headlineLarge
                            : theme.textTheme.headlineMedium,
                      ),
                    ),
                  ),
                  if (isPage)
                    IconButton(
                      tooltip: 'Your account',
                      onPressed: () => _openAccount(context),
                      icon: CatOf(_me, size: 40),
                      padding: const EdgeInsets.all(4),
                    )
                  else if (onNewChat != null)
                    IconButton(
                      icon: const Icon(Icons.add_rounded),
                      tooltip: 'New chat',
                      color: theme.colorScheme.primary,
                      onPressed: onNewChat,
                    ),
                ],
              ),
            ),
          ),
          if (isStale)
            Padding(
              padding: EdgeInsets.symmetric(horizontal: isPage ? 16 : 12),
              child: Text(
                'Offline. These badges may be old.',
                style: theme.textTheme.bodySmall!
                    .copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ),
          Padding(
            padding: EdgeInsets.fromLTRB(
              isPage ? 16 : 4,
              30,
              isPage ? 16 : 4,
              10,
            ),
            child: LoungeCard(
              conversation: lounge,
              latest: last,
              me: _me,
              here: here,
              isSelected: !isPage && selectedChannel == null,
              onTap: () => onSelected?.call(null),
            ),
          ),
          for (final (i, conversation) in groups.indexed)
            ConversationTile(
              key: ValueKey(conversation.channelId),
              conversation: conversation,
              mySub: _sub,
              latest: latest?.call(conversation.channelId),
              isSelected:
                  !isPage && conversation.channelId == selectedChannel,
              hasLine: isPage && i < groups.length - 1,
              inset: isPage ? 16 : 8,
              onTap: () => onSelected?.call(conversation.channelId),
            ),
        ],
      ),
    );
  }

  Widget _account(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
      child: Row(
        children: [
          CatOf(_me, size: 38),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              _username,
              style: theme.textTheme.labelLarge,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (onAlerts != null)
            IconButton(
              icon: const Icon(Icons.notifications_outlined),
              tooltip: 'Set up alerts',
              color: muted,
              onPressed: onAlerts,
            ),
          if (onShareMenu != null)
            IconButton(
              icon: const Icon(Icons.ios_share_rounded),
              tooltip: 'Add to the share menu',
              color: muted,
              onPressed: onShareMenu,
            ),
          IconButton(
            icon: const Icon(Icons.logout_rounded),
            tooltip: 'Sign out',
            color: muted,
            onPressed: _signOut,
          ),
        ],
      ),
    );
  }

  /// The person's own cat opens this on phones.
  Future<void> _openAccount(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final coat = CatCoats.of(context, _me);
    return showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      showDragHandle: true,
      builder: (context) => SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(16, 0, 16, bottomPadding(context)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(child: CatFace(coat, size: 84)),
            const SizedBox(height: 8),
            Text(
              _username,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.headlineMedium,
            ),
            const SizedBox(height: 20),
            GroupedCard(
              children: [
                if (onAlerts != null)
                  ListTile(
                    leading: const Icon(Icons.notifications_outlined),
                    title: const Text('Set up alerts'),
                    onTap: () {
                      Navigator.of(context).pop();
                      onAlerts!();
                    },
                  ),
                if (onShareMenu != null)
                  ListTile(
                    leading: const Icon(Icons.ios_share_rounded),
                    title: const Text('Add to the share menu'),
                    onTap: () {
                      Navigator.of(context).pop();
                      onShareMenu!();
                    },
                  ),
                ListTile(
                  leading: Icon(Icons.logout_rounded, color: colors.error),
                  title: Text(
                    'Sign out',
                    style: TextStyle(color: colors.error),
                  ),
                  onTap: () {
                    Navigator.of(context).pop();
                    _signOut();
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Gives the list in the column a scroll position of its own.
class _OwnScroll extends StatefulWidget {
  final Widget child;

  const _OwnScroll({required this.child});

  @override
  State<_OwnScroll> createState() => _OwnScrollState();
}

class _OwnScrollState extends State<_OwnScroll> {
  final ScrollController _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      PrimaryScrollController(controller: _controller, child: widget.child);
}

/// "felix: See you at 9", "You: Photo", or null without a message.
String? _preview(ChatMessage? message, String mySub, {required bool named}) {
  if (message == null) return null;
  final media = message.media;
  final words = media == null
      ? message.textContent.replaceAll(RegExp(r'\s+'), ' ').trim()
      : media.caption.isNotEmpty
          ? media.caption
          : media.isVideo
              ? 'Video'
              : 'Photo';
  if (message.isFromSelf(mySub)) return 'You: $words';
  final name = message.username ?? '';
  return named && name.isNotEmpty ? '$name: $words' : words;
}

/// The mark for alerts turned off, and how many messages are unread.
class _Marks extends StatelessWidget {
  final Conversation conversation;
  final Color color;
  final Color onColor;
  final Color quiet;

  const _Marks(
    this.conversation, {
    required this.color,
    required this.onColor,
    required this.quiet,
  });

  @override
  Widget build(BuildContext context) {
    final unread = conversation.unreadCount;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (conversation.muted)
          Icon(
            Icons.notifications_off_outlined,
            size: 20,
            color: quiet,
            semanticLabel: 'Muted',
          ),
        if (unread > 0) ...[
          const SizedBox(width: 8),
          Badge(
            largeSize: 24,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            label: Text(
              unread > 99 ? '99+' : '$unread',
              semanticsLabel: '$unread unread',
            ),
            // A muted conversation still counts, but quietly.
            backgroundColor: conversation.muted ? quiet : color,
            textColor: conversation.muted
                ? Theme.of(context).colorScheme.surface
                : onColor,
          ),
        ],
      ],
    );
  }
}

/// The lounge, where everyone is: a card with ears, and the cats who are there
/// looking out of it.
class LoungeCard extends StatelessWidget {
  final Conversation conversation;
  final ChatMessage? latest;
  final Principal me;

  /// Null when it isn't known.
  final List<UserPresence>? here;
  final bool isSelected;
  final VoidCallback? onTap;

  const LoungeCard({
    super.key,
    required this.conversation,
    required this.me,
    this.latest,
    this.here,
    this.isSelected = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final chat = ChatColors.of(context);
    final online = here?.where((u) => u.isOnline).toList();
    final who = switch (online?.length) {
      null || 0 => null,
      1 when online!.single.sub == me.id => 'Only you here now',
      1 => '1 cat here now',
      final count => '$count cats here now',
    };
    final sender = latest?.senderId;
    final peeking = online != null && online.isNotEmpty
        ? [
            for (final user in [
              ...online.where((u) => u.sub != me.id),
              ...online.where((u) => u.sub == me.id),
            ])
              Principal(kind: 'human', id: user.sub, label: user.username),
          ]
        : [
            if (sender != null && !latest!.isFromSelf(me.id))
              Principal(
                kind: latest!.senderKind,
                id: sender,
                label: latest!.username ?? '',
              ),
            me,
          ];
    const corner = Radius.circular(26);
    const shape = BorderRadius.only(
      topLeft: corner,
      topRight: corner,
      bottomRight: corner,
      bottomLeft: Radius.circular(8),
    );
    final small = text.bodySmall!.copyWith(color: chat.onLoungeMuted);
    return Semantics(
      button: true,
      selected: isSelected,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            top: -28,
            left: 24,
            child: CatEars(
              color: chat.lounge,
              inner: chat.innerEar,
              width: 98,
            ),
          ),
          Material(
            color: chat.lounge,
            borderRadius: shape,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              child: Stack(
                children: [
                  for (final (i, cat) in peeking.take(2).indexed)
                    Positioned(
                      right: i == 0 && peeking.length > 1 ? 82 : 16,
                      bottom: i == 0 ? -10 : -16,
                      child: CatOf(cat, size: 60),
                    ),
                  ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 120),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 16, 16, 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  Conversation.loungeTitle,
                                  style: text.titleLarge!
                                      .copyWith(color: chat.onLounge),
                                ),
                              ),
                              _Marks(
                                conversation,
                                color: chat.onLounge,
                                onColor: chat.lounge,
                                quiet: chat.onLoungeMuted,
                              ),
                            ],
                          ),
                          Text(
                            _preview(latest, me.id, named: true) ??
                                'Everyone on this server',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: text.bodyMedium!
                                .copyWith(color: chat.onLoungeMuted),
                          ),
                          if (who != null)
                            Padding(
                              // Beside the cats, not under them.
                              padding: const EdgeInsets.only(top: 8, right: 136),
                              child: Text(who, style: small),
                            ),
                        ],
                      ),
                    ),
                  ),
                  if (isSelected)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: shape,
                            border: Border.all(
                              color: chat.onLounge.withValues(alpha: 0.6),
                              width: 2,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One conversation in the list: its cats, name, last message, time, mute state
/// and unread count.
class ConversationTile extends StatelessWidget {
  final Conversation conversation;
  final String? mySub;
  final ChatMessage? latest;
  final bool isSelected;

  /// Whether a line separates it from the next one.
  final bool hasLine;

  /// Space at the sides.
  final double inset;
  final VoidCallback? onTap;

  const ConversationTile({
    super.key,
    required this.conversation,
    this.mySub,
    this.latest,
    this.isSelected = false,
    this.hasLine = false,
    this.inset = 16,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = theme.textTheme;
    final colors = theme.colorScheme;
    final chat = ChatColors.of(context);
    final title = conversation.title(mySub);
    final isNew = conversation.unreadCount > 0;
    final isPrivate = conversation.memberCount <= 2;
    final quiet = colors.onSurfaceVariant;
    final time = latest?.createdAt ?? conversation.lastActivityAt;
    // "Bot" belongs to the name, but is not part of it.
    const mark = ' · Bot';
    final isBot = title.endsWith(mark);

    return Semantics(
      button: true,
      selected: isSelected,
      child: Material(
        color: isSelected ? chat.card : Colors.transparent,
        borderRadius: BorderRadius.circular(isSelected ? Corners.panel : 0),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.only(left: inset),
            child: Row(
              children: [
                ConversationCats(conversation, mySub: mySub),
                const SizedBox(width: 12),
                Expanded(
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 76),
                    padding: EdgeInsets.fromLTRB(0, 10, inset, 10),
                    decoration: BoxDecoration(
                      border: hasLine
                          ? Border(bottom: BorderSide(color: chat.line))
                          : null,
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.baseline,
                          textBaseline: TextBaseline.alphabetic,
                          children: [
                            Expanded(
                              child: Text.rich(
                                TextSpan(
                                  text: isBot
                                      ? title.substring(
                                          0,
                                          title.length - mark.length,
                                        )
                                      : title,
                                  children: [
                                    if (isBot)
                                      TextSpan(
                                        text: mark,
                                        style: text.labelMedium!
                                            .copyWith(color: quiet),
                                      ),
                                  ],
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: text.bodyLarge!
                                    .copyWith(fontWeight: FontWeight.w700),
                              ),
                            ),
                            if (time != null) ...[
                              const SizedBox(width: 8),
                              Text(
                                time.shortLabel,
                                style: text.bodySmall!.copyWith(color: quiet),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 3),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                _preview(
                                      latest,
                                      mySub ?? '',
                                      named: !isPrivate,
                                    ) ??
                                    (isPrivate
                                        ? 'Private chat'
                                        : '${conversation.memberCount} members'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: text.bodyMedium!.copyWith(
                                  color: isNew ? null : quiet,
                                  fontWeight: isNew ? FontWeight.w600 : null,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            _Marks(
                              conversation,
                              color: colors.primary,
                              onColor: colors.onPrimary,
                              quiet: quiet,
                            ),
                          ],
                        ),
                      ],
                    ),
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
