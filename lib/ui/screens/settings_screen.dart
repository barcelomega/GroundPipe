import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive_io.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException, PlatformException;
import 'package:file_picker/file_picker.dart';
import 'package:provider/provider.dart';

import '../../data/model/track.dart';
import '../../data/repository/local_db.dart';
import '../../services/library_backup.dart';
import '../../viewmodel/authors_viewmodel.dart';
import '../../viewmodel/library_viewmodel.dart';
import '../../viewmodel/ng_viewmodel.dart';
import '../theme/app_theme.dart';
import '../widgets/app_heading.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _appVersion = _readAppVersion();
  bool _isExporting = false;
  bool _isImporting = false;

  static Future<String?> _readAppVersion() async {
    const channel = MethodChannel('ngmusic/app-info');
    try {
      return await channel.invokeMethod<String>('getVersion');
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      debugPrint('Could not read app version: $error');
      return null;
    }
  }

  Future<void> _choosePalette(AppThemeController appearance) async {
    final selected = await showDialog<AppPalette>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Color theme'),
        scrollable: true,
        content: SizedBox(
          width: 208,
          child: Wrap(
            alignment: WrapAlignment.center,
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final palette in AppPalette.values)
                _PaletteOption(
                  palette: palette,
                  amoled: appearance.amoled,
                  selected: palette == appearance.palette,
                  onTap: () => Navigator.pop(dialogContext, palette),
                ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || selected == null || selected == appearance.palette) return;
    try {
      await appearance.setPalette(selected);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not save color theme')),
      );
    }
  }

  Future<void> _setAmoled(AppThemeController appearance, bool enabled) async {
    try {
      await appearance.setAmoled(enabled);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not save AMOLED mode')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final appearance = context.watch<AppThemeController>();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
      ),
      body: ListView(
        children: [
          // About section
          Container(
            padding: const EdgeInsets.all(24),
            margin: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: colorScheme.primaryContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const AppHeading(),
                const SizedBox(height: 8),
                FutureBuilder<String?>(
                  future: _appVersion,
                  builder: (_, snapshot) {
                    final version = snapshot.data;
                    final label = version == null
                        ? 'Version unavailable'
                        : 'Version $version';
                    return Text(
                      snapshot.connectionState == ConnectionState.done
                          ? label
                          : 'Version',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onPrimaryContainer
                            .withValues(alpha: 0.7),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 16),
                Text(
                  'NewPipe-inspired Newgrounds Audio Portal client for Android',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color:
                        colorScheme.onPrimaryContainer.withValues(alpha: 0.9),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'MIT License',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color:
                        colorScheme.onPrimaryContainer.withValues(alpha: 0.7),
                  ),
                ),
              ],
            ),
          ),

          ListTile(
            leading: const Icon(Icons.palette_outlined),
            title: const Text('Color theme'),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Semantics(
                  label: appearance.palette.label,
                  child: _PaletteSwatch(colors: colorScheme, size: 28),
                ),
                const SizedBox(width: 8),
                const Icon(Icons.chevron_right),
              ],
            ),
            onTap: _isImporting ? null : () => _choosePalette(appearance),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.dark_mode_outlined),
            title: const Text('AMOLED mode'),
            subtitle: const Text('Use a pure black background'),
            value: appearance.amoled,
            onChanged: _isImporting
                ? null
                : (enabled) => _setAmoled(appearance, enabled),
          ),

          // Backup & Export section
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Text(
              'Backup & Export',
              style: theme.textTheme.titleMedium?.copyWith(
                color: colorScheme.primary,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),

          ListTile(
            leading: const Icon(Icons.backup),
            title: const Text('Export Full Backup'),
            subtitle: const Text(
              'Library, subscriptions, blocks, track gains, theme, '
              'and settings (no offline files)',
            ),
            trailing: _isExporting
                ? const SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : null,
            onTap: _isExporting || _isImporting ? null : _exportFullBackup,
          ),

          ListTile(
            leading: const Icon(Icons.download),
            title: const Text('Import Full Backup'),
            subtitle: const Text('Restore from backup file'),
            trailing: _isImporting
                ? const SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : null,
            onTap: _isImporting || _isExporting ? null : _importFullBackup,
          ),

          ListTile(
            leading: const Icon(Icons.link),
            title: const Text('Export Track Links'),
            subtitle: const Text(
              'Text files with Newgrounds track links for user scripts',
            ),
            trailing: _isExporting
                ? const SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : null,
            onTap: _isExporting || _isImporting ? null : _exportTrackLinks,
          ),
        ],
      ),
    );
  }

  Future<void> _exportFullBackup() async {
    setState(() => _isExporting = true);

    try {
      final json = await LibraryBackup.export(appVersion: await _appVersion);
      if (!mounted) return;

      final timestamp = DateTime.now()
          .toIso8601String()
          .replaceAll(':', '-')
          .replaceAll('.', '-');
      final fileName = 'groundpipe_backup_$timestamp.json';
      final savedPath = await FilePicker.platform.saveFile(
        dialogTitle: 'Save GroundPipe backup',
        fileName: fileName,
        type: FileType.custom,
        allowedExtensions: ['json'],
        bytes: Uint8List.fromList(utf8.encode(json)),
      );

      // The user cancelled the system save dialog.
      if (savedPath == null) return;

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Backup exported successfully')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Export failed: $e')),
      );
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _importFullBackup() async {
    setState(() => _isImporting = true);

    try {
      // Pick backup file
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['json'],
      );

      final filePath = result?.files.single.path;
      if (filePath == null) return;
      final backup = LibraryBackup.parse(await File(filePath).readAsString());

      if (!mounted) return;
      final date = backup.exportDate;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Import Backup?'),
          content: Text(
            '${date == null ? '' : 'Backup from $date\n\n'}'
            'This will replace the library data and settings included '
            'in the backup. Offline tracks will be kept.\n\n'
            'This action cannot be undone.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Import'),
            ),
          ],
        ),
      );

      if (!mounted || confirmed != true) return;

      final appearance = context.read<AppThemeController>();
      final player = context.read<NgViewModel>();
      final library = context.read<LibraryViewModel>();
      final authors = context.read<AuthorsViewModel>();
      await backup.restore();
      appearance.reloadSettings();
      await Future.wait([
        player.reloadPlayerSettings(),
        player.reloadTrackGain(),
        library.refresh(),
        authors.load(),
      ]);

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Backup imported successfully')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Import failed: $e')),
      );
    } finally {
      if (mounted) setState(() => _isImporting = false);
    }
  }

  Future<void> _exportTrackLinks() async {
    setState(() => _isExporting = true);

    try {
      final db = LocalDb.instance;

      // Create archive
      final archive = Archive();

      // Export likes
      final likes = await db.getStagedLikes();
      final likesContent =
          _formatTrackLinks(likes.map((like) => like.toTrack()));
      archive.addFile(
        ArchiveFile('likes.txt', likesContent.length, likesContent),
      );

      // Export playlists
      final playlists = await db.getPlaylists();
      for (final playlist in playlists) {
        final tracks = await db.getPlaylistTracks(playlist.id!);
        if (tracks.isEmpty) continue;

        final content =
            _formatTrackLinks(tracks.map((track) => track.toTrack()));
        final safeName = _sanitizeFilename(playlist.name);
        archive.addFile(
          ArchiveFile('$safeName.txt', content.length, content),
        );
      }

      // Encode to ZIP
      final zipBytes = ZipEncoder().encode(archive);
      if (zipBytes == null) throw Exception('Failed to create ZIP');

      final timestamp = DateTime.now()
          .toIso8601String()
          .replaceAll(':', '-')
          .replaceAll('.', '-');
      final fileName = 'groundpipe_track_links_$timestamp.zip';
      final savedPath = await FilePicker.platform.saveFile(
        dialogTitle: 'Save GroundPipe track links',
        fileName: fileName,
        type: FileType.custom,
        allowedExtensions: ['zip'],
        bytes: Uint8List.fromList(zipBytes),
      );

      // The user cancelled the system save dialog.
      if (savedPath == null) return;

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Track links exported successfully')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Export failed: $e')),
      );
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  List<int> _formatTrackLinks(Iterable<Track> tracks) {
    final buffer = StringBuffer();
    for (final track in tracks) {
      if (track.id.isEmpty) continue;
      buffer.writeln(
        'https://www.newgrounds.com/audio/listen/${track.id} '
        '(${track.artist} - ${track.title})',
      );
    }
    return utf8.encode(buffer.toString());
  }

  String _sanitizeFilename(String name) {
    return name.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');
  }
}

class _PaletteOption extends StatelessWidget {
  const _PaletteOption({
    required this.palette,
    required this.amoled,
    required this.selected,
    required this.onTap,
  });

  final AppPalette palette;
  final bool amoled;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final dialogColors = Theme.of(context).colorScheme;
    final colors =
        palette.colorSchemeFor(dialogColors.brightness, amoled: amoled);

    return Semantics(
      label: palette.label,
      button: true,
      selected: selected,
      child: Material(
        color: Colors.transparent,
        shape: CircleBorder(
          side: selected
              ? BorderSide(color: dialogColors.onSurface, width: 2)
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(5),
            child: _PaletteSwatch(
              colors: colors,
              size: 48,
              child: selected
                  ? Center(
                      child: CircleAvatar(
                        radius: 11,
                        backgroundColor: colors.surface,
                        foregroundColor: colors.onSurface,
                        child: const Icon(Icons.check, size: 15),
                      ),
                    )
                  : null,
            ),
          ),
        ),
      ),
    );
  }
}

class _PaletteSwatch extends StatelessWidget {
  const _PaletteSwatch({required this.colors, required this.size, this.child});

  final ColorScheme colors;
  final double size;
  final Widget? child;

  @override
  Widget build(BuildContext context) => Ink(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: colors.outlineVariant),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              colors.primary,
              colors.primary,
              colors.surface,
              colors.surface,
            ],
            stops: const [0, 0.5, 0.5, 1],
          ),
        ),
        child: child,
      );
}
