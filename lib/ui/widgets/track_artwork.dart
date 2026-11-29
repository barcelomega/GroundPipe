import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../data/model/track.dart';
import '../../data/repository/cache_manager.dart';
import '../../data/repository/cover_failure_cache.dart';
import '../../viewmodel/library_viewmodel.dart';

/// Listing preview shared by rows, the track menu and the mini player.
class TrackArtwork extends StatefulWidget {
  const TrackArtwork(
      {super.key,
      required this.track,
      required this.size,
      this.radius = 4,
      this.persistent = false});
  final Track track;
  final double size, radius;
  final bool persistent;

  @override
  State<TrackArtwork> createState() => _TrackArtworkState();
}

class _TrackArtworkState extends State<TrackArtwork> {
  (String, String, String?, int, bool)? _selection;
  String? _initialPath;
  Future<String?>? _load;

  @override
  Widget build(BuildContext context) {
    final revision = context
        .select<LibraryViewModel, int>((library) => library.cacheRevision);
    final cache = CacheManager.instance;
    final track = widget.track;
    final selection = (
      track.id,
      track.iconUrl,
      track.localCoverPath,
      revision,
      widget.persistent
    );
    if (_selection != selection) {
      _selection = selection;
      _initialPath = cache.knownIconPath(track.id);
      if (_initialPath == null) {
        for (final path in [
          Track.localPathFrom(track.iconUrl),
          track.localCoverPath
        ]) {
          if (path != null && File(path).existsSync()) {
            _initialPath = path;
            break;
          }
        }
        _initialPath ??= cache.knownArtworkPath(track.id);
      }
      _load = _initialPath == null || widget.persistent
          ? cache.resolveTrackIcon(track, persistent: widget.persistent)
          : null;
    }
    final colors = Theme.of(context).colorScheme;
    final placeholder = ColoredBox(
        color: colors.surfaceContainerHighest,
        child: Icon(Icons.music_note, color: colors.onSurfaceVariant));
    return ClipRRect(
        borderRadius: BorderRadius.circular(widget.radius),
        child: SizedBox.square(
          dimension: widget.size,
          child: FutureBuilder<String?>(
              key: ValueKey(selection),
              future: _load,
              initialData: _initialPath,
              builder: (context, snapshot) {
                final path = snapshot.data ?? _initialPath;
                if (path == null) return placeholder;
                return Image.file(File(path),
                    fit: BoxFit.cover,
                    cacheWidth:
                        (widget.size * MediaQuery.devicePixelRatioOf(context))
                            .round(),
                    frameBuilder: (_, child, frame, loaded) =>
                        loaded || frame != null ? child : placeholder,
                    errorBuilder: (_, __, ___) => placeholder);
              }),
        ));
  }
}

/// Large player cover. The fallback is kept underneath the network image, so
/// a failed probe never swaps one fallback for the same fallback and blinks.
/// Failures are remembered for the current track, so reopening the player
/// does not retry a cover that is already known to be missing.
class PlayerCover extends StatefulWidget {
  const PlayerCover({super.key, required this.track});

  final Track track;

  @override
  State<PlayerCover> createState() => _PlayerCoverState();
}

class _PlayerCoverState extends State<PlayerCover> {
  (String, String?, int)? _selection;
  String? _local;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final fallback = Center(
      child: Icon(
        Icons.music_note,
        size: 96,
        color: colors.onSurfaceVariant,
      ),
    );

    final track = widget.track;
    final revision = context
        .select<LibraryViewModel, int>((library) => library.cacheRevision);
    final selection = (track.id, track.localCoverPath, revision);
    if (_selection != selection) {
      _selection = selection;
      final saved = track.localCoverPath;
      _local = CacheManager.instance.knownArtworkPath(track.id) ??
          (saved != null && File(saved).existsSync() ? saved : null);
    }
    if (_local != null) {
      return Image.file(
        File(_local!),
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => fallback,
      );
    }

    if (track.iconUrl.isEmpty) return fallback;

    final url = track.remoteCoverUrl;
    if (CoverFailureCache.instance.failed(track.id, url)) {
      return fallback;
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        fallback,
        Image(
          image: CachedNetworkImageProvider(url),
          fit: BoxFit.cover,
          frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
            if (wasSynchronouslyLoaded || frame != null) return child;
            return const SizedBox.shrink();
          },
          errorBuilder: (_, __, ___) {
            // The fallback is already visible underneath; remember the
            // failure without rebuilding anything on screen.
            CoverFailureCache.instance.markFailed(track.id, url);
            return const SizedBox.shrink();
          },
        ),
      ],
    );
  }
}
