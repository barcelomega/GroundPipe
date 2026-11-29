import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../data/model/track.dart';
import '../../services/track_downloader.dart';
import '../../viewmodel/library_viewmodel.dart';
import 'add_to_playlist_sheet.dart';
import 'context_menu_sheet.dart';
import 'track_artwork.dart';

enum _BatchAction {
  addToPlaylist('Add to playlist', Icons.playlist_add),
  cache('Cache offline', Icons.push_pin_outlined),
  uncache('Remove from cache', Icons.push_pin),
  download('Download', Icons.file_download_outlined),
  remove(null, Icons.delete_outline);

  const _BatchAction(this.label, this.icon);

  final String? label;
  final IconData icon;
}

mixin TrackSelection<T extends StatefulWidget> on State<T> {
  static const _batchProgress = MethodChannel('ngmusic/track-batch-progress');
  static int _nextBatchId = 0;
  static int? _notificationBatch;

  final _selectedIds = <String>{};
  bool selectingTracks = false;
  bool _working = false;
  bool _stopRequested = false;
  double? _progress;

  List<Track> selectedTracks(List<Track> tracks) => _selectedIds.isEmpty
      ? []
      : tracks.where((track) => _selectedIds.contains(track.id)).toList();

  bool? trackSelection(String id) =>
      selectingTracks ? _selectedIds.contains(id) : null;

  VoidCallback? selectionTap(String id) => _working
      ? null
      : () => setState(() {
            if (!_selectedIds.remove(id)) _selectedIds.add(id);
          });

  void _clearSelection() {
    selectingTracks = false;
    _selectedIds.clear();
  }

  Widget selectionBackScope(Widget child) => PopScope(
        canPop: !selectingTracks,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && selectingTracks && !_working) {
            setState(_clearSelection);
          }
        },
        child: child,
      );

  Widget selectTracksButton({required bool enabled}) => IconButton(
        tooltip: 'Select tracks',
        icon: const Icon(Icons.checklist),
        onPressed:
            enabled ? () => setState(() => selectingTracks = true) : null,
      );

  Widget get closeSelectionButton => IconButton(
        tooltip: 'Close selection',
        icon: const Icon(Icons.close),
        onPressed: _working ? null : () => setState(_clearSelection),
      );

  PreferredSizeWidget? get selectionProgress => _progress != null
      ? PreferredSize(
          preferredSize: const Size.fromHeight(3),
          child: LinearProgressIndicator(value: _progress, minHeight: 3),
        )
      : null;

  List<Widget> selectionActions({
    required List<Track> eligible,
    required List<Track> selected,
    Widget? groupButton,
  }) {
    if (_progress != null) {
      return [
        IconButton(
          tooltip: 'Stop after current track',
          icon: const Icon(Icons.stop_circle_outlined),
          onPressed: _stopRequested
              ? null
              : () => setState(() => _stopRequested = true),
        ),
      ];
    }

    final allSelected =
        selected.isNotEmpty && eligible.length == selected.length;
    return [
      IconButton(
        tooltip: allSelected ? 'Deselect all' : 'Select all',
        icon: Icon(allSelected ? Icons.deselect : Icons.select_all),
        onPressed: _working || eligible.isEmpty
            ? null
            : () => setState(() {
                  _selectedIds.clear();
                  if (!allSelected) {
                    _selectedIds.addAll(eligible.map((t) => t.id));
                  }
                }),
      ),
      if (groupButton != null) groupButton,
    ];
  }

  Widget groupActionsButton(
    List<Track> tracks,
    String removeLabel,
    Future<void> Function(List<String>) onRemove,
  ) =>
      IconButton(
        tooltip: 'Group actions',
        icon: const Icon(Icons.more_vert),
        onPressed: _working || tracks.isEmpty
            ? null
            : () => showSelectionActions(tracks, removeLabel, onRemove),
      );

  Future<void> showSelectionActions(
    List<Track> tracks,
    String removeLabel,
    Future<void> Function(List<String>) onRemove,
  ) async {
    if (_working || tracks.isEmpty) return;
    final library = context.read<LibraryViewModel>();
    setState(() => _working = true);
    _BatchAction? action;
    try {
      bool? allCached;
      try {
        allCached = await library.areTracksCached(tracks.map((t) => t.id));
      } catch (error) {
        debugPrint('Could not check track cache: $error');
      }
      if (!mounted) return;
      action = await showContextMenuSheet<_BatchAction>(
        context,
        (_) => _SelectionActionsSheet(
          tracks: tracks,
          allCached: allCached,
          removeLabel: removeLabel,
        ),
      );
    } finally {
      if (mounted) setState(() => _working = false);
    }
    if (action != null && mounted) {
      await _applyAction(action, tracks, removeLabel, onRemove);
    }
  }

  Future<void> _applyAction(
    _BatchAction action,
    List<Track> tracks,
    String removeLabel,
    Future<void> Function(List<String>) onRemove,
  ) async {
    if (_working) return;
    final library = context.read<LibraryViewModel>();
    final noun = tracks.length == 1 ? 'track' : 'tracks';
    setState(() => _working = true);
    try {
      final String message;
      switch (action) {
        case _BatchAction.addToPlaylist:
          final playlist = await showAddToPlaylistSheet(context,
              tracks: tracks, lvm: library);
          if (playlist == null || !mounted) return;
          await library.addTracksToPlaylist(playlist, tracks);
          message = 'Added to "${playlist.name}"';
        case _BatchAction.cache:
          message = await _forEachTrack(tracks, 'Cached',
              (track) async => await library.cacheTrack(track) != null);
        case _BatchAction.uncache:
          final confirmed = await _confirmRemoval('Remove from cache',
              'Remove offline audio for ${tracks.length} selected $noun?');
          if (!confirmed || !mounted) return;
          final removed =
              await library.removeCachedTracks(tracks.map((track) => track.id));
          message = 'Removed $removed of ${tracks.length} from cache';
        case _BatchAction.download:
          final folder = await TrackDownloader.chooseFolder();
          if (folder == null) return;
          try {
            if (!mounted) return;
            message = await _forEachTrack(tracks, 'Downloaded', (track) async {
              await TrackDownloader.downloadToFolder(track, folder);
              return true;
            }, downloading: true);
          } finally {
            await TrackDownloader.releaseFolder();
          }
        case _BatchAction.remove:
          final confirmed = await _confirmRemoval(
              removeLabel, 'Remove ${tracks.length} selected $noun?');
          if (!confirmed || !mounted) return;
          await onRemove(tracks.map((track) => track.id).toList());
          if (mounted) _clearSelection();
          message = 'Removed ${tracks.length} $noun';
      }
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(message)));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Group action failed: $error')));
      }
    } finally {
      if (mounted) {
        setState(() {
          _working = false;
          _progress = null;
          _stopRequested = false;
        });
      }
    }
  }

  Future<bool> _confirmRemoval(String title, String message) async {
    return await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(title),
            content: Text(message),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Remove'),
              ),
            ],
          ),
        ) ==
        true;
  }

  Future<String> _forEachTrack(
    List<Track> tracks,
    String verb,
    Future<bool> Function(Track) perform, {
    bool downloading = false,
  }) async {
    var attempted = 0;
    var succeeded = 0;
    setState(() => _progress = 0);
    final batch = ++_nextBatchId;
    final notified = await _notify('start', {
      'batch': batch,
      'total': tracks.length,
      'download': downloading,
    });
    if (notified) {
      _notificationBatch = batch;
      _batchProgress.setMethodCallHandler((call) async {
        if (call.method == 'timeout' && call.arguments == batch && mounted) {
          setState(() => _stopRequested = true);
        }
      });
    }
    try {
      for (final track in tracks) {
        if (!mounted || _stopRequested) break;
        if (notified) {
          await _notify('progress', {
            'batch': batch,
            'completed': attempted,
            'current': track.title,
          });
        }
        try {
          if (await perform(track)) succeeded++;
        } catch (error) {
          debugPrint('$verb: track ${track.id} failed: $error');
        }
        attempted++;
        if (mounted) setState(() => _progress = attempted / tracks.length);
      }
      if (notified) {
        await _notify('progress', {'batch': batch, 'completed': attempted});
      }
    } finally {
      if (notified) {
        if (_notificationBatch == batch) {
          _batchProgress.setMethodCallHandler(null);
          _notificationBatch = null;
        }
        await _notify('finish', {'batch': batch});
      }
    }
    final failed = attempted - succeeded;
    return '$verb $succeeded of ${tracks.length} tracks'
        '${failed > 0 ? ' · $failed failed' : ''}'
        '${attempted < tracks.length ? ' · stopped' : ''}';
  }

  Future<bool> _notify(String method, Map<String, Object> args) async {
    try {
      await _batchProgress.invokeMethod<void>(method, args);
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (error) {
      if (error.code == 'BUSY') rethrow;
      debugPrint('Track batch notification: $error');
      return false;
    }
  }
}

class _SelectionActionsSheet extends StatelessWidget {
  const _SelectionActionsSheet({
    required this.tracks,
    required this.allCached,
    required this.removeLabel,
  });

  final List<Track> tracks;
  final bool? allCached;
  final String removeLabel;

  @override
  Widget build(BuildContext context) {
    final previews = tracks.take(3).toList();
    const size = 56.0;
    const offset = 15.0;
    final actions = [
      _BatchAction.addToPlaylist,
      allCached == true ? _BatchAction.uncache : _BatchAction.cache,
      _BatchAction.download,
      _BatchAction.remove,
    ];
    return ContextMenuSheet(
      header: ContextMenuHeader(
        title: '${tracks.length} selected elements',
        leading: SizedBox(
          width: size + (previews.length - 1) * offset,
          height: size,
          child: Stack(
            children: [
              for (var i = previews.length - 1; i >= 0; i--)
                PositionedDirectional(
                  start: i * offset,
                  child: TrackArtwork(
                    track: previews[i],
                    size: size,
                    radius: size / 2,
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        for (final action in actions)
          ContextMenuOption(
            value: action,
            icon: action.icon,
            label: action.label ?? removeLabel,
            enabled: action != _BatchAction.cache || allCached != null,
            destructive: action == _BatchAction.remove,
          ),
      ],
    );
  }
}
