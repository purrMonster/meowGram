import 'package:flutter/material.dart';
import 'package:meowgram_client/src/media/media_service.dart';
import 'package:meowgram_client/src/widgets/glass.dart';

/// The photos and videos of one conversation that are not posted yet.
class OutgoingList extends StatelessWidget {
  final MediaService media;
  final String? channelId;

  const OutgoingList({super.key, required this.media, required this.channelId});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: media,
        builder: (context, _) {
          final items = media.outgoing(channelId);
          if (items.isEmpty) return const SizedBox.shrink();
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: GlassPanel(
              radius: 24,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 180),
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
                  children: [for (final o in items) _tile(context, o)],
                ),
              ),
            ),
          );
        },
      );

  Widget _tile(BuildContext context, OutgoingMedia o) {
    final colors = Theme.of(context).colorScheme;
    final what = o.isVideo ? 'video' : 'photo';
    final failed = o.state == OutgoingState.failed;
    final retry = o.error == null || o.error!.isTemporary || o.error!.status == 401;
    return Padding(
      key: ValueKey(o.key),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(
            failed
                ? Icons.error_outline_rounded
                : o.isVideo
                    ? Icons.movie_outlined
                    : Icons.image_outlined,
            color: failed ? colors.error : colors.primary,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  switch (o.state) {
                    OutgoingState.waiting => 'Waiting to share a $what',
                    OutgoingState.sending => 'Sharing a $what…',
                    OutgoingState.failed =>
                      'Not shared. ${o.error?.message ?? ''}',
                  },
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (o.state == OutgoingState.sending) ...[
                  const SizedBox(height: 4),
                  LinearProgressIndicator(value: o.progress),
                ],
              ],
            ),
          ),
          if (failed && retry)
            TextButton(
              onPressed: () => media.retry(o),
              child: const Text('Retry'),
            ),
          IconButton(
            icon: const Icon(Icons.close_rounded, size: 20),
            tooltip: failed ? 'Discard' : 'Cancel',
            onPressed: () => media.discard(o),
          ),
        ],
      ),
    );
  }
}
