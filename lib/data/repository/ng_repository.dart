import 'dart:convert';
import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:html/parser.dart' as html_parser;
import 'package:html/dom.dart';

import '../model/author.dart';
import '../model/track.dart';
import 'local_db.dart';

class NgSiteDownException implements Exception {
  final int statusCode;
  final String url;

  NgSiteDownException(this.statusCode, this.url);

  @override
  String toString() => 'Newgrounds is down (HTTP $statusCode)';
}

class NgRateLimitException implements Exception {
  @override
  String toString() => 'Newgrounds is temporarily rate-limiting requests';
}

/// Value of the FAVES counter in a Newgrounds user header.
///
/// Newgrounds rounds counts of 1000 and above to a label such as `3K`, so
/// [count] is only available for authors below that limit. [label] preserves
/// the original text so callers can tell a rounded count from a missing one.
class AuthorFavoritesCount {
  final int? count;
  final String? label;

  const AuthorFavoritesCount({this.count, this.label});

  bool get isTooMany => label?.toUpperCase().contains('K') ?? false;
  bool get isUnknown => count == null && !isTooMany;
}

class NgRepository {
  static const _memoryCacheMaxEntries = 2048;
  static final _authorAvatars = <String, Future<String?>>{};
  static final _listenPageLoads = <String, Future<String>>{};

  // Playback and waveform loading can need the same HTML concurrently.
  // Share only in-flight requests, not a growing cache of listen pages.
  Future<String> _listenPage(String trackId) {
    return _listenPageLoads.putIfAbsent(trackId, () {
      return _connectRaw('$_baseUrl/audio/listen/$trackId')
          .timeout(const Duration(seconds: 25))
          .whenComplete(() {
        _listenPageLoads.remove(trackId);
      });
    });
  }

  Future<String?> getWaveformUrl(Track track, {bool refresh = false}) async {
    if (!refresh && track.peaksUrl?.isNotEmpty == true) return track.peaksUrl;
    final html = await _listenPage(track.id);
    enrichFromHtml(track, html);
    return track.peaksUrl;
  }

  static String? parseWaveformUrl(String html) {
    final match = RegExp(
      r'''(?:https?:)?//img\.ngfiles\.com/audio_peaks/[^"'\s<>]+\.listen\.png(?:\?[^"'\s<>]*)?''',
    ).firstMatch(html.replaceAll(r'\/', '/'));
    if (match == null) return null;
    final url = match.group(0)!.replaceAll('&amp;', '&');
    return url.startsWith('//') ? 'https:$url' : url;
  }

  static void _touchMemoryCache<K, V>(Map<K, V> cache, K key) {
    final value = cache.remove(key);
    if (value != null) cache[key] = value;
  }

  static void _putMemoryCache<K, V>(Map<K, V> cache, K key, V value) {
    cache.remove(key);
    cache[key] = value;
    while (cache.length > _memoryCacheMaxEntries) {
      cache.remove(cache.keys.first);
    }
  }

  Future<String?> getAuthorAvatar(String author) {
    final username = Author.key(author);
    _touchMemoryCache(_authorAvatars, username);
    final pending = _authorAvatars.putIfAbsent(username, () async {
      try {
        final html = await _connectRaw('https://$username.newgrounds.com');
        final avatar = parseAuthorAvatar(html);
        if (avatar == null || avatar.isEmpty) {
          _authorAvatars.remove(username);
        } else {
          _putMemoryCache(_authorAvatars, username, Future.value(avatar));
        }
        return avatar;
      } catch (_) {
        _authorAvatars.remove(username);
        return null;
      }
    });
    _putMemoryCache(_authorAvatars, username, pending);
    return pending;
  }

  String? parseAuthorAvatar(String html) {
    final doc = html_parser.parse(html);
    return doc
            .querySelector('meta[property="og:image"]')
            ?.attributes['content'] ??
        doc
            .querySelector('.user-icon image, .usericon image')
            ?.attributes['href'] ??
        doc.querySelector('.user-icon img, .usericon img')?.attributes['src'];
  }

  static final _genres = <String, Future<String>>{};
  static final _genreWaiters = Queue<Completer<void>>();
  static int _activeGenres = 0;

  Future<String> resolveTrackGenre(Track track) async {
    _touchMemoryCache(_genres, track.id);
    final genre = await _genres.putIfAbsent(track.id, () async {
      final db = LocalDb.instance;
      if (track.genreVerified) {
        await db.saveTrackGenre(track.id, track.genre);
        return track.genre;
      }
      final cached = await db.getTrackGenre(track.id);
      if (cached != null) return cached;
      // Only visible rows request missing metadata; bound concurrent requests.
      if (_activeGenres >= 4) {
        final waiter = Completer<void>();
        _genreWaiters.add(waiter);
        await waiter.future;
      } else {
        _activeGenres++;
      }
      try {
        final html = await _listenPage(track.id);
        final doc = html_parser.parse(html);
        if (doc.querySelector('meta[itemprop="datePublished"]') == null) {
          throw const FormatException('Invalid track page');
        }
        final genre = _genreFromDocument(doc);
        await db.saveTrackGenre(track.id, genre);
        return genre;
      } finally {
        if (_genreWaiters.isNotEmpty) {
          _genreWaiters.removeFirst().complete();
        } else {
          _activeGenres--;
        }
      }
    }).catchError((Object error) {
      _genres.remove(track.id);
      throw error;
    });
    _putMemoryCache(_genres, track.id, Future.value(genre));
    track.genre = genre;
    track.genreVerified = true;
    return genre;
  }

  String _genreFromDocument(Document doc) {
    for (final dt in doc.querySelectorAll('dt')) {
      if (dt.text.trim().toLowerCase() == 'genre') {
        final dd = dt.nextElementSibling;
        if (dd?.localName == 'dd') return dd!.text.trim();
      }
    }
    return '';
  }

  Future<List<Track>> fetchRecommendedTracks(String trackId) async {
    final cached = await LocalDb.instance.getTrackRecommendations(trackId);
    if (cached != null) {
      try {
        return (jsonDecode(cached) as List)
            .map((item) => Track.fromJson(Map<String, dynamic>.from(item)))
            .toList();
      } on FormatException {
        // Replace invalid JSON from an older build with the live response.
      } on TypeError {
        // A syntactically valid entry can still have an obsolete shape.
      }
    }
    final html = await _listenPage(trackId);
    final tracks = parseRecommendedTracks(html);
    await LocalDb.instance.saveTrackRecommendations(
        trackId, jsonEncode(tracks.map((track) => track.toJson()).toList()));
    return tracks;
  }

  List<Track> parseRecommendedTracks(String html) {
    final doc = html_parser.parse(html);
    Element? section;
    for (final pod in doc.querySelectorAll('.pod')) {
      if (pod.querySelector('.pod-head h2')?.text.trim().toLowerCase() ==
          'you might also enjoy...') {
        section = pod;
        break;
      }
    }
    if (section == null) return const [];

    final tracks = <Track>[];
    for (final item in section.querySelectorAll('.audio-wrapper')) {
      final link = item.querySelector('a.item-link');
      final href = link?.attributes['href'] ?? '';
      final id = RegExp(r'/audio/listen/(\d+)').firstMatch(href)?.group(1);
      final title = link?.attributes['title']?.trim();
      if (id == null || title == null || title.isEmpty) continue;

      final image = link?.querySelector('img');
      final genre = item
              .querySelector('.detail-genre')
              ?.text
              .replaceFirst(
                  RegExp(r'^\s*(Song|Loop|Voice|Sound Effect|Podcast)\s*',
                      caseSensitive: false),
                  '')
              .trim() ??
          '';
      tracks.add(Track(
        id: id,
        title: title,
        artist: '',
        genre: genre,
        genreVerified: genre.isNotEmpty,
        iconUrl: image?.attributes['src'] ?? '',
        duration: 0,
        audioType: 3,
        authorUrl:
            item.querySelector('.item-details-main a')?.attributes['href'],
      ));
    }
    return tracks;
  }

  String _listingGenre(Element item) {
    final explicit = item.querySelector('.genre, [data-genre]');
    if (explicit != null) return explicit.text.trim();
    // Listings put "<Type> - <Genre>" in .notation (favorites/desktop) or
    // .detail-description (mobile), separated by a hyphen or an em/en dash.
    final label = (item.querySelector('.notation') ??
                item.querySelector('.detail-description'))
            ?.text
            .trim() ??
        '';
    final match = RegExp(
            r'^(?:Song|Loop|Voice|Sound Effect|Podcast)\s*[-–—]\s*(.*)$',
            caseSensitive: false)
        .firstMatch(label);
    if (match != null) {
      final genre = match.group(1)!.trim();
      if (genre.isNotEmpty) return genre;
    }
    for (final dd in item.querySelectorAll('.item-details-meta dd')) {
      final text = dd.text.trim();
      if (dd.querySelector('strong') != null ||
          text.isEmpty ||
          RegExp(r'\b(views?|listens?|votes?|downloads?|favorites?|faves?)\b',
                  caseSensitive: false)
              .hasMatch(text)) {
        continue;
      }
      return text;
    }
    return '';
  }

  static const _baseUrl = 'https://www.newgrounds.com';
  static const _userAgent =
      'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124 Mobile Safari/537.36';
  static const _desktopUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

  Future<List<Track>> getFeaturedTracks({
    int offset = 0,
    String? genre,
    String? sort,
    String? artistType,
    String? after,
    String? before,
  }) =>
      _parseTracks(offset == 0 &&
              genre == null &&
              sort == null &&
              artistType == null
          ? '$_baseUrl/audio/featured'
          : '$_baseUrl/audio/featured?type=1&interval=all&'
              '${genre != null ? 'genre=$genre&' : ''}'
              '${offset > 0 ? 'offset=$offset&' : ''}'
              '${sort != null ? 'sort=$sort&' : ''}'
              '${artistType != null && artistType != 'all' ? 'artist-type=$artistType&' : ''}'
              '${after != null ? 'after=$after&' : ''}'
              '${before != null ? 'before=$before&' : ''}');

  Future<List<Track>> getBrowseTracks({
    int offset = 0,
    String? genre,
    String? sort,
    String? artistType,
    String? after,
    String? before,
  }) =>
      _parseTracks('$_baseUrl/audio/browse?'
          '${genre != null ? 'genre=$genre&' : ''}'
          '${sort != null ? 'sort=$sort&' : ''}'
          '${artistType != null && artistType != 'all' ? 'artist-type=$artistType&' : ''}'
          '${after != null ? 'after=$after&' : ''}'
          '${before != null ? 'before=$before&' : ''}'
          'offset=$offset&inner=1');

  Future<List<Track>> getPopularTracks({
    int offset = 0,
    String? genre,
    String? sort,
    String? artistType,
    String? after,
    String? before,
  }) =>
      _parseTracks('$_baseUrl/audio/popular?'
          '${genre != null ? 'genre=$genre&' : ''}'
          '${sort != null ? 'sort=$sort&' : ''}'
          '${artistType != null && artistType != 'all' ? 'artist-type=$artistType&' : ''}'
          '${after != null ? 'after=$after&' : ''}'
          '${before != null ? 'before=$before&' : ''}'
          'offset=$offset&inner=1');

  Future<List<Track>> getTopRatedTracks({int offset = 0, String? genre}) =>
      _parseTracks('$_baseUrl/audio/browse?sort=score&interval=month'
          '${genre != null ? '&genre=$genre' : ''}'
          '&offset=$offset&inner=1');

  Future<List<Track>> getGenreTracks(String genreId, {int offset = 0}) =>
      getBrowseTracks(offset: offset, genre: genreId);

  static int? nextPageNumber(String? url) => url == null
      ? null
      : int.tryParse(Uri.tryParse(url)?.queryParameters['page'] ?? '');

  Future<(List<Track>, String?)> getArtistTracksPage(String artist,
      {int page = 1}) async {
    artist = Author.key(artist);
    final url =
        'https://${Uri.encodeComponent(artist.toLowerCase())}.newgrounds.com/audio?page=$page';
    final response = await _fetch(url);

    if (response.statusCode != 200) {
      throw Exception('Could not load $artist (HTTP ${response.statusCode})');
    }
    try {
      return parseArtistTracksPage(response.body, artist);
    } on FormatException catch (error) {
      final preview = response.body.substring(
          0, response.body.length < 180 ? response.body.length : 180);
      debugPrint('[ng] invalid artist response $url: $preview');
      try {
        final fallback = await _connect('https://$artist.newgrounds.com/audio');
        return (_parseArtistItems(fallback, artist), null);
      } on NgRateLimitException {
        rethrow;
      } catch (_) {
        throw FormatException('Invalid artist audio response: $error');
      }
    }
  }

  (List<Track>, String?) parseArtistTracksPage(String body, String artist) {
    final dynamic data;
    try {
      data = jsonDecode(body);
    } on FormatException {
      final doc = html_parser.parse(body);
      if (doc.querySelector('html') == null) rethrow;
      final tracks = _parseArtistItems(doc, artist);
      return (tracks, _artistNextPage(artist, body));
    }
    if (data is! Map || data['errors'] != null || data['items'] is! Map) {
      throw const FormatException('Invalid artist audio response');
    }
    final html = (data['items'] as Map)
        .values
        .expand((value) => value is List ? value : [value])
        .whereType<String>()
        .join('');
    final doc = html_parser.parse(html);
    final tracks = _parseArtistItems(doc, artist);
    final loadMore = data['load_more'] as String? ?? '';
    return (tracks, _artistNextPage(artist, loadMore));
  }

  /// Newgrounds renders the author "load more" control as an AJAX script
  /// (`UsersContentController.loadMore(..., ".../audio?page=2", ...)`)
  /// rather than a plain link, so look inside script bodies as well.
  String? _artistNextPage(String artist, String source) {
    final text = source.replaceAll(r'\/', '/').replaceAll('&amp;', '&');
    final patterns = [
      RegExp(
        r'''loadMore\(\s*[^,]+,\s*["']([^"']+)["']''',
        caseSensitive: false,
      ),
      RegExp(
        r'''loadMore\(\s*["']([^"']+)["']''',
        caseSensitive: false,
      ),
      RegExp(
        r'''["']([^"']*[?&]page=\d+[^"']*)["']''',
        caseSensitive: false,
      ),
    ];
    String? candidate;
    for (final pattern in patterns) {
      candidate = pattern.firstMatch(text)?.group(1);
      if (candidate != null) break;
    }
    if (candidate == null) return null;
    final page = RegExp(r'[?&]page=(\d+)').firstMatch(candidate)?.group(1);
    if (page == null) return null;
    return 'https://${artist.toLowerCase()}.newgrounds.com/audio?page=$page';
  }

  Future<void> enrichTrack(Track track) async {
    try {
      final html = await _listenPage(track.id);
      enrichFromHtml(track, html);
    } catch (_) {}
  }

  void enrichFromHtml(Track track, String html) {
    _applyListenDetails(track, html_parser.parse(html), html);
  }

  void _applyListenDetails(Track track, Document doc, String html) {
    track.peaksUrl = parseWaveformUrl(html);
    Map? song;
    try {
      final preload = doc.querySelector('script#preload-data');
      if (preload != null) {
        final data = jsonDecode(preload.text);
        if (data is Map && data['song'] is Map) song = data['song'] as Map;
      }
    } on FormatException {
      // The public meta tags and sidestats can still be used independently.
    }

    final filename = song?['filename'];
    if (filename is String && filename.isNotEmpty) {
      track.mp3Url ??= filename.startsWith('http')
          ? filename
          : '${track.audioBaseUrl}$filename';
    }
    track.mp3Url ??=
        doc.querySelector('meta[property="og:audio"]')?.attributes['content'];
    track.score = song?['score']?.toString() ?? track.score;
    track.listens = song?['listens']?.toString() ?? track.listens;
    if (track.genre.isEmpty) track.genre = song?['genre']?.toString() ?? '';
    final icon = song?['icon'];
    if (icon is String &&
        icon.contains('ngfiles.com') &&
        !track.iconUrl.contains('ngfiles.com')) {
      track.iconUrl = icon;
    }

    for (final dt in doc.querySelectorAll('dl.sidestats dt')) {
      final dd = dt.nextElementSibling;
      if (dd?.localName != 'dd') continue;
      final value = dd!.text.trim();
      switch (dt.text.trim().toLowerCase()) {
        case 'listens':
          track.listens = value;
        case 'score':
          if (value.startsWith('Waiting for')) {
            track.score = null;
          } else {
            track.score =
                RegExp(r'[\d.]+').firstMatch(value)?.group(0) ?? track.score;
          }
        case 'genre':
          if (value.isNotEmpty) {
            track.genre = value;
            track.genreVerified = true;
          }
      }
    }
  }

  Future<List<Track>> searchTracks(String query, {int offset = 0}) async {
    final q = Uri.encodeQueryComponent(query.trim());
    final page = offset ~/ 24 + 1;
    final url = page == 1
        ? '$_baseUrl/search/conduct/audio?suitabilities=etma&c=3&terms=$q'
        : '$_baseUrl/search/conduct/audio?suitabilities=etma&c=3&terms=$q&page=$page';
    try {
      final doc = await _connect(url);
      return _parseAudioCards(doc);
    } catch (_) {
      return [];
    }
  }

  Future<Track?> getTrackById(String id) async {
    final clean = id.trim();
    if (int.tryParse(clean) == null) return null;
    try {
      return trackFromListenPage(clean, await _listenPage(clean));
    } catch (_) {
      return null;
    }
  }

  Track? trackFromListenPage(String id, String html) {
    if (html.contains('The page you requested could not be found')) {
      return null;
    }
    final doc = html_parser.parse(html);
    String? meta(String prop) =>
        doc.querySelector('meta[property="$prop"]')?.attributes['content'];

    final title = _decodeEntities(meta('og:title') ?? '');
    if (title.isEmpty) return null;
    final artistElement = doc.querySelector('.item-details-main h4 a');
    final artist = _decodeEntities(artistElement?.text.trim() ?? '');
    final artistUrl = artistElement?.attributes['href'];

    final track = Track(
      id: id,
      title: title,
      artist: artist.isEmpty ? 'Unknown' : artist,
      genre: '',
      iconUrl: meta('og:image') ?? '',
      duration: 0,
      audioType: 3,
      mp3Url: meta('og:audio'),
      authorUrl: artistUrl,
    );
    _applyListenDetails(track, doc, html);
    return track;
  }

  Future<String?> getMp3Url(Track track) async {
    // Older playlists and Likes could store the absolute path of a pin.
    // Only the offline cache can decide whether that file still exists.
    final scheme = Uri.tryParse(track.mp3Url ?? '')?.scheme;
    if (scheme == 'https' || scheme == 'http') return track.mp3Url;
    track.mp3Url = null;
    await enrichTrack(track);
    return track.mp3Url;
  }

  String _decodeEntities(String s) => s
      .replaceAll('&amp;', '&')
      .replaceAll('&#039;', "'")
      .replaceAll('&#39;', "'")
      .replaceAll('&quot;', '"')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&nbsp;', ' ');

  /// Reads the FAVES counter from a Newgrounds user header.
  ///
  /// Returns an unknown value when the counter is missing from the page.
  AuthorFavoritesCount parseAuthorFavoritesCount(String html) =>
      _parseAuthorFavoritesCount(html_parser.parse(html));

  AuthorFavoritesCount _parseAuthorFavoritesCount(Document doc) {
    for (final link in doc.querySelectorAll('.user-header-buttons a')) {
      final href = link.attributes['href'];
      if (href == null || Uri.tryParse(href)?.path != '/favorites') continue;
      final label = link.querySelector('strong')?.text.trim();
      if (label == null || label.isEmpty) {
        return const AuthorFavoritesCount();
      }
      final normalized = label.replaceAll(',', '').replaceAll(' ', '');
      final count = RegExp(r'^\d+$').hasMatch(normalized)
          ? int.tryParse(normalized)
          : null;
      return AuthorFavoritesCount(count: count, label: label);
    }
    return const AuthorFavoritesCount();
  }

  /// Fetches the author page and reads the FAVES counter before their
  /// favorites are parsed.
  Future<AuthorFavoritesCount> getAuthorFavoritesCount(String username) async {
    final origin = 'https://${Author.key(username)}.newgrounds.com';
    final html = await _connectRaw('$origin/favorites/audio');
    return parseAuthorFavoritesCount(html);
  }

  /// Reads one audio-favorites page and its pagination link.
  (List<Track>, String?) parseFavoriteAudioPage(String html) =>
      _parseFavoriteAudioPage(html_parser.parse(html));

  (List<Track>, String?) _parseFavoriteAudioPage(Document doc) {
    final tracks = _parseAudioCards(doc);

    String? next;
    for (final script in doc.querySelectorAll('script')) {
      final text = script.text;
      if (!text.contains('UsersFavoritesController.loadMore')) continue;
      final normalized = text.replaceAll(r'\/', '/');
      next = RegExp(r'https?://[^"\s]+/favorites/audio\?page=\d+')
          .firstMatch(normalized)
          ?.group(0)
          ?.replaceAll(r'\/', '/');
      if (next != null) break;
    }

    if (tracks.isNotEmpty) return (tracks, next);

    // Fallback: just extract IDs if the page structure is different
    final ids = <String>[];
    final seen = <String>{};
    for (final link in doc.querySelectorAll('a[href*="/audio/listen/"]')) {
      final id = RegExp(r'/audio/listen/(\d+)')
          .firstMatch(link.attributes['href'] ?? '')
          ?.group(1);
      if (id != null && seen.add(id)) ids.add(id);
    }
    for (final playback in doc.querySelectorAll('[data-audio-playback]')) {
      final id = playback.attributes['data-audio-playback'];
      if (id != null && RegExp(r'^\d+$').hasMatch(id) && seen.add(id)) {
        ids.add(id);
      }
    }

    // Convert IDs to minimal tracks (should rarely happen)
    final fallbackTracks = ids
        .map((id) => Track(
              id: id,
              title: 'Track $id',
              artist: '',
              genre: '',
              iconUrl: '',
              duration: 0,
              audioType: 3,
            ))
        .toList();

    return (fallbackTracks, next);
  }

  Future<(List<Track>, String?)> getFavoriteAudioIdsPage(String username,
      {int page = 1, String? url}) async {
    final result = await getFavoritesPage(username, page: page, url: url);
    return (result.tracks, result.next);
  }

  Future<({List<Track> tracks, String? next, AuthorFavoritesCount count})>
      getFavoritesPage(String username, {int page = 1, String? url}) async {
    final origin = 'https://${Author.key(username)}.newgrounds.com';
    final target = url ??
        (page == 1
            ? '$origin/favorites/audio'
            : '$origin/favorites/audio?page=$page');
    // Mobile favorites omit track authors, including on continuation pages.
    final response = await _fetch(target, desktop: true);
    if (response.statusCode != 200) {
      throw Exception('Could not load favorites for $username '
          '(HTTP ${response.statusCode})');
    }

    String component = response.body;
    if (response.headers['content-type']?.contains('application/json') ==
        true) {
      final data = jsonDecode(response.body);
      if (data is! Map || data['component'] is! String) {
        throw const FormatException('Invalid favorites response');
      }
      component = data['component'] as String;
    }
    final doc = html_parser.parse(component);
    final (tracks, next) = _parseFavoriteAudioPage(doc);
    var count = const AuthorFavoritesCount();
    if (url == null && page == 1) {
      count = _parseAuthorFavoritesCount(doc);
      if (count.isUnknown && tracks.isEmpty && next == null) {
        // Newgrounds can omit FAVES when the public list is explicitly empty.
        final list = doc
            .querySelector('[data-audio-playlist="fav-audio"] > ul.itemlist');
        if (list?.children.isEmpty == true) {
          count = const AuthorFavoritesCount(count: 0);
        }
      }
    }
    return (
      tracks: tracks,
      next: next == null ? null : Uri.parse(target).resolve(next).toString(),
      count: count,
    );
  }

  /// Parses one page of the author's public "Following" list.
  ///
  /// Each entry is a small user card whose name link points at the user's
  /// subdomain, for example `https://pixiekid66.newgrounds.com`.
  (List<Author>, String?) parseFollowingPage(String html) {
    final doc = html_parser.parse(html);
    final authors = <Author>[];
    final seen = <String>{};

    final items = doc.querySelectorAll('.item-user-small');
    final links = <Element>[];
    if (items.isEmpty) {
      links.addAll(doc.querySelectorAll('.item-details h4 a'));
    } else {
      for (final item in items) {
        final link = item.querySelector('.item-details h4 a') ??
            item.querySelector('.item-details a') ??
            item.querySelector('.item-icon a') ??
            item.querySelector('a');
        if (link != null) links.add(link);
      }
    }

    for (final link in links) {
      final href = link.attributes['href'];
      if (href == null) continue;
      final username = Author.key(href);
      if (username.isEmpty || username.contains('://')) continue;
      if (!seen.add(username)) continue;
      final name = _decodeEntities(link.text.trim());
      authors.add(Author(
        username: username,
        name: name.isEmpty ? username : name,
        subscribed: true,
      ));
    }

    return (authors, _followingNextPage(html));
  }

  String? _followingNextPage(String source) {
    final text = source.replaceAll(r'\/', '/').replaceAll('&amp;', '&');
    final patterns = <RegExp>[
      RegExp(
        r'''["']([^"']*?/favorites/following[^"']*?[?&]page=\d+[^"']*?)["']''',
        caseSensitive: false,
      ),
      RegExp(
        r'''href=["']([^"']*?/favorites/following[^"']*?[?&]page=\d+[^"']*?)["']''',
        caseSensitive: false,
      ),
    ];
    for (final pattern in patterns) {
      final match = pattern.firstMatch(text);
      if (match != null) return match.group(1)?.replaceAll('&amp;', '&');
    }
    return null;
  }

  Future<(List<Author>, String?)> getFollowingPage(String username,
      {int page = 1, String? url}) async {
    final origin = 'https://${Author.key(username)}.newgrounds.com';
    final target = url ??
        (page == 1
            ? '$origin/favorites/following'
            : '$origin/favorites/following?page=$page');
    final response = await _fetch(target);
    if (response.statusCode != 200) {
      throw Exception('Could not load subscriptions for $username '
          '(HTTP ${response.statusCode})');
    }

    String component = response.body;
    if (response.headers['content-type']?.contains('application/json') ==
        true) {
      final data = jsonDecode(response.body);
      if (data is! Map || data['component'] is! String) {
        throw const FormatException('Invalid following response');
      }
      component = data['component'] as String;
    }
    final (authors, next) = parseFollowingPage(component);
    return (
      authors,
      next == null ? null : Uri.parse(target).resolve(next).toString()
    );
  }

  Future<Map<String, String>> _fetchVisualLinks(
    String origin,
    int type,
    List<String> ids,
  ) async {
    final out = <String, String>{};
    for (var i = 0; i < ids.length; i += 25) {
      var end = i + 25;
      if (end > ids.length) end = ids.length;
      final batch =
          ids.sublist(i, end).map((id) => [type, int.parse(id)]).toList();
      try {
        final response = await http
            .post(
              Uri.parse('$origin/visual-links-fetch'),
              headers: {
                'User-Agent': _userAgent,
                'X-Requested-With': 'XMLHttpRequest',
                'Content-Type':
                    'application/x-www-form-urlencoded; charset=UTF-8',
                'Accept': 'application/json, text/javascript, */*; q=0.01',
                'Referer': '$origin/',
              },
              body: 'ids=${Uri.encodeQueryComponent(jsonEncode(batch))}'
                  '&include_all_suitabilities=0',
            )
            .timeout(const Duration(seconds: 20));
        if (response.statusCode != 200) {
          debugPrint('[ng] visual-links-fetch -> ${response.statusCode}');
          continue;
        }
        final json = jsonDecode(response.body);
        if (json is! Map) continue;
        final partials = json['partials'];
        if (partials is! Map) continue;
        final byId = partials['$type'];
        if (byId is! Map) continue;
        byId.forEach((k, v) {
          if (v is String) out['$k'] = v;
        });
      } catch (e) {
        debugPrint('[ng] visual-links-fetch failed: $e');
      }
    }
    return out;
  }

  Future<List<Track>> getTrackCardsByIds(List<String> ids) async {
    if (ids.isEmpty) return [];
    final partials = await _fetchVisualLinks(_baseUrl, 3, ids.toSet().toList());
    final html = ids.map((id) => partials[id] ?? '').join();
    if (html.isEmpty) return [];
    return _parseAudioCards(
        html_parser.parse('<ul class="itemlist">$html</ul>'));
  }

  String _imgSrc(Element? img) {
    if (img == null) return '';
    for (final attr in ['data-smartload-src', 'data-src', 'src']) {
      final v = img.attributes[attr]?.trim() ?? '';
      if (v.isNotEmpty && v.contains('ngfiles.com')) return v;
    }
    return img.attributes['src']?.trim() ?? '';
  }

  List<Track> _parseArtistItems(Document doc, String artist) {
    final result = <Track>[];
    for (final a in doc.querySelectorAll('a.item-audiosubmission')) {
      final href = a.attributes['href'] ?? '';
      final id = RegExp(r'/audio/listen/(\d+)').firstMatch(href)?.group(1);
      if (id == null) continue;

      final title = (a.attributes['title'] ?? '').trim();
      if (title.isEmpty) continue;

      final iconUrl = _imgSrc(a.querySelector('img'));

      var wrapper = a;
      while (wrapper.parent != null &&
          !wrapper.classes.contains('audio-wrapper')) {
        wrapper = wrapper.parent!;
      }
      final playback = wrapper.querySelector('[data-audio-duration]');
      final durationStr = playback?.attributes['data-audio-duration'] ?? '';
      final duration = int.tryParse(durationStr) ?? 0;
      final audioTypeStr = playback?.attributes['data-audio-type'] ?? '';
      final audioType = int.tryParse(audioTypeStr) ?? 3;

      final genre = _listingGenre(a);

      result.add(Track(
        id: id,
        title: title,
        artist: artist,
        genre: genre,
        genreVerified: genre.isNotEmpty,
        iconUrl: iconUrl,
        duration: duration,
        audioType: audioType,
        authorUrl: 'https://${artist.toLowerCase()}.newgrounds.com/audio',
        score: _listingScore(a),
      ));
    }
    return result;
  }

  Future<List<Track>> _parseTracks(String url) async {
    final doc = await _connect(url);
    return _parseItems(doc);
  }

  String? _listingScore(Element card) => RegExp(r'Score:\s*(\d+(?:\.\d+)?)')
      .firstMatch(card.querySelector('.star-score')?.attributes['title'] ?? '')
      ?.group(1);

  List<Track> _parseItems(Document doc) {
    final items = doc.querySelectorAll('li[data-hub-id]');
    final result = <Track>[];

    for (final li in items) {
      final id = li.attributes['data-hub-id'] ?? '';
      if (id.isEmpty) continue;

      final playEl = li.querySelector('[data-audio-duration]') ??
          li.querySelector('[data-hub-id]');

      final title = (li.querySelector('.detail-title h4') ??
              li.querySelector('h4.item-title') ??
              li.querySelector('h4') ??
              li.querySelector('.title'))
          ?.text
          .trim();
      if (title == null || title.isEmpty) continue;

      final artistElement = li.querySelector('.detail-title strong') ??
          li.querySelector('strong') ??
          li.querySelector('.item-details-main strong') ??
          li.querySelector('.detail-author');
      final artist = artistElement?.text.trim() ?? '';

      // Try to find artist link (authorUrl)
      String? authorUrl;
      final artistLink = li.querySelector('.detail-title a') ??
          li.querySelector('.item-details-main a') ??
          artistElement?.parent;
      if (artistLink != null && artistLink.localName == 'a') {
        authorUrl = artistLink.attributes['href'];
      }

      final genre = _listingGenre(li);

      final durationStr = playEl?.attributes['data-audio-duration'] ??
          li.attributes['data-audio-duration'] ??
          '';
      final duration = int.tryParse(durationStr) ?? 0;

      final audioTypeStr = playEl?.attributes['data-audio-type'] ??
          li.attributes['data-audio-type'] ??
          '';
      final audioType = int.tryParse(audioTypeStr) ?? 3;

      final iconUrl = _imgSrc(li.querySelector('img'));

      // Views sorting needs the listen count from the listing itself.
      String? listens;
      final viewsElement = li.querySelector('.detail-views') ??
          li.querySelector('.views') ??
          li.querySelector('[class*="views"]');
      if (viewsElement != null) {
        final countMatch = RegExp(r'[\d.,]+(?:\s*[KMB])?', caseSensitive: false)
            .firstMatch(viewsElement.text);
        if (countMatch != null) {
          listens = countMatch.group(0)!.replaceAll(RegExp(r'\s+'), '');
        }
      }
      if (listens == null) {
        final viewsText = li
                .querySelector('[title*="Listens"], [title*="Views"]')
                ?.attributes['title'] ??
            li.text;
        final viewsMatch = RegExp(
                r'([\d.,]+(?:\s*[KMB])?)\s*(?:Listens?|Views?|Plays?)',
                caseSensitive: false)
            .firstMatch(viewsText);
        if (viewsMatch != null) {
          listens = viewsMatch.group(1)!.replaceAll(RegExp(r'\s+'), '');
        }
      }

      result.add(Track(
        id: id,
        title: title,
        artist: artist,
        genre: genre,
        genreVerified: genre.isNotEmpty,
        iconUrl: iconUrl,
        duration: duration,
        audioType: audioType,
        score: _listingScore(li),
        listens: listens,
        authorUrl: authorUrl,
      ));
    }
    return result;
  }

  List<Track> _parseAudioCards(Document doc) {
    // Continuation responses may contain bare <li> fragments without the list.
    final items = doc.querySelectorAll('div.audio-wrapper');
    final result = <Track>[];

    for (final li in items) {
      final a = li.querySelector(
              'div.item-audiosubmission-medium a.item-link, div.item-audiosubmission a.item-link') ??
          li.querySelector('a.item-audiosubmission');
      if (a == null) continue;

      final href = a.attributes['href'] ?? '';
      final id = RegExp(r'/audio/listen/(\d+)').firstMatch(href)?.group(1);
      if (id == null) continue;

      final fullTitle = (a.attributes['title'] ?? '').trim();
      if (fullTitle.isEmpty) continue;

      final artistElement =
          li.querySelector('.item-author strong, .detail-author') ??
              li.querySelector('strong');
      final artist = artistElement?.text.trim() ?? '';

      // Try to find artist link (authorUrl)
      String? authorUrl;
      if (artistElement != null) {
        final artistLink = artistElement.parent;
        if (artistLink != null && artistLink.localName == 'a') {
          authorUrl = artistLink.attributes['href'];
        }
      }

      final actualTitle =
          artist.isNotEmpty && fullTitle.startsWith('$artist - ')
              ? fullTitle.substring(artist.length + 3).trim()
              : fullTitle;

      final genre = _listingGenre(li);
      final durationStr = li
              .querySelector('[data-audio-duration]')
              ?.attributes['data-audio-duration'] ??
          '';
      final duration = int.tryParse(durationStr) ?? 0;
      final audioTypeStr = li
              .querySelector('[data-audio-type]')
              ?.attributes['data-audio-type'] ??
          '';
      final audioType = int.tryParse(audioTypeStr) ?? 3;

      final iconUrl = _imgSrc(li.querySelector('img'));

      result.add(Track(
        id: id,
        title: actualTitle,
        artist: artist,
        genre: genre,
        genreVerified: genre.isNotEmpty,
        iconUrl: iconUrl,
        duration: duration,
        audioType: audioType,
        score: _listingScore(li),
        authorUrl: authorUrl,
      ));
    }
    return result;
  }

  static Map<String, String> _headers(
          {String? referer, bool desktop = false}) =>
      {
        'User-Agent': desktop ? _desktopUserAgent : _userAgent,
        'Accept':
            'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8',
        'Accept-Language': 'en-US,en;q=0.9',
        'Upgrade-Insecure-Requests': '1',
        'sec-ch-ua':
            '"Chromium";v="124", "Google Chrome";v="124", "Not-A.Brand";v="99"',
        'sec-ch-ua-mobile': desktop ? '?0' : '?1',
        'sec-ch-ua-platform': desktop ? '"Windows"' : '"Android"',
        'Sec-Fetch-Dest': 'document',
        'Sec-Fetch-Mode': 'navigate',
        'Sec-Fetch-Site': referer == null ? 'none' : 'same-origin',
        'Sec-Fetch-User': '?1',
        if (referer != null) 'Referer': referer,
      };

  Future<http.Response> _fetch(String url, {bool desktop = false}) async {
    var target = Uri.parse(url);
    http.Response? response;

    for (var hop = 0; hop < 5; hop++) {
      final request = http.Request('GET', target)..followRedirects = false;
      request.headers.addAll(_headers(referer: _baseUrl, desktop: desktop));
      response = await http.Response.fromStream(
        await request.send().timeout(const Duration(seconds: 20)),
      );

      if (!response.isRedirect) break;
      final location = response.headers['location'];
      if (location == null || location.isEmpty) break;
      target = target.resolve(location);
    }

    final result = response!;
    if (result.statusCode == 429) throw NgRateLimitException();
    _throwIfRateLimited(result.body);
    if (result.statusCode != 200) {
      final h = result.headers;
      debugPrint('[ng] $url -> ${result.statusCode} '
          'server=${h['server']} cf-mitigated=${h['cf-mitigated']} '
          'cf-ray=${h['cf-ray']} len=${result.body.length}');
      final body = result.body;
      debugPrint(
          '[ng] body: ${body.substring(0, body.length < 300 ? body.length : 300)}');
    }
    return result;
  }

  Future<String> _connectRaw(String url) async {
    final response = await _fetch(url);
    if (response.statusCode != 200) {
      throw response.statusCode >= 500
          ? NgSiteDownException(response.statusCode, url)
          : Exception('HTTP ${response.statusCode} for $url');
    }
    return response.body;
  }

  Future<Document> _connect(String url) async =>
      html_parser.parse(await _connectRaw(url));

  void _throwIfRateLimited(String body) {
    final text = html_parser.parse(body).body?.text.toLowerCase() ?? '';
    if (text.contains("you're making too many requests") ||
        text.contains('you are making too many requests')) {
      throw NgRateLimitException();
    }
  }

  @visibleForTesting
  void throwIfRateLimitedForTest(String body) => _throwIfRateLimited(body);
}
