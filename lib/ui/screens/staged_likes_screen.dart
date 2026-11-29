import 'dart:math' as math;

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../data/repository/local_db.dart';
import '../../viewmodel/library_viewmodel.dart';
import '../../viewmodel/ng_viewmodel.dart';
import '../widgets/context_menu_sheet.dart';
import '../widgets/track_list_item.dart';
import '../widgets/track_context_menu.dart';
import '../widgets/track_selection.dart';
import '../widgets/mini_player.dart';
import '../widgets/genre_selector.dart';
import '../../viewmodel/authors_viewmodel.dart';

enum _LikesMenuAction { import, clear }

class StagedLikesScreen extends StatefulWidget {
  const StagedLikesScreen({super.key});

  @override
  State<StagedLikesScreen> createState() => _StagedLikesScreenState();
}

class _StagedLikesScreenState extends State<StagedLikesScreen>
    with TrackSelection<StagedLikesScreen> {
  final _searchController = TextEditingController();
  final _likesScrollController = ScrollController();
  bool _importing = false;

  @override
  void dispose() {
    _searchController.dispose();
    _likesScrollController.dispose();
    super.dispose();
  }

  void _scrollToTop() {
    if (_likesScrollController.hasClients) _likesScrollController.jumpTo(0);
  }

  void _updateSearch() {
    _scrollToTop();
    setState(() {});
  }

  void _setGenres(LibraryViewModel library, Set<String> genres) {
    if (setEquals(library.likedGenreIds, genres)) return;
    _scrollToTop();
    library.setLikedGenres(genres);
  }

  Widget _buildSearchField() => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: TextField(
          controller: _searchController,
          enabled: !selectingTracks,
          autocorrect: false,
          textInputAction: TextInputAction.done,
          onChanged: (_) => _updateSearch(),
          decoration: InputDecoration(
            hintText: 'Search by title or artist',
            prefixIcon: const Icon(Icons.search),
            border: const OutlineInputBorder(),
            isDense: true,
            suffixIcon: _searchController.text.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Clear search',
                    icon: const Icon(Icons.clear),
                    onPressed: selectingTracks
                        ? null
                        : () {
                            _searchController.clear();
                            _updateSearch();
                          },
                  ),
          ),
        ),
      );

  Future<void> _showImportDialog() async {
    final username = await showDialog<String>(
      context: context,
      builder: (ctx) => const _ImportLikesDialog(),
    );
    if (username == null || username.isEmpty || !mounted) return;
    await _importLikes(username);
  }

  Future<void> _importLikes(String username) async {
    if (_importing) return;
    final lvm = context.read<LibraryViewModel>();
    setState(() => _importing = true);
    try {
      final result = await lvm.importLikes(username);
      if (!mounted) return;
      final message = result.tooManyFavorites
          ? 'Skipped $username: 1000 or more favorites'
          : result.countUnavailable
              ? 'Could not read $username\'s favorites count'
              : result.added > 0
                  ? 'Imported ${result.added} '
                      '${result.added == 1 ? 'like' : 'likes'}'
                  : result.found == 0
                      ? 'No likes found for $username'
                      : 'No new likes to import';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
    } catch (e) {
      if (!mounted) return;
      final message = e.toString().replaceFirst('Exception: ', '');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not import likes: $message')),
      );
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _confirmClearLikes() async {
    final lvm = context.read<LibraryViewModel>();
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear Likes'),
        content: const Text('Remove all liked tracks?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    await lvm.clearStagedLikes();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Likes cleared')),
    );
  }

  Future<void> _showLikesOptions(bool canClear) async {
    final action = await showContextMenuSheet<_LikesMenuAction>(
      context,
      (_) => ContextMenuSheet(
        header: const ContextMenuHeader(title: 'Likes'),
        actions: [
          const ContextMenuOption(
            value: _LikesMenuAction.import,
            icon: Icons.download_outlined,
            label: 'Import Likes',
          ),
          ContextMenuOption(
            value: _LikesMenuAction.clear,
            icon: Icons.delete_sweep_outlined,
            label: 'Clear Likes',
            enabled: canClear,
            destructive: true,
          ),
        ],
      ),
    );
    if (!mounted) return;
    switch (action) {
      case _LikesMenuAction.import:
        await _showImportDialog();
      case _LikesMenuAction.clear:
        await _confirmClearLikes();
      case null:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasPlayer =
        context.select<NgViewModel, bool>((vm) => vm.currentTrack != null);
    final lvm = context.watch<LibraryViewModel>();
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final authors = context.watch<AuthorsViewModel>();
    final query = _searchController.text.trim().toLowerCase();
    final likes = lvm.filteredLikedTracks.where((track) {
      final matchesSearch = query.isEmpty ||
          track.title.toLowerCase().contains(query) ||
          track.artist.toLowerCase().contains(query);
      return matchesSearch && !authors.isBlocked(track);
    }).toList();
    final genreQueueId =
        'likes:${(lvm.likedGenreIds.toList()..sort()).join(',')}';
    final queueId =
        query.isEmpty ? genreQueueId : '$genreQueueId:search:$query';
    final activeQueue = context.select<NgViewModel, bool>(
      (vm) => vm.isActiveQueueId(queueId),
    );
    final permanentIds = lvm.likedTracks
        .take(LocalDb.likesArtworkCacheLimit)
        .map((t) => t.id)
        .toSet();
    final filtered = lvm.likedGenreIds.isNotEmpty;
    final selected = selectedTracks(likes);
    final progress = _importing
        ? const PreferredSize(
            preferredSize: Size.fromHeight(3),
            child: LinearProgressIndicator(minHeight: 3),
          )
        : selectionProgress;
    final searchFontSize = theme.textTheme.bodyLarge?.fontSize ?? 16;
    final searchHeight = 16 +
        math.max(
          kMinInteractiveDimension,
          MediaQuery.textScalerOf(context).scale(searchFontSize) * 1.5 + 16,
        );

    final scaffold = Scaffold(
      backgroundColor: colorScheme.surface,
      body: SafeArea(
        child: CustomScrollView(
          controller: _likesScrollController,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            SliverAppBar(
              floating: !selectingTracks,
              snap: !selectingTracks,
              pinned: selectingTracks,
              leading: selectingTracks ? closeSelectionButton : null,
              title: selectingTracks
                  ? Text('${selected.length} selected')
                  : const Text('Likes'),
              actions: selectingTracks
                  ? selectionActions(
                      eligible: likes,
                      selected: selected,
                      groupButton: groupActionsButton(
                          selected, 'Remove from Likes', lvm.removeStagedLikes),
                    )
                  : [
                      selectTracksButton(
                          enabled: likes.isNotEmpty && !_importing),
                      IconButton(
                        tooltip: 'Filter by genre',
                        icon: GenreFilterIcon(
                          selectedCount: lvm.likedGenreIds.length,
                        ),
                        onPressed: () async {
                          final genres = await showGenreSelector(
                              context, lvm.likedGenreIds);
                          if (mounted) _setGenres(lvm, genres);
                        },
                      ),
                      IconButton(
                        icon: const Icon(Icons.more_vert),
                        tooltip: 'Likes options',
                        onPressed: _importing
                            ? null
                            : () => _showLikesOptions(lvm.likedTracks.isNotEmpty),
                      ),
                    ],
              bottom: PreferredSize(
                preferredSize: Size.fromHeight(
                  searchHeight + (progress?.preferredSize.height ?? 0),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (progress != null) progress,
                    _buildSearchField(),
                  ],
                ),
              ),
            ),
            if (likes.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          query.isEmpty
                              ? Icons.favorite_border
                              : Icons.search_off,
                          size: 64,
                          color: colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(height: 16),
                        Text(
                          query.isNotEmpty
                              ? 'No likes match your search'
                              : filtered
                                  ? 'No likes match the selected genres'
                                  : 'No liked tracks yet',
                          style: theme.textTheme.bodyLarge?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                        if (filtered)
                          TextButton(
                              onPressed: () => _setGenres(lvm, {}),
                              child: const Text('Clear filter'))
                        else if (query.isEmpty) ...[
                          const SizedBox(height: 8),
                          Text(
                            'Like a track to add it here',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              )
            else
              SliverList.builder(
                itemCount: likes.length,
                itemBuilder: (context, index) {
                  final track = likes[index];
                  return TrackListItem(
                    key: ValueKey(track.id),
                    track: track,
                    isLiked: true,
                    selection: trackSelection(track.id),
                    persistentArtwork: permanentIds.contains(track.id),
                    highlightCurrentTrack: activeQueue,
                    onTap: selectingTracks
                        ? selectionTap(track.id)
                        : () => context.read<NgViewModel>().playTrack(track,
                            queue: likes, queueId: queueId),
                    onLongPress: selectingTracks
                        ? null
                        : () => showTrackContextMenu(context, track),
                  );
                },
              ),
          ],
        ),
      ),
      bottomNavigationBar: !hasPlayer
          ? null
          : const SafeArea(
              top: false,
              child: MiniPlayer(),
            ),
    );
    return selectionBackScope(scaffold);
  }
}

class _ImportLikesDialog extends StatefulWidget {
  const _ImportLikesDialog();

  @override
  State<_ImportLikesDialog> createState() => _ImportLikesDialogState();
}

class _ImportLikesDialogState extends State<_ImportLikesDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _controller.text.trim();
    if (name.isNotEmpty) Navigator.pop(context, name);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Import Likes'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        autocorrect: false,
        textInputAction: TextInputAction.done,
        decoration: const InputDecoration(
          hintText: 'Enter your Newgrounds username...',
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: _controller,
          builder: (_, value, __) => FilledButton(
            onPressed: value.text.trim().isEmpty ? null : _submit,
            child: const Text('Import'),
          ),
        ),
      ],
    );
  }
}
