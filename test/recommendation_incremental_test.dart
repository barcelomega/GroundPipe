import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ngmusic/data/model/track.dart';
import 'package:ngmusic/data/repository/cache_manager.dart';
import 'package:ngmusic/data/repository/local_db.dart';
import 'package:ngmusic/viewmodel/library_viewmodel.dart';
import 'package:ngmusic/viewmodel/recommendations_viewmodel.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  test(
      'only new likes dirty a shared scan; failures and concurrent likes are retried',
      () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final root = await Directory.systemTemp.createTemp('groundpipe_recs_');
    await databaseFactory.setDatabasesPath(root.path);
    final db = LocalDb.instance;
    const channel = MethodChannel('ngmusic/recommendation-progress');
    const dirs = MethodChannel('plugins.flutter.io/path_provider');
    final messages = <MethodCall>[];
    messenger.setMockMethodCallHandler(
        channel, (call) async => messages.add(call));
    messenger.setMockMethodCallHandler(dirs, (_) async => root.path);

    Track seed(String id, String artist) => Track(
        id: id,
        title: id,
        artist: artist,
        genre: '',
        iconUrl: '',
        audioType: 3,
        duration: 0);
    final alice = seed('1', 'Alice'), bob = seed('2', 'Bob');
    await db.addStagedLikes([alice, bob, seed('5', 'Empty')]);
    final playlist = await db.createPlaylist('shared artist');
    await db.addTrackToPlaylist(playlist.id!, alice);
    final library = LibraryViewModel();
    final recs = RecommendationsViewModel(library);
    final requests = <String>[];
    var fail = false;
    Completer<void>? duringScan;
    Completer<void>? resume;
    await http.runWithClient(() async {
      while (library.isLoading || recs.isLoadingCache) {
        await Future<void>.delayed(Duration.zero);
      }
      await recs.refresh();
      expect(recs.error, isNull);
      expect(requests, unorderedEquals(['alice', 'bob', 'empty']));
      final empty = await db.recommendationAuthor('empty');
      expect(empty['complete'], 1);
      expect(empty['favorite_count'], 0);
      final card = recs.tracks.singleWhere((t) => t.id == '701');
      expect([card.title, card.genre, card.artist],
          ['Example', 'Video Game', 'A Composer']);
      expect(card.authorUrl, 'https://composer.newgrounds.com');
      expect(messages.map((m) => m.method),
          containsAllInOrder(['start', 'progress', 'finish']));
      requests.clear();
      await recs.selectPlaylist(playlist.id);
      await recs.refresh();
      expect(recs.tracks.single.id, '701');
      expect(requests, isEmpty);
      await library.addStagedLike(seed('3', 'Alice'));
      duringScan = Completer<void>();
      resume = Completer<void>();
      final job = recs.refresh();
      await duringScan!.future;
      await library.addStagedLike(seed('4', 'Alice'));
      resume!.complete();
      await job;
      expect(requests, ['alice']);
      duringScan = resume = null;
      fail = true;
      await recs.refresh();
      expect(recs.error, contains('rate-limiting'));
      expect(recs.tracks.single.title, 'Example');
      fail = false;
      await recs.refresh();
      expect(requests, ['alice', 'alice', 'alice']);
      requests.clear();
      await db.addStagedLikes([alice, bob]);
      await library.removeStagedLike('3');
      await recs.selectPlaylist(null);
      await recs.refresh();
      expect(requests, isEmpty);
      expect(recs.tracks, hasLength(2));
    },
        () => MockClient((request) async {
              if (request.url.path != '/favorites/audio') {
                if (request.url.host.endsWith('.ngfiles.com')) {
                  return http.Response('', 404);
                }
                throw StateError('Unexpected metadata request: ${request.url}');
              }
              expect(request.headers['sec-ch-ua-mobile'], '?0');
              final artist = request.url.host.split('.').first;
              requests.add(artist);
              duringScan?.complete();
              if (resume != null) await resume!.future;
              if (fail) return http.Response('rate limited', 429);
              if (artist == 'empty') {
                return http.Response('''
          <div class="user-header-buttons"><a href="/audio"><strong>2</strong></a></div>
          <div class="pod">
            <div class="pod-body favorites_ajax"></div>
            <div class="pod-body" data-audio-playlist="fav-audio">
              <ul class="itemlist alternating"></ul>
            </div>
          </div>''', 200);
              }
              final id = artist == 'alice' ? 701 : 702;
              return http.Response('''
        <div class="user-header-buttons"><a href="/favorites"><strong>25</strong></a></div>
        <ul class="itemlist"><li><div class="audio-wrapper"><div class="item-audiosubmission-medium">
        <a href="/audio/listen/$id" class="item-link" title="Example"><span class="notation">Song &mdash; Video Game</span></a>
        <a class="item-author" href="https://composer.newgrounds.com"><strong>A Composer</strong></a>
        </div></div></li></ul>''', 200);
            }));
    recs.dispose();
    await CacheManager.instance.syncPermanentArtwork();
    await (await db.db).close();
    await root.delete(recursive: true);
  });
}
