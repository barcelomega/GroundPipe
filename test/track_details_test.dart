import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ngmusic/data/repository/ng_repository.dart';

void main() {
  final repo = NgRepository();

  test(
      'ID search reads playback, artist and listing metadata from the same page',
      () {
    final html = File('test/fixtures/listen_1572356.html').readAsStringSync();
    final track = repo.trackFromListenPage('1572356', html)!;
    expect(track.id, '1572356');
    expect(track.title, 'DPI-filtration');
    expect(track.artist, 'H31072');
    expect(track.iconUrl, contains('aicon.ngfiles.com'));
    expect(track.mp3Url, contains('audio.ngfiles.com'));
    expect(track.listens, '3,754');
    expect(track.score, '4.78');
    expect(track.genre, 'Hip Hop - Olskool');
    expect(track.genreVerified, isTrue);
    expect(track.peaksUrl,
        contains('1572356.1779923422-2633005.listen.png?f1779923463'));
  });

  test('pending score is hidden even when preload data contains a score', () {
    final html = File('test/fixtures/listen_waiting.html').readAsStringSync();
    final track = repo.trackFromListenPage('1580000', html)!;
    expect(track.score, isNull);
    expect(track.listens, '96');
  });

  test('malformed preload data does not hide a usable audio meta tag', () {
    final track = repo.trackFromListenPage('42', '''
      <script type="application/json" id="preload-data">[</script>
      <meta property="og:title" content="Track">
      <meta property="og:audio" content="https://audio.ngfiles.com/0/42.mp3">
      <dl class="sidestats"><dt>Genre</dt><dd>Ambient</dd></dl>
    ''')!;
    expect(track.mp3Url, 'https://audio.ngfiles.com/0/42.mp3');
    expect(track.genre, 'Ambient');
  });
}
