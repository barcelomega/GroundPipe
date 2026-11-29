import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../viewmodel/authors_viewmodel.dart';
import '../../viewmodel/ng_viewmodel.dart';
import '../../viewmodel/library_viewmodel.dart';
import '../../data/model/track.dart';
import '../../data/repository/local_db.dart';
import '../../data/repository/ng_repository.dart';
import '../../data/repository/cache_manager.dart';
import 'artist_screen.dart';
import '../widgets/cache_pin_button.dart';
import '../widgets/track_artwork.dart';
import '../widgets/track_context_menu.dart';
import '../widgets/track_list_item.dart';
import '../widgets/waveform_progress.dart';

class PlayerScreen extends StatefulWidget {
  static const routeName = '/player';
  const PlayerScreen({super.key});

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  final _repository = NgRepository();
  List<Track> _recommendations = const [];
  String? _recommendationsFor;
  bool _recommendationsLoading = false;
  bool _recommendationsUnavailable = false;
  int _recommendationsRequest = 0;
  NgViewModel? _viewModel;

  @override
  void initState() {
    super.initState();
    _viewModel = context.read<NgViewModel>()..addListener(_onPlayerChanged);
    _loadRecommendations(_viewModel?.currentTrack?.id);
  }

  @override
  void dispose() {
    _viewModel?.removeListener(_onPlayerChanged);
    super.dispose();
  }

  void _onPlayerChanged() {
    final trackId = _viewModel?.currentTrack?.id;
    if (trackId != _recommendationsFor) _loadRecommendations(trackId);
  }

  Future<void> _loadRecommendations(String? trackId) async {
    final request = ++_recommendationsRequest;
    if (trackId == null) {
      if (!mounted) return;
      setState(() {
        _recommendationsFor = null;
        _recommendations = const [];
        _recommendationsLoading = false;
        _recommendationsUnavailable = false;
      });
      return;
    }

    setState(() {
      _recommendationsFor = trackId;
      _recommendationsLoading = true;
      _recommendationsUnavailable = false;
    });

    try {
      final tracks = await _repository.fetchRecommendedTracks(trackId);
      CacheManager.instance.schedulePermanentArtworkSync();
      if (!mounted || request != _recommendationsRequest) return;
      unawaited(CacheManager.instance.preloadPermanentIcons(tracks));
      setState(() {
        _recommendations = tracks;
        _recommendationsLoading = false;
      });
    } catch (_) {
      if (!mounted || request != _recommendationsRequest) return;
      setState(() {
        _recommendationsLoading = false;
        _recommendationsUnavailable = true;
      });
    }
  }

  String _formatDuration(Duration d) {
    final minutes = d.inMinutes;
    final seconds = d.inSeconds % 60;
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }

  String _formatRatingStars(String? score) {
    if (score == null || score.isEmpty) return '';

    final rating = double.tryParse(score) ?? 0.0;
    final stars = rating.round();

    return '★' * stars.clamp(0, 5);
  }

  @override
  Widget build(BuildContext context) {
    final vm = context.watch<NgViewModel>();
    final track = vm.currentTrack;

    if (track == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Player')),
        body: const Center(child: Text('No track playing')),
      );
    }

    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Scaffold(
      backgroundColor: colorScheme.surface,
      body: SafeArea(
        child: Column(
          children: [
            // Top bar
            SizedBox(
              height: 56,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  DefaultTextStyle.merge(
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (track.genre.isNotEmpty) Text(track.genre),
                        Text(track.id),
                      ],
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: IconButton(
                      icon: const Icon(Icons.expand_more),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CachePinButton(track: track),
                        Consumer<LibraryViewModel>(
                          builder: (context, library, _) => IconButton(
                            tooltip: library.isStagedLike(track.id)
                                ? 'Remove from Likes'
                                : 'Add to Likes',
                            icon: Icon(
                              library.isStagedLike(track.id)
                                  ? Icons.favorite
                                  : Icons.favorite_border,
                              color: library.isStagedLike(track.id)
                                  ? colorScheme.primary
                                  : null,
                            ),
                            onPressed: () async {
                              if (library.isStagedLike(track.id)) {
                                await library.removeStagedLike(track.id);
                              } else {
                                await library.addStagedLike(track);
                              }
                            },
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.more_vert),
                          onPressed: () => _showTrackMenu(context),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            Expanded(
              child: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    children: [
                      const SizedBox(height: 32),

                      // Artwork
                      Hero(
                        tag: 'artwork_${track.id}',
                        child: Container(
                          width: 280,
                          height: 280,
                          decoration: BoxDecoration(
                            color: colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(16),
                            boxShadow: [
                              BoxShadow(
                                color: colorScheme.shadow.withValues(alpha: 0.3),
                                blurRadius: 24,
                                offset: const Offset(0, 8),
                              ),
                            ],
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(16),
                            child: PlayerCover(track: track),
                          ),
                        ),
                      ),

                      const SizedBox(height: 48),

                      // Track info
                      Text(
                        track.title,
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),

                      const SizedBox(height: 8),

                      InkWell(
                        onTap: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) =>
                                  ArtistScreen(authorUrl: track.artistAudioUrl),
                            ),
                          );
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 12),
                          child: Text(
                            track.artist,
                            style: theme.textTheme.titleMedium?.copyWith(
                              color: colorScheme.primary,
                              decoration: TextDecoration.underline,
                            ),
                            textAlign: TextAlign.center,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),

                      const SizedBox(height: 32),

                      // Rating display
                      if (track.score != null &&
                          track.score!.isNotEmpty &&
                          track.score != '0.00')
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              _formatRatingStars(track.score),
                              style: TextStyle(
                                color: colorScheme.brightness == Brightness.dark
                                    ? Colors.amber.shade700
                                    : const Color(0xFF875500),
                                fontSize: 20,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '(${track.score}/5)',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),

                      const SizedBox(height: 24),

                      // Waveform progress bar
                      Column(
                        children: [
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 24),
                            child: WaveformProgress(
                              track: track,
                              progress: vm.playbackProgress,
                              onSeek: (value) {
                                if (vm.duration != null) {
                                  final pos = Duration(
                                    milliseconds:
                                        (value * vm.duration!.inMilliseconds)
                                            .round(),
                                  );
                                  vm.seekTo(pos);
                                }
                              },
                            ),
                          ),
                          const SizedBox(height: 8),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 24),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  _formatDuration(vm.position),
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                                Text(
                                  _formatDuration(vm.duration ?? Duration.zero),
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),

                      const SizedBox(height: 24),

                      // Controls
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          IconButton(
                            icon: Icon(
                              vm.shuffle
                                  ? Icons.shuffle_on_outlined
                                  : Icons.shuffle,
                              color: vm.shuffle
                                  ? colorScheme.primary
                                  : colorScheme.onSurfaceVariant,
                            ),
                            onPressed: vm.toggleShuffle,
                          ),
                          IconButton(
                            icon: const Icon(Icons.skip_previous),
                            iconSize: 36,
                            onPressed: vm.hasPrev() ? vm.playPrev : null,
                          ),
                          Container(
                            width: 64,
                            height: 64,
                            decoration: BoxDecoration(
                              color: colorScheme.primaryContainer,
                              shape: BoxShape.circle,
                            ),
                            child: IconButton(
                              icon: Icon(
                                vm.isPlaying ? Icons.pause : Icons.play_arrow,
                                size: 32,
                              ),
                              onPressed: vm.togglePlayPause,
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.skip_next),
                            iconSize: 36,
                            onPressed: vm.hasNext() ? vm.playNext : null,
                          ),
                          IconButton(
                            icon: Icon(
                              vm.repeat == 0
                                  ? Icons.repeat
                                  : vm.repeat == 1
                                      ? Icons.repeat_on_outlined
                                      : Icons.repeat_one_on_outlined,
                              color: vm.repeat != 0
                                  ? colorScheme.primary
                                  : colorScheme.onSurfaceVariant,
                            ),
                            onPressed: vm.cycleRepeat,
                          ),
                        ],
                      ),

                      const SizedBox(height: 32),

                      _buildSpeedPitchControls(context),
                      _buildTrackGain(vm, track),

                      const SizedBox(height: 24),

                      // Queue
                      _buildRecommendations(context),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRecommendations(BuildContext context) {
    final vm = context.watch<NgViewModel>();
    final library = context.watch<LibraryViewModel>();
    final authors = context.watch<AuthorsViewModel?>();
    final queueId = 'player-recommendations:$_recommendationsFor';
    final activeQueue = vm.isActiveQueueId(queueId);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final queue = _recommendations
        .take(5)
        .where((track) => authors?.isBlocked(track) != true)
        .toList();

    if (!_recommendationsLoading &&
        !_recommendationsUnavailable &&
        queue.isEmpty) {
      return const SizedBox.shrink();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Text(
            'You might also enjoy',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (_recommendationsLoading)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_recommendationsUnavailable)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.cloud_off, color: colorScheme.onSurfaceVariant),
                const SizedBox(width: 8),
                Text(
                  'Unavailable',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          )
        else
          for (final track in queue)
            TrackListItem(
              key: ValueKey(track.id),
              track: track,
              isLiked: library.isStagedLike(track.id),
              highlightCurrentTrack: activeQueue,
              persistentArtwork: true,
              resolveMissingGenre: false,
              onTap: () => vm.playTrack(track, queue: queue, queueId: queueId),
            ),
      ],
    );
  }

  void _showTrackMenu(BuildContext context) {
    final vm = context.read<NgViewModel>();
    final track = vm.currentTrack;

    if (track == null) return;

    showTrackContextMenu(context, track);
  }

  Widget _buildTrackGain(NgViewModel vm, Track track) {
    final gain = vm.trackGainDb;
    Future<void> changeGain(double value) async {
      try {
        await vm.setTrackGain(track.id, value.round());
      } catch (_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not update gain for ${track.title}')),
        );
      }
    }

    return _buildOptionsSection(
      title: 'Unique gain',
      icon: Icons.volume_up_outlined,
      child: Row(
        key: ValueKey(track.id),
        children: [
          Expanded(
            child: _PlaybackSlider(
              label: 'Gain',
              display: gain == null ? '…' : '${gain > 0 ? '+' : ''}$gain dB',
              value: gain?.toDouble() ?? 0,
              min: LocalDb.minTrackGainDb.toDouble(),
              max: LocalDb.maxTrackGainDb.toDouble(),
              divisions: LocalDb.maxTrackGainDb - LocalDb.minTrackGainDb,
              onChanged: gain == null ? null : changeGain,
            ),
          ),
          const SizedBox(width: 12),
          IconButton(
            tooltip: 'Reset gain to 0 dB',
            icon: const Icon(Icons.restart_alt),
            onPressed: gain == null || gain == 0 ? null : () => changeGain(0),
          ),
        ],
      ),
    );
  }

  Widget _buildSpeedPitchControls(BuildContext context) {
    final vm = context.watch<NgViewModel>();
    final colorScheme = Theme.of(context).colorScheme;

    return _buildOptionsSection(
      title: 'Playback Options',
      icon: Icons.tune,
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _PlaybackSlider(
                    label: 'Speed',
                    display: '${vm.playbackSpeed.toStringAsFixed(2)}x',
                    value: vm.playbackSpeed,
                    min: 0.2,
                    max: 3,
                    divisions: 56,
                    onChanged: vm.setPlaybackSpeed),
                const SizedBox(height: 8),
                _PlaybackSlider(
                    label: 'Pitch',
                    display:
                        '${vm.playbackPitch >= 0 ? '+' : ''}${vm.playbackPitch.toStringAsFixed(1)} st',
                    value: vm.playbackPitch,
                    min: -12,
                    max: 12,
                    divisions: 24,
                    onChanged: vm.setPlaybackPitch),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Column(
            children: [
              IconButton(
                icon: Icon(
                  vm.speedPitchChained ? Icons.link : Icons.link_off,
                  color: vm.speedPitchChained
                      ? colorScheme.primary
                      : colorScheme.onSurfaceVariant,
                ),
                onPressed: vm.toggleSpeedPitchChain,
                tooltip: 'Chain speed and pitch',
              ),
              IconButton(
                icon: Icon(
                  Icons.restart_alt,
                  color: colorScheme.onSurfaceVariant,
                ),
                onPressed: () {
                  vm.setPlaybackSpeed(1.0);
                  vm.setPlaybackPitch(0.0);
                },
                tooltip: 'Reset to defaults',
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildOptionsSection({
    required String title,
    required IconData icon,
    required Widget child,
  }) {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    return ExpansionTile(
      dense: true,
      tilePadding: const EdgeInsets.symmetric(horizontal: 16),
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      leading: Icon(icon, color: color, size: 20),
      title: Text(title, style: TextStyle(fontSize: 14, color: color)),
      children: [child],
    );
  }
}

class _PlaybackSlider extends StatelessWidget {
  const _PlaybackSlider(
      {required this.label,
      required this.display,
      required this.value,
      required this.min,
      required this.max,
      required this.divisions,
      required this.onChanged});
  final String label, display;
  final double value, min, max;
  final int divisions;
  final ValueChanged<double>? onChanged;

  @override
  Widget build(BuildContext context) {
    final step = (max - min) / divisions;
    final change = onChanged;
    return Column(children: [
      Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [Expanded(child: Text(label)), Text(display)]),
      Row(children: [
        IconButton(
            tooltip: 'Decrease $label',
            icon: const Icon(Icons.remove, size: 18),
            onPressed: value <= min || change == null
                ? null
                : () => change((value - step).clamp(min, max))),
        Expanded(
            child: Slider(
                value: value,
                min: min,
                max: max,
                divisions: divisions,
                label: display,
                onChanged: onChanged)),
        IconButton(
            tooltip: 'Increase $label',
            icon: const Icon(Icons.add, size: 18),
            onPressed: value >= max || change == null
                ? null
                : () => change((value + step).clamp(min, max))),
      ]),
    ]);
  }
}
