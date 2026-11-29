import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'data/repository/cache_manager.dart';
import 'data/repository/image_cache_manager.dart';
import 'player/ng_audio_handler.dart';
import 'ui/newgrounds_links.dart';
import 'ui/screens/discover_screen.dart';
import 'ui/screens/library_screen.dart';
import 'ui/screens/timeline_screen.dart';
import 'ui/screens/recommended_screen.dart';
import 'ui/widgets/mini_player.dart';
import 'ui/theme/app_theme.dart';
import 'viewmodel/authors_viewmodel.dart';

import 'viewmodel/ng_viewmodel.dart';
import 'viewmodel/library_viewmodel.dart';
import 'viewmodel/recommendations_viewmodel.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Artist avatars and large covers use a small shared disk cache. Track
  // icons and the mini player are handled by CacheManager's artwork store.
  CachedNetworkImageProvider.defaultCacheManager =
      AppImageCacheManager.instance;
  // Cap Flutter's decoded image cache; metadata LRUs in NgRepository have
  // separate small entry limits.
  PaintingBinding.instance.imageCache.maximumSizeBytes = 384 * 1024 * 1024;
  // Finish local housekeeping before a new row can write to the temp store.
  await CacheManager.instance.initializeArtworkCaches();
  final preferences = await SharedPreferences.getInstance();
  runApp(NgMusicApp(handler: NgAudioHandler(), preferences: preferences));
}

class NgMusicApp extends StatelessWidget {
  final NgAudioHandler handler;
  final SharedPreferences preferences;
  const NgMusicApp({
    super.key,
    required this.handler,
    required this.preferences,
  });

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => AppThemeController(preferences)),
        ChangeNotifierProvider(create: (_) => AuthorsViewModel()),
        ChangeNotifierProvider(create: (_) => LibraryViewModel()),
        ChangeNotifierProvider(
            create: (context) => NgViewModel(handler,
                authors: context.read<AuthorsViewModel>(),
                library: context.read<LibraryViewModel>())),
        ChangeNotifierProvider(create: (_) => TimelineProgress()),
        ChangeNotifierProvider(
          create: (context) => RecommendationsViewModel(
            context.read<LibraryViewModel>(),
            onTracksLoaded: context.read<NgViewModel>().extendQueue,
          ),
        ),
      ],
      child: Consumer<AppThemeController>(
        builder: (_, appearance, __) {
          final palette = appearance.palette;
          return MaterialApp(
            title: 'GroundPipe',
            theme: buildAppTheme(Brightness.light, palette: palette),
            darkTheme: buildAppTheme(
              Brightness.dark,
              palette: palette,
              amoled: appearance.amoled,
            ),
            themeMode: ThemeMode.dark,
            home: const IncomingNewgroundsLinks(child: RootShell()),
          );
        },
      ),
    );
  }
}

class RootShell extends StatefulWidget {
  const RootShell({super.key});

  @override
  State<RootShell> createState() => _RootShellState();
}

class _RootShellState extends State<RootShell> {
  static const _timelineIndex = 2;
  int _currentIndex = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _currentIndex,
        children: [
          const DiscoverScreen(),
          const RecommendedScreen(),
          TimelineScreen(isActive: _currentIndex == _timelineIndex),
          const LibraryScreen(),
        ],
      ),
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Consumer<TimelineProgress>(
            builder: (context, progress, _) {
              if (!progress.isLoading) return const SizedBox.shrink();
              return _LoadingBanner(progress.isAssembling
                  ? 'Loading timeline... Sorting tracks'
                  : 'Loading timeline...');
            },
          ),
          const MiniPlayer(),

          // Navigation
          NavigationBar(
            selectedIndex: _currentIndex,
            onDestinationSelected: (i) => setState(() => _currentIndex = i),
            destinations: const [
              NavigationDestination(
                icon: Icon(Icons.explore_outlined),
                selectedIcon: Icon(Icons.explore),
                label: 'Discover',
              ),
              NavigationDestination(
                icon: Icon(Icons.star_border),
                selectedIcon: Icon(Icons.star),
                label: 'Recommended',
              ),
              NavigationDestination(
                icon: Icon(Icons.dynamic_feed_outlined),
                selectedIcon: Icon(Icons.dynamic_feed),
                label: 'Timeline',
              ),
              NavigationDestination(
                icon: Icon(Icons.library_music_outlined),
                selectedIcon: Icon(Icons.library_music),
                label: 'Library',
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _LoadingBanner extends StatelessWidget {
  const _LoadingBanner(this.message);
  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
        color: theme.colorScheme.secondaryContainer,
        child: SafeArea(
            top: false,
            child: SizedBox(
                width: double.infinity,
                child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    child: Text(message,
                        style: theme.textTheme.labelLarge?.copyWith(
                            color: theme.colorScheme.onSecondaryContainer))))));
  }
}
