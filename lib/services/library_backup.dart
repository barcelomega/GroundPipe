import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import '../data/model/track.dart';
import '../data/repository/local_db.dart';

/// Portable user data. Device-local files and regenerable caches stay in place.
class LibraryBackup {
  LibraryBackup._(this._data, this._settings);

  final Map<String, dynamic> _data;
  final Map<String, Object>? _settings;

  String? get exportDate =>
      _data['exportDate'] is String ? _data['exportDate'] as String : null;

  static const _playlistColumns = [
    'name',
    'description',
    'created_at',
    'ng_id'
  ];
  static const _trackColumns = [
    'track_id',
    'title',
    'artist',
    'icon_url',
    'duration',
    'genre',
  ];
  static const _playlistTrackColumns = [
    ..._trackColumns,
    'author_url',
    'mp3_url',
    'position',
    'added_at',
  ];
  static const _likeColumns = [
    ..._trackColumns,
    'author_url',
    'mp3_url',
    'liked_at',
  ];
  static const _favoriteColumns = [..._trackColumns, 'added_at', 'is_ng'];
  static const _blacklistColumns = ['track_id', 'title', 'blacklisted_at'];
  // Older versions stored the active Newgrounds login in preferences.
  static const _legacySessionKey = 'ng_session_cookie';

  static Future<String> export({String? appVersion}) async {
    final prefs = await SharedPreferences.getInstance();
    final db = await LocalDb.instance.db;
    final data = await db.transaction((txn) async {
      final playlists =
          await txn.query('playlists', orderBy: 'created_at DESC');
      final playlistTracks = await txn.query('playlist_tracks',
          orderBy: 'position ASC, added_at ASC, id ASC');
      final byPlaylist = <int, List<Map<String, Object?>>>{};
      for (final track in playlistTracks) {
        byPlaylist.putIfAbsent(track['playlist_id'] as int, () => []).add(
              _portableTrack(track, _playlistTrackColumns),
            );
      }
      final authors = await txn.query('author_preferences',
          columns: ['username', 'name', 'subscribed', 'blocked']);
      final gains = await txn.query('track_gains');
      return {
        'version': appVersion,
        'exportDate': DateTime.now().toIso8601String(),
        'playlists': [
          for (final playlist in playlists)
            {
              ...playlist,
              'tracks': byPlaylist[playlist['id']] ?? [],
            },
        ],
        'likes': [
          for (final row in await txn.query('staged_likes'))
            _portableTrack(row, _likeColumns),
        ],
        'favorites': [
          for (final row in await txn.query('favorites'))
            _portableTrack(row, _favoriteColumns),
        ],
        'subscriptions': _exportAuthors(authors, 'subscribed'),
        'blocked_authors': _exportAuthors(authors, 'blocked'),
        'blacklist':
            await txn.query('blacklisted_tracks', columns: _blacklistColumns),
        'track_gains': {
          for (final row in gains) row['track_id'] as String: row['gain_db'],
        },
        'settings': _readSettings(prefs),
      };
    });
    return jsonEncode(data);
  }

  factory LibraryBackup.parse(String json) {
    final decoded = jsonDecode(json);
    if (decoded is! Map<String, dynamic> ||
        decoded['playlists'] is! List ||
        decoded['likes'] is! List) {
      throw const FormatException('This is not a GroundPipe backup');
    }

    Map<String, Object>? settings;
    if (decoded.containsKey('settings')) {
      final values = decoded['settings'];
      if (values is! Map<String, dynamic>) {
        throw const FormatException('Invalid backup settings');
      }
      final portableValues = Map<String, dynamic>.of(values)
        ..remove(_legacySessionKey);
      settings = portableValues.map((key, value) {
        final Object setting = switch (value) {
          bool() || int() || double() || String() => value,
          List() when value.every((item) => item is String) =>
            List<String>.from(value),
          _ => throw FormatException('Invalid backup setting: $key'),
        };
        return MapEntry(key, setting);
      });
    }
    return LibraryBackup._(decoded, settings);
  }

  Future<void> restore() async {
    final db = await LocalDb.instance.db;
    final prefs = await SharedPreferences.getInstance();
    final previousSettings = _readSettings(prefs);
    var writingSettings = false;
    try {
      await db.transaction((txn) async {
        await _restoreLibrary(txn);
        final settings = _settings;
        if (settings != null) {
          writingSettings = true;
          await _writeSettings(prefs, settings);
        }
      });
    } catch (_) {
      if (writingSettings) await _writeSettings(prefs, previousSettings);
      rethrow;
    }
  }

  Future<void> _restoreLibrary(Transaction txn) async {
    // Insert playlists separately so their new local IDs can link their rows.
    await txn.delete('playlist_tracks');
    await txn.delete('playlists');
    final rows = txn.batch()..delete('staged_likes');
    for (final playlist in _rows(_data['playlists'])) {
      final id =
          await txn.insert('playlists', _pick(playlist, _playlistColumns));
      for (final track in _rows(playlist['tracks'] ?? const [])) {
        rows.insert('playlist_tracks', {
          'playlist_id': id,
          ..._portableTrack(track, _playlistTrackColumns),
        });
      }
    }
    for (final like in _rows(_data['likes'])) {
      rows.insert('staged_likes', _portableTrack(like, _likeColumns));
    }
    if (_data.containsKey('favorites')) {
      rows.delete('favorites');
      for (final favorite in _rows(_data['favorites'])) {
        rows.insert('favorites', _portableTrack(favorite, _favoriteColumns));
      }
    }
    if (_data.containsKey('blacklist')) {
      rows.delete('blacklisted_tracks');
      for (final entry in _rows(_data['blacklist'])) {
        rows.insert('blacklisted_tracks', {
          ..._pick(entry, _blacklistColumns),
          'blacklisted_at':
              entry['blacklisted_at'] ?? DateTime.now().millisecondsSinceEpoch,
        });
      }
    }
    if (_data.containsKey('track_gains')) {
      rows.delete('track_gains');
      final gains = Map<String, int>.from(_data['track_gains'] as Map);
      for (final entry in gains.entries) {
        if (entry.value != 0) {
          rows.insert('track_gains', {
            'track_id': entry.key,
            'gain_db': entry.value,
          });
        }
      }
    }
    await rows.commit(noResult: true);
    await _restoreAuthors(txn);
  }

  Future<void> _restoreAuthors(Transaction txn) async {
    const flags = {'subscriptions': 'subscribed', 'blocked_authors': 'blocked'};
    final restored =
        flags.entries.where((entry) => _data.containsKey(entry.key));
    if (restored.isEmpty) return;
    for (final entry in restored) {
      final flag = entry.value;
      await txn.update('author_preferences', {flag: 0});
      for (final row in _rows(_data[entry.key])) {
        final username = row['username'] as String;
        final values = {'name': row['name'] as String? ?? username, flag: 1};
        final updated = await txn.update('author_preferences', values,
            where: 'username = ?', whereArgs: [username]);
        if (updated == 0) {
          await txn.insert('author_preferences', {
            'username': username,
            ...values,
          });
        }
      }
    }
    await txn.delete('author_preferences',
        where: 'subscribed = 0 AND blocked = 0');
  }

  static Iterable<Map<String, Object?>> _rows(Object? value) =>
      (value as List).cast<Map<String, Object?>>();

  static Map<String, Object?> _pick(
    Map<String, Object?> row,
    List<String> columns,
  ) =>
      {
        for (final column in columns)
          if (row.containsKey(column)) column: row[column]
      };

  static Map<String, Object?> _portableTrack(
    Map<String, Object?> row,
    List<String> columns,
  ) {
    final track = _pick(row, columns);
    for (final key in ['icon_url', 'mp3_url']) {
      final value = track[key];
      if (value is String && Track.localPathFrom(value) != null) {
        track[key] = key == 'icon_url' ? '' : null;
      }
    }
    return track;
  }

  static List<Map<String, Object?>> _exportAuthors(
    List<Map<String, Object?>> authors,
    String flag,
  ) =>
      [
        for (final row in authors)
          if (row[flag] == 1) _pick(row, ['username', 'name']),
      ];

  static Map<String, Object> _readSettings(SharedPreferences prefs) => {
        for (final key in prefs.getKeys())
          if (key != _legacySessionKey) key: prefs.get(key)!,
      };

  static Future<void> _writeSettings(
    SharedPreferences prefs,
    Map<String, Object> settings,
  ) async {
    final removedKeys = prefs.getKeys().difference({
      ...settings.keys,
      _legacySessionKey,
    });
    for (final key in removedKeys) {
      if (!await prefs.remove(key)) {
        throw StateError('Could not remove setting: $key');
      }
    }
    for (final MapEntry(:key, :value) in settings.entries) {
      final saved = await switch (value) {
        bool() => prefs.setBool(key, value),
        int() => prefs.setInt(key, value),
        double() => prefs.setDouble(key, value),
        String() => prefs.setString(key, value),
        List<String>() => prefs.setStringList(key, value),
        _ => throw StateError('Unsupported setting: $key'),
      };
      if (!saved) throw StateError('Could not restore setting: $key');
    }
  }
}
