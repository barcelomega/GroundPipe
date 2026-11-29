import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ngmusic/data/model/track.dart';
import 'package:ngmusic/data/repository/cache_manager.dart';
import 'package:ngmusic/data/repository/local_db.dart';
import 'package:ngmusic/data/repository/waveform_cache.dart';
import 'package:ngmusic/player/ng_audio_handler.dart';
import 'package:ngmusic/viewmodel/library_viewmodel.dart';
import 'package:ngmusic/viewmodel/ng_viewmodel.dart';
import 'package:ngmusic/viewmodel/recommendations_viewmodel.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel('ngmusic/player');
  const events = MethodChannel('ngmusic/player/events');
  const dirs = MethodChannel('plugins.flutter.io/path_provider');
  final db = LocalDb.instance;

  final calls = <MethodCall>[];
  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final root =
        await Directory.systemTemp.createTemp('groundpipe_likes_playback_');
    await databaseFactory.setDatabasesPath(root.path);
    messenger.setMockMethodCallHandler(
        channel, (call) async => calls.add(call));
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(dirs, (_) async => root.path);
    addTearDown(() async {
      WaveformImageCache.instance.dispose();
      await CacheManager.instance.syncPermanentArtwork();
      for (final ch in [channel, events, dirs]) {
        messenger.setMockMethodCallHandler(ch, null);
      }
      await (await db.db).close();
      await root.delete(recursive: true);
    });
  });

  setUp(() {
    calls.clear();
    SharedPreferences.setMockInitialValues({});
  });

  Future<void> event(String type, Object value) async {
    await messenger.handlePlatformMessage(
        events.name,
        const StandardMethodCodec()
            .encodeSuccessEnvelope({'type': type, 'value': value}),
        null);
    await Future<void>.delayed(Duration.zero);
  }

  Track like(String id, String genre) => Track(
      id: id,
      title: id,
      artist: '',
      genre: genre,
      iconUrl: '',
      duration: 60,
      audioType: 3,
      mp3Url: 'https://example.org/$id.mp3');
  test(
      'genre-filtered likes drive sequential, shuffle, automatic and notification navigation',
      () async {
    // A legacy like has no genre, but its listen-page metadata already exists.
    await db.saveTrackGenre('4', 'Jazz');
    await db.addStagedLikes([
      like('1', ' Ambient '),
      like('2', 'Pop'),
      like('3', '5'),
      like('4', ''),
      like('5', ''),
    ]);
    await http.runWithClient(() async {
      final library = LibraryViewModel();
      final loaded = Completer<void>();
      void onLoaded() {
        if (!library.isLoading && !loaded.isCompleted) loaded.complete();
      }

      library.addListener(onLoaded);
      await loaded.future;
      library.removeListener(onLoaded);
      final player = NgViewModel(NgAudioHandler(), library: library);
      addTearDown(player.dispose);
      final allLikes = List.of(library.filteredLikedTracks);
      expect(allLikes.map((t) => t.id), ['1', '2', '3', '4', '5']);

      // A filter change creates a new list but does not replace the playing
      // queue. The old snapshot keeps advancing through its own tracks.
      await player.playTrack(allLikes[2], queue: allLikes);
      library.setLikedGenres({'5', '18'}); // Ambient or Jazz.
      final filtered = List.of(library.filteredLikedTracks);
      expect(filtered.map((t) => t.id), ['1', '3', '4']);
      expect(player.isActiveQueue(allLikes), isTrue);
      expect(player.isActiveQueue(filtered), isFalse);
      await player.playNext();
      expect(player.currentTrack?.id, '4');

      // Tapping a row in the new list switches the queue and its highlight.
      await player.playTrack(filtered.first, queue: filtered);
      expect(player.isActiveQueue(filtered), isTrue);
      expect(player.isActiveQueue(allLikes), isFalse);
      expect(player.hasPrev(), isFalse);
      await player.playNext();
      expect(player.currentTrack?.id, '3');
      await player.playNext();
      expect(player.currentTrack?.id, '4');
      expect(player.hasNext(), isFalse);

      player.toggleShuffle();
      expect(player.hasPrev(), isFalse);
      await player.audioHandler.onSkipToNext!();
      final second = player.currentTrack!;
      expect(['1', '3'], contains(second.id));
      await player.audioHandler.onSkipToPrevious!();
      expect(player.currentTrack?.id, '4');
      await player.playNext();
      expect(player.currentTrack?.id, second.id);
      final finished = Completer<void>();
      void onAutoAdvance() {
        if (!player.isLoadingTrack &&
            player.currentTrack?.id != second.id &&
            !finished.isCompleted) {
          finished.complete();
        }
      }

      player.addListener(onAutoAdvance);
      await event('state', 'ended');
      await finished.future;
      player.removeListener(onAutoAdvance);
      expect(player.hasNext(), isFalse);
      final last = player.currentTrack!;
      final playCount = calls.where((c) => c.method == 'play').length;
      await event('state', 'ended');
      expect(calls.where((c) => c.method == 'play'), hasLength(playCount));
      expect(player.currentTrack, last);

      // Even a tap on the already playing ID discards the old path.
      await event('playing', true);
      await player.playTrack(last, queue: filtered);
      expect(player.hasPrev(), isFalse);
      expect(player.hasNext(), isTrue);
      expect(calls.lastWhere((c) => c.method == 'setSkipControls').arguments,
          {'previous': false, 'next': true});

      // A filter change builds a new list, but the old queue keeps playing.
      library.setLikedGenres({'27'}); // Pop only.
      final pop = List.of(library.filteredLikedTracks);
      expect(pop.map((t) => t.id), ['2']);
      expect(player.isActiveQueue(filtered), isTrue);
      expect(player.isActiveQueue(pop), isFalse);
      await player.playNext();
      expect(player.currentTrack?.id, isNot('2'));
      expect(filtered.map((t) => t.id), contains(player.currentTrack?.id));

      // Tapping the same ID in the new list switches the queue there.
      await player.playTrack(pop.first, queue: pop);
      expect(player.currentTrack?.id, '2');
      expect(player.isActiveQueue(pop), isTrue);
      expect(player.isActiveQueue(filtered), isFalse);
      expect(player.hasPrev(), isFalse);
      expect(player.hasNext(), isFalse);
      player.cycleRepeat(); // Repeat the singleton queue.
      await player.playNext();
      expect(player.currentTrack?.id, '2');
      library.setLikedGenres({'9'}); // No House likes.
      expect(player.isActiveQueue(pop), isTrue);
      expect(player.hasNext(), isTrue);
      expect(player.hasPrev(), isTrue);
      library.setLikedGenres({});
      expect(library.filteredLikedTracks, hasLength(5));
      expect(player.isActiveQueue(pop), isTrue);

      // A queue from another list stays independent of Likes as well.
      final playlist = [player.currentTrack!, like('6', 'Pop')];
      await player.playTrack(playlist.first, queue: playlist);
      library.setLikedGenres({'9'});
      await player.playNext();
      expect(player.currentTrack?.id, '6');
      expect(player.playError, isNull);

      // A stable list ID survives pagination: appending a page keeps the
      // current track playing and extends the queue for later navigation.
      player.toggleShuffle();
      while (player.repeat != 0) {
        player.cycleRepeat();
      }
      const listId = 'timeline';
      final page1 = [like('7', 'Pop'), like('8', 'Pop')];
      final page2 = [like('9', 'Pop')];
      await player.playTrack(page1.first, queue: page1, queueId: listId);
      expect(player.isActiveQueue(page1, queueId: listId), isTrue);
      await event('playing', true);
      final playsBefore = calls.where((c) => c.method == 'play').length;
      await player.playTrack(page1.first,
          queue: [...page1, ...page2], queueId: listId);
      expect(calls.where((c) => c.method == 'play'), hasLength(playsBefore));
      await player.playNext();
      expect(player.currentTrack?.id, '8');
      await player.playNext();
      expect(player.currentTrack?.id, '9');
      expect(player.hasNext(), isFalse);

      // The same tracks in another list are a different queue, so the
      // selection restarts and the old list stops being highlighted.
      final playsBeforeOther = calls.where((c) => c.method == 'play').length;
      final other = [...page1, ...page2];
      await event('playing', true);
      await player.playTrack(other.last, queue: other, queueId: 'other-list');
      expect(player.currentTrack?.id, '9');
      expect(calls.where((c) => c.method == 'play'),
          hasLength(playsBeforeOther + 1));
      expect(player.isActiveQueueId('other-list'), isTrue);
      expect(player.isActiveQueueId(listId), isFalse);
    }, () => MockClient((_) async => http.Response('<html></html>', 200)));
  });

  test('loaded Discover and search pages extend only their playing session',
      () async {
    final latePage = Completer<http.Response>();
    String cards(List<int> ids) => '<ul class="itemlist">${ids.map((id) => '''
          <li data-hub-id="$id"><h4>$id</h4><div class="audio-wrapper">
          <a class="item-audiosubmission" href="/audio/listen/$id" title="$id"></a>
          </div></li>''').join()}</ul>';
    await http.runWithClient(() async {
      final player = NgViewModel(NgAudioHandler());
      addTearDown(player.dispose);
      const tab = NgTab.featured;
      final tabState = player.stateOf(tab);
      final ready = Completer<void>();
      void onLoaded() {
        if (tabState.loaded && !ready.isCompleted) ready.complete();
      }

      player.addListener(onLoaded);
      await ready.future;
      player.removeListener(onLoaded);

      final tabId = player.tabQueueId(tab);
      await player.playTrack(tabState.tracks.first,
          queue: tabState.tracks, queueId: tabId);
      player.toggleShuffle();
      await player.playNext();
      expect(player.currentTrack?.id, '12');
      expect(player.hasNext(), isFalse);
      final plays = calls.where((c) => c.method == 'play').length;
      await player.loadMoreForTab(tab);
      expect(player.currentTrack?.id, '12');
      expect(calls.where((c) => c.method == 'play'), hasLength(plays));
      expect(calls.lastWhere((c) => c.method == 'setSkipControls').arguments,
          {'previous': true, 'next': true});
      await player.playPrev();
      expect(player.currentTrack?.id, '11');
      await player.playNext();
      expect(player.currentTrack?.id, '12');
      await player.audioHandler.onSkipToNext!();
      expect(player.currentTrack?.id, '13');
      expect(player.hasNext(), isFalse);

      player.applyDiscoverFilters(genres: {}, sort: 'score');
      expect(player.tabQueueId(tab), isNot(tabId));
      await player.search('music');
      expect(player.hasNext(), isFalse);
      player.toggleShuffle();
      await player.playTrack(player.searchResults.single,
          queue: player.searchResults, queueId: player.searchQueueId);
      await player.loadMoreSearch();
      await player.playNext();
      expect(player.currentTrack?.id, '22');
      expect(player.hasNext(), isFalse);

      final pending = player.loadMoreSearch();
      final local = [like('22', 'Pop')];
      await player.playTrack(local.single, queue: local, queueId: 'likes:27');
      latePage.complete(http.Response(cards([23]), 200));
      await pending;
      expect(player.searchResults.last.id, '23');
      expect(player.isActiveQueueId('likes:27'), isTrue);
      expect(player.hasNext(), isFalse);
    },
        () => MockClient((request) async {
              final url = request.url;
              final params = url.queryParameters;
              if (url.path == '/audio/featured') {
                final ids = params['sort'] == 'score'
                    ? [14]
                    : params.containsKey('offset')
                        ? [12, 13, 13]
                        : [11, 12];
                return http.Response(cards(ids), 200);
              }
              if (url.path == '/search/conduct/audio') {
                if (params['page'] == '3') return latePage.future;
                return http.Response(
                    cards(params['page'] == '2' ? [21, 22] : [21]), 200);
              }
              return http.Response(
                  '<meta property="og:audio" content="https://example.org/song.mp3">',
                  200);
            }));
  });

  test('Recommended filters before paging and isolates source and genre queues',
      () async {
    final playlist = await db.createPlaylist('Recommendation source');
    final playlistSource = 'playlist_${playlist.id}';
    final database = await db.db;
    final likes = List.generate(110, (i) {
      final genre = i < 5 ? '18' : (i < 60 ? ' Ambient ' : 'Pop');
      return like('${5000 + i}', genre);
    });
    for (final (source, tracks) in [
      ('likes', likes),
      (playlistSource, [like('31', 'Ambient'), like('33', 'Pop')]),
    ]) {
      for (final track in tracks) {
        await database.insert('recommendation_source_scores',
            {'source': source, 'track_id': track.id, 'score': 1.0});
      }
      await db.saveRecommendationAuthor(source, 0, tracks.length, tracks);
    }
    final requested = <String>[];
    await http.runWithClient(() async {
      final library = LibraryViewModel();
      final player = NgViewModel(NgAudioHandler(), library: library);
      final recs = RecommendationsViewModel(library, onTracksLoaded: player.extendQueue);
      addTearDown(recs.dispose);
      addTearDown(player.dispose);
      while (library.isLoading || recs.isLoadingCache) {
        await Future<void>.delayed(Duration.zero);
      }
      final likesId = recs.queueId;
      expect(recs.tracks, hasLength(50));
      expect(recs.hasMore, isTrue);
      final firstPage = recs.tracks.map((t) => t.id).toSet();
      final artwork = await db.getPersistentArtworkTrackIds();
      expect(artwork.intersection(likes.map((track) => track.id).toSet()),
          firstPage);
      await player.playTrack(recs.tracks.first,
          queue: recs.tracks, queueId: likesId);
      player.toggleShuffle();
      final played = {player.currentTrack!.id};
      while (player.hasNext()) {
        await player.playNext();
        expect(played.add(player.currentTrack!.id), isTrue);
      }
      expect(played, firstPage);

      await recs.setGenres({'5', '18'});
      final genreQueueId = recs.queueId;
      expect(genreQueueId, isNot(likesId));
      expect(player.isActiveQueueId(likesId), isTrue);
      expect(player.hasNext(), isFalse);
      expect(recs.tracks.map((track) => track.id),
          likes.take(60).toList().reversed.take(50).map((track) => track.id));
      expect(recs.hasMore, isTrue);
      await recs.setGenres({'18', '5'});
      expect(recs.queueId, genreQueueId);
      await player.playTrack(recs.tracks.first,
          queue: recs.tracks, queueId: genreQueueId);
      final playedGenres = {player.currentTrack!.id};
      await Future.wait([recs.loadMore(), recs.loadMore()]);
      expect(recs.tracks, hasLength(60));
      expect(recs.hasMore, isFalse);
      await recs.selectPlaylist(playlist.id);
      expect(recs.queueId, isNot(genreQueueId));
      expect(recs.tracks.map((t) => t.id), ['31']);
      expect(player.isActiveQueueId(genreQueueId), isTrue);
      while (player.hasNext()) {
        await player.playNext();
        expect(playedGenres.add(player.currentTrack!.id), isTrue);
      }
      expect(playedGenres, likes.take(60).map((track) => track.id).toSet());
      await recs.setGenres({});
      expect(recs.tracks.map((t) => t.id), unorderedEquals(['31', '33']));
      expect(requested, isNot(contains('/visual-links-fetch')));
    },
        () => MockClient((request) async {
              requested.add(request.url.path);
              return http.Response(
                  '<meta property="og:audio" content="https://example.org/song.mp3">',
                  200);
            }));
  });
}
