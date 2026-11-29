import 'dart:convert';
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
import 'package:ngmusic/viewmodel/ng_viewmodel.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final db = LocalDb.instance;
  late Directory root;
  late File pin;

  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    root = await Directory.systemTemp.createTemp('groundpipe_track_gain_');
    await databaseFactory.setDatabasesPath(root.path);
    pin = await File(path.join(root.path, '101.mp3')).writeAsBytes([1, 2, 3]);
    final previous = await openDatabase(path.join(root.path, 'ngmusic.db'),
        version: 21, onCreate: (d, _) async {
      await d.execute('CREATE TABLE cached_tracks (track_id TEXT PRIMARY KEY, '
          'local_path TEXT NOT NULL, size INTEGER, icon_url TEXT)');
      await d.insert('cached_tracks', {
        'track_id': '101',
        'local_path': pin.path,
        'size': 3,
        'icon_url': ''
      });
      // The v23 migration also reads these tables from the v21 schema.
      await d.execute('''
        CREATE TABLE recommendation_author_state (
          username TEXT PRIMARY KEY, next_url TEXT,
          complete INTEGER NOT NULL DEFAULT 0, favorite_count INTEGER
        )
      ''');
      await d.execute('''
        CREATE TABLE recommendation_author_favorites (
          username TEXT NOT NULL, track_id TEXT NOT NULL,
          favorite_rank INTEGER NOT NULL DEFAULT 0,
          PRIMARY KEY (username, track_id)
        )
      ''');
      await d.execute('''
        CREATE TABLE recommendation_source_state (
          source TEXT PRIMARY KEY, fingerprint TEXT NOT NULL
        )
      ''');
      await d.execute('''
        CREATE TABLE recommendation_source_scores (
          source TEXT NOT NULL, track_id TEXT NOT NULL, score REAL NOT NULL,
          PRIMARY KEY (source, track_id)
        )
      ''');
      await d.execute('''
        CREATE TABLE recommendation_cards (
          source TEXT NOT NULL, track_id TEXT NOT NULL, track_json TEXT NOT NULL,
          PRIMARY KEY (source, track_id)
        )
      ''');
      await d.insert('recommendation_cards', {
        'source': 'likes',
        'track_id': '102',
        'track_json': jsonEncode({
          'id': '102',
          'title': 'Saved title',
          'artist': 'Saved artist',
          'genre': ' aMbIenT ',
        }),
      });
    });
    await previous.close();
    CacheManager.instance.debugSetArtworkDirectories(pins: root.path);
  });
  tearDownAll(() async {
    CacheManager.instance.debugSetArtworkDirectories();
    await (await db.db).close();
    await root.delete(recursive: true);
  });

  test('upgrade keeps the pin and recommendation card; gain survives backup',
      () async {
    expect(await db.getTrackGains(), isEmpty);
    expect(await CacheManager.instance.getCachedPath('101'), pin.path);
    final savedCards = await (await db.db).query('recommendation_metadata');
    expect(savedCards.single['track_id'], '102');
    expect(savedCards.single['genre_id'], '5');
    expect(jsonDecode(savedCards.single['track_json'] as String)['title'],
        'Saved title');
    await db.setTrackGain('101', -12);
    await db.setTrackGain('102', 12);
    final backup = await db.getTrackGains();
    expect(backup, {'101': -12, '102': 12});
    await db.setTrackGain('101', 0);
    expect(await db.getTrackGains(), {'102': 12});
    await db.replaceTrackGains(backup);
    expect(await db.getTrackGains(), backup);
    await expectLater(db.replaceTrackGains({'101': 5, '102': 13}),
        throwsA(isA<DatabaseException>()));
    expect(await db.getTrackGains(), backup);
    await db.replaceTrackGains({});
  });

  test('play commands carry the gain for that ID for both pins and streams',
      () async {
    SharedPreferences.setMockInitialValues({});
    final calls = <MethodCall>[];
    const channel = MethodChannel('ngmusic/player');
    const events = MethodChannel('ngmusic/player/events');
    const dirs = MethodChannel('plugins.flutter.io/path_provider');
    messenger.setMockMethodCallHandler(
        channel, (call) async => calls.add(call));
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(dirs, (_) async => root.path);
    addTearDown(() {
      for (final channel in [channel, events, dirs]) {
        messenger.setMockMethodCallHandler(channel, null);
      }
    });

    Track track(String id) => Track(
        id: id,
        title: id,
        artist: '',
        genre: '',
        iconUrl: '',
        duration: 60,
        audioType: 3,
        mp3Url: 'https://example.org/$id.mp3');
    final pinned = track('101'), streamed = track('102');
    await db.replaceTrackGains({'101': -12});
    await http.runWithClient(() async {
      final vm = NgViewModel(NgAudioHandler());
      await vm.playTrack(pinned);
      expect(vm.playError, isNull);
      expect(vm.trackGainDb, -12);
      final edits = [
        vm.setTrackGain(pinned.id, -9),
        vm.setTrackGain(pinned.id, -7),
      ];
      await vm.playTrack(streamed);
      await Future.wait(edits);
      await vm.setTrackGain(pinned.id, 3); // A gesture from the previous track.
      expect(vm.trackGainDb, 0);
      await vm.setTrackGain(streamed.id, 6);
      expect(await db.getTrackGains(), {'101': -7, '102': 6});
      await vm.playTrack(pinned);
      await vm.setTrackGain(pinned.id, 0);
      await vm.playTrack(streamed);

      final plays = calls.where((c) => c.method == 'play').map((c) =>
          [c.arguments['trackId'], c.arguments['gainDb'], c.arguments['url']]);
      expect(plays, [
        ['101', -12, Uri.file(pin.path).toString()],
        ['102', 0, streamed.mp3Url],
        ['101', -7, Uri.file(pin.path).toString()],
        ['102', 6, streamed.mp3Url],
      ]);
      expect(
          calls
              .where((c) => c.method == 'setTrackGain')
              .map((c) => c.arguments),
          [
            {'trackId': '101', 'gainDb': -9},
            {'trackId': '101', 'gainDb': -7},
            {'trackId': '102', 'gainDb': 6},
            {'trackId': '101', 'gainDb': 0},
          ]);
      expect(await db.getTrackGains(), {'102': 6});
      WaveformImageCache.instance.dispose();
      vm.dispose();
    }, () => MockClient((_) async => http.Response('<html></html>', 200)));
  });
}
