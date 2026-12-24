import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:meowgram_client/src/auth/auth_controller.dart';
import 'package:meowgram_client/src/bloc/chat_bloc.dart';
import 'package:meowgram_client/src/models/conversation.dart';
import 'package:meowgram_client/src/services/chat_websocket_service.dart';
import 'package:meowgram_client/src/widgets/connection_badge.dart';
import 'package:meowgram_client/src/widgets/meowgram_logo.dart';

/// Desktop & Tablet sidebar displaying conversations, who is online, and user profile status.
class Sidebar extends StatelessWidget {
  final AuthController authController;
  final List<Conversation> conversations;
  final String? selectedChannel;
  final ValueChanged<String?>? onSelected;

  /// Null hides the button (the server has no groups).
  final VoidCallback? onNewChat;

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
    this.isStale = false,
    this.onLogoutPressed,
    this.activeUsers,
    this.isPresenceLoading,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final profile = authController.userProfile;
    final username = profile?.username ?? 'Whiskers';
    final sub = profile?.sub ?? '';

    // Dynamically retrieve presence roster from ChatBloc if available
    ChatState? chatState;
    try {
      chatState = context.watch<ChatBloc>().state;
    } catch (_) {}

    final presenceList = activeUsers ?? chatState?.activeUsers ?? const <UserPresence>[];
    final isLoading = isPresenceLoading ?? (chatState == null ? false : chatState.isPresenceLoading);
    final onlineCount = presenceList.where((u) => u.isOnline).length;

    return Container(
      width: 270,
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        border: Border(
          right: BorderSide(
            color: theme.colorScheme.outlineVariant.withValues(alpha: 0.4),
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 1. Lounge Brand Header
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 16.0),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: theme.colorScheme.outlineVariant.withValues(alpha: 0.3),
                ),
              ),
            ),
            child: Row(
              children: [
                const MeowGramLogo(size: 36),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'meowGram',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                          letterSpacing: 0.5,
                        ),
                      ),
                      Text(
                        'Lounge and groups',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
                Flexible(
                  child: ConnectionBadge(
                    status: chatState?.status ?? SocketStatus.disconnected,
                  ),
                ),
              ],
            ),
          ),

          // 2. Chat Rooms Section
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: 8.0),
              children: [
                Padding(
                  padding: const EdgeInsets.only(left: 16.0, right: 8.0),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'CHATS',
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.bold,
                            color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                            letterSpacing: 1.0,
                          ),
                        ),
                      ),
                      if (onNewChat != null)
                        IconButton(
                          icon: const Icon(Icons.add_rounded, size: 20),
                          tooltip: 'New chat',
                          onPressed: onNewChat,
                        ),
                    ],
                  ),
                ),
                if (isStale)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                    child: Text(
                      'Offline. These badges may be old.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontSize: 11,
                      ),
                    ),
                  ),
                for (final conversation in conversations)
                  ConversationTile(
                    conversation: conversation,
                    mySub: sub,
                    isSelected: conversation.channelId == selectedChannel,
                    onTap: () => onSelected?.call(conversation.channelId),
                  ),

                const SizedBox(height: 16),

                // 3. Active Lounge Members Section
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 6.0),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(
                        child: Text(
                          selectedChannel == null ? 'IN THE LOUNGE' : 'IN THIS GROUP NOW',
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.bold,
                            color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                            letterSpacing: 1.0,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: onlineCount > 0 ? Colors.green.withValues(alpha: 0.15) : Colors.grey.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '$onlineCount online',
                          style: TextStyle(
                            fontSize: 10,
                            color: onlineCount > 0 ? Colors.green : Colors.grey,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (isLoading && presenceList.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 10.0),
                    child: Row(
                      children: [
                        Icon(
                          Icons.sync_rounded,
                          size: 14,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Connecting...',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                              fontSize: 11,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  )
                else if (presenceList.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 12.0),
                    child: Text(
                      'No other cats online yet',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontSize: 11,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  )
                else
                  for (final user in presenceList)
                    _buildUserTile(
                      context: context,
                      name: user.username,
                      statusText: user.sub == sub
                          ? 'You (Purring)'
                          : (user.isOnline ? 'Online' : 'Away'),
                      isOnline: user.isOnline,
                    ),
              ],
            ),
          ),

          // 4. Authenticated User Profile Footer
          Container(
            padding: const EdgeInsets.all(12.0),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainer,
              border: Border(
                top: BorderSide(
                  color: theme.colorScheme.outlineVariant.withValues(alpha: 0.4),
                ),
              ),
            ),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 18,
                  backgroundColor: theme.colorScheme.primary,
                  child: Text(
                    username.isNotEmpty ? username[0].toUpperCase() : 'C',
                    style: TextStyle(
                      color: theme.colorScheme.onPrimary,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '@$username',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        sub.isNotEmpty ? sub : 'OIDC Verified',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontSize: 10,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.logout_rounded, size: 20),
                  tooltip: 'Logout session',
                  color: theme.colorScheme.error,
                  onPressed: onLogoutPressed ?? () => authController.logout(),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildUserTile({
    required BuildContext context,
    required String name,
    required String statusText,
    required bool isOnline,
  }) {
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 3.0),
      child: Row(
        children: [
          Stack(
            children: [
              CircleAvatar(
                radius: 13,
                backgroundColor: theme.colorScheme.surfaceContainerHighest,
                child: Text(
                  name.isNotEmpty ? name[0].toUpperCase() : '?',
                  style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                ),
              ),
              Positioned(
                bottom: 0,
                right: 0,
                child: Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: isOnline ? Colors.green : Colors.grey,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: theme.colorScheme.surface,
                      width: 1.5,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
                ),
                Text(
                  statusText,
                  style: TextStyle(
                    fontSize: 10,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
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
    final colors = Theme.of(context).colorScheme;
    final title = conversation.title(mySub);
    final unread = conversation.unreadCount;
    final foreground = isSelected ? colors.primary : colors.onSurface;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 2.0),
      child: Material(
        color: Colors.transparent,
        child: ListTile(
          dense: true,
          selected: isSelected,
          selectedTileColor: colors.primaryContainer.withValues(alpha: 0.5),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10.0),
          ),
          leading: Icon(
            _icon,
            size: 18,
            color: isSelected ? colors.primary : colors.onSurfaceVariant,
          ),
          title: Text(
            conversation.isLounge ? '# $title' : title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13,
              fontWeight: isSelected || unread > 0
                  ? FontWeight.bold
                  : FontWeight.w500,
              color: foreground,
            ),
          ),
          trailing: conversation.muted || unread > 0
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (conversation.muted)
                      Icon(
                        Icons.notifications_off_outlined,
                        size: 16,
                        color: colors.onSurfaceVariant,
                        semanticLabel: 'Muted',
                      ),
                    if (unread > 0) ...[
                      const SizedBox(width: 6),
                      // A muted conversation still counts, but quietly.
                      Badge(
                        label: Text(
                          unread > 99 ? '99+' : '$unread',
                          semanticsLabel: '$unread unread',
                        ),
                        backgroundColor: conversation.muted
                            ? colors.outline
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
