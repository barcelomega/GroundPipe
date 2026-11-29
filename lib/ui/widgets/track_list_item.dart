import 'package:flutter/material.dart';

import '../../data/model/track.dart';
import 'package:provider/provider.dart';
import '../../viewmodel/authors_viewmodel.dart';
import '../../viewmodel/ng_viewmodel.dart';
import 'track_artwork.dart';
import 'track_genre.dart';

class TrackListItem extends StatelessWidget {
  final Track track;
  final bool isLiked;
  final bool isNew;
  final bool? selection;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final Widget? trailingAction;
  final bool resolveMissingGenre;

  /// Set from `NgViewModel.isActiveQueueId` so only the list that launched
  /// the current track highlights it.
  final bool highlightCurrentTrack;

  /// Use the permanent artwork store for durable lists such as Likes,
  /// playlists and Timeline.
  final bool persistentArtwork;

  const TrackListItem({
    super.key,
    required this.track,
    this.isLiked = false,
    this.isNew = false,
    this.selection,
    this.onTap,
    this.onLongPress,
    this.trailingAction,
    this.resolveMissingGenre = true,
    this.highlightCurrentTrack = true,
    this.persistentArtwork = false,
  });

  @override
  Widget build(BuildContext context) {
    final authors = context.watch<AuthorsViewModel?>();
    if (authors?.isBlocked(track) == true) return const SizedBox.shrink();
    final isCurrent = context.select<NgViewModel, bool>(
      (vm) => highlightCurrentTrack && vm.currentTrack?.id == track.id,
    );
    return TrackRow(
      title: track.title,
      subtitle: track.artist,
      leading: TrackArtwork(
        track: track,
        size: TrackRow.artworkSize,
        persistent: persistentArtwork,
      ),
      trailing: selection == null
          ? _buildTrailing(context)
          : Checkbox(
              value: selection,
              onChanged: onTap == null ? null : (_) => onTap!(),
            ),
      trailingAction: trailingAction,
      isNew: isNew,
      isCurrent: isCurrent,
      onTap: onTap,
      onLongPress: onLongPress,
    );
  }

  Widget _buildTrailing(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return ConstrainedBox(
      constraints:
          BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.28),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: TrackGenre(
              track: track,
              resolveMissing: resolveMissingGenre,
            ),
          ),
          if (isLiked) ...[
            const SizedBox(width: 8),
            Icon(Icons.favorite, size: 20, color: colorScheme.primary),
          ],
        ],
      ),
    );
  }
}

/// Shared layout for playable tracks and track management lists.
class TrackRow extends StatelessWidget {
  const TrackRow({
    super.key,
    required this.title,
    required this.subtitle,
    required this.leading,
    this.trailing,
    this.trailingAction,
    this.isCurrent = false,
    this.isNew = false,
    this.onTap,
    this.onLongPress,
  });

  static const artworkSize = 48.0;

  final String title;
  final String subtitle;
  final Widget leading;
  final Widget? trailing;
  final Widget? trailingAction;
  final bool isCurrent;
  final bool isNew;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final tile = ListTile(
      leading: leading,
      title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: trailing,
      onTap: onTap,
      onLongPress: onLongPress,
    );
    final row = Material(
      color: isCurrent
          ? Color.alphaBlend(
              colorScheme.primary.withValues(alpha: 0.14),
              colorScheme.surface,
            )
          : Colors.transparent,
      child: trailingAction == null
          ? tile
          : Row(children: [Expanded(child: tile), trailingAction!]),
    );
    if (!isNew) return row;
    return Semantics(
      label: 'New track',
      child: Stack(
        children: [
          row,
          Positioned.fill(
            left: 8,
            right: 8,
            top: 2,
            bottom: 2,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: colorScheme.tertiary, width: 1.5),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
