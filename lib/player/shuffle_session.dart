import 'dart:collection';
import 'dart:math';

import '../data/model/track.dart';

/// One manual selection and all navigation that follows it. Forward after
/// Back replays the recorded path before drawing another track.
class ShuffleSession {
  static const weightWindow = 50;

  final Random _random;
  final List<String> _history;
  final ListQueue<String> _recent = ListQueue(weightWindow);
  int _cursor = 0;
  final Set<String> _visited;
  late Map<String, Track> _tracks;
  late List<String> _remaining;

  ShuffleSession(Track first, List<Track> queue, {Random? random})
      : _random = random ?? Random(),
        _history = [first.id],
        _visited = {first.id} {
    _recent.addFirst(first.id);
    updateQueue(queue);
  }

  void updateQueue(List<Track> queue) {
    _tracks = {for (final track in queue) track.id: track};
    _remaining = _tracks.keys.where((id) => !_visited.contains(id)).toList();
  }

  /// The owning queue supplies each new ID once, even across page retries.
  void addTrack(Track track) {
    _tracks[track.id] = track;
    if (!_visited.contains(track.id)) _remaining.add(track.id);
  }

  // A blocked author can hide old history entries.
  int? _historyIndex(int step) {
    for (var i = _cursor + step; i >= 0 && i < _history.length; i += step) {
      if (_tracks.containsKey(_history[i])) return i;
    }
    return null;
  }

  bool get hasPrevious => _historyIndex(-1) != null;
  bool hasNext({required bool repeatAll}) =>
      _historyIndex(1) != null ||
      (repeatAll ? _tracks.isNotEmpty : _remaining.isNotEmpty);

  Track? previous() {
    final index = _historyIndex(-1);
    return index == null ? null : _goTo(index);
  }

  Track _goTo(int index) {
    _cursor = index;
    final id = _history[index];
    // Returning to a track is another listen for weighting, but does not
    // append a second entry to the Back/Forward path.
    if (_recent.length == weightWindow) _recent.removeLast();
    _recent.addFirst(id);
    return _tracks[id]!;
  }

  Track? next({required bool repeatAll}) {
    final forward = _historyIndex(1);
    if (forward != null) return _goTo(forward);
    if (_tracks.isEmpty || (!repeatAll && _remaining.isEmpty)) return null;
    // Any forward entries left at this point are outside the active queue.
    _history.removeRange(_cursor + 1, _history.length);
    final String id;
    if (repeatAll) {
      id = _weightedDraw();
      if (_visited.add(id)) _remaining.remove(id);
    } else {
      final index = _random.nextInt(_remaining.length);
      id = _remaining[index];
      _remaining[index] = _remaining.last;
      _remaining.removeLast();
      _visited.add(id);
    }
    _history.add(id);
    return _goTo(_history.length - 1);
  }

  String _weightedDraw() {
    if (_tracks.length == 1) return _tracks.keys.single;
    // Weight is the distance since the most recent play, capped at 50.
    // The current track has weight zero; older/unheard tracks get full weight.
    final weights = <String, int>{};
    var total = _tracks.length * weightWindow;
    var age = 0;
    for (final id in _recent) {
      if (_tracks.containsKey(id) && !weights.containsKey(id)) {
        weights[id] = age;
        total -= weightWindow - age;
      }
      age++;
    }
    var ticket = _random.nextInt(total);
    for (final id in _tracks.keys) {
      ticket -= weights[id] ?? weightWindow;
      if (ticket < 0) return id;
    }
    throw StateError('Shuffle weights do not cover the draw');
  }
}
