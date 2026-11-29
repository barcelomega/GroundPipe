import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../data/model/track.dart';
import '../data/repository/cache_manager.dart';
import '../data/repository/ng_repository.dart';

class TrackDownloader {
  static const _export = MethodChannel('ngmusic/track-export');
  static const _timeout = Duration(minutes: 5);

  static Future<void> download(Track track, BuildContext context) async {
    final filename = '${_baseName(track)}.mp3';
    final messenger = ScaffoldMessenger.of(context);
    final colors = Theme.of(context).colorScheme;
    try {
      final path = await CacheManager.instance.getCachedPath(track.id);
      final bytes = path != null
          ? await File(path).readAsBytes()
          : await _fetchAudio<Uint8List>(
              track, (stream) => http.ByteStream(stream).toBytes());
      if (bytes.isEmpty) throw const HttpException('The audio file is empty');
      if (!messenger.mounted) return;
      final saved = await FilePicker.platform.saveFile(
        dialogTitle: 'Save audio',
        fileName: filename,
        type: FileType.custom,
        allowedExtensions: ['mp3'],
        bytes: bytes,
      );
      if (saved != null && messenger.mounted) {
        messenger.showSnackBar(SnackBar(content: Text('Saved $filename')));
      }
    } catch (error) {
      if (messenger.mounted) {
        messenger.showSnackBar(SnackBar(
          backgroundColor: colors.errorContainer,
          content: Text('Download failed: $error',
              style: TextStyle(color: colors.onErrorContainer)),
        ));
      }
    }
  }

  static Future<String?> chooseFolder() => Platform.isAndroid
      ? _export.invokeMethod<String>('pickFolder')
      : FilePicker.platform.getDirectoryPath(dialogTitle: 'Save tracks to');

  static Future<void> releaseFolder() async {
    if (Platform.isAndroid) await _export.invokeMethod<void>('releaseFolder');
  }

  static Future<void> downloadToFolder(Track track, String folder) async {
    final name = String.fromCharCodes(_baseName(track).runes.take(60)).trim();
    final pinned = await CacheManager.instance.getCachedPath(track.id);
    if (pinned != null) {
      await _copyToFolder(File(pinned), folder, name);
      return;
    }

    final staging = await (await getTemporaryDirectory()).createTemp('export_');
    try {
      final file = File(path.join(staging.path, 'track.mp3'));
      await _fetchAudio(track, (stream) async {
        final sink = file.openWrite();
        try {
          await sink.addStream(stream);
        } finally {
          await sink.close();
        }
      });
      if (await file.length() == 0) {
        throw const HttpException('The audio file is empty');
      }
      await _copyToFolder(file, folder, name);
    } finally {
      await staging.delete(recursive: true);
    }
  }

  static String _baseName(Track track) => '${track.artist} - ${track.title}'
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_');

  static Future<T> _fetchAudio<T>(
    Track track,
    Future<T> Function(Stream<List<int>>) receive,
  ) async {
    final url = await NgRepository().getMp3Url(track);
    if (url == null) throw StateError('No audio URL available');
    final request = http.Request('GET', Uri.parse(url))
      ..headers.addAll({
        'User-Agent': 'Mozilla/5.0',
        'Referer': 'https://www.newgrounds.com/audio/listen/${track.id}',
      });
    final client = http.Client();
    try {
      final response = await client.send(request).timeout(_timeout);
      final type = response.headers['content-type']?.toLowerCase() ?? '';
      if (response.statusCode != 200 ||
          type.startsWith('text/') ||
          type.startsWith('application/json')) {
        throw HttpException(
            'Could not download audio (HTTP ${response.statusCode})');
      }
      return await receive(response.stream.timeout(_timeout));
    } finally {
      client.close();
    }
  }

  static Future<void> _copyToFolder(
      File source, String folder, String name) async {
    if (Platform.isAndroid) {
      await _export.invokeMethod<void>('copyTrack', {
        'folder': folder,
        'source': source.path,
        'name': '$name.mp3',
      });
      return;
    }

    for (var suffix = 1;; suffix++) {
      final filename = suffix == 1 ? '$name.mp3' : '$name ($suffix).mp3';
      final destination = File(path.join(folder, filename));
      try {
        await destination.create(exclusive: true);
      } on PathExistsException {
        continue;
      }
      try {
        await source.copy(destination.path);
      } catch (_) {
        if (await destination.exists()) await destination.delete();
        rethrow;
      }
      return;
    }
  }
}
