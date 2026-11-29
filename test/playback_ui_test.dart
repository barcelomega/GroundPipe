import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ngmusic/data/model/author.dart';
import 'package:ngmusic/data/model/newgrounds_link.dart';
import 'package:ngmusic/data/model/playlist.dart';
import 'package:ngmusic/data/model/track.dart';
import 'package:ngmusic/player/shuffle_session.dart';
import 'package:ngmusic/ui/newgrounds_links.dart';
import 'package:ngmusic/ui/screens/artist_favorites_screen.dart';
import 'package:ngmusic/ui/screens/artist_screen.dart';
import 'package:ngmusic/ui/screens/authors_screen.dart';
import 'package:ngmusic/ui/screens/discover_screen.dart';
import 'package:ngmusic/ui/screens/player_screen.dart';
import 'package:ngmusic/ui/screens/playlist_screen.dart';
import 'package:ngmusic/ui/screens/recommended_screen.dart';
import 'package:ngmusic/ui/screens/settings_screen.dart';
import 'package:ngmusic/ui/screens/staged_likes_screen.dart';
import 'package:ngmusic/ui/theme/app_theme.dart';
import 'package:ngmusic/ui/widgets/mini_player.dart';
import 'package:ngmusic/ui/widgets/track_artwork.dart';
import 'package:ngmusic/ui/widgets/track_list_item.dart';
import 'package:ngmusic/viewmodel/authors_viewmodel.dart';
import 'package:ngmusic/viewmodel/library_viewmodel.dart';
import 'package:ngmusic/viewmodel/ng_viewmodel.dart';
import 'package:ngmusic/viewmodel/recommendations_viewmodel.dart';

class _Player extends ChangeNotifier implements NgViewModel {
  @override
  Track? currentTrack;
  int previousCalls = 0;
  int clearSearchCalls = 0;
  bool previousAvailable = true;
  @override
  int trackGainDb = 0;
  @override
  Future<void> setTrackGain(String trackId, int gainDb) async {
    expect(trackId, currentTrack?.id);
    trackGainDb = gainDb;
    notifyListeners();
  }

  @override
  Duration get position => Duration.zero;
  @override
  bool shuffle = false;
  @override
  void toggleShuffle() => shuffle = !shuffle;
  @override
  int get repeat => 0;
  @override
  double get playbackSpeed => 1;
  @override
  double get playbackPitch => 0;
  @override
  bool get speedPitchChained => false;

  void selectTrack(Track? track) {
    currentTrack = track;
    notifyListeners();
  }

  List<Track>? activeQueue;
  Object? activeQueueId;
  Future<Track?> Function(String id) lookup = (id) async => _track(id);
  @override
  Future<Track?> resolveLinkedTrack(String id) => lookup(id);
  @override
  String? get playError => null;
  final pages = <(Object, List<String>)>[];
  @override
  void extendQueue(Object queueId, Iterable<Track> tracks) =>
      pages.add((queueId, tracks.map((t) => t.id).toList()));

  @override
  bool isActiveQueue(List<Track> tracks, {Object? queueId}) {
    if (queueId != null) return isActiveQueueId(queueId);
    final queue = activeQueue;
    if (queue == null || queue.length != tracks.length) return false;
    for (var i = 0; i < queue.length; i++) {
      if (queue[i].id != tracks[i].id) return false;
    }
    return true;
  }

  @override
  bool isActiveQueueId(Object? queueId) =>
      queueId != null && queueId == activeQueueId;

  @override
  Future<void> playTrack(Track track,
      {List<Track>? queue, Object? queueId}) async {
    activeQueue = queue;
    activeQueueId = queueId;
    selectTrack(track);
  }

  @override
  TabState stateOf(NgTab tab) => TabState()..loaded = true;
  @override
  String tabQueueId(NgTab tab) => 'discover:${tab.name}:0';
  @override
  Set<String> multiGenres = {};
  @override
  void applyDiscoverFilters({
    required Set<String> genres,
    String? sort,
    String? artistType,
    String? after,
    String? before,
    NgTab? tab,
  }) {
    multiGenres = Set.of(genres);
  }

  @override
  void clearSearch() => clearSearchCalls++;
  @override
  bool get isPlaying => false;
  @override
  Duration? get duration => null;
  @override
  double get playbackProgress => 0;
  @override
  bool hasPrev() => previousAvailable;
  @override
  bool hasNext() => false;
  @override
  Future<void> playPrev() async {
    previousCalls++;
  }

  @override
  void togglePlayPause() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Library extends ChangeNotifier implements LibraryViewModel {
  @override
  List<Playlist> playlists = [];
  List<PlaylistTrack> playlistRows = [];
  final reorderedPlaylists = <(int, List<String>)>[];
  final addedBatches = <(int?, List<String>)>[];
  final cachedIds = <String>[];
  final pins = <String>{};

  @override
  Future<void> addTracksToPlaylist(
      Playlist playlist, List<Track> tracks) async {
    addedBatches.add((playlist.id, tracks.map((track) => track.id).toList()));
  }

  @override
  Future<String?> cacheTrack(Track track,
      {void Function(int, int)? onProgress}) async {
    cachedIds.add(track.id);
    pins.add(track.id);
    return track.id;
  }

  @override
  Future<bool> areTracksCached(Iterable<String> ids) async =>
      ids.every(pins.contains);

  @override
  Future<int> removeCachedTracks(Iterable<String> ids) async =>
      ids.where(pins.remove).length;

  @override
  Future<void> removeStagedLikes(List<String> ids) async {
    likedTracks.removeWhere((track) => ids.contains(track.id));
    setLikedGenres(likedGenreIds);
  }

  @override
  Future<void> removeTracksFromPlaylist(
      int playlistId, List<String> ids) async {
    playlistRows.removeWhere(
        (row) => row.playlistId == playlistId && ids.contains(row.trackId));
    notifyListeners();
  }

  @override
  Future<List<PlaylistTrack>> getPlaylistTracks(int playlistId) async =>
      playlistRows.where((row) => row.playlistId == playlistId).toList();
  @override
  Future<void> reorderPlaylistTracks(
      int playlistId, List<String> trackIds) async {
    reorderedPlaylists.add((playlistId, trackIds));
  }

  @override
  List<Track> likedTracks = [];
  @override
  List<Track> filteredLikedTracks = [];
  @override
  Set<String> likedGenreIds = {};
  @override
  void setLikedGenres(Set<String> ids) {
    likedGenreIds = ids;
    filteredLikedTracks = ids.contains('5') ? [likedTracks.last] : likedTracks;
    notifyListeners();
  }

  @override
  bool isStagedLike(String id) => false;
  @override
  bool isBlacklisted(String id) => false;
  @override
  int get cacheRevision => 0;
  @override
  bool isCacheBusy(String id) => false;
  @override
  Future<bool> isTrackCached(String id) async => pins.contains(id);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Authors extends ChangeNotifier implements AuthorsViewModel {
  _Authors({
    this.loaded = false,
    this.subscriptions = const [],
    this.blockedAuthors = const [],
  });

  @override
  Author stateOf(Author author) => author;
  @override
  final bool loaded;
  @override
  final List<Author> subscriptions;
  @override
  final List<Author> blockedAuthors;
  @override
  bool isBlocked(Track track) => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Recommendations extends ChangeNotifier
    implements RecommendationsViewModel {
  @override
  List<Playlist> get availablePlaylists =>
      const [Playlist(id: 2, name: 'Ambient picks', createdAt: 0)];
  @override
  int? selectedPlaylistId;
  @override
  Set<String> genreIds = {};
  @override
  List<Track> get tracks => [];
  @override
  String get queueId => 'recommended:$selectedPlaylistId';
  @override
  bool get isGathering => false;
  @override
  bool get isLoadingCache => false;
  @override
  String? get error => null;

  final refreshedSources = <int?>[];

  @override
  Future<void> selectPlaylist(int? playlistId) async {
    selectedPlaylistId = playlistId;
    notifyListeners();
  }

  @override
  Future<void> setGenres(Set<String> ids) async {
    genreIds = ids;
    notifyListeners();
  }

  @override
  Future<void> refresh() async => refreshedSources.add(selectedPlaylistId);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Track _track(String id, {String? title, String artist = 'Artist'}) => Track(
      id: id,
      title: title ?? 'Track $id',
      artist: artist,
      genre: 'Ambient',
      genreVerified: true,
      iconUrl: '',
      duration: 0,
      audioType: 3,
    );

Widget _app(_Player player, Widget child,
        {Brightness brightness = Brightness.dark,
        _Library? library,
        _Authors? authors}) =>
    MultiProvider(
      providers: [
        ChangeNotifierProvider<NgViewModel>.value(value: player),
        ChangeNotifierProvider<LibraryViewModel>(
            create: (_) => library ?? _Library()),
        ChangeNotifierProvider<AuthorsViewModel>(
            create: (_) => authors ?? _Authors()),
      ],
      child: MaterialApp(
        theme: buildAppTheme(brightness, palette: AppPalette.teal),
        home: child,
      ),
    );

void main() {
  test('Orange is the default theme and replaces the saved Amber palette',
      () async {
    SharedPreferences.setMockInitialValues({'theme_palette': 'amber'});
    final prefs = await SharedPreferences.getInstance();
    final appearance = AppThemeController(prefs);
    addTearDown(appearance.dispose);
    expect(appearance.palette, AppPalette.orange);
    final colors = buildAppTheme(Brightness.dark).colorScheme;
    expect(colors.primary, const Color(0xFFFDA238));
    expect(colors.surface, const Color(0xFF100D0D));
    expect(colors.onSurface, const Color(0xFFF5F5F5));
    expect(colors.onPrimaryContainer, colors.onSurface);

    await prefs.setString('theme_palette', 'purple');
    appearance.reloadSettings();
    expect(appearance.palette, AppPalette.purple);
  });

  test('Other dark palettes have a dimmer background', () {
    for (final palette in AppPalette.values.where((p) => p != AppPalette.orange)) {
      final base = ColorScheme.fromSeed(
        seedColor: palette.seed,
        brightness: Brightness.dark,
      );
      final colors = palette.colorSchemeFor(Brightness.dark);
      expect(colors.surface.computeLuminance(),
          lessThan(base.surface.computeLuminance()), reason: palette.label);
      expect(colors.copyWith(surface: base.surface), base);
    }
  });

  testWidgets('Themed app bars retain their surface color over scrolled lists',
      (tester) async {
    for (final brightness in Brightness.values) {
      final theme = buildAppTheme(brightness);
      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey(brightness),
          theme: theme,
          home: Scaffold(
            appBar: AppBar(title: const Text('Section')),
            body: ListView.builder(
              itemCount: 30,
              itemBuilder: (_, index) => ListTile(title: Text('Row $index')),
            ),
          ),
        ),
      );
      Color? toolbarColor() => tester
          .element(find.text('Section'))
          .findAncestorWidgetOfExactType<Material>()
          ?.color;
      expect(toolbarColor(), theme.colorScheme.surface);
      await tester.drag(find.byType(ListView), const Offset(0, -380));
      await tester.pumpAndSettle();
      expect(find.text('Row 0').hitTestable(), findsNothing);
      expect(toolbarColor(), theme.colorScheme.surface);
    }
  });

  testWidgets('Recommended separates the genre and source sheets',
      (tester) async {
    final player = _Player()..currentTrack = _track('42');
    final recommendations = _Recommendations();
    addTearDown(recommendations.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<RecommendationsViewModel>.value(
        value: recommendations,
        child: _app(player, const RecommendedScreen()),
      ),
    );

    final sourceButton = find.byTooltip('Recommendation source');
    final genreButton = find.byTooltip('Filter by genre');
    final sheet = find.byType(BottomSheet);
    final allLikes = find.widgetWithText(ListTile, 'All Likes');
    final playlist = find.widgetWithText(ListTile, 'Ambient picks');
    expect(find.byType(DropdownButtonFormField<int>), findsNothing);
    expect(find.byTooltip('Refresh recommendations'), findsNothing);
    expect(tester.getCenter(genreButton).dx,
        lessThan(tester.getCenter(sourceButton).dx));
    expect(
      find.descendant(of: genreButton, matching: find.byIcon(Icons.filter_list)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: sourceButton, matching: find.byIcon(Icons.queue_music)),
      findsOneWidget,
    );
    await tester.tap(sourceButton);
    await tester.pumpAndSettle();
    expect(sheet, findsOneWidget);
    expect(tester.widget<ListTile>(allLikes).selected, isTrue);
    expect(tester.widget<ListTile>(playlist).selected, isFalse);

    await tester.tap(playlist);
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(recommendations.selectedPlaylistId, 2);
    expect(recommendations.refreshedSources, isEmpty);
    await tester.tap(genreButton);
    await tester.pumpAndSettle();
    expect(find.text('Select Genres'), findsOneWidget);
    await tester.tap(find.text('Electronic'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ambient'));
    await tester.tap(find.text('Dubstep'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Done (2 selected)'));
    await tester.pumpAndSettle();
    expect(recommendations.genreIds, {'5', '41'});
    expect(find.text('No recommendations match the selected genres'),
        findsOneWidget);
    await tester.drag(find.byType(ListView), const Offset(0, 350));
    await tester.pumpAndSettle();
    expect(recommendations.refreshedSources, [2]);

    await tester.tap(sourceButton);
    await tester.pumpAndSettle();
    expect(tester.widget<ListTile>(playlist).selected, isTrue);
    await tester.tap(allLikes);
    await tester.pumpAndSettle();
    expect(recommendations.selectedPlaylistId, isNull);
    expect(recommendations.genreIds, {'5', '41'});
    await tester.tap(find.text('Clear filter'));
    await tester.pumpAndSettle();
    expect(recommendations.genreIds, isEmpty);
    expect(player.currentTrack?.id, '42');
  });

  testWidgets('Settings reads the package version and saves theme preferences',
      (tester) async {
    const channel = MethodChannel('ngmusic/app-info');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'getVersion');
      return '9.8.7+4321';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final appearance = AppThemeController(prefs);
    addTearDown(appearance.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: appearance,
        child: Consumer<AppThemeController>(
          builder: (_, appearance, __) => MaterialApp(
            theme: buildAppTheme(
              Brightness.dark,
              palette: appearance.palette,
              amoled: appearance.amoled,
            ),
            home: const SettingsScreen(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final logo = tester.widget<SvgPicture>(find.byType(SvgPicture));
    expect((logo.bytesLoader as SvgAssetLoader).assetName, 'assets/valve.svg');
    final heading = tester.widget<Text>(find.text('GroundPipe'));
    expect(heading.style?.fontWeight, FontWeight.bold);
    expect(find.text('Version 9.8.7+4321'), findsOneWidget);
    expect(find.text('Orange'), findsNothing);

    await tester.tap(find.text('Color theme'));
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    Finder option(AppPalette palette) => find.descendant(
          of: dialog,
          matching: find.bySemanticsLabel(palette.label),
        );
    final teal = option(AppPalette.teal);
    final orange = option(AppPalette.orange);
    Finder checkIn(Finder swatch) =>
        find.descendant(of: swatch, matching: find.byIcon(Icons.check));
    expect(checkIn(orange), findsOneWidget);
    expect(checkIn(teal), findsNothing);
    expect(find.text('Teal'), findsNothing);
    for (final palette in AppPalette.values) {
      expect(option(palette), findsOneWidget);
    }
    final tealColors = AppPalette.teal.colorSchemeFor(Brightness.dark);
    final swatch = tester.widget<Ink>(
      find.descendant(of: teal, matching: find.byType(Ink)),
    );
    final decoration = swatch.decoration! as BoxDecoration;
    expect(decoration.shape, BoxShape.circle);
    expect(decoration.gradient!.colors.toSet(),
        {tealColors.primary, tealColors.surface});

    await tester.tap(teal);
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
    final theme = Theme.of(tester.element(find.byType(SettingsScreen)));
    expect(theme.colorScheme.primary, tealColors.primary);
    await prefs.reload();
    final reloaded = AppThemeController(prefs);
    addTearDown(reloaded.dispose);
    expect(reloaded.palette, AppPalette.teal);

    await tester.tap(find.text('Color theme'));
    await tester.pumpAndSettle();
    expect(checkIn(teal), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    final amoledSwitch = find.widgetWithText(SwitchListTile, 'AMOLED mode');
    ThemeData currentTheme() =>
        Theme.of(tester.element(find.byType(SettingsScreen)));
    expect(tester.widget<SwitchListTile>(amoledSwitch).value, isFalse);
    expect(currentTheme().scaffoldBackgroundColor, tealColors.surface);
    await tester.ensureVisible(amoledSwitch);
    await tester.tap(amoledSwitch);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(amoledSwitch).value, isTrue);
    expect(currentTheme().colorScheme.surface, Colors.black);
    expect(currentTheme().scaffoldBackgroundColor, Colors.black);
    expect(currentTheme().appBarTheme.backgroundColor, Colors.black);
    expect(currentTheme().navigationBarTheme.backgroundColor, Colors.black);
    expect(currentTheme().colorScheme.primary, tealColors.primary);
    await prefs.reload();
    reloaded.reloadSettings();
    expect(reloaded.amoled, isTrue);

    await tester.tap(amoledSwitch);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(amoledSwitch).value, isFalse);
    expect(currentTheme().scaffoldBackgroundColor, tealColors.surface);
  });

  test('only listen and artist URLs on Newgrounds are routed', () {
    expect(
        (NewgroundsLink.parse(
                    ' https://www.NEWGROUNDS.com/audio/listen/42/?ref=test#player ')
                as TrackLink)
            .id,
        '42');
    expect(
        (NewgroundsLink.parse('x.newgrounds.com') as ArtistLink).username, 'x');
    for (final input in [
      'some song',
      '12345',
      'https://newgrounds.com/audio/listen/abc',
      'https://www.newgrounds.com/',
      'https://artist.newgrounds.com/news',
      'https://newgrounds.com.evil.test/audio/listen/42',
      'https://newgrounds.com@elsewhere.test/audio/listen/42',
      'ftp://artist.newgrounds.com/',
      'https://artist.newgrounds.com:9000/'
    ]) {
      expect(NewgroundsLink.parse(input), isNull, reason: input);
    }
  });

  testWidgets(
      'search submits track links to a singleton player and artist links without changing playback',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final player = _Player();
    final old = [_track('51'), _track('52')];
    await player.playTrack(old.first, queue: old, queueId: 'likes:');
    await http.runWithClient(() async {
      await tester.pumpWidget(_app(player, const DiscoverScreen()));
      await tester.tap(find.byIcon(Icons.search));
      await tester.pumpAndSettle();
      Future<void> submit(String url) async {
        await tester.enterText(find.byType(TextField), url);
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
      }

      await submit('https://newgrounds.com/audio/listen/51');
      expect(find.byType(PlayerScreen), findsOneWidget);
      expect(player.activeQueue!.map((t) => t.id), ['51']);
      expect(player.activeQueueId, 'link:51');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await submit('https://my-artist.newgrounds.com');
      expect(tester.widget<ArtistScreen>(find.byType(ArtistScreen)).authorUrl,
          'https://my-artist.newgrounds.com/audio');
      expect(player.currentTrack?.id, '51');
      expect(player.activeQueueId, 'link:51');
    }, () => MockClient((_) async => http.Response('<html></html>', 200)));
  });

  testWidgets(
      'launch and subsequent Android links replace pending lookups; unavailable links preserve playback',
      (tester) async {
    const channel = EventChannel('ngmusic/links');
    late MockStreamHandlerEventSink android;
    tester.binding.defaultBinaryMessenger.setMockStreamHandler(
      channel,
      MockStreamHandler.inline(onListen: (_, events) {
        android = events;
        events.success('https://newgrounds.com/audio/listen/61');
      }),
    );
    final lateTrack = Completer<Track?>();
    final player = _Player()
      ..lookup = (id) async {
        if (id == '61') return lateTrack.future;
        return id == '62' ? _track(id) : null;
      };
    await http.runWithClient(() async {
      await tester.pumpWidget(_app(player,
          const IncomingNewgroundsLinks(child: Scaffold(body: Text('Home')))));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      android
          .success('Shared track\nhttps://www.newgrounds.com/audio/listen/62');
      await tester.pumpAndSettle();
      lateTrack.complete(_track('61'));
      await tester.pumpAndSettle();
      expect(find.byType(PlayerScreen), findsOneWidget);
      expect(player.currentTrack?.id, '62');
      android.success('https://www.newgrounds.com/audio/listen/63');
      await tester.pumpAndSettle();
      expect(find.textContaining('#63'), findsOneWidget);
      expect(player.activeQueueId, 'link:62');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Home'), findsOneWidget);
    }, () => MockClient((_) async => http.Response('<html></html>', 200)));
  });

  for (final favorites in [false, true]) {
    final source = favorites ? 'artist-favorites' : 'artist';
    testWidgets(
        '$source publishes the next page even after an overlapping page',
        (tester) async {
      final player = _Player();
      const url = 'https://artist.newgrounds.com/audio';
      final path = favorites ? '/favorites/audio' : '/audio';
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(
            player,
            favorites
                ? const ArtistFavoritesScreen(authorUrl: url)
                : const ArtistScreen(authorUrl: url)));
        await tester.pumpAndSettle();
        await tester.longPress(find.text('Song 41'));
        await tester.pumpAndSettle();
        expect(find.text('Open artist page'),
            favorites ? findsOneWidget : findsNothing);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await tester.tap(find.text('Song 41'));
        await tester.pumpAndSettle();
        for (var i = 0; i < 2; i++) {
          await tester.tap(find.text('Load more'));
          await tester.pumpAndSettle();
        }
        expect(find.text('Song 42'), findsOneWidget);
        expect(player.activeQueueId, '$source:artist');
        expect(player.pages.map((entry) => entry.$1),
            everyElement(player.activeQueueId));
        expect(player.pages.map((entry) => entry.$2), [
          ['41'],
          isEmpty,
          ['42']
        ]);
      },
          () => MockClient((request) async {
                if (request.url.path != path) return http.Response('', 200);
                final page = request.url.queryParameters['page'] ?? '1';
                final id = page == '4' ? '42' : '41';
                final next = page == '1' ? 3 : 4;
                final controller = favorites
                    ? 'UsersFavoritesController'
                    : 'UsersContentController';
                return http.Response('''
          <ul class="itemlist"><li><div class="audio-wrapper">
          <a class="item-audiosubmission" href="/audio/listen/$id" title="Song $id"></a>
          </div></li></ul>
          ${page == '4' ? '' : '<script>$controller.loadMore(el, "https://artist.newgrounds.com$path?page=$next")</script>'}
        ''', 200);
              }));
    });
  }

  testWidgets('subscription and blocked author menus open in bottom sheets',
      (tester) async {
    final player = _Player();
    final authors = _Authors(
      loaded: true,
      subscriptions: const [
        Author(username: 'listener', name: 'Listener', subscribed: true),
      ],
      blockedAuthors: const [
        Author(username: 'muted', name: 'Muted', blocked: true),
      ],
    );
    await http.runWithClient(() async {
      await tester
          .pumpWidget(_app(player, const AuthorsScreen(), authors: authors));
      await tester.tap(find.byTooltip('Subscriptions options'));
      await tester.pumpAndSettle();
      final sheet = find.byType(BottomSheet);
      expect(sheet, findsOneWidget);
      expect(find.text('Import Subscriptions'), findsOneWidget);
      expect(find.text('Clear Subscriptions'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Actions for Listener'));
      await tester.pumpAndSettle();
      expect(sheet, findsOneWidget);
      expect(find.text('Unsubscribe'), findsOneWidget);
      expect(find.text('Block'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      await tester.pumpWidget(
          _app(player, const AuthorsScreen(blocked: true), authors: authors));
      await tester.pump();
      await tester.tap(find.byTooltip('Actions for Muted'));
      await tester.pumpAndSettle();
      expect(sheet, findsOneWidget);
      expect(find.text('Unblock'), findsOneWidget);
      expect(find.text('Subscribe'), findsOneWidget);
    }, () => MockClient((_) async => http.Response('<html></html>', 200)));
  });

  testWidgets('Likes group actions operate on the selected rows',
      (tester) async {
    const progressChannel = MethodChannel('ngmusic/track-batch-progress');
    final progress = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        progressChannel, (call) async => progress.add(call));
    final tracks = [_track('71'), _track('72'), _track('73')];
    final library = _Library()
      ..likedTracks = tracks
      ..filteredLikedTracks = tracks
      ..pins.addAll(['71', '72'])
      ..playlists = const [Playlist(id: 2, name: 'Destination', createdAt: 0)];
    final player = _Player();
    await tester
        .pumpWidget(_app(player, const StagedLikesScreen(), library: library));
    await tester.tap(find.byTooltip('Likes options'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.text('Import Likes'), findsOneWidget);
    expect(find.text('Clear Likes'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Select tracks'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Track 71'));
    await tester.tap(find.text('Track 73'));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);
    expect(player.currentTrack, isNull);

    Future<void> openActions() async {
      await tester.tap(find.byTooltip('Group actions'));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.text('2 selected elements'), findsOneWidget);
    }

    Future<void> action(String label) async {
      await openActions();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await action('Add to playlist');
    await tester.tap(find.text('Destination'));
    await tester.pumpAndSettle();
    expect(library.addedBatches.single.$1, 2);
    expect(library.addedBatches.single.$2, ['71', '73']);

    await action('Cache offline');
    expect(library.cachedIds, ['71', '73']);
    expect(progress.map((call) => call.method),
        ['start', 'progress', 'progress', 'progress', 'finish']);
    expect(progress.first.arguments['total'], 2);
    expect(progress.first.arguments['download'], false);
    expect(progress[3].arguments['completed'], 2);

    await action('Remove from cache');
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(library.pins, {'71', '72', '73'});
    await action('Remove from cache');
    await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
    await tester.pumpAndSettle();
    expect(library.pins, {'72'});
    expect(library.likedTracks, hasLength(3));
    expect(find.text('2 selected'), findsOneWidget);

    await openActions();
    expect(find.text('Cache offline'), findsOneWidget);
    expect(find.text('Remove from cache'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await action('Remove from Likes');
    await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
    await tester.pumpAndSettle();
    expect(find.text('Likes'), findsOneWidget);
    expect(library.likedTracks.map((track) => track.id), ['72']);
    expect(find.text('Track 72'), findsOneWidget);
  });

  testWidgets('playlist Select all includes tracks beyond the viewport',
      (tester) async {
    const playlist = Playlist(id: 1, name: 'Source', createdAt: 0);
    final library = _Library()
      ..playlistRows = [
        for (var i = 0; i < 60; i++)
          PlaylistTrack(
            playlistId: 1,
            trackId: '$i',
            title: 'Track $i',
            artist: 'Artist',
            genre: i == 0 ? 'Ambient' : null,
            duration: 0,
            iconUrl: '',
            position: i,
            addedAt: 0,
          ),
        const PlaylistTrack(
          playlistId: 2,
          trackId: '0',
          title: 'Track 0',
          artist: 'Artist',
          duration: 0,
          iconUrl: '',
          position: 0,
          addedAt: 0,
        ),
      ];
    await tester.pumpWidget(_app(
        _Player(), const PlaylistScreen(playlist: playlist),
        library: library));
    await tester.pumpAndSettle();
    expect(find.text('Track 59'), findsNothing);
    final firstRow = find.widgetWithText(TrackListItem, 'Track 0');
    expect(find.descendant(of: firstRow, matching: find.text('Ambient')),
        findsOneWidget);
    final dragHandle =
        find.descendant(of: firstRow, matching: find.byIcon(Icons.drag_handle));
    expect(dragHandle, findsOneWidget);
    final drag = await tester.startGesture(tester.getCenter(dragHandle));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    await drag.moveBy(Offset(0, tester.getSize(firstRow).height * 0.75));
    await tester.pump();
    await drag.up();
    await tester.pumpAndSettle();
    expect(library.reorderedPlaylists.single.$1, 1);
    expect(library.reorderedPlaylists.single.$2.take(3), ['1', '0', '2']);
    await tester.tap(find.byTooltip('Select tracks'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.drag_handle), findsNothing);
    expect(find.byTooltip('Group actions'), findsNothing);
    await tester.tap(find.byTooltip('Select all'));
    await tester.pumpAndSettle();
    expect(find.text('60 selected'), findsOneWidget);
    await tester.tap(find.text('Track 0'));
    await tester.pumpAndSettle();
    expect(find.text('59 selected'), findsOneWidget);
    await tester.longPress(find.text('Track 0'));
    await tester.pumpAndSettle();
    expect(find.text('59 selected'), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);

    await tester.longPress(find.text('Track 1'));
    await tester.pumpAndSettle();
    final sheet = find.byType(BottomSheet);
    final artwork = tester.widgetList<TrackArtwork>(
        find.descendant(of: sheet, matching: find.byType(TrackArtwork)));
    expect(artwork.map((preview) => preview.track.id), ['3', '2', '1']);
    expect(find.text('59 selected elements'), findsOneWidget);
    expect(find.text('Add to playlist'), findsOneWidget);
    expect(find.text('Cache offline'), findsOneWidget);
    expect(find.text('Download'), findsOneWidget);
    await tester.tap(find.text('Remove from playlist'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
    await tester.pumpAndSettle();
    expect(find.text('Source'), findsOneWidget);
    expect(find.text('1 track'), findsOneWidget);
    expect(library.playlistRows.map((row) => row.playlistId), [1, 2]);
    expect(library.playlistRows.map((row) => row.trackId), ['0', '0']);
  });

  testWidgets('local shuffle includes rows past the first 50 without scrolling',
      (tester) async {
    final tracks = List.generate(75, (i) => _track('$i'));
    final library = _Library()
      ..likedTracks = tracks
      ..filteredLikedTracks = tracks
      ..playlistRows = [
        for (final track in tracks)
          PlaylistTrack(
              playlistId: 1,
              trackId: track.id,
              title: track.title,
              genre: track.genre,
              artist: track.artist,
              duration: 0,
              iconUrl: '',
              position: int.parse(track.id),
              addedAt: 0),
      ];
    final player = _Player();
    void checkQueue(String id) {
      expect(player.activeQueueId, id);
      final session = ShuffleSession(player.currentTrack!, player.activeQueue!);
      final ids = [player.currentTrack!.id];
      while (session.hasNext(repeatAll: false)) {
        ids.add(session.next(repeatAll: false)!.id);
      }
      expect(ids, unorderedEquals(tracks.map((track) => track.id)));
    }

    await tester
        .pumpWidget(_app(player, const StagedLikesScreen(), library: library));
    expect(find.text('Track 74'), findsNothing);
    await tester.tap(find.text('Track 0'));
    checkQueue('likes:');

    const playlist = Playlist(id: 1, name: 'All tracks', createdAt: 0);
    await tester.pumpWidget(_app(
        player, const PlaylistScreen(playlist: playlist),
        library: library));
    await tester.pumpAndSettle();
    expect(find.text('Track 74'), findsNothing);
    expect(find.byIcon(Icons.shuffle), findsNothing);
    await tester.tap(find.descendant(
        of: find.byType(TrackListItem), matching: find.text('Track 0')));
    checkQueue('playlist:1');
  });

  testWidgets(
      'Likes applies the shared genre picker and plays from its filtered rows',
      (tester) async {
    final tracks = [_track('1')..genre = 'Pop', _track('2')];
    final library = _Library()
      ..likedTracks = tracks
      ..filteredLikedTracks = tracks;
    final player = _Player()
      ..currentTrack = tracks.last
      ..activeQueue = tracks
      ..activeQueueId = 'likes:';
    await tester
        .pumpWidget(_app(player, const StagedLikesScreen(), library: library));

    TrackListItem rowFor(String title) => tester.widget<TrackListItem>(find
        .ancestor(of: find.text(title), matching: find.byType(TrackListItem)));
    expect(rowFor('Track 2').highlightCurrentTrack, isTrue);
    await tester.tap(find.byTooltip('Filter by genre'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Electronic'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(CheckboxListTile, 'Ambient'));
    await tester.pump();
    await tester.tap(find.text('Done (1 selected)'));
    await tester.pumpAndSettle();
    expect(library.likedGenreIds, {'5'});
    expect(find.text('Track 1'), findsNothing);
    // The old queue is still playing, so the filtered list is not highlighted.
    expect(rowFor('Track 2').highlightCurrentTrack, isFalse);
    await tester.tap(find.ancestor(
      of: find.text('Track 2'),
      matching: find.byType(TrackListItem),
    ));
    expect(player.activeQueue?.map((t) => t.id), ['2']);
    expect(player.activeQueueId, 'likes:5');
    expect(player.currentTrack?.id, '2');
    await tester.pumpAndSettle();
    expect(rowFor('Track 2').highlightCurrentTrack, isTrue);
    await tester.tap(find.byTooltip('Filter by genre'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear'));
    await tester.pump();
    await tester.tap(find.text('Done (0 selected)'));
    await tester.pumpAndSettle();
    expect(find.text('Track 1'), findsOneWidget);
  });

  testWidgets('Likes toolbar and search float together over the track list',
      (tester) async {
    final tracks = List.generate(40, (i) => _track('$i'));
    final library = _Library()
      ..likedTracks = tracks
      ..filteredLikedTracks = tracks;
    await tester.pumpWidget(
      _app(_Player(), const StagedLikesScreen(), library: library),
    );
    final scroll = find.byType(CustomScrollView);
    final title = find.text('Likes').hitTestable();
    final search = find.byType(TextField).hitTestable();
    expect(title, findsOneWidget);
    expect(search, findsOneWidget);
    Color? toolbarColor() =>
        tester.element(title).findAncestorWidgetOfExactType<Material>()?.color;
    final initialColor = toolbarColor();
    expect(initialColor, isNotNull);

    await tester.drag(scroll, const Offset(0, -460));
    await tester.pumpAndSettle();
    expect(title, findsNothing);
    expect(search, findsNothing);

    final returnGesture = await tester.startGesture(tester.getCenter(scroll));
    await returnGesture.moveBy(const Offset(0, 24));
    await tester.pump();
    await returnGesture.moveBy(const Offset(0, 42));
    await tester.pump();
    await returnGesture.up();
    await tester.pumpAndSettle();
    expect(tester.widget<CustomScrollView>(scroll).controller!.offset,
        greaterThan(0));
    expect(title, findsOneWidget);
    expect(search, findsOneWidget);
    expect(toolbarColor(), initialColor);
    expect(tester.widget<AppBar>(find.byType(AppBar)).toolbarOpacity, 1);

    await tester.tap(find.byTooltip('Select tracks'));
    await tester.pumpAndSettle();
    await tester.drag(scroll, const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Select all').hitTestable(), findsOneWidget);
  });

  testWidgets('Likes searches every local row without changing playback',
      (tester) async {
    final byTitle = _track('101', title: 'Northern Lights');
    final byArtist =
        _track('102', title: 'Afterglow', artist: 'Lights Ensemble');
    final tracks = [
      byTitle,
      ...List.generate(75, (i) => _track('$i')),
      byArtist,
    ];
    final library = _Library()
      ..likedTracks = tracks
      ..filteredLikedTracks = tracks;
    final player = _Player()
      ..currentTrack = byTitle
      ..activeQueue = tracks
      ..activeQueueId = 'likes:';
    await tester
        .pumpWidget(_app(player, const StagedLikesScreen(), library: library));

    Finder row(String title) => find.widgetWithText(TrackListItem, title);
    final search = find.byType(TextField);
    expect(row(byArtist.title), findsNothing);
    await tester.enterText(search, '  iGh  ');
    await tester.pump();
    expect(row(byTitle.title), findsOneWidget);
    expect(row(byArtist.title), findsOneWidget);
    expect(row('Track 0'), findsNothing);
    expect(player.activeQueue, same(tracks));
    expect(
        tester.widget<TrackListItem>(row(byTitle.title)).highlightCurrentTrack,
        isFalse);

    await tester.tap(find.byTooltip('Select tracks'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Select all'));
    await tester.pump();
    expect(find.text('2 selected'), findsOneWidget);
    await tester.tap(find.byTooltip('Close selection'));
    await tester.pump();

    await tester.tap(row(byTitle.title));
    await tester.pump();
    final searchQueue = player.activeQueue;
    expect(searchQueue, [byTitle, byArtist]);
    expect(
        tester.widget<TrackListItem>(row(byTitle.title)).highlightCurrentTrack,
        isTrue);

    await tester.enterText(search, 'ENseM');
    await tester.pump();
    expect(row(byTitle.title), findsNothing);
    expect(row(byArtist.title), findsOneWidget);
    await tester.enterText(search, 'ENseMX');
    await tester.pump();
    expect(find.text('No likes match your search'), findsOneWidget);
    await tester.tap(find.byTooltip('Clear search'));
    await tester.pump();
    expect(row('Track 0'), findsOneWidget);
    expect(player.currentTrack, same(byTitle));
    expect(player.activeQueue, same(searchQueue));
  });

  testWidgets('full player adjusts and resets the selected track gain',
      (tester) async {
    final player = _Player()
      ..currentTrack = _track('108')
      ..trackGainDb = 5;
    await http.runWithClient(() async {
      await tester.pumpWidget(_app(player, const PlayerScreen()));
      final genre = find.text('Ambient');
      final trackId = find.text('108');
      expect(find.text('(108)'), findsNothing);
      expect(
        tester.getTopLeft(trackId).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(genre).dy),
      );
      final options = find.text('Playback Options');
      final gainSection = find.text('Unique gain');
      final up = find.byTooltip('Increase Gain');
      expect(tester.getTopLeft(gainSection).dy,
          greaterThan(tester.getTopLeft(options).dy));
      expect(up, findsNothing);
      await tester.ensureVisible(gainSection);
      await tester.tap(gainSection);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Increase Speed'), findsNothing);
      expect(find.text('Applies only to this track'), findsNothing);
      await tester.ensureVisible(up);
      await tester.pumpAndSettle();
      expect(find.text('+5 dB'), findsOneWidget);
      await tester.tap(up);
      await tester.pump();
      expect(find.text('+6 dB'), findsOneWidget);
      final slider = tester.widget<Slider>(
          find.byWidgetPredicate((w) => w is Slider && w.label == '+6 dB'));
      expect([slider.min, slider.max, slider.divisions], [-12, 12, 24]);
      await tester.tap(find.byTooltip('Reset gain to 0 dB'));
      await tester.pump();
      expect(find.text('0 dB'), findsOneWidget);
      expect(player.trackGainDb, 0);

      await tester.ensureVisible(options);
      await tester.tap(options);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Increase Speed'), findsOneWidget);
      expect(up, findsOneWidget);
    }, () => MockClient((_) async => http.Response('<html></html>', 200)));
  });

  testWidgets('search history stays under the toolbar and Back closes search',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'search_history': ['Ambient', 'Piano'],
    });
    final player = _Player();
    await tester.pumpWidget(_app(player, const DiscoverScreen()));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.search));
    await tester.pumpAndSettle();

    final toolbar = tester.getRect(find.byType(AppBar));
    final history =
        tester.getRect(find.widgetWithText(ListTile, 'Recent searches'));
    expect(history.top, closeTo(toolbar.bottom, 1));
    expect(find.text('Ambient'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Discover'), findsOneWidget);
    expect(player.clearSearchCalls, 1);
  });

  testWidgets('Discover genre picker stays in bounds and badges applied genres',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    tester.view.padding = const FakeViewPadding(top: 60, bottom: 24);
    addTearDown(tester.view.reset);
    final player = _Player();
    await tester.pumpWidget(_app(player, const DiscoverScreen()));
    await tester.pumpAndSettle();
    final filter = find.byTooltip('Filter & Sort');
    final badge = find.descendant(of: filter, matching: find.byType(Badge));
    expect(tester.widget<Badge>(badge).isLabelVisible, isFalse);
    await tester.tap(filter);
    await tester.pumpAndSettle();
    await tester.tap(find.text('All Genres'));
    await tester.pumpAndSettle();

    final picker = find.ancestor(
        of: find.text('Select Genres'), matching: find.byType(BottomSheet));
    expect(tester.getTopLeft(picker).dy, greaterThanOrEqualTo(60));
    final done = find.widgetWithText(FilledButton, 'Done (0 selected)');
    expect(tester.getBottomLeft(done).dy, lessThanOrEqualTo(800 - 24));
    await tester.tap(find.text('Electronic'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ambient'));
    await tester.tap(find.text('Dance'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Done (2 selected)'));
    await tester.pumpAndSettle();
    expect(find.text('Filter & Sort'), findsOneWidget);
    expect(player.multiGenres, isEmpty);
    final apply = find.text('Apply Filters');
    await tester.tap(apply);
    await tester.pumpAndSettle();
    expect(player.multiGenres, {'5', '6'});
    expect(find.descendant(of: badge, matching: find.text('2')), findsOneWidget);

    await tester.tap(filter);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reset'));
    await tester.tap(apply);
    await tester.pumpAndSettle();
    expect(player.multiGenres, isEmpty);
    expect(tester.widget<Badge>(badge).isLabelVisible, isFalse);
  });

  testWidgets('holding the genre invokes the track row action', (tester) async {
    var longPresses = 0;
    await tester.pumpWidget(_app(
        _Player(),
        Scaffold(
            body: TrackListItem(
          track: _track('104'),
          onLongPress: () => longPresses++,
        ))));
    expect(find.byTooltip('Ambient'), findsNothing);
    await tester.longPress(find.text('Ambient'));
    expect(longPresses, 1);
  });

  testWidgets(
      'new-track outline remains visible when playback selection changes',
      (tester) async {
    final player = _Player();
    final first = _track('101');
    final second = _track('102');
    await tester.pumpWidget(_app(
      player,
      Scaffold(
        body: Column(children: [
          TrackListItem(track: first, isNew: true),
          TrackListItem(track: second),
        ]),
      ),
      brightness: Brightness.light,
    ));
    await tester.pumpAndSettle();

    Material row(String title) => tester.widget<Material>(find
        .descendant(
          of: find.ancestor(
            of: find.text(title),
            matching: find.byType(TrackListItem),
          ),
          matching: find.byType(Material),
        )
        .first);

    final scheme =
        buildAppTheme(Brightness.light, palette: AppPalette.teal).colorScheme;
    final outlinedRow = find.widgetWithText(TrackRow, first.title);
    final normalRow = find.widgetWithText(TrackRow, second.title);
    final outline = find.descendant(
      of: outlinedRow,
      matching: find.byWidgetPredicate((widget) =>
          widget is DecoratedBox &&
          widget.decoration is BoxDecoration &&
          (widget.decoration as BoxDecoration).border != null),
    );
    Color outlineColor() {
      final decoration = tester.widget<DecoratedBox>(outline).decoration;
      return ((decoration as BoxDecoration).border! as Border).left.color;
    }

    expect(tester.getSize(outlinedRow), tester.getSize(normalRow));
    expect(tester.getTopLeft(find.text(first.title)).dx,
        tester.getTopLeft(find.text(second.title)).dx);
    expect(row(first.title).color, Colors.transparent);
    expect(outlineColor(), scheme.tertiary);

    player.selectTrack(first);
    await tester.pumpAndSettle();
    expect(row(first.title).color,
        Color.alphaBlend(scheme.primary.withValues(alpha: 0.14), scheme.surface));
    expect(outlineColor(), scheme.tertiary);
    expect(row(second.title).color, Colors.transparent);

    player.selectTrack(second);
    await tester.pumpAndSettle();
    expect(row(first.title).color, Colors.transparent);
    expect(row(second.title).color, isNot(Colors.transparent));
  });

  testWidgets('mini player previous control works on a narrow screen',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final player = _Player()..currentTrack = _track('103');
    await tester.pumpWidget(_app(
      player,
      const Scaffold(
          body: Align(alignment: Alignment.bottomCenter, child: MiniPlayer())),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('Previous track'));
    expect(player.previousCalls, 1);

    player.previousAvailable = false;
    player.selectTrack(player.currentTrack);
    await tester.pumpAndSettle();
    final button = tester.widget<IconButton>(
        find.widgetWithIcon(IconButton, Icons.skip_previous));
    expect(button.onPressed, isNull);
    expect(tester.takeException(), isNull);
  });
}
