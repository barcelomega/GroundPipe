import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path_provider/path_provider.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';

import '../model/track.dart';
import 'local_db.dart';
import 'ng_repository.dart';

class CacheManager {
  static CacheManager? _instance;
  static CacheManager get instance => _instance ??= CacheManager._();
  CacheManager._();

  final _db = LocalDb.instance;

  /// Icons for transient lists live in the temporary directory and are
  /// dropped once they exceed this budget (oldest first).
  static const _maxTemporaryArtworkBytes = 70 * 1024 * 1024;

  Set<String> _persistentArtworkIds = const {};
  Future<void>? _persistentSync;
  bool _persistentSyncQueued = false;
  Timer? _syncDebounce;
  final Map<String, Future<String?>> _iconLoads = {};
  String? _permanentArtworkPath;
  String? _temporaryArtworkPath;
  String? _pinPath;

  /// Returns an already cached full cover without touching platform channels.
  String? knownArtworkPath(String trackId) {
    final directory = _pinPath;
    if (directory == null) return null;
    for (final ext in ['webp', 'jpg', 'png']) {
      final file = File(path.join(directory, '${trackId}_art.$ext'));
      if (file.existsSync()) return file.path;
    }
    return null;
  }

  /// Seeds the cached directory paths in tests that cannot use platform
  /// channels.
  @visibleForTesting
  void debugSetArtworkDirectories({
    String? permanent,
    String? temporary,
    String? pins,
  }) {
    _permanentArtworkPath = permanent;
    _temporaryArtworkPath = temporary;
    _pinPath = pins;
  }

  /// Returns an already cached icon without touching the network or platform
  /// channels, so lists can render it on their first frame.
  String? knownIconPath(String trackId) {
    for (final directory in [
      _permanentArtworkPath,
      _temporaryArtworkPath,
    ]) {
      if (directory == null) continue;
      for (final ext in ['webp', 'jpg', 'png']) {
        final file = File(path.join(directory, '${trackId}_icon.$ext'));
        if (file.existsSync()) return file.path;
      }
    }
    return null;
  }

  Future<Directory> _pinDirectory() async {
    final cached = _pinPath;
    if (cached != null) return Directory(cached);
    final appDir = await getApplicationDocumentsDirectory();
    final cacheDir = Directory(path.join(appDir.path, 'track_cache'));
    if (!await cacheDir.exists()) {
      await cacheDir.create(recursive: true);
    }
    _pinPath = cacheDir.path;
    return cacheDir;
  }

  Future<Directory> getPermanentArtworkDir() async {
    final cached = _permanentArtworkPath;
    if (cached != null) return Directory(cached);
    final appDir = await getApplicationSupportDirectory();
    final dir = Directory(path.join(appDir.path, 'permanent_artwork'));
    if (!await dir.exists()) await dir.create(recursive: true);
    _permanentArtworkPath = dir.path;
    return dir;
  }

  Future<Directory> getTemporaryArtworkDir() async {
    final cached = _temporaryArtworkPath;
    if (cached != null) return Directory(cached).create(recursive: true);
    final tempDir = await getTemporaryDirectory();
    final dir = Directory(path.join(tempDir.path, 'groundpipe_artwork'));
    if (!await dir.exists()) await dir.create(recursive: true);
    _temporaryArtworkPath = dir.path;
    return dir;
  }

  /// Starts a fresh temporary artwork store and re-synchronises the permanent
  /// one. Call once at startup.
  Future<void> initializeArtworkCaches() async {
    try {
      await _syncPermanentArtworkOnce(startup: true);
      final temporary = await getTemporaryArtworkDir();
      await temporary.delete(recursive: true);
      await temporary.create(recursive: true);
    } on Exception {
      // Leave remaining previews in place if reconciliation was interrupted.
    }
  }

  Future<void> syncPermanentArtwork() {
    _syncDebounce?.cancel();
    _syncDebounce = null;
    if (_persistentSync != null) _persistentSyncQueued = true;
    return _persistentSync ??= _runPermanentArtworkSync();
  }

  /// Fire-and-forget variant used after likes, playlists, Timeline,
  /// recommendation sets or cached previews change.
  void schedulePermanentArtworkSync() {
    _syncDebounce ??= Timer(const Duration(seconds: 1), () {
      _syncDebounce = null;
      unawaited(syncPermanentArtwork());
    });
  }

  Future<void> _runPermanentArtworkSync() async {
    try {
      do {
        _persistentSyncQueued = false;
        await _syncPermanentArtworkOnce();
      } while (_persistentSyncQueued);
    } catch (_) {
      // Artwork bookkeeping must never break the app; retry on the next change.
    } finally {
      _persistentSync = null;
    }
  }

  Future<void> _syncPermanentArtworkOnce({bool startup = false}) async {
    final pinned = await _db.getCachedTrackIds();
    final ids = {...await _db.getPersistentArtworkTrackIds(), ...pinned};
    _persistentArtworkIds = Set.unmodifiable(ids);
    final permanentDir = await getPermanentArtworkDir();
    final temporaryDir = await getTemporaryArtworkDir();

    // Scan files once. Querying every possible filename for every playlist
    // entry is expensive, especially when only a few previews exist.
    final permanentIds = <String>{};
    await for (final file in permanentDir.list()) {
      if (file is! File) continue;
      final name = path.basename(file.path);
      if (startup && name.endsWith('.part')) {
        await file.delete();
        continue;
      }
      final id = _previewPattern.firstMatch(name)?.group(1);
      if (id == null) continue;
      if (ids.contains(id)) {
        if (startup && name.contains('_recommendation_icon.')) {
          await _migratePreview(file, permanentDir, id);
        }
        permanentIds.add(id);
      } else {
        await _deleteIfPresent(file);
      }
    }
    final pinDir = startup ? await _pinDirectory() : null;
    for (final dir in [temporaryDir, if (pinDir != null) pinDir]) {
      await for (final file in dir.list()) {
        if (file is! File) continue;
        final name = path.basename(file.path);
        if (dir == pinDir) {
          final owner = _pinFilePattern.firstMatch(name)?.group(1);
          if (name.endsWith('.part') ||
              owner != null && !pinned.contains(owner)) {
            await file.delete();
            continue;
          }
        }
        final id = _previewPattern.firstMatch(name)?.group(1);
        if (id == null) continue;
        if (ids.contains(id) && !permanentIds.contains(id)) {
          if (startup) {
            await _migratePreview(file, permanentDir, id);
          } else if (await _copyPreview(file, permanentDir, id) == null) {
            continue;
          }
          permanentIds.add(id);
        } else if (dir == pinDir) {
          await _deleteIfPresent(file);
        }
      }
    }
  }

  static final _previewPattern =
      RegExp(r'^(.+?)_(?:recommendation_icon|icon)\.(?:webp|jpg|png)$');
  static final _pinFilePattern =
      RegExp(r'^(.+?)(?:\.mp3|_art\.(?:webp|jpg|png))$');

  static Future<void> _deleteIfPresent(File file) async {
    try {
      await file.delete();
    } on PathNotFoundException {
      // The OS or a concurrent cleanup may have removed this cache entry.
    }
  }

  /// Drop previews discarded by a bulk edit without probing every possible
  /// filename for every track in the old list.
  Future<void> removeArtworkForTrackIds(Iterable<String> trackIds) async {
    final ids = trackIds.toSet();
    if (ids.isEmpty) return;
    final retained = {
      ...await _db.getPersistentArtworkTrackIds(),
      ...await _db.getCachedTrackIds(),
    };
    final discarded = ids.where((id) => !retained.contains(id)).toSet();
    if (discarded.isEmpty) return;

    for (final dir in [
      await getPermanentArtworkDir(),
      await getTemporaryArtworkDir()
    ]) {
      await for (final file in dir.list()) {
        if (file is File &&
            discarded.contains(_previewPattern
                .firstMatch(path.basename(file.path))
                ?.group(1))) {
          await _deleteIfPresent(file);
        }
      }
    }
  }

  int _copyNumber = 0;

  Future<String?> _copyPreview(File source, Directory target, String id) async {
    final dest = File(
        path.join(target.path, '${id}_icon${path.extension(source.path)}'));
    if (await dest.exists()) return dest.path;
    final part = File('${dest.path}.${_copyNumber++}.part');
    try {
      await source.copy(part.path);
      await part.rename(dest.path);
      return dest.path;
    } on FileSystemException {
      return null;
    } finally {
      await _deleteIfPresent(part);
    }
  }

  Future<String?> getCachedPath(String trackId) async {
    return (await _validPin(trackId))?['local_path'] as String?;
  }

  Future<bool> areTracksCached(Iterable<String> trackIds) async {
    final remaining = trackIds.toSet();
    if (remaining.isEmpty) return false;
    final d = await _db.db;
    final rows = await d.query('cached_tracks',
        columns: ['track_id', 'local_path', 'size']);
    for (final row in rows) {
      if (!remaining.remove(row['track_id'])) continue;
      if (await _pinnedFileSize(row) == null) return false;
      if (remaining.isEmpty) return true;
    }
    return false;
  }

  Future<Track?> getPinnedTrack(String trackId) async {
    final row = await _validPin(trackId);
    return row == null ? null : _pinnedTrack(row);
  }

  Future<Map<String, Object?>?> _validPin(String trackId) async {
    final d = await _db.db;
    return d.transaction((txn) async {
      final rows = await txn.query('cached_tracks',
          where: 'track_id = ?', whereArgs: [trackId], limit: 1);
      if (rows.isEmpty) return null;
      if (await _pinnedFileSize(rows.single) != null) return rows.single;
      await txn
          .delete('cached_tracks', where: 'track_id = ?', whereArgs: [trackId]);
      return null;
    });
  }

  Future<void> _migratePreview(
      File file, Directory permanent, String id) async {
    if (await _copyPreview(file, permanent, id) == null) {
      throw FileSystemException('Could not preserve preview', file.path);
    }
    await _deleteIfPresent(file);
  }

  /// Older pins may lack a recorded size. Never treat a partial or empty MP3
  /// as an offline source, even if the database row survived.
  Future<int?> _pinnedFileSize(Map<String, Object?> row) async {
    final file = await File(row['local_path'] as String).stat();
    final expected = row['size'] as int? ?? 0;
    if (file.type != FileSystemEntityType.file ||
        file.size <= 0 ||
        (expected > 0 && expected != file.size)) {
      return null;
    }
    return file.size;
  }

  Future<String?> _storedArtwork(String trackId) async {
    final d = await _db.db;
    final rows = await d.query('cached_tracks',
        columns: ['icon_url'],
        where: 'track_id = ?',
        whereArgs: [trackId],
        limit: 1);
    if (rows.isEmpty) return null;
    return await _existingLocalIcon(rows.single['icon_url'] as String?) ??
        knownIconPath(trackId);
  }

  Future<String?> _existingLocalIcon(String? icon) async {
    final local = Track.localPathFrom(icon ?? '');
    return local != null && await File(local).exists() ? local : null;
  }

  /// Local full-size artwork for a cached track, whichever edition saved it.
  Future<String?> getCachedArtworkPath(String trackId) async {
    await _pinDirectory();
    return knownArtworkPath(trackId) ?? await _storedArtwork(trackId);
  }

  /// One download per ID, even if a transient row and a durable list ask
  /// together. A durable caller can promote the shared result without HTTP.
  Future<String?> resolveTrackIcon(Track track,
      {bool persistent = false}) async {
    final durable = persistent || _persistentArtworkIds.contains(track.id);
    final load = _iconLoads.putIfAbsent(track.id, () async {
      final target = durable
          ? await getPermanentArtworkDir()
          : await getTemporaryArtworkDir();
      return _cacheIcon(track, target, temporary: !durable);
    });
    try {
      final icon = await load;
      if (!durable || icon == null) return icon;
      final permanent = await getPermanentArtworkDir();
      if (path.isWithin(permanent.path, icon)) return icon;
      return await _copyPreview(File(icon), permanent, track.id) ?? icon;
    } finally {
      if (identical(_iconLoads[track.id], load)) _iconLoads.remove(track.id);
    }
  }

  Future<void> preloadPermanentIcons(List<Track> tracks) async {
    for (final track in tracks) {
      try {
        await resolveTrackIcon(track, persistent: true);
      } on Exception {
        // A missing preview does not invalidate the recommendation set.
      }
    }
    schedulePermanentArtworkSync();
  }

  Future<void> _touchTemporaryArtwork(File file) async {
    try {
      await file.setLastModified(DateTime.now());
    } catch (_) {}
  }

  Future<void> _enforceTemporaryArtworkBudget(Directory cacheDir) async {
    final entries = <({File file, int bytes, DateTime modified})>[];
    await for (final entity in cacheDir.list()) {
      if (entity is! File ||
          !_previewPattern.hasMatch(path.basename(entity.path))) {
        continue;
      }
      try {
        entries.add((
          file: entity,
          bytes: await entity.length(),
          modified: await entity.lastModified(),
        ));
      } catch (_) {}
    }
    entries.sort((a, b) => a.modified.compareTo(b.modified));
    var bytes = entries.fold<int>(0, (total, entry) => total + entry.bytes);
    for (final entry in entries) {
      if (bytes <= _maxTemporaryArtworkBytes) break;
      try {
        await entry.file.delete();
        bytes -= entry.bytes;
      } catch (_) {}
    }
  }

  /// Cache a track
  Future<String?> cacheTrack(Track track,
          {void Function(int, int)? onProgress}) =>
      _mutatePins(() => _pin(track, onProgress: onProgress));

  Future<void> _pinTail = Future.value();

  Future<T> _mutatePins<T>(Future<T> Function() operation) {
    final result = _pinTail.then((_) => operation());
    _pinTail = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  Future<String?> _pin(
    Track track, {
    void Function(int received, int total)? onProgress,
  }) async {
    final existing = await getCachedPath(track.id);
    if (existing != null) return existing;
    final mp3Url = await NgRepository().getMp3Url(track);
    if (mp3Url == null || mp3Url.isEmpty) return null;

    File? partial;
    IOSink? sink;
    final client = http.Client();
    try {
      final cacheDir = await _pinDirectory();
      final filename = '${track.id}.mp3';
      final file = File(path.join(cacheDir.path, filename));
      final download = File('${file.path}.part');
      partial = download;

      // Download file with progress
      final request = http.Request('GET', Uri.parse(mp3Url));
      request.headers['Referer'] =
          'https://www.newgrounds.com/audio/listen/${track.id}';
      request.headers['User-Agent'] = 'Mozilla/5.0';
      final response =
          await client.send(request).timeout(const Duration(seconds: 30));

      final type = response.headers['content-type']?.toLowerCase() ?? '';
      if (response.statusCode != 200 ||
          type.startsWith('text/') ||
          type.startsWith('application/json')) {
        return null;
      }

      final contentLength = response.contentLength ?? 0;
      var receivedBytes = 0;
      sink = download.openWrite();

      await for (final chunk
          in response.stream.timeout(const Duration(seconds: 30))) {
        sink.add(chunk);
        receivedBytes += chunk.length;
        onProgress?.call(receivedBytes, contentLength);
      }

      await sink.close();
      sink = null;
      if (receivedBytes == 0 ||
          (contentLength > 0 && receivedBytes != contentLength)) {
        return null;
      }

      // Publish the file only after its complete download and database write.
      final d = await _db.db;
      await d.transaction((txn) async {
        await txn.insert(
          'cached_tracks',
          {
            'track_id': track.id,
            'title': track.title,
            'artist': track.artist,
            'genre': track.genre,
            'icon_url': track.iconUrl,
            'duration': track.duration,
            'audio_type': track.audioType,
            'score': track.score,
            'author_url': track.artistAudioUrl,
            'local_path': file.path,
            'cached_at': DateTime.now().millisecondsSinceEpoch,
            'size': receivedBytes,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        await download.rename(file.path);
      });

      // The pin is usable even if the optional preview/cover cannot be fetched.
      try {
        await _ensurePinnedArtwork(track, cacheDir);
      } on Exception {
        // Backfill retries missing artwork on a later visit.
      }
      schedulePermanentArtworkSync();
      return file.path;
    } catch (_) {
      return null;
    } finally {
      client.close();
      try {
        await sink?.close();
        if (partial != null && await partial.exists()) await partial.delete();
      } catch (_) {}
    }
  }

  Future<bool> _ensurePinnedArtwork(Track track, Directory cacheDir) async {
    final existingIcon = knownIconPath(track.id);
    final preview = await resolveTrackIcon(track, persistent: true);
    final addedIcon = preview != null && existingIcon != preview;
    final url = track.remoteCoverUrl;
    if (knownArtworkPath(track.id) != null ||
        (url == track.previewIconUrl && preview != null)) {
      return addedIcon;
    }
    final cover =
        await _downloadArtworkCandidates(cacheDir, '${track.id}_art', {url});
    return cover != null || addedIcon;
  }

  Future<String?> _downloadArtworkCandidates(
      Directory directory, String stem, Iterable<String> candidates) async {
    for (final remote in candidates) {
      final uri = Uri.tryParse(remote);
      if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
        continue;
      }
      final file =
          File(path.join(directory.path, '$stem.${_extensionFor(uri.path)}'));
      if (await _downloadArtwork(uri, file)) return file.path;
    }
    return null;
  }

  /// Save the listing preview (the round disc) for compact widgets such as
  /// the mini player. Never use the full square cover here.
  Future<String?> _cacheIcon(
    Track track,
    Directory cacheDir, {
    bool temporary = false,
  }) async {
    final cached =
        knownIconPath(track.id) ?? await _existingLocalIcon(track.iconUrl);
    if (cached != null) {
      if (temporary || path.isWithin(cacheDir.path, cached)) {
        if (temporary && path.isWithin(cacheDir.path, cached)) {
          await _touchTemporaryArtwork(File(cached));
        }
        return cached;
      }
      final copy = await _copyPreview(File(cached), cacheDir, track.id);
      if (copy != null) return copy;
    }
    final saved = await _downloadArtworkCandidates(
        cacheDir, '${track.id}_icon', track.remoteArtworkUrls);
    if (temporary && saved != null) {
      await _enforceTemporaryArtworkBudget(cacheDir);
    }
    return saved;
  }

  static String _extensionFor(String url) {
    if (url.endsWith('.png')) return 'png';
    if (url.endsWith('.jpg') || url.endsWith('.jpeg')) return 'jpg';
    return 'webp';
  }

  Future<bool> _downloadArtwork(Uri url, File file) async {
    File? partial;
    try {
      final response = await http.get(
        url,
        headers: {
          'User-Agent': 'Mozilla/5.0',
          'Accept': 'image/*',
          'Referer': 'https://www.newgrounds.com/',
        },
      ).timeout(const Duration(seconds: 10));
      if (response.statusCode == 200 && response.bodyBytes.isNotEmpty) {
        // Some CDNs return an HTML error page with status 200. Do not turn
        // that into a permanent icon which every subsequent lookup will hit.
        final codec =
            await ui.instantiateImageCodec(response.bodyBytes, targetWidth: 1);
        try {
          (await codec.getNextFrame()).image.dispose();
        } finally {
          codec.dispose();
        }
        // Write to a sidecar and rename it into place. Otherwise a list can
        // see the final path while it is still half-written, fail to decode
        // it, and keep the broken image until the widget is rebuilt.
        partial = File('${file.path}.part');
        await partial.writeAsBytes(response.bodyBytes, flush: true);
        await partial.rename(file.path);
        partial = null;
        return true;
      }
    } catch (_) {
    } finally {
      if (partial != null) {
        try {
          await partial.delete();
        } catch (_) {}
      }
    }
    return false;
  }

  Future<bool>? _backfillFuture;

  /// Download covers and reduced icons for entries cached before artwork
  /// was stored locally.
  Future<bool> backfillArtwork() =>
      _backfillFuture ??= _backfillArtwork().whenComplete(() {
        _backfillFuture = null;
      });

  Future<bool> _backfillArtwork() async {
    final d = await _db.db;
    final rows = await d.query('cached_tracks');
    final dir = await _pinDirectory();
    var changed = false;
    for (final row in rows) {
      final track = _pinnedTrack(row);
      // Recheck inside the write queue: a user may have unpinned this row.
      final updated = await _mutatePins(() async {
        if (await getCachedPath(track.id) == null) return false;
        return _ensurePinnedArtwork(track, dir);
      });
      changed = changed || updated;
    }
    return changed;
  }

  Track _pinnedTrack(Map<String, Object?> row) => Track(
        id: row['track_id'] as String,
        title: row['title'] as String,
        artist: row['artist'] as String,
        genre: row['genre'] as String? ?? '',
        iconUrl: row['icon_url'] as String? ?? '',
        duration: row['duration'] as int? ?? 0,
        audioType: row['audio_type'] as int? ?? 3,
        score: row['score'] as String?,
        authorUrl: row['author_url'] as String?,
      );

  Future<bool> removeCachedTrack(String trackId) => _mutatePins(() async {
        final removed = await _removePin(trackId);
        if (removed) await syncPermanentArtwork();
        return removed;
      });

  Future<int> removeCachedTracks(Set<String> trackIds) => _mutatePins(() async {
        var removed = 0;
        try {
          for (final trackId in trackIds) {
            try {
              if (await _removePin(trackId)) removed++;
            } on FileSystemException {
              // Count this track as not removed and continue the batch.
            }
          }
          return removed;
        } finally {
          if (removed > 0) await syncPermanentArtwork();
        }
      });

  Future<bool> _removePin(String trackId) async {
    final d = await _db.db;
    final rows = await d.query('cached_tracks',
        columns: ['local_path'], where: 'track_id = ?', whereArgs: [trackId]);
    if (rows.isEmpty) return false;
    await _deleteIfPresent(File(rows.single['local_path'] as String));
    final dir = await _pinDirectory();
    for (final ext in ['webp', 'jpg', 'png']) {
      await _deleteIfPresent(File(path.join(dir.path, '${trackId}_art.$ext')));
    }
    await d.delete('cached_tracks',
        where: 'track_id = ?', whereArgs: [trackId]);
    return true;
  }

  /// One snapshot drives both the list and its size label. Repair dangling
  /// rows rather than counting files which cannot be played offline.
  Future<({List<Track> tracks, int bytes})> getCachedTracks() async {
    final d = await _db.db;
    final rows = await d.query('cached_tracks', orderBy: 'cached_at DESC');
    await _pinDirectory();
    await getPermanentArtworkDir();
    final tracks = <Track>[];
    var bytes = 0;
    for (final row in rows) {
      final track = _pinnedTrack(row);
      final size = await _pinnedFileSize(row);
      if (size == null) {
        await getCachedPath(track.id); // Recheck under the database lock.
        continue;
      }
      track.localCoverPath = knownArtworkPath(track.id) ??
          await _existingLocalIcon(track.iconUrl) ??
          knownIconPath(track.id);
      tracks.add(track);
      bytes += size;
    }
    return (tracks: tracks, bytes: bytes);
  }

  Future<void> clearCache() => _mutatePins(() async {
        final dir = await _pinDirectory();
        final d = await _db.db;
        // Preserve artwork referenced by other library sources, including pins
        // made by older versions with their previews beside the MP3.
        final retained = await _db.getPersistentArtworkTrackIds();
        await for (final file in dir.list()) {
          if (file is! File) continue;
          final id =
              _previewPattern.firstMatch(path.basename(file.path))?.group(1);
          if (id != null && retained.contains(id)) {
            await _migratePreview(file, await getPermanentArtworkDir(), id);
            continue;
          }
          await _deleteIfPresent(file);
        }
        await d.delete('cached_tracks');
        await syncPermanentArtwork();
      });
}
