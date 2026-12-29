import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:meowgram_client/src/auth/auth_controller.dart';
import 'package:meowgram_client/src/bloc/chat_bloc.dart';
import 'package:meowgram_client/src/media/media_service.dart';
import 'package:meowgram_client/src/models/conversation.dart';
import 'package:meowgram_client/src/screens/attach_screen.dart';
import 'package:meowgram_client/src/screens/conversation_details_screen.dart';
import 'package:meowgram_client/src/services/chat_websocket_service.dart';
import 'package:meowgram_client/src/services/conversations_controller.dart';
import 'package:meowgram_client/src/storage/local_message_repository.dart';
import 'package:meowgram_client/src/theme/app_theme.dart';
import 'package:meowgram_client/src/theme/cats.dart';
import 'package:meowgram_client/src/util/dates.dart';
import 'package:meowgram_client/src/widgets/cat.dart';
import 'package:meowgram_client/src/widgets/chat_input_bar.dart';
import 'package:meowgram_client/src/widgets/connection_banner.dart';
import 'package:meowgram_client/src/widgets/glass.dart';
import 'package:meowgram_client/src/widgets/message_bubble.dart';
import 'package:meowgram_client/src/widgets/outgoing_list.dart';
import 'package:meowgram_client/src/widgets/scrolling.dart';
import 'package:meowgram_client/src/widgets/sidebar.dart';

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

  /// Back to the list of chats, on phones.
  final VoidCallback? onBack;

  /// Called when the person left the group they were reading.
  final VoidCallback? onLeft;

  /// Shares and shows photos and videos.
  final MediaService? media;

  const ChatScreen({
    super.key,
    required this.authController,
    this.socketService,
    this.chatBloc,
    this.isDesktop = false,
    this.conversations,
    this.onBack,
    this.onLeft,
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

  /// Where the chat begins. On a computer, beside the floating list.
  double get _left {
    final edge = MediaQuery.viewPaddingOf(context).left;
    return widget.isDesktop
        ? max(edge, 14) + Sidebar.width + 14
        : edge + 12;
  }

  /// The list is reversed, so its end (the newest message) is offset 0.
  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final duration = motion(context, const Duration(milliseconds: 250));
      if (duration == Duration.zero) return _scrollController.jumpTo(0);
      _scrollController.animateTo(
        0,
        duration: duration,
        curve: Curves.easeOutCubic,
      );
    });
  }

  void _openDetails() => Navigator.of(context, rootNavigator: true).push(
        MaterialPageRoute<void>(
          builder: (_) => ConversationDetailsScreen(
            conversations: widget.conversations!,
            channelId: _channelId,
            currentSub: widget.authController.userProfile?.sub,
            onLeft: widget.onLeft,
          ),
        ),
      );

  /// Lets the person choose, look again and write a caption, then queues it.
  Future<void> _attach(String place) async {
    final media = widget.media!;
    final files = await pickMedia(context);
    if (files.isEmpty || !mounted) return;
    final caption = await Navigator.of(context, rootNavigator: true).push(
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
    final currentSub = widget.authController.userProfile?.sub ?? '';

    final coats = widget.conversations?.coats;
    final light = (widget.conversations?.lightOf(_channelId) ?? ChatLight.cats)
        .resolve(conversation, currentSub, coats ?? CoatBook());

    final page = AmbientLight(
      colors: light,
      child: Scaffold(
          backgroundColor: Colors.transparent,
          // The messages scroll under both bars, which float.
          extendBody: true,
          extendBodyBehindAppBar: true,
          // The box below moves above the keyboard by itself.
          resizeToAvoidBottomInset: false,
          appBar: _buildBar(conversation, currentSub, gone),
          bottomNavigationBar: gone ? null : _buildBottom(conversation, currentSub),
          body: gone
              ? _buildGone(Theme.of(context))
              : Builder(
                  builder: (context) => Stack(
                    children: [
                      Positioned.fill(
                        child: _buildTimeline(conversation, currentSub),
                      ),
                      if (!widget.isDesktop) const TopFade(),
                      Positioned(
                        top: MediaQuery.paddingOf(context).top,
                        left: _left,
                        right: 12 + MediaQuery.viewPaddingOf(context).right,
                        child: BlocBuilder<ChatBloc, ChatState>(
                          builder: (context, state) => ConnectionBanner(
                            isConnected: state.isConnected,
                            onRetry: _reconnect,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
      ),
    );
    return BlocProvider.value(
      value: _chatBloc,
      child: coats == null ? page : CatCoats(book: coats, child: page),
    );
  }

  /// What waits to be shared, and the box to write in.
  Widget _buildBottom(Conversation conversation, String currentSub) {
    final edge = MediaQuery.viewPaddingOf(context);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        _left,
        4,
        12 + edge.right,
        keyboard > 0 ? keyboard + 8 : max(edge.bottom - 4, 14),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.media != null)
            OutgoingList(media: widget.media!, channelId: _channelId),
          _buildInput(conversation, currentSub),
        ],
      ),
    );
  }

  void _reconnect() => _chatBloc.add(
        ChatConnectRequested(accessToken: widget.authController.accessToken),
      );

  PreferredSizeWidget _buildBar(
    Conversation conversation,
    String currentSub,
    bool gone,
  ) {
    final elsewhere = widget.conversations?.unreadElsewhere ?? 0;
    final hasDetails = widget.conversations?.groupsSupported ?? false;
    final theme = Theme.of(context);
    final text = theme.textTheme;
    final colors = theme.colorScheme;
    final edge = MediaQuery.viewPaddingOf(context);
    // Two lines of text, however large they are.
    final height = max(60.0, MediaQuery.textScalerOf(context).scale(41) + 16);
    // Right below an iPhone's clock, whose space ends well under it.
    final gap = widget.isDesktop ? 14.0 : (edge.top > 40 ? 0.0 : 8.0);

    return PreferredSize(
      preferredSize: Size.fromHeight(height + gap),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          _left,
          edge.top + gap,
          12 + edge.right,
          0,
        ),
        child: GlassPanel(
          radius: 30,
          child: Row(
            children: [
              if (widget.onBack == null)
                const SizedBox(width: 20)
              else
                IconButton(
                  icon: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.arrow_back_ios_new_rounded),
                      if (elsewhere > 0) ...[
                        const SizedBox(width: 2),
                        Badge(
                          largeSize: 22,
                          padding: const EdgeInsets.symmetric(horizontal: 7),
                          label: Text(
                            elsewhere > 99 ? '99+' : '$elsewhere',
                            semanticsLabel: '$elsewhere unread in other chats',
                          ),
                        ),
                      ],
                    ],
                  ),
                  tooltip: 'Back to chats',
                  color: colors.primary,
                  onPressed: widget.onBack,
                ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(
                        conversation.title(currentSub),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.titleMedium,
                      ),
                    ),
                    BlocBuilder<ChatBloc, ChatState>(
                      builder: (context, state) => Text(
                        state.isConnected || gone
                            ? _whoIsHere(conversation, state, currentSub)
                            : 'Connecting…',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.bodySmall!
                            .copyWith(color: colors.onSurfaceVariant),
                      ),
                    ),
                  ],
                ),
              ),
              if (hasDetails)
                Tooltip(
                  message: conversation.isLounge
                      ? 'Lounge settings'
                      : 'Members and settings',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(24),
                    onTap: gone ? null : _openDetails,
                    child: Container(
                      constraints:
                          const BoxConstraints(minWidth: 48, minHeight: 48),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: _buildCats(conversation, currentSub),
                    ),
                  ),
                ),
              const SizedBox(width: 6),
            ],
          ),
        ),
      ),
    );
  }

  /// The first cats of a chat, or a settings mark for the lounge.
  Widget _buildCats(Conversation conversation, String currentSub) {
    final others = [
      for (final m in conversation.members)
        if (!m.isSelf(currentSub)) m,
    ];
    if (others.isEmpty) {
      return Icon(
        Icons.tune_rounded,
        color: Theme.of(context).colorScheme.primary,
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (final (i, cat) in others.take(widget.isDesktop ? 4 : 2).indexed)
          Padding(
            padding: EdgeInsets.only(left: i == 0 ? 0 : 3),
            child: CatOf(cat, size: 34),
          ),
      ],
    );
  }

  static String _whoIsHere(
    Conversation conversation,
    ChatState state,
    String currentSub,
  ) {
    final here = [
      for (final user in state.activeUsers)
        if (user.isOnline && user.sub != currentSub) user.username,
    ];
    return switch (here) {
      [final one] => '$one is here now',
      [final one, final two] => '$one and $two are here now',
      [_, ...] => '${here.length} cats are here now',
      [] when conversation.isLounge => 'Everyone on this server',
      [] when conversation.memberCount == 1 => 'Private · 1 member',
      [] when conversation.memberCount == 2 => 'Private chat',
      [] => 'Private · ${conversation.memberCount} members',
    };
  }

  Widget _buildTimeline(Conversation conversation, String currentSub) {
    return BlocConsumer<ChatBloc, ChatState>(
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
        if (messages.isEmpty) {
          return state.isCacheChecked
              ? _buildEmpty(conversation, state.isConnected)
              : const SizedBox.shrink();
        }
        final bars = MediaQuery.paddingOf(context);
        final edge = MediaQuery.viewPaddingOf(context);
        return PageScrollbar(
          controller: _scrollController,
          child: ListView.builder(
            controller: _scrollController,
            reverse: true,
            padding: EdgeInsets.fromLTRB(
              _left,
              bars.top + 8,
              12 + edge.right,
              bars.bottom + 8,
            ),
            itemCount: messages.length,
            itemBuilder: (context, index) {
              final i = messages.length - 1 - index;
              final message = messages[i];
              final before = i > 0 ? messages[i - 1] : null;
              final after = i + 1 < messages.length ? messages[i + 1] : null;
              final bubble = MessageBubble(
                message: message,
                currentSub: currentSub,
                media: widget.media,
                startsRun: before == null || !_sameRun(before, message),
                endsRun: after == null || !_sameRun(message, after),
                showName: conversation.isLounge || conversation.memberCount > 2,
              );
              if (before != null && _sameDay(before, message)) return bubble;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [_DayLabel(message.createdAt), bubble],
              );
            },
          ),
        );
      },
    );
  }

  static bool _sameDay(ChatMessage a, ChatMessage b) =>
      DateUtils.isSameDay(a.createdAt.toLocal(), b.createdAt.toLocal());

  /// Whether [b] directly continues what the sender of [a] was saying.
  static bool _sameRun(ChatMessage a, ChatMessage b) {
    bool isTalk(ChatMessage m) => !m.isSystem && !m.isError;
    return isTalk(a) &&
        isTalk(b) &&
        a.senderId == b.senderId &&
        a.senderKind == b.senderKind &&
        a.username == b.username &&
        _sameDay(a, b) &&
        b.createdAt.difference(a.createdAt).abs() < const Duration(minutes: 5);
  }

  Widget _buildEmpty(Conversation conversation, bool isConnected) {
    final theme = Theme.of(context);
    final username = widget.authController.userProfile?.username ?? 'Whiskers';
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          _left + 20,
          MediaQuery.paddingOf(context).top + 24,
          32,
          MediaQuery.paddingOf(context).bottom + 24,
        ),
        child: Column(
          children: [
            CatFace(
              CatCoats.of(
                context,
                Principal(
                  kind: 'human',
                  id: widget.authController.userProfile?.sub ?? '',
                ),
              ),
              size: 72,
            ),
            const SizedBox(height: 16),
            Text('No messages yet', style: theme.textTheme.titleLarge),
            const SizedBox(height: 8),
            Text(
              conversation.isLounge
                  ? 'Everyone on this server can read the lounge.'
                  : 'Only members can read this group.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium!
                  .copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 24),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                for (final (label, words) in [
                  ('Meow! 🐾', 'Meow from @$username! 🐾'),
                  ('Purr… 😺', 'Purr… 😺'),
                  ('Cat treats please! 🐟', 'Cat treats please! 🐟'),
                ])
                  ActionChip(
                    label: Text(label),
                    onPressed: isConnected ? () => _sendMessage(words) : null,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInput(Conversation conversation, String currentSub) {
    final place = conversation.isLounge
        ? 'the lounge'
        : conversation.title(currentSub);
    return ListenableBuilder(
      listenable: widget.media ?? const AlwaysStoppedAnimation(null),
      builder: (context, _) => BlocBuilder<ChatBloc, ChatState>(
        builder: (context, state) => ChatInputBar(
          isConnected: state.isConnected,
          onSendMessage: _sendMessage,
          onSendPressed: _scrollToBottom,
          controller: _draft,
          autofocus: widget.isDesktop,
          place: place,
          onAttach:
              widget.media?.settings == null ? null : () => _attach(place),
        ),
      ),
    );
  }

  /// Shown when the server no longer lets this person read the group. Its
  /// messages are gone from the device; text they hadn't sent is not.
  Widget _buildGone(ThemeData theme) {
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(_left + 20, 32, 32, 32),
        child: Column(
          children: [
            Icon(
              Icons.lock_outline_rounded,
              size: 48,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: 16),
            Text(
              'You’re no longer in this group',
              style: theme.textTheme.titleLarge,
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

/// "Today", "Yesterday" or the date, above the first message of a day.
class _DayLabel extends StatelessWidget {
  final DateTime day;

  const _DayLabel(this.day);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 20, bottom: 4),
      child: Text(
        day.dayLabel,
        textAlign: TextAlign.center,
        style: theme.textTheme.labelMedium!
            .copyWith(color: theme.colorScheme.onSurfaceVariant),
      ),
    );
  }
}
