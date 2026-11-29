import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../viewmodel/library_viewmodel.dart';
import '../../viewmodel/ng_viewmodel.dart';
import '../../viewmodel/recommendations_viewmodel.dart';
import '../widgets/context_menu_sheet.dart';
import '../widgets/genre_selector.dart';
import '../widgets/ng_drawer.dart';
import '../widgets/track_context_menu.dart';
import '../widgets/track_list_item.dart';

class RecommendedScreen extends StatelessWidget {
  const RecommendedScreen({super.key});

  Future<void> _showSources(
    BuildContext context,
    RecommendationsViewModel recommendations,
  ) async {
    const allLikes = -1;
    final current = recommendations.selectedPlaylistId;
    final source = await showContextMenuSheet<int>(
      context,
      (_) => ContextMenuSheet(
        header: const ContextMenuHeader(title: 'Recommendation source'),
        actions: [
          ContextMenuOption(
            value: allLikes,
            icon: Icons.favorite_border,
            label: 'All Likes',
            selected: current == null,
          ),
          for (final playlist in recommendations.availablePlaylists)
            ContextMenuOption(
              value: playlist.id!,
              icon: Icons.queue_music,
              label: playlist.name,
              selected: playlist.id == current,
            ),
        ],
      ),
    );
    if (source != null && context.mounted) {
      await recommendations.selectPlaylist(source == allLikes ? null : source);
    }
  }

  @override
  Widget build(BuildContext context) {
    final recommendations = context.watch<RecommendationsViewModel>();
    final library = context.watch<LibraryViewModel>();
    final tracks = recommendations.tracks;
    final genres = recommendations.genreIds;
    final filtered = genres.isNotEmpty;
    final queueId = recommendations.queueId;
    final activeQueue = context.select<NgViewModel, bool>(
      (vm) => vm.isActiveQueueId(queueId),
    );

    return Scaffold(
      drawer: const NgDrawer(),
      body: NestedScrollView(
        floatHeaderSlivers: true,
        headerSliverBuilder: (context, innerBoxIsScrolled) => [
          SliverAppBar(
            title: const Text('Recommended'),
            floating: true,
            forceElevated: innerBoxIsScrolled,
            actions: [
              IconButton(
                tooltip: 'Filter by genre',
                icon: GenreFilterIcon(selectedCount: genres.length),
                onPressed: () async {
                  final selected = await showGenreSelector(context, genres);
                  if (context.mounted) await recommendations.setGenres(selected);
                },
              ),
              IconButton(
                tooltip: 'Recommendation source',
                onPressed: recommendations.isGathering
                    ? null
                    : () => _showSources(context, recommendations),
                icon: const Icon(Icons.queue_music),
              ),
            ],
          ),
        ],
        body: Column(
          children: [
            if (recommendations.isGathering ||
                recommendations.isLoadingCache ||
                recommendations.error != null)
              Material(
                color: Theme.of(context).colorScheme.surfaceContainerHigh,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(recommendations.isGathering
                                ? 'Gathering statistics, please wait'
                                : recommendations.isLoadingCache
                                    ? 'Loading saved recommendations'
                                    : recommendations.error!),
                          ),
                        ],
                      ),
                      if (recommendations.isGathering) ...[
                        const SizedBox(height: 8),
                        LinearProgressIndicator(
                          value: recommendations.totalAuthors == 0
                              ? null
                              : recommendations.completedAuthors /
                                  recommendations.totalAuthors,
                        ),
                        if (recommendations.currentAuthor != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Text(
                              '${recommendations.currentAuthor} · page '
                              '${recommendations.currentPage}',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: recommendations.refresh,
                child: NotificationListener<ScrollUpdateNotification>(
                  onNotification: (event) {
                    if (event.metrics.axis == Axis.vertical &&
                        event.metrics.extentAfter < 300 &&
                        (event.scrollDelta ?? 0) > 0) {
                      recommendations.loadMore();
                    }
                    return false;
                  },
                  child: tracks.isEmpty
                      ? ListView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          children: [
                            SizedBox(
                              height: 240,
                              child: Center(
                                child: Padding(
                                  padding: const EdgeInsets.all(24),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(recommendations.isGathering
                                          ? 'Recommendations will appear after the update.'
                                          : recommendations.isLoadingCache
                                              ? 'Loading saved recommendations...'
                                              : filtered
                                                  ? 'No recommendations match the selected genres'
                                                  : 'Like tracks to build your recommendations.'),
                                      if (filtered &&
                                          !recommendations.isGathering &&
                                          !recommendations.isLoadingCache)
                                        TextButton(
                                          onPressed: () =>
                                              recommendations.setGenres({}),
                                          child: const Text('Clear filter'),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        )
                       : ListView.builder(
                           key: ValueKey(queueId),
                          padding: EdgeInsets.zero,
                          physics: const AlwaysScrollableScrollPhysics(),
                          itemCount: tracks.length,
                          itemBuilder: (context, index) {
                            final track = tracks[index];
                            final isLiked = library.isStagedLike(track.id);
                            return Dismissible(
                              key: ValueKey('recommended_${track.id}'),
                              direction: DismissDirection.horizontal,
                              confirmDismiss: (direction) async {
                                if (direction == DismissDirection.startToEnd) {
                                  final wasLiked = isLiked;
                                  if (isLiked) {
                                    await library.removeStagedLike(track.id);
                                  } else {
                                    await library.addStagedLike(track);
                                  }
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(wasLiked
                                            ? 'Removed from Likes'
                                            : 'Added to Likes'),
                                        action: SnackBarAction(
                                          label: 'Undo',
                                          onPressed: () {
                                            if (wasLiked) {
                                              library.addStagedLike(track);
                                            } else {
                                              library
                                                  .removeStagedLike(track.id);
                                            }
                                          },
                                        ),
                                      ),
                                    );
                                  }
                                } else {
                                  await library.addToBlacklist(track);
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content:
                                            Text('Blacklisted: ${track.title}'),
                                        action: SnackBarAction(
                                          label: 'Undo',
                                          onPressed: () => library
                                              .removeFromBlacklist(track.id),
                                        ),
                                      ),
                                    );
                                  }
                                }
                                return false;
                              },
                              background: Container(
                                color: Theme.of(context)
                                    .colorScheme
                                    .primaryContainer,
                                alignment: Alignment.centerLeft,
                                padding: const EdgeInsets.only(left: 24),
                                child: Icon(
                                  isLiked
                                      ? Icons.favorite
                                      : Icons.favorite_border,
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onPrimaryContainer,
                                ),
                              ),
                              secondaryBackground: Container(
                                color: Theme.of(context)
                                    .colorScheme
                                    .errorContainer,
                                alignment: Alignment.centerRight,
                                padding: const EdgeInsets.only(right: 24),
                                child: Icon(
                                  Icons.block,
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onErrorContainer,
                                ),
                              ),
                              child: TrackListItem(
                                track: track,
                                isLiked: isLiked,
                                highlightCurrentTrack: activeQueue,
                                 persistentArtwork: !filtered &&
                                     index < RecommendationsViewModel.pageSize,
                                resolveMissingGenre: false,
                                onTap: () {
                                  final player = context.read<NgViewModel>();
                                  player.playTrack(track,
                                      queue: tracks, queueId: queueId);
                                },
                                onLongPress: () =>
                                    showTrackContextMenu(context, track),
                              ),
                            );
                          },
                        ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
