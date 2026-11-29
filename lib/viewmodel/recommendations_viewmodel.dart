import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../data/model/author.dart';
import '../data/model/playlist.dart';
import '../data/model/track.dart';
import '../data/repository/cache_manager.dart';
import '../data/repository/local_db.dart';
import '../data/repository/ng_repository.dart';
import 'library_viewmodel.dart';

class RecommendationsViewModel extends ChangeNotifier {
  final LocalDb _db = LocalDb.instance;
  final NgRepository _repo = NgRepository();
  final LibraryViewModel library;
  final void Function(String queueId, Iterable<Track> tracks)? onTracksLoaded;
  static const _background = MethodChannel('ngmusic/recommendation-progress');
  static const pageSize = LocalDb.recommendationPageSize;
  int? selectedPlaylistId;
  Set<String> _genreIds = const {};
  Set<String> get genreIds => _genreIds;
  List<Playlist> availablePlaylists = [];
  List<Track> tracks = [];
  bool hasMore = false;
  bool isLoadingCache = false;
  bool isGathering = false;
  int completedAuthors = 0;
  int totalAuthors = 0;
  String? currentAuthor;
  int currentPage = 0;
  String? error;
  int _scan = 0;
  int _read = 0;
  int _window = pageSize;
  int _filterRevision = -1;

  RecommendationsViewModel(this.library, {this.onTracksLoaded}) {
    library.addListener(_onLibraryChanged);
    _onLibraryChanged();
    _background.setMethodCallHandler((call) async {
      if (call.method == 'timeout' && isGathering) {
        _scan++;
        isGathering = false;
        error = 'Background time expired. Refresh to continue.';
        notifyListeners();
      }
    });
  }

  String get _source =>
      selectedPlaylistId == null ? 'likes' : 'playlist_$selectedPlaylistId';
  String get queueId {
    final sourceId = 'recommended:$_source';
    if (_genreIds.isEmpty) return sourceId;
    return '$sourceId:genres:${(_genreIds.toList()..sort()).join(',')}';
  }

  void _onLibraryChanged() {
    availablePlaylists =
        library.playlists.where((p) => p.id != null && p.ngId == null).toList();
    if (selectedPlaylistId != null &&
        !availablePlaylists.any((p) => p.id == selectedPlaylistId)) {
      unawaited(selectPlaylist(null));
    } else if (library.recommendationFilterRevision != _filterRevision) {
      _filterRevision = library.recommendationFilterRevision;
      unawaited(_readPage());
    }
  }

  Future<void> selectPlaylist(int? playlistId) async {
    if (selectedPlaylistId == playlistId) return;
    ++_scan;
    selectedPlaylistId = playlistId;
    isGathering = false;
    error = null;
    await _readFirstPage();
  }

  Future<void> setGenres(Set<String> ids) async {
    if (setEquals(ids, _genreIds)) return;
    _genreIds = Set.unmodifiable(ids);
    await _readFirstPage();
  }

  Future<void> _readFirstPage() {
    tracks = [];
    hasMore = false;
    _window = pageSize;
    return _readPage();
  }

  Future<void> loadMore() async {
    if (!hasMore || isLoadingCache) return;
    _window += pageSize;
    await _readPage(append: true);
  }

  Future<void> _readPage({bool append = false}) async {
    final read = ++_read;
    final source = _source;
    final genres = _genreIds;
    final playbackQueue = queueId;
    final offset = append ? tracks.length : 0;
    final limit = _window - offset;
    isLoadingCache = true;
    notifyListeners();
    try {
      final page = await _db.recommendationPage(source,
          limit: limit + 1, offset: offset, genreIds: genres);
      if (read != _read) return;
      hasMore = page.length > limit;
      final loaded = page.take(limit);
      tracks = [if (append) ...tracks, ...loaded];
      onTracksLoaded?.call(playbackQueue, loaded);
    } catch (e) {
      if (read == _read) error = 'Could not load recommendations: $e';
    } finally {
      if (read == _read) {
        isLoadingCache = false;
        notifyListeners();
      }
    }
  }

  Future<void> refresh() async {
    if (isGathering || library.isLoading) return;
    final scan = ++_scan;
    final source = _source;
    final playlistId = selectedPlaylistId;
    isGathering = true;
    completedAuthors = totalAuthors = currentPage = 0;
    currentAuthor = null;
    error = null;
    notifyListeners();
    var backgroundStarted = false;
    try {
      if (defaultTargetPlatform == TargetPlatform.android) {
        await _background.invokeMethod<void>('start', scan);
        backgroundStarted = true;
      }
      if (scan != _scan) return;
      final seeds = playlistId == null
          ? library.likedTracks
          : (await _db.getPlaylistTracks(playlistId))
              .map((row) => row.toTrack());
      final counts = <String, int>{};
      final names = <String, String>{};
      for (final track in seeds) {
        if (track.artist.isEmpty && track.authorUrl == null) continue;
        final author = Author.fromTrack(track);
        if (author.username.isEmpty || author.username == 'unknown') continue;
        names[author.username] = author.name;
        counts.update(author.username, (n) => n + 1, ifAbsent: () => 1);
      }
      final weights = <String, double>{};
      final pending = <String, int>{};
      for (final key in counts.keys) {
        if (scan != _scan) return;
        final state = await _db.recommendationAuthor(key);
        final count = state['favorite_count'] as int?;
        if (state['complete'] == 1 && count != null && count > 0) {
          weights[key] = counts[key]! / math.sqrt(count);
        }
        if (state['complete'] != 1 ||
            state['like_version'] != state['scanned_version']) {
          pending[key] = state['like_version'] as int;
        }
      }
      if (scan != _scan) return;
      totalAuthors = pending.length;
      for (final entry in pending.entries) {
        if (completedAuthors > 0) {
          await Future<void>.delayed(const Duration(seconds: 1));
        }
        if (scan != _scan) return;
        final key = entry.key;
        currentAuthor = names[key];
        currentPage = 1;
        await _progress(scan, backgroundStarted);
        try {
          final count =
              await _collectAuthor(scan, key, entry.value, backgroundStarted);
          if (scan != _scan) return;
          weights[key] = count == 0 ? 0 : counts[key]! / math.sqrt(count);
        } on NgRateLimitException {
          if (scan != _scan) return;
          error = 'Newgrounds is rate-limiting requests. Refresh to continue.';
          break;
        } catch (e) {
          if (scan != _scan) return;
          error ??= 'Some favorite lists could not be loaded.';
          debugPrint('[recommendations] $key: $e');
        }
        completedAuthors++;
        await _progress(scan, backgroundStarted);
      }
      if (scan != _scan) return;
      await _db.rebuildRecommendationScores(weights, source: source);
      if (scan != _scan) return;
      _window = pageSize;
      await _readPage();
      if (scan != _scan) return;
      final firstPage = await _db.recommendationPage(source, limit: pageSize);
      if (scan != _scan) return;
      unawaited(CacheManager.instance.preloadPermanentIcons(firstPage));
    } catch (e) {
      if (scan == _scan) error = 'Could not refresh recommendations: $e';
    } finally {
      try {
        if (backgroundStarted) {
          await _background.invokeMethod<void>('finish', scan);
        }
      } finally {
        if (scan == _scan) {
          isGathering = false;
          currentAuthor = null;
          notifyListeners();
        }
      }
    }
  }

  Future<void> _progress(int scan, bool backgroundStarted) async {
    if (scan != _scan) return;
    notifyListeners();
    if (backgroundStarted) {
      await _background.invokeMethod<void>('progress', {
        'scan': scan,
        'completed': completedAuthors,
        'total': totalAuthors,
        'author': currentAuthor,
        'page': currentPage,
      });
    }
  }

  Future<int> _collectAuthor(
      int scan, String key, int version, bool backgroundStarted) async {
    final first = await _repo.getFavoritesPage(key);
    final info = first.count;
    if (info.isUnknown) throw const FormatException('Missing favorites count');
    // As before, a rounded header (e.g. "3K") cannot be used as a denominator.
    final count = info.count ?? 0;
    final tracks = <String, Track>{};
    var page = first;
    final visited = <String>{};
    while (count > 0 && scan == _scan) {
      if (currentPage > 1 && page.tracks.isEmpty) {
        throw const FormatException(
            'Missing favorite tracks on continuation page');
      }
      for (final track in page.tracks) {
        tracks.putIfAbsent(track.id, () => track);
        if (tracks.length == LocalDb.recommendationFavoriteLimit) break;
      }
      final next = page.next;
      if (next == null ||
          tracks.length >= LocalDb.recommendationFavoriteLimit ||
          currentPage >= 10 ||
          !visited.add(next)) {
        break;
      }
      await Future<void>.delayed(const Duration(seconds: 1));
      if (scan != _scan) return 0;
      currentPage++;
      await _progress(scan, backgroundStarted);
      page = await _repo.getFavoritesPage(key, url: next);
    }
    if (scan == _scan) {
      await _db.saveRecommendationAuthor(
          key, version, count, tracks.values.toList());
    }
    return count;
  }

  @override
  void dispose() {
    _read++;
    _scan++;
    _background.setMethodCallHandler(null);
    library.removeListener(_onLibraryChanged);
    super.dispose();
  }
}
