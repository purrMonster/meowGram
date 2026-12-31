import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:meowgram_client/src/auth/auth_controller.dart';
import 'package:meowgram_client/src/bloc/chat_bloc.dart';
import 'package:meowgram_client/src/media/media_service.dart';
import 'package:meowgram_client/src/models/conversation.dart';
import 'package:meowgram_client/src/push/web_push_api.dart';
import 'package:meowgram_client/src/push/web_push_controller.dart';
import 'package:meowgram_client/src/push/web_push_platform.dart';
import 'package:meowgram_client/src/screens/alerts_screen.dart';
import 'package:meowgram_client/src/screens/chat_screen.dart';
import 'package:meowgram_client/src/screens/new_chat_screen.dart';
import 'package:meowgram_client/src/screens/share_menu_screen.dart';
import 'package:meowgram_client/src/screens/web_push_screen.dart';
import 'package:meowgram_client/src/services/alerts_api.dart';
import 'package:meowgram_client/src/services/chat_websocket_service.dart';
import 'package:meowgram_client/src/services/conversations_controller.dart';
import 'package:meowgram_client/src/services/notification_service.dart';
import 'package:meowgram_client/src/services/share_key_api.dart';
import 'package:meowgram_client/src/storage/account_store.dart';
import 'package:meowgram_client/src/storage/local_message_repository.dart';
import 'package:meowgram_client/src/theme/cats.dart';
import 'package:meowgram_client/src/widgets/sidebar.dart';

/// Creates the connection for one conversation. Injectable for tests.
typedef SocketFactory = ChatWebSocketService Function(String? channelId);

/// Responsive wrapper orchestrating the dual-pane desktop layout and single-pane mobile layout.
///
/// - Threshold: 800.0 logical pixels.
/// - Desktop / Tablet (>= 800px): the [Sidebar] with the conversations on the
///   left, and the selected [ChatScreen] on the right.
/// - Mobile (< 800px): the [Sidebar] as the first screen; the [ChatScreen] opens
///   over it and goes back to it.
///
/// Owns the [ConversationsController] and one [ChatBloc] with its socket for the
/// selected conversation. Both survive resizing and rotation; selecting another
/// conversation replaces the bloc and socket.
class ResponsiveLayout extends StatefulWidget {
  final AuthController authController;
  final ConversationsController? conversations;
  final SocketFactory? socketFactory;
  final MediaService? media;

  static const double desktopBreakpoint = 800.0;

  const ResponsiveLayout({
    super.key,
    required this.authController,
    this.conversations,
    this.socketFactory,
    this.media,
  });

  @override
  State<ResponsiveLayout> createState() => _ResponsiveLayoutState();
}

class _ResponsiveLayoutState extends State<ResponsiveLayout>
    with WidgetsBindingObserver {
  late final ConversationsController _conversations;
  late ChatWebSocketService _socketService;
  late ChatBloc _chatBloc;
  late final MediaService _media;
  StreamSubscription<ChatMessage>? _postedSub;
  StreamSubscription<ChatState>? _blocSub;
  final WebPushPlatform _pushPlatform = WebPushPlatform();
  WebPushController? _webPush;
  StreamSubscription<String?>? _openedSub;
  Timer? _accessRetry;
  String? _lastToken;

  /// Whether a chat is open over the list, on phones.
  bool _chatOpen = false;
  final GlobalKey<NavigatorState> _pages = GlobalKey();
  String? _newestSeen;

  String? get _mySub => widget.authController.userProfile?.sub;

  @override
  void initState() {
    super.initState();
    final auth = widget.authController;
    _conversations = widget.conversations ??
        ConversationsController(
          store: AccountStores.open(
            AccountScope.current(_mySub ?? 'anonymous'),
            ownsLegacyCache: auth.sessionRestored,
          ),
          tokenProvider: () => auth.accessToken,
        );
    _media = widget.media ??
        MediaService(
          tokenProvider: () => auth.accessToken,
          thumbnails: _conversations.store.thumbnails,
        );
    _postedSub = _media.posted.listen(_onPosted);
    _media.addListener(_onMediaSettings);
    unawaited(_media.refreshSettings());
    // A tapped notification opens meowGram on its chat ('' is the lounge).
    final launch = _pushPlatform.takeLaunchChat();
    if (launch != null) {
      _chatOpen = true;
      _conversations.select(launch.isEmpty ? null : launch);
    }
    _openedSub = _pushPlatform.openedChats.listen(_open);
    _openChat();
    _conversations.addListener(_onConversationsChanged);
    unawaited(_conversations.start());

    WidgetsBinding.instance.addObserver(this);
    auth.addListener(_onAuthChanged);
    _lastToken = auth.accessToken;
  }

  /// Selects a conversation and, on phones, opens it over the list.
  void _open(String? channelId) {
    if (!_chatOpen) setState(() => _chatOpen = true);
    _conversations.select(channelId);
  }

  void _backToList() {
    if (_chatOpen) setState(() => _chatOpen = false);
    // What was just read, and what arrived meanwhile.
    unawaited(_conversations.refresh());
  }

  /// Shows the selected conversation from the cache, then connects it.
  void _openChat() {
    final channelId = _conversations.selected.channelId;
    _socketService = widget.socketFactory?.call(channelId) ??
        ChatWebSocketService(channelId: channelId);
    _chatBloc = ChatBloc(
      socketService: _socketService,
      localRepo: _conversations.store.messages(channelId),
      syncService: _conversations.syncFor(channelId, socket: _socketService),
      tokenProvider: () => widget.authController.accessToken,
      currentSubProvider: () => _mySub,
      notifier: (message) async {
        final conversation = _conversations.selected;
        if (conversation.channelId != channelId || conversation.muted) return;
        await NotificationService().showMessageNotification(
          message,
          place: conversation.isLounge
              ? 'the lounge'
              : conversation.title(_mySub),
        );
      },
    );
    _blocSub = _chatBloc.stream.listen((state) {
      // Settles whether the group is gone; see _onConversationsChanged.
      if (state.isForbidden) unawaited(_conversations.refresh());
      _onChatState(state);
    });
    _chatBloc.add(
      ChatInitializeRequested(accessToken: widget.authController.accessToken),
    );
  }

  /// Keeps the list in step with the connected conversation.
  void _onChatState(ChatState state) {
    _conversations.meet([
      Principal(kind: 'human', id: _mySub ?? ''),
      for (final user in state.activeUsers)
        Principal(kind: 'human', id: user.sub),
    ]);
    final newest = state.messages.reversed
        .where(LocalMessageRepository.isCacheable)
        .firstOrNull;
    if (newest == null || newest.id == _newestSeen) return;
    _newestSeen = newest.id;
    _conversations.noteMessage(newest);
    // Nobody is reading it, so the server's count went up.
    if (!_chatOpen && !newest.isFromSelf(_mySub)) {
      unawaited(_conversations.refresh());
    }
  }

  /// The live connection usually brings it as well, unless it is down or shows
  /// another conversation.
  void _onPosted(ChatMessage message) {
    _conversations.noteMessage(message);
    if (message.channelId == _socketService.channelId) {
      _chatBloc.add(ChatMessageReceived(message));
    } else {
      unawaited(
        _conversations.store.messages(message.channelId).saveMessages([message]),
      );
    }
  }

  void _closeChat() {
    _accessRetry?.cancel();
    _accessRetry = null;
    unawaited(_blocSub?.cancel());
    unawaited(_chatBloc.close());
    _socketService.dispose();
  }

  void _onConversationsChanged() {
    if (_conversations.selected.channelId != _socketService.channelId) {
      setState(() {
        _closeChat();
        _openChat();
      });
    } else if (_conversations.selectedGone) {
      _chatBloc.add(const ChatDisconnectRequested());
    } else if (_chatBloc.state.isForbidden &&
        !_conversations.isStale &&
        _accessRetry == null) {
      // Refused, yet still a member: removed and added back at the same time.
      _accessRetry = Timer(const Duration(seconds: 2), () {
        _accessRetry = null;
        _reconnect();
      });
    }
  }

  void _reconnect() {
    if (_conversations.selectedGone || _chatBloc.isClosed) return;
    _chatBloc.add(
      ChatConnectRequested(accessToken: widget.authController.accessToken),
    );
  }

  /// After a token refresh, reconnect a dropped socket with the new token.
  void _onAuthChanged() {
    final token = widget.authController.accessToken;
    if (token == null || token == _lastToken) return;
    _lastToken = token;
    if (!_chatBloc.state.isConnected) _reconnect();
    unawaited(_conversations.refresh());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    _conversations.foreground = resumed;
    if (resumed) unawaited(_media.refreshSettings());
    if (resumed && !_chatBloc.state.isConnected) _reconnect();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.authController.removeListener(_onAuthChanged);
    _conversations.removeListener(_onConversationsChanged);
    _closeChat();
    _conversations.foreground = false;
    unawaited(_postedSub?.cancel());
    unawaited(_openedSub?.cancel());
    _media.removeListener(_onMediaSettings);
    _webPush?.dispose();
    if (widget.media == null) _media.dispose();
    if (widget.conversations == null) _conversations.dispose();
    super.dispose();
  }

  /// Offers notifications on this browser once the server says it sends them.
  void _onMediaSettings() {
    final settings = _media.webPush;
    if (settings == null ||
        _webPush != null ||
        _pushPlatform.support == WebPushSupport.none) {
      return;
    }
    final controller = WebPushController(
      platform: _pushPlatform,
      serverKey: settings.key,
      api: WebPushApi(
        path: settings.path,
        tokenProvider: () => widget.authController.accessToken,
      ),
    );
    setState(() => _webPush = controller);
    unawaited(controller.start());
  }

  void _logout() {
    _chatBloc.add(const ChatDisconnectRequested());
    widget.authController.logout();
  }

  Future<void> _newChat() async {
    final started = await Navigator.of(context).push(
      MaterialPageRoute<bool>(
        fullscreenDialog: true,
        builder: (_) => NewChatScreen(
          conversations: _conversations,
          currentSub: _mySub,
        ),
      ),
    );
    if ((started ?? false) && mounted) setState(() => _chatOpen = true);
  }

  Future<void> _openAlerts() {
    final webPush = _webPush;
    if (webPush == null) return _openNtfy();
    return Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => WebPushScreen(
          controller: webPush,
          onUseNtfy: _media.alertsPath == null ? null : _openNtfy,
        ),
      ),
    );
  }

  Future<void> _openNtfy() => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => AlertsScreen(
            api: AlertsApi(
              path: _media.alertsPath!,
              tokenProvider: () => widget.authController.accessToken,
            ),
          ),
        ),
      );

  /// Shortcuts exist on Apple's devices only. An iPad's browser says it is a Mac.
  bool get _hasShortcuts =>
      _media.settings?.shareKeyPath != null &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.macOS);

  Future<void> _openShareMenu() => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ShareMenuScreen(
            api: ShareKeyApi(
              path: _media.settings!.shareKeyPath!,
              tokenProvider: () => widget.authController.accessToken,
            ),
          ),
        ),
      );

  Widget _sidebar({required bool isPage}) => ListenableBuilder(
        listenable: Listenable.merge([_conversations, _media]),
        builder: (context, _) => CatCoats(
          book: _conversations.coats,
          child: Sidebar(
            isPage: isPage,
            authController: widget.authController,
            conversations: _conversations.conversations,
            selectedChannel: _conversations.selected.channelId,
            isStale: _conversations.isStale,
            latest: _conversations.latestIn,
            onSelected: _open,
            onNewChat: _conversations.groupsSupported ? _newChat : null,
            onAlerts: _media.alertsPath == null && _webPush == null
                ? null
                : _openAlerts,
            onShareMenu: _hasShortcuts ? _openShareMenu : null,
            onLogoutPressed: _logout,
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return BlocProvider.value(
      value: _chatBloc,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isDesktop =
              constraints.maxWidth >= ResponsiveLayout.desktopBreakpoint;
          // A window made narrower keeps showing the chat.
          if (isDesktop) _chatOpen = true;
          final chat = ChatScreen(
            key: ObjectKey(_chatBloc),
            authController: widget.authController,
            socketService: _socketService,
            chatBloc: _chatBloc,
            conversations: _conversations,
            media: _media,
            isDesktop: isDesktop,
            onBack: isDesktop ? null : _backToList,
            onLeft: isDesktop ? null : _backToList,
          );
          return isDesktop ? _sideBySide(chat) : _stacked(chat);
        },
      ),
    );
  }

  /// One light behind both, so that the glass column floats over it too.
  Widget _sideBySide(Widget chat) => Stack(
        children: [
          Positioned.fill(child: chat),
          Positioned(
            top: 0,
            bottom: 0,
            left: 0,
            child: _sidebar(isPage: false),
          ),
        ],
      );

  Widget _stacked(Widget chat) => NavigatorPopHandler<Object?>(
        onPopWithResult: (_) => _pages.currentState?.maybePop(),
        child: Navigator(
          key: _pages,
          pages: [
            MaterialPage<void>(
              key: const ValueKey('list'),
              child: _sidebar(isPage: true),
            ),
            if (_chatOpen)
              MaterialPage<void>(key: ObjectKey(_chatBloc), child: chat),
          ],
          onDidRemovePage: (page) {
            // Swiped or gone back, not replaced by another chat.
            if (page.key == ObjectKey(_chatBloc) && _chatOpen) _backToList();
          },
        ),
      );
}
