import 'package:flutter/material.dart';
import 'package:meowgram_client/src/theme/app_theme.dart';
import 'package:meowgram_client/src/widgets/meowgram_logo.dart';

/// The screens before the chat: the logo on the brand colour, and one panel
/// with what to do.
class WelcomeLayout extends StatelessWidget {
  final String title;
  final String subtitle;
  final List<Widget> children;

  const WelcomeLayout({
    super.key,
    required this.title,
    required this.subtitle,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final chat = ChatColors.of(context);
    return Scaffold(
      backgroundColor: chat.header,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Center(child: MeowGramLogo(size: 88)),
                  const SizedBox(height: 20),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.headlineMedium!
                        .copyWith(color: chat.onHeader),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    subtitle,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyLarge!
                        .copyWith(color: chat.onHeaderMuted),
                  ),
                  const SizedBox(height: 32),
                  Material(
                    color: theme.colorScheme.surface,
                    borderRadius: BorderRadius.circular(Corners.panel),
                    clipBehavior: Clip.antiAlias,
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: children,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
