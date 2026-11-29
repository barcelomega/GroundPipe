import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ngmusic/data/model/track.dart';
import 'package:ngmusic/data/repository/cache_manager.dart';
import 'package:ngmusic/data/repository/local_db.dart';
import 'package:ngmusic/services/track_downloader.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Track song(String id) => Track(
      id: id,
      title: 'Track $id',
      artist: 'Artist',
      genre: '',
      iconUrl: 'https://aicon.ngfiles.com/0/${id}_medium.webp?v=2',
      mp3Url: 'https://example.org/$id.mp3',
      duration: 60,
      audioType: 3,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final cache = CacheManager.instance;
  final metadata = LocalDb.instance;
  late Directory root, temporary, permanent, audio;
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPh'
    'fDwAChwGA60e6kgAAAABJRU5ErkJggg==',
  );
  final requests = <Uri>[];

  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    root = Directory.systemTemp.createTempSync('groundpipe_pins_');
    await databaseFactory.setDatabasesPath(root.path);
  });
  setUp(() async {
    requests.clear();
    final dirs = [
      for (final name in ['temp', 'permanent', 'audio'])
        await Directory(path.join(root.path, name)).create()
    ];
    temporary = dirs[0];
    permanent = dirs[1];
    audio = dirs[2];
    cache.debugSetArtworkDirectories(
        permanent: permanent.path, temporary: temporary.path, pins: audio.path);
  });
  tearDown(() async {
    await metadata.clearStagedLikes();
    await cache.clearCache();
    for (final dir in [temporary, permanent, audio]) {
      await dir.delete(recursive: true);
    }
  });
  tearDownAll(() async {
    await (await metadata.db).close();
    cache.debugSetArtworkDirectories();
    await root.delete(recursive: true);
  });

  MockClient client() => MockClient((req) async {
        requests.add(req.url);
        return req.url.path.endsWith('.mp3')
            ? http.Response.bytes([1, 2, 3], 200)
            : http.Response.bytes(png, 200,
                headers: {'content-type': 'image/png'});
      });

  test('pin publishes complete audio once; removing it keeps a liked preview',
      () async {
    final track = song('123');
    await metadata.addStagedLike(track);
    await http.runWithClient(() async {
      final pins =
          await Future.wait([cache.cacheTrack(track), cache.cacheTrack(track)]);
      expect(pins.first, pins.last);
      expect(await File(pins.first!).readAsBytes(), [1, 2, 3]);
    }, client);
    expect(requests.where((u) => u.path.endsWith('.mp3')), hasLength(1));
    expect(requests.map((u) => u.toString()), contains(track.iconUrl));
    final list = await cache.getCachedTracks();
    expect(list.bytes, 3);
    expect(list.tracks.single.id, track.id);
    expect((await cache.getPinnedTrack(track.id))?.title, track.title);
    expect(list.tracks.single.iconUrl, track.iconUrl);
    expect(requests, contains(Uri.parse(track.remoteCoverUrl)));
    expect(await File(list.tracks.single.localCoverPath!).exists(), isTrue);
    expect(await cache.removeCachedTrack(track.id), isTrue);
    expect(await cache.getCachedPath(track.id), isNull);
    expect(cache.knownIconPath(track.id), isNotNull);
    await metadata.clearStagedLikes();
    await cache.syncPermanentArtwork();
    expect(cache.knownIconPath(track.id), isNull);
  });

  test('missing files are removed from the offline list and database',
      () async {
    final file =
        await http.runWithClient(() => cache.cacheTrack(song('20')), client);
    await File(file!).delete();
    expect(await cache.getPinnedTrack('20'), isNull);
    final list = await cache.getCachedTracks();
    expect(list.tracks, isEmpty);
    expect(list.bytes, 0);
    expect(await metadata.getCachedTrackIds(), isEmpty);
  });

  test('batch export reuses pins and saves streams without overwriting files',
      () async {
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(paths, (_) async => temporary.path);
    addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
    final folder = await temporary.createTemp('output_');
    final pinned = song('61');
    final online = song('62');
    await http.runWithClient(() => cache.cacheTrack(pinned), client);
    requests.clear();
    File exported(String name) => File(path.join(folder.path, '$name.mp3'));
    await exported('Artist - Track 61').writeAsBytes([9]);

    await http.runWithClient(() async {
      await TrackDownloader.downloadToFolder(pinned, folder.path);
      await TrackDownloader.downloadToFolder(online, folder.path);
    }, client);
    expect(requests, [Uri.parse(online.mp3Url!)]);
    expect(await exported('Artist - Track 61').readAsBytes(), [9]);
    expect(await exported('Artist - Track 61 (2)').readAsBytes(), [1, 2, 3]);
    expect(await exported('Artist - Track 62').readAsBytes(), [1, 2, 3]);
    expect(await metadata.getCachedTrackIds(), {pinned.id});
  });

  test('bulk cache actions validate files and remove only the selected pins',
      () async {
    final ids = ['61', '62', '63'];
    final files = await http.runWithClient(
        () async =>
            [for (final id in ids) File((await cache.cacheTrack(song(id)))!)],
        client);
    expect(await cache.areTracksCached(ids), true);
    expect(await cache.areTracksCached(['61', '64']), false);
    await files[2].writeAsBytes([1]);
    expect(await cache.areTracksCached(['61', '63']), false);
    await files[2].writeAsBytes([1, 2, 3]);

    expect(await cache.removeCachedTracks({'61', '62'}), 2);
    expect(await files[0].exists(), false);
    expect(await files[1].exists(), false);
    expect(await files[2].exists(), true);
    expect(await metadata.getCachedTrackIds(), {'63'});
  });

  test('bulk library changes keep playlist order, other lists and offline pins',
      () async {
    final source = (await metadata.createPlaylist('Source')).id!;
    final destination = (await metadata.createPlaylist('Destination')).id!;
    addTearDown(() async {
      await metadata.deletePlaylist(source);
      await metadata.deletePlaylist(destination);
    });
    final first = song('63');
    final second = song('64');
    final third = song('65');
    await metadata.addTrackToPlaylist(source, first);
    await metadata.addTrackToPlaylist(destination, first);
    await metadata.addTracksToPlaylist(source, [second, first, third]);
    expect((await metadata.getPlaylistTracks(source)).map((row) => row.trackId),
        ['63', '64', '65']);
    await metadata.addStagedLikes([first, second, third]);
    await http.runWithClient(() => cache.cacheTrack(first), client);

    await metadata.removeTracksFromPlaylist(source, ['63', '65']);
    await metadata.removeStagedLikes(['63', '64']);
    expect((await metadata.getPlaylistTracks(source)).single.trackId, '64');
    expect(
        (await metadata.getPlaylistTracks(destination)).single.trackId, '63');
    expect((await metadata.getStagedLikes()).single.trackId, '65');
    expect(await metadata.getCachedTrackIds(), {'63'});
  });

  test(
      'legacy pins without a size are counted, truncated pins are not playable',
      () async {
    final track = song('30');
    final file = File(
        (await http.runWithClient(() => cache.cacheTrack(track), client))!);
    final db = await metadata.db;
    await db.update('cached_tracks', {'size': 0},
        where: 'track_id = ?', whereArgs: [track.id]);
    expect((await cache.getCachedTracks()).bytes, 3);
    await db.update('cached_tracks', {'size': 3},
        where: 'track_id = ?', whereArgs: [track.id]);
    await file.writeAsBytes([1]);
    expect(await cache.getCachedPath(track.id), isNull);
    expect(await metadata.getCachedTrackIds(), isEmpty);
  });

  test(
      'invalid preview bytes are not published and a later request can succeed',
      () async {
    final track = song('31');
    final rejected = await http.runWithClient(
        () => cache.resolveTrackIcon(track),
        () => MockClient(
            (_) async => http.Response('<html>unavailable</html>', 200)));
    expect(rejected, isNull);
    expect(await temporary.list().toList(), isEmpty);
    expect(
        await http.runWithClient(() => cache.resolveTrackIcon(track), client),
        isNotNull);
  });

  test(
      'temporary preview budget evicts old files without touching durable artwork',
      () async {
    final old = File(path.join(temporary.path, '32_icon.png'));
    final writer = await old.open(mode: FileMode.write);
    await writer.truncate(70 * 1024 * 1024);
    await writer.close();
    await old.setLastModified(DateTime(2020));
    final durable = File(path.join(permanent.path, '33_icon.png'));
    await durable.writeAsBytes(png);
    await http.runWithClient(() => cache.resolveTrackIcon(song('34')), client);
    expect(await old.exists(), isFalse);
    expect(await durable.exists(), isTrue);
    expect(cache.knownIconPath('34'), isNotNull);
  });

  test('failed response leaves no pin or partial file and can be retried',
      () async {
    final track = song('21');
    expect(
        await http.runWithClient(() => cache.cacheTrack(track),
            () => MockClient((_) async => http.Response('', 503))),
        isNull);
    expect(await audio.list().toList(), isEmpty);
    expect(await cache.getCachedPath(track.id), isNull);
    expect(await http.runWithClient(() => cache.cacheTrack(track), client),
        isNotNull);
  });

  test(
      'preview-only pin remains playable and recovers the full cover on backfill',
      () async {
    final track = song('35');
    final coverUrl = Uri.parse(track.remoteCoverUrl);
    final pin = await http.runWithClient(
        () => cache.cacheTrack(track),
        () => MockClient((req) async {
              if (req.url == coverUrl) return http.Response('', 404);
              return http.Response.bytes(
                  req.url.path.endsWith('.mp3') ? [1, 2, 3] : png, 200);
            }));
    expect(pin, isNotNull);
    expect(cache.knownArtworkPath(track.id), isNull);
    expect(await cache.getCachedArtworkPath(track.id),
        cache.knownIconPath(track.id));
    expect(await http.runWithClient(cache.backfillArtwork, client), isTrue);
    expect(cache.knownArtworkPath(track.id), isNotNull);
    expect(requests, [coverUrl]);
    expect(await cache.getCachedPath(track.id), pin);
  });

  test('clear issued during a download leaves no republished pin', () async {
    final started = Completer<void>();
    final finish = Completer<void>();
    final track = song('22');
    await http.runWithClient(() async {
      final pin = cache.cacheTrack(track);
      await started.future;
      final clearing = cache.clearCache();
      finish.complete();
      expect(await pin, isNotNull);
      await clearing;
    },
        () => MockClient((req) async {
              if (req.url.path.endsWith('.mp3')) {
                started.complete();
                await finish.future;
                return http.Response.bytes([1], 200);
              }
              return http.Response.bytes(png, 200);
            }));
    expect(await metadata.getCachedTrackIds(), isEmpty);
    expect(await audio.list().toList(), isEmpty);
  });

  test('one preview request serves transient and permanent callers', () async {
    final track = song('23');
    await http.runWithClient(() async {
      final results = await Future.wait([
        cache.resolveTrackIcon(track),
        cache.resolveTrackIcon(track, persistent: true),
      ]);
      expect(path.dirname(results.first!), temporary.path);
      expect(path.dirname(results.last!), permanent.path);
    }, client);
    expect(requests, [Uri.parse(track.iconUrl)]);
  });

  test('restart retains durable previews from both old stores without network',
      () async {
    for (final id in ['24', '25']) {
      await metadata.addStagedLike(song(id));
    }
    await File(path.join(audio.path, '24_recommendation_icon.png'))
        .writeAsBytes(png);
    await File(path.join(temporary.path, '25_icon.png')).writeAsBytes(png);
    await File(path.join(temporary.path, '26_icon.png')).writeAsBytes(png);
    await File(path.join(audio.path, '27.mp3.part')).writeAsBytes([1]);
    await File(path.join(audio.path, '28.mp3')).writeAsBytes([2]);
    await cache.initializeArtworkCaches();
    expect(await temporary.list().toList(), isEmpty);
    for (final id in ['24', '25']) {
      expect(
          await File(path.join(permanent.path, '${id}_icon.png')).readAsBytes(),
          png);
    }
    expect(cache.knownIconPath('26'), isNull);
    expect(
        await File(path.join(audio.path, '24_recommendation_icon.png'))
            .exists(),
        isFalse);
    expect(await File(path.join(audio.path, '27.mp3.part')).exists(), isFalse);
    expect(await File(path.join(audio.path, '28.mp3')).exists(), isFalse);
  });
}
