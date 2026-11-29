import 'package:flutter/material.dart';

import '../../data/model/ng_audio_genres.dart';

class GenreFilterIcon extends StatelessWidget {
  const GenreFilterIcon({super.key, required this.selectedCount});

  final int selectedCount;

  @override
  Widget build(BuildContext context) => Badge.count(
        count: selectedCount,
        isLabelVisible: selectedCount > 0,
        child: const Icon(Icons.filter_list),
      );
}

Future<Set<String>> showGenreSelector(
    BuildContext context, Set<String> selectedGenres) async {
  final selected = Set.of(selectedGenres);
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (ctx) => StatefulBuilder(
      builder: (context, setModalState) => SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Expanded(
                      child: Text('Select Genres',
                          style: Theme.of(context).textTheme.titleLarge)),
                  TextButton(
                    onPressed: () => setModalState(selected.clear),
                    child: const Text('Clear'),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                children: [
                  for (final group in NgAudioGenres.groups)
                    ExpansionTile(
                      title: Text(group.label),
                      children: [
                        for (final genre in group.genres)
                          CheckboxListTile(
                            title: Text(genre.label),
                            value: selected.contains(genre.id),
                            onChanged: (checked) => setModalState(() {
                              if (checked == true) {
                                selected.add(genre.id);
                              } else {
                                selected.remove(genre.id);
                              }
                            }),
                          ),
                      ],
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: FilledButton(
                onPressed: () => Navigator.pop(ctx),
                style: FilledButton.styleFrom(
                    minimumSize: const Size(double.infinity, 48)),
                child: Text('Done (${selected.length} selected)'),
              ),
            ),
          ],
        ),
      ),
    ),
  );
  return selected;
}
