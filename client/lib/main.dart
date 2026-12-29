import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:meowgram_client/firebase_options.dart';
import 'package:meowgram_client/src/auth/auth_controller.dart';
import 'package:meowgram_client/src/config/app_config.dart';
import 'package:meowgram_client/src/config/server_config_controller.dart';
import 'package:meowgram_client/src/platform/device_insets.dart';
import 'package:meowgram_client/src/platform/inset_media_query.dart';
import 'package:meowgram_client/src/push/fcm_service.dart';
import 'package:meowgram_client/src/push/web_push_platform.dart';
import 'package:meowgram_client/src/routes/app_router.dart';
import 'package:meowgram_client/src/services/background_message_service.dart';
import 'package:meowgram_client/src/services/notification_service.dart';
import 'package:meowgram_client/src/storage/account_store.dart';
import 'package:meowgram_client/src/theme/app_theme.dart';
import 'package:meowgram_client/src/widgets/glass.dart';

/// Startup order (offline-first, AGENTS.md):
/// 1. Local-only work before the first frame: Hive and the stored session.
///    Nothing here waits on the network.
/// 2. `runApp`: the cached timeline renders immediately.
/// 3. Deferred: notification permission, Firebase/FCM and background sync.
///    These may prompt the user or hit the network, so they never block the UI.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Published builds carry no domain: apply the stored server (local read),
  // and re-check it with the server after the first frame.
  final serverConfig =
      AppConfig.hasBuiltInServer ? null : ServerConfigController();
  await serverConfig?.loadCached();

  // Print startup configuration banner for debug visibility
  debugPrint('====================================================');
  debugPrint('  meowGram Client Bootstrapping');
  debugPrint('  Environment:       ${AppConfig.environment}');
  debugPrint('  Domain:            ${AppConfig.appDomain}');
  debugPrint('  API Base URL:      ${AppConfig.apiBaseUrl}');
  debugPrint('  WebSocket URL:     ${AppConfig.wsBaseUrl}');
  debugPrint('  Authelia Issuer:   ${AppConfig.autheliaIssuerUrl}');
  debugPrint('  Authelia ClientID: ${AppConfig.autheliaClientId}');
  debugPrint('====================================================');

  try {
    await Hive.initFlutter();
  } catch (e) {
    debugPrint('Hive initialization notice: $e');
  }

  final authController = AuthController();
  // Logout clears this device's copy of every conversation and any shown alerts.
  authController.addLogoutHook(AccountStores.clearAll);
  authController.addLogoutHook(BackgroundMessageService.clearCheckpoint);
  authController.addLogoutHook(() => NotificationService().cancelAll());
  // The browser forgets this device's push address; the server drops it when
  // the push service next reports it gone.
  authController.addLogoutHook(() async {
    await WebPushPlatform().unsubscribe();
  });
  await authController.initialize();

  runApp(MeowGramApp(
    authController: authController,
    serverConfig: serverConfig,
  ));

  if (serverConfig != null) unawaited(serverConfig.refresh());
  unawaited(_initDeferredServices(authController));
}

Future<void> _initDeferredServices(AuthController authController) async {
  try {
    await NotificationService().initialize();
  } catch (e) {
    debugPrint('Notification initialization notice: $e');
  }

  if (FCMService.isSupportedPlatform) {
    try {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );
      await FCMService().initialize(authController);
    } catch (e) {
      debugPrint('Firebase initialization failed: $e');
    }
  }

  try {
    await BackgroundMessageService.configure();
  } catch (e) {
    debugPrint('Background sync configuration notice: $e');
  }
}

class MeowGramApp extends StatefulWidget {
  final AuthController authController;
  final ServerConfigController? serverConfig;

  const MeowGramApp({
    super.key,
    required this.authController,
    this.serverConfig,
  });

  @override
  State<MeowGramApp> createState() => _MeowGramAppState();
}

class _MeowGramAppState extends State<MeowGramApp> with WidgetsBindingObserver {
  late final GoRouter _router;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _router = createAppRouter(
      widget.authController,
      serverConfig: widget.serverConfig,
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    NotificationService().appInForeground = state == AppLifecycleState.resumed;
    if (state == AppLifecycleState.resumed) {
      widget.authController.checkSession();
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp.router(
      title: AppConfig.appName,
      debugShowCheckedModeBanner: false,
      routerConfig: _router,
      themeMode: ThemeMode.system,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      builder: (context, child) =>
          InsetMediaQuery(
        insets: deviceInsets,
        child: ClockStrip(child: child!),
      ),
    );
  }
}
