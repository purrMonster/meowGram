import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:meowgram_client/src/services/share_key_api.dart';
import 'package:meowgram_client/src/util/dates.dart';
import 'package:meowgram_client/src/widgets/copy_field.dart';
import 'package:meowgram_client/src/widgets/glass.dart';
import 'package:meowgram_client/src/widgets/scrolling.dart';
import 'package:url_launcher/url_launcher.dart';

/// Puts "Send to meowGram" in the iPhone share menu, through Apple's Shortcuts
/// app: iPhones don't let a Home Screen web app in there.
class ShareMenuScreen extends StatefulWidget {
  final ShareKeyApi api;

  const ShareMenuScreen({super.key, required this.api});

  @override
  State<ShareMenuScreen> createState() => _ShareMenuScreenState();
}

class _ShareMenuScreenState extends State<ShareMenuScreen> {
  bool _loading = true;
  bool _working = false;
  String? _error;
  ShareKeyInfo? _current;

  /// Known only right after it was made.
  String? _code;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      _current = await widget.api.current();
    } on ShareKeyException catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _change(Future<void> Function() action) async {
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      await action();
    } on ShareKeyException catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _working = false);
  }

  Future<void> _create() => _change(() async {
        _code = await widget.api.create();
      });

  Future<void> _turnOff() => _change(() async {
        await widget.api.turnOff();
        _code = null;
        _current = null;
      });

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

  /// A Home Screen app can't hand a download to Shortcuts, but Safari can. This
  /// address form opens Safari itself.
  Future<void> _openFile() async {
    final file = ShareKeyApi.shortcutFile;
    final inSafari =
        kIsWeb && defaultTargetPlatform == TargetPlatform.iOS &&
            file.scheme == 'https';
    await launchUrl(
      inSafari ? file.replace(scheme: 'x-safari-https') : file,
      mode: LaunchMode.externalApplication,
    ).catchError((Object _) => false);
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return LitPage(
      title: 'Share menu',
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
                  'Send photos and videos to a chat straight from the Photos '
                  'app. It uses Shortcuts, an app that comes with your iPhone.',
                  style: text.bodyLarge,
                ),
                const SizedBox(height: 28),
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else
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
    final muted = text.bodyMedium!.copyWith(color: colors.onSurfaceVariant);
    final code = _code;
    final current = _current;
    final error = _error;
    return [
      if (code == null && current != null) ...[
        Text('Already set up', style: text.titleMedium),
        const SizedBox(height: 4),
        Text(
          '${current.lastUsedAt == null ? 'Not used yet.' : 'Last used: '
              '${current.lastUsedAt!.shortLabel}.'} '
          'Works until ${current.expiresAt.shortLabel}.',
          style: muted,
        ),
        const SizedBox(height: 12),
        _button(OutlinedButton(
          onPressed: _working ? null : _turnOff,
          child: const Text('Turn off'),
        )),
        const SizedBox(height: 32),
      ],
      Text('Make a setup code', style: text.titleMedium),
      const SizedBox(height: 4),
      Text(
        code != null
            ? 'Copy it now. It is shown only once.'
            : current != null
                ? 'A new code ends the old one. Then add the Shortcut again on '
                    'each device.'
                : 'It lets the Shortcut list your chats and post photos and '
                    'videos as you. It can’t read messages.',
        style: muted,
      ),
      const SizedBox(height: 12),
      if (code == null)
        _button(FilledButton(
          onPressed: _working ? null : _create,
          child: Text(_working
              ? 'One moment…'
              : current == null
                  ? 'Make a code'
                  : 'Make a new code'),
        ))
      else ...[
        CopyField(
          label: 'Setup code',
          value: code,
          onCopy: () => _copy('Setup code', code),
        ),
        const SizedBox(height: 8),
        Text(
          'Keep it to yourself, and don’t pass on your copy of the Shortcut: '
          'the code is in it.',
          style: muted,
        ),
      ],
      if (error != null) ...[
        const SizedBox(height: 12),
        Semantics(
          liveRegion: true,
          child: Text(
            error,
            style: text.bodyMedium!.copyWith(color: colors.error),
          ),
        ),
      ],
      if (code != null) ...[
        const SizedBox(height: 32),
        Text('Add the Shortcut', style: text.titleMedium),
        const SizedBox(height: 4),
        Text(
          'Safari downloads a small file. Open it from Safari’s downloads and '
          'tap Add Shortcut.',
          style: muted,
        ),
        const SizedBox(height: 12),
        _button(OutlinedButton.icon(
          onPressed: _openFile,
          icon: const Icon(Icons.open_in_new_rounded, size: 20),
          label: const Text('Get the Shortcut'),
        )),
        const SizedBox(height: 16),
        Text('If nothing opens, paste this address into Safari:', style: muted),
        const SizedBox(height: 8),
        CopyField(
          label: 'Address',
          value: '${ShareKeyApi.shortcutFile}',
          onCopy: () => _copy('Address', '${ShareKeyApi.shortcutFile}'),
        ),
        const SizedBox(height: 32),
        Text('Paste the code into it', style: text.titleMedium),
        const SizedBox(height: 4),
        Text(
          'In the Shortcuts app, tap the three dots on Send to meowGram. '
          'Replace the text in the box at the top with your code, then close '
          'it.',
          style: muted,
        ),
        const SizedBox(height: 32),
        Text('Share a photo', style: text.titleMedium),
        const SizedBox(height: 4),
        Text(
          'In Photos, tap Share, then Send to meowGram, and pick a chat. It is '
          'near the bottom of the list. The first time, your iPhone asks '
          'whether it may connect and send: choose Always Allow.',
          style: muted,
        ),
      ],
    ];
  }

  Widget _button(Widget button) =>
      Align(alignment: Alignment.centerLeft, child: button);
}
