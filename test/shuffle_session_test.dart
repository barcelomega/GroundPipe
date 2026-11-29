import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:ngmusic/data/model/track.dart';
import 'package:ngmusic/player/shuffle_session.dart';

Track song(int id) => Track(
    id: '$id',
    title: '$id',
    artist: '',
    genre: '',
    iconUrl: '',
    duration: 0,
    audioType: 3);

class _Ticket extends Fake implements Random {
  int ticket = 0;
  int? total;
  @override
  int nextInt(int max) {
    total = max;
    expect(ticket, inInclusiveRange(0, max - 1));
    return ticket;
  }
}

void main() {
  test(
      'finite shuffle exhausts unique IDs and replays history in both directions',
      () {
    final queue = List.generate(60, song);
    final session =
        ShuffleSession(queue[20], [...queue, song(20)], random: Random(7));
    final path = [queue[20].id];
    expect(session.previous(), isNull);
    while (session.hasNext(repeatAll: false)) {
      path.add(session.next(repeatAll: false)!.id);
    }
    expect(path, unorderedEquals(queue.map((t) => t.id)));
    expect(session.next(repeatAll: false), isNull);
    for (final id in path.reversed.skip(1)) {
      expect(session.previous()?.id, id);
    }
    expect(session.hasPrevious, isFalse);
    for (final id in path.skip(1)) {
      expect(session.next(repeatAll: false)?.id, id);
    }
    expect(session.hasNext(repeatAll: false), isFalse);
  });

  test('recent IDs get smaller draw intervals; a current track has zero weight',
      () {
    final queue = List.generate(3, song);
    final draw = _Ticket();
    final session = ShuffleSession(queue.first, queue, random: draw);
    expect(session.next(repeatAll: true)?.id, '1'); // weights: 0, 50, 50
    expect(draw.total, 100);
    expect(session.next(repeatAll: true)?.id, '0'); // weights: 1, 0, 50
    expect(draw.total, 51);
    draw.ticket = 1;
    expect(session.next(repeatAll: true)?.id, '2'); // weights: 0, 1, 50
    expect(draw.total, 51);
    expect(session.previous()?.id, '0');
    expect(session.next(repeatAll: true)?.id, '2');
    expect(session.hasNext(repeatAll: false), isFalse);
    session.next(repeatAll: true); // Listens: 0,1,0,2,0,2; weights: 1,4,0.
    expect(draw.total, 5);
  });

  test(
      'only the last 50 positions affect weights, while Back reaches the first',
      () {
    final queue = List.generate(60, song);
    final draw = _Ticket();
    final session = ShuffleSession(queue.first, queue, random: draw);
    final path = [queue.first];
    while (session.hasNext(repeatAll: false)) {
      path.add(session.next(repeatAll: false)!);
    }
    session.next(repeatAll: true);
    expect(draw.total, 10 * 50 + 49 * 50 ~/ 2);
    for (final track in path.reversed) {
      expect(session.previous(), track);
    }
    expect(session.hasPrevious, isFalse);
  });

  test(
      'hidden history and removed tracks are skipped; empty and singleton queues terminate',
      () {
    final queue = List.generate(5, song);
    final session = ShuffleSession(queue.first, queue);
    final second = session.next(repeatAll: false)!;
    final third = session.next(repeatAll: false)!;
    session.updateQueue([queue.first, third]);
    expect(session.previous(), queue.first);
    expect(session.next(repeatAll: false), third);
    expect(session.hasNext(repeatAll: false), isFalse);
    session.updateQueue([second]);
    expect(session.next(repeatAll: true), second);
    session.updateQueue([]);
    expect(session.previous(), isNull);
    expect(session.next(repeatAll: true), isNull);
    final single = ShuffleSession(second, [second]);
    expect(single.next(repeatAll: false), isNull);
    expect(single.next(repeatAll: true), second);
  });
}
