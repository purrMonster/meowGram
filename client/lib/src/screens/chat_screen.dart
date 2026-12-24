import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:meowgram_client/src/auth/auth_controller.dart';
import 'package:meowgram_client/src/bloc/chat_bloc.dart';
import 'package:meowgram_client/src/config/app_config.dart';
import 'package:meowgram_client/src/media/media_service.dart';
import 'package:meowgram_client/src/models/conversation.dart';
import 'package:meowgram_client/src/screens/attach_screen.dart';
import 'package:meowgram_client/src/screens/conversation_details_screen.dart';
import 'package:meowgram_client/src/services/chat_websocket_service.dart';
import 'package:meowgram_client/src/services/conversations_controller.dart';
import 'package:meowgram_client/src/storage/local_message_repository.dart';
import 'package:meowgram_client/src/widgets/chat_input_bar.dart';
import 'package:meowgram_client/src/widgets/connection_badge.dart';
import 'package:meowgram_client/src/widgets/message_bubble.dart';
import 'package:meowgram_client/src/widgets/outgoing_list.dart';

/// One conversation: timeline, message box and connection state.
///
/// With [conversations] it also keeps the unsent draft, marks what is on screen
/// as read, and opens the group's settings. The widget belongs to one [ChatBloc]
/// and therefore to one conversation.
class ChatScreen extends StatefulWidget {
  final AuthController authController;
  final ChatWebSocketService? socketService;
  final ChatBloc? chatBloc;
  final bool isDesktop;
  final ConversationsController? conversations;
  final Widget? drawer;

  /// Shares and shows photos and videos.
  final MediaService? media;

  const ChatScreen({
    super.key,
    required this.authController,
    this.socketService,
    this.chatBloc,
    this.isDesktop = false,
    this.conversations,
    this.drawer,
    this.media,
  });

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> with WidgetsBindingObserver {
  late final ChatWebSocketService _socketService;
  late final ChatBloc _chatBloc;
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _draft = TextEditingController();
  String? _newestShown;

  String? get _channelId => _socketService.channelId;

  Conversation get _conversation {
    final selected = widget.conversations?.selected;
    // While switching, the selection may already be the next conversation.
    return selected != null && selected.channelId == _channelId
        ? selected
        : Conversation(channelId: _channelId);
  }

  @override
  void initState() {
    super.initState();
    _socketService = widget.socketService ?? ChatWebSocketService();
    _chatBloc = widget.chatBloc ??
        ChatBloc(
          socketService: _socketService,
          tokenProvider: () => widget.authController.accessToken,
          currentSubProvider: () => widget.authController.userProfile?.sub,
        );

    // Initial connection with cache-to-live handoff (idempotent in ChatBloc)
    _chatBloc.add(
      ChatInitializeRequested(accessToken: widget.authController.accessToken),
    );
    WidgetsBinding.instance.addObserver(this);
    _scrollController.addListener(_markRead);
    _markRead(); // The cache may be shown before the first state change.
    unawaited(_restoreDraft());
  }

  Future<void> _restoreDraft() async {
    final store = widget.conversations?.store;
    if (store == null) return;
    final saved = await store.draft(_channelId);
    if (!mounted) return;
    if (_draft.text.isEmpty) _draft.text = saved;
    var last = _draft.text;
    _draft.addListener(() {
      if (_draft.text == last) return;
      last = _draft.text;
      unawaited(store.saveDraft(_channelId, last).catchError((Object _) {}));
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _markRead();
  }

  bool get _atBottom =>
      !_scrollController.hasClients || _scrollController.offset < 80;

  /// Reports the newest message once it is really on screen: the app is in
  /// front and the timeline is scrolled to the end.
  void _markRead() {
    final conversations = widget.conversations;
    if (conversations == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (!mounted ||
          !_scrollController.hasClients ||
          !_atBottom ||
          conversations.selectedGone ||
          (lifecycle != null && lifecycle != AppLifecycleState.resumed)) {
        return;
      }
      for (final message in _chatBloc.state.messages.reversed) {
        if (!LocalMessageRepository.isCacheable(message)) continue;
        unawaited(conversations.markRead(_channelId, message.id!));
        return;
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _draft.dispose();
    // Only dispose if created locally and not passed from ResponsiveLayout
    if (widget.chatBloc == null) {
      _chatBloc.close();
    }
    if (widget.socketService == null) {
      _socketService.dispose();
    }
    _scrollController.dispose();
    super.dispose();
  }

  /// The list is reversed, so its end (the newest message) is offset 0.
  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOutCubic,
      );
    });
  }

  void _openDetails() => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ConversationDetailsScreen(
            conversations: widget.conversations!,
            channelId: _channelId,
            currentSub: widget.authController.userProfile?.sub,
          ),
        ),
      );

  /// Lets the person choose, look again and write a caption, then queues it.
  Future<void> _attach(String place) async {
    final media = widget.media!;
    final files = await pickMedia(context);
    if (files.isEmpty || !mounted) return;
    final caption = await Navigator.of(context).push(
      MaterialPageRoute<String>(
        fullscreenDialog: true,
        builder: (_) => AttachScreen(files: files, place: place),
      ),
    );
    if (caption == null) return;
    for (final (i, file) in files.indexed) {
      try {
        await media.share(file, _channelId, caption: i == 0 ? caption : '');
      } catch (_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('One file could not be read.')),
        );
      }
    }
    if (mounted) _scrollToBottom();
  }

  void _sendMessage(String text) {
    _chatBloc.add(ChatSendMessage(text));
    _scrollToBottom();
  }

  @override
  Widget build(BuildContext context) {
    final conversations = widget.conversations;
    if (conversations == null) return _buildChat(context);
    return ListenableBuilder(
      listenable: conversations,
      builder: (context, _) => _buildChat(context),
    );
  }

  Widget _buildChat(BuildContext context) {
    final conversation = _conversation;
    final gone = widget.conversations?.selectedGone ?? false;
    final elsewhere = widget.conversations?.unreadElsewhere ?? 0;
    final theme = Theme.of(context);
    final profile = widget.authController.userProfile;
    final username = profile?.username ?? 'Whiskers';
    final currentSub = profile?.sub ?? '';

    return BlocProvider.value(
      value: _chatBloc,
      child: Scaffold(
        resizeToAvoidBottomInset: true,
        drawer: widget.drawer,
        appBar: AppBar(
          leading: widget.isDesktop
              ? Padding(
                  padding: const EdgeInsets.all(12.0),
                  child: Icon(
                    conversation.isLounge
                        ? Icons.tag_rounded
                        : Icons.lock_outline_rounded,
                    color: theme.colorScheme.primary,
                  ),
                )
              : (widget.drawer != null
                  ? Builder(
                      builder: (ctx) => IconButton(
                        icon: Badge(
                          isLabelVisible: elsewhere > 0,
                          label: Text(elsewhere > 99 ? '99+' : '$elsewhere'),
                          child: const Icon(Icons.menu_rounded),
                        ),
                        tooltip: 'Open chats',
                        onPressed: () => Scaffold.of(ctx).openDrawer(),
                      ),
                    )
                  : IconButton(
                      icon: const Icon(Icons.arrow_back_rounded),
                      tooltip: 'Back to Login',
                      onPressed: () {
                        _chatBloc.add(const ChatDisconnectRequested());
                        context.go('/login');
                      },
                    )),
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                conversation.isLounge
                    ? '# ${conversation.title(currentSub)}'
                    : conversation.title(currentSub),
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
                overflow: TextOverflow.ellipsis,
              ),
              Text(
                conversation.isLounge
                    ? 'Everyone on this server'
                    : conversation.memberCount == 1
                        ? 'Private · 1 member'
                        : 'Private · ${conversation.memberCount} members',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontSize: 11,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 4.0),
              child: BlocBuilder<ChatBloc, ChatState>(
                builder: (context, state) {
                  return ConnectionBadge(
                    status: state.status,
                    compact: !widget.isDesktop,
                  );
                },
              ),
            ),
            IconButton(
              icon: const Icon(Icons.refresh_rounded, size: 20),
              tooltip: 'Reconnect WebSocket',
              onPressed: () {
                _chatBloc.add(
                  ChatConnectRequested(
                    accessToken: widget.authController.accessToken,
                  ),
                );
              },
            ),
            if (widget.conversations?.groupsSupported ?? false)
              IconButton(
                icon: const Icon(Icons.info_outline_rounded, size: 20),
                tooltip: conversation.isLounge
                    ? 'Lounge settings'
                    : 'Members and settings',
                onPressed: gone ? null : _openDetails,
              ),
            if (!widget.isDesktop && widget.drawer == null)
              IconButton(
                icon: const Icon(Icons.logout_rounded, size: 20),
                tooltip: 'Logout session',
                onPressed: () {
                  _chatBloc.add(const ChatDisconnectRequested());
                  widget.authController.logout();
                },
              ),
          ],
        ),
        body: gone ? _buildGone(theme) : SafeArea(
          top: false,
          bottom: true,
          child: Column(
            children: [
              // Connection & Offline Cache Status Banner
              BlocBuilder<ChatBloc, ChatState>(
                builder: (context, state) {
                  // Never render the access token: connectedUrl is redacted and
                  // the fallback is the bare endpoint.
                  final target = state.connectedUrl ?? AppConfig.wsBaseUrl;
                  return Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 6),
                    color: theme.colorScheme.surfaceContainerHighest
                        .withValues(alpha: 0.4),
                    child: Row(
                      children: [
                        Icon(
                          state.isLoadedFromCache
                              ? Icons.offline_bolt_outlined
                              : Icons.lock_outline_rounded,
                          size: 15,
                          color: theme.colorScheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            state.isLoadedFromCache && !state.isConnected
                                ? 'Loaded from local cache (offline)'
                                : 'Endpoint: $target',
                            style: const TextStyle(
                              fontSize: 11,
                              fontFamily: 'monospace',
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),

              // Chat Messages Stream & Timeline
              Expanded(
                child: BlocConsumer<ChatBloc, ChatState>(
                  listener: (context, state) {
                    if (state.messages.isEmpty) return;
                    final newest = state.messages.last;
                    if (newest.id == _newestShown) return;
                    _newestShown = newest.id;
                    // Don't pull someone away from older messages.
                    if (_atBottom || newest.isFromSelf(currentSub)) {
                      _scrollToBottom();
                    }
                    _markRead();
                  },
                  builder: (context, state) {
                    final messages = state.messages;

                    if (messages.isEmpty && !state.isCacheChecked) {
                      return const SizedBox.shrink();
                    }
                    if (messages.isEmpty) {
                      return Center(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(32.0),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.chat_bubble_outline_rounded,
                                size: 56,
                                color:
                                    theme.colorScheme.outline.withValues(alpha: 0.5),
                              ),
                              const SizedBox(height: 16),
                              Text(
                                'No messages yet',
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                conversation.isLounge
                                    ? 'Everyone on this server can read the lounge.\nSend the first meow!'
                                    : 'Only members can read this group.\nSend the first meow!',
                                textAlign: TextAlign.center,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 20),
                              Wrap(
                                spacing: 8,
                                children: [
                                  ActionChip(
                                    avatar: const Icon(Icons.pets_rounded,
                                        size: 16),
                                    label: const Text('Meow! 🐾'),
                                    onPressed: () => _sendMessage(
                                        'Meow from @$username! 🐾'),
                                  ),
                                  ActionChip(
                                    avatar: const Icon(Icons.favorite_rounded,
                                        size: 16),
                                    label: const Text('Purr... 😺'),
                                    onPressed: () =>
                                        _sendMessage('Purr... 😺'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      );
                    }

                    return ListView.builder(
                      controller: _scrollController,
                      reverse: true,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8.0,
                        vertical: 12.0,
                      ),
                      itemCount: messages.length,
                      itemBuilder: (context, index) {
                        final msg = messages[messages.length - 1 - index];
                        return MessageBubble(
                          message: msg,
                          currentSub: currentSub,
                          media: widget.media,
                        );
                      },
                    );
                  },
                ),
              ),

              if (widget.media != null)
                OutgoingList(media: widget.media!, channelId: _channelId),

              // Quick suggestion action chips
              Padding(
                padding: const EdgeInsets.symmetric(
                    horizontal: 16.0, vertical: 4.0),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      ActionChip(
                        avatar: const Icon(Icons.pets, size: 14),
                        label: const Text('Purr... 😺',
                            style: TextStyle(fontSize: 12)),
                        onPressed: () => _sendMessage('Purr... 😺'),
                      ),
                      const SizedBox(width: 8),
                      ActionChip(
                        avatar: const Icon(Icons.favorite, size: 14),
                        label: const Text('Cat treats please! 🐟',
                            style: TextStyle(fontSize: 12)),
                        onPressed: () => _sendMessage('Cat treats please! 🐟'),
                      ),
                      const SizedBox(width: 8),
                      ActionChip(
                        avatar: const Icon(Icons.celebration, size: 14),
                        label: const Text('Happy Caturday! 🐱',
                            style: TextStyle(fontSize: 12)),
                        onPressed: () => _sendMessage('Happy Caturday! 🐱'),
                      ),
                    ],
                  ),
                ),
              ),

              // Responsive Chat Input Bar with mobile software keyboard handling
              ListenableBuilder(
                listenable: widget.media ?? const AlwaysStoppedAnimation(null),
                builder: (context, _) => BlocBuilder<ChatBloc, ChatState>(
                  builder: (context, state) {
                    final place = conversation.isLounge
                        ? 'the lounge'
                        : conversation.title(currentSub);
                    return ChatInputBar(
                      isConnected: state.isConnected,
                      onSendMessage: _sendMessage,
                      onSendPressed: _scrollToBottom,
                      controller: _draft,
                      autofocus: widget.isDesktop,
                      place: place,
                      onAttach: widget.media?.settings == null
                          ? null
                          : () => _attach(place),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Shown when the server no longer lets this person read the group. Its
  /// messages are gone from the device; text they hadn't sent is not.
  Widget _buildGone(ThemeData theme) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          children: [
            Icon(
              Icons.lock_outline_rounded,
              size: 56,
              color: theme.colorScheme.outline,
            ),
            const SizedBox(height: 16),
            Text(
              'You’re no longer in this group',
              style: theme.textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            const Text(
              'Its messages were removed from this device.',
              textAlign: TextAlign.center,
            ),
            if (_draft.text.isNotEmpty) ...[
              const SizedBox(height: 24),
              Text('You hadn’t sent this:', style: theme.textTheme.labelLarge),
              const SizedBox(height: 8),
              SelectableText(_draft.text, textAlign: TextAlign.center),
            ],
            const SizedBox(height: 24),
            FilledButton(
              onPressed: () => widget.conversations!.select(null),
              child: const Text('Go to the lounge'),
            ),
          ],
        ),
      ),
    );
  }
}
