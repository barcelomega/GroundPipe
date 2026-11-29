import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../data/model/newgrounds_link.dart';
import '../viewmodel/authors_viewmodel.dart';
import '../viewmodel/library_viewmodel.dart';
import '../viewmodel/ng_viewmodel.dart';
import 'screens/artist_screen.dart';
import 'screens/player_screen.dart';

class IncomingNewgroundsLinks extends StatefulWidget {
  final Widget child;
  const IncomingNewgroundsLinks({super.key, required this.child});

  @override
  State<IncomingNewgroundsLinks> createState() =>
      _IncomingNewgroundsLinksState();
}

class _IncomingNewgroundsLinksState extends State<IncomingNewgroundsLinks> {
  late final StreamSubscription<dynamic> _subscription;

  @override
  void initState() {
    super.initState();
    _subscription = const EventChannel('ngmusic/links')
        .receiveBroadcastStream()
        .listen(_onLink);
  }

  void _onLink(dynamic text) {
    if (!mounted || text is! String) return;
    // Android shares may include a page title on a line before the URL.
    for (final word in text.trim().split(RegExp(r'\s+'))) {
      final link = NewgroundsLink.parse(word);
      if (link != null) {
        openNewgroundsLink(context, link);
        return;
      }
    }
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
          content: Text('Expected a Newgrounds track or artist link.')),
    );
  }

  @override
  void dispose() {
    _subscription.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

void openNewgroundsLink(BuildContext context, NewgroundsLink link) {
  const linkRoute = '/newgrounds-link';
  Navigator.of(context).pushAndRemoveUntil(
    MaterialPageRoute<void>(
      settings: const RouteSettings(name: linkRoute),
      builder: (_) => switch (link) {
        TrackLink(:final id) => _LinkedTrackPlayer(id: id),
        ArtistLink(:final username) =>
          ArtistScreen(authorUrl: 'https://$username.newgrounds.com/audio'),
      },
    ),
    (route) =>
        route.settings.name != linkRoute &&
        !(link is TrackLink && route.settings.name == PlayerScreen.routeName),
  );
}

class _LinkedTrackPlayer extends StatefulWidget {
  final String id;
  const _LinkedTrackPlayer({required this.id});

  @override
  State<_LinkedTrackPlayer> createState() => _LinkedTrackPlayerState();
}

class _LinkedTrackPlayerState extends State<_LinkedTrackPlayer> {
  late Future<String?> _opening;

  @override
  void initState() {
    super.initState();
    _opening = _open();
  }

  Future<String?> _open() async {
    final player = context.read<NgViewModel>();
    final track = await player.resolveLinkedTrack(widget.id);
    // A second link or Back may have superseded this lookup.
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return null;
    if (track == null) return 'Track #${widget.id} is unavailable or blocked.';
    if (context.read<LibraryViewModel>().isBlacklisted(track.id) ||
        context.read<AuthorsViewModel>().isBlocked(track)) {
      return 'This track or its artist is blocked.';
    }
    await player.playTrack(track, queue: [track], queueId: 'link:${track.id}');
    return player.playError;
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<String?>(
      future: _opening,
      builder: (context, snapshot) {
        final ready = snapshot.connectionState == ConnectionState.done;
        final message =
            snapshot.hasError ? 'Could not open this track.' : snapshot.data;
        if (ready && message == null) return const PlayerScreen();
        return Scaffold(
          appBar: AppBar(title: const Text('Player')),
          body: Center(
            child: ready
                ? Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(message!, textAlign: TextAlign.center),
                    TextButton(
                      onPressed: () => setState(() => _opening = _open()),
                      child: const Text('Retry'),
                    ),
                  ])
                : const CircularProgressIndicator(),
          ),
        );
      },
    );
  }
}
