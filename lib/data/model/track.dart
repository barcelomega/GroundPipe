class Track {
  final String id;
  final String title;
  final String artist;
  String genre;
  bool genreVerified;
  String iconUrl;
  final int duration;
  final int audioType;
  String? mp3Url;
  String? score;
  String? listens;
  String? authorUrl;

  /// Absolute path to a locally cached full-size cover, when known.
  String? localCoverPath;

  bool get hasLocalIcon => localPathFrom(iconUrl) != null;
  String get localIconPath => localPathFrom(iconUrl) ?? iconUrl;

  static String? localPathFrom(String value) {
    if (value.startsWith('file:')) {
      final uri = Uri.tryParse(value);
      if (uri == null) return null;
      try {
        return uri.toFilePath(
            windows: uri.host.isNotEmpty ||
                RegExp(r'^/[A-Za-z]:/').hasMatch(uri.path));
      } on UnsupportedError {
        return null;
      }
    }
    return value.startsWith('/') && !value.startsWith('//') ||
            _windowsPath.hasMatch(value)
        ? value
        : null;
  }

  static final _windowsPath = RegExp(r'^[A-Za-z]:[\\/]');

  String get artistAudioUrl {
    final raw = authorUrl?.trim() ?? '';
    if (raw.isNotEmpty) {
      final uri = Uri.tryParse(raw.startsWith('//')
          ? 'https:$raw'
          : raw.contains('://')
              ? raw
              : 'https://$raw');
      if (uri != null &&
          uri.host.endsWith('.newgrounds.com') &&
          uri.host != 'www.newgrounds.com') {
        return Uri.https(uri.host, '/audio').toString();
      }
    }
    return 'https://${artist.trim().toLowerCase()}.newgrounds.com/audio';
  }

  String? peaksUrl;

  Track({
    required this.id,
    required this.title,
    required this.artist,
    required this.genre,
    this.genreVerified = false,
    required this.iconUrl,
    required this.duration,
    required this.audioType,
    this.mp3Url,
    this.score,
    this.listens,
    this.authorUrl,
    this.localCoverPath,
  });

  /// Card data shared by the timeline and recommendation stores.
  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'artist': artist,
        'genre': genre,
        'genreVerified': genreVerified,
        'iconUrl': iconUrl,
        'duration': duration,
        'audioType': audioType,
        'authorUrl': authorUrl,
      };

  factory Track.fromJson(Map<String, dynamic> item,
      {bool legacyTimeline = false}) {
    final genre = item['genre'] as String? ?? '';
    return Track(
      id: item['id'] as String,
      title: item['title'] as String,
      artist: item['artist'] as String,
      genre: genre,
      genreVerified: item['genreVerified'] as bool? ??
          (legacyTimeline && genre.isNotEmpty),
      iconUrl: item['iconUrl'] as String? ?? '',
      duration: item['duration'] as int? ?? 0,
      audioType: item['audioType'] as int? ?? 3,
      authorUrl: item['authorUrl'] as String?,
    );
  }

  String? get _iconFolder {
    final numId = int.tryParse(id);
    return numId == null ? null : '${numId ~/ 1000}';
  }

  /// The listing preview. Newgrounds' medium audio icon is the round disc
  /// variant, unlike the full square cover.
  String get previewIconUrl {
    final uri = Uri.tryParse(iconUrl);
    if (uri?.host == 'aicon.ngfiles.com') {
      // Historic submissions can have only a plain /882/882532.png icon.
      return _artVariant(uri!, 'medium') ?? iconUrl;
    }
    final folder = _iconFolder;
    if (folder == null) return iconUrl;
    return 'https://aicon.ngfiles.com/$folder/${id}_medium.webp';
  }

  /// Remote artwork candidates even when [iconUrl] currently points at a
  /// cached file. Lets the UI recover from stale cache paths in the database.
  List<String> get remoteArtworkUrls {
    final out = <String>{previewIconUrl, remoteCoverUrl};
    final folder = _iconFolder;
    if (folder != null) {
      for (final variant in [
        '${id}_medium.webp',
        '${id}_full.webp',
        '${id}_cover.webp',
        '$id.png',
        '$id.jpg',
        '${id}_raw.png',
        '${id}_raw.jpg',
      ]) {
        out.add('https://aicon.ngfiles.com/$folder/$variant');
      }
    }
    if (!hasLocalIcon) out.add(iconUrl);
    return out
        .where((url) => url.startsWith('https://') || url.startsWith('http://'))
        .toList();
  }

  static final _variant = RegExp(r'_(medium|small|full|cover)\.(?=[^./]+$)');

  static String? _artVariant(Uri uri, String variant) {
    if (!_variant.hasMatch(uri.path)) return null;
    return uri
        .replace(path: uri.path.replaceFirst(_variant, '_$variant.'))
        .toString();
  }

  /// The full-size cover on Newgrounds, ignoring any cached local copy.
  String get remoteCoverUrl {
    final uri = Uri.tryParse(iconUrl);
    if (uri?.host == 'aicon.ngfiles.com') {
      final cover = _artVariant(uri!, 'cover');
      if (cover != null) return cover;
    }
    final folder = _iconFolder;
    if (folder == null) return hasLocalIcon ? '' : iconUrl;
    return 'https://aicon.ngfiles.com/$folder/${id}_cover.webp';
  }

  String get audioBaseUrl {
    final numId = int.tryParse(id);
    if (numId == null) return '';
    final folder = (numId ~/ 1000) * 1000;
    return 'https://audio.ngfiles.com/$folder/';
  }
}
