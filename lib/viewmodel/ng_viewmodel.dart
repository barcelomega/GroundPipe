import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/model/track.dart';
import '../data/repository/local_db.dart';
import '../data/repository/ng_repository.dart';
import '../data/repository/cache_manager.dart';
import '../data/repository/cover_failure_cache.dart';
import '../data/repository/waveform_cache.dart';
import '../data/repository/multi_genre_feed.dart';
import '../player/ng_audio_handler.dart';
import '../player/shuffle_session.dart';
import 'authors_viewmodel.dart';
import 'library_viewmodel.dart';

enum NgTab { featured, latest, popular, topRated }

class TabState {
  List<Track> tracks = [];
  bool isLoading = false;
  bool isLoadingMore = false;
  String? error;
  int offset = 0;
  bool hasMore = false;
  bool loaded = false;
  int generation = 0;
}

class NgViewModel extends ChangeNotifier {
  final NgRepository _repo = NgRepository();
  final NgAudioHandler audioHandler;

  final AuthorsViewModel? _authors;
  final LibraryViewModel? _library;

  NgViewModel(this.audioHandler,
      {AuthorsViewModel? authors, LibraryViewModel? library})
      : _authors = authors,
        _library = library {
    _authors?.addListener(_onAuthorsChanged);
    _library?.addListener(_onLibraryChanged);
    audioHandler.playingStream.listen((_) => notifyListeners());
    audioHandler.processingStateStream.listen((state) {
      notifyListeners();
      if (state == NgProcessingState.completed) _onTrackCompleted();
    });
    audioHandler.positionStream.listen((_) => notifyListeners());
    audioHandler.durationStream.listen((_) => notifyListeners());

    audioHandler.onSkipToNext = playNext;
    audioHandler.onSkipToPrevious = playPrev;
    audioHandler.onToggleLike = _toggleCurrentTrackLike;

    _tabs[NgTab.featured]!.hasMore = true;
    _tabs[NgTab.latest]!.hasMore = true;
    _tabs[NgTab.popular]!.hasMore = true;
    _tabs[NgTab.topRated]!.hasMore = true;

    loadTab(NgTab.featured);
    unawaited(reloadPlayerSettings());
  }

  void _onAuthorsChanged() {
    final track = currentTrack;
    if (track != null && _authors!.isBlocked(track)) {
      _playGen++;
      currentTrack = null;
      _shuffleSession = null;
      isLoadingTrack = false;
      audioHandler.stop();
      _lastNotificationLiked = false;
      unawaited(audioHandler.setLiked(false));
    }
    _refreshQueue();
    _syncSkipControls();
    notifyListeners();
  }

  void _onLibraryChanged() => _syncNotificationLike();

  bool? _lastNotificationLiked;

  void _syncNotificationLike() {
    final track = currentTrack;
    final library = _library;
    if (track == null || library == null) return;
    final liked = library.isStagedLike(track.id);
    if (_lastNotificationLiked == liked) return;
    _lastNotificationLiked = liked;
    unawaited(audioHandler.setLiked(liked));
  }

  bool _likeBusy = false;

  Future<void> _toggleCurrentTrackLike() async {
    final track = currentTrack;
    final library = _library;
    if (track == null || library == null || _likeBusy) return;
    _likeBusy = true;
    try {
      if (library.isStagedLike(track.id)) {
        await library.removeStagedLike(track.id);
      } else {
        await library.addStagedLike(track);
      }
    } catch (_) {
      // Leave the notification state unchanged if storage fails.
      return;
    } finally {
      _likeBusy = false;
    }
    _syncNotificationLike();
    if (!_disposed) notifyListeners();
  }

  final _tabs = {
    NgTab.featured: TabState(),
    NgTab.latest: TabState(),
    NgTab.popular: TabState(),
    NgTab.topRated: TabState(),
  };

  final _genreFeeds = <NgTab, MultiGenreFeed>{};

  TabState stateOf(NgTab tab) => _tabs[tab]!;
  int _filterGeneration = 0;
  String tabQueueId(NgTab tab) => 'discover:${tab.name}:$_filterGeneration';
  String get searchQueueId => 'discover:search:$_lastQuery';

  Track? currentTrack;
  bool isLoadingTrack = false;
  String? playError;
  NgTab _activeTab = NgTab.featured;

  bool get isPlaying => audioHandler.isPlaying;
  Duration get position => audioHandler.position;
  Duration? get duration => audioHandler.duration;
  double get playbackProgress {
    final total = duration?.inMilliseconds ?? 0;
    return total > 0 ? (position.inMilliseconds / total).clamp(0.0, 1.0) : 0;
  }

  NgProcessingState get processingState => audioHandler.processingState;

  List<Track> searchResults = [];
  bool isSearching = false;
  bool isLoadingMoreSearch = false;
  String? searchError;
  String _lastQuery = '';
  bool _searchHasMore = false;
  int _searchOffset = 0;
  int _searchGen = 0;

  String get lastQuery => _lastQuery;
  bool get searchHasMore => _searchHasMore;

  void setActiveTab(NgTab tab) {
    if (tab == _activeTab) return;
    _activeTab = tab;
    loadTab(tab);
  }

  void loadTab(NgTab tab) {
    final s = _tabs[tab]!;
    if (s.loaded && s.tracks.isNotEmpty) return;
    _genreFeeds.remove(tab);
    s.tracks = [];
    s.offset = 0;
    s.error = null;
    s.loaded = false;
    s.isLoading = true;
    s.isLoadingMore = false;
    final generation = ++s.generation;
    notifyListeners();

    _fetchForTabPage(tab, 0).then((page) {
      if (generation != s.generation) return;
      final seen = <String>{};
      s.tracks = page.tracks.where((t) => seen.add(t.id)).toList();
      _appendQueuePage(tabQueueId(tab), s.tracks);
      s.offset = page.nextOffset;
      s.hasMore = page.hasMore;
      s.isLoading = false;
      s.loaded = true;
      notifyListeners();
    }).catchError((e) {
      if (generation != s.generation) return;
      s.error = _errText(e, 'Ошибка загрузки');
      s.isLoading = false;
      notifyListeners();
    });
  }

  void reloadTab(NgTab tab) {
    _tabs[tab]!.loaded = false;
    loadTab(tab);
  }

  Future<void> loadMoreForTab(NgTab tab) async {
    final s = _tabs[tab]!;
    if (s.isLoading || s.isLoadingMore || !s.hasMore) return;

    s.isLoadingMore = true;
    final generation = s.generation;
    notifyListeners();

    try {
      final page = await _fetchForTabPage(tab, s.offset);
      if (generation != s.generation) return;
      s.offset = page.nextOffset;
      s.hasMore = page.hasMore;
      final more = page.tracks;
      if (more.isNotEmpty) {
        final ids = s.tracks.map((t) => t.id).toSet();
        final fresh = more.where((t) => ids.add(t.id)).toList();
        s.tracks = [...s.tracks, ...fresh];
        _appendQueuePage(tabQueueId(tab), fresh);
      }
    } catch (e) {
      if (generation != s.generation) return;
      s.error = _errText(e, 'Ошибка');
    } finally {
      if (generation == s.generation) {
        s.isLoadingMore = false;
        notifyListeners();
      }
    }
  }

  Future<List<Track>> _fetchForTab(NgTab tab, int offset, {String? genre}) {
    return switch (tab) {
      NgTab.featured => _repo.getFeaturedTracks(
          offset: offset,
          genre: genre,
          sort: filterSort,
          artistType: filterArtistType,
          after: filterAfter,
          before: filterBefore,
        ),
      NgTab.latest => _repo.getBrowseTracks(
          offset: offset,
          genre: genre,
          sort: filterSort,
          artistType: filterArtistType,
          after: filterAfter,
          before: filterBefore,
        ),
      NgTab.popular => _repo.getPopularTracks(
          offset: offset,
          genre: genre,
          sort: filterSort,
          artistType: filterArtistType,
          after: filterAfter,
          before: filterBefore,
        ),
      NgTab.topRated => _repo.getTopRatedTracks(offset: offset, genre: genre),
    };
  }

  Future<({List<Track> tracks, int nextOffset, bool hasMore})> _fetchForTabPage(
      NgTab tab, int offset) async {
    final selectedIds = multiGenres;
    if (selectedIds.isEmpty) {
      final received = await _fetchForTab(tab, offset);
      return (
        tracks: received,
        nextOffset: offset + received.length,
        hasMore: received.isNotEmpty,
      );
    }

    final feed = _genreFeedFor(tab, selectedIds);
    final tracks = await feed.take(MultiGenreFeed.pageSize);
    return (
      tracks: tracks,
      nextOffset: 0,
      hasMore: feed.hasMore,
    );
  }

  GenreSort get _genreSort => switch (filterSort) {
        'score' => GenreSort.score,
        'views' => GenreSort.views,
        _ => GenreSort.date,
      };

  MultiGenreFeed _genreFeedFor(NgTab tab, Set<String> selectedIds) {
    final existing = _genreFeeds[tab];
    if (existing != null && existing.matches(selectedIds, _genreSort)) {
      return existing;
    }
    final feed = MultiGenreFeed(
      genres: selectedIds.toList()..sort(),
      sort: _genreSort,
      loadPage: (genreId, offset) => _fetchForTab(tab, offset, genre: genreId),
    );
    _genreFeeds[tab] = feed;
    return feed;
  }

  Set<String> multiGenres = {};

  // Filter parameters
  String? filterSort = 'date';
  String? filterArtistType = 'approved';
  String? filterAfter;
  String? filterBefore;

  /// Applies every Discover filter in one step so the tab is loaded only once.
  void applyDiscoverFilters({
    required Set<String> genres,
    String? sort,
    String? artistType,
    String? after,
    String? before,
    NgTab? tab,
  }) {
    multiGenres = Set.of(genres);
    filterSort = sort;
    filterArtistType = artistType;
    filterAfter = after;
    filterBefore = before;
    _filterGeneration++;
    _resetTabs();
    final target = tab ?? _activeTab;
    _activeTab = target;
    loadTab(target);
  }

  void _resetTabs() {
    _genreFeeds.clear();
    for (final s in _tabs.values) {
      s.tracks = [];
      s.offset = 0;
      s.error = null;
      s.loaded = false;
      s.hasMore = true;
      s.isLoading = false;
      s.isLoadingMore = false;
      s.generation++;
    }
  }

  Future<void> search(String query) async {
    final q = query.trim();
    if (q.isEmpty) return;
    final gen = ++_searchGen;
    _lastQuery = q;
    _searchOffset = 0;
    _searchHasMore = true;
    searchResults = [];
    isSearching = true;
    isLoadingMoreSearch = false;
    searchError = null;
    notifyListeners();

    try {
      if (RegExp(r'^\d{4,8}$').hasMatch(q)) {
        final byId = await _repo.getTrackById(q);
        if (gen != _searchGen) return;
        searchResults = byId != null ? [byId] : [];
        _searchHasMore = false;
        if (byId == null) {
          searchError = 'No track #$q on Newgrounds.';
        }
      } else {
        final found = await _repo.searchTracks(q, offset: 0);
        if (gen != _searchGen) return;
        final seen = <String>{};
        searchResults = found.where((t) => seen.add(t.id)).toList();
        _searchHasMore = found.isNotEmpty;
      }
      _appendQueuePage(searchQueueId, searchResults);
    } catch (e) {
      if (gen == _searchGen) searchError = _errText(e, 'Ошибка поиска');
    } finally {
      if (gen == _searchGen) {
        isSearching = false;
        notifyListeners();
      }
    }
  }

  Future<void> loadMoreSearch() async {
    if (!_searchHasMore || isSearching || isLoadingMoreSearch) return;
    final gen = _searchGen;
    final query = _lastQuery;
    final offset = _searchOffset + 24;
    isLoadingMoreSearch = true;
    notifyListeners();
    try {
      final more = await _repo.searchTracks(query, offset: offset);
      if (gen != _searchGen) return;
      _searchOffset = offset;
      final seen = searchResults.map((t) => t.id).toSet();
      final fresh = more.where((t) => seen.add(t.id)).toList();
      searchResults = [...searchResults, ...fresh];
      _appendQueuePage(searchQueueId, fresh);
      _searchHasMore = more.isNotEmpty && fresh.isNotEmpty;
    } catch (_) {
      // Keep the current page visible; stop the sentinel from retrying
      // in a tight loop until the user refreshes.
      if (gen == _searchGen) _searchHasMore = false;
    } finally {
      if (gen == _searchGen) {
        isLoadingMoreSearch = false;
        notifyListeners();
      }
    }
  }

  void clearSearch() {
    _searchGen++;
    searchResults = [];
    _lastQuery = '';
    _searchHasMore = false;
    _searchOffset = 0;
    isSearching = false;
    isLoadingMoreSearch = false;
    searchError = null;
    notifyListeners();
  }

  bool get isInSearch => _lastQuery.isNotEmpty;

  // The player owns the snapshot. Index it by NG ID so overlapping pages
  // can be merged in page order without scanning the whole playing queue.
  Map<String, Track> _contextTracks = {};
  List<Track> _queue = const [];
  Object? _queueId;
  ShuffleSession? _shuffleSession;

  /// Whether [tracks] is the queue the player is currently moving through.
  ///
  /// A [queueId] identifies the list itself, so pagination can append tracks
  /// without making that list look inactive. Without an ID, compare the track
  /// IDs in order because lists build new objects on every frame.
  bool isActiveQueue(List<Track> tracks, {Object? queueId}) {
    if (queueId != null) return isActiveQueueId(queueId);
    return _sameQueue(tracks);
  }

  /// Whether the list identified by [queueId] owns the current queue.
  bool isActiveQueueId(Object? queueId) =>
      queueId != null && queueId == _queueId;

  bool _sameQueue(List<Track> tracks) {
    if (tracks.length != _queue.length) return false;
    for (var i = 0; i < tracks.length; i++) {
      if (tracks[i].id != _queue[i].id) return false;
    }
    return true;
  }

  void _refreshQueue() {
    _queue = _contextTracks.values
        .where((t) => _authors?.isBlocked(t) != true)
        .toList();
    _shuffleSession?.updateQueue(_queue);
  }

  /// A page arriving from a network list extends only that list's queue.
  /// It is not a manual selection: keep playback and Back/Forward history.
  void extendQueue(Object queueId, Iterable<Track> page) {
    if (_appendQueuePage(queueId, page)) notifyListeners();
  }

  bool _appendQueuePage(Object queueId, Iterable<Track> page) {
    if (!isActiveQueueId(queueId)) return false;
    final previousLength = _queue.length;
    for (final track in page) {
      if (_contextTracks.containsKey(track.id) ||
          _library?.isBlacklisted(track.id) == true ||
          _authors?.isBlocked(track) == true) {
        continue;
      }
      _contextTracks[track.id] = track;
      _queue.add(track);
      _shuffleSession?.addTrack(track);
    }
    if (_queue.length == previousLength) return false;
    _syncSkipControls();
    return true;
  }

  String _errText(Object e, String prefix) => e is NgSiteDownException
      ? 'Newgrounds лежит: на сайте техработы, приложение ни при чём. Попробуй позже.'
      : '$prefix: $e';

  static const _kPlayerShuffle = 'player_shuffle';
  static const _kPlayerRepeat = 'player_repeat';
  static const _kPlayerSpeed = 'player_speed';
  static const _kPlayerPitch = 'player_pitch';
  static const _kPlayerSpeedPitchChained = 'player_speed_pitch_chained';

  bool _shuffle = false;
  bool get shuffle => _shuffle;

  int _repeat = 0;
  int get repeat => _repeat;

  double _playbackSpeed = 1.0;
  double get playbackSpeed => _playbackSpeed;

  double _playbackPitch = 0.0;
  double get playbackPitch => _playbackPitch;

  bool _speedPitchChained = false;
  bool get speedPitchChained => _speedPitchChained;

  bool _disposed = false;

  Future<void> reloadPlayerSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedShuffle = prefs.getBool(_kPlayerShuffle) ?? false;
      if (savedShuffle != _shuffle) _setShuffle(savedShuffle);
      final repeat = prefs.getInt(_kPlayerRepeat) ?? 0;
      _repeat = repeat >= 0 && repeat <= 2 ? repeat : 0;
      _playbackSpeed = (prefs.getDouble(_kPlayerSpeed) ?? 1.0).clamp(0.2, 3.0);
      _playbackPitch =
          (prefs.getDouble(_kPlayerPitch) ?? 0.0).clamp(-12.0, 12.0);
      _speedPitchChained = prefs.getBool(_kPlayerSpeedPitchChained) ?? false;
      // Push the restored values to the audio engine. Without this the sliders
      // show the saved speed/pitch but playback keeps the defaults.
      unawaited(audioHandler.setSpeed(_playbackSpeed));
      unawaited(audioHandler.setPitch(_playbackPitch));
      if (!_disposed) {
        _syncSkipControls();
        notifyListeners();
      }
    } catch (_) {
      // Preferences are best-effort; keep the defaults.
    }
  }

  Future<void> _persistPlayerSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kPlayerShuffle, _shuffle);
      await prefs.setInt(_kPlayerRepeat, _repeat);
      await prefs.setDouble(_kPlayerSpeed, _playbackSpeed);
      await prefs.setDouble(_kPlayerPitch, _playbackPitch);
      await prefs.setBool(_kPlayerSpeedPitchChained, _speedPitchChained);
    } catch (_) {
      // Ignore storage failures.
    }
  }

  void toggleShuffle() {
    _setShuffle(!_shuffle);
    _syncSkipControls();
    unawaited(_persistPlayerSettings());
    notifyListeners();
  }

  void _setShuffle(bool enabled) {
    _shuffle = enabled;
    final current = currentTrack;
    _shuffleSession =
        enabled && current != null ? ShuffleSession(current, _queue) : null;
  }

  void cycleRepeat() {
    _repeat = (_repeat + 1) % 3;
    _syncSkipControls();
    unawaited(_persistPlayerSettings());
    notifyListeners();
  }

  void setPlaybackSpeed(double speed) {
    _playbackSpeed = speed.clamp(0.2, 3.0);
    if (_speedPitchChained) {
      _playbackPitch =
          ((math.log(_playbackSpeed) / math.ln2) * 12).clamp(-12.0, 12.0);
    }
    unawaited(audioHandler.setSpeed(_playbackSpeed));
    if (_speedPitchChained) {
      unawaited(audioHandler.setPitch(_playbackPitch));
    }
    unawaited(_persistPlayerSettings());
    notifyListeners();
  }

  void setPlaybackPitch(double semitones) {
    _playbackPitch = semitones.clamp(-12.0, 12.0);
    if (_speedPitchChained) {
      _playbackSpeed =
          (math.pow(2.0, _playbackPitch / 12) as double).clamp(0.2, 3.0);
    }
    unawaited(audioHandler.setPitch(_playbackPitch));
    if (_speedPitchChained) {
      unawaited(audioHandler.setSpeed(_playbackSpeed));
    }
    unawaited(_persistPlayerSettings());
    notifyListeners();
  }

  void toggleSpeedPitchChain() {
    _speedPitchChained = !_speedPitchChained;
    unawaited(_persistPlayerSettings());
    notifyListeners();
  }

  int _playGen = 0;
  int _gainRevision = 0;
  int? _trackGainDb;
  int? get trackGainDb => _trackGainDb;

  Future<void> setTrackGain(String trackId, int gainDb) async {
    if (currentTrack?.id != trackId ||
        _trackGainDb == null ||
        gainDb == _trackGainDb) {
      return;
    }
    RangeError.checkValueInInterval(
        gainDb, LocalDb.minTrackGainDb, LocalDb.maxTrackGainDb);
    final gen = _playGen;
    final revision = ++_gainRevision;
    try {
      await Future.wait([
        LocalDb.instance.setTrackGain(trackId, gainDb),
        _applyTrackGain(trackId, gainDb),
      ]);
    } catch (_) {
      // Recover the committed setting only if this edit is still on screen.
      if (!_disposed && gen == _playGen && revision == _gainRevision) {
        await reloadTrackGain();
      }
      rethrow;
    }
  }

  Future<void> reloadTrackGain() async {
    final id = currentTrack?.id;
    if (id == null || _trackGainDb == null) return;
    final gen = _playGen;
    final revision = ++_gainRevision;
    final gainDb = await LocalDb.instance.getTrackGain(id);
    if (_disposed || gen != _playGen || revision != _gainRevision) return;
    await _applyTrackGain(id, gainDb);
  }

  Future<void> _applyTrackGain(String id, int gainDb) {
    _trackGainDb = gainDb;
    notifyListeners();
    return audioHandler.setTrackGain(id, gainDb);
  }

  Future<Track?> resolveLinkedTrack(String id) async {
    // A cold-start intent can arrive before LibraryViewModel finishes loading.
    if (await LocalDb.instance.isBlacklisted(id)) return null;
    if (currentTrack?.id == id) return currentTrack;
    return await CacheManager.instance.getPinnedTrack(id) ??
        await _repo.getTrackById(id);
  }

  Future<void> playTrack(
    Track track, {
    List<Track>? queue,
    Object? queueId,
  }) async {
    if (_authors?.isBlocked(track) == true) return;
    final previousQueue = _queue;
    final previousQueueId = _queueId;
    final tracks =
        queue ?? (isInSearch ? searchResults : _tabs[_activeTab]!.tracks);
    _contextTracks = {for (final item in tracks) item.id: item};
    _queueId = queueId;
    _shuffleSession = null;
    _refreshQueue();
    // A stable list ID survives pagination and refreshes. Without one, the
    // queue content is the only identity available.
    final sameQueue = queueId != null
        ? queueId == previousQueueId
        : _sameQueue(previousQueue);
    if (_shuffle) _shuffleSession = ShuffleSession(track, _queue);
    // Re-selecting the current track in the same list keeps it playing.
    // Selecting it from another list restarts it there.
    if (sameQueue &&
        currentTrack?.id == track.id &&
        !isLoadingTrack &&
        audioHandler.isPlaying) {
      _syncSkipControls();
      notifyListeners();
      return;
    }
    await _startTrack(track);
  }

  Future<void> _startTrack(Track track) async {
    final gen = ++_playGen;
    currentTrack = track;
    _syncSkipControls();
    _trackGainDb = null;
    _syncNotificationLike();
    isLoadingTrack = true;
    playError = null;
    _lastCompletedId = null;

    // Waveform loading is independent of the MP3 source and starts before
    // notifying the player. Widgets join this same request when opened.
    unawaited(WaveformImageCache.instance.prepare(track));
    CoverFailureCache.instance.keepOnly(track.id);
    notifyListeners();

    try {
      await audioHandler.stop();
    } catch (_) {}
    if (gen != _playGen) return;

    try {
      // Check if track is cached
      final cachedPath = await CacheManager.instance.getCachedPath(track.id);
      final cachedArtwork =
          await CacheManager.instance.getCachedArtworkPath(track.id);
      if (gen != _playGen) return;
      track.localCoverPath = cachedArtwork;
      if (cachedArtwork != null) notifyListeners();

      final url = cachedPath == null
          ? await _repo.getMp3Url(track)
          : Uri.file(cachedPath).toString();
      if (gen != _playGen) return;
      if (url == null || url.isEmpty) {
        playError = 'No audio URL available';
        return;
      }
      final gainDb = await LocalDb.instance.getTrackGain(track.id);
      if (gen != _playGen) return;
      _trackGainDb = gainDb;
      await audioHandler.playUrl(url,
          trackId: track.id,
          gainDb: gainDb,
          title: track.title,
          artist: track.artist,
          artworkUri: cachedArtwork != null
              ? Uri.file(cachedArtwork)
              : Uri.tryParse(track.remoteCoverUrl));
    } catch (e) {
      if (gen == _playGen) playError = _errText(e, 'Ошибка воспроизведения');
    } finally {
      if (gen == _playGen) {
        isLoadingTrack = false;
        notifyListeners();
      }
    }
  }

  void togglePlayPause() {
    if (audioHandler.isPlaying) {
      audioHandler.pause();
    } else {
      _lastCompletedId = null;
      audioHandler.play();
    }
    notifyListeners();
  }

  void seekTo(Duration position) => audioHandler.seek(position);

  String? _lastCompletedId;

  void _onTrackCompleted() {
    if (isLoadingTrack ||
        currentTrack == null ||
        _lastCompletedId == currentTrack!.id) {
      return;
    }
    if (_repeat == 2) {
      audioHandler.seek(Duration.zero);
      audioHandler.play();
      notifyListeners();
      return;
    }
    _lastCompletedId = currentTrack!.id;
    unawaited(playNext());
  }

  int get _queueIndex => _queue.indexWhere((t) => t.id == currentTrack?.id);

  Track? get _sequentialNext {
    if (currentTrack == null || _queue.isEmpty) return null;
    final next = _queueIndex + 1;
    if (next < _queue.length) return _queue[next];
    return _repeat == 1 ? _queue.first : null;
  }

  Future<void> playNext() async {
    final next = _shuffle
        ? _shuffleSession?.next(repeatAll: _repeat == 1)
        : _sequentialNext;
    if (next != null) await _startTrack(next);
  }

  Future<void> playPrev() async {
    if (_shuffle) {
      final previous = _shuffleSession?.previous();
      if (previous != null) await _startTrack(previous);
    } else {
      final index = _queueIndex;
      if (index > 0) await _startTrack(_queue[index - 1]);
    }
  }

  bool hasPrev() =>
      _shuffle ? _shuffleSession?.hasPrevious == true : _queueIndex > 0;
  bool hasNext() => _shuffle
      ? _shuffleSession?.hasNext(repeatAll: _repeat == 1) == true
      : _sequentialNext != null;

  ({bool previous, bool next})? _lastSkipControls;
  void _syncSkipControls() {
    final controls = (previous: hasPrev(), next: hasNext());
    if (controls == _lastSkipControls) return;
    _lastSkipControls = controls;
    unawaited(audioHandler.setSkipControls(
        previous: controls.previous, next: controls.next));
  }

  @override
  void dispose() {
    _disposed = true;
    _authors?.removeListener(_onAuthorsChanged);
    _library?.removeListener(_onLibraryChanged);
    audioHandler.dispose();
    super.dispose();
  }
}
