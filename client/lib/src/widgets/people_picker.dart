import 'dart:async';

import 'package:flutter/material.dart';
import 'package:meowgram_client/src/models/conversation.dart';
import 'package:meowgram_client/src/services/conversation_api.dart';
import 'package:meowgram_client/src/widgets/cat.dart';
import 'package:meowgram_client/src/widgets/glass.dart';
import 'package:meowgram_client/src/widgets/scrolling.dart';

/// Searches people and bots by name and reports taps on them.
class PeoplePicker extends StatefulWidget {
  final ConversationApi api;

  /// Shown with a check mark.
  final Set<Principal> selected;

  /// Left out of the results (the person themselves, current members).
  final bool Function(Principal) exclude;
  final ValueChanged<Principal> onTap;

  const PeoplePicker({
    super.key,
    required this.api,
    required this.onTap,
    required this.exclude,
    this.selected = const {},
  });

  @override
  State<PeoplePicker> createState() => _PeoplePickerState();
}

class _PeoplePickerState extends State<PeoplePicker> {
  static const Duration _typingPause = Duration(milliseconds: 300);

  Timer? _pause;
  String _query = '';
  List<Principal>? _results;
  String? _error;

  void _onChanged(String text) {
    _pause?.cancel();
    setState(() {
      _query = text.trim();
      if (_query.isEmpty) _results = _error = null;
    });
    if (_query.isNotEmpty) _pause = Timer(_typingPause, _search);
  }

  Future<void> _search() async {
    final query = _query;
    List<Principal>? results;
    String? error;
    try {
      results = await widget.api.search(query);
    } on ConversationException catch (e) {
      error = e.message;
    }
    // A slow answer to an earlier query must not replace a newer one.
    if (!mounted || query != _query) return;
    setState(() {
      _results = results;
      _error = error;
    });
  }

  @override
  void dispose() {
    _pause?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final results = _results?.where((p) => !widget.exclude(p)).toList();
    final note = _error ??
        (_query.isEmpty
            ? 'Type a name to find people and bots.'
            : results != null && results.isEmpty
                ? 'Nobody else found with that name. People appear after their first sign-in.'
                : null);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: TextField(
            autofocus: true,
            maxLength: 100,
            autocorrect: false,
            textInputAction: TextInputAction.search,
            decoration: const InputDecoration(
              labelText: 'Find people and bots',
              prefixIcon: Icon(Icons.search_rounded),
              counterText: '',
            ),
            onChanged: _onChanged,
          ),
        ),
        Expanded(
          child: note != null
              ? Align(
                  alignment: Alignment.topCenter,
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      note,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                )
              : PageScrollbar(
                  child: ListView(
                    primary: true,
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: EdgeInsets.fromLTRB(
                      16,
                      8,
                      16,
                      bottomPadding(context),
                    ),
                    children: [
                      if (results != null)
                        GroupedCard(
                          children: [
                            for (final person in results)
                              ListTile(
                                leading: CatOf(person, size: 36),
                                title: Text(person.displayName),
                                trailing: widget.selected.contains(person)
                                    ? Icon(
                                        Icons.check_circle_rounded,
                                        color: Theme.of(context)
                                            .colorScheme
                                            .primary,
                                        semanticLabel: 'Selected',
                                      )
                                    : null,
                                onTap: () => widget.onTap(person),
                              ),
                          ],
                        ),
                    ],
                  ),
                ),
        ),
      ],
    );
  }
}

/// Runs a conversation request, showing its error if it fails. Returns whether
/// it succeeded.
Future<bool> tryConversationRequest(
  BuildContext context,
  Future<void> Function() request,
) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    await request();
    return true;
  } on ConversationException catch (e) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(e.message)));
    return false;
  }
}
