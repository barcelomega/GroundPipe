import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ngmusic/data/model/author.dart';
import 'package:ngmusic/data/model/track.dart';
import 'package:ngmusic/data/repository/cache_manager.dart';
import 'package:ngmusic/data/repository/local_db.dart';
import 'package:ngmusic/services/library_backup.dart';
import 'package:ngmusic/ui/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final library = LocalDb.instance;
  late Directory directory;
  late Database db;
  late SharedPreferences preferences;

  Track track(String id, {bool local = false}) => Track(
        id: id,
        title: 'Track $id',
        artist: 'Artist',
        authorUrl: 'https://artist.newgrounds.com/audio',
        iconUrl: local ? '/old-device/cover.png' : 'https://example.com/icon',
        mp3Url: local ? '/old-device/song.mp3' : 'https://example.com/song.mp3',
        genre: 'Ambient',
        duration: 60,
        audioType: 3,
      );

  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    directory = await Directory.systemTemp.createTemp('groundpipe_backup_');
    await databaseFactory.setDatabasesPath(directory.path);
    db = await library.db;
  });

  setUp(() async {
    for (final table in [
      'playlist_tracks',
      'playlists',
      'staged_likes',
      'favorites',
      'author_preferences',
      'blacklisted_tracks',
      'track_gains',
      'cached_tracks',
      'timeline_cache',
    ]) {
      await db.delete(table);
    }
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
  });

  tearDownAll(() async {
    await db.close();
    await directory.delete(recursive: true);
  });

  test('JSON round trip keeps user data without exporting offline files',
      () async {
    final appearance = AppThemeController(preferences);
    addTearDown(appearance.dispose);
    await appearance.setPalette(AppPalette.teal);
    await appearance.setAmoled(true);
    await preferences.setStringList('search_history', ['Ambient', 'Piano']);
    await preferences.setDouble('player_speed', 1.5);
    await preferences.setDouble('player_pitch', -3.0);
    await preferences.setInt('player_repeat', 2);
    await preferences.setBool('player_shuffle', true);
    await preferences.setBool('player_speed_pitch_chained', true);
    await preferences.setString('ng_session_cookie', 'source-session');

    final playlist = await library.createPlaylist('Chill', description: 'Mix');
    final first = track('42', local: true);
    final second = track('41');
    await library.addTracksToPlaylist(playlist.id!, [first, second]);
    await library.addStagedLike(second);
    await library.setTrackGain('41', -6);
    await library.addToBlacklist(track('99'));
    await library.saveAuthor(const Author(
        username: 'artist', name: 'Artist', subscribed: true, blocked: true));
    await db.insert('favorites', {
      'track_id': '50',
      'title': 'Legacy favorite',
      'artist': 'Artist',
      'icon_url': '',
      'added_at': 5,
    });
    await library.saveTimelineCache('artist', '{}');
    final pinned =
        await File('${directory.path}/test-pin.mp3').writeAsBytes([1, 2, 3]);
    await db.insert('cached_tracks', {
      'track_id': '43',
      'title': 'Offline only',
      'artist': 'Artist',
      'icon_url': '',
      'local_path': pinned.path,
      'cached_at': 1,
      'size': 3,
    });

    final json = await LibraryBackup.export(appVersion: '9.8.7+1');
    final data = jsonDecode(json) as Map<String, dynamic>;
    expect(data['version'], '9.8.7+1');
    expect(data.keys, isNot(contains('cached_tracks')));
    expect(data.keys, isNot(contains('timeline_cache')));
    expect(json, isNot(contains('test-pin.mp3')));
    expect(json, isNot(contains('/old-device/')));
    expect(json, isNot(contains('ng_session_cookie')));

    await appearance.setPalette(AppPalette.pink);
    await appearance.setAmoled(false);
    await preferences.setStringList('search_history', []);
    await preferences.setDouble('player_speed', 1.0);
    await preferences.setDouble('player_pitch', 0.0);
    await preferences.setInt('player_repeat', 0);
    await preferences.setBool('player_shuffle', false);
    await preferences.setBool('player_speed_pitch_chained', false);
    await preferences.setString('old_preference', 'remove');
    await preferences.setString('ng_session_cookie', 'target-session');
    await library.removeStagedLikes(['41']);
    await library.setTrackGain('41', 10);
    await library.saveAuthor(
        const Author(username: 'other', name: 'Other', subscribed: true));
    await db.delete('blacklisted_tracks');
    await db.delete('favorites');

    await LibraryBackup.parse(json).restore();
    await preferences.reload();
    appearance.reloadSettings();
    expect(appearance.palette, AppPalette.teal);
    expect(appearance.amoled, isTrue);
    expect(preferences.getStringList('search_history'), ['Ambient', 'Piano']);
    expect(preferences.getDouble('player_speed'), 1.5);
    expect(preferences.getDouble('player_pitch'), -3.0);
    expect(preferences.getInt('player_repeat'), 2);
    expect(preferences.getBool('player_shuffle'), isTrue);
    expect(preferences.getBool('player_speed_pitch_chained'), isTrue);
    expect(preferences.containsKey('old_preference'), isFalse);
    expect(preferences.getString('ng_session_cookie'), 'target-session');
    final restoredPlaylist = (await library.getPlaylists()).single;
    expect(restoredPlaylist.name, 'Chill');
    expect(restoredPlaylist.description, 'Mix');
    final tracks = await library.getPlaylistTracks(restoredPlaylist.id!);
    expect(tracks.map((track) => track.trackId), ['42', '41']);
    expect(tracks.first.iconUrl, '');
    expect(tracks.first.mp3Url, isNull);
    final like = (await library.getStagedLikes()).single.toTrack();
    expect(like.mp3Url, 'https://example.com/song.mp3');
    expect(like.authorUrl, second.authorUrl);
    expect(await library.getTrackGain('41'), -6);
    final author = (await library.getAuthors()).single;
    expect(author.username, 'artist');
    expect(author.subscribed && author.blocked, isTrue);
    expect((await library.getBlacklistedTracks()).single['track_id'], '99');
    expect((await db.query('favorites')).single['track_id'], '50');
    expect(await CacheManager.instance.getCachedPath('43'), pinned.path);
    expect(await pinned.readAsBytes(), [1, 2, 3]);
    expect(await library.getTimelineCache(), ('artist', '{}'));
  });

  test('older JSON backups keep preferences and sections they lack', () async {
    await preferences.setString('theme_palette', 'amber');
    await library.setTrackGain('17', 4);
    await library.saveAuthor(const Author(
        username: 'artist', name: 'Artist', blocked: true, subscribed: true));
    final backup = LibraryBackup.parse('''
      {
        "version": "1.3.1+6",
        "playlists": [],
        "likes": [],
        "history": [],
        "subscriptions": [{"username": "other", "name": "Other"}]
      }
    ''');
    await backup.restore();

    expect(preferences.getString('theme_palette'), 'amber');
    expect(await library.getTrackGain('17'), 4);
    final authors = await library.getAuthors();
    expect(authors.where((author) => author.blocked).single.username, 'artist');
    expect(
        authors.where((author) => author.subscribed).single.username, 'other');
  });

  test('invalid backups never replace the current library or theme', () async {
    await library.addStagedLike(track('17'));
    await library.setTrackGain('17', 4);
    await library.createPlaylist('Current playlist');
    await preferences.setString('theme_palette', 'pink');
    expect(() => LibraryBackup.parse('{}'), throwsFormatException);
    expect(
      () => LibraryBackup.parse(
          '{"playlists":[],"likes":[],"settings":{"search_history":[42]}}'),
      throwsFormatException,
    );
    final backup = LibraryBackup.parse('''
      {
        "playlists": [],
        "likes": [{"track_id":"22","artist":"Artist","icon_url":"","liked_at":1}],
        "track_gains": {"17": -4},
        "settings": {"theme_palette": "blue"}
      }
    ''');
    await expectLater(backup.restore(), throwsA(isA<DatabaseException>()));
    expect((await library.getStagedLikes()).single.trackId, '17');
    expect((await library.getPlaylists()).single.name, 'Current playlist');
    expect(await library.getTrackGain('17'), 4);
    expect(preferences.getString('theme_palette'), 'pink');
  });
}
