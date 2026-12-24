import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:meowgram_client/src/auth/auth_controller.dart';
import 'package:meowgram_client/src/bloc/chat_bloc.dart';
import 'package:meowgram_client/src/models/conversation.dart';
import 'package:meowgram_client/src/services/chat_websocket_service.dart';
import 'package:meowgram_client/src/theme/app_theme.dart';
import 'package:meowgram_client/src/widgets/meowgram_logo.dart';

/// Every conversation, who is connected to the open one, and the account. A
/// column beside the chat on wide screens, a drawer on phones.
class Sidebar extends StatelessWidget {
  final AuthController authController;
  final List<Conversation> conversations;
  final String? selectedChannel;
  final ValueChanged<String?>? onSelected;

  /// Null hides the button (the server has no groups).
  final VoidCallback? onNewChat;

  /// Null hides the button (the server sends no alerts).
  final VoidCallback? onAlerts;

  /// The list and badges are from before the connection was lost.
  final bool isStale;
  final VoidCallback? onLogoutPressed;
  final List<UserPresence>? activeUsers;
  final bool? isPresenceLoading;

  const Sidebar({
    super.key,
    required this.authController,
    this.conversations = const [Conversation()],
    this.selectedChannel,
    this.onSelected,
    this.onNewChat,
    this.onAlerts,
    this.isStale = false,
    this.onLogoutPressed,
    this.activeUsers,
    this.isPresenceLoading,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final note =
        theme.textTheme.bodySmall!.copyWith(color: colors.onSurfaceVariant);
    final sub = authController.userProfile?.sub ?? '';

    // Take the roster from the ChatBloc if there is one.
    ChatState? chatState;
    try {
      chatState = context.watch<ChatBloc>().state;
    } catch (_) {}
    final people =
        activeUsers ?? chatState?.activeUsers ?? const <UserPresence>[];
    final isLoading =
        isPresenceLoading ?? chatState?.isPresenceLoading ?? false;
    final online = people.where((u) => u.isOnline).length;

    return Container(
      width: 320,
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        border: Border(right: BorderSide(color: colors.outlineVariant)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(context),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: 8),
              children: [
                _SectionTitle(
                  'Chats',
                  trailing: onNewChat == null
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.add_rounded),
                          tooltip: 'New chat',
                          color: colors.primary,
                          onPressed: onNewChat,
                        ),
                ),
                if (isStale)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                    child: Text('Offline. These badges may be old.', style: note),
                  ),
                for (final conversation in conversations)
                  ConversationTile(
                    conversation: conversation,
                    mySub: sub,
                    isSelected: conversation.channelId == selectedChannel,
                    onTap: () => onSelected?.call(conversation.channelId),
                  ),
                const SizedBox(height: 16),
                _SectionTitle(
                  selectedChannel == null
                      ? 'In the lounge'
                      : 'In this group now',
                  trailing: Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: Text(
                      '$online online',
                      style: note.copyWith(fontFeatures: AppTheme.tabular),
                    ),
                  ),
                ),
                if (people.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                    child: Text(
                      isLoading ? 'Connecting…' : 'No other cats online yet',
                      style: note,
                    ),
                  )
                else
                  for (final user in people)
                    _PersonRow(user: user, isMe: user.sub == sub),
              ],
            ),
          ),
          _account(context),
        ],
      ),
    );
  }

  Widget _header(BuildContext context) {
    final chat = ChatColors.of(context);
    final theme = Theme.of(context);
    return Container(
      color: chat.header,
      padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
      child: SizedBox(
        height: theme.appBarTheme.toolbarHeight ?? kToolbarHeight,
        child: Row(
          children: [
            const SizedBox(width: 16),
            const MeowGramLogo(size: 36),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'meowGram',
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleLarge!
                    .copyWith(color: chat.onHeader),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _account(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final username = authController.userProfile?.username ?? 'Whiskers';
    return Container(
      padding: EdgeInsets.fromLTRB(
        16,
        8,
        4,
        8 + MediaQuery.paddingOf(context).bottom,
      ),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: colors.outlineVariant)),
      ),
      child: Row(
        children: [
          CircleAvatar(
            radius: 18,
            backgroundColor: colors.primary,
            child: Text(
              username.isEmpty ? '?' : username.characters.first.toUpperCase(),
              style: theme.textTheme.titleSmall!
                  .copyWith(color: colors.onPrimary),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              '@$username',
              style: theme.textTheme.titleSmall,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (onAlerts != null)
            IconButton(
              icon: const Icon(Icons.notifications_outlined),
              tooltip: 'Set up alerts',
              color: colors.onSurfaceVariant,
              onPressed: onAlerts,
            ),
          IconButton(
            icon: const Icon(Icons.logout_rounded),
            tooltip: 'Sign out',
            color: colors.onSurfaceVariant,
            onPressed: onLogoutPressed ?? () => authController.logout(),
          ),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String text;
  final Widget? trailing;

  const _SectionTitle(this.text, {this.trailing});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(left: 20, right: 8),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  text,
                  style: theme.textTheme.titleSmall!
                      .copyWith(color: theme.colorScheme.onSurfaceVariant),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            if (trailing != null) trailing!,
          ],
        ),
      ),
    );
  }
}

class _PersonRow extends StatelessWidget {
  final UserPresence user;
  final bool isMe;

  const _PersonRow({required this.user, required this.isMe});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final name = user.username;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
      child: Row(
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              CircleAvatar(
                radius: 16,
                backgroundColor: colors.surfaceContainerHighest,
                child: Text(
                  name.isEmpty ? '?' : name.characters.first.toUpperCase(),
                  style: theme.textTheme.labelMedium!
                      .copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              Positioned(
                bottom: -1,
                right: -1,
                child: Container(
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(
                    color: user.isOnline
                        ? ChatColors.of(context).online
                        : colors.outline,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: colors.surfaceContainerLow,
                      width: 2,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              name,
              style: theme.textTheme.bodyMedium,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Text(
            isMe ? 'You' : (user.isOnline ? 'Online' : 'Away'),
            style: theme.textTheme.bodySmall!
                .copyWith(color: colors.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

/// One conversation in the list: name, mute state and unread count.
class ConversationTile extends StatelessWidget {
  final Conversation conversation;
  final String? mySub;
  final bool isSelected;
  final VoidCallback? onTap;

  const ConversationTile({
    super.key,
    required this.conversation,
    this.mySub,
    this.isSelected = false,
    this.onTap,
  });

  IconData get _icon {
    if (conversation.isLounge) return Icons.pets_rounded;
    if (conversation.memberCount > 2) return Icons.group_rounded;
    final withBot = conversation.members.any((m) => m.isBot);
    return withBot ? Icons.smart_toy_outlined : Icons.person_rounded;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final title = conversation.title(mySub);
    final unread = conversation.unreadCount;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: Material(
        color: Colors.transparent,
        child: ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
          selected: isSelected,
          selectedTileColor: colors.primaryContainer,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(Corners.control),
          ),
          leading: CircleAvatar(
            radius: 18,
            backgroundColor:
                isSelected ? colors.primary : colors.surfaceContainerHighest,
            foregroundColor:
                isSelected ? colors.onPrimary : colors.onSurfaceVariant,
            child: Icon(_icon, size: 20),
          ),
          title: Text(
            conversation.isLounge ? '# $title' : title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyLarge!.copyWith(
              fontWeight: isSelected || unread > 0
                  ? FontWeight.w600
                  : FontWeight.w500,
              color: isSelected ? colors.onPrimaryContainer : null,
            ),
          ),
          trailing: conversation.muted || unread > 0
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (conversation.muted)
                      Icon(
                        Icons.notifications_off_outlined,
                        size: 18,
                        color: colors.onSurfaceVariant,
                        semanticLabel: 'Muted',
                      ),
                    if (unread > 0) ...[
                      const SizedBox(width: 8),
                      // A muted conversation still counts, but quietly.
                      Badge(
                        largeSize: 20,
                        padding: const EdgeInsets.symmetric(horizontal: 7),
                        label: Text(
                          unread > 99 ? '99+' : '$unread',
                          semanticsLabel: '$unread unread',
                        ),
                        backgroundColor: conversation.muted
                            ? colors.onSurfaceVariant
                            : colors.primary,
                        textColor: conversation.muted
                            ? colors.surface
                            : colors.onPrimary,
                      ),
                    ],
                  ],
                )
              : null,
          onTap: onTap,
        ),
      ),
    );
  }
}
