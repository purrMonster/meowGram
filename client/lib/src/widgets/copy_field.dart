import 'package:flutter/material.dart';
import 'package:meowgram_client/src/theme/app_theme.dart';

/// A value to copy by button, or by selecting it.
class CopyField extends StatelessWidget {
  final String label;
  final String value;
  final VoidCallback onCopy;

  const CopyField({
    super.key,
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
