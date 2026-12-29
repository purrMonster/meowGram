import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:meowgram_client/src/services/alerts_api.dart';
import 'package:meowgram_client/src/theme/app_theme.dart';
import 'package:meowgram_client/src/widgets/glass.dart';
import 'package:meowgram_client/src/widgets/scrolling.dart';
import 'package:url_launcher/url_launcher.dart';

/// Sets up alerts on a phone: install ntfy, subscribe, try it.
class AlertsScreen extends StatefulWidget {
  final AlertsApi api;

  const AlertsScreen({super.key, required this.api});

  @override
  State<AlertsScreen> createState() => _AlertsScreenState();
}

class _AlertsScreenState extends State<AlertsScreen> {
  static final Uri _appStore =
      Uri.parse('https://apps.apple.com/app/ntfy/id1625396347');
  static final Uri _playStore = Uri.parse(
    'https://play.google.com/store/apps/details?id=io.heckel.ntfy',
  );

  AlertAddress? _address;
  String? _loadError;
  bool _testing = false;

  /// What the last test led to, and whether it was sent.
  (bool, String)? _testResult;

  bool get _isAndroid => defaultTargetPlatform == TargetPlatform.android;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (_loadError != null) setState(() => _loadError = null);
    try {
      final address = await widget.api.address();
      if (mounted) setState(() => _address = address);
    } on AlertsException catch (e) {
      if (mounted) setState(() => _loadError = e.message);
    }
  }

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _testResult = null;
    });
    var result = (true, 'Sent. It should reach your phone within a minute.');
    try {
      await widget.api.sendTest();
    } on AlertsException catch (e) {
      result = (false, e.message);
    }
    if (!mounted) return;
    setState(() {
      _testing = false;
      _testResult = result;
    });
  }

  Future<void> _copy(String what, String text) async {
    final messenger = ScaffoldMessenger.of(context);
    var note = '$what copied.';
    try {
      await Clipboard.setData(ClipboardData(text: text));
    } catch (_) {
      note = 'Couldn’t copy. Select the text instead.';
    }
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(note)));
  }

  Future<void> _install() async {
    final store = _isAndroid ? _playStore : _appStore;
    final messenger = ScaffoldMessenger.of(context);
    final opened = await launchUrl(store, mode: LaunchMode.externalApplication)
        .catchError((Object _) => false);
    if (opened) return;
    messenger.showSnackBar(
      const SnackBar(content: Text('Search for “ntfy” in your app store.')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return LitPage(
      title: 'Alerts',
      body: SafeArea(
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                20,
                24,
                20,
                bottomPadding(context, minimum: 32),
              ),
              children: [
                Text(
                  'Get an alert on your phone when someone writes to you and '
                  'you haven’t read it. Alerts come through a free app called '
                  'ntfy. They never say who wrote, or what.',
                  style: text.bodyLarge,
                ),
                const SizedBox(height: 28),
                ..._steps(text),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _steps(TextTheme text) {
    final colors = Theme.of(context).colorScheme;
    if (_loadError != null) {
      return [
        Text(_loadError!, style: text.bodyLarge),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton(
            onPressed: _load,
            child: const Text('Try again'),
          ),
        ),
      ];
    }
    final address = _address;
    if (address == null) {
      return const [
        Padding(
          padding: EdgeInsets.all(24),
          child: Center(child: CircularProgressIndicator()),
        ),
      ];
    }
    final muted = text.bodyMedium!.copyWith(color: colors.onSurfaceVariant);
    final result = _testResult;
    return [
      Text('Install ntfy', style: text.titleMedium),
      const SizedBox(height: 4),
      Text('Allow notifications when it asks.', style: muted),
      const SizedBox(height: 12),
      Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(
          onPressed: _install,
          icon: const Icon(Icons.open_in_new_rounded, size: 20),
          label: Text(_isAndroid ? 'Open Play Store' : 'Open App Store'),
        ),
      ),
      const SizedBox(height: 32),
      Text('Subscribe to your topic', style: text.titleMedium),
      const SizedBox(height: 4),
      Text(
        address.isPublicServer
            ? 'In ntfy, tap +, paste this name and tap Subscribe.'
            : 'In ntfy, tap +, turn on “Use another server”, paste both and '
                'tap Subscribe.',
        style: muted,
      ),
      const SizedBox(height: 12),
      if (!address.isPublicServer) ...[
        _CopyField(
          label: 'Server',
          value: address.server,
          onCopy: () => _copy('Server', address.server),
        ),
        const SizedBox(height: 12),
      ],
      _CopyField(
        label: 'Topic',
        value: address.topic,
        onCopy: () => _copy('Topic', address.topic),
      ),
      const SizedBox(height: 8),
      Text(
        'Keep this name to yourself. Anyone who has it can see when you get '
        'an alert.',
        style: muted,
      ),
      const SizedBox(height: 32),
      Text('Try it', style: text.titleMedium),
      const SizedBox(height: 4),
      Text(
        'Lock your phone after tapping the button to see it arrive.',
        style: muted,
      ),
      const SizedBox(height: 12),
      Align(
        alignment: Alignment.centerLeft,
        child: FilledButton(
          onPressed: _testing ? null : _test,
          child: Text(_testing ? 'Sending…' : 'Send me a test'),
        ),
      ),
      if (result != null) ...[
        const SizedBox(height: 12),
        Semantics(
          liveRegion: true,
          child: Text(
            result.$2,
            style: text.bodyMedium!.copyWith(
              color: result.$1 ? colors.onSurface : colors.error,
            ),
          ),
        ),
      ],
      const SizedBox(height: 32),
      Text(
        'To silence one chat, open its settings and mute it.',
        style: muted,
      ),
    ];
  }
}

/// A value to copy by button, or by selecting it.
class _CopyField extends StatelessWidget {
  final String label;
  final String value;
  final VoidCallback onCopy;

  const _CopyField({
    required this.label,
    required this.value,
    required this.onCopy,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 4, 10),
      decoration: BoxDecoration(
        color: ChatColors.of(context).card,
        borderRadius: BorderRadius.circular(Corners.control),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: theme.textTheme.labelMedium!.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 2),
                SelectableText(value, style: theme.textTheme.bodyLarge),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.copy_rounded),
            tooltip: 'Copy ${label.toLowerCase()}',
            onPressed: onCopy,
          ),
        ],
      ),
    );
  }
}
