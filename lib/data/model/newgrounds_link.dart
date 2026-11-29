sealed class NewgroundsLink {
  const NewgroundsLink();

  static final _listen = RegExp(r'^/audio/listen/([1-9][0-9]*)/?$');
  static final _artist =
      RegExp(r'^([a-z0-9](?:[a-z0-9-]*[a-z0-9])?)\.newgrounds\.com$');

  static NewgroundsLink? parse(String text) {
    final raw = text.trim();
    if (raw.isEmpty || raw.contains(RegExp(r'[\s\\]'))) return null;
    final uri = Uri.tryParse(raw.contains('://') ? raw : 'https://$raw');
    if (uri == null ||
        !{'http', 'https'}.contains(uri.scheme) ||
        uri.userInfo.isNotEmpty ||
        uri.hasPort) {
      return null;
    }
    if (uri.host == 'newgrounds.com' || uri.host == 'www.newgrounds.com') {
      final id = _listen.firstMatch(uri.path)?.group(1);
      return id == null ? null : TrackLink(id);
    }
    final username = _artist.firstMatch(uri.host)?.group(1);
    if (username != null &&
        const {'', '/', '/audio', '/audio/'}.contains(uri.path)) {
      return ArtistLink(username);
    }
    return null;
  }
}

final class TrackLink extends NewgroundsLink {
  final String id;
  const TrackLink(this.id);
}

final class ArtistLink extends NewgroundsLink {
  final String username;
  const ArtistLink(this.username);
}
